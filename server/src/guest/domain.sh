#!/bin/sh
# Private host-domain records and ingress coordination. Sourcing does no I/O.
# AWK programs own their literal field expressions.
# shellcheck disable=SC2034,SC2016

domain_root=/var/lib/ajo-domains
domain_registry=$domain_root/state.json
domain_transaction=$domain_root/transaction
domain_projection=/var/lib/ajo-state/domains/domains.tsv
domain_results=/var/lib/ajo-ops/domains/results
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
		[ "$(/bin/busybox stat -c %s "$domain_registry")" -le 65536 ] || return 1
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
		(.entries | type == "array" and length <= 19 and all(
			type == "object" and (keys | sort) == ["active","app","detail","expires","name","proof","verified"] and
			(.app | type == "string" and test("^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$") and . != "admin" and . != "host" and . != "ops" and . != "backup" and . != "bkp") and
			(.name | fqdn) and (.proof | type == "string" and test("^[a-f0-9]{64}$")) and
			(.expires | epoch) and (.verified | type == "boolean") and (.active | type == "boolean") and
			(.detail | type == "string" and test("^[a-z0-9_]{1,64}$")) and ((.active | not) or .verified))) and
		([.entries[].app] | length == (unique | length)) and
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

domain_origin() {
	domain_env=/var/lib/ajo-env/$1.env
	[ -f "$domain_env" ] && [ ! -L "$domain_env" ] &&
		[ "$(/bin/busybox stat -c %u:%g:%a "$domain_env")" = 1000:1000:600 ] || return 1
	domain_wanted=$(/bin/busybox awk '
		index($0, "APP_URL=") == 1 { value = substr($0, 9); count++ }
		END { if (count != 1) exit 1; print value }
	' "$domain_env") || return 1
	case $domain_wanted in "https://$2" | "https://$2/") ;; *) return 1 ;; esac
	domain_actual_origin "$1" || return 1
	case $domain_actual in "APP_URL=https://$2" | "APP_URL=https://$2/") ;; *) return 1 ;; esac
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

domain_routed() {
	for domain_material in "/etc/ssl/ajo/$2.pem" "/etc/ssl/ajo/$2.key"; do
		[ -f "$domain_material" ] && [ ! -L "$domain_material" ] && [ -s "$domain_material" ] || return 1
	done
	for domain_site in "/etc/nginx/http.d/40-domain-$1.conf" /etc/nginx/http.d/20-tls.conf; do
		[ -f "$domain_site" ] && [ ! -L "$domain_site" ] || return 1
		/bin/busybox awk -v name="$2;" -v port="http://127.0.0.1:$3;" '
			$1 == "server" { selected = 0 }
			$1 == "server_name" { selected = ($2 == name); if (selected) names++ }
			selected && $1 == "proxy_pass" && $2 == port { ports++ }
			END { exit names != 1 || ports != 1 }
		' "$domain_site" || return 1
	done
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
		http) domain_file=/etc/nginx/http.d/40-domain-$domain_japp.conf ;;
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
	domain_present='[]'
	for domain_part in state http tls acme cert key; do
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
		'{schema:"ajo.domain.undo/v1",id:$id,op:$op,app:$app,name:$name,phase:"undo",files:$files}' \
		> "$domain_stage/meta.json" && /bin/busybox sync -f "$domain_stage/meta.json" &&
		/bin/busybox sync -f "$domain_stage" && /bin/busybox mv "$domain_stage" "$domain_transaction" &&
		/bin/busybox sync -f "$domain_root"
}

domain_commit() {
	for domain_part in state http tls acme cert key; do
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
		domain_challenge=$(printf '%s' "$domain_state" | jq -r --arg app "$request_app" '.entries[] | select(.app == $app) | .proof') || return 1
		domain_expiry=$(printf '%s' "$domain_state" | jq -r --arg app "$request_app" '.entries[] | select(.app == $app) | .expires') || return 1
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
			"$domain_discard/acme" "$domain_discard/cert" "$domain_discard/key" \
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
		.schema == "ajo.domain.undo/v1" and (.id | type == "string" and test("^[A-Za-z0-9-]{1,64}$")) and
		(.app | type == "string") and (.name | type == "string") and
		(.op == "add" or .op == "check" or .op == "remove") and (.phase == "undo" or .phase == "committed") and
		(.files | type == "array" and length <= 6 and length == (unique | length) and
			all(. == "state" or . == "http" or . == "tls" or . == "acme" or . == "cert" or . == "key"))' \
		"$domain_meta" >/dev/null || return 1
	domain_japp=$(jq -r .app "$domain_meta") && domain_app "$domain_japp" || return 1
	domain_jname=$(jq -r .name "$domain_meta") && domain_name "$domain_jname" || return 1
	domain_phase=$(jq -r .phase "$domain_meta") || return 1
	if [ "$domain_phase" = undo ]; then
		for domain_part in state http tls acme cert key; do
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
		if [ "$domain_phase" = undo ]; then domain_receipt interrupted recovered
		elif [ "$request_op" = add ]; then domain_receipt pending txt_required
		else domain_receipt succeeded "$request_op"; fi
	) || return 1
	/bin/busybox mv "$domain_transaction" "$domain_root/finished" &&
		/bin/busybox sync -f "$domain_root" && domain_cleanup
}
