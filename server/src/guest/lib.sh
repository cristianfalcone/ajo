#!/bin/sh
# Names, the platform's environment names, ports, App cgroups, projections,
# request receipts, proxy blocks, certificate blocks, HTTPS redirects, the
# deployment journal, boundary entry and the APK installed database shared by
# the guest programs. Sourcing does no I/O.
# nginx variables in the proxy block and jq programs are literal text.
# shellcheck disable=SC2016

# App names are lowercase labels of letters, digits and inner hyphens joined by
# single dots. Every helper that builds a path or a mount from a name checks it.
app_name() {
	case $1 in '' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*) return 1 ;; esac
}

# What a request may deploy or operate: an App or one environment of it
# (`<environment>.<app>`), each label at most 32 characters.
app_admissible() {
	app_name "$1" || return 1
	case ${1#*.} in *.*) return 1 ;; esac
	admissible_first=${1%%.*}
	admissible_last=${1##*.}
	[ "${#admissible_first}" -le 32 ] && [ "${#admissible_last}" -le 32 ]
}

# A DNS host name: the App name grammar within the DNS lengths. Checked where a
# host name enters from outside: the metadata hostname and a requested domain.
valid_host() {
	app_name "$1" && [ "${#1}" -le 253 ] || return 1
	host_rest=$1
	while :; do
		host_label=${host_rest%%.*}
		[ "${#host_label}" -le 63 ] || return 1
		[ "$host_label" != "$host_rest" ] || return 0
		host_rest=${host_rest#*.}
	done
}

# The environment names app-launch gives every App. The image configuration
# supplies the required names it sets unless the environment file lists them;
# any other name a sealed descriptor requires must be in the environment file,
# where a deployment also writes APP_SECRET. app-env reads this list.
# shellcheck disable=SC2034
platform_names='AJO_ORIGINS_FILE APP_URL'

# The loopback ports `port claim` gives: 8080, the host name's upstream, is the
# admin's, and 8081 to 9079 go to the others. As project IDs (100000 + port)
# they stay clear of the backup and import projects.
port_valid() {
	case $1 in [1-9][0-9][0-9][0-9]) [ "$1" -ge 8080 ] && [ "$1" -le 9079 ] ;; *) return 1 ;; esac
}

# The loopback port `port claim` assigned to an App.
port_of() {
	port_claimed=$(awk -F '\t' -v app="$1" '
		$1 == "port" && $2 == app { port = $3; count++ }
		END { if (count != 1) exit 1; print port }
	' /var/lib/ajo-state/ports/ports.tsv) && port_valid "$port_claimed" || return 1
	printf '%s\n' "$port_claimed"
}

# The cgroup that holds an App's launcher and payload. Tenant Apps share /ajo
# and its memory ceiling; the admin stays outside it, so a tenant overcommit
# is OOM-killed inside /ajo. Host work past the reserve is a global OOM, which
# takes the admin last.
cgroup_of() {
	case $1 in admin) printf '/ajo-admin\n' ;; *) printf '/ajo/%s\n' "$1" ;; esac
}

# deploy_journal <file> <jq filter>: the filter's output for one deployment
# journal of the current format, which app-deploy writes and recovery, the
# domain barrier and retirement read back. The whole record is checked first,
# as a regular file of at most 8 KiB: exact keys, grammars (the target is
# app_admissible), bounds and the relations between mode, phase and state.
# Anything else is corruption.
deploy_journal() {
	[ -f "$1" ] && [ ! -L "$1" ] && [ "$(stat -c %s "$1")" -le 8192 ] || return 1
	jq -ers 'def whole: type == "number" and floor == . and . >= 0 and . < 1000000000000;
		select(length == 1) | .[0] | select(type == "object" and
		keys == ["cleaned","deadline","detail","environment","finished","generated","https","id","mode",
			"ops","phase","previous","previous_ops","schema","sha256","size","state","target","url","version"] and
		.schema == "ajo.deploy.journal/v6" and
		(.id | type == "string" and test("^[0-9a-f]{32}$")) and
		(.target | type == "string" and
			test("^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?([.][a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?)?$")) and
		(.mode == "upload" or .mode == "ssh" or .mode == "config" or .mode == "activate") and
		(.size | whole) and (.deadline | whole) and (.generated | whole and . > 0) and (.finished | whole) and
		(if .mode == "config" or .mode == "activate" then
			.size == 0 and .sha256 == "" and .ops == "" and (.version == "") == (.mode == "config")
		else .size > 0 and (.sha256 | type == "string" and test("^[0-9a-f]{64}$")) end) and
		(.mode != "upload" or (.ops == "" and .size <= 134217728 and .deadline > 0)) and
		(.version | type == "string" and test("^(v[1-9][0-9]{0,11})?$")) and
		(.previous | type == "string" and test("^((sha256:)?[0-9a-f]{64})?$")) and
		(.ops == "" or .ops == "--ops") and (.previous_ops == "" or .previous_ops == "--ops") and
		(.phase == "prepared" or .phase == "replacing" or .phase == "ready" or .phase == "terminal") and
		(.state == "running" or .state == "succeeded" or .state == "failed" or .state == "refused" or .state == "interrupted") and
		(.detail | type == "string" and test("^[a-z][a-z0-9_]{0,79}$")) and
		(.url | type == "string" and test("^(https://[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?)?$")) and
		(.state != "succeeded" or .url != "") and
		(.https | type == "string" and test("^(ready|pending [a-z0-9_]{1,64})?$")) and
		(.environment | type == "boolean") and (.cleaned | type == "boolean") and
		(if .state == "running" then .phase != "terminal" and .finished == 0 and (.cleaned | not)
		else .phase == "terminal" and .finished > 0 end) and
		(.phase == "prepared" or .phase == "terminal" or .environment)) | '"$2" "$1"
}

# The private outcomes of typed requests, one JSON receipt per request ID. The
# operator owns this leaf and only the --ops mount reads it.
receipts=/var/lib/ajo-ops/results

# receipt <kind> <id> <target> <state> <detail> <generated> [<fields>]: publish
# one request's outcome as <kind>.<id>.json by one rename. <fields> is a JSON
# object with the kind's own fields. Lifecycle and domain receipts are retired
# here; deployment and configuration receipts leave with their journal. Runs as
# the operator; root reaches it through su.
receipt() {
	case $2 in '' | *[!A-Za-z0-9-]*) return 1 ;; esac
	[ "${#2}" -le 64 ] || return 1
	receipt_fields=${7-}
	[ -n "$receipt_fields" ] || receipt_fields='{}'
	receipt_json=$(jq -cn --arg id "$2" --arg kind "$1" --arg target "$3" --arg state "$4" \
		--arg detail "$5" --argjson generated "$6" --argjson fields "$receipt_fields" \
		'{schema:"ajo.receipt/v1",id:$id,kind:$kind,target:$target,state:$state,detail:$detail,
		generated:$generated} + $fields') || return 1
	case $1 in
		ops) receipts_retire ops 3600 || return 1 ;;
		domain) receipts_retire domain 86400 || return 1 ;;
	esac
	receipt_new=$(mktemp "$receipts/.new.XXXXXX") || return 1
	if printf '%s\n' "$receipt_json" > "$receipt_new" && chmod 0644 "$receipt_new" &&
		sync -f "$receipt_new" && mv -f -- "$receipt_new" "$receipts/$1.$2.json" && sync -f "$receipts"
	then
		return 0
	fi
	rm -f -- "$receipt_new"
	return 1
}

# receipts_retire <kind> <seconds>: remove this kind's receipts older than
# <seconds> and all but the newest 127, so the next one keeps the kind at 128.
# Only regular files named by the ID grammar are listed or removed; links are
# neither followed nor touched.
receipts_retire() {
	retire_now=$(date -u +%s) || return 1
	retire_rows=
	for retire_path in "$receipts/$1".*.json; do
		retire_id=${retire_path#"$receipts/$1."}
		case ${retire_id%.json} in '' | *[!A-Za-z0-9-]*) continue ;; esac
		[ -f "$retire_path" ] && [ ! -L "$retire_path" ] || continue
		retire_time=$(stat -c %Y "$retire_path") || return 1
		retire_rows="$retire_rows$retire_time $retire_path
"
	done
	[ -n "$retire_rows" ] || return 0
	retire_sorted=$(sort -rn <<AJO_RETIRE
$retire_rows
AJO_RETIRE
) || return 1
	retire_old=$(awk -v now="$retire_now" -v age="$2" \
		'NF == 2 && (++kept > 127 || now - $1 > age) { print $2 }' <<AJO_RETIRE
$retire_sorted
AJO_RETIRE
) || return 1
	[ -n "$retire_old" ] || return 0
	while IFS= read -r retire_path; do
		rm -f -- "$retire_path" || return 1
	done <<AJO_RETIRE
$retire_old
AJO_RETIRE
}

# publish <path> <schema> <result> <reason> [<rows>]: replace a public
# projection whole, header first, by one rename; readers never see a torn file.
# The caller owns its single-writer lock.
publish() {
	publish_temp=$(mktemp "${1%/*}/.ajo.XXXXXX") || return 1
	if printf 'schema\t%s\ngenerated\t%s\nresult\t%s\nreason\t%s\n' \
		"$2" "$(date -u +%s)" "$3" "$4" > "$publish_temp" &&
		{ [ -z "${5-}" ] || printf '%s\n' "$5" >> "$publish_temp"; } &&
		chmod 0644 "$publish_temp" && mv -f -- "$publish_temp" "$1"
	then
		return 0
	fi
	rm -f -- "$publish_temp"
	return 1
}

# installed_packages <db>: one `package<TAB>version<TAB>origin` line per record
# of the APK installed database; a package without an origin is its own. A
# record without a name or version fails the read.
installed_packages() {
	awk '
		function emit() {
			if (pkg == "" || ver == "") bad = 1
			else print pkg "\t" ver "\t" (org == "" ? pkg : org)
			pkg = ""; ver = ""; org = ""
		}
		/^P:/ { pkg = substr($0, 3) }
		/^V:/ { ver = substr($0, 3) }
		/^o:/ { org = substr($0, 3) }
		/^$/ { if (pkg != "" || ver != "") emit() }
		END { if (pkg != "" || ver != "") emit(); exit bad }
	' "$1"
}

# proxy_location <port> [<name>]: the proxied locations of a server block for
# the App on <port>. The block sets $ajo_app_cookie. Every proxy overwrites
# X-Forwarded-For with its socket peer, which the admin's TRUST_PROXY relies
# on; only the admin, on the host port 8080, takes the upload request policy.
# A port 80 block passes its <name>: its proxied locations include the name's
# HTTPS redirect, which exists only while the TLS site serves the name. The
# include is a glob, so a missing file is no error, and matches only the
# name's own file, never that of a name beginning with `<name>.conf`.
proxy_location() {
	proxy_https=
	[ -z "${2-}" ] || proxy_https="include /etc/nginx/ajo-https/$2.con[f];"
	printf '\tlocation / {\n'
	[ -z "$proxy_https" ] || printf '\t\t%s\n' "$proxy_https"
	printf '%s\n' \
		"		proxy_pass http://127.0.0.1:$1;" \
		'		proxy_http_version 1.1;' \
		'		proxy_buffering off;' \
		'		proxy_set_header Host $host;' \
		'		proxy_set_header Cookie $ajo_app_cookie;' \
		'		proxy_set_header X-Forwarded-For $remote_addr;' \
		'		proxy_set_header X-Forwarded-Proto $scheme;' \
		'		proxy_connect_timeout 5s;' \
		'		proxy_read_timeout 30s;' \
		'		proxy_intercept_errors on;' \
		'		error_page 502 504 = @absent;'
	if [ "$1" = 8080 ]; then
		# The admin receives uploads as bounded chunks, streamed. A nested
		# location inherits neither proxy_pass nor the redirect's return.
		printf '\t\tlocation /api/uploads {\n'
		[ -z "$proxy_https" ] || printf '\t\t\t%s\n' "$proxy_https"
		printf '%s\n' \
			'			proxy_pass http://127.0.0.1:8080;' \
			'			client_max_body_size 512k;' \
			'			proxy_request_buffering off;' \
			'		}'
	fi
	printf '%s\n' \
		'	}' \
		'	location @absent {' \
		'		return 503;' \
		'	}'
}

# https_redirects: one redirect include per name the installed TLS site
# serves, and none for any other name, so port 80 redirects a name exactly
# while HTTPS answers it. The includes sit inside the proxied location: ACME
# challenges keep their own location and never redirect. Sets https_changed
# when a file changed; the caller validates and reloads nginx. Runs as root.
# shellcheck disable=SC2034 # the caller reads https_changed
https_redirects() {
	https_changed=
	https_names=
	if [ -f /etc/nginx/http.d/20-tls.conf ]; then
		https_names=$(/bin/busybox awk '$1 == "server_name" { sub(/;$/, "", $2); print $2 }' \
			/etc/nginx/http.d/20-tls.conf) || return 1
	fi
	for https_file in /etc/nginx/ajo-https/*.conf; do
		[ -e "$https_file" ] || [ -L "$https_file" ] || continue
		https_name=${https_file##*/}
		if ! printf '%s\n' "$https_names" | /bin/busybox grep -Fxq "${https_name%.conf}"; then
			/bin/busybox rm -f -- "$https_file" || return 1
			https_changed=yes
		fi
	done
	for https_name in $https_names; do
		https_file=/etc/nginx/ajo-https/$https_name.conf
		# Staged outside the `<name>.con[f]` include glob.
		https_new=/etc/nginx/ajo-https/.$https_name.new
		https_line='return 308 https://$host$request_uri;'
		[ "$(/bin/busybox cat "$https_file" 2>/dev/null)" != "$https_line" ] || continue
		printf '%s\n' "$https_line" > "$https_new" &&
			/bin/busybox chmod 0644 "$https_new" &&
			/bin/busybox mv -f -- "$https_new" "$https_file" || return 1
		https_changed=yes
	done
}

# acme_domain <name> <authority>: one acme-client domain block, after a blank line.
acme_domain() {
	printf '\ndomain %s {\n' "$1"
	printf '\tdomain key "/etc/ssl/ajo/%s.key"\n' "$1"
	printf '\tdomain full chain certificate "/etc/ssl/ajo/%s.pem"\n' "$1"
	printf '\tchallengedir "/var/www/acme"\n'
	printf '\tsign with %s\n}\n' "$2"
}

# enter_boundary <cgroup> <app-boundary verb> [<app>]: root moves this process
# into a bounded cgroup, and the process finds itself there before it lets
# podman or a parser run.
enter_boundary() {
	boundary_cgroup=$1
	shift
	doas /usr/local/libexec/ajo/app-boundary "$@" "$$" &&
		/bin/busybox awk -F: -v expected="$boundary_cgroup" '
			$1 == "0" && $2 == "" && $3 == expected { found++ }
			END { exit found == 1 ? 0 : 1 }
		' /proc/self/cgroup
}

# Running operator containers as `<full id> <name>` lines. Rootless podman state
# is the operator's, so root asks through the operator.
operator_containers() {
	su -s /bin/ash ajo-ops -c "podman ps --no-trunc --format '{{.ID}} {{.Names}}'" 9>&-
}
