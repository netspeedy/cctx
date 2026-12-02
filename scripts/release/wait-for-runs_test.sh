#!/usr/bin/env bash
set -euo pipefail

script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/wait-for-runs.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
mkdir "${tmp}/bin"

# Each poll asks for the newest page of runs first, which counts the polls.
# A run in runs.json finishes once that count reaches its done_after, and a
# run marked old isn't on the newest page, only in the answers by status.
cat >"${tmp}/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
polls="$(cat "${MOCK_DIR}/polls")"
runs() {
  jq --argjson poll "${polls}" --arg repo "${GITHUB_REPOSITORY}" '{workflow_runs: [.[]
    | if .done_after != null and $poll >= .done_after then .status = "completed" else . end
    | .html_url = "https://github.com/\($repo)/actions/runs/\(.id)"]}' "${MOCK_DIR}/runs.json"
}
prefix="repos/${GITHUB_REPOSITORY}/actions/workflows/${MOCK_WORKFLOW}/runs?per_page=100&exclude_pull_requests=true"
case "${1} ${2}" in
  "api repos/${GITHUB_REPOSITORY}/actions/runs/100")
    jq -n --arg at "${MOCK_STARTED}" '{workflow_id: 7, run_started_at: $at}' | jq -r "${4}"
    ;;
  "api ${prefix}")
    polls=$((polls + 1))
    echo "${polls}" >"${MOCK_DIR}/polls"
    if [[ " ${MOCK_FAIL_POLLS:-} " == *" ${polls} "* ]]; then
      echo 'HTTP 502: Bad Gateway' >&2
      exit 1
    fi
    runs | jq '.workflow_runs |= map(select(.old != true))'
    ;;
  "api ${prefix}&status="*)
    runs | jq --arg status "${2##*&status=}" '.workflow_runs |= map(select(.status == $status))'
    ;;
  *)
    printf 'unexpected gh command: %s\n' "$*" >&2
    exit 1
    ;;
esac
MOCK
chmod +x "${tmp}/bin/gh"

export PATH="${tmp}/bin:${PATH}" MOCK_DIR="${tmp}" GITHUB_REPOSITORY=netspeedy/cctx GITHUB_RUN_ID=100
export POLL_INTERVAL_SECONDS=0 MOCK_STARTED=2026-11-17T05:25:04Z
failed=0

# expect RESULT NAME RUNS [ARGS...]: RESULT is "go" when the script returns
# without waiting, "wait" when it returns after waiting, and "stop" when it
# fails. A run expected to go has no time to wait, so a wrong wait stops it.
expect() {
  local want="$1" name="$2" got=0 outcome wait_timeout="${WAIT_TIMEOUT_SECONDS:-7200}"
  printf '%s\n' "$3" >"${tmp}/runs.json"
  shift 3
  echo 0 >"${tmp}/polls"
  if [[ "${want}" == go ]]; then
    wait_timeout=0
  fi
  WAIT_TIMEOUT_SECONDS="${wait_timeout}" bash "${script}" "$@" >"${tmp}/output" 2>&1 || got=$?
  if [[ "${got}" -ne 0 ]]; then
    outcome="stop"
  elif grep -q '^Waiting for these runs to finish:' "${tmp}/output"; then
    outcome="wait"
  else
    outcome="go"
  fi
  if [[ "${outcome}" != "${want}" ]]; then
    echo "FAIL: ${name}: wanted ${want}, got ${outcome} after $(cat "${tmp}/polls") polls"
    sed 's/^/  /' "${tmp}/output"
    failed=1
  fi
}

export MOCK_WORKFLOW=7
expect go "the earliest unfinished run" '[
  {"id": 101, "run_started_at": "2026-11-17T05:25:07Z", "status": "in_progress", "head_branch": "v1.26.1"},
  {"id": 98, "run_started_at": "2026-11-17T05:19:22Z", "status": "completed", "head_branch": "v1.26.1-rc.2"}
]' earlier
expect wait "a run requested earlier, until it finishes" '[
  {"id": 99, "run_started_at": "2026-11-17T05:25:01Z", "status": "in_progress", "head_branch": "v1.26.1-rc.3", "done_after": 3}
]' earlier
expect wait "a run requested in the same second with a lower ID" '[
  {"id": 99, "run_started_at": "2026-11-17T05:25:04Z", "status": "queued", "head_branch": "v1.26.1-rc.3", "done_after": 2}
]' earlier
expect go "a run requested in the same second with a higher ID" '[
  {"id": 101, "run_started_at": "2026-11-17T05:25:04Z", "status": "in_progress", "head_branch": "v1.26.1"}
]' earlier
expect wait "a re-run of an old run, missing from the newest page" '[
  {"id": 5, "run_started_at": "2026-11-17T05:20:00Z", "status": "in_progress", "head_branch": "v1.25.0", "old": true, "done_after": 2}
]' earlier
expect go "a re-run of an old run, requested after this one" '[
  {"id": 5, "run_started_at": "2026-11-17T05:30:00Z", "status": "in_progress", "head_branch": "v1.25.0", "old": true}
]' earlier
expect wait "a run that hasn't started yet" '[
  {"id": 102, "run_started_at": null, "status": "requested", "head_branch": "v1.26.2-rc.1", "done_after": 2}
]' earlier
MOCK_FAIL_POLLS="1 2 3" WAIT_TIMEOUT_SECONDS=0 expect stop "a list that can't be read" '[]' earlier
WAIT_TIMEOUT_SECONDS=0 expect stop "a run that doesn't finish in time" '[
  {"id": 99, "run_started_at": "2026-11-17T05:25:01Z", "status": "in_progress", "head_branch": "v1.26.1-rc.3"}
]' earlier
MOCK_FAIL_POLLS=1 expect wait "a run seen once the API answers" '[
  {"id": 99, "run_started_at": "2026-11-17T05:25:01Z", "status": "in_progress", "head_branch": "v1.26.1-rc.3", "done_after": 3}
]' earlier
if ! grep -q "Couldn't read the workflow's runs" "${tmp}/output"; then
  echo "FAIL: an unreadable list wasn't reported"
  failed=1
fi

export MOCK_WORKFLOW=promote-release.yml
expect wait "a promotion requested after this run" '[
  {"id": 200, "run_started_at": "2026-11-17T05:26:00Z", "status": "in_progress", "head_branch": "main", "done_after": 2}
]' any promote-release.yml
expect go "no promotion running" '[
  {"id": 199, "run_started_at": "2026-11-17T05:24:53Z", "status": "completed", "head_branch": "main"}
]' any promote-release.yml
expect stop "a workflow name that isn't a file name" '[]' any '../runs'

if [[ "${failed}" -ne 0 ]]; then
  exit 1
fi
echo "waiting for runs: ok"
