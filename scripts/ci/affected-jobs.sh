#!/usr/bin/env bash
# Read changed paths, one a line, and print which Build and Validate jobs they
# need, as <job>=true or <job>=false. A path this doesn't know needs every job,
# so a new kind of file is tested in full until it's given a place here. With
# --all, every job is needed.
#
# Usage: git diff --name-only --no-renames BASE HEAD | bash scripts/ci/affected-jobs.sh
set -euo pipefail

jobs=(go workflows changelog website)
for job in "${jobs[@]}"; do printf -v "need_${job}" false; done
need() {
  local job
  for job in "$@"; do printf -v "need_${job}" true; done
}

if [[ "${1:-}" == --all ]]; then
  need "${jobs[@]}"
else
  while IFS= read -r path; do
    [[ -n "${path}" ]] || continue
    case "${path}" in
    .github/workflows/build-and-validate.yml | scripts/ci/* | Makefile) need "${jobs[@]}" ;;
    .github/* | scripts/dependabot/* | scripts/release/*) need workflows ;;
    # The Go tests check the CLI reference page against the flags.
    internal/cli/* | website/src/content/docs/reference/cli.mdx) need go website ;;
    go.mod | go.sum | cmd/* | internal/* | *.go | .golangci.yml | .golangci-lint-version | scripts/toolchain/*) need go ;;
    website/*) need website ;;
    CHANGELOG.md) need changelog ;;
    *.md | LICENSE | .gitignore | assets/* | scripts/readme/*) ;;
    *) need "${jobs[@]}" ;;
    esac
    if [[ "${path}" == *.sh ]]; then need workflows; fi
  done
fi

for job in "${jobs[@]}"; do
  var="need_${job}"
  printf '%s=%s\n' "${job}" "${!var}"
done
