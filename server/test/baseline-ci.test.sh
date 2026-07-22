#!/bin/sh
# Workflow source assertions are intentionally literal, including trailing backslashes.
# shellcheck disable=SC1003,SC2016
set -eu
export LC_ALL=C

fail() {
	printf '[ajo] [error] baseline CI test: %s\n' "$*" >&2
	exit 1
}

case $0 in
	*/*) test_dir=${0%/*} ;;
	*) test_dir=. ;;
esac
test_dir=$(CDPATH='' cd -- "$test_dir" && pwd -P) || fail 'cannot resolve test directory'
repo_root=$(CDPATH='' cd -- "$test_dir/.." && pwd -P) || fail 'cannot resolve repository directory'
workflow=$repo_root/.github/workflows/digitalocean-baseline.yml
[ -f "$workflow" ] || fail 'DigitalOcean baseline workflow is missing'

for required_command in awk grep; do
	command -v "$required_command" >/dev/null 2>&1 || \
		fail "required command not found: $required_command"
done

require_line() {
	required_line=$1
	required_description=$2
	[ "$(grep -Fxc "$required_line" "$workflow")" -eq 1 ] || \
		fail "$required_description"
}

require_match() {
	required_pattern=$1
	required_description=$2
	grep -Eq -- "$required_pattern" "$workflow" || fail "$required_description"
}

reject_match() {
	rejected_pattern=$1
	rejected_description=$2
	if grep -Eq -- "$rejected_pattern" "$workflow"; then
		fail "$rejected_description"
	fi
}

if ! awk '
	$0 == "on:" {
		if (seen++) bad = 1
		inside = 1
		next
	}
	inside && /^[^[:space:]]/ { inside = 0 }
	inside && $0 !~ /^[[:space:]]*(#.*)?$/ {
		entries++
		if ($0 != "  workflow_dispatch:") bad = 1
	}
	END { if (bad || seen != 1 || entries != 1) exit 1 }
' "$workflow"; then
	fail 'workflow trigger block is not exactly manual-only'
fi
if ! awk '
	$0 == "permissions:" {
		if (seen++) bad = 1
		inside = 1
		next
	}
	inside && /^[^[:space:]]/ { inside = 0 }
	inside && $0 !~ /^[[:space:]]*(#.*)?$/ {
		entries++
		if ($0 != "  contents: read") bad = 1
	}
	END { if (bad || seen != 1 || entries != 1) exit 1 }
' "$workflow"; then
	fail 'workflow permissions block is not exactly contents read'
fi
if ! awk '
	$0 == "jobs:" {
		if (seen++) bad = 1
		inside = 1
		next
	}
	inside && /^[^[:space:]]/ { inside = 0 }
	inside && /^  [^[:space:]]/ && $0 !~ /^  #/ {
		entries++
		if ($0 != "  baseline:") bad = 1
	}
	END { if (bad || seen != 1 || entries != 1) exit 1 }
' "$workflow"; then
	fail 'workflow job allowlist is not exactly the baseline job'
fi
reject_match '^    (if|permissions):' \
	'baseline job can be skipped or widen permissions'
if ! awk '
	$0 == "    steps:" { steps++; state = 1; next }
	state == 1 && $0 ~ /^[[:space:]]*$/ { next }
	state == 1 {
		if ($0 != "      - name: Reject non-master ref") bad = 1
		state = 2
		next
	}
	state == 2 {
		if ($0 != "        shell: bash") bad = 1
		state = 3
		next
	}
	state == 3 {
		if ($0 != "        run: |") bad = 1
		state = 4
		next
	}
	state == 4 {
		if ($0 != "          set -Eeuo pipefail") bad = 1
		state = 5
		next
	}
	state == 5 {
		if ($0 != "          test \"$GITHUB_REF\" = refs/heads/master") bad = 1
		state = 6
		next
	}
	state == 6 && $0 ~ /^[[:space:]]*$/ { state = 7; next }
	state == 7 {
		if ($0 != "      - name: Check out source") bad = 1
		state = 8
	}
	END { if (bad || steps != 1 || state < 8) exit 1 }
' "$workflow"; then
	fail 'workflow first step is not an executed fail-closed master guard'
fi
if awk '
	{
		line = tolower($0)
		gsub(/[[:space:]]/, "", line)
		if (index(line, "${{secrets") || index(line, "${{github.token") ||
		    index(line, "${{github['"'"'token'"'"']") ||
		    index(line, "${{github[\"token\"]") ||
		    index(line, "$github_token") ||
		    index(line, "digitalocean_access_token") ||
		    index(line, "cloudflare_api_token")) found = 1
	}
	END { if (found) exit 0; exit 1 }
' "$workflow"; then
	fail 'workflow references a credential context or cloud token'
fi

require_line '          persist-credentials: false' \
	'checkout persists the GitHub credential'
require_line '        uses: actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd' \
	'checkout is not pinned to the reviewed v6.0.2 commit'
require_line '        uses: actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a' \
	'artifact upload is not pinned to the reviewed v7.0.1 commit'
if grep -E '^[[:space:]]*uses:' "$workflow" | \
	grep -Ev '@[0-9a-f]{40}$' >/dev/null; then
	fail 'workflow action is not pinned by a full commit SHA'
fi
[ "$(grep -Ec '^[[:space:]]*uses:' "$workflow")" -eq 2 ] || \
	fail 'workflow has an unexpected action count'

require_line '      ALPINE_IMAGE: docker.io/library/alpine:3.24.1@sha256:28bd5fe8b56d1bd048e5babf5b10710ebe0bae67db86916198a6eec434943f8b' \
	'Alpine CI image is not pinned to the reviewed 3.24.1 index digest'
require_line '          sudo modprobe nbd max_part=16' \
	'workflow does not load NBD explicitly'
require_line '          test -b /dev/nbd0' \
	'workflow does not fail closed when NBD is unavailable'
require_line '          workspace_parent=$(dirname -- "$GITHUB_WORKSPACE")' \
	'workflow does not resolve the checkout parent'
require_line '          workspace_name=$(basename -- "$GITHUB_WORKSPACE")' \
	'workflow does not resolve the checkout name'
require_line '          [[ "$workspace_parent" = /* ]]' \
	'workflow accepts a relative checkout parent'
require_line '          [[ "$workspace_name" =~ ^[A-Za-z0-9._-]+$ ]]' \
	'workflow accepts an unsafe checkout name'
require_line '            --privileged \' \
	'Alpine build container lacks the required explicit privilege boundary'
require_line '            --volume "$workspace_parent:/workspace" \' \
	'workflow does not mount the checkout parent as one filesystem'
reject_match '--volume "\$GITHUB_WORKSPACE:/work"' \
	'workflow isolates the checkout from its required sibling snapshot'
require_line '            --workdir "/workspace/$workspace_name" \' \
	'workflow does not run from the mounted checkout'
require_line '              test "$(stat -c %d .)" = "$(stat -c %d ..)"' \
	'workflow does not verify checkout and snapshot parent share a filesystem'
require_line '              doas ./test/test.sh baseline digitalocean \' \
	'workflow does not invoke the baseline interface through doas'
require_line '        continue-on-error: true' \
	'workflow cannot upload failure evidence'
[ "$(grep -Fxc '        continue-on-error: true' "$workflow")" -eq 1 ] || \
	fail 'workflow has an unexpected continue-on-error boundary'
require_line '          sudo chown -R "$(id -u):$(id -g)" "$evidence_dir"' \
	'workflow cannot return timed-out evidence ownership'
require_line '          if-no-files-found: error' \
	'workflow tolerates a missing CI artifact'
require_line '          include-hidden-files: true' \
	'workflow omits private staging evidence after a timeout'
require_line '          retention-days: 30' \
	'workflow retention is not explicit'
require_line '          test "$BASELINE_OUTCOME" = success' \
	'workflow does not restore the baseline failure result'
require_line '          test "$UPLOAD_OUTCOME" = success' \
	'workflow does not enforce artifact upload success'

printf '[ajo] baseline CI workflow tests passed\n'
