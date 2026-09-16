#!/bin/sh
# Private host-domain records and ingress coordination. Sourcing does no I/O.
# AWK programs own their literal field expressions.
# Migration request variables intentionally stay inside its subshell.
# shellcheck disable=SC2034,SC2016,SC2030,SC2031

domain_root=/var/lib/ajo-domains
domain_registry=$domain_root/state.json
domain_transaction=$domain_root/transaction
domain_projection=/var/lib/ajo-state/domains/domains.tsv
domain_results=/var/lib/ajo-ops/domains/results
domain_origins_root=/var/lib/ajo-origins
domain_ingress_lock=/run/ajo-ingress.lock
domain_lib=/usr/local/libexec/ajo

domain_host() {
	[ "${#1}" -le 253 ] && printf '%s\n' "$1" | /bin/busybox awk '
		NR != 1 { bad = 1 }
		NR == 1 {
			if ($0 !~ /^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/) bad = 1
			n = split($0, labels, ".")
			for (i = 1; i <= n; i++)
				if (length(labels[i]) < 1 || length(labels[i]) > 63 || labels[i] ~ /^-/ || labels[i] ~ /-$/) bad = 1
		}
		END { exit bad || NR != 1 }
	'
}

domain_name() {
	case $1 in *.*) domain_host "$1" ;; *) return 1 ;; esac
}

domain_app() {
	case $1 in '' | *[!a-z0-9-]* | -* | *- | admin | host | ops | backup | bkp) return 1 ;; esac
	[ "${#1}" -le 32 ]
}

domain_lock() {
	[ ! -L "$domain_ingress_lock" ] || return 1
	if [ "$(/bin/busybox readlink /proc/self/fd/8 2>/dev/null || true)" != "$domain_ingress_lock" ]; then
		exec 8> "$domain_ingress_lock" || return 1
	fi
	/bin/busybox chmod 0600 "$domain_ingress_lock" && /bin/busybox flock 8
}

domain_load() {
	domain_hostname=$(/bin/busybox cat /etc/hostname) || return 1
	domain_host "$domain_hostname" || return 1
	[ -d "$domain_root" ] && [ ! -L "$domain_root" ] &&
		[ "$(/bin/busybox stat -c %u:%g:%a "$domain_root")" = 0:0:700 ] || return 1
	if [ ! -e "$domain_registry" ] && [ ! -L "$domain_registry" ]; then
		domain_state=$(jq -cn --arg host "$domain_hostname" '{schema:"ajo.domains/v1",host:$host,entries:[]}')
		return $?
	fi
	[ -f "$domain_registry" ] && [ ! -L "$domain_registry" ] &&
		[ "$(/bin/busybox stat -c %u:%g:%a "$domain_registry")" = 0:0:600 ] &&
		[ "$(/bin/busybox stat -c %s "$domain_registry")" -le 131072 ] || return 1
	# Keep the booleans explicit: active requires a completed proof, but a
	# verified name can still be waiting for origin, issuance or reload.
	jq -e '
		def hostname: type == "string" and length <= 253 and
			test("^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$") and
			(split(".") | all(length >= 1 and length <= 63 and (startswith("-") | not) and (endswith("-") | not)));
		def fqdn: hostname and contains(".");
		def epoch: type == "number" and floor == . and . >= 1 and . < 1000000000000;
		type == "object" and (keys | sort) == ["entries","host","schema"] and
		.schema == "ajo.domains/v1" and (.host | hostname) and
		(.entries | type == "array" and length <= 152 and all(
			type == "object" and (keys | sort) == ["active","app","detail","expires","name","proof","verified"] and
			(.app | type == "string" and test("^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$") and . != "admin" and . != "host" and . != "ops" and . != "backup" and . != "bkp") and
			(.name | fqdn) and (.proof | type == "string" and test("^[a-f0-9]{64}$")) and
			(.expires | epoch) and (.verified | type == "boolean") and (.active | type == "boolean") and
			(.detail | type == "string" and test("^[a-z0-9_]{1,64}$")) and ((.active | not) or .verified))) and
		(.entries | group_by(.app) | all(length <= 8)) and
		([.entries[].name] | length == (unique | length)) and
		(.host as $host | all(.entries[]; .name != $host and (.name | endswith("." + $host) | not)))
	' "$domain_registry" >/dev/null || return 1
	domain_state=$(/bin/busybox cat "$domain_registry") || return 1
}

domain_current() {
	[ "$(printf '%s' "$domain_state" | jq -r .host)" = "$domain_hostname" ]
}

domain_store() {
	domain_new=$(/bin/busybox mktemp "$domain_root/.state.XXXXXX") || return 1
	if printf '%s\n' "$domain_state" > "$domain_new" &&
		/bin/busybox chmod 0600 "$domain_new" && /bin/busybox chown 0:0 "$domain_new" &&
		/bin/busybox sync -f "$domain_new" && /bin/busybox mv -f "$domain_new" "$domain_registry" &&
		/bin/busybox sync -f "$domain_root"; then
		return 0
	fi
	/bin/busybox rm -f -- "$domain_new"
	return 1
}

domain_operator() {
	/bin/busybox timeout -k 5 30 /bin/busybox su -s /bin/ash ajo-ops -c "$1" 8>&- 9>&-
}

domain_port_of() {
	domain_app "$1" || return 1
	domain_port=$(/bin/busybox awk -F '\t' -v app="$1" '
		$1 == "port" && $2 == app { port = $3; count++ }
		END { if (count != 1) exit 1; print port }
	' /var/lib/ajo-state/ports/ports.tsv) || return 1
	case $domain_port in 808[1-9] | 809[0-9]) ;; *) return 1 ;; esac
}

domain_target() {
	domain_port_of "$1" || return 1
	domain_operator "podman container exists '$1'" >/dev/null 2>&1 || return 1
	domain_mounts=$(domain_operator "podman inspect --format '{{range .Mounts}}{{println .Source}}{{end}}' '$1'") || return 1
	if printf '%s\n' "$domain_mounts" | /bin/busybox grep -Eq '^(/var/lib/ajo-ops(/|$)|/var/lib/ajo-bkp(/|$)|/var/lib/ajo-data$)'; then
		return 1
	fi
}

domain_actual_origin() {
	# Inspect returns only this exact public setting, never Config.Env as a dump.
	domain_template='{{range .Config.Env}}{{if ge (len .) 8}}{{if eq (slice . 0 8) "APP_URL="}}{{println .}}{{end}}{{end}}{{end}}'
	domain_actual=$(domain_operator "podman inspect --format '$domain_template' '$1'")
}

# Each App sees only its own immutable mount; replacing the file in this
# directory also updates running containers without touching their environment.
domain_origins_document() {
	domain_generated=https://$1.$domain_hostname
	[ "$1" != admin ] || domain_generated=https://$domain_hostname
	domain_host "${domain_generated#https://}" || return 1
	printf '%s' "$domain_state" | jq -c --arg app "$1" --arg generated "$domain_generated" \
		'{schema:"ajo.origins/v1",origins:([$generated] + [.entries[] | select(.app == $app and .verified) | "https://" + .name])}'
}

domain_origins_directory() {
	[ -d "$domain_origins_root" ] && [ ! -L "$domain_origins_root" ] &&
		[ "$(/bin/busybox stat -c %u:%g:%a "$domain_origins_root")" = 0:0:755 ] || return 1
	domain_origins_dir=$domain_origins_root/$1
	if [ ! -e "$domain_origins_dir" ] && [ ! -L "$domain_origins_dir" ]; then
		/bin/busybox mkdir -m 0755 "$domain_origins_dir" &&
			/bin/busybox chown 0:0 "$domain_origins_dir" && /bin/busybox sync -f "$domain_origins_root" || return 1
	fi
	[ -d "$domain_origins_dir" ] && [ ! -L "$domain_origins_dir" ] &&
		[ "$(/bin/busybox stat -c %u:%g:%a "$domain_origins_dir")" = 0:0:755 ]
}

domain_origins_store() {
	domain_origins_directory "$1" || return 1
	domain_origins_value=$(domain_origins_document "$1") || return 1
	domain_origins_temp=$(/bin/busybox mktemp "$domain_origins_dir/.origins.XXXXXX") || return 1
	if printf '%s\n' "$domain_origins_value" > "$domain_origins_temp" &&
		/bin/busybox chmod 0444 "$domain_origins_temp" && /bin/busybox chown 0:0 "$domain_origins_temp" &&
		/bin/busybox sync -f "$domain_origins_temp" &&
		/bin/busybox mv -f "$domain_origins_temp" "$domain_origins_dir/origins.json" &&
		/bin/busybox sync -f "$domain_origins_dir"; then return 0; fi
	/bin/busybox rm -f -- "$domain_origins_temp"
	return 1
}

domain_configured_origin() {
	domain_env=/var/lib/ajo-env/$1.env
	domain_wanted=https://$1.$domain_hostname
	if [ -e "$domain_env" ] || [ -L "$domain_env" ]; then
		[ -f "$domain_env" ] && [ ! -L "$domain_env" ] &&
			[ "$(/bin/busybox stat -c %u:%g:%a "$domain_env")" = 1000:1000:600 ] || return 1
		domain_wanted=$(/bin/busybox awk -v generated="$domain_wanted" '
			index($0, "APP_URL=") == 1 { value = substr($0, 9); count++ }
			END { if (count > 1) exit 1; print count == 0 ? generated : value }
		' "$domain_env") || return 1
	fi
	case $domain_wanted in https://*) ;; *) return 1 ;; esac
	domain_canonical=${domain_wanted#https://}; domain_canonical=${domain_canonical%/}
	domain_name "$domain_canonical" || return 1
	printf '%s\n' "$domain_wanted"
}

domain_origin_ready() {
	domain_configured_origin "$1" >/dev/null || return 1
	domain_actual_origin "$1" && [ "$domain_actual" = "APP_URL=$domain_wanted" ] || return 1
	domain_template='{{range .Config.Env}}{{if ge (len .) 17}}{{if eq (slice . 0 17) "AJO_ORIGINS_FILE="}}{{println .}}{{end}}{{end}}{{end}}'
	domain_setting=$(domain_operator "podman inspect --format '$domain_template' '$1'") || return 1
	[ "$domain_setting" = AJO_ORIGINS_FILE=/ajo/origin/origins.json ] || return 1
	domain_template='{{range .Mounts}}{{if eq .Destination "/ajo/origin"}}{{printf "%s|%t\n" .Source .RW}}{{end}}{{end}}'
	domain_mount=$(domain_operator "podman inspect --format '$domain_template' '$1'") || return 1
	[ "$domain_mount" = "$domain_origins_root/$1|false" ]
}

domain_origin() {
	domain_origin_ready "$1" || return 1
	domain_origin_file=$domain_origins_root/$1/origins.json
	[ -f "$domain_origin_file" ] && [ ! -L "$domain_origin_file" ] &&
		[ "$(/bin/busybox stat -c %u:%g:%a "$domain_origin_file")" = 0:0:444 ] &&
		[ "$(/bin/busybox stat -c %s "$domain_origin_file")" -le 4096 ] || return 1
	domain_expected=$(domain_origins_document "$1") || return 1
	jq -e --argjson expected "$domain_expected" --arg origin "https://$2" --arg canonical "https://$domain_canonical" \
		'. == $expected and (.origins | index($origin) != null and index($canonical) != null)' "$domain_origin_file" >/dev/null
}

# The running artifact must actually admit this Host. Inspecting injected env
# and mounts alone cannot distinguish an older runtime that ignores the file.
domain_probe() {
	domain_probe_file=$(/bin/busybox mktemp "$domain_root/.probe.XXXXXX") || return 1
	domain_probe_status=0
	(ulimit -f 32; /bin/busybox timeout -k 2 8 /usr/bin/wget --server-response --max-redirect=0 \
		--tries=1 --timeout=5 --header="Host: $1" -O /dev/null http://127.0.0.1/ 8>&- 9>&-) \
		> "$domain_probe_file" 2>&1 || domain_probe_status=$?
	domain_probe_ok=1
	if { [ "$domain_probe_status" = 0 ] || [ "$domain_probe_status" = 8 ]; } &&
		[ "$(/bin/busybox stat -c %s "$domain_probe_file")" -le 16384 ]; then
		/bin/busybox awk -v origin="https://$1" '
			/^  HTTP\/1[.][01] [0-9][0-9][0-9]([ \r]|$)/ { responses++; status = $2 + 0 }
			/^  [^ :]+:/ {
				field = tolower($1); value = $0
				sub(/^[ \t]*[^:]+:[ \t]*/, "", value); sub(/[ \t\r]+$/, "", value)
				if (field == "x-ajo-origins:") { markers++; if (value != "v1") bad = 1 }
				if (field == "location:") { locations++; location = value }
			}
			END {
				if (bad || responses != 1 || markers != 1) exit 1
				if (status >= 200 && status < 300) exit 0
				if (status < 300 || status >= 400 || locations != 1 || location == "") exit 1
				if (location == origin || index(location, origin "/") == 1 || index(location, origin "?") == 1 || index(location, origin "#") == 1) exit 0
				if (location ~ /^\/\// || location ~ /[\\[:cntrl:]]/ || location ~ /^[^\/?#]*:/) exit 1
				exit 0
			}
		' "$domain_probe_file" && domain_probe_ok=0
	fi
	/bin/busybox rm -f -- "$domain_probe_file" || return 1
	return "$domain_probe_ok"
}

# Every verified alias requires the runtime origin contract. This marker is
# a bounded capability acknowledgement; Host routing and ownership remain host
# enforced.
domain_probe_retry() {
	domain_probe_attempt=0
	while [ "$domain_probe_attempt" -lt "$2" ]; do
		domain_probe "$1" && return 0
		domain_probe_attempt=$((domain_probe_attempt + 1))
		[ "$domain_probe_attempt" -lt "$2" ] && /bin/busybox sleep 1
	done
	return 1
}

domain_runtime_required() {
	printf '%s' "$domain_state" | jq -e --arg app "$1" 'any(.entries[]; .app == $app and .verified)' >/dev/null
}

domain_runtime_compatible() {
	# The engine emits the marker only after loading the complete managed
	# manifest. Probe the generated route once; alias admission itself is checked
	# when each alias is activated.
	domain_probe "$1.$domain_hostname"
}

domain_names() {
	domain_current || return 0
	printf '%s' "$domain_state" | jq -r '.entries[] | select(.verified) | .name'
}

domain_rows() {
	domain_current || return 0
	domain_list=$(printf '%s' "$domain_state" | jq -r '.entries[] | select(.verified) | [.app,.name] | @tsv') || return 1
	while IFS="$(printf '\t')" read -r domain_unit domain_name_value; do
		[ -n "$domain_unit" ] || continue
		domain_port_of "$domain_unit" || return 1
		printf '%s\t%s\t%s\n' "$domain_unit" "$domain_name_value" "$domain_port"
	done <<AJO_DOMAIN_ROWS
$domain_list
AJO_DOMAIN_ROWS
}

domain_vhost() {
	domain_name "$1" || return 1
	domain_digest=$(printf '%s' "$1" | /bin/busybox sha256sum) || return 1
	domain_digest=${domain_digest%% *}
	[ "${#domain_digest}" -eq 64 ] || return 1
	case $domain_digest in *[!a-f0-9]*) return 1 ;; esac
	printf '/etc/nginx/http.d/40-domain-%s.conf\n' "$domain_digest"
}

domain_site_matches() {
	/bin/busybox awk -v name="$2;" -v port="http://127.0.0.1:$3;" '
		$1 == "server" { selected = 0 }
		$1 == "server_name" { selected = ($2 == name); if (selected) names++ }
		selected && $1 == "proxy_pass" && $2 == port { ports++ }
		END { exit names != 1 || ports != 1 }
	' "$1"
}

domain_routed() {
	for domain_material in "/etc/ssl/ajo/$2.pem" "/etc/ssl/ajo/$2.key"; do
		[ -f "$domain_material" ] && [ ! -L "$domain_material" ] && [ -s "$domain_material" ] || return 1
	done
	domain_http_site=$(domain_vhost "$2") || return 1
	for domain_site in "$domain_http_site" /etc/nginx/http.d/20-tls.conf; do
		[ -f "$domain_site" ] && [ ! -L "$domain_site" ] || return 1
		domain_site_matches "$domain_site" "$2" "$3" || return 1
	done
}

# Convert each installed App-named block once. The recorded exact name and
# stable port must agree before either path can be replaced or removed.
domain_migrate() {
	(
		domain_current || exit 0
		for domain_old_site in /etc/nginx/http.d/40-domain-*.conf; do
			[ -e "$domain_old_site" ] || { [ ! -L "$domain_old_site" ] || exit 1; continue; }
			domain_old_app=${domain_old_site##*/40-domain-}; domain_old_app=${domain_old_app%.conf}
			domain_app "$domain_old_app" || continue
			[ -f "$domain_old_site" ] && [ ! -L "$domain_old_site" ] &&
				[ "$(/bin/busybox stat -c %u:%g:%a "$domain_old_site")" = 0:0:644 ] || exit 1
			domain_old_name=$(/bin/busybox awk '$1 == "server_name" { sub(/;$/, "", $2); print $2 }' "$domain_old_site") || exit 1
			domain_name "$domain_old_name" && domain_port_of "$domain_old_app" || exit 1
			printf '%s' "$domain_state" | jq -e --arg app "$domain_old_app" --arg name "$domain_old_name" \
				'.entries[] | select(.app == $app and .name == $name and .verified)' >/dev/null || exit 1
			domain_site_matches "$domain_old_site" "$domain_old_name" "$domain_port" || exit 1
			domain_next_site=$(domain_vhost "$domain_old_name") || exit 1
			if [ -e "$domain_next_site" ] || [ -L "$domain_next_site" ]; then
				[ -f "$domain_next_site" ] && [ ! -L "$domain_next_site" ] &&
					domain_site_matches "$domain_next_site" "$domain_old_name" "$domain_port" || exit 1
			fi
			domain_random=$(/bin/busybox od -An -N16 -tx1 /dev/urandom) || exit 1
			domain_nonce=$(printf '%s' "$domain_random" | /bin/busybox tr -d ' \n') || exit 1
			[ "${#domain_nonce}" -eq 32 ] || exit 1
			request_id=domain-migrate-$domain_nonce request_op=migrate request_app=$domain_old_app request_name=$domain_old_name
			domain_begin || exit 1
			if ! /bin/busybox mv -f "$domain_old_site" "$domain_next_site" ||
				{ [ "$1" != boot ] && { ! /usr/sbin/nginx -t 8>&- 9>&- >/dev/null 2>&1 ||
					! /usr/sbin/nginx -s reload 8>&- 9>&- >/dev/null 2>&1; }; } || ! domain_commit; then
				domain_recover "$1" || exit 1
				exit 1
			fi
			domain_recover "$1" || exit 1
		done
	)
}

domain_project() {
	[ -d "${domain_projection%/*}" ] && [ ! -L "${domain_projection%/*}" ] || return 1
	domain_items=$(printf '%s' "$domain_state" | jq -r '.entries[] | [.app,.name,.active,.detail] | @tsv') || return 1
	domain_view=$(/bin/busybox mktemp "${domain_projection%/*}/.domains.XXXXXX") || return 1
	{
		printf 'schema\tajo.domains.state/v1\ngenerated\t%s\nresult\tready\nreason\t\n' "$(/bin/busybox date +%s)"
		if domain_current; then
			while IFS="$(printf '\t')" read -r domain_unit domain_name_value domain_active domain_detail; do
				[ -n "$domain_unit" ] || continue
				if [ "$domain_active" = true ] && { ! domain_target "$domain_unit" || ! domain_origin "$domain_unit" "$domain_name_value"; }; then
					domain_active=false
					domain_detail=origin_mismatch
				elif [ "$domain_active" = true ] && ! domain_routed "$domain_unit" "$domain_name_value" "$domain_port"; then
					domain_active=false
					domain_detail=ingress_unconfirmed
				fi
				printf 'domain\t%s\t%s\t%s\t%s\n' "$domain_unit" "$domain_name_value" "$domain_active" "$domain_detail"
			done <<AJO_DOMAIN_VIEW
$domain_items
AJO_DOMAIN_VIEW
		fi
	} > "$domain_view" && /bin/busybox chmod 0644 "$domain_view" &&
		/bin/busybox mv -f -- "$domain_view" "$domain_projection" && return 0
	/bin/busybox rm -f -- "$domain_view"
	return 1
}

# The only undo targets: no path supplied by an App or a receipt is interpreted.
domain_path() {
	case $1 in
		state) domain_file=$domain_registry ;;
		http) domain_file=$(domain_vhost "$domain_jname") || return 1 ;;
		legacy) domain_file=/etc/nginx/http.d/40-domain-$domain_japp.conf ;;
		origins) domain_file=$domain_origins_root/$domain_japp/origins.json ;;
		tls) domain_file=/etc/nginx/http.d/20-tls.conf ;;
		acme) domain_file=/etc/acme-client.conf ;;
		cert) domain_file=/etc/ssl/ajo/$domain_jname.pem ;;
		key) domain_file=/etc/ssl/ajo/$domain_jname.key ;;
		*) return 1 ;;
	esac
}

domain_begin() {
	[ ! -e "$domain_transaction" ] && [ ! -L "$domain_transaction" ] || return 1
	domain_stage=$domain_root/preparing
	/bin/busybox mkdir -m 0700 "$domain_stage" || return 1
	domain_japp=$request_app
	domain_jname=$request_name
	domain_origins_directory "$domain_japp" || return 1
	domain_present='[]'
	for domain_part in state http tls acme cert key origins legacy; do
		domain_path "$domain_part" || return 1
		[ ! -L "$domain_file" ] || return 1
		if [ -e "$domain_file" ]; then
			[ -f "$domain_file" ] || return 1
			/bin/busybox cp -p "$domain_file" "$domain_stage/$domain_part" &&
				/bin/busybox sync -f "$domain_stage/$domain_part" || return 1
			domain_present=$(printf '%s' "$domain_present" | jq -c --arg part "$domain_part" '. + [$part]') || return 1
		fi
	done
	jq -cn --arg id "$request_id" --arg op "$request_op" --arg app "$request_app" --arg name "$request_name" \
		--argjson files "$domain_present" \
		'{schema:"ajo.domain.undo/v2",id:$id,op:$op,app:$app,name:$name,phase:"undo",files:$files}' \
		> "$domain_stage/meta.json" && /bin/busybox sync -f "$domain_stage/meta.json" &&
		/bin/busybox sync -f "$domain_stage" && /bin/busybox mv "$domain_stage" "$domain_transaction" &&
		/bin/busybox sync -f "$domain_root"
}

domain_commit() {
	for domain_part in state http tls acme cert key origins legacy; do
		domain_path "$domain_part" || return 1
		[ ! -e "$domain_file" ] || /bin/busybox sync -f "$domain_file" || return 1
		/bin/busybox sync -f "${domain_file%/*}" || return 1
	done
	jq '.phase = "committed"' "$domain_transaction/meta.json" > "$domain_transaction/.meta" &&
		/bin/busybox sync -f "$domain_transaction/.meta" &&
		/bin/busybox mv "$domain_transaction/.meta" "$domain_transaction/meta.json" &&
		/bin/busybox sync -f "$domain_transaction"
}

domain_receipt() {
	# Correlated results are readable only through the explicit --ops mount.
	domain_challenge=
	domain_expiry=0
	if [ "$1" = pending ]; then
		domain_challenge=$(printf '%s' "$domain_state" | jq -r --arg app "$request_app" --arg name "$request_name" '.entries[] | select(.app == $app and .name == $name) | .proof') || return 1
		domain_expiry=$(printf '%s' "$domain_state" | jq -r --arg app "$request_app" --arg name "$request_name" '.entries[] | select(.app == $app and .name == $name) | .expires') || return 1
	fi
	domain_answer=$(/bin/busybox mktemp "$domain_results/.result.XXXXXX") || return 1
	if jq -cn --arg id "$request_id" --arg op "$request_op" --arg app "$request_app" --arg name "$request_name" \
		--arg state "$1" --arg detail "$2" --arg challenge "$domain_challenge" --argjson expires "$domain_expiry" \
		--argjson generated "$(/bin/busybox date +%s)" \
		'{schema:"ajo.domain.result/v1",id:$id,operation:$op,app:$app,domain:$name,state:$state,detail:$detail,challenge:$challenge,expires:$expires,generated:$generated}' \
		> "$domain_answer" && /bin/busybox chmod 0644 "$domain_answer" &&
		/bin/busybox sync -f "$domain_answer" && /bin/busybox mv -f "$domain_answer" "$domain_results/$request_id.json" &&
		/bin/busybox sync -f "$domain_results"; then return 0; fi
	/bin/busybox rm -f -- "$domain_answer"
	return 1
}

# These two fixed staging directories are never authoritative. Moving a
# completed transaction away before unlinking makes interrupted cleanup safe.
domain_cleanup() {
	for domain_discard in "$domain_root/preparing" "$domain_root/finished"; do
		[ -e "$domain_discard" ] || { [ ! -L "$domain_discard" ] || return 1; continue; }
		[ -d "$domain_discard" ] && [ ! -L "$domain_discard" ] &&
			[ "$(/bin/busybox stat -c %u:%g:%a "$domain_discard")" = 0:0:700 ] || return 1
		/bin/busybox rm -f -- "$domain_discard/state" "$domain_discard/http" "$domain_discard/tls" \
			"$domain_discard/acme" "$domain_discard/cert" "$domain_discard/key" "$domain_discard/origins" "$domain_discard/legacy" \
			"$domain_discard/.meta" "$domain_discard/meta.json" && /bin/busybox rmdir "$domain_discard" || return 1
	done
	/bin/busybox sync -f "$domain_root"
}

domain_recover() {
	domain_cleanup || return 1
	[ -e "$domain_transaction" ] || { [ ! -L "$domain_transaction" ]; return; }
	[ -d "$domain_transaction" ] && [ ! -L "$domain_transaction" ] &&
		[ "$(/bin/busybox stat -c %u:%g:%a "$domain_transaction")" = 0:0:700 ] || return 1
	domain_meta=$domain_transaction/meta.json
	[ -f "$domain_meta" ] && [ ! -L "$domain_meta" ] &&
		[ "$(/bin/busybox stat -c %u:%g:%a "$domain_meta")" = 0:0:600 ] &&
		[ "$(/bin/busybox stat -c %s "$domain_meta")" -le 2048 ] || return 1
	jq -e 'type == "object" and (keys | sort) == ["app","files","id","name","op","phase","schema"] and
		.schema == "ajo.domain.undo/v2" and (.id | type == "string" and test("^[A-Za-z0-9-]{1,64}$")) and
		(.app | type == "string") and (.name | type == "string") and
		(.op == "add" or .op == "check" or .op == "remove" or .op == "migrate") and (.phase == "undo" or .phase == "committed") and
		(.files | type == "array" and length <= 8 and length == (unique | length) and
			all(. == "state" or . == "http" or . == "tls" or . == "acme" or . == "cert" or . == "key" or . == "origins" or . == "legacy"))' \
		"$domain_meta" >/dev/null || return 1
	domain_japp=$(jq -r .app "$domain_meta") && domain_app "$domain_japp" || return 1
	domain_jname=$(jq -r .name "$domain_meta") && domain_name "$domain_jname" || return 1
	domain_phase=$(jq -r .phase "$domain_meta") || return 1
	if [ "$domain_phase" = undo ]; then
		for domain_part in state http tls acme cert key origins legacy; do
			domain_path "$domain_part" || return 1
			[ ! -L "$domain_file" ] || return 1
			if jq -e --arg part "$domain_part" '.files | index($part) != null' "$domain_meta" >/dev/null; then
				domain_copy=$domain_transaction/$domain_part
				[ -f "$domain_copy" ] && [ ! -L "$domain_copy" ] || return 1
				/bin/busybox cp -p "$domain_copy" "$domain_file.ajo-undo" &&
					/bin/busybox sync -f "$domain_file.ajo-undo" &&
					/bin/busybox mv -f "$domain_file.ajo-undo" "$domain_file" || return 1
			else
				/bin/busybox rm -f -- "$domain_file" || return 1
			fi
			/bin/busybox sync -f "${domain_file%/*}" || return 1
		done
		# Before nginx starts, first-boot owns validation. Live recovery must
		# confirm that restored configuration has reached the running master.
		if [ "$1" != boot ]; then
			/usr/sbin/nginx -t 8>&- 9>&- >/dev/null 2>&1 &&
				/usr/sbin/nginx -s reload 8>&- 9>&- >/dev/null 2>&1 || return 1
		fi
	fi
	# Keep an unconfirmed result and its undo record if publication fails.
	(
		request_id=$(jq -r .id "$domain_meta") && request_op=$(jq -r .op "$domain_meta") || exit 1
		request_app=$domain_japp request_name=$domain_jname
		domain_load || exit 1
		if [ "$request_op" = migrate ]; then :
		elif [ "$domain_phase" = undo ]; then domain_receipt interrupted recovered
		elif [ "$request_op" = add ]; then domain_receipt pending txt_required
		else domain_receipt succeeded "$request_op"; fi
	) || return 1
	/bin/busybox mv "$domain_transaction" "$domain_root/finished" &&
		/bin/busybox sync -f "$domain_root" && domain_cleanup
}
