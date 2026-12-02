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
    '.event == "pull_request" and .conclusion == "success" and .head_sha == $head and
     any(.pull_requests[]; .number == $number and .head.sha == $head and .base.sha == $base)' \
    >/dev/null <<<"${run}"; then
  echo 'The successful run does not match this pull request; nothing to merge.'
  exit 0
fi

pr="$(gh api "repos/${GH_REPO}/pulls/${PR_NUMBER}")"
if ! jq -e --arg repo "${GH_REPO}" --arg head "${RUN_HEAD_SHA}" --arg base "${RUN_BASE_SHA}" \
    '.state == "open" and (.draft | not) and
     (.user.login == "dependabot[bot]" or (.user.login == "netspeedybot" and (.head.ref | startswith("automation/")))) and
     .head.repo.full_name == $repo and .head.sha == $head and .base.ref == "main" and
     .base.sha == $base' >/dev/null <<<"${pr}"; then
  echo 'The pull request is no longer the current automated update; nothing to merge.'
  exit 0
fi
author="$(jq -r '.user.login' <<<"${pr}")"

# A pull request CI tested against an older main is never merged. Dependabot
# rebases only when its update conflicts, so without asking, it would wait for
# a fresh run forever. It takes commands only from accounts that can write to
# the repository, which GITHUB_TOKEN's bot can't do.
ask_for_rebase() {
  if [[ "${author}" != 'dependabot[bot]' ]]; then
    echo 'Main moved since CI tested this pull request; the next run of the workflow that opened it brings it up to date.'
    return
  fi
  if [[ -z "${AUTOMATION_AUTOMERGE_TOKEN:-}" ]]; then
    echo '::warning::Main moved since CI tested this pull request, and without AUTOMATION_AUTOMERGE_TOKEN Dependabot cannot be asked to rebase it.'
    return
  fi
  local tested_at asked_at
  tested_at="$(gh api "repos/${GH_REPO}/commits/${RUN_HEAD_SHA}" --jq '.commit.committer.date')"
  asked_at="$(gh api "repos/${GH_REPO}/issues/${PR_NUMBER}/comments" --paginate \
    --jq '[.[] | select(.body == "@dependabot rebase") | .created_at] | last // ""')"
  if [[ -n "${asked_at}" && "${asked_at}" > "${tested_at}" ]]; then
    echo 'Main moved since CI tested this pull request; a rebase is already requested.'
    return
  fi
  GH_TOKEN="${AUTOMATION_AUTOMERGE_TOKEN}" gh pr comment "${PR_NUMBER}" -R "${GH_REPO}" --body '@dependabot rebase'
  echo 'Main moved since CI tested this pull request; asked Dependabot to rebase it.'
}

main_sha="$(gh api "repos/${GH_REPO}/git/ref/heads/main" --jq '.object.sha')"
if [[ "${main_sha}" != "${RUN_BASE_SHA}" ]]; then
  ask_for_rebase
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

if [[ "${DRY_RUN:-0}" == 1 ]]; then
  echo "Would merge #${PR_NUMBER} at ${RUN_HEAD_SHA} into ${RUN_BASE_SHA}."
  exit 0
fi

current_main="$(gh api "repos/${GH_REPO}/git/ref/heads/main" --jq '.object.sha')"
if [[ "${current_main}" != "${RUN_BASE_SHA}" ]]; then
  ask_for_rebase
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

# netspeedybot can't approve a pull request it opened, so the workflow's own
# token approves those.
proposer='Dependabot'
reviewer="${GH_TOKEN}"
if [[ "${author}" == netspeedybot ]]; then
  proposer="This repository's automation"
  reviewer="${workflow_token}"
fi
if ! GH_TOKEN="${reviewer}" gh pr review "${PR_NUMBER}" -R "${GH_REPO}" --approve \
    --body "Approved automatically: all pull request checks passed against main at ${RUN_BASE_SHA}."; then
  echo '::warning::Could not approve the pull request; merging without an approval.'
fi

# A squash merge is authored by whoever opened the pull request, which the
# bots-only release check matches.
gh pr merge "${PR_NUMBER}" -R "${GH_REPO}" --squash --delete-branch \
  --match-head-commit "${RUN_HEAD_SHA}" --subject "${title}" \
  --body "${proposer} proposed this update. All pull request checks passed against main at ${RUN_BASE_SHA}."
