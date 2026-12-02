#!/usr/bin/env bash
# Install the golangci-lint release named in .golangci-lint-version into ./bin,
# checked against the checksums file published with that release.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
version="${1:-$(tr -d '[:space:]' < "${repo_root}/.golangci-lint-version")}"
bin_dir="${2:-${repo_root}/bin}"

if [ -z "${version}" ]; then
  printf 'golangci-lint version is required\n' >&2
  exit 1
fi
version="${version#v}"

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) platform="linux-amd64" ;;
  Linux-aarch64 | Linux-arm64) platform="linux-arm64" ;;
  Darwin-arm64) platform="darwin-arm64" ;;
  Darwin-x86_64) platform="darwin-amd64" ;;
  *)
    printf 'unsupported platform %s-%s\n' "$(uname -s)" "$(uname -m)" >&2
    exit 1
    ;;
esac

name="golangci-lint-${version}-${platform}"
archive="${name}.tar.gz"
checksums="golangci-lint-${version}-checksums.txt"
base_url="https://github.com/golangci/golangci-lint/releases/download/v${version}"

temp_dir="$(mktemp -d)"
trap 'rm -rf "${temp_dir}"' EXIT

curl -fsSL --retry 3 -o "${temp_dir}/${checksums}" "${base_url}/${checksums}"
curl -fsSL --retry 3 -o "${temp_dir}/${archive}" "${base_url}/${archive}"

sha256="$(awk -v file="${archive}" '$2 == file { print $1 }' "${temp_dir}/${checksums}")"
if [ -z "${sha256}" ]; then
  printf '%s is not listed in %s\n' "${archive}" "${checksums}" >&2
  exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
  actual="$(sha256sum "${temp_dir}/${archive}" | cut -d' ' -f1)"
else
  actual="$(shasum -a 256 "${temp_dir}/${archive}" | cut -d' ' -f1)"
fi
if [ "${actual}" != "${sha256}" ]; then
  printf 'checksum mismatch for %s: got %s, want %s\n' "${archive}" "${actual}" "${sha256}" >&2
  exit 1
fi

mkdir -p "${bin_dir}"
tar -xzf "${temp_dir}/${archive}" -C "${temp_dir}" "${name}/golangci-lint"
install -m 0755 "${temp_dir}/${name}/golangci-lint" "${bin_dir}/golangci-lint"
printf 'installed golangci-lint %s to %s\n' "${version}" "${bin_dir}/golangci-lint"
