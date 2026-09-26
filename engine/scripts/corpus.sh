#!/bin/sh
# Reseal the demo and admin staging graphs with the built compiler and measure
# their serving footprint on the built runtime. The admin world under /ajo
# renders the ajo-server engine harness fixtures with its values, plus the
# /ajo/origin root that the admin artifact declares.
# Usage: scripts/corpus.sh <new-output-directory>
set -eu
LC_ALL=C
export LC_ALL

REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
WORK=/root/ajo
COMPILER=$WORK/bin/ajo-engine-compiler
RUNTIME=$WORK/bin/ajo-engine-stripped
MAP=$WORK/bin/ajo-engine.map
DEMO_DESCRIPTOR=${AJO_DEMO_DESCRIPTOR:-$REPO/../ajo-kit/packages/demo/.ajo/compiler.json}
ADMIN_DESCRIPTOR=${AJO_ADMIN_DESCRIPTOR:-$REPO/../ajo-server/packages/admin/.ajo/compiler.json}
FIXTURES=${AJO_ADMIN_FIXTURES:-$REPO/../ajo-server/packages/admin/tests/engine/fixtures}
OUTPUT=${1:-}
DATA_PARENT=/ajo/data
APP_SECRET=corpus-test-only-secret-00000000000000000000000
TEMP=
WORLD=0
COMPLETE=0

fatal() {
	printf '[ajo] [error] %s\n' "$1" >&2
	exit 1
}

# shellcheck source=scripts/footprint.sh
. "$REPO/scripts/footprint.sh"

[ "$(cat /etc/alpine-release 2>/dev/null)" = 3.24.1 ] ||
	fatal 'corpus measurement requires Alpine 3.24.1'
[ -n "$OUTPUT" ] || fatal 'usage: corpus.sh <new-output-directory>'
[ ! -e "$OUTPUT" ] || fatal 'output already exists'
[ -x "$COMPILER" ] || fatal 'build the compiler first'
[ -x "$RUNTIME" ] || fatal 'build the stripped runtime first'
[ -f "$MAP" ] || fatal 'runtime link map is missing'
[ -f "$DEMO_DESCRIPTOR" ] || fatal 'demo staging descriptor is missing'
[ -f "$ADMIN_DESCRIPTOR" ] || fatal 'admin staging descriptor is missing'
[ -d "$FIXTURES" ] || fatal 'admin engine fixtures are missing'
[ ! -e /ajo ] || fatal '/ajo already exists; refusing to replace its contents'
RUNTIME=$(readlink -f "$RUNTIME")

TEMP="$OUTPUT.tmp.$$"
[ ! -e "$TEMP" ] || fatal 'temporary output already exists'

cleanup() {
	cleanup_status=$?
	trap - 0 1 2 15
	set +e
	stop_server
	if [ "$WORLD" -eq 1 ]; then rm -rf /ajo; fi
	if [ "$COMPLETE" -ne 1 ] && [ -d "$TEMP" ]; then rm -rf "$TEMP"; fi
	exit "$cleanup_status"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

mkdir -p "$TEMP/artifacts" "$TEMP/reports"
printf '[ajo] resealing demo from %s\n' "$DEMO_DESCRIPTOR"
"$COMPILER" --scan "$TEMP/reports/demo.scan.json" --input "$DEMO_DESCRIPTOR" --output "$TEMP/artifacts/demo"
printf '[ajo] resealing admin from %s\n' "$ADMIN_DESCRIPTOR"
"$COMPILER" --scan "$TEMP/reports/admin.scan.json" --input "$ADMIN_DESCRIPTOR" --output "$TEMP/artifacts/admin"
cp "$MAP" "$TEMP/ajo.map"

mkdir /ajo
WORLD=1
mkdir -p /ajo/data /ajo/ops /ajo/origin /ajo/logs/seeded-app /ajo/logs/stopped-app \
	/ajo/state/apps /ajo/state/ops /ajo/state/data /ajo/state/images \
	/ajo/state/ports /ajo/state/certs /ajo/state/security /ajo/state/previews
NOW=$(date +%s)
render() {
	sed -e "s/__NOW__/$NOW/g" \
		-e "s/__UPDATED__/$((NOW + 1))/g" \
		-e "s/__PREVIEW_DEPLOYED__/$((NOW - 561600))/g" \
		-e "s/__PREVIEW_EXPIRES__/$((NOW + 43200))/g" \
		"$FIXTURES/$1" > "$2"
}
render host.tsv /ajo/state/host.tsv
render apps.initial.tsv.in /ajo/state/apps/apps.tsv
render images.tsv.in /ajo/state/images/images.tsv
render ports.tsv.in /ajo/state/ports/ports.tsv
render certs.tsv.in /ajo/state/certs/certs.tsv
render security.tsv.in /ajo/state/security/security.tsv
render previews.tsv.in /ajo/state/previews/previews.tsv
render data.tsv.in /ajo/state/data/data.tsv
render ops-result.tsv.in /ajo/state/ops/last.tsv
render backup-receipt.tsv.in /ajo/data/backup-receipt.tsv
cp "$FIXTURES/seeded-app.log" /ajo/logs/seeded-app/ctr.log
cp "$FIXTURES/stopped-app.log" /ajo/logs/stopped-app/ctr.log
mkfifo /ajo/ops/requests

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

footprint demo "$TEMP/artifacts/demo" 18081 "$TEMP/reports/demo"
footprint admin "$TEMP/artifacts/admin" 18082 "$TEMP/reports/admin"

for name in demo admin; do
	printf '[ajo] scan %s\n' "$name"
	sed -n 's/^[[:space:]]*"features": /features=/p' "$TEMP/artifacts/$name/manifest.json"
	awk -F '\t' -v name="$name" '
		$1 == "ajo-footprint/v1" && $5 == "absolute" && $6 ~ /\.(Rss|Pss)$/ {
			printf "[ajo] smaps %s run=%s checkpoint=%s %s=%s %s\n", name, $3, $4, $6, $7, $8
		}
	' "$TEMP/reports/$name/report.tsv"
done
mv "$TEMP" "$OUTPUT"
COMPLETE=1
printf '[ajo] corpus: %s\n' "$OUTPUT"
