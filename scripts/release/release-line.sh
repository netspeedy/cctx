#!/usr/bin/env bash
# Release lines let bot updates out while a person's change waits for promotion on main. A line,
# release/vX.Y, is the last stable release vX.Y.Z with only the bot commits made since it
# cherry-picked on top, and it's released as vX.Y.Z+1, vX.Y.Z+2 and so on. People move the minor;
# bots move the patch, so the numbers never meet.
#
#   release-line.sh build [<main commit>]
#     Adds the automated commits since main's last stable release that its line doesn't have yet,
#     in order, and when LINE_TOKEN is set makes them on GitHub's copy of the line through its API
#     with that token (github-commit.sh), so GitHub signs them. Prints line=, root=, head=,
#     picked=, pushed= and held=, the commit that didn't apply: it and every bot commit after it
#     wait. It prints line= alone when that release predates release lines, because a line runs
#     the workflows of the release it's built on.
#   release-line.sh accepts <commit>
#     Exits 0 when <commit> may be released: it's on main, or on the line of a stable release
#     that's on main.
#   release-line.sh automated <since tag> <commit>
#     Prints automated_only=true when every commit in <since tag>..<commit> is automated, as
#     automated-only.sh --commit decides, so the line can release it by itself. A person's fix on
#     the line, such as resolving a held update with git cherry-pick -x, waits for a promotion
#     like any change a person makes. Also prints human_commits=.
#   release-line.sh current <commit>
#     Exits 0 when <commit> is on main, or its line is built on main's last stable release, so a
#     line a promotion has overtaken releases nothing more.
#   release-line.sh root <commit>
#     Prints the stable release a line commit is built on, or nothing for a commit on main.
#   release-line.sh highest <tag>
#     Exits 0 when <tag> is the highest stable release, so nothing "latest" moves backwards.
#
# Automated commits are the ones automated-only.sh --commit accepts, so it needs gh and GH_TOKEN.
# Needs the whole history with tags, origin/main and the origin/release/* branches, which
# actions/checkout fetches with fetch-depth: 0.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
netspeedybot="45371234+netspeedybot@users.noreply.github.com"
usage="usage: $0 build [<main commit>] | accepts <commit> | automated <since tag> <commit> | current <commit> | root <commit> | highest <tag>"

automated_commit() {
  bash "${here}/automated-only.sh" --commit "$1" </dev/null
}

stable_only() {
  grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true
}

# The highest stable release <commit> contains.
last_stable() {
  git tag --merged "$1" --list 'v*' --sort=-v:refname | stable_only | head -n1
}

on_main() {
  git merge-base --is-ancestor "$1" origin/main
}

# The newest stable release on main that <commit> contains, when <commit> is on that release's line.
root_of() {
  local tag line
  if on_main "$1"; then
    return 0
  fi
  while read -r tag; do
    if on_main "${tag}"; then
      line="$(line_of "${tag}")"
      if git rev-parse -q --verify "refs/remotes/origin/${line}" >/dev/null &&
        git merge-base --is-ancestor "$1" "origin/${line}"; then
        echo "${tag}"
      fi
      return 0
    fi
  done < <(git tag --merged "$1" --list 'v*' --sort=-v:refname | stable_only)
}

line_of() {
  [[ "$1" =~ ^v([0-9]+)\.([0-9]+)\. ]]
  echo "release/v${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
}

accepts() {
  local commit root
  commit="$(git rev-parse --verify "$1^{commit}")"
  if on_main "${commit}"; then
    echo "${commit} is on main."
    return 0
  fi
  root="$(root_of "${commit}")"
  if [[ -z "${root}" ]]; then
    echo "::error::${commit} isn't on main or the line of a stable release on main" >&2
    return 1
  fi
  echo "${commit} is on $(line_of "${root}"), built on ${root}."
}

automated() {
  local since="$1" commit="$2" people
  people="$(
    git log --format='%H%x1f%p' "${since}..${commit}" |
      while IFS=$'\x1f' read -r sha parents; do
        if [[ "${parents}" == *" "* ]] || ! automated_commit "${sha}"; then
          echo x
        fi
      done | wc -l | tr -d ' '
  )"
  if [[ "${people}" -eq 0 ]]; then
    echo "automated_only=true"
  else
    echo "automated_only=false"
  fi
  echo "human_commits=${people}"
}

current() {
  local commit root
  commit="$(git rev-parse --verify "$1^{commit}")"
  if on_main "${commit}"; then
    return 0
  fi
  root="$(root_of "${commit}")"
  if [[ -n "${root}" && "${root}" == "$(last_stable origin/main)" ]]; then
    return 0
  fi
  echo "${commit}'s line is built on ${root:-no stable release}, but main's last stable release is $(last_stable origin/main)." >&2
  return 1
}

build() {
  local main root line head work sha subject picked count=0 held="" held_subject="" pushed=false
  local -a wanted=()
  main="$(git rev-parse --verify "${1:-HEAD}^{commit}")"
  root="$(last_stable "${main}")"
  if [[ -z "${root}" ]] || ! git cat-file -e "${root}:scripts/release/release-line.sh" 2>/dev/null; then
    echo "line="
    return 0
  fi
  line="$(line_of "${root}")"
  head="$(git rev-parse "${root}^{commit}")"
  if git rev-parse -q --verify "refs/remotes/origin/${line}" >/dev/null; then
    head="$(git rev-parse "origin/${line}")"
  fi

  picked="$(git log --format=%B "${root}..${head}" | sed -n 's/^(cherry picked from commit \([0-9a-f]\{40\}\))$/\1/p')"
  while IFS=$'\x1f' read -r sha subject; do
    if [[ "${subject}" =~ ^(docs:\ release\ |chore\(release\)) ]] || grep -qxF -- "${sha}" <<<"${picked}" ||
      ! automated_commit "${sha}"; then
      continue
    fi
    wanted+=("${sha}")
  done < <(git log --reverse --first-parent --no-merges --format='%H%x1f%s' "${root}..${main}")

  if ((${#wanted[@]} > 0)); then
    work="$(mktemp -d)"
    git worktree add -q --detach "${work}/line" "${head}"
    for sha in "${wanted[@]}"; do
      if git -C "${work}/line" -c user.name=netspeedybot -c user.email="${netspeedybot}" \
        cherry-pick -x --allow-empty --keep-redundant-commits "${sha}" >/dev/null 2>&1; then
        count=$((count + 1))
      else
        git -C "${work}/line" cherry-pick --abort >/dev/null 2>&1 || true
        held="${sha}"
        held_subject="$(git log -1 --format=%s "${sha}")"
        break
      fi
    done
    if ((count > 0)) && [[ -n "${LINE_TOKEN:-}" ]]; then
      head="$(publish "${line}" "${head}" "$(git -C "${work}/line" rev-parse HEAD)")"
      pushed=true
    else
      head="$(git -C "${work}/line" rev-parse HEAD)"
    fi
    git worktree remove --force "${work}/line"
    rm -rf "${work}"
  fi

  cat <<EOF
line=${line}
root=${root}
head=${head}
picked=${count}
pushed=${pushed}
held=${held}
held_subject=${held_subject}
EOF
}

# Makes the commits <from>..<to> on GitHub's <line>, creating it at <from> when it isn't there,
# and prints the line's new head.
publish() {
  local line="$1" head="$2" sha
  if ! git rev-parse -q --verify "refs/remotes/origin/${line}" >/dev/null; then
    GH_TOKEN="${LINE_TOKEN}" gh api -X POST "repos/${GH_REPO:-${GITHUB_REPOSITORY:?}}/git/refs" \
      -f ref="refs/heads/${line}" -f sha="${head}" >/dev/null || return 1
  fi
  for sha in $(git rev-list --reverse "${head}..$3"); do
    head="$(GH_TOKEN="${LINE_TOKEN}" bash "${here}/github-commit.sh" "${line}" "${head}" "${sha}")" || return 1
  done
  echo "${head}"
}

highest() {
  [[ "$1" == "$(git tag --list 'v*' --sort=-v:refname | stable_only | head -n1)" ]]
}

case "${1:-}" in
build) build "${2:-HEAD}" ;;
accepts) accepts "${2:?${usage}}" ;;
automated) automated "${2:?${usage}}" "${3:?${usage}}" ;;
current) current "${2:?${usage}}" ;;
root) root_of "$(git rev-parse --verify "${2:?${usage}}^{commit}")" ;;
highest) highest "${2:?${usage}}" ;;
*)
  echo "${usage}" >&2
  exit 2
  ;;
esac
