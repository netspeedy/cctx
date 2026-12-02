#!/usr/bin/env bash
# Check CHANGELOG.md before it becomes a release's notes.
#
# entries <since tag> <commit>
#   Fails when "## Unreleased" at <commit> holds no entries although a person made a
#   release-bearing change since <since tag>, so the release would go out with an empty section.
#   A release made only of automated updates may have none (automated-only.sh decides).
#
# placement <base> <head>
#   Fails when <head> adds lines to a release <base> already has, rather than under
#   "## Unreleased". That's what a branch made before a release does when it merges after it:
#   its entry lands in the released section. A change to nothing but the documentation, such as
#   promotion's own commit or a correction to a released section, may add to one.
#
# Usage: bash scripts/release/check-changelog.sh entries <since tag> <commit>
#        bash scripts/release/check-changelog.sh placement <base> <head>
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage="usage: $0 entries <since tag> <commit> | placement <base> <head>"

changelog() {
  git show "$1:CHANGELOG.md" 2>/dev/null || true
}

entries() {
  local since="$1" commit="$2" authors
  if changelog "${commit}" | awk '/^## / { u = $0 == "## Unreleased"; next } u && NF && !/^### / { found = 1 } END { exit !found }'; then
    echo "CHANGELOG.md has entries under Unreleased."
    return 0
  fi
  authors="$(bash "${here}/automated-only.sh" "${since}" "${commit}")"
  if grep -qx 'automated_only=true' <<<"${authors}"; then
    echo "Unreleased is empty, and every release-bearing change since ${since:-the start} is an automated update."
    return 0
  fi
  echo "::error::CHANGELOG.md has nothing under \"## Unreleased\" at ${commit}, but people made $(sed -n 's/^human_commits=//p' <<<"${authors}") release-bearing change(s) since ${since:-the start}. Write their entries there first, or the release goes out with an empty section."
  return 1
}

# Each line under a release's heading as "<heading><TAB><line>", sorted, so comm can count them.
released_lines() {
  changelog "$1" | awk '/^## / { h = $0; next } h != "" && h != "## Unreleased" && NF { print h "\t" $0 }' | LC_ALL=C sort
}

placement() {
  local base="$1" head="$2" paths added
  paths="$(git diff --name-only --no-renames "${base}" "${head}")"
  if ! grep -qx 'CHANGELOG.md' <<<"${paths}"; then
    return 0
  fi
  if ! grep -qvE '(\.md$|^docs/)' <<<"${paths}"; then
    echo "Only the documentation changes, so a released section may change."
    return 0
  fi
  added="$(LC_ALL=C comm -13 <(released_lines "${base}") <(released_lines "${head}"))"
  if [[ -z "${added}" ]]; then
    echo "CHANGELOG.md adds nothing to a released section."
    return 0
  fi
  while IFS=$'\t' read -r heading line; do
    echo "::error file=CHANGELOG.md::\"${line}\" is under \"${heading}\", which is already released. Move it under \"## Unreleased\"."
  done <<<"${added}"
  return 1
}

case "${1:-}" in
entries) entries "${2-}" "${3:?${usage}}" ;;
placement) placement "${2:?${usage}}" "${3:?${usage}}" ;;
*)
  echo "${usage}" >&2
  exit 2
  ;;
esac
