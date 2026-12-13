#!/usr/bin/env bash
# Release lines let bot updates out while a person's change waits for promotion on main. A line,
# release/vX.Y, is the last stable release vX.Y.Z with only the bot commits made since it
# cherry-picked on top, and it's released as vX.Y.Z+1, vX.Y.Z+2 and so on. People move the minor;
# bots move the patch, so the numbers never meet.
#
#   release-line.sh build [<main commit>]
#     Adds the bot commits since main's last stable release that its line doesn't have yet, in
#     order, committed by netspeedybot, and pushes the line to LINE_REMOTE when that's set. Prints
#     line=, root=, head=, picked=, pushed= and held=, the commit that didn't apply: it and every
#     bot commit after it wait. It prints line= alone when that release predates release lines,
#     because a line runs the workflows of the release it's built on.
#   release-line.sh accepts <commit>
#     Exits 0 when <commit> may be released: it's on main, or it's on its line and every commit
#     since the line's stable release was authored by an automated account and committed by
#     netspeedybot.
#   release-line.sh current <commit>
#     Exits 0 when <commit> is on main, or its line is built on main's last stable release, so a
#     line a promotion has overtaken releases nothing more.
#   release-line.sh root <commit>
#     Prints the stable release a line commit is built on, or nothing for a commit on main.
#   release-line.sh highest <tag>
#     Exits 0 when <tag> is the highest stable release, so nothing "latest" moves backwards.
#
# The automated accounts are the ones automated-only.sh trusts. Needs the whole history with tags,
# origin/main and the origin/release/* branches, which actions/checkout fetches with fetch-depth: 0.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
netspeedybot="45371234+netspeedybot@users.noreply.github.com"
bots="$(sed -n 's/^[[:space:]]*automated\["\([^"]*\)"\] = 1$/\1/p' "${here}/automated-only.sh")"
usage="usage: $0 build [<main commit>] | accepts <commit> | current <commit> | root <commit> | highest <tag>"

is_bot() {
  grep -qxF -- "$1" <<<"${bots}"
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

root_of() {
  local tag
  if on_main "$1"; then
    return 0
  fi
  while read -r tag; do
    if on_main "${tag}"; then
      echo "${tag}"
      return 0
    fi
  done < <(git tag --merged "$1" --list 'v*' --sort=-v:refname | stable_only)
}

line_of() {
  [[ "$1" =~ ^v([0-9]+)\.([0-9]+)\. ]]
  echo "release/v${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
}

accepts() {
  local commit root line foreign
  commit="$(git rev-parse --verify "$1^{commit}")"
  if on_main "${commit}"; then
    echo "${commit} is on main."
    return 0
  fi
  root="$(root_of "${commit}")"
  if [[ -z "${root}" ]]; then
    echo "::error::${commit} isn't on main or built on a stable release" >&2
    return 1
  fi
  line="$(line_of "${root}")"
  if ! git rev-parse -q --verify "refs/remotes/origin/${line}" >/dev/null ||
    ! git merge-base --is-ancestor "${commit}" "origin/${line}"; then
    echo "::error::${commit} isn't on main or ${line}" >&2
    return 1
  fi
  foreign="$(
    git log --format='%h%x1f%ae%x1f%ce%x1f%p' "${root}..${commit}" |
      while IFS=$'\x1f' read -r sha author committer parents; do
        if [[ "${parents}" == *" "* ]] || ! is_bot "${author}" || [[ "${committer}" != "${netspeedybot}" ]]; then
          echo "${sha}"
        fi
      done
  )"
  if [[ -n "${foreign}" ]]; then
    echo "::error::${line} has commits since ${root} that the release automation didn't make: ${foreign//$'\n'/ }" >&2
    return 1
  fi
  echo "${commit} is on ${line}, built on ${root}, with only automated updates since."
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
  local main root line head work sha author subject picked count=0 held="" held_subject="" pushed=false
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
  while IFS=$'\x1f' read -r sha author subject; do
    if ! is_bot "${author}" || [[ "${subject}" =~ ^(docs:\ release\ |chore\(release\)) ]] ||
      grep -qxF -- "${sha}" <<<"${picked}"; then
      continue
    fi
    wanted+=("${sha}")
  done < <(git log --reverse --first-parent --no-merges --format='%H%x1f%ae%x1f%s' "${root}..${main}")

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
    head="$(git -C "${work}/line" rev-parse HEAD)"
    if ((count > 0)) && [[ -n "${LINE_REMOTE:-}" ]]; then
      git -C "${work}/line" push -q "${LINE_REMOTE}" "HEAD:refs/heads/${line}"
      pushed=true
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

highest() {
  [[ "$1" == "$(git tag --list 'v*' --sort=-v:refname | stable_only | head -n1)" ]]
}

case "${1:-}" in
build) build "${2:-HEAD}" ;;
accepts) accepts "${2:?${usage}}" ;;
current) current "${2:?${usage}}" ;;
root) root_of "$(git rev-parse --verify "${2:?${usage}}^{commit}")" ;;
highest) highest "${2:?${usage}}" ;;
*)
  echo "${usage}" >&2
  exit 2
  ;;
esac
