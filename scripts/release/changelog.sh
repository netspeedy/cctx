#!/usr/bin/env bash
# Record a stable release in CHANGELOG.md: what "## Unreleased" held at the
# release's commit moves under "## [X.Y.Z] - DATE", and anything added to
# Unreleased since then stays where it is. It changes nothing when the release
# already has its heading.
#
# Entries are matched line by line, so an entry reworded after the release
# stays in Unreleased in its new words as well.
#
# Usage: bash scripts/release/changelog.sh vX.Y.Z <release commit> [<date>]
set -euo pipefail

usage="usage: $0 vX.Y.Z <release commit> [<date>]"
tag="${1:?${usage}}"
commit="${2:?${usage}}"
date="${3:-$(date -u +%Y-%m-%d)}"
if [[ ! "${tag}" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  echo "expected a stable release tag like v1.2.3, got: ${tag}" >&2
  exit 1
fi
version="${BASH_REMATCH[1]}"

if grep -Eq "^## \[?${version//./\\.}\]?( |$)" CHANGELOG.md; then
  echo "CHANGELOG.md already has ${version}"
  exit 0
fi
if ! grep -qx '## Unreleased' CHANGELOG.md; then
  echo "CHANGELOG.md has no \"## Unreleased\" section" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
# A release line's commit isn't on main, and its Unreleased is the release it's built on.
if git merge-base --is-ancestor "${commit}" HEAD; then
  git show "${commit}:CHANGELOG.md" | awk '/^## / { found = $0 == "## Unreleased"; next } found' >"${work}/released"
else
  : >"${work}/released"
fi

awk -v version="${version}" -v date="${date}" -v released="${work}/released" '
  function flush_section() {
    if (heading == "" && body == "") return
    if (body != "") kept = kept (heading == "" ? "" : heading "\n\n") body "\n"
    heading = ""; body = ""; blank = 0
  }
  # Prints the lines of text without blank lines at either end.
  function trimmed(text,   n, lines, i, first, last) {
    n = split(text, lines, "\n")
    first = 1; while (first <= n && lines[first] ~ /^[[:space:]]*$/) first++
    last = n; while (last >= first && lines[last] ~ /^[[:space:]]*$/) last--
    for (i = first; i <= last; i++) print lines[i]
    return last >= first
  }
  function finish() {
    flush_section()
    print "## Unreleased"
    print ""
    if (trimmed(kept)) print ""
    print "## [" version "] - " date
    print ""
    if (trimmed(notes)) print ""
    done = 1
  }
  BEGIN {
    while ((getline line < released) > 0) {
      notes = notes line "\n"
      if (line !~ /^[[:space:]]*$/ && line !~ /^### /) taken[line]++
    }
  }
  !in_unreleased && !done && $0 == "## Unreleased" { in_unreleased = 1; next }
  in_unreleased && /^## / { finish(); in_unreleased = 0 }
  in_unreleased {
    if ($0 ~ /^### /) { flush_section(); heading = $0; next }
    if ($0 ~ /^[[:space:]]*$/) { if (body != "") blank = 1; next }
    if (taken[$0] > 0) { taken[$0]--; next }
    if (blank) body = body "\n"
    body = body $0 "\n"; blank = 0
    next
  }
  { print }
  END { if (in_unreleased) finish() }
' CHANGELOG.md >"${work}/CHANGELOG.md"
cat "${work}/CHANGELOG.md" >CHANGELOG.md
echo "CHANGELOG.md records ${version} on ${date}"
