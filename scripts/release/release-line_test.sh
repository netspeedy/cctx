#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir "${tmp}/bin"
install -m 755 "${here}/fake-gh.sh" "${tmp}/bin/gh"
export PATH="${tmp}/bin:${PATH}" FAKE_GITHUB="${tmp}/origin.git" GITHUB_REPOSITORY=netspeedy/example
git init -q --bare -b main "${tmp}/origin.git"
git clone -q "${tmp}/origin.git" "${tmp}/work" 2>/dev/null
cd "${tmp}/work"
git checkout -q -b main
failed=0
line_script=scripts/release/release-line.sh
dependabot="49699333+dependabot[bot]@users.noreply.github.com"
netspeedybot="45371234+netspeedybot@users.noreply.github.com"
app="372500979+netspeedy[bot]@users.noreply.github.com"

change() {
  local email="$1" file="$2" message="$3"
  echo "${message}" >>"${file}"
  git add -A
  git -c user.name="${email%@*}" -c user.email="${email}" commit -q -m "${message}"
}

person() { change someone@example.com "$@"; }

# A Dependabot pull request squash-merged on GitHub, which GitHub commits and signs.
bot() {
  GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com change "${dependabot}" "$@"
  gh sign HEAD
}

# Dependabot's email on a commit GitHub didn't make, pushed straight to main.
forged() { change "${dependabot}" "$@"; }

publish() {
  git push -q origin main --tags
  git fetch -q origin
}

fail() {
  echo "FAIL: $1"
  failed=1
}

# expect NAME KEY=VALUE...: the last build printed each line given.
expect() {
  local name="$1" want
  shift
  for want in "$@"; do
    if ! grep -qxF -- "${want}" <<<"${out}"; then
      fail "${name}: wanted ${want}, got: ${out//$'\n'/ }"
      return
    fi
  done
}

build() {
  out="$(LINE_TOKEN=fake bash "${line_script}" build HEAD)"
  git fetch -q origin
}

person app "feat: start"
git tag v0.9.0
mkdir -p scripts/release
cp "${here}/release-line.sh" "${here}/automated-only.sh" "${here}/github-commit.sh" scripts/release/
person app "feat: add the release scripts"
bot deps "deps: bump a library"
publish
build
expect "a stable release from before release lines" line=

git tag v1.0.0
person app "feat: a feature people made"
bot deps "deps: bump another library"
change "${netspeedybot}" CHANGELOG.md "docs: release 1.0.0"
forged unsigned "deps: an update GitHub didn't make"
GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com forged unsigned "deps: an update GitHub didn't sign"
bot pins "build: refresh the pinned tools"
publish
build
expect "the first build" line=release/v1.0 root=v1.0.0 picked=2 pushed=true held=
if [[ "$(git log --format='%ae %ce' v1.0.0..origin/release/v1.0 | sort -u)" != "${netspeedybot} noreply@github.com" ]]; then
  fail "the line's commits weren't made through GitHub's API"
fi
if grep -q "GitHub didn't" <<<"$(git log --format=%s v1.0.0..origin/release/v1.0)"; then
  fail "an update GitHub didn't make and sign reached the line"
fi
if [[ "$(git show origin/release/v1.0:app)" != "$(git show v1.0.0:app)" ]]; then
  fail "the person's feature reached the line"
fi
if git show origin/release/v1.0:CHANGELOG.md >/dev/null 2>&1; then
  fail "the release automation's changelog commit reached the line"
fi

build
expect "a second build with nothing new" picked=0 pushed=false

bash "${line_script}" accepts origin/release/v1.0 >/dev/null || fail "the line isn't accepted"
[[ "$(bash "${line_script}" automated v1.0.0 origin/release/v1.0)" == $'automated_only=true\nhuman_commits=0' ]] ||
  fail "the line's own commits aren't automated"
bash "${line_script}" accepts main >/dev/null || fail "main isn't accepted"
bash "${line_script}" current origin/release/v1.0 2>/dev/null || fail "the line isn't current"
[[ "$(bash "${line_script}" root origin/release/v1.0)" == v1.0.0 ]] || fail "the line's root isn't v1.0.0"
[[ -z "$(bash "${line_script}" root main)" ]] || fail "main has a root"

line_head="$(git rev-parse origin/release/v1.0)"
git checkout -q -b forged origin/release/v1.0
person app "fix: made on the line by hand"
git push -q -f origin HEAD:release/v1.0
git fetch -q origin
bash "${line_script}" accepts origin/release/v1.0 >/dev/null || fail "a person's fix on the line isn't accepted"
if grep -qx automated_only=true <<<"$(bash "${line_script}" automated v1.0.0 origin/release/v1.0)"; then
  fail "a person's fix on the line would release by itself"
fi
git reset -q --hard "${line_head}"
git -c user.name=someone -c user.email=someone@example.com \
  -c author.name="dependabot[bot]" -c author.email="${dependabot}" commit -q --allow-empty -m "deps: committed by someone"
git push -q -f origin HEAD:release/v1.0
git fetch -q origin
if grep -qx automated_only=true <<<"$(bash "${line_script}" automated v1.0.0 origin/release/v1.0)"; then
  fail "a bot commit someone else committed would release by itself"
fi
git reset -q --hard "${line_head}"
GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com git -c user.name=netspeedybot -c user.email="${netspeedybot}" \
  commit -q --allow-empty -m "deps: named after GitHub but not signed"
git push -q -f origin HEAD:release/v1.0
git fetch -q origin
if grep -qx automated_only=true <<<"$(bash "${line_script}" automated v1.0.0 origin/release/v1.0)"; then
  fail "a commit naming GitHub as committer without its signature would release by itself"
fi
git reset -q --hard "${line_head}"
GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com git -c user.name="netspeedy[bot]" -c user.email="${app}" \
  commit -q --allow-empty -m "deps: made through GitHub's API with the netspeedy App's token"
gh sign HEAD
git push -q -f origin HEAD:release/v1.0
git fetch -q origin
[[ "$(bash "${line_script}" automated v1.0.0 origin/release/v1.0)" == $'automated_only=true\nhuman_commits=0' ]] ||
  fail "a commit GitHub made and signed for the netspeedy App doesn't release by itself"
git push -q -f origin "${line_head}:refs/heads/release/v1.0"
git fetch -q origin
git checkout -q main
if bash "${line_script}" accepts forged >/dev/null 2>&1; then
  fail "a commit on neither main nor the line is accepted"
fi

person shared "fix: a change people made to a shared file"
bot shared "deps: an update on top of it"
held="$(git rev-parse HEAD)"
bot deps "deps: an update after that"
publish
build
expect "an update that needs the person's change" picked=0 pushed=false "held=${held}"

git checkout -q -b resolve origin/release/v1.0
if git -c user.name=someone -c user.email=someone@example.com cherry-pick -x "${held}" >/dev/null 2>&1; then
  fail "the held update applied after all"
fi
git show "${held}:shared" >shared
git add shared
GIT_EDITOR=true git -c user.name=someone -c user.email=someone@example.com cherry-pick --continue >/dev/null
git push -q origin HEAD:release/v1.0
git checkout -q main
git fetch -q origin
build
expect "the updates after one a person resolved on the line" picked=1 pushed=true held=

git tag v1.0.1 origin/release/v1.0
git tag v1.1.0 main
publish
bash "${line_script}" highest v1.1.0 || fail "v1.1.0 isn't the highest"
if bash "${line_script}" highest v1.0.1; then
  fail "the line's v1.0.1 is the highest"
fi
if bash "${line_script}" current origin/release/v1.0 2>/dev/null; then
  fail "a line behind main's last stable release is current"
fi

if [[ "${failed}" -ne 0 ]]; then
  exit 1
fi
echo "release line: ok"
