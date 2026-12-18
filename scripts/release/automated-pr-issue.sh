#!/usr/bin/env bash
# Keep an issue open while a merge sweep can't check the commits on bot pull requests
# (automated-pr.sh exiting 2). A failed run is mailed only to the account that started it, which
# nobody reads, so the issue is how anyone hears about it.
#
# <checked> holds a "#<number>" line for each pull request whose commits were checked, and
# <errors> a "#<number>: <reason>" line for each whose commits couldn't be. Errors open the issue,
# or are added to the open one when it doesn't show them yet. With no errors, the issue closes
# once every pull request it names has been checked or is closed. Either file may be missing.
#
# It needs GH_TOKEN with issues: write, and GH_REPO or GITHUB_REPOSITORY.
#
# Usage: bash scripts/release/automated-pr-issue.sh <checked> <errors>
set -euo pipefail

if (($# != 2)); then
  echo "usage: $0 <checked> <errors>" >&2
  exit 2
fi
repo="${GH_REPO:-${GITHUB_REPOSITORY:?Set GH_REPO or GITHUB_REPOSITORY}}"
checked="$(cat "$1" 2>/dev/null || true)"
errors="$(cat "$2" 2>/dev/null || true)"
title="The merge sweep couldn't check bot PRs"
run=''
if [[ -n "${GITHUB_RUN_ID:-}" ]]; then
  run=" ([run](${GITHUB_SERVER_URL:-https://github.com}/${repo}/actions/runs/${GITHUB_RUN_ID}))"
fi

# The open issues with that title, oldest first.
open_issues() {
  gh api --paginate "repos/${repo}/issues?state=open&per_page=100" |
    jq -r --arg title "${title}" '.[] | select(.pull_request == null and .title == $title) | .number' |
    sort -n
}

# Everything the issue says.
shown() {
  gh api "repos/${repo}/issues/$1" --jq '.body // ""' &&
    gh api --paginate "repos/${repo}/issues/$1/comments" --jq '.[].body'
}

comment() {
  gh api "repos/${repo}/issues/$1/comments" -f body="$2" >/dev/null
}

close() {
  comment "$1" "$2"
  gh api -X PATCH "repos/${repo}/issues/$1" -f state=closed -f state_reason="$3" >/dev/null
}

issues="$(open_issues)"
issue="${issues%%$'\n'*}"

if [[ -n "${errors}" ]]; then
  lines="- ${errors//$'\n'/$'\n'- }"
  if [[ -z "${issue}" ]]; then
    created="$(gh api "repos/${repo}/issues" -f title="${title}" --jq .number \
      -f body="The merge sweep couldn't check every commit on these pull requests, so it hasn't merged them${run}. It closes this issue once each one has been checked or closed.

${lines}")"
    # Two runs can open it at once; the older issue stays.
    issues="$(open_issues)"
    issue="${issues%%$'\n'*}"
    if [[ "${issue}" == "${created}" ]]; then
      exit 0
    fi
    close "${created}" "Duplicate of #${issue}." not_planned
  fi
  text="$(shown "${issue}" | tr -d '\r')"
  new="$(grep -vxF -f <(printf '%s\n' "${text}") <<<"${lines}" || true)"
  if [[ -n "${new}" ]]; then
    comment "${issue}" "A later run couldn't check these${run}:

${new}"
  fi
  exit 0
fi

for issue in ${issues}; do
  named="$(shown "${issue}" | sed -n 's/^- #\([0-9][0-9]*\): .*/\1/p' | sort -un)"
  for pr in ${named}; do
    if ! grep -qx "#${pr}" <<<"${checked}"; then
      state="$(gh api "repos/${repo}/pulls/${pr}" --jq .state)"
      if [[ "${state}" == open ]]; then
        continue 2
      fi
    fi
  done
  close "${issue}" "Every pull request named here has now been checked or closed${run}." completed
done
