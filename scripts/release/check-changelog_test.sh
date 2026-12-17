#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="${here}/check-changelog.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir "${tmp}/bin" "${tmp}/repo"
install -m 755 "${here}/fake-gh.sh" "${tmp}/bin/gh"
export PATH="${tmp}/bin:${PATH}" GITHUB_REPOSITORY=netspeedy/example
cd "${tmp}/repo"
git init -q -b main
failed=0

commit() {
  local email="$1" subject="$2"
  git add -A
  git -c user.name=someone -c user.email="${email}" commit -q -m "${subject}"
}
person=someone@example.com
dependabot='49699333+dependabot[bot]@users.noreply.github.com'
netspeedybot=45371234+netspeedybot@users.noreply.github.com

expect() {
  local want="$1" name="$2" got=0
  shift 2
  bash "${check}" "$@" >/dev/null 2>&1 || got=$?
  if [[ "${want}" == pass && "${got}" -ne 0 ]] || [[ "${want}" == fail && "${got}" -eq 0 ]]; then
    echo "FAIL: ${name}: wanted ${want}, got exit ${got}"
    failed=1
  fi
}

printf '# Changelog\n\n## Unreleased\n\n## [1.0.0] - 2026-11-01\n\n### Fixed\n\n- An old fix.\n' >CHANGELOG.md
echo 1 >app
commit "${person}" "fix: the first release"
git tag v1.0.0
printf '# Changelog\n\n## Unreleased\n\n### Added\n\n- A feature.\n\n## [1.0.0] - 2026-11-01\n\n### Fixed\n\n- An old fix.\n' >CHANGELOG.md
echo 2 >app
commit "${person}" "feat: a feature"
git tag v1.1.0-rc.1
before=$(git rev-parse HEAD)

# Branches made before 1.1.0 is released, which add their entries under Unreleased.
git switch -q -c appended
printf '# Changelog\n\n## Unreleased\n\n### Added\n\n- A feature.\n- Another feature.\n\n## [1.0.0] - 2026-11-01\n\n### Fixed\n\n- An old fix.\n' >CHANGELOG.md
echo 4 >feature
commit "${person}" "feat: another feature"
appended=$(git rev-parse HEAD)
git switch -q -c late "${before}"
printf '# Changelog\n\n## Unreleased\n\n### Added\n\n- A feature.\n\n### Fixed\n\n- A late fix.\n\n## [1.0.0] - 2026-11-01\n\n### Fixed\n\n- An old fix.\n' >CHANGELOG.md
echo 3 >other
commit "${person}" "fix: a late fix"
late=$(git rev-parse HEAD)
git switch -q main

git tag v1.1.0 v1.1.0-rc.1
printf '# Changelog\n\n## Unreleased\n\n## [1.1.0] - 2026-11-02\n\n### Added\n\n- A feature.\n\n## [1.0.0] - 2026-11-01\n\n### Fixed\n\n- An old fix.\n' >CHANGELOG.md
commit "${netspeedybot}" "docs: release 1.1.0"
released=$(git rev-parse HEAD)
expect pass "promotion's own commit" placement "${before}" "${released}"
expect pass "a feature's candidate" entries v1.0.0 v1.1.0-rc.1

# GitHub tests the pull request as merged onto main, where Git puts its entry under 1.1.0.
merged=$(git -c user.name=someone -c user.email="${person}" commit-tree -p "${released}" -p "${late}" -m merge "$(git merge-tree --write-tree "${released}" "${late}")")
expect fail "an entry merged into a released section" placement "${released}" "${merged}"
squashed=$(git -c user.name=someone -c user.email="${person}" commit-tree -p "${released}" -m "fix: a late fix (#2)" "$(git rev-parse "${merged}^{tree}")")
expect fail "a candidate whose entry isn't under Unreleased" entries v1.1.0 "${squashed}"

# Green before the release, merged after it, its entry added to the list 1.1.0 took.
# The push to main is checked against the commit before it.
squashed=$(git -c user.name=someone -c user.email="${person}" commit-tree -p "${released}" -m "feat: another feature (#3)" "$(git merge-tree --write-tree "${released}" "${appended}")")
expect fail "an entry that landed in a released section on main" placement "${released}" "${squashed}"

git switch -q -c fixed "${released}"
printf '# Changelog\n\n## Unreleased\n\n### Fixed\n\n- A late fix.\n\n## [1.1.0] - 2026-11-02\n\n### Added\n\n- A feature.\n\n## [1.0.0] - 2026-11-01\n\n### Fixed\n\n- An old fix.\n' >CHANGELOG.md
echo 3 >other
commit "${person}" "fix: a late fix"
expect pass "an entry under Unreleased" placement "${released}" HEAD
expect pass "a candidate with its entry" entries v1.1.0 HEAD

git switch -q -c correction "${released}"
printf '# Changelog\n\n## Unreleased\n\n## [1.1.0] - 2026-11-02\n\n### Added\n\n- A feature, reworded.\n\n## [1.0.0] - 2026-11-01\n\n### Fixed\n\n- An old fix.\n' >CHANGELOG.md
commit "${person}" "docs: correct 1.1.0"
expect pass "a documentation change correcting a release" placement "${released}" HEAD

git switch -q -c bots "${released}"
echo 4 >deps
GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com commit "${dependabot}" "deps: bump something"
gh sign HEAD
echo 5 >ci
commit "${person}" "ci: something people did that doesn't release"
expect pass "a release of only automated updates, with nothing under Unreleased" entries v1.1.0 HEAD
echo 6 >deps
commit "${dependabot}" "deps: an update GitHub didn't make"
expect fail "Dependabot's email on a commit GitHub didn't make, with nothing under Unreleased" entries v1.1.0 HEAD

if [[ "${failed}" -ne 0 ]]; then
  exit 1
fi
echo "changelog checks: ok"
