#!/bin/sh
# Shared Cloudflare transport for the one ajo.dev zone. Return 4 only for HTTP
# 404; other failures are 2. The token reaches curl on stdin, never in argv.

cloudflare() {
	[ -n "${CF_API_TOKEN:-}" ] || return 2
	cf_method=$1
	cf_path=$2
	shift 2
	cf_reply=$(printf 'Authorization: Bearer %s\n' "$CF_API_TOKEN" |
		curl -sS --connect-timeout 10 --max-time 30 -X "$cf_method" -H @- \
			-H 'Content-Type: application/json' -w '\n%{http_code}' \
			"$@" "https://api.cloudflare.com/client/v4/$cf_path") || return 2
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
	cf_zones=$(cloudflare GET 'zones?name=ajo.dev') || return 2
	printf '%s\n' "$cf_zones" | jq -er '
		select((.result | type) == "array" and (.result | length) == 1) |
		.result[0] | select(.name == "ajo.dev") | .id |
		select(type == "string" and test("^[0-9a-f]{32}$"))
	' || return 2
}

cloudflare_id() {
	jq -er '.result.id | select(type == "string" and test("^[0-9a-f]{32}$"))'
}

# Print the IDs of the A records in zone $1 named exactly $2, and pointing at $3
# when given, one per line. No output means none; a malformed reply is 2.
cloudflare_records() {
	cf_query="zones/$1/dns_records?type=A&name=$2"
	[ -z "${3:-}" ] || cf_query="$cf_query&content=$3"
	cf_records=$(cloudflare GET "$cf_query") || return 2
	printf '%s\n' "$cf_records" | jq -r --arg name "$2" --arg content "${3:-}" '
		if (.result | type) == "array" then .result[] else error("no record list") end |
		select(.type == "A" and .name == $name and ($content == "" or .content == $content)) |
		if (.id | type) == "string" and (.id | test("^[0-9a-f]{32}$")) then .id
		else error("invalid record id") end
	' || return 2
}
