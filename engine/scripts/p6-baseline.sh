#!/bin/sh
# Reseal the current demo/admin staging graphs and capture the P6.1 baseline.
set -eu
# No noglob: child scripts and reports rely on /proc and directory globs.
LC_ALL=C
export LC_ALL

REPO=/work/ajo-js
WORK=/root/ajo
AJOC=$WORK/bin/ajoc
RUNTIME=$WORK/bin/ajo-stripped
MAP=$WORK/bin/ajo.map
DEMO_DESCRIPTOR=/work/ajo-kit/packages/demo/.ajo/ajoc.json
ADMIN_DESCRIPTOR=/work/ajo-server/packages/admin/.ajo/ajoc.json
ADMIN_FIXTURES=/work/ajo-server/packages/admin/tests/engine/fixtures
OUTPUT=
WORLD_CREATED=0
TEMP=
COMPLETE=0

fatal() {
	printf '[ajo] [error] %s\n' "$1" >&2
	exit 1
}

while [ "$#" -gt 0 ]; do
	case "$1" in
		--output) [ "$#" -ge 2 ] || fatal 'missing --output value'; OUTPUT=$2; shift 2 ;;
		*) fatal "unknown P6 baseline argument: $1" ;;
	esac
done

[ "$(cat /etc/alpine-release 2>/dev/null)" = 3.24.1 ] ||
	fatal 'P6 baseline requires Alpine 3.24.1'
[ -n "$OUTPUT" ] || fatal 'usage: p6-baseline.sh --output <new-directory>'
[ ! -e "$OUTPUT" ] || fatal 'output already exists'
[ -x "$AJOC" ] || fatal 'build ajoc first'
[ -x "$RUNTIME" ] || fatal 'build the stripped ajo runtime first'
[ -f "$MAP" ] || fatal 'ajo link map is missing'
[ -f "$DEMO_DESCRIPTOR" ] || fatal 'current demo staging descriptor is missing'
[ -f "$ADMIN_DESCRIPTOR" ] || fatal 'current admin staging descriptor is missing'
[ -d "$ADMIN_FIXTURES" ] || fatal 'admin integration fixtures are missing'
[ ! -e /ajo ] || fatal '/ajo already exists; refusing to replace its contents'

TEMP="$OUTPUT.tmp.$$"
[ ! -e "$TEMP" ] || fatal 'temporary output already exists'
mkdir -p "$TEMP/artifacts" "$TEMP/reports"

cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	set +e
	if [ "$WORLD_CREATED" -eq 1 ] && [ -d /ajo ]; then rm -rf /ajo; fi
	if [ "$COMPLETE" -ne 1 ] && [ -n "$TEMP" ] && [ -d "$TEMP" ]; then rm -rf "$TEMP"; fi
	exit "$cleanup_status"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

render_fixture() {
	source=$1
	target=$2
	sed \
		-e "s/__NOW__/$NOW/g" \
		-e "s/__PREVIEW_DEPLOYED__/$PREVIEW_DEPLOYED/g" \
		-e "s/__PREVIEW_EXPIRES__/$PREVIEW_EXPIRES/g" \
		"$ADMIN_FIXTURES/$source" > "$target"
}

report_scan() {
	name=$1
	manifest=$2
	printf '[ajo] scan %s\n' "$name"
	sed -n \
		-e 's/^[[:space:]]*"features": /features=/p' \
		-e 's/^[[:space:]]*"uncertainty": /uncertainty=/p' \
		"$manifest"
}

summarize_footprint() {
	name=$1
	report=$2
	awk -F '\t' -v name="$name" '
		$1 == "ajo-footprint/v1" && $5 == "absolute" &&
			($6 ~ /\.Rss$/ || $6 ~ /\.Pss$/) {
			printf "[ajo] smaps %s run=%s checkpoint=%s %s=%s %s\n", name, $3, $4, $6, $7, $8
		}
	' "$report"
}

printf '[ajo] resealing demo from %s\n' "$DEMO_DESCRIPTOR"
"$AJOC" --input "$DEMO_DESCRIPTOR" --output "$TEMP/artifacts/demo"
printf '[ajo] resealing admin from %s\n' "$ADMIN_DESCRIPTOR"
"$AJOC" --input "$ADMIN_DESCRIPTOR" --output "$TEMP/artifacts/admin"
cp "$MAP" "$TEMP/ajo.map"

mkdir -p /ajo/data /ajo/ops
mkdir -p /ajo/logs/seeded-app /ajo/logs/stopped-app
mkdir -p /ajo/state/apps /ajo/state/ops /ajo/state/data /ajo/state/images
mkdir -p /ajo/state/ports /ajo/state/certs /ajo/state/security /ajo/state/previews
WORLD_CREATED=1
NOW=$(date +%s)
PREVIEW_DEPLOYED=$((NOW - 518400))
PREVIEW_EXPIRES=$((NOW + 86400))
cp "$ADMIN_FIXTURES/host.tsv" /ajo/state/host.tsv
render_fixture apps.initial.tsv.in /ajo/state/apps/apps.tsv
render_fixture images.tsv.in /ajo/state/images/images.tsv
render_fixture ports.tsv.in /ajo/state/ports/ports.tsv
render_fixture certs.tsv.in /ajo/state/certs/certs.tsv
render_fixture security.tsv.in /ajo/state/security/security.tsv
render_fixture previews.tsv.in /ajo/state/previews/previews.tsv
render_fixture data.tsv.in /ajo/state/data/data.tsv
render_fixture ops-result.tsv.in /ajo/state/ops/last.tsv
render_fixture backup-receipt.tsv.in /ajo/data/backup-receipt.tsv
cp "$ADMIN_FIXTURES/seeded-app.log" /ajo/logs/seeded-app/ctr.log
cp "$ADMIN_FIXTURES/stopped-app.log" /ajo/logs/stopped-app/ctr.log
mkfifo /ajo/ops/requests

export APP_SECRET=admin-p6-baseline-test-only-secret-000000000000
export DATABASE_PATH=admin.sqlite
export TRUST_PROXY=false
export AJO_APPS_FILE=/ajo/state/apps/apps.tsv
export AJO_BACKUP_RECEIPT=/ajo/data/backup-receipt.tsv
export AJO_CERTS_FILE=/ajo/state/certs/certs.tsv
export AJO_DATA_FILE=/ajo/state/data/data.tsv
export AJO_IMAGES_FILE=/ajo/state/images/images.tsv
export AJO_LOGS_DIR=/ajo/logs
export AJO_MAIL_FILE=/ajo/data/mail.json
export AJO_OPS_FIFO=/ajo/ops/requests
export AJO_OPS_RESULT=/ajo/state/ops/last.tsv
export AJO_ORIGINS=http://127.0.0.1:18082
export AJO_PORTS_FILE=/ajo/state/ports/ports.tsv
export AJO_PREVIEWS_FILE=/ajo/state/previews/previews.tsv
export AJO_RP_ID=localhost
export AJO_SECURITY_FILE=/ajo/state/security/security.tsv
export AJO_STATE_FILE=/ajo/state/host.tsv
export AJO_TICK_MS=60000

sh "$REPO/scripts/footprint.sh" \
	--runtime "$RUNTIME" \
	--artifact "$TEMP/artifacts/demo" \
	--descriptor "$DEMO_DESCRIPTOR" \
	--name demo \
	--output "$TEMP/reports/demo" \
	--port 18081 \
	--request-path /login \
	--data-parent /ajo/data
sh "$REPO/scripts/footprint.sh" \
	--runtime "$RUNTIME" \
	--artifact "$TEMP/artifacts/admin" \
	--descriptor "$ADMIN_DESCRIPTOR" \
	--name admin \
	--output "$TEMP/reports/admin" \
	--port 18082 \
	--request-path /login \
	--data-parent /ajo/data

{
	printf 'ajo-p6-baseline/v1\tkey\tvalue\n'
	printf 'ajo-p6-baseline/v1\tengine_pin\t%s\n' "$(sed -n 's/^[[:space:]]*\"engine\": \"\([^\"]*\)\",$/\1/p' "$TEMP/artifacts/demo/manifest.json")"
	printf 'ajo-p6-baseline/v1\truntime_sha256\t%s\n' "$(sha256sum "$RUNTIME" | awk '{print $1}')"
	printf 'ajo-p6-baseline/v1\tmap_sha256\t%s\n' "$(sha256sum "$MAP" | awk '{print $1}')"
	printf 'ajo-p6-baseline/v1\tdemo_descriptor_sha256\t%s\n' "$(sha256sum "$DEMO_DESCRIPTOR" | awk '{print $1}')"
	printf 'ajo-p6-baseline/v1\tadmin_descriptor_sha256\t%s\n' "$(sha256sum "$ADMIN_DESCRIPTOR" | awk '{print $1}')"
} > "$TEMP/receipt.tsv"

report_scan demo "$TEMP/artifacts/demo/manifest.json"
report_scan admin "$TEMP/artifacts/admin/manifest.json"
summarize_footprint demo "$TEMP/reports/demo/report.tsv"
summarize_footprint admin "$TEMP/reports/admin/report.tsv"
mv "$TEMP" "$OUTPUT"
COMPLETE=1
printf '[ajo] P6 baseline: %s\n' "$OUTPUT"
