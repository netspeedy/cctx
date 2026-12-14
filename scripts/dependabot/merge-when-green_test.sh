#!/usr/bin/env bash
set -euo pipefail

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
mkdir "${tmp}/bin"

cat >"${tmp}/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "${1} ${2}" in
  "api repos/${GH_REPO}/actions/runs/42")
    jq -n --arg head "${MOCK_RUN_HEAD}" --arg base "${MOCK_RUN_BASE}" '{
      event: "pull_request", conclusion: "success", head_sha: $head,
      pull_requests: [{number: 7, head: {sha: $head}, base: {sha: $base}}]
    }'
    ;;
  "api repos/${GH_REPO}/pulls/7")
    jq -n --arg head "${MOCK_PR_HEAD}" --arg base "${MOCK_PR_BASE}" --arg repo "${GH_REPO}" \
      --arg user "${MOCK_PR_USER}" --arg branch "${MOCK_PR_BRANCH:-dependabot/go_modules/example}" \
      --arg title "${MOCK_PR_TITLE:-deps: update example}" '{
      state: "open", draft: false, title: $title, user: {login: $user},
      head: {sha: $head, ref: $branch, repo: {full_name: $repo}},
      base: {ref: "main", sha: $base}
    }'
    ;;
  "api repos/${GH_REPO}/git/ref/heads/main")
    if [[ "${3:-}" == --jq ]]; then
      printf '%s\n' "${MOCK_MAIN_SHA}"
    else
      jq -n --arg sha "${MOCK_MAIN_SHA}" '{object: {sha: $sha}}'
    fi
    ;;
  'pr checks')
    jq -n --arg bucket "${MOCK_CHECK_BUCKET}" --arg gate "${MOCK_GATE:-All checks}" \
      '[{name: $gate, bucket: $bucket}, {name: "Go", bucket: $bucket}, {name: "Changelog", bucket: "skipping"}]'
    ;;
  'api -X')
    if [[ -n "${MOCK_CONFLICT:-}" ]]; then
      echo 'gh: Merge conflict (HTTP 409)' >&2
      exit 1
    fi
    printf 'refresh as %s: %s\n' "${GH_TOKEN}" "$*" >>"${MOCK_MERGES}"
    ;;
  "api repos/${GH_REPO}/pulls?state=open&per_page=100")
    printf '7\tdependabot/go_modules/example\t%s\n8\tdependabot/npm/current\tcurrent\n' "${MOCK_PR_HEAD}"
    ;;
  "api repos/${GH_REPO}/compare/${MOCK_PR_HEAD}...${MOCK_MAIN_SHA}")
    echo ahead
    ;;
  "api repos/${GH_REPO}/compare/current...${MOCK_MAIN_SHA}")
    echo identical
    ;;
  'pr review')
    printf 'review as %s\n' "${GH_TOKEN}" >>"${MOCK_MERGES}"
    ;;
  'pr merge')
    printf 'merge as %s: %s\n' "${GH_TOKEN}" "$*" >>"${MOCK_MERGES}"
    ;;
  *)
    printf 'unexpected gh command: %s\n' "$*" >&2
    exit 1
    ;;
esac
MOCK
chmod +x "${tmp}/bin/gh"

head_sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
base_sha=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
export GH_REPO=netspeedy/cctx RUN_ID=42 RUN_HEAD_SHA="${head_sha}" RUN_BASE_SHA="${base_sha}" PR_NUMBER=7
export MOCK_RUN_HEAD="${head_sha}" MOCK_RUN_BASE="${base_sha}" MOCK_PR_HEAD="${head_sha}"
export MOCK_PR_BASE="${base_sha}" MOCK_PR_USER='dependabot[bot]' MOCK_MAIN_SHA="${base_sha}"
export MOCK_CHECK_BUCKET=pass MOCK_MERGES="${tmp}/merges"
export PATH="${tmp}/bin:${PATH}" GH_TOKEN=workflow-token
unset AUTOMATION_AUTOMERGE_TOKEN

script="$(dirname "${BASH_SOURCE[0]}")/merge-when-green.sh"

bash "${script}" >"${tmp}/output"
grep -q -- "--match-head-commit ${head_sha}" "${tmp}/merges"
grep -q -- '--squash' "${tmp}/merges"
grep -q '^merge as workflow-token' "${tmp}/merges"
grep -q 'AUTOMATION_AUTOMERGE_TOKEN is not set' "${tmp}/output"

: >"${tmp}/merges"
AUTOMATION_AUTOMERGE_TOKEN=automerge-token bash "${script}" >"${tmp}/output"
test "$(cut -d: -f1 "${tmp}/merges")" = "$(printf 'review as automerge-token\nmerge as automerge-token')"
grep -q -- '--body Dependabot proposed this update' "${tmp}/merges"
if grep -q 'is not set' "${tmp}/output"; then echo 'warned with the automerge token set' >&2; exit 1; fi

: >"${tmp}/merges"
MOCK_MAIN_SHA=cccccccccccccccccccccccccccccccccccccccc bash "${script}" >"${tmp}/output"
grep -q "without AUTOMATION_AUTOMERGE_TOKEN it can't be brought up to date" "${tmp}/output"
test ! -s "${tmp}/merges"

refresh="refresh as automerge-token: api -X POST repos/${GH_REPO}/merges -f base=dependabot/go_modules/example -f head=main"
refresh="${refresh} -f commit_message=Merge main into dependabot/go_modules/example [dependabot skip]"
MOCK_MAIN_SHA=cccccccccccccccccccccccccccccccccccccccc AUTOMATION_AUTOMERGE_TOKEN=automerge-token \
  bash "${script}" >"${tmp}/output"
grep -q 'Merged main into dependabot/go_modules/example' "${tmp}/output"
test "$(cat "${tmp}/merges")" = "${refresh}"
: >"${tmp}/merges"

MOCK_MAIN_SHA=cccccccccccccccccccccccccccccccccccccccc AUTOMATION_AUTOMERGE_TOKEN=automerge-token MOCK_CONFLICT=1 \
  bash "${script}" >"${tmp}/output"
grep -q 'Dependabot rebases a conflicting update itself' "${tmp}/output"
test ! -s "${tmp}/merges"

# The daily sweep refreshes only the pull requests behind main.
MOCK_MAIN_SHA=cccccccccccccccccccccccccccccccccccccccc AUTOMATION_AUTOMERGE_TOKEN=automerge-token \
  bash "$(dirname "${BASH_SOURCE[0]}")/refresh-stale.sh" >"${tmp}/output"
grep -q '^#8 is up to date with main' "${tmp}/output"
test "$(cat "${tmp}/merges")" = "${refresh}"
: >"${tmp}/merges"

MOCK_PR_USER=someone bash "${script}" >"${tmp}/output"
grep -q 'no longer the current automated update' "${tmp}/output"
test ! -s "${tmp}/merges"

MOCK_CHECK_BUCKET=fail bash "${script}" >"${tmp}/output"
grep -q 'checks are not all passing' "${tmp}/output"
test ! -s "${tmp}/merges"

MOCK_GATE=Workflows bash "${script}" >"${tmp}/output"
grep -q 'checks are not all passing' "${tmp}/output"
test ! -s "${tmp}/merges"

MOCK_RUN_HEAD=dddddddddddddddddddddddddddddddddddddddd bash "${script}" >"${tmp}/output"
grep -q 'successful run does not match' "${tmp}/output"
test ! -s "${tmp}/merges"

# The build tooling refresh, which netspeedybot opens on an automation/ branch.
# netspeedybot can't approve its own pull request, so the workflow token does.
export MOCK_PR_BRANCH=automation/refresh-go-toolchain
MOCK_PR_USER=netspeedybot MOCK_PR_TITLE='build: refresh build tooling pins' AUTOMATION_AUTOMERGE_TOKEN=automerge-token \
  bash "${script}" >"${tmp}/output"
test "$(cut -d: -f1 "${tmp}/merges")" = "$(printf 'review as workflow-token\nmerge as automerge-token')"
grep -q -- "--subject build: refresh build tooling pins --body This repository's automation proposed this update" "${tmp}/merges"
: >"${tmp}/merges"

MOCK_PR_USER=netspeedybot MOCK_MAIN_SHA=cccccccccccccccccccccccccccccccccccccccc AUTOMATION_AUTOMERGE_TOKEN=automerge-token \
  bash "${script}" >"${tmp}/output"
grep -q 'the next run of the workflow that opened it brings it up to date' "${tmp}/output"
test ! -s "${tmp}/merges"

MOCK_PR_USER=someone AUTOMATION_AUTOMERGE_TOKEN=automerge-token bash "${script}" >"${tmp}/output"
grep -q 'no longer the current automated update' "${tmp}/output"
test ! -s "${tmp}/merges"

MOCK_PR_USER=netspeedybot MOCK_PR_BRANCH=feature/automation/something AUTOMATION_AUTOMERGE_TOKEN=automerge-token \
  bash "${script}" >"${tmp}/output"
grep -q 'no longer the current automated update' "${tmp}/output"
test ! -s "${tmp}/merges"

echo 'automated update merge guards: passed'
