#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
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
    if [[ -e "${MOCK_MERGES}.refused" && -n "${MOCK_PR_AFTER:-}" ]]; then
      head -n1 "${MOCK_PR_AFTER}"
      sed -i.bak 1d "${MOCK_PR_AFTER}"
      exit 0
    fi
    jq -n --arg head "${MOCK_PR_HEAD}" --arg base "${MOCK_PR_BASE}" --arg repo "${GH_REPO}" \
      --arg user "${MOCK_PR_USER}" --arg branch "${MOCK_PR_BRANCH:-dependabot/go_modules/example}" \
      --arg title "${MOCK_PR_TITLE:-deps: update example}" '{
      state: "open", draft: false, title: $title, user: {login: $user},
      head: {sha: $head, ref: $branch, repo: {full_name: $repo}},
      base: {ref: "main", sha: $base}
    }'
    ;;
  "api repos/${GH_REPO}/git/ref/heads/main")
    if [[ -e "${MOCK_MERGES}.refused" && -n "${MOCK_MAIN_AFTER:-}" ]]; then
      MOCK_MAIN_SHA="${MOCK_MAIN_AFTER}"
    fi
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
  "api repos/${GH_REPO}/compare/"*"?per_page=100")
    if [[ -n "${MOCK_COMPARE_DOWN:-}" ]]; then
      echo 'gh: Server Error (HTTP 502)' >&2
      exit 1
    fi
    range="${2#*/compare/}"
    range="${range%\?*}"
    git -C "${FAKE_GITHUB}" log --reverse --format='%H%x1f%ae%x1f%ce%x1f%s' "${range%%...*}..${range#*...}" |
      jq -Rn --rawfile signed "$(git -C "${FAKE_GITHUB}" rev-parse --absolute-git-dir)/fake-github-signed" '
        [inputs | split("\u001f") as $c | {
          sha: $c[0],
          commit: {author: {email: $c[1]}, committer: {email: $c[2]}, message: $c[3],
            verification: (if ($signed | split("\n") | index($c[0])) then {verified: true, reason: "valid"}
              else {verified: false, reason: "unsigned"} end)},
          committer: (if $c[2] == "noreply@github.com" then {login: "web-flow"} else null end)
        }] | {total_commits: length, commits: .}'
    ;;
  "api repos/${GH_REPO}/commits/"*)
    if [[ -n "${MOCK_COMMITS_DOWN:-}" ]]; then
      echo 'gh: Server Error (HTTP 502)' >&2
      exit 1
    fi
    exec bash "${FAKE_GH}" "$@"
    ;;
  'pr review')
    printf 'review as %s\n' "${GH_TOKEN}" >>"${MOCK_MERGES}"
    ;;
  'pr merge')
    printf 'merge as %s: %s\n' "${GH_TOKEN}" "$*" >>"${MOCK_MERGES}"
    if [[ -n "${MOCK_MERGE_RESULTS:-}" ]]; then
      result="$(head -n1 "${MOCK_MERGE_RESULTS}")"
      sed -i.bak 1d "${MOCK_MERGE_RESULTS}"
      if [[ "${result}" != ok ]]; then
        : >"${MOCK_MERGES}.refused"
        echo "${result}" >&2
        exit 1
      fi
    fi
    ;;
  *)
    printf 'unexpected gh command: %s\n' "$*" >&2
    exit 1
    ;;
esac
MOCK
chmod +x "${tmp}/bin/gh"
printf '#!/bin/sh\n' >"${tmp}/bin/sleep"
chmod +x "${tmp}/bin/sleep"

# GitHub, played by a local repository: Dependabot's commit and main merged into its branch are
# commits GitHub made and signed, and a person's commit on the branch is neither.
export FAKE_GITHUB="${tmp}/github.git" FAKE_GH="${here}/../release/fake-gh.sh"
git init -q --bare -b main "${FAKE_GITHUB}"
git -C "${FAKE_GITHUB}" config uploadpack.allowAnySHA1InWant true
git init -q -b main "${tmp}/work"
cd "${tmp}/work"
commit() {
  GIT_AUTHOR_NAME="$1" GIT_AUTHOR_EMAIL="$2" GIT_COMMITTER_NAME="$3" GIT_COMMITTER_EMAIL="$4" \
    git commit -q --allow-empty -m "$5"
  git rev-parse HEAD
}
base_sha="$(commit Someone someone@example.com Someone someone@example.com 'feat: add an example')"
git switch -q -c update
head_sha="$(commit 'dependabot[bot]' '49699333+dependabot[bot]@users.noreply.github.com' GitHub noreply@github.com \
  'deps: update example')"
person_sha="$(commit Someone someone@example.com Someone someone@example.com "fix: a person's change on the bot's branch")"
git switch -q main
moved_sha="$(commit Someone someone@example.com Someone someone@example.com 'feat: add another example')"
git switch -q -c refreshed "${head_sha}"
GIT_AUTHOR_NAME=netspeedybot GIT_AUTHOR_EMAIL=45371234+netspeedybot@users.noreply.github.com \
  GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com \
  git merge -q --no-ff -m 'Merge main into dependabot/go_modules/example [dependabot skip]' main
refreshed_sha="$(git rev-parse HEAD)"
git push -q "file://${FAKE_GITHUB}" "${base_sha}:refs/heads/main" "${person_sha}:refs/heads/update" \
  "${refreshed_sha}:refs/heads/refreshed"
bash "${FAKE_GH}" sign "${head_sha}"
bash "${FAKE_GH}" sign "${refreshed_sha}"
git clone -q --depth 1 "file://${FAKE_GITHUB}" "${tmp}/clone"
cd "${tmp}/clone"

export GH_REPO=netspeedy/cctx RUN_ID=42 RUN_HEAD_SHA="${head_sha}" RUN_BASE_SHA="${base_sha}" PR_NUMBER=7
export MOCK_RUN_HEAD="${head_sha}" MOCK_RUN_BASE="${base_sha}" MOCK_PR_HEAD="${head_sha}"
export MOCK_PR_BASE="${base_sha}" MOCK_PR_USER='dependabot[bot]' MOCK_MAIN_SHA="${base_sha}"
export MOCK_CHECK_BUCKET=pass MOCK_MERGES="${tmp}/merges"
export PATH="${tmp}/bin:${PATH}" GH_TOKEN=workflow-token
unset AUTOMATION_AUTOMERGE_TOKEN

script="${here}/merge-when-green.sh"

# A branch of nothing but Dependabot's commit merges, after the check fetched it.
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
  bash "${here}/refresh-stale.sh" >"${tmp}/output"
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

# A person's commit on a bot's branch would squash into main as the bot's, so the pull request is
# left for a person, naming the commit.
RUN_HEAD_SHA="${person_sha}" MOCK_RUN_HEAD="${person_sha}" MOCK_PR_HEAD="${person_sha}" \
  AUTOMATION_AUTOMERGE_TOKEN=automerge-token bash "${script}" >"${tmp}/output"
grep -q "^#7 is left for a person to review and merge: ${person_sha:0:7} (fix: a person's change on the bot's branch)" \
  "${tmp}/output"
if grep -q "${head_sha:0:7}" "${tmp}/output"; then echo "named Dependabot's own commit" >&2; exit 1; fi
test ! -s "${tmp}/merges"

# A commit GitHub can't give a verdict on counts as a person's, and so does a branch it can't list.
MOCK_COMMITS_DOWN=1 AUTOMATION_AUTOMERGE_TOKEN=automerge-token bash "${script}" >"${tmp}/output" 2>"${tmp}/errors"
grep -q "^#7 is left for a person to review and merge: ${head_sha:0:7} (deps: update example)" "${tmp}/output"
grep -q "Couldn't get GitHub's verdict on ${head_sha}" "${tmp}/errors"
test ! -s "${tmp}/merges"

MOCK_COMPARE_DOWN=1 AUTOMATION_AUTOMERGE_TOKEN=automerge-token bash "${script}" >"${tmp}/output"
grep -q '^#7 is left for a person to review and merge: Couldn.t list the commits' "${tmp}/output"
test ! -s "${tmp}/merges"

# Main merged into the branch by refresh-from-main.sh is GitHub's commit as well.
RUN_BASE_SHA="${moved_sha}" MOCK_RUN_BASE="${moved_sha}" MOCK_PR_BASE="${moved_sha}" MOCK_MAIN_SHA="${moved_sha}" \
  RUN_HEAD_SHA="${refreshed_sha}" MOCK_RUN_HEAD="${refreshed_sha}" MOCK_PR_HEAD="${refreshed_sha}" \
  AUTOMATION_AUTOMERGE_TOKEN=automerge-token bash "${script}" >"${tmp}/output"
grep -q -- "--match-head-commit ${refreshed_sha}" "${tmp}/merges"
: >"${tmp}/merges"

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

# GitHub refuses a merge while it recomputes mergeability after another merge moves main, so the
# script reads the pull request back and retries, defers or fails.
refused() {
  rm -f "${tmp}/merges.refused"
  printf '%s\n' "$@" >"${tmp}/results"
}
after() {
  jq -nc --arg state "$1" --argjson merged "$2" --argjson mergeable "$3" --arg head "${head_sha}" \
    '{state: $state, merged: $merged, mergeable: $mergeable, mergeable_state: "clean", head: {sha: $head}}'
}
race='GraphQL: Base branch was modified. Review and try the merge again. (mergePullRequest)'
denied='GraphQL: Resource not accessible by personal access token (mergePullRequest)'
export MOCK_MERGE_RESULTS="${tmp}/results" MOCK_PR_AFTER="${tmp}/after"

refused "${race}" ok
after open false true >"${tmp}/after"
AUTOMATION_AUTOMERGE_TOKEN=automerge-token bash "${script}" >"${tmp}/output"
test "$(grep -c '^merge as' "${tmp}/merges")" = 2
grep -q '^#7 merged\.$' "${tmp}/output"
: >"${tmp}/merges"

refused "${race}"
after closed true null >"${tmp}/after"
AUTOMATION_AUTOMERGE_TOKEN=automerge-token bash "${script}" >"${tmp}/output"
grep -q '^#7 merged: The pull request is merged\. GitHub said: GraphQL: Base branch was modified' "${tmp}/output"
: >"${tmp}/merges"

refused "${race}"
after open false true >"${tmp}/after"
MOCK_MAIN_AFTER=cccccccccccccccccccccccccccccccccccccccc AUTOMATION_AUTOMERGE_TOKEN=automerge-token \
  bash "${script}" >"${tmp}/output"
grep -q '^#7 deferred: Main moved since CI tested it\.' "${tmp}/output"
grep -q '^refresh as automerge-token' "${tmp}/merges"
: >"${tmp}/merges"

refused "${denied}" "${denied}"
{ after open false true; after open false true; } >"${tmp}/after"
if AUTOMATION_AUTOMERGE_TOKEN=automerge-token bash "${script}" >"${tmp}/output"; then
  echo 'a merge GitHub refused twice passed' >&2
  exit 1
fi
grep -q '^::error::#7 failed: GitHub refused it twice' "${tmp}/output"
grep -q 'Resource not accessible' "${tmp}/output"
: >"${tmp}/merges"
rm -f "${tmp}/merges.refused"
unset MOCK_MERGE_RESULTS MOCK_PR_AFTER

echo 'automated update merge guards: passed'
