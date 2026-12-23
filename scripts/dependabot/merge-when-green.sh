#!/usr/bin/env bash
set -euo pipefail

if [[ -z "${PR_NUMBER:-}" || -z "${RUN_BASE_SHA:-}" ]]; then
  echo 'No associated pull request; nothing to merge.'
  exit 0
fi

: "${GH_REPO:?}"
: "${RUN_ID:?}"
: "${RUN_HEAD_SHA:?}"

if [[ ! "${PR_NUMBER}" =~ ^[0-9]+$ || ! "${RUN_ID}" =~ ^[0-9]+$ ||
      ! "${RUN_HEAD_SHA}" =~ ^[0-9a-f]{40}$ || ! "${RUN_BASE_SHA}" =~ ^[0-9a-f]{40}$ ]]; then
  echo 'Unexpected workflow run identifiers; nothing to merge.'
  exit 0
fi

run="$(gh api "repos/${GH_REPO}/actions/runs/${RUN_ID}")"
if ! jq -e --arg head "${RUN_HEAD_SHA}" --arg base "${RUN_BASE_SHA}" \
    --argjson number "${PR_NUMBER}" \
    '.event == "pull_request" and .head_sha == $head and
     any(.pull_requests[]; .number == $number and .head.sha == $head and .base.sha == $base)' \
    >/dev/null <<<"${run}"; then
  echo 'The run does not match this pull request; nothing to merge.'
  exit 0
fi

pr="$(gh api "repos/${GH_REPO}/pulls/${PR_NUMBER}")"
if ! jq -e --arg repo "${GH_REPO}" --arg head "${RUN_HEAD_SHA}" \
    '.state == "open" and (.draft | not) and
     (.user.login == "dependabot[bot]" or ((.user.login == "netspeedybot" or .user.login == "netspeedy[bot]") and (.head.ref | startswith("automation/")))) and
     .head.repo.full_name == $repo and .head.sha == $head and .base.ref == "main"' >/dev/null <<<"${pr}"; then
  echo 'The pull request is no longer the current automated update; nothing to merge.'
  exit 0
fi
author="$(jq -r '.user.login' <<<"${pr}")"

# The workflow's last step raises an issue for each problem recorded here (automated-pr-issue.sh),
# and says the problem in the log and summary.
problem() {
  printf '#%s: %s\n' "${PR_NUMBER}" "$1" >>"${RUNNER_TEMP:?}/merge-sweep-problems"
  printf '#%s: %s\n' "${PR_NUMBER}" "$1" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
  echo "::error::#${PR_NUMBER}: $(printf '%s' "$1" | sed 's/%/%25/g')"
}

# A run that didn't pass is never merged. It's reported once it's the newest run of its workflow for
# this head and no run for the head passed or is still going.
if ! jq -e '.status == "completed" and .conclusion == "success"' >/dev/null <<<"${run}"; then
  said="$(jq -r '{failure: "failed", timed_out: "timed out", startup_failure: "failed to start",
    action_required: "is waiting for approval", cancelled: "was cancelled"}[.conclusion // ""] // empty' <<<"${run}")"
  runs="$(gh api "repos/${GH_REPO}/actions/runs?head_sha=${RUN_HEAD_SHA}&event=pull_request&per_page=100")"
  if [[ -z "${said}" ]] || ! jq -e --argjson run "${run}" \
      '[.workflow_runs[] | select(.workflow_id == $run.workflow_id)] |
       all(.[]; .status == "completed" and .conclusion != "success") and max_by(.id).id == $run.id' \
      >/dev/null <<<"${runs}"; then
    echo "Nothing to merge or report: the run didn't fail, or another run for this head decides it."
    exit 0
  fi
  problem "$(jq -r '.name' <<<"${run}") ${said} on its current head ${RUN_HEAD_SHA:0:7}, so it isn't merged: $(jq -r '.html_url' <<<"${run}")"
  exit 1
fi

if ! jq -e --arg base "${RUN_BASE_SHA}" '.base.sha == $base' >/dev/null <<<"${pr}"; then
  echo 'The pull request is no longer the current automated update; nothing to merge.'
  exit 0
fi

# A pull request CI tested against an older main is never merged, so a stale Dependabot branch gets
# main merged into it (refresh-from-main.sh) and runs CI again.
bring_up_to_date() {
  if [[ "${author}" != 'dependabot[bot]' ]]; then
    echo 'Main moved since CI tested this pull request; the next run of the workflow that opened it brings it up to date.'
    return
  fi
  bash "$(dirname "${BASH_SOURCE[0]}")/refresh-from-main.sh" "$(jq -r '.head.ref' <<<"${pr}")"
}

main_sha="$(gh api "repos/${GH_REPO}/git/ref/heads/main" --jq '.object.sha')"
if [[ "${main_sha}" != "${RUN_BASE_SHA}" ]]; then
  bring_up_to_date
  exit 0
fi

# Jobs a change doesn't need are skipped; "All checks" passes only when every
# job it does need passed.
if ! checks="$(gh pr checks "${PR_NUMBER}" -R "${GH_REPO}" --json name,bucket)" ||
   ! jq -e 'any(.[]; .name == "All checks" and .bucket == "pass") and
     all(.[]; .bucket == "pass" or .bucket == "skipping")' >/dev/null <<<"${checks}"; then
  echo 'Pull request checks are not all passing; nothing to merge.'
  exit 0
fi

title="$(jq -r '.title' <<<"${pr}")"
conventional='^(build|ci|deps|test|chore|fix)(\([^)]*\))?:[[:space:]]'
if [[ ! "${title}" =~ ${conventional} ]]; then
  echo 'Pull request title is not a conventional dependency update; nothing to merge.'
  exit 0
fi

# A squash merge makes every commit on the branch the opener's, so a person's commit pushed onto a
# bot's branch would reach main as the bot's.
check=0
verdict="$(bash "$(dirname "${BASH_SOURCE[0]}")/../release/automated-pr.sh" "${RUN_BASE_SHA}" "${RUN_HEAD_SHA}" 2>&1)" ||
  check=$?
if ((check > 1)); then
  problem "Couldn't check its commits, so it isn't merged: ${verdict}"
  exit 1
fi
printf '#%s\n' "${PR_NUMBER}" >>"${RUNNER_TEMP:?}/merge-sweep-clean"
if ((check == 1)); then
  echo "#${PR_NUMBER} is left for a person to review and merge: ${verdict}"
  printf '#%s is left for a person to review and merge: %s\n' "${PR_NUMBER}" "${verdict}" >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit 0
fi

if [[ "${DRY_RUN:-0}" == 1 ]]; then
  echo "Would merge #${PR_NUMBER} at ${RUN_HEAD_SHA} into ${RUN_BASE_SHA}."
  exit 0
fi

current_main="$(gh api "repos/${GH_REPO}/git/ref/heads/main" --jq '.object.sha')"
if [[ "${current_main}" != "${RUN_BASE_SHA}" ]]; then
  bring_up_to_date
  exit 0
fi

workflow_token="${GH_TOKEN:-}"

# A merge made with GITHUB_TOKEN starts no workflow on main, so Build and
# Validate wouldn't run there and nothing would be released.
if [[ -n "${AUTOMATION_AUTOMERGE_TOKEN:-}" ]]; then
  export GH_TOKEN="${AUTOMATION_AUTOMERGE_TOKEN}"
else
  echo '::warning::AUTOMATION_AUTOMERGE_TOKEN is not set, so this merges with GITHUB_TOKEN and starts no workflow on main.'
fi

# The automation can't approve a pull request it opened, so the workflow's own
# token approves those.
proposer='Dependabot'
reviewer="${GH_TOKEN}"
if [[ "${author}" == netspeedybot || "${author}" == "netspeedy[bot]" ]]; then
  proposer="This repository's automation"
  reviewer="${workflow_token}"
fi
if ! approval="$(GH_TOKEN="${reviewer}" gh pr review "${PR_NUMBER}" -R "${GH_REPO}" --approve \
    --body "Approved automatically: all pull request checks passed against main at ${RUN_BASE_SHA}." 2>&1)" &&
  # A repository that doesn't let GITHUB_TOKEN approve pull requests is set up that way.
  ! grep -Fq 'GitHub Actions is not permitted to approve pull requests' <<<"${approval}"; then
  problem "Couldn't approve it before merging: $(tail -n1 <<<"${approval}")"
fi

# A squash merge is authored by whoever opened the pull request, which the
# bots-only release check matches.

merge_args=("${PR_NUMBER}" -R "${GH_REPO}" --squash --delete-branch
  --match-head-commit "${RUN_HEAD_SHA}" --subject "${title}"
  --body "${proposer} proposed this update. All pull request checks passed against main at ${RUN_BASE_SHA}.")

# On a refusal, logs what GitHub said and keeps it in merge_output.
merge_once() {
  if merge_output="$(gh pr merge "${merge_args[@]}" 2>&1)"; then
    echo "#${PR_NUMBER} merged."
    return 0
  fi
  printf 'GitHub refused to merge #%s:\n%s\n' "${PR_NUMBER}" "$(printf '%s\n' "${merge_output}" | sed 's/^/  /')"
  return 1
}

# GitHub refuses a merge while it recomputes mergeability after another one moves main, so a
# refusal is judged by the pull request's state once that has settled.
classify_refusal() {
  local view='' state merged mergeable mergeable_state head current
  for _ in 1 2 3 4 5 6; do
    sleep 5
    if ! view="$(gh api "repos/${GH_REPO}/pulls/${PR_NUMBER}" 2>&1)"; then
      printf 'Could not read #%s back: %s\n' "${PR_NUMBER}" "$(printf '%s' "${view}" | tail -n1)"
      view=''
    elif jq -e '.state != "open" or .mergeable != null' >/dev/null 2>&1 <<<"${view}"; then
      break
    fi
  done
  if ! jq -e . >/dev/null 2>&1 <<<"${view}"; then
    view='{}'
  fi
  state="$(jq -r '.state // "unreadable"' <<<"${view}")"
  merged="$(jq -r '.merged // false' <<<"${view}")"
  mergeable="$(jq -r 'if .mergeable == null then "unknown" else .mergeable end' <<<"${view}")"
  mergeable_state="$(jq -r '.mergeable_state // "unknown"' <<<"${view}")"
  head="$(jq -r '.head.sha // ""' <<<"${view}")"
  current="$(gh api "repos/${GH_REPO}/git/ref/heads/main" --jq '.object.sha' 2>/dev/null)" || current=''

  if [[ "${merged}" == true ]]; then
    refusal=merged
    refusal_reason='The pull request is merged.'
  elif [[ "${state}" == open && "${head}" != "${RUN_HEAD_SHA}" ]]; then
    refusal=deferred
    refusal_reason='Its head moved after CI; the run for the new head merges it.'
  elif [[ "${state}" == open && -n "${current}" && "${current}" != "${RUN_BASE_SHA}" ]]; then
    refusal=stale
    refusal_reason='Main moved since CI tested it.'
  elif [[ "${state}" == open && ( "${mergeable}" == false || "${mergeable_state}" == dirty || "${mergeable_state}" == behind ) ]]; then
    refusal=stale
    refusal_reason='It needs main merged in.'
  elif [[ "${state}" == open && "${mergeable}" == true ]]; then
    refusal=retry
    refusal_reason=''
  else
    refusal=failed
    refusal_reason="The pull request is ${state} (mergeable ${mergeable}, ${mergeable_state})."
  fi
}

if merge_once; then
  exit 0
fi

classify_refusal
if [[ "${refusal}" == retry ]]; then
  if merge_once; then
    exit 0
  fi
  classify_refusal
  if [[ "${refusal}" == retry ]]; then
    refusal=failed
    refusal_reason='GitHub refused it twice while it was open and mergeable at the tested head.'
  fi
fi

said="GitHub said: $(printf '%s' "${merge_output}" | tail -n1)"
case "${refusal}" in
  merged | deferred)
    echo "#${PR_NUMBER} ${refusal}: ${refusal_reason} ${said}"
    ;;
  stale)
    echo "#${PR_NUMBER} deferred: ${refusal_reason} ${said}"
    bring_up_to_date
    ;;
  *)
    problem "${refusal_reason} ${said}"
    exit 1
    ;;
esac
