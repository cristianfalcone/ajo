#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# renew-cert [<name>]: obtain and renew the certificates of the names this
# host serves, or of one of them, and publish per-name outcomes.
set -u

renew_config=/etc/acme-client.conf
[ "$#" -le 1 ] || {
	printf '[ajo] [error] renew-cert: usage: renew-cert [<name>]\n' >&2
	exit 2
}
renew_only=${1-}

umask 077
# shellcheck source=lib.sh
. /usr/local/libexec/ajo/lib.sh
# shellcheck source=domain.sh
. /usr/local/libexec/ajo/domain
domain_lock || exit 1
[ ! -e "$domain_transaction" ] ||
	[ "$(/bin/busybox readlink /proc/self/fd/9 2>/dev/null || true)" = /var/lib/ajo-ops/deploy/lock ] || exit 1
domain_load && domain_current || exit 1

# app-domain may pass the nonce it minted to request a private receipt of
# this exact run. Periodic renewal needs no receipt. This is independent of
# wall-clock resolution.
renew_attempt=${AJO_DOMAIN_ATTEMPT-}
unset AJO_DOMAIN_ATTEMPT

renew_name=$(/bin/busybox cat /etc/hostname) && [ -n "$renew_name" ] || {
	printf '[ajo] [error] renew-cert: the host has no name\n' >&2
	exit 1
}
[ -f "$renew_config" ] || {
	printf '[ajo] [error] renew-cert: no configuration at %s\n' "$renew_config" >&2
	exit 1
}

renew_cert=/etc/ssl/ajo/$renew_name.pem
renew_key=/etc/ssl/ajo/$renew_name.key
renew_site=/etc/nginx/http.d/20-tls.conf

# Every App this host serves, read from the vhosts root itself rendered
# (fixed templates, never App-supplied text). A name that is not strictly
# one App label under the host is refused loudly instead of skipped: the
# vhost tree carrying a foreign name is corruption worth stopping on, not
# working around.
app_entries=
app_names=
for app_site in /etc/nginx/http.d/30-app-*.conf; do
	[ -f "$app_site" ] || continue
	site_name=$(/bin/busybox awk \
		'$1 == "server_name" { gsub(";", "", $2); print $2; exit }' \
		"$app_site") || site_name=
	site_label=${site_name%".$renew_name"}
	if [ "$site_label" = "$site_name" ]; then
		printf '[ajo] [error] renew-cert: %s names a host it does not belong to\n' \
			"$app_site" >&2
		exit 1
	fi
	app_name "$site_label" || {
		printf '[ajo] [error] renew-cert: %s carries an invalid app label\n' \
			"$app_site" >&2
		exit 1
	}
	site_port=$(/bin/busybox awk \
		'$1 == "proxy_pass" { gsub(";", "", $2); sub(/.*:/, "", $2); print $2; exit }' \
		"$app_site") || site_port=
	port_valid "$site_port" || {
		printf '[ajo] [error] renew-cert: %s proxies a port outside the claimed range\n' \
			"$app_site" >&2
		exit 1
	}
	app_names="$app_names $site_name"
	app_entries="$app_entries$site_name $site_port
"
done

# Custom names are admitted by the host registry, never by relaxing the
# generated-vhost suffix check above. Ports are durable across replacements;
# a transiently absent container cannot withdraw an already admitted route.
domain_aliases=$(domain_rows) || exit 1
while IFS="$(printf '\t')" read -r domain_app_value site_name site_port; do
	[ -n "$domain_app_value" ] || continue
	app_names="$app_names $site_name"
	app_entries="$app_entries$site_name $site_port
"
done <<AJO_CUSTOM_DOMAINS
$domain_aliases
AJO_CUSTOM_DOMAINS

case " $renew_name$app_names " in
	*" ${renew_only:-$renew_name} "*) ;;
	*)
		printf '[ajo] [error] renew-cert: %s is not a name this host serves\n' "$renew_only" >&2
		exit 2
		;;
esac

# One certificate per name this host serves: the host's own (the admin) and
# one per App -- truly independent, because Apps can belong to different
# clients: no App's handshake enumerates another's names, and no App's
# failed challenge can stall anyone else's renewal. Environments will ride
# their App's certificate when they exist. The desired configuration is one
# domain block per name around the authority block this wrapper must never
# rewrite -- one authority, one home, preserved verbatim.
authority_block=$(/bin/busybox awk \
	'/^authority /, /^}/' "$renew_config") || authority_block=
authority_name=$(printf '%s\n' "$authority_block" |
	/bin/busybox awk 'NR == 1 { print $2 }') || authority_name=
case $authority_name in
	'' | *[!a-z0-9-]*)
		printf '[ajo] [error] renew-cert: the configuration carries no authority to preserve\n' >&2
		exit 1
		;;
esac

renew_config_temp=$renew_config.ajo
{
	printf '%s\n' "$authority_block"
	for domain_name in $renew_name$app_names; do
		acme_domain "$domain_name" "$authority_name"
	done
} > "$renew_config_temp" || {
	/bin/busybox rm -f -- "$renew_config_temp"
	printf '[ajo] [error] renew-cert: cannot render the configuration\n' >&2
	exit 1
}
old_config=$(/bin/busybox cat "$renew_config")
new_config=$(/bin/busybox cat "$renew_config_temp")
if [ "$old_config" != "$new_config" ]; then
	if ! /bin/busybox chmod 0600 "$renew_config_temp" ||
		! /bin/busybox chown 0:0 "$renew_config_temp" ||
		! /bin/busybox mv -f "$renew_config_temp" "$renew_config"
	then
		/bin/busybox rm -f -- "$renew_config_temp"
		printf '[ajo] [error] renew-cert: cannot install the configuration\n' >&2
		exit 1
	fi
else
	/bin/busybox rm -f -- "$renew_config_temp"
fi

# One name's block out of one configuration text, for the force decision.
domain_block() {
	printf '%s\n' "$2" | /bin/busybox awk -v d="$1" \
		'$1 == "domain" && $2 == d { f = 1 } f { print } f && /^}/ { exit }'
}

# Per-name renewal, failures isolated: one App's dead challenge must not
# stall the host or its neighbours. A name whose block changed shape while
# a certificate already exists is forced -- the change must land now, not
# at the next expiry; a fresh name needs no forcing, absence does that.
#
# Every attempt also becomes a row of the certs projection: the admin has no
# openssl and no business reading pem files -- what it alerts on is renewal
# FAILING, which precedes any expiry by the whole renewal window. A name this
# run does not attempt keeps its previous row.
certs_rows=
record_cert() {
	certs_rows="${certs_rows:+$certs_rows
}cert	$1	$2	$3"
}
previous_rows=
if [ -f /var/lib/ajo-state/certs/certs.tsv ]; then
	previous_rows=$(/bin/busybox awk -F '\t' '$1 == "cert" && NF == 4' \
		/var/lib/ajo-state/certs/certs.tsv) || exit 1
fi

# Failed attempts back off per name, doubling from 15 minutes to a day, so
# renewal stays under Let's Encrypt's five failed authorizations per name and
# hour. A request for one name comes from a person (a deployment, a domain
# check) and is attempted at once until the name has failed four times; from
# then on it waits out the backoff too, two hours or more, so a burst of
# deployments cannot spend the fifth. Root's private record holds
# `<name> <failures> <attempted>` for every name whose last attempt failed; a
# success drops its row.
renew_retry=$domain_root/retry.tsv
retry_rows=
if [ -e "$renew_retry" ] || [ -L "$renew_retry" ]; then
	if [ ! -f "$renew_retry" ] || [ -L "$renew_retry" ] ||
		! retry_rows=$(/bin/busybox cat "$renew_retry")
	then
		printf '[ajo] [error] renew-cert: cannot read the retry record\n' >&2
		exit 1
	fi
fi
retry_next=
record_retry() {
	retry_next="${retry_next:+$retry_next
}$1	$2	$3"
}
# keep <name>: carry the name's previous row and retry state unchanged.
keep() {
	keep_row=$(printf '%s\n' "$previous_rows" | /bin/busybox awk -F '\t' -v name="$1" '$2 == name')
	[ -z "$keep_row" ] || certs_rows="${certs_rows:+$certs_rows
}$keep_row"
	[ -z "$name_failures" ] || record_retry "$1" "$name_failures" "$name_attempted"
}

# The name reaches this host when its own nginx serves a fresh random file
# from the challenge directory at http://<name>/, that is when DNS points
# here. A name without a certificate is requested only then, so a missing
# record costs no failed authorization. The file holds a second random value
# that never travels in the URL, so a server that echoes the path fails.
# A name under localhost is loopback (RFC 6761), which no resolver here
# answers: its probe asks this host's nginx on 127.0.0.1 by the name.
probe() {
	probe_token=$(/bin/busybox od -An -N16 -tx1 /dev/urandom | /bin/busybox tr -d ' \n')
	probe_secret=$(/bin/busybox od -An -N16 -tx1 /dev/urandom | /bin/busybox tr -d ' \n')
	case $probe_token$probe_secret in '' | *[!0-9a-f]*) return 1 ;; esac
	[ "${#probe_token}" -eq 32 ] && [ "${#probe_secret}" -eq 32 ] || return 1
	probe_file=/var/www/acme/ajo-probe-$probe_token
	(umask 022; printf '%s\n' "$probe_secret" > "$probe_file") || return 1
	probe_address=$1
	probe_header=
	case $1 in
		*.localhost)
			probe_address=127.0.0.1
			probe_header="Host: $1"
			;;
	esac
	probe_answer=$(/bin/busybox timeout -k 2 10 /usr/bin/wget --connect-timeout=5 --read-timeout=5 \
		--max-redirect=0 --no-proxy --tries=1 --quiet --output-document=- \
		${probe_header:+"--header=$probe_header"} \
		"http://$probe_address/.well-known/acme-challenge/${probe_file##*/}" 2>/dev/null | /bin/busybox head -c 64)
	/bin/busybox rm -f -- "$probe_file"
	[ "$probe_answer" = "$probe_secret" ]
}

# The root first boot installs from user-data authenticates the ACME server
# named there, and only acme-client is given it. acme-client then trusts that
# root alone: OpenSSL also looks roots up by hash in SSL_CERT_DIR, which points
# at an empty directory whatever the image installs in /etc/ssl/certs.
renew_root=/etc/acme/local-root.pem

# acme <argument>...: run acme-client within a bound, leaving its status in
# acme_status and its output in acme_output. Its main process forks workers
# that block on the network, and a signal to it alone leaves them running, so
# it leads its own process group and a watcher ends the whole group: TERM
# after the bound, KILL five seconds later. Neither inherits the locks or this
# process's output, so nothing a stalled authority leaves behind can hold
# ingress or the caller. The HTTP-01 token is public input to nginx:
# acme-client opens it as 0444, while its key process independently forces
# private keys to owner-read-only. The wrapper stays private by default and
# relaxes only this child's umask.
acme_bound=90
acme() {
	acme_log=$(/bin/busybox mktemp "$domain_root/.acme.XXXXXX") || {
		printf '[ajo] [error] renew-cert: cannot hold acme-client output\n' >&2
		return 1
	}
	(
		umask 022
		if [ -f "$renew_root" ]; then
			SSL_CERT_FILE=$renew_root
			SSL_CERT_DIR=/var/empty
			export SSL_CERT_FILE SSL_CERT_DIR
		fi
		exec /bin/busybox setsid /usr/bin/acme-client "$@" \
			> "$acme_log" 2>&1 8>&- 9>&-
	) &
	acme_pid=$!
	/bin/busybox setsid /bin/sh -c '/bin/busybox sleep "$2" && kill -TERM -- "-$1" &&
		/bin/busybox sleep 5 && kill -KILL -- "-$1"' acme-watch "$acme_pid" "$acme_bound" \
		< /dev/null > /dev/null 2>&1 8>&- 9>&- &
	acme_watch=$!
	wait "$acme_pid" 2>/dev/null
	acme_status=$?
	# The watcher's own pid first: it may not lead its group yet.
	kill -KILL "$acme_watch" 2>/dev/null
	kill -KILL -- "-$acme_watch" 2>/dev/null
	wait "$acme_watch" 2>/dev/null
	# Workers a stalled or failed main process left behind.
	kill -KILL -- "-$acme_pid" 2>/dev/null
	acme_output=$(/bin/busybox cat -- "$acme_log")
	/bin/busybox rm -f -- "$acme_log"
}

renew_now=$(/bin/busybox date -u +%s) || exit 1
renew_failed=
renew_pending=
renew_reload=
for domain_name in $renew_name$app_names; do
	name_failures=
	name_attempted=
	name_retry=$(printf '%s\n' "$retry_rows" | /bin/busybox awk -F '\t' -v name="$domain_name" \
		'$1 == name && $2 ~ /^[1-9][0-9]{0,5}$/ && $3 ~ /^[1-9][0-9]{0,11}$/ { print $2, $3; exit }')
	if [ -n "$name_retry" ]; then
		name_failures=${name_retry% *}
		name_attempted=${name_retry#* }
	fi
	if [ -n "$renew_only" ] && [ "$domain_name" != "$renew_only" ]; then
		keep "$domain_name"
		continue
	fi
	if [ -n "$name_failures" ] && { [ -z "$renew_only" ] || [ "$name_failures" -ge 4 ]; }; then
		name_delay=900
		name_step=1
		while [ "$name_step" -lt "$name_failures" ] && [ "$name_delay" -lt 86400 ]; do
			name_delay=$((name_delay * 2))
			name_step=$((name_step + 1))
		done
		[ "$name_delay" -le 86400 ] || name_delay=86400
		# A minute of slack: the 15-minute run that scheduled a retry records
		# its attempt a little after the minute the next run starts on.
		if [ "$renew_now" -lt "$((name_attempted + name_delay - 60))" ]; then
			keep "$domain_name"
			renew_pending=yes
			continue
		fi
	fi
	if { [ ! -s "/etc/ssl/ajo/$domain_name.pem" ] || [ ! -s "/etc/ssl/ajo/$domain_name.key" ]; } &&
		! probe "$domain_name"
	then
		record_cert "$domain_name" failed name_unreachable
		[ -z "$name_failures" ] || record_retry "$domain_name" "$name_failures" "$name_attempted"
		renew_pending=yes
		continue
	fi
	name_force=
	if [ "$old_config" != "$new_config" ] &&
		[ -s "/etc/ssl/ajo/$domain_name.pem" ] &&
		[ "$(domain_block "$domain_name" "$old_config")" != \
			"$(domain_block "$domain_name" "$new_config")" ]
	then
		name_force=-F
	fi
	# shellcheck disable=SC2086
	acme $name_force -f "$renew_config" "$domain_name" || exit 1
	# Its own words reach the caller and syslog, except for a current name:
	# the overwhelmingly common outcome must stay silent.
	if [ "$acme_status" -ne 2 ] && [ -n "$acme_output" ]; then
		printf '%s\n' "$acme_output" | while IFS= read -r name_line; do
			printf '[ajo] %s\n' "$name_line"
		done >&2
	fi
	[ "$acme_status" -eq 0 ] || [ "$acme_status" -eq 2 ] ||
		record_retry "$domain_name" "$((${name_failures:-0} + 1))" "$renew_now"
	case $acme_status in
		2)
			record_cert "$domain_name" ok current
			;;
		0)
			if [ -s "/etc/ssl/ajo/$domain_name.pem" ] &&
				[ -s "/etc/ssl/ajo/$domain_name.key" ]
			then
				renew_reload=yes
				if [ "$domain_name" = "$renew_name" ]; then
					printf '[ajo] cert-renewed host=%s\n' "$domain_name"
				else
					printf '[ajo] cert-renewed app=%s\n' "$domain_name"
				fi
				record_cert "$domain_name" ok renewed
			else
				printf '[ajo] [error] renew-cert: acme-client reported success with no material\n' >&2
				renew_failed=yes
				record_cert "$domain_name" failed no_material
				record_retry "$domain_name" "$((${name_failures:-0} + 1))" "$renew_now"
			fi
			;;
		137 | 143)
			printf '[ajo] [error] renew-cert: acme-client timed out for %s\n' "$domain_name" >&2
			renew_failed=yes
			record_cert "$domain_name" failed acme_timeout
			;;
		*)
			printf '[ajo] [error] renew-cert: acme-client failed (%s) for %s\n' \
				"$acme_status" "$domain_name" >&2
			renew_failed=yes
			record_cert "$domain_name" failed "acme_status_$acme_status"
			;;
	esac
done

if [ "$retry_next" != "$retry_rows" ]; then
	retry_temp=$(/bin/busybox mktemp "$domain_root/.retry.XXXXXX") || exit 1
	if ! { [ -z "$retry_next" ] || printf '%s\n' "$retry_next" > "$retry_temp"; } ||
		! /bin/busybox chmod 0600 "$retry_temp" ||
		! /bin/busybox mv -f -- "$retry_temp" "$renew_retry"
	then
		/bin/busybox rm -f -- "$retry_temp"
		printf '[ajo] [error] renew-cert: cannot record the retry state\n' >&2
		exit 1
	fi
fi

# Publish what this run knew, name by name, the moment the attempts are
# done: a site-install failure below must not cost the projection its
# truth. A publish failure is a warning, not a failure of the renewal
# itself -- the file then ages, and aging is exactly what the admin alerts on.
publish /var/lib/ajo-state/certs/certs.tsv ajo.certs.state/v1 ready '' "$certs_rows" ||
	printf '[ajo] [warning] renew-cert: could not publish the certs projection\n' >&2

if [ -n "$renew_attempt" ]; then
	renew_receipt=$(/bin/busybox mktemp "$domain_root/.renewal.XXXXXX") || exit 1
	if ! printf 'attempt\t%s\n%s\n' "$renew_attempt" "$certs_rows" > "$renew_receipt" ||
		! /bin/busybox chmod 0600 "$renew_receipt" ||
		! /bin/busybox mv -f "$renew_receipt" "$domain_root/renewal.tsv"; then
		/bin/busybox rm -f -- "$renew_receipt"
		printf '[ajo] [error] renew-cert: cannot publish the attempt result\n' >&2
		exit 1
	fi
fi

# The TLS site serves every name whose material actually exists -- a block
# referencing files that are not there stops nginx from starting, which
# would take the plain-HTTP refusal down with it. A name whose issuance
# failed simply stays off :443 until a later run succeeds; nothing existing
# is removed, because a failed renewal never takes anything down.
renew_temp=$renew_site.ajo
: > "$renew_temp" || {
	printf '[ajo] [error] renew-cert: cannot write the TLS site\n' >&2
	exit 1
}
render_tls_block() {
	block_name=$1
	block_port=$2
	# The panel answers one operator, so a tight per-address ceiling costs
	# nothing there. A tenant App answers the public, where an office or a
	# carrier NAT puts many real users behind one address: the same tight
	# ceiling would read as an outage. Both stop a single address from
	# holding the shared ingress.
	block_connections=256
	[ "$block_port" != 8080 ] || block_connections=32
	{
		printf '%s\n' \
			"server {" \
			"	listen 443 ssl;" \
			"	listen [::]:443 ssl;" \
			"	server_name $block_name;" \
			"	if (\$ssl_server_name != \$host) { return 421; }" \
			"	limit_conn ajo_per_ip $block_connections;" \
			"	set \$ajo_app_cookie \$http_cookie;" \
			"	include /etc/nginx/ajo-guards/$block_name.con[f];" \
			"	ssl_certificate /etc/ssl/ajo/$block_name.pem;" \
			"	ssl_certificate_key /etc/ssl/ajo/$block_name.key;" \
			"	ssl_protocols TLSv1.2 TLSv1.3;" \
			"	ssl_prefer_server_ciphers off;" \
			"	ssl_session_timeout 1d;"
		# The host's SSH key fingerprints, for a client that trusts this
		# certificate and not yet the host key.
		[ "$block_name" != "$renew_name" ] || printf '%s\n' \
			"	location = /.well-known/ajo/host-keys {" \
			"		default_type text/plain;" \
			"		alias /var/lib/ajo-state/host-keys;" \
			"	}"
		proxy_location "$block_port"
		printf '}\n'
	} >> "$renew_temp"
}
if [ -s "$renew_cert" ] && [ -s "$renew_key" ]; then
	render_tls_block "$renew_name" 8080
fi
while IFS=' ' read -r site_name site_port; do
	[ -n "$site_name" ] || continue
	if [ -s "/etc/ssl/ajo/$site_name.pem" ] &&
		[ -s "/etc/ssl/ajo/$site_name.key" ]
	then
		render_tls_block "$site_name" "$site_port"
	fi
done <<AJO_TLS_APPS
$app_entries
AJO_TLS_APPS
if [ ! -s "$renew_temp" ] && [ ! -e "$renew_site" ]; then
	# Failed initial issuance has no site to withdraw and must not reload nginx.
	/bin/busybox rm -f -- "$renew_temp"
elif [ -f "$renew_site" ] && /bin/busybox cmp -s "$renew_temp" "$renew_site" &&
	[ -z "$renew_reload" ]
then
	/bin/busybox rm -f -- "$renew_temp"
else
	renew_previous=$renew_site.previous
	if [ -f "$renew_site" ]; then
		/bin/busybox cp "$renew_site" "$renew_previous" || renew_previous=
	else
		renew_previous=
	fi
	/bin/busybox chmod 0644 "$renew_temp"
	/bin/busybox chown 0:0 "$renew_temp"
	/bin/busybox mv -f "$renew_temp" "$renew_site" || {
		printf '[ajo] [error] renew-cert: cannot install the TLS site\n' >&2
		exit 1
	}
	# Validate before reloading, and undo before failing. A bad block that
	# reaches a reload does not degrade TLS -- it stops nginx, and plain HTTP
	# goes with it. Undo means the PREVIOUS site when there was one:
	# last-known-good keeps serving.
	if ! /usr/sbin/nginx -t 8>&- 9>&- >/dev/null 2>&1; then
		printf '[ajo] [error] renew-cert: the TLS site does not validate, removing it\n' >&2
		if [ -n "$renew_previous" ]; then
			/bin/busybox mv -f "$renew_previous" "$renew_site"
		else
			/bin/busybox rm -f -- "$renew_site"
		fi
		/usr/sbin/nginx -t 8>&- 9>&- >/dev/null 2>&1 ||
			printf '[ajo] [error] renew-cert: nginx is invalid even without it\n' >&2
		exit 1
	fi
	[ -z "$renew_previous" ] || /bin/busybox rm -f -- "$renew_previous"
	if ! /usr/sbin/nginx -s reload 8>&- 9>&- >/dev/null 2>&1; then
		printf '[ajo] [error] renew-cert: reload failed\n' >&2
		exit 1
	fi
	renew_reload='done'
fi

# Port 80 follows the installed TLS site: a name redirects to HTTPS exactly
# while its TLS block exists, so a pending certificate keeps port 80 serving.
if ! https_redirects; then
	printf '[ajo] [error] renew-cert: cannot write the HTTPS redirects\n' >&2
	exit 1
fi
if [ -n "$https_changed" ]; then
	if ! /usr/sbin/nginx -t 8>&- 9>&- >/dev/null 2>&1 ||
		! /usr/sbin/nginx -s reload 8>&- 9>&- >/dev/null 2>&1
	then
		printf '[ajo] [error] renew-cert: the HTTPS redirects did not load\n' >&2
		exit 1
	fi
	renew_reload='done'
fi

domain_project || printf '[ajo] [warning] renew-cert: could not publish domains\n' >&2

if [ -n "$renew_failed" ]; then
	[ "$renew_reload" = 'done' ] ||
		printf '[ajo] [error] renew-cert: nginx was NOT reloaded\n' >&2
	exit 1
fi
# A name waiting for DNS or its backoff is not served yet: no error, but no
# success either.
[ -z "$renew_pending" ]
