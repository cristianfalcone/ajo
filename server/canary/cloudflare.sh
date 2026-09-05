#!/bin/sh
# Shared Cloudflare transport. Return 4 only for HTTP 404; other failures are 2.
AJO_DNS_ZONE=${AJO_DNS_ZONE:-ajo.dev}
AJO_DNS_API=${AJO_DNS_API:-https://api.cloudflare.com/client/v4}

cloudflare() {
	[ -n "${CF_API_TOKEN:-}" ] || return 2
	command -v jq >/dev/null 2>&1 || { printf '[ajo] [error] jq is required\n' >&2; return 2; }
	cf_method=$1
	cf_path=$2
	shift 2
	cf_reply=$(curl -sS --connect-timeout 10 --max-time 30 -X "$cf_method" \
		-H "Authorization: Bearer $CF_API_TOKEN" \
		-H 'Content-Type: application/json' -w '\n%{http_code}' \
		"$@" "$AJO_DNS_API/$cf_path") || return 2
	cf_newline='
'
	cf_status=${cf_reply##*"$cf_newline"}
	cf_body=${cf_reply%"$cf_newline"*}
	case $cf_status in
		404) return 4 ;;
		2[0-9][0-9]) ;;
		*) return 2 ;;
	esac
	printf '%s\n' "$cf_body" | jq -e 'type == "object" and .success == true' >/dev/null || return 2
	printf '%s\n' "$cf_body"
}

cloudflare_zone() {
	cf_zones=$(cloudflare GET "zones?name=$AJO_DNS_ZONE") || return 2
	printf '%s\n' "$cf_zones" | jq -er --arg name "$AJO_DNS_ZONE" '
		select((.result | type) == "array" and (.result | length) == 1) |
		.result[0] | select(.name == $name) | .id |
		select(type == "string" and test("^[0-9a-f]{32}$"))
	' || return 2
}

cloudflare_id() {
	jq -er '.result.id | select(type == "string" and test("^[0-9a-f]{32}$"))'
}
