#!/bin/sh
# Shared production-shaped admin fixture world for P6 serving measurements.

p6_admin_world_create() (
	fixtures=$1
	[ -d "$fixtures" ] || {
		printf '[ajo] [error] admin fixture directory is missing: %s\n' "$fixtures" >&2
		exit 1
	}
	[ ! -e /ajo ] || {
		printf '[ajo] [error] /ajo already exists; refusing to replace its contents\n' >&2
		exit 1
	}
	p6_world_complete=0
	p6_world_status=0
	trap 'p6_world_status=$?; trap - 0; if [ "$p6_world_complete" -ne 1 ] && [ -d /ajo ]; then rm -rf /ajo; fi; exit "$p6_world_status"' 0
	mkdir -p /ajo/data /ajo/ops /ajo/logs/seeded-app /ajo/logs/stopped-app
	mkdir -p /ajo/state/apps /ajo/state/ops /ajo/state/data /ajo/state/images \
		/ajo/state/ports /ajo/state/certs /ajo/state/security /ajo/state/previews
	p6_now=$(date +%s)
	p6_preview_deployed=$((p6_now - 518400))
	p6_preview_expires=$((p6_now + 86400))
	cp "$fixtures/host.tsv" /ajo/state/host.tsv
	for p6_fixture in apps.initial.tsv.in images.tsv.in ports.tsv.in certs.tsv.in security.tsv.in previews.tsv.in data.tsv.in ops-result.tsv.in; do
		p6_target=${p6_fixture%.in}
		case "$p6_target" in
		apps.initial.tsv) p6_target=apps/apps.tsv ;;
		ops-result.tsv) p6_target=ops/last.tsv ;;
		*) p6_target=${p6_target%%.*}/$p6_target ;;
		esac
		sed -e "s/__NOW__/$p6_now/g" \
			-e "s/__PREVIEW_DEPLOYED__/$p6_preview_deployed/g" \
			-e "s/__PREVIEW_EXPIRES__/$p6_preview_expires/g" \
			"$fixtures/$p6_fixture" > "/ajo/state/$p6_target"
	done
	sed -e "s/__NOW__/$p6_now/g" \
		-e "s/__PREVIEW_DEPLOYED__/$p6_preview_deployed/g" \
		-e "s/__PREVIEW_EXPIRES__/$p6_preview_expires/g" \
		"$fixtures/backup-receipt.tsv.in" > /ajo/data/backup-receipt.tsv
	cp "$fixtures/seeded-app.log" /ajo/logs/seeded-app/ctr.log
	cp "$fixtures/stopped-app.log" /ajo/logs/stopped-app/ctr.log
	mkfifo /ajo/ops/requests
	p6_world_complete=1
)

p6_admin_world_remove() {
	rm -rf /ajo
}
