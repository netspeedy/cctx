#!/usr/bin/env bash
# Wait for other workflow runs to finish, for work that must not overlap.
#
#   wait-for-runs.sh earlier
#     Waits for every unfinished run of this run's own workflow that was
#     requested before it: by when its current attempt was requested, then by
#     run ID. The earliest unfinished run never waits, so two runs can't wait
#     for each other, and a re-run queues behind work requested before it.
#
#   wait-for-runs.sh any WORKFLOW
#     Waits for every unfinished run of WORKFLOW, such as promote-release.yml,
#     whenever it started.
#
# A concurrency group can't do this: it keeps one pending run and cancels it
# when another joins, and the cancelled run's work is lost.
#
# Needs gh, authenticated (GH_TOKEN) with actions read access, jq, and
# GITHUB_REPOSITORY and GITHUB_RUN_ID, which Actions sets. An API error is
# retried until the timeout rather than taken as nothing to wait for.
set -euo pipefail

usage() {
	echo "usage: wait-for-runs.sh earlier | wait-for-runs.sh any WORKFLOW" >&2
	exit 2
}

repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
run_id="${GITHUB_RUN_ID:?GITHUB_RUN_ID is required}"
poll="${POLL_INTERVAL_SECONDS:-20}"
wait_timeout="${WAIT_TIMEOUT_SECONDS:-7200}"
[[ "${run_id}" =~ ^[0-9]+$ ]] || usage

mode="${1:-}"
case "${mode}" in
earlier) (($# == 1)) || usage ;;
any)
	(($# == 2)) || usage
	workflow="$2"
	[[ "${workflow}" =~ ^[A-Za-z0-9._-]+$ ]] || usage
	;;
*) usage ;;
esac

# Every status a run holds before it completes. The newest page of runs can
# miss a re-run of an older one, so each is asked for before a run goes ahead.
unfinished=(requested queued pending waiting in_progress)
started=""

blocking() {
	jq -rs --argjson id "${run_id}" --arg mode "${mode}" --arg started "${started}" '
		[.[].workflow_runs[]] | unique_by(.id)
		| map(select(.status != "completed" and .id != $id))
		| if $mode == "earlier" then
			# A run with no start time yet counts as the earliest.
			map(select((.run_started_at // "") as $at | $at < $started or ($at == $started and .id < $id)))
		  else . end
		| sort_by(.run_started_at // "", .id)
		| .[] | "\(.html_url) (\(.head_branch), \(.status) since \(.run_started_at // "it was requested"))"
	'
}

# Prints the runs to wait for, oldest first, or fails if GitHub can't be read.
blockers() {
	local runs="repos/${repo}/actions/workflows/${workflow}/runs?per_page=100&exclude_pull_requests=true"
	local page found status
	page="$(gh api "${runs}")" || return 1
	found="$(blocking <<<"${page}")" || return 1
	if [[ -n "${found}" ]]; then
		printf '%s\n' "${found}"
		return 0
	fi
	for status in "${unfinished[@]}"; do
		page+=$'\n'"$(gh api "${runs}&status=${status}")" || return 1
	done
	blocking <<<"${page}"
}

deadline=$(($(date +%s) + wait_timeout))
if [[ "${mode}" == earlier ]]; then
	until own="$(gh api "repos/${repo}/actions/runs/${run_id}" --jq '"\(.workflow_id) \(.run_started_at)"')"; do
		if (($(date +%s) >= deadline)); then
			echo "::error::Couldn't read this run from GitHub." >&2
			exit 1
		fi
		echo "::warning::Couldn't read this run from GitHub; trying again." >&2
		sleep "${poll}"
	done
	read -r workflow started <<<"${own}"
fi

reported=""
while true; do
	if found="$(blockers)"; then
		if [[ -z "${found}" ]]; then
			if [[ -n "${reported}" ]]; then
				echo "They've finished."
			fi
			exit 0
		fi
		if [[ "${found}" != "${reported}" ]]; then
			echo "Waiting for these runs to finish:"
			while IFS= read -r line; do
				echo "  ${line}"
			done <<<"${found}"
			reported="${found}"
		fi
	else
		echo "::warning::Couldn't read the workflow's runs from GitHub; trying again." >&2
	fi
	if (($(date +%s) >= deadline)); then
		echo "::error::Timed out after ${wait_timeout}s waiting for other runs to finish." >&2
		exit 1
	fi
	sleep "${poll}"
done
