#!/bin/sh
# BusyBox awk/sh and generated configuration own the literal dollar expressions.
# shellcheck disable=SC2016
# app-vhost <app> <port>: render and activate the App's HTTP server block
# for <app>.<hostname>, proxying to its claimed loopback port. Runs as root
# (doas): /etc/nginx belongs to the host, never to a tenant.
set -eu
LC_ALL=C
export LC_ALL
# shellcheck source=domain.sh
. /usr/local/libexec/ajo/domain
umask 077
domain_lock || exit 1
[ ! -e "$domain_transaction" ] ||
	[ "$(/bin/busybox readlink /proc/self/fd/9 2>/dev/null || true)" = /var/lib/ajo-ops/deploy/lock ] || exit 1

app=${1:?usage: app-vhost <app> <port>}
port=${2:?usage: app-vhost <app> <port>}

case $app in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
		printf 'app-vhost: invalid app name\n' >&2
		exit 1
		;;
esac
case $port in
	80[8-9][0-9]) ;;
	*)
		printf 'app-vhost: port outside the claimed range\n' >&2
		exit 1
		;;
esac

host_name=$(/bin/busybox cat /etc/hostname 2>/dev/null) || host_name=
case $host_name in
	'' | *[!a-z0-9.-]* | [-.]* | *[-.])
		printf 'app-vhost: the host has no valid name\n' >&2
		exit 1
		;;
esac
app_name=$app.$host_name
vhost_path=/etc/nginx/http.d/30-app-$app.conf
case $# in
	2) ;;
	3)
		domain_app "$app" && domain_name "$3" && domain_load && domain_current || exit 1
		printf '%s' "$domain_state" | jq -e --arg app "$app" --arg name "$3" \
			'.entries[] | select(.app == $app and .name == $name and .verified)' >/dev/null || exit 1
		domain_target "$app" && [ "$domain_port" = "$port" ] && domain_origin "$app" "$3" || exit 1
		app_name=$3
		vhost_path=$(domain_vhost "$app_name") || exit 1
		;;
	*) exit 2 ;;
esac

# A preview (a dotted name that is not staging) is PRIVATE BY DEFAULT: its
# server blocks carry a guard nginx enforces before the App ever sees a
# request. The guard file holds the secret, 0600 under root's own tree --
# a tenant reading a sibling's secret would be a private preview that is
# not -- and every deploy mints a fresh link: rotation is the revocation.
guard_path=/etc/nginx/ajo-guards/$app_name.conf
# Staged and previous copies stay outside the `<name>.conf*` include glob.
guard_new=/etc/nginx/ajo-guards/.$app_name.new
guard_old=/etc/nginx/ajo-guards/.$app_name.old
preview=
case $app in
	staging.*) ;;
	*.*) preview=yes ;;
esac
if [ -n "$preview" ]; then
	secret=$(/bin/busybox head -c 16 /dev/urandom | /bin/busybox od -An -tx1 |
		/bin/busybox tr -d ' \n')
	case $secret in
		[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;;
		*)
			printf 'app-vhost: cannot mint a preview secret\n' >&2
			exit 1
			;;
	esac
	{
		printf 'set $ajo_preview_grant 0;\n'
		# add_header suppresses an empty value: only the redirect that consumes
		# the bearer argument carries the cookie.
		printf 'set $ajo_preview_cookie "";\n'
		printf 'if ($cookie_ajo_preview = "%s") { set $ajo_preview_grant 1; }\n' "$secret"
		# Exempt the public ACME challenge before server-level access rejection.
		# Escape the dot so unrelated paths cannot bypass preview restrictions.
		printf '%s\n' 'if ($uri ~ "^/\.well-known/acme-challenge/") { set $ajo_preview_grant 1; }'
		# The link becomes the cookie at nginx and never reaches the App, its logs
		# or a page URL. The target is fixed: the decoded $uri could split headers.
		printf 'if ($arg_preview = "%s") { set $ajo_preview_cookie "ajo_preview=%s; Path=/; Secure; HttpOnly"; return 303 /; }\n' \
			"$secret" "$secret"
		printf 'if ($ajo_preview_grant = 0) { return 403; }\n'
		printf 'add_header Set-Cookie $ajo_preview_cookie always;\n'
		# The cookie is nginx's credential, not the App's: drop its pair from
		# the forwarded Cookie header.
		printf '%s\n' \
			'if ($ajo_app_cookie ~ "^ajo_preview=[^;]*;? *(.*)$") { set $ajo_app_cookie $1; }' \
			'if ($ajo_app_cookie ~ "^(.*?); *ajo_preview=[^;]*(.*)$") { set $ajo_app_cookie $1$2; }'
	} > "$guard_new" || {
		/bin/busybox rm -f -- "$guard_new"
		printf 'app-vhost: cannot write the preview guard\n' >&2
		exit 1
	}
	/bin/busybox chmod 0600 "$guard_new"
fi

vhost_new=$vhost_path.ajo
vhost_old=$vhost_path.old

printf '%s\n' \
	"server {" \
	"	listen 80;" \
	"	listen [::]:80;" \
	"	server_name $app_name;" \
	"	limit_conn ajo_per_ip 256;" \
	"	set \$ajo_app_cookie \$http_cookie;" \
	"	include /etc/nginx/ajo-guards/$app_name.conf*;" \
	"	location /.well-known/acme-challenge/ {" \
	"		alias /var/www/acme/;" \
	"	}" \
	"	location / {" \
	"		proxy_pass http://127.0.0.1:$port;" \
	"		proxy_http_version 1.1;" \
	"		proxy_buffering off;" \
	"		proxy_set_header Host \$host;" \
	"		proxy_set_header Cookie \$ajo_app_cookie;" \
	"		proxy_set_header X-Forwarded-For \$remote_addr;" \
	"		proxy_set_header X-Forwarded-Proto \$scheme;" \
	"		proxy_connect_timeout 5s;" \
	"		proxy_read_timeout 30s;" \
	"		proxy_intercept_errors on;" \
	"		error_page 502 504 = @absent;" \
	"	}" \
	"	location @absent {" \
	"		return 503;" \
	"	}" \
	"}" > "$vhost_new" || {
	rm -f -- "$vhost_new" "$guard_new"
	printf 'app-vhost: cannot write the candidate\n' >&2
	exit 1
}
chmod 0644 "$vhost_new"

# The previous guard and vhost stay beside the new pair until nginx runs it:
# a failed check or reload restores and reloads them, so a deploy that could
# not revoke the old link fails instead of reporting success.
restore() {
	if [ -e "$vhost_old" ]; then mv -f -- "$vhost_old" "$vhost_path"; else rm -f -- "$vhost_path"; fi
	if [ -n "$preview" ]; then
		if [ -e "$guard_old" ]; then
			/bin/busybox mv -f -- "$guard_old" "$guard_path"
		else
			/bin/busybox rm -f -- "$guard_path"
		fi
	fi
	rm -f -- "$vhost_new" "$guard_new"
	nginx -s reload 8>&- 9>&- >/dev/null 2>&1 || true
	printf 'app-vhost: %s, the previous ingress is restored\n' "$1" >&2
	exit 1
}
rm -f -- "$vhost_old" "$guard_old"
[ ! -e "$vhost_path" ] || ln -f -- "$vhost_path" "$vhost_old"
[ -z "$preview" ] || [ ! -e "$guard_path" ] || /bin/busybox ln -f -- "$guard_path" "$guard_old"
[ -z "$preview" ] || /bin/busybox mv -f -- "$guard_new" "$guard_path" || restore 'cannot publish the guard'
mv -f -- "$vhost_new" "$vhost_path" || restore 'cannot publish the block'
nginx -t 8>&- 9>&- >/dev/null 2>&1 || restore 'the rendered block does not validate'
nginx -s reload 8>&- 9>&- || restore 'nginx did not reload'
rm -f -- "$vhost_old" "$guard_old"
printf 'app-vhost: %s -> 127.0.0.1:%s\n' "$app_name" "$port"
# The link crosses stdout exactly once, on its way to the person deploying:
# nothing on the host keeps it outside the 0600 guard file.
[ -z "$preview" ] ||
	printf 'preview-link: https://%s/?preview=%s\n' "$app_name" "$secret"

# Publish an origin change immediately after a deployment replaces its App.
domain_load && domain_project || true
