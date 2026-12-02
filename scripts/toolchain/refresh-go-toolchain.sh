#!/usr/bin/env bash
# Move the build tooling pins to their latest releases: the Go toolchain in
# go.mod, golangci-lint in .golangci-lint-version, and govulncheck, actionlint
# and the shellcheck image in the Makefile. Needs go, gh, curl, perl and docker.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${repo_root}"

semver='^v?[0-9]+\.[0-9]+\.[0-9]+$'

check() {
  if [[ ! "$2" =~ $3 ]]; then
    printf 'unexpected %s: %s\n' "$1" "$2" >&2
    exit 1
  fi
}

latest_release() {
  gh api "repos/$1/releases/latest" --jq .tag_name
}

set_make_var() {
  NAME="$1" VALUE="$2" perl -0pi -e 's/^\Q$ENV{NAME}\E \?= .*$/$ENV{NAME} ?= $ENV{VALUE}/m' Makefile
  if ! grep -qxF "$1 ?= $2" Makefile; then
    printf "couldn't set %s in the Makefile\n" "$1" >&2
    exit 1
  fi
}

go_version="$(curl -fsSL 'https://go.dev/VERSION?m=text' | head -n1)"
go_version="${go_version#go}"
check 'Go version' "${go_version}" "${semver}"
go mod edit -go="${go_version%.*}.0" -toolchain="go${go_version}"

golangci_lint="$(latest_release golangci/golangci-lint)"
check 'golangci-lint version' "${golangci_lint}" "${semver}"
printf '%s\n' "${golangci_lint}" >.golangci-lint-version

govulncheck="$(go list -m -f '{{.Version}}' golang.org/x/vuln@latest)"
check 'govulncheck version' "${govulncheck}" "${semver}"
set_make_var GOVULNCHECK_VERSION "${govulncheck}"

actionlint="$(go list -m -f '{{.Version}}' github.com/rhysd/actionlint@latest)"
check 'actionlint version' "${actionlint}" "${semver}"
set_make_var ACTIONLINT_VERSION "${actionlint}"

shellcheck="$(latest_release koalaman/shellcheck)"
check 'shellcheck version' "${shellcheck}" "${semver}"
digest="$(docker buildx imagetools inspect "koalaman/shellcheck:${shellcheck}" --format '{{.Manifest.Digest}}')"
check 'shellcheck image digest' "${digest}" '^sha256:[0-9a-f]{64}$'
set_make_var SHELLCHECK_IMAGE "koalaman/shellcheck:${shellcheck}@${digest}"

printf 'Go %s, golangci-lint %s, govulncheck %s, actionlint %s, shellcheck %s\n' \
  "${go_version}" "${golangci_lint}" "${govulncheck}" "${actionlint}" "${shellcheck}"
