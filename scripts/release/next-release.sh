#!/usr/bin/env bash
# Print the next stable release for HEAD, from the commits since the latest
# stable tag HEAD contains, as key=value lines: release_required, previous_tag,
# next_tag, bump and commit_count.
#
# People move the minor and bots move the patch. A person's breaking change
# (type!: or a BREAKING CHANGE: footer) makes it a major release, and a
# person's feat:, fix:, deps: or build: a minor one. When every such commit is
# an automated update (the accounts automated-only.sh trusts), it's a patch,
# numbered after every patch of that minor so far, release lines' included
# (release-line.sh). On a release line everything is a patch, a person's fix
# for a held update included. Nothing else (docs:, ci:, chore:, test: and the
# rest) needs a release.
#
# When a release is required it also prints latest_candidate, the newest
# candidate of next_tag after the latest stable tag that HEAD contains, and
# candidate_required, which is false when nothing after that candidate needs
# a release: the candidate already holds every change the release would. A
# candidate of a version that's already out, left when an older candidate of
# it was promoted, can never be promoted, so it doesn't count.
#
# Usage: bash scripts/release/next-release.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bots="$(sed -n 's/^[[:space:]]*automated\["\([^"]*\)"\] = 1$/\1/p' "${here}/automated-only.sh" | tr '\n' ' ')"

latest_tag="$(
  git tag --merged HEAD --list 'v*' --sort=-v:refname \
    | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' \
    | head -n1 || true
)"

if [ -n "${latest_tag}" ]; then
  commit_count="$(git rev-list --count "${latest_tag}..HEAD")"
else
  commit_count="$(git rev-list --count HEAD)"
fi

if [ "${commit_count}" -eq 0 ]; then
  cat <<EOF
release_required=false
previous_tag=${latest_tag}
next_tag=${latest_tag}
bump=none
commit_count=0
EOF
  exit 0
fi

# The highest bump the commits in a revision range call for: 3 major, 2 minor,
# 1 patch, 0 none.
release_level() {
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
}

if [ -n "${latest_tag}" ]; then
  bump_level="$(release_level "${latest_tag}..HEAD")"
else
  bump_level="$(release_level HEAD)"
fi
if [ "${bump_level}" -gt 1 ] && [ -n "$(bash "${here}/release-line.sh" root HEAD 2>/dev/null)" ]; then
  bump_level=1
fi

if [ -z "${latest_tag}" ]; then
  case "${bump_level}" in
    3|2)
      next_tag="v0.1.0"
      bump="minor"
      ;;
    1)
      next_tag="v0.0.1"
      bump="patch"
      ;;
    *)
      cat <<EOF
release_required=false
previous_tag=
next_tag=
bump=none
commit_count=${commit_count}
EOF
      exit 0
      ;;
  esac
else
  if [[ ! "${latest_tag}" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    echo "latest tag does not use v<major>.<minor>.<patch>: ${latest_tag}" >&2
    exit 1
  fi

  major="${BASH_REMATCH[1]}"
  minor="${BASH_REMATCH[2]}"
  patch="${BASH_REMATCH[3]}"

  case "${bump_level}" in
    3)
      major="$((major + 1))"
      minor=0
      patch=0
      bump="major"
      ;;
    2)
      minor="$((minor + 1))"
      patch=0
      bump="minor"
      ;;
    1)
      patch="$(
        git tag --list "v${major}.${minor}.*" \
          | sed -nE "s/^v${major}\.${minor}\.([0-9]+)$/\1/p" \
          | sort -n | tail -n1
      )"
      patch="$((patch + 1))"
      bump="patch"
      ;;
    *)
      cat <<EOF
release_required=false
previous_tag=${latest_tag}
next_tag=
bump=none
commit_count=${commit_count}
EOF
      exit 0
      ;;
  esac

  next_tag="v${major}.${minor}.${patch}"
fi

latest_candidate="$(git describe --tags --abbrev=0 --match "${next_tag}-rc.[0-9]*" HEAD 2>/dev/null || true)"
if [ -n "${latest_candidate}" ] && [ -n "${latest_tag}" ] &&
  { ! git merge-base --is-ancestor "${latest_tag}" "${latest_candidate}" ||
    [ "$(git rev-parse "${latest_tag}^{commit}")" = "$(git rev-parse "${latest_candidate}^{commit}")" ]; }; then
  latest_candidate=""
fi
candidate_required=true
if [ -n "${latest_candidate}" ] && [ "$(release_level "${latest_candidate}..HEAD")" -eq 0 ]; then
  candidate_required=false
fi

cat <<EOF
release_required=true
previous_tag=${latest_tag}
next_tag=${next_tag}
bump=${bump}
commit_count=${commit_count}
latest_candidate=${latest_candidate}
candidate_required=${candidate_required}
EOF
