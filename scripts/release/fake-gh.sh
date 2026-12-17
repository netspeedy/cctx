#!/usr/bin/env bash
# Stands in for gh in the release script tests, playing GitHub with a local repository: the bare
# repository FAKE_GITHUB, or the current one. It answers the commits API, createCommitOnBranch
# and creating a branch.
#
# GitHub's signature is a list of the commits it "signed": those made through
# createCommitOnBranch, authored by netspeedybot and committed by GitHub, and those a test adds
# with gh sign <commit>, from a clone that has it, as a squash merge would be. Any other commit
# is unsigned, whoever it names.
set -euo pipefail

repo="${FAKE_GITHUB:-.}"
signed="$(git -C "${repo}" rev-parse --absolute-git-dir)/fake-github-signed"
touch "${signed}"

filter=.
args=()
while (($#)); do
  case "$1" in
  --jq)
    filter="$2"
    shift 2
    ;;
  *)
    args+=("$1")
    shift
    ;;
  esac
done
set -- "${args[@]}"

answer() {
  jq -r "${filter}"
}

commit_json() {
  local sha="$1" committer verified=false
  if ! committer="$(git -C "${repo}" log -1 --format=%ce "${sha}" 2>/dev/null)"; then
    echo '{"message":"No commit found for SHA","status":"422"}'
    echo "gh: No commit found for SHA: ${sha} (HTTP 422)" >&2
    exit 1
  fi
  if grep -qxF -- "$(git -C "${repo}" rev-parse "${sha}")" "${signed}"; then
    verified=true
  fi
  jq -n --arg committer "${committer}" --argjson verified "${verified}" '{
    commit: {verification: {verified: $verified}, committer: {email: $committer}},
    committer: (if $committer == "noreply@github.com" then {login: "web-flow"} else null end)
  }'
}

create_commit() {
  local input branch expected current index tree made message mode path
  input="$(jq '.variables.input' "$1")"
  branch="$(jq -r '.branch.branchName' <<<"${input}")"
  expected="$(jq -r '.expectedHeadOid' <<<"${input}")"
  current="$(git -C "${repo}" rev-parse -q --verify "refs/heads/${branch}" || true)"
  if [[ "${current}" != "${expected}" ]]; then
    echo "gh: Expected branch to point to \"${expected}\" but it did not. Pull and try again." >&2
    exit 1
  fi
  index="$(mktemp)"
  GIT_INDEX_FILE="${index}" git -C "${repo}" read-tree "${expected}"
  while IFS=$'\t' read -r path contents; do
    mode="$(git -C "${repo}" ls-tree "${expected}" -- "${path}" | cut -d' ' -f1)"
    GIT_INDEX_FILE="${index}" git -C "${repo}" update-index --add --cacheinfo \
      "${mode:-100644},$(base64 -d <<<"${contents}" | git -C "${repo}" hash-object -w --stdin),${path}"
  done < <(jq -r '.fileChanges.additions[] | [.path, .contents] | @tsv' <<<"${input}")
  while IFS= read -r path; do
    GIT_INDEX_FILE="${index}" git -C "${repo}" update-index --force-remove -- "${path}"
  done < <(jq -r '.fileChanges.deletions[].path' <<<"${input}")
  tree="$(GIT_INDEX_FILE="${index}" git -C "${repo}" write-tree)"
  rm -f "${index}"
  message="$(jq -r '.message.headline + (if .message.body then "\n\n" + .message.body else "" end)' <<<"${input}")"
  made="$(GIT_AUTHOR_NAME=netspeedybot GIT_AUTHOR_EMAIL=45371234+netspeedybot@users.noreply.github.com \
    GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com \
    git -C "${repo}" commit-tree "${tree}" -p "${expected}" -m "${message}")"
  git -C "${repo}" update-ref "refs/heads/${branch}" "${made}" "${expected}"
  echo "${made}" >>"${signed}"
  jq -n --arg oid "${made}" --arg tree "${tree}" '{data: {createCommitOnBranch: {commit: {oid: $oid, tree: {oid: $tree}}}}}'
}

case "${1:-} ${2:-}" in
"sign "*)
  git rev-parse --verify "$2^{commit}" >>"${signed}"
  ;;
"api graphql")
  [[ "$3" == --input ]] || {
    echo "fake-gh: only gh api graphql --input is supported" >&2
    exit 1
  }
  create_commit "$4" | answer
  ;;
"api -X")
  ref="" sha=""
  for arg in "${@:4}"; do
    case "${arg}" in
    ref=*) ref="${arg#ref=}" ;;
    sha=*) sha="${arg#sha=}" ;;
    esac
  done
  git -C "${repo}" update-ref "${ref}" "${sha}" ""
  jq -n --arg ref "${ref}" '{ref: $ref}' | answer
  ;;
"api repos/"*)
  commit_json "${2##*/commits/}" | answer
  ;;
*)
  echo "fake-gh: unexpected command: $*" >&2
  exit 1
  ;;
esac
