#!/usr/bin/env bash
# Work out which Build and Validate jobs this run needs, as lines for
# GITHUB_OUTPUT: tree=<the checked-out tree> and <job>=true|false.
#
# A pull request needs the jobs for what it changes: the paths that differ
# between the merge commit GitHub checks out and main. A push to main needs the
# jobs for everything since the last commit main passed at, so a run that was
# cancelled or failed is made up for, less the jobs that the merged pull
# request's successful run already passed on exactly this tree. That run is
# found by the tested-tree status its last job writes on the pull request's
# head commit. A manual run, or a run this can't work out, needs every job.
#
# Needs GITHUB_EVENT_NAME, GITHUB_REF_NAME, GITHUB_REPOSITORY and, for a push,
# GH_TOKEN with actions, pull-requests and statuses read.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="${GITHUB_REPOSITORY:?}"
server="${GITHUB_SERVER_URL:-https://github.com}"
workflow=.github/workflows/build-and-validate.yml
commit="$(git rev-parse HEAD)"
tree="$(git rev-parse 'HEAD^{tree}')"

note() {
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then printf '%s\n' "$*" >>"${GITHUB_STEP_SUMMARY}"; fi
  printf '%s\n' "$*" >&2
}

warn() { printf '::warning::%s\n' "$*" >&2; }

# The job names each output stands for, as a run's jobs list them.
job_names() {
  case "$1" in
  go) echo Go ;;
  workflows) echo Workflows ;;
  changelog) echo Changelog ;;
  website) echo Website ;;
  esac
}

# The jobs that passed in successful pull request runs of this workflow on this
# exact tree, one name a line, and the runs as "run <id>" lines. Only a
# tested-tree status that a workflow wrote, naming this tree and a run of this
# repository, counts, and only if that run tested the pull request's head.
passed_on_this_tree() {
  local pulls head statuses runs run
  if ! pulls="$(gh api "repos/${repo}/commits/${commit}/pulls" </dev/null)"; then
    warn "Couldn't look up the pull request merged as ${commit}, so jobs it passed run again."
    return 0
  fi
  head="$(jq -r --arg commit "${commit}" --arg branch "${GITHUB_REF_NAME}" \
    '.[] | select(.merged_at != null and .merge_commit_sha == $commit and .base.ref == $branch) | .head.sha' \
    <<<"${pulls}" | head -n1)"
  [[ -n "${head}" ]] || return 0
  if ! statuses="$(gh api --paginate "repos/${repo}/commits/${head}/statuses?per_page=100" </dev/null)"; then
    warn "Couldn't read the tested-tree status on ${head}, so jobs its run passed run again."
    return 0
  fi
  runs="$(jq -r --arg tree "${tree}" --arg prefix "${server}/${repo}/actions/runs/" '
    .[] | select(.context == "tested-tree" and .state == "success" and .description == $tree and
      .creator.login == "github-actions[bot]" and (.target_url // "" | startswith($prefix))) |
    .target_url | ltrimstr($prefix) | (capture("^(?<id>[0-9]+)").id)?' <<<"${statuses}" | sort -u)"
  while read -r run; do
    [[ -n "${run}" ]] || continue
    gh api "repos/${repo}/actions/runs/${run}" </dev/null |
      jq -e --arg repo "${repo}" --arg workflow "${workflow}" --arg head "${head}" \
        '.event == "pull_request" and .conclusion == "success" and .path == $workflow and
         .head_repository.full_name == $repo and .head_sha == $head' >/dev/null || continue
    echo "run ${run}"
    gh api --paginate "repos/${repo}/actions/runs/${run}/jobs?per_page=100" \
      --jq '.jobs[] | select(.conclusion == "success") | .name' </dev/null || true
  done <<<"${runs}"
}

base=""
case "${GITHUB_EVENT_NAME:-}" in
pull_request)
  if git rev-parse -q --verify 'HEAD^2' >/dev/null; then
    base="$(git rev-parse 'HEAD^1')"
  fi
  ;;
push)
  # Jobs only ever skip paths that are unchanged since a commit where
  # everything passed, so main's own runs are measured from the last of those.
  last_green="$(gh api \
    "repos/${repo}/actions/workflows/${workflow##*/}/runs?branch=${GITHUB_REF_NAME:?}&event=push&status=success&per_page=1" \
    --jq '.workflow_runs[0].head_sha // empty')" || last_green=""
  if [[ -n "${last_green}" ]] && git merge-base --is-ancestor "${last_green}" HEAD 2>/dev/null; then
    base="${last_green}"
  fi
  ;;
esac

if [[ -n "${base}" ]]; then
  plan="$(git diff --name-only --no-renames "${base}" HEAD | bash "${here}/affected-jobs.sh")"
  note "Jobs for the changes since \`${base}\`."
else
  plan="$(bash "${here}/affected-jobs.sh" --all)"
  note "Every job runs: there's no earlier commit to measure this ${GITHUB_EVENT_NAME:-run} from."
fi

if [[ "${GITHUB_EVENT_NAME:-}" == push && -n "${base}" ]] && grep -q '=true$' <<<"${plan}"; then
  passed="$(passed_on_this_tree)"
  if [[ -n "${passed}" ]]; then
    covered=()
    updated=""
    while IFS='=' read -r job value; do
      names="$(job_names "${job}")"
      if [[ "${value}" == true ]] && ! grep -qvxF -f <(printf '%s\n' "${passed}") <<<"${names}"; then
        value=false
        covered+=("${job}")
      fi
      updated+="${job}=${value}"$'\n'
    done <<<"${plan}"
    plan="${updated%$'\n'}"
    if ((${#covered[@]} > 0)); then
      note "Already passed on this tree in pull request run $(sed -n 's/^run //p' <<<"${passed}" | paste -sd ' ' -): ${covered[*]}."
    fi
  fi
fi

echo "tree=${tree}"
printf '%s\n' "${plan}"
note "$(printf '%s\n' "${plan}" | sed 's/^/- /')"
