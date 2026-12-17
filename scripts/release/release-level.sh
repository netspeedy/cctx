#!/usr/bin/env bash
# Print the highest release the commits in a revision range call for: 3 for a major, 2 for a
# minor, 1 for a patch and 0 for none.
#
# People move the minor and bots move the patch. A person's breaking change (type!: or a
# BREAKING CHANGE: footer) is a major and a person's feat:, fix:, deps: or build: a minor. The
# same commits when they're automated (automated-only.sh --commit, so it needs gh and GH_TOKEN)
# are a patch, and nothing else (docs:, ci:, chore:, test: and the rest) needs a release.
#
# Usage: bash scripts/release/release-level.sh <revision range>
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <revision range>" >&2
  exit 2
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Each release-bearing commit as "<commit> <1 when it's a breaking change, else 0>".
listed="$(git log --format='%H%x1f%s%n%b%x1e' "$1" | awk '
  BEGIN { RS = "\036" }
  {
    sub(/^\n+/, "")
    split($0, parts, "\037")
    commit = parts[1]
    message = substr($0, length(commit) + 2)
    line_count = split(message, lines, /\n/)
    subject = ""
    for (i = 1; i <= line_count; i++) {
      if (lines[i] != "") {
        subject = lines[i]
        break
      }
    }

    breaking = message ~ /BREAKING CHANGE:/ || subject ~ /^[[:alnum:]][[:alnum:]-]*(\([^)]+\))?!: /
    if (!breaking && subject !~ /^(feat|fix|deps|build)(\([^)]+\))?: /) {
      next
    }
    print commit, (breaking ? 1 : 0)
  }
')"

level=0
while read -r commit breaking; do
  if [ -z "${commit}" ]; then
    continue
  fi
  if bash "${here}/automated-only.sh" --commit "${commit}" </dev/null; then
    if [ "${level}" -lt 1 ]; then
      level=1
    fi
  elif [ "${breaking}" -eq 1 ]; then
    level=3
  elif [ "${level}" -lt 2 ]; then
    level=2
  fi
done <<<"${listed}"
echo "${level}"
