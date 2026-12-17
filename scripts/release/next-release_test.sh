#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
next="${here}/next-release.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir "${tmp}/bin" "${tmp}/repo"
install -m 755 "${here}/fake-gh.sh" "${tmp}/bin/gh"
export PATH="${tmp}/bin:${PATH}" GITHUB_REPOSITORY=netspeedy/example
cd "${tmp}/repo"
git init -q -b main
failed=0
n=0

commit() {
  n=$((n + 1))
  echo "${n}" >app
  git add -A
  git -c user.name=someone -c user.email=someone@example.com commit -q -m "$1"
}

# Dependabot's email, on a commit GitHub made and signed when bot is set.
dependabot() {
  n=$((n + 1))
  echo "${n}" >"bot-${n}"
  git add -A
  git -c user.name="dependabot[bot]" -c user.email="49699333+dependabot[bot]@users.noreply.github.com" commit -q -m "$1"
}

bot() {
  GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com dependabot "$1"
  gh sign HEAD
}

# expect NAME KEY=VALUE...: next-release.sh at HEAD prints each line given.
expect() {
  local name="$1" want got out
  shift
  out="$(bash "${next}")"
  for want in "$@"; do
    if ! grep -qxF -- "${want}" <<<"${out}"; then
      echo "FAIL: ${name}: wanted ${want}, got:"
      while IFS= read -r got; do
        echo "  ${got}"
      done <<<"${out}"
      failed=1
      return
    fi
  done
}

commit "fix: the first release"
git tag v1.26.0
expect "the release itself" release_required=false

bot "deps: bump something"
expect "a bot update" release_required=true next_tag=v1.26.1 bump=patch latest_candidate= candidate_required=true
git tag v1.26.1
bot "docs: release 1.26.1"
expect "the bot release's changelog commit" release_required=false
dependabot "deps: an update GitHub didn't make"
expect "Dependabot's email on a commit GitHub didn't make" next_tag=v1.27.0 bump=minor
git reset -q --hard HEAD^

commit "fix: a fix people made"
expect "a person's fix moves the minor" next_tag=v1.27.0 bump=minor latest_candidate= candidate_required=true
git tag v1.27.0-rc.1
commit "fix: another fix"
expect "a fix after the candidate" next_tag=v1.27.0 latest_candidate=v1.27.0-rc.1 candidate_required=true
git tag v1.27.0-rc.2
fixed=$(git rev-parse HEAD)
commit "docs: a note"
expect "a docs change after the candidate" next_tag=v1.27.0 latest_candidate=v1.27.0-rc.2 candidate_required=false

bot "deps: bump something else"
expect "a bot update behind a person's candidate" next_tag=v1.27.0 latest_candidate=v1.27.0-rc.2 candidate_required=true

# The line releases that update as 1.26.2 off main, which leaves main's base alone.
behind=$(git rev-parse HEAD)
git checkout -q -b release/v1.26 v1.26.1
bot "deps: bump something else"
git tag v1.26.2
bot "build: refresh the pinned tools"
expect "the line's next patch" previous_tag=v1.26.2 next_tag=v1.26.3 bump=patch
git update-ref refs/remotes/origin/main main
commit "fix: resolve a held update on the line"
git update-ref refs/remotes/origin/release/v1.26 release/v1.26
expect "a person's fix on the line" next_tag=v1.26.3 bump=patch
git checkout -q main
expect "a line's release on main" previous_tag=v1.26.1 next_tag=v1.27.0

# rc.3 is tagged while rc.2 is promoted, so 1.27.0 is released without the
# update, and promotion records it on main.
git tag v1.27.0-rc.3 "${behind}"
git tag v1.27.0 "${fixed}"
commit "docs: release 1.27.0"
expect "a candidate of a version already released" \
  release_required=true next_tag=v1.27.1 bump=patch latest_candidate= candidate_required=true

git tag v1.27.1-rc.1
commit "docs: another note"
expect "the next patch's candidate" next_tag=v1.27.1 latest_candidate=v1.27.1-rc.1 candidate_required=false

commit "feat: a feature"
expect "a feature after a patch's candidate" next_tag=v1.28.0 latest_candidate= candidate_required=true

commit "feat!: drop an option"
expect "a person's breaking change" next_tag=v2.0.0 bump=major

if [[ "${failed}" -ne 0 ]]; then
  exit 1
fi
echo "next release: ok"
