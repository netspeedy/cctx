#!/usr/bin/env bash
# Commit a stable release's changelog section (changelog.sh) to main through
# GitHub's API with RELEASE_AUTOMATION_TOKEN (github-commit.sh), so GitHub signs
# it as the token's account, and try again on the new main if main moves first. The
# commit is made in a worktree of its own, so the checkout running this is left
# alone.
#
# Usage: bash scripts/release/commit-changelog.sh vX.Y.Z <release commit>
set -euo pipefail

usage="usage: $0 vX.Y.Z <release commit>"
tag="${1:?${usage}}"
commit="${2:?${usage}}"
: "${RELEASE_AUTOMATION_TOKEN:?}" "${GITHUB_REPOSITORY:?}"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
remote="https://x-access-token:${RELEASE_AUTOMATION_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"
work="$(mktemp -d)"
trap 'git worktree remove --force "${work}/main" >/dev/null 2>&1 || true; rm -rf "${work}"' EXIT

for attempt in 1 2 3 4 5; do
  git fetch -q "${remote}" +refs/heads/main:refs/remotes/origin/main
  if [[ -d "${work}/main" ]]; then
    git -C "${work}/main" checkout -q -f --detach origin/main
  else
    git worktree add -q --detach "${work}/main" origin/main
  fi
  (cd "${work}/main" && bash "${here}/changelog.sh" "${tag}" "${commit}")
  if git -C "${work}/main" diff --quiet -- CHANGELOG.md; then
    exit 0
  fi
  git -C "${work}/main" -c user.name="netspeedy[bot]" -c user.email="372500979+netspeedy[bot]@users.noreply.github.com" \
    commit -q -m "docs: release ${tag#v}" -- CHANGELOG.md
  status=0
  made="$(GH_TOKEN="${RELEASE_AUTOMATION_TOKEN}" bash "${here}/github-commit.sh" main \
    "$(git rev-parse origin/main)" "$(git -C "${work}/main" rev-parse HEAD)")" || status=$?
  if [[ "${status}" -eq 0 ]]; then
    echo "Recorded ${tag#v} in CHANGELOG.md on main as ${made}."
    exit 0
  elif [[ "${status}" -ne 3 ]]; then
    exit 1
  fi
  echo "main moved before the changelog reached it; trying again on the new main (${attempt})" >&2
  sleep "$((attempt * 5))"
done
echo "couldn't record ${tag} in CHANGELOG.md on main" >&2
exit 1
