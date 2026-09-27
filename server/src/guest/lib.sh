#!/bin/sh
# Names, ports, projections, proxy blocks and certificate blocks shared by the
# guest programs. Sourcing does no I/O.
# nginx variables in the proxy block are literal text.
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

# The loopback port port-claim assigned to an App.
port_of() {
	awk -F '\t' -v app="$1" '
		$1 == "port" && $2 == app { port = $3; count++ }
		END { if (count != 1 || port !~ /^80[89][0-9]$/) exit 1; print port }
	' /var/lib/ajo-state/ports/ports.tsv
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

# The proxied locations of a server block for the App on <port>. The block sets
# $ajo_app_cookie. Every proxy overwrites X-Forwarded-For with its socket peer,
# which the admin's TRUST_PROXY relies on; only the admin, on the host port
# 8080, takes the upload request policy.
proxy_location() {
	printf '%s\n' \
		'	location / {' \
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
	[ "$1" != 8080 ] || printf '\t\tinclude /etc/nginx/ajo-admin-uploads.conf;\n'
	printf '%s\n' \
		'	}' \
		'	location @absent {' \
		'		return 503;' \
		'	}'
}

# acme_domain <name> <authority>: one acme-client domain block, after a blank line.
acme_domain() {
	printf '\ndomain %s {\n' "$1"
	printf '\tdomain key "/etc/ssl/ajo/%s.key"\n' "$1"
	printf '\tdomain full chain certificate "/etc/ssl/ajo/%s.pem"\n' "$1"
	printf '\tchallengedir "/var/www/acme"\n'
	printf '\tsign with %s\n}\n' "$2"
}

# Running operator containers as `<full id> <name>` lines. Rootless podman state
# is the operator's, so root asks through the operator.
operator_containers() {
	su -s /bin/ash ajo-ops -c "podman ps --no-trunc --format '{{.ID}} {{.Names}}'" 9>&-
}
