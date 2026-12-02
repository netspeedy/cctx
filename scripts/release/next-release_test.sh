#!/usr/bin/env bash
set -euo pipefail

next="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/next-release.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
cd "${tmp}"
git init -q -b main
failed=0
n=0

commit() {
  n=$((n + 1))
  echo "${n}" >app
  git add -A
  git -c user.name=someone -c user.email=someone@example.com commit -q -m "$1"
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

commit "fix: a fix people made"
expect "a fix" release_required=true next_tag=v1.26.1 latest_candidate= candidate_required=true
git tag v1.26.1-rc.1
commit "fix: another fix"
expect "a fix after the candidate" next_tag=v1.26.1 latest_candidate=v1.26.1-rc.1 candidate_required=true
git tag v1.26.1-rc.2
fixed=$(git rev-parse HEAD)
commit "docs: a note"
expect "a docs change after the candidate" next_tag=v1.26.1 latest_candidate=v1.26.1-rc.2 candidate_required=false

commit "deps: bump something"
expect "an update after the candidate" next_tag=v1.26.1 latest_candidate=v1.26.1-rc.2 candidate_required=true

# rc.3 is tagged while rc.2 is promoted, so 1.26.1 is released without the
# update, and promotion records it on main.
git tag v1.26.1-rc.3
git tag v1.26.1 "${fixed}"
commit "docs: release 1.26.1"
expect "a candidate of a version already released" \
  release_required=true next_tag=v1.26.2 latest_candidate= candidate_required=true

git tag v1.26.2-rc.1
commit "docs: another note"
expect "the next patch's candidate" next_tag=v1.26.2 latest_candidate=v1.26.2-rc.1 candidate_required=false

commit "feat: a feature"
expect "a feature after a patch's candidate" next_tag=v1.27.0 latest_candidate= candidate_required=true

if [[ "${failed}" -ne 0 ]]; then
  exit 1
fi
echo "next release: ok"
