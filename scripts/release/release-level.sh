#!/usr/bin/env bash
# Print the highest release the commits in a revision range call for: 3 for a major, 2 for a
# minor, 1 for a patch and 0 for none.
#
# People move the minor and bots move the patch. A person's breaking change (type!: or a
# BREAKING CHANGE: footer) is a major and a person's feat:, fix:, deps: or build: a minor. The
# same commits from an automated account (the emails automated-only.sh trusts) are a patch, and
# nothing else (docs:, ci:, chore:, test: and the rest) needs a release.
#
# Usage: bash scripts/release/release-level.sh <revision range>
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <revision range>" >&2
  exit 2
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bots="$(sed -n 's/^[[:space:]]*automated\["\([^"]*\)"\] = 1$/\1/p' "${here}/automated-only.sh" | tr '\n' ' ')"

git log --format='%ae%x1f%s%n%b%x1e' "$1" | awk -v bots="${bots}" '
  BEGIN {
    RS = "\036"; level = 0
    count = split(bots, list, " ")
    for (i = 1; i <= count; i++) automated[list[i]] = 1
  }
  {
    sub(/^\n+/, "")
    split($0, parts, "\037")
    email = parts[1]
    message = substr($0, length(email) + 2)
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
    if (email in automated) {
      if (level < 1) {
        level = 1
      }
    } else if (breaking) {
      level = 3
    } else if (level < 2) {
      level = 2
    }
  }
  END { print level }
'
