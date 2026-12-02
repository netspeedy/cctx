#!/usr/bin/env bash
# Print the release notes for a tag: its section of CHANGELOG.md, headed
# "## [1.4.2]" or "## 1.4.2", up to the next section. A release candidate
# uses its release's section. A tag whose commit has no section for it yet,
# which is every candidate and stable tag the release automation makes, uses
# "Unreleased": the automation moves those entries under the release's heading
# only after tagging.
set -euo pipefail

tag="${1:?usage: release-notes.sh TAG}"
version="${tag#v}"
release="${version%%-rc.*}"

section() {
	awk -v want="$1" '
		/^## / {
			if (found) exit
			heading = $0
			sub(/^## +\[?/, "", heading)
			sub(/\].*$/, "", heading)
			sub(/ .*$/, "", heading)
			if (heading == want) { found = 1; next }
		}
		found { print }
	' CHANGELOG.md
}

notes="$(section "${release}")"
if [[ -z "${notes//[[:space:]]/}" ]]; then
	notes="$(section Unreleased)"
fi
if [[ -z "${notes//[[:space:]]/}" ]]; then
	notes="See CHANGELOG.md."
fi
printf '%s\n' "${notes}"
