#!/usr/bin/env bash
# Print what to archive when a new release line starts, as key=value lines: line, the line it
# replaces (vX.Y); release, that line's last stable release, which the archive is attached to;
# and commit, the commit its docs are built from.
#
# The old line's docs stay current on main until the first commit that moves the minor or the
# major (release-level.sh), so they're built from the commit before it. Bot updates and commits
# that release nothing, such as a docs fix after the line's last patch, stay in. The old line's
# last release can be a patch on its release/vX.Y branch, so main is walked from the newest
# stable release on main instead.
#
# Usage: bash scripts/release/docs-archive-commit.sh <vX.Y.0>
set -euo pipefail

if [[ "$#" -ne 1 || ! "$1" =~ ^v[0-9]+\.[0-9]+\.0$ ]]; then
  echo "usage: $0 <vX.Y.0, the new line's first stable release>" >&2
  exit 2
fi
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
new="$1"

# The highest stable tag on stdin below the new release, in version order.
below_new() {
  { grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true; echo "${new}"; } |
    sort -uV |
    awk -v ref="${new}" '$0 == ref { print previous; exit } { previous = $0 }'
}

release="$(git tag --list 'v*' | below_new)"
start="$(git tag --merged "${new}" --list 'v*' | below_new)"
if [[ -z "${release}" || -z "${start}" ]]; then
  echo "${new} has no stable release on main before it, so there's no line to archive" >&2
  exit 1
fi

while read -r commit; do
  if [[ "$(bash "${here}/release-level.sh" "${commit}^..${commit}")" -ge 2 ]]; then
    printf 'line=%s\nrelease=%s\ncommit=%s\n' "${release%.*}" "${release}" "$(git rev-parse "${commit}^")"
    exit 0
  fi
done < <(git rev-list --reverse --first-parent "${start}..${new}")

echo "nothing between ${start} and ${new} moves the minor, so there's no commit to build the ${release%.*} docs from" >&2
exit 1
