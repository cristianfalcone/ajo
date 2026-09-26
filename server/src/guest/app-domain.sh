#!/bin/sh
# Owner operations reach this root helper through the typed operations FIFO.
set -u
umask 077
LC_ALL=C
export LC_ALL
# shellcheck source=domain.sh
. /usr/local/libexec/ajo/domain

[ "$(/bin/busybox id -u)" = 0 ] || exit 1

refuse() { domain_receipt refused "$1"; exit 1; }
failed() {
	if [ -f "$domain_transaction/meta.json" ] && jq -e '.phase == "committed"' "$domain_transaction/meta.json" >/dev/null; then
		domain_recover live && domain_load && domain_project
		exit $?
	fi
	# A failed undo stays durable and blocks later writes. Never replace that
	# uncertainty with a successful receipt merely because files exist.
	if domain_recover live && domain_load && domain_project; then
		domain_receipt failed "$1" || exit 1
	fi
	exit 1
}

case ${1-}:$# in
	origins:2)
		# Launcher names include staging and private previews. Each directory
		# stays below the fixed root and contains only public allowed origins.
		case $2 in '' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) exit 2 ;; esac
		[ "${#2}" -le 65 ] || exit 2
		domain_lock && [ ! -e "$domain_transaction" ] && domain_load && domain_current &&
			domain_origins_store "$2" || exit 1
		jq -er '.origins[0]' "$domain_origins_root/$2/origins.json"
		exit $?
		;;
	verify:2 | verify:3)
		# Launcher identities also include admin, staging and dotted previews.
		case $2 in '' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) exit 2 ;; esac
		[ "${#2}" -le 65 ] || exit 2
		[ "$#" -eq 2 ] || [ "$3" = --wait ] || exit 2
		# Callers serialize replacement; this read-only check takes only the
		# ingress lock, preserving the deployment-to-ingress lock order.
		domain_lock && [ ! -e "$domain_transaction" ] && domain_load && domain_current || exit 1
		domain_runtime_required "$2" || exit 0
		# Registry-backed aliases are limited to ordinary App identities.
		domain_app "$2" || exit 1
		if [ "$#" -eq 2 ]; then domain_runtime_compatible "$2"; exit $?; fi
		domain_verify_attempt=0
		while [ "$domain_verify_attempt" -lt 10 ]; do
			domain_runtime_compatible "$2" && exit 0
			domain_verify_attempt=$((domain_verify_attempt + 1))
			[ "$domain_verify_attempt" -lt 10 ] && /bin/busybox sleep 2
		done
		exit 1
		;;
	reconcile:1)
		# Called with the deployment lock held by the waiting parent.
		domain_lock && domain_recover live && domain_load && domain_migrate live && domain_project
		exit $?
		;;
	project:1)
		domain_lock && [ ! -e "$domain_transaction" ] && domain_load && domain_project
		exit $?
		;;
	recover:1) request_op=recover ;;
	request:5)
		request_id=$2 request_op=$3 request_app=$4 request_name=$5
		case $request_id in '' | *[!A-Za-z0-9-]*) exit 2 ;; esac
		[ "${#request_id}" -le 64 ] && domain_app "$request_app" && domain_name "$request_name" || exit 2
		case $request_op in add | check | remove) ;; *) exit 2 ;; esac
		;;
	*) printf 'app-domain: request <id> <add|check|remove> <app> <domain>, recover, project, or verify <app>\n' >&2; exit 2 ;;
esac

# Reconcile deployments before taking their lock: the operator recovery owns
# that lock itself. Recheck journals after acquiring it to close the handoff.
/bin/busybox timeout -k 5 300 /bin/busybox su -s /bin/ash ajo-ops -c "$domain_lib/app-deploy recover" 8>&- 9>&- >/dev/null 2>&1 || exit 1
domain_deploy_lock=/var/lib/ajo-ops/deploy/lock
[ -f "$domain_deploy_lock" ] && [ ! -L "$domain_deploy_lock" ] &&
	[ "$(/bin/busybox stat -c %u:%g:%a "$domain_deploy_lock")" = 1000:1000:600 ] || exit 1
exec 9>> "$domain_deploy_lock" || exit 1
/bin/busybox flock 9 || exit 1
for domain_deploy_journal in /var/lib/ajo-ops/deploy/journals/*.json; do
	[ -e "$domain_deploy_journal" ] || continue
	[ -f "$domain_deploy_journal" ] && [ ! -L "$domain_deploy_journal" ] &&
		[ "$(/bin/busybox stat -c %s "$domain_deploy_journal")" -le 8192 ] &&
		jq -e 'type == "object" and
			(if .schema == "ajo.deploy.journal/v1" then
				keys == ["deadline","detail","finished","generated","id","mode","ops","phase","previous","schema","sha256","size","state","target","version"] and
				(.mode == "upload" or .mode == "ssh")
			elif .schema == "ajo.deploy.journal/v2" then
				keys == ["cleaned","deadline","detail","environment","finished","generated","id","mode","ops","phase","previous","schema","sha256","size","state","target","version"] and
				(.environment | type == "boolean") and .cleaned == true and (.mode == "upload" or .mode == "ssh" or .mode == "config")
			elif .schema == "ajo.deploy.journal/v3" then
				keys - ["previous_ops"] == ["cleaned","deadline","detail","environment","finished","generated","held","id","legacy","mode","ops","phase","previous","schema","sha256","size","state","target","version"] and
				(.environment | type == "boolean") and (.legacy | type == "boolean") and .cleaned == true and .held == "" and
				(.mode == "upload" or .mode == "ssh" or .mode == "config" or .mode == "activate")
			else false end) and
			.phase == "terminal" and (.state == "succeeded" or .state == "failed" or .state == "refused" or .state == "interrupted")' \
			"$domain_deploy_journal" >/dev/null || exit 1
done
domain_lock && domain_recover live && domain_load && domain_current && domain_migrate live || exit 1
[ "$request_op" != recover ] || { domain_project; exit $?; }
[ -d "$domain_results" ] && [ ! -L "$domain_results" ] &&
	[ "$(/bin/busybox stat -c %u:%g:%a "$domain_results")" = 0:0:755 ] || exit 1

# The ID is immutable. A retry reads its previous outcome; changing the tuple
# under the same ID cannot turn a refused request into another operation.
request_result=$domain_results/$request_id.json
if [ -e "$request_result" ] || [ -L "$request_result" ]; then
	[ -f "$request_result" ] && [ ! -L "$request_result" ] &&
		[ "$(/bin/busybox stat -c %u:%g:%a "$request_result")" = 0:0:644 ] &&
		[ "$(/bin/busybox stat -c %s "$request_result")" -le 2048 ] &&
		jq -e --arg id "$request_id" --arg op "$request_op" --arg app "$request_app" --arg name "$request_name" \
		'.schema == "ajo.domain.result/v1" and .id == $id and .operation == $op and .app == $app and .domain == $name' \
		"$request_result" >/dev/null || exit 1
	exit 0
fi
# Bound private result retention without following names or symlinks supplied
# through the FIFO. Requests still present remain idempotent for 24 hours.
request_now=$(/bin/busybox date +%s) || exit 1
result_count=0
for domain_old in "$domain_results"/*.json; do
	[ -e "$domain_old" ] || continue
	[ -f "$domain_old" ] && [ ! -L "$domain_old" ] || exit 1
	domain_old_id=${domain_old##*/}; domain_old_id=${domain_old_id%.json}
	case $domain_old_id in '' | *[!A-Za-z0-9-]*) exit 1 ;; esac
	[ "${#domain_old_id}" -le 64 ] || exit 1
	domain_age=$(/bin/busybox stat -c %Y "$domain_old") || exit 1
	if [ "$((request_now - domain_age))" -gt 86400 ]; then
		/bin/busybox rm -f -- "$domain_old" || exit 1
	else result_count=$((result_count + 1)); fi
done
[ "$result_count" -lt 128 ] || exit 1

case $request_name in "$domain_hostname" | *".$domain_hostname") refuse reserved_domain ;; esac
domain_entry=$(printf '%s' "$domain_state" | jq -c --arg app "$request_app" --arg name "$request_name" '.entries[] | select(.app == $app and .name == $name)') || exit 1
if printf '%s' "$domain_state" | jq -e --arg app "$request_app" --arg name "$request_name" \
	'.entries[] | select(.name == $name and .app != $app)' >/dev/null; then refuse domain_claimed; fi

case $request_op in
	add)
		domain_target "$request_app" || refuse target_unavailable
		if [ -n "$domain_entry" ]; then
			if [ "$(printf '%s' "$domain_entry" | jq -r .verified)" = true ]; then
				domain_receipt succeeded already_registered; exit $?
			fi
			if [ "$(printf '%s' "$domain_entry" | jq -r .expires)" -gt "$request_now" ]; then
				domain_receipt pending txt_required; exit $?
			fi
		fi
		[ "$(printf '%s' "$domain_state" | jq '.entries | length')" -lt 152 ] || [ -n "$domain_entry" ] || refuse registry_full
		[ "$(printf '%s' "$domain_state" | jq --arg app "$request_app" '[.entries[] | select(.app == $app)] | length')" -lt 8 ] || [ -n "$domain_entry" ] || refuse app_domains_full
		# The challenge is an ownership proof, never an authorization credential.
		domain_random=$(/bin/busybox od -An -N32 -tx1 /dev/urandom) || exit 1
		domain_proof=$(printf '%s' "$domain_random" | /bin/busybox tr -d ' \n') || exit 1
		[ "${#domain_proof}" -eq 64 ] || exit 1
		domain_begin || failed snapshot_failed
		domain_state=$(printf '%s' "$domain_state" | jq -c --arg app "$request_app" --arg name "$request_name" \
			--arg proof "$domain_proof" --argjson expires "$((request_now + 3600))" \
			'.entries |= (map(select(.app != $app or .name != $name)) + [{app:$app,name:$name,proof:$proof,expires:$expires,verified:false,active:false,detail:"txt_required"}])') || failed registry_failed
		if ! domain_store || ! domain_commit; then failed registry_failed; fi
		;;
	check)
		[ -n "$domain_entry" ] || refuse domain_missing
		domain_target "$request_app" || refuse target_unavailable
		domain_origin_ready "$request_app" || refuse origin_mismatch
		if [ "$(printf '%s' "$domain_entry" | jq -r .verified)" != true ]; then
			[ "$(printf '%s' "$domain_entry" | jq -r .expires)" -gt "$request_now" ] || refuse challenge_expired
			domain_proof=$(printf '%s' "$domain_entry" | jq -r .proof) || exit 1
			domain_dns=$(/bin/busybox mktemp "$domain_root/.dns.XXXXXX") || exit 1
			# Timeout and a process file-size limit bound resolver output without
			# hiding its exit status behind a successful pipeline tail.
			domain_dns_status=0
			(ulimit -f 32; /bin/busybox timeout -k 2 10 /bin/busybox nslookup -type=TXT "_ajo.$request_name") \
				> "$domain_dns" 2>&1 || domain_dns_status=$?
			if [ "$domain_dns_status" -ne 0 ] || [ "$(/bin/busybox stat -c %s "$domain_dns")" -gt 16384 ]; then
				/bin/busybox rm -f -- "$domain_dns"
				refuse dns_unavailable
			fi
			# BusyBox prints the owner and first TXT string on one line. DNS
			# owners are case-insensitive; the complete nonce is not. Refuse
			# foreign TXT owners, including text that injects another output line.
			# shellcheck disable=SC2016 # AWK fields are not shell expansions.
			domain_matches=$(/bin/busybox awk -v owner="_ajo.$request_name" -v wanted="text = \"ajo-domain=$domain_proof\"" '
				/\ttext = "/ {
					separator = index($0, "\t")
					if (tolower(substr($0, 1, separator - 1)) != owner) { bad = 1; next }
					if (substr($0, separator + 1) == wanted) found++
				}
				END { print bad ? 0 : found + 0 }
			' "$domain_dns") || domain_matches=0
			/bin/busybox rm -f -- "$domain_dns" || exit 1
			[ "$domain_matches" = 1 ] || refuse txt_missing
		fi
		domain_begin || failed snapshot_failed
		domain_state=$(printf '%s' "$domain_state" | jq -c --arg app "$request_app" --arg name "$request_name" \
			'(.entries[] | select(.app == $app and .name == $name)) |= (.verified = true | .active = false | .detail = "issuing")') || failed registry_failed
		domain_store || failed registry_failed
		if ! domain_origins_store "$request_app" || ! domain_origin "$request_app" "$request_name"; then
			failed origin_mismatch
		fi
		"$domain_lib/app-vhost" "$request_app" "$domain_port" "$request_name" >/dev/null 2>&1 || failed http_failed
		# nginx reload is asynchronous; keep the exact marker/Host check while
		# allowing its new worker a short bounded handoff.
		domain_probe_retry "$request_name" 5 || failed update_required
		# Other names can fail independently. A fresh random nonce binds this
		# exact name's ACME outcome to this run, without a clock/mtime race.
		domain_random=$(/bin/busybox od -An -N32 -tx1 /dev/urandom) || failed entropy_failed
		domain_attempt=$(printf '%s' "$domain_random" | /bin/busybox tr -d ' \n') || failed entropy_failed
		[ "${#domain_attempt}" -eq 64 ] || failed entropy_failed
		AJO_DOMAIN_ATTEMPT=$domain_attempt "$domain_lib/renew-cert" >/dev/null 2>&1 || true
		domain_attempt_file=$domain_root/renewal.tsv
		# shellcheck disable=SC2016 # AWK fields are not shell expansions.
		if ! { [ -f "$domain_attempt_file" ] && [ ! -L "$domain_attempt_file" ] &&
			[ "$(/bin/busybox stat -c %u:%g:%a "$domain_attempt_file")" = 0:0:600 ] &&
			[ "$(/bin/busybox stat -c %s "$domain_attempt_file")" -le 65536 ] &&
			/bin/busybox awk -F '\t' -v attempt="$domain_attempt" -v name="$request_name" '
				NR == 1 { if (NF != 2 || $1 != "attempt" || $2 != attempt) bad = 1; next }
				NF != 4 || $1 != "cert" { bad = 1 }
				$2 == name { found++; if ($3 != "ok" || ($4 != "current" && $4 != "renewed")) bad = 1 }
				END { exit bad || found != 1 }
			' "$domain_attempt_file"; }; then failed tls_failed; fi
		if ! { [ -s "/etc/ssl/ajo/$request_name.pem" ] && [ -s "/etc/ssl/ajo/$request_name.key" ] &&
			/bin/busybox grep -Fxq "	server_name $request_name;" /etc/nginx/http.d/20-tls.conf &&
			/usr/sbin/nginx -t 8>&- 9>&- >/dev/null 2>&1 &&
			/usr/sbin/nginx -s reload 8>&- 9>&- >/dev/null 2>&1; }; then failed tls_failed; fi
		domain_state=$(printf '%s' "$domain_state" | jq -c --arg app "$request_app" --arg name "$request_name" \
			'(.entries[] | select(.app == $app and .name == $name)) |= (.active = true | .detail = "active")') || failed registry_failed
		if ! domain_store || ! domain_commit; then failed registry_failed; fi
		;;
	remove)
		[ -n "$domain_entry" ] || refuse domain_missing
		if [ "$(printf '%s' "$domain_entry" | jq -r .verified)" = true ]; then
			domain_configured_origin "$request_app" >/dev/null || refuse origin_unavailable
			case $domain_wanted in "https://$request_name" | "https://$request_name/") refuse origin_in_use ;; esac
			domain_exists=0
			domain_operator "podman container exists '$request_app'" >/dev/null 2>&1 || domain_exists=$?
			case $domain_exists in
				0)
					domain_actual_origin "$request_app" || refuse origin_unavailable
					case $domain_actual in "APP_URL=https://$request_name" | "APP_URL=https://$request_name/") refuse origin_in_use ;; esac
					[ "$domain_actual" = "APP_URL=$domain_wanted" ] || refuse origin_unavailable
					;;
				1) ;;
				*) refuse origin_unavailable ;;
			esac
		fi
		domain_begin || failed snapshot_failed
		domain_state=$(printf '%s' "$domain_state" | jq -c --arg app "$request_app" --arg name "$request_name" '.entries |= map(select(.app != $app or .name != $name))') || failed registry_failed
		domain_http_site=$(domain_vhost "$request_name") || failed retirement_failed
		if ! domain_store || ! /bin/busybox rm -f -- "$domain_http_site"; then failed registry_failed; fi
		"$domain_lib/renew-cert" >/dev/null 2>&1 || true
		if /bin/busybox grep -Fq "server_name $request_name;" /etc/nginx/http.d/20-tls.conf 2>/dev/null ||
			/bin/busybox grep -Fq "domain $request_name {" /etc/acme-client.conf; then failed retirement_failed; fi
		if ! /usr/sbin/nginx -t 8>&- 9>&- >/dev/null 2>&1 ||
			! /usr/sbin/nginx -s reload 8>&- 9>&- >/dev/null 2>&1; then failed retirement_failed; fi
		domain_origins_store "$request_app" || failed retirement_failed
		if ! /bin/busybox rm -f -- "/etc/ssl/ajo/$request_name.pem" "/etc/ssl/ajo/$request_name.key" ||
			! domain_commit; then failed retirement_failed; fi
		;;
esac
# Recovery also finalizes committed receipts. A crash in the gap is completed
# from the same durable transaction on the next operation or boot.
domain_recover live && domain_load && domain_project
