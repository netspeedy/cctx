#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/docs-archive-commit.sh"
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

change() {
  local name="$1" email="$2" message="$3"
  n=$((n + 1))
  echo "${n}" >"file-${n}"
  git add -A
  git -c user.name="${name}" -c user.email="${email}" commit -q -m "${message}"
}

person() { change someone someone@example.com "$1"; }
bot() {
  GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com \
    change "dependabot[bot]" "49699333+dependabot[bot]@users.noreply.github.com" "$1"
  gh sign HEAD
}

# expect NAME TAG KEY=VALUE...: the script prints each line given for TAG.
expect() {
  local name="$1" tag="$2" want got out
  shift 2
  if ! out="$(bash "${script}" "${tag}" 2>&1)"; then
    echo "FAIL: ${name}: ${out}"
    failed=1
    return
  fi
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

# refuse NAME TAG: the script finds nothing to archive for TAG.
refuse() {
  local out
  if out="$(bash "${script}" "$2" 2>&1)"; then
    echo "FAIL: $1: wanted nothing to archive, got:"
    echo "${out}"
    failed=1
  fi
}

person "fix: the first release"
git tag v1.0.0
refuse "the first line" v1.0.0

bot "deps: bump something"
git tag v1.0.1
person "docs: a note after the line's last patch"
bot "deps!: a bot's breaking update"
v1_0_docs=$(git rev-parse HEAD)
person "fix: a person's fix"
git tag v1.1.0
expect "a person's fix starts the line" v1.1.0 line=v1.0 release=v1.0.1 commit="${v1_0_docs}"

# Before people moved the minor, a person's build: was a patch, so main is walked from the
# line's newest release on main, not its first.
person "build: released as a patch"
git tag v1.1.1
v1_1_docs=$(git rev-parse HEAD)
person "feat: a feature"
git checkout -q -b release/v1.1 v1.1.1
bot "deps: bump something on the line"
git tag v1.1.2
bot "deps: bump something else on the line"
git tag v1.1.3
git checkout -q main
bot "deps: bump something on main"
git tag v1.2.0
expect "an old line whose last release is on its release branch" v1.2.0 \
  line=v1.1 release=v1.1.3 commit="${v1_1_docs}"

person "docs: another note"
v1_2_docs=$(git rev-parse HEAD)
change "dependabot[bot]" someone@example.com "deps: bump something by hand"
git tag v1.3.0
expect "a person with a bot's name" v1.3.0 line=v1.2 release=v1.2.0 commit="${v1_2_docs}"

v1_3_docs=$(git rev-parse HEAD)
person "feat!: drop an option"
git tag v2.0.0
expect "a new major" v2.0.0 line=v1.3 release=v1.3.0 commit="${v1_3_docs}"

person "docs: nothing to release"
git tag v2.1.0
refuse "a line nothing started" v2.1.0

v2_1_docs=$(git rev-parse HEAD)
git checkout -q -b topic
person "fix: a fix on a branch"
git checkout -q main
git -c user.name=someone -c user.email=someone@example.com merge -q --no-ff -m "Merge branch 'topic'" topic
git tag v2.2.0
expect "a fix brought in by a merge commit" v2.2.0 line=v2.1 release=v2.1.0 commit="${v2_1_docs}"

expect "an older line's first release, run again" v1.1.0 line=v1.0 release=v1.0.1 commit="${v1_0_docs}"

if [[ "${failed}" -ne 0 ]]; then
  exit 1
fi
echo "docs archive commit: ok"
