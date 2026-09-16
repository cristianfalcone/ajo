#!/bin/sh
# The typed operations agent. One FIFO in, one projection out, a closed verb
# set in between. One request is one TSV line:
#
#     ajo.ops.request/v1 <tab> id <tab> verb <tab> app [<tab> argument]
#
# Everything that is not exactly that -- wrong schema, malformed id, a verb
# outside the set, or an app that is neither a container here nor the `host`
# target reserved for update -- publishes `refused` with its reason and
# executes nothing. No argument this shell received is passed to podman
# without matching a strict pattern first, and the result is published by
# rename so no reader ever sees half of one. Start and restart cross through
# the same closed root boundary app-launch uses; podman state itself remains
# the operator's.
set -u
LC_ALL=C
export LC_ALL

ops_dir=/var/lib/ajo-ops
fifo=$ops_dir/requests
state_dir=/var/lib/ajo-state/ops
result_path=$state_dir/last.tsv
tab=$(printf '\t')

[ -d "$ops_dir" ] || exit 1
[ -d "$state_dir" ] || exit 1

# Created at first start, reused across restarts. 0666 is deliberate and
# bounded: the directory is 0700 ajo-ops, so no other host uid reaches the
# FIFO -- and a container reaches it only when its deploy bind-mounted it,
# which is the capability.
if [ ! -p "$fifo" ]; then
	rm -f -- "$fifo" ||
		exit 1
	mkfifo -m 0666 "$fifo" ||
		exit 1
fi

publish() {
	result_temp=$(mktemp "$state_dir/.ajo.ops.XXXXXX") || return 1
	if ! printf 'schema\tajo.ops.result/v1\ngenerated\t%s\nid\t%s\nverb\t%s\napp\t%s\nstatus\t%s\ndetail\t%s\n' \
		"$(date -u +%s)" "$1" "$2" "$3" "$4" "$5" > "$result_temp" ||
		! chmod 0644 "$result_temp"
	then
		rm -f -- "$result_temp"
		return 1
	fi
	mv -f -- "$result_temp" "$result_path"
}

# A lifecycle operation retains the lock in its synchronous handler, while
# Podman and launchers cannot pass that descriptor to persistent children.
podman() { command podman "$@" 9>&-; }
timeout() { command timeout "$@" 9>&-; }

handle() {
	request=$1

	handle_ifs=$IFS
	IFS=$tab
	set -f
	# shellcheck disable=SC2086
	set -- $request
	set +f
	IFS=$handle_ifs

	schema=${1-}
	id=${2-}
	verb=${3-}
	app=${4-}
	arg=${5-}

	if [ "$schema" = 'ajo.domain.request/v1' ]; then
		[ "$#" -eq 5 ] || return 0
		[ "$request" = "$(printf '%s\t%s\t%s\t%s\t%s' "$1" "$2" "$3" "$4" "$5")" ] || return 0
		doas /usr/local/libexec/ajo/app-domain request "$2" "$3" "$4" "$5" >/dev/null 2>&1 || true
		return 0
	fi

	if [ "$schema" = 'ajo.env.request/v1' ]; then
		[ "$#" -eq 3 ] || return 0
		[ "$request" = "$(printf '%s\t%s\t%s' "$1" "$2" "$3")" ] || return 0
		/usr/local/libexec/ajo/app-deploy config "$2" "$3" >/dev/null 2>&1 || true
		return 0
	fi

	if [ "$schema" = 'ajo.deploy.request/v1' ]; then
		[ "$#" -eq 6 ] || return 0
		# Reconstructing the line rejects empty or repeated TSV separators.
		[ "$request" = "$(printf '%s\t%s\t%s\t%s\t%s\t%s' "$1" "$2" "$3" "$4" "$5" "$6")" ] || return 0
		/usr/local/libexec/ajo/app-deploy upload "$2" "$3" "$4" "$5" "$6" >/dev/null 2>&1 || true
		return 0
	fi

	[ "$schema" = 'ajo.ops.request/v1' ] || {
		publish - - - refused schema_unknown
		return 0
	}
	case $id in
		'' | *[!A-Za-z0-9-]*)
			publish - - - refused id_invalid
			return 0
			;;
	esac
	[ "${#id}" -le 64 ] || {
		publish - - - refused id_invalid
		return 0
	}
	case $verb in
		start | stop | restart | remove | activate | update) ;;
		*)
			publish "$id" - - refused verb_unknown
			return 0
			;;
	esac
	hold_name() {
		case $1 in *.ajo-legacy-*) hold_suffix=${1##*.ajo-legacy-} ;; *) return 1 ;; esac
		[ "${#hold_suffix}" -eq 32 ] || return 1
		case $hold_suffix in *[!0-9a-f]*) return 1 ;; esac
	}
	hold_name "$app" && { publish "$id" "$verb" - refused app_invalid; return 0; }
	case $app in
		'' | *[!a-z0-9.-]* | [-.]* | *[-.] | *..* | *.-* | *-.*)
			publish "$id" "$verb" - refused app_invalid
			return 0
			;;
	esac
	# Arity is part of the verb: activate is the one verb that carries an
	# argument -- a minted version tag, held to exactly that shape (v + a
	# no-leading-zero number) before it goes anywhere near a podman line.
	if [ "$verb" = activate ]; then
		[ "$#" -eq 5 ] || {
			publish "$id" "$verb" "$app" refused arg_missing
			return 0
		}
		arg_body=${arg#v}
		case $arg_body in
			'' | *[!0-9]* | 0*)
				publish "$id" "$verb" "$app" refused arg_invalid
				return 0
				;;
		esac
		[ "$arg" != "$arg_body" ] || {
			publish "$id" "$verb" "$app" refused arg_invalid
			return 0
		}
	else
		[ "$#" -eq 4 ] || {
			publish "$id" "$verb" "$app" refused extra_fields
			return 0
		}
	fi
	# The subshell at the FIFO reader releases this descriptor on every return.
	exec 9> /var/lib/ajo-ops/deploy/lock || return 1
	flock 9 || return 1
	/usr/local/libexec/ajo/app-deploy recover || return 1
	if [ "$verb" = update ]; then
		[ "$app" = host ] || {
			publish "$id" "$verb" "$app" refused host_only
			return 0
		}
		# Package fetches ride the network. Bound the whole root operation to
		# five minutes so a stalled repository cannot hold the agent forever.
		update_status=0
		command_output=$(timeout 300 doas \
			/usr/local/libexec/ajo/security-update) || update_status=$?
		command_detail=$(printf '%s\n' "$command_output" | tail -n 1)
		case $command_detail in
			'' | *[!a-z0-9_.-]*)
				publish "$id" "$verb" "$app" failed outcome_missing
				;;
			*)
				if [ "$update_status" -eq 0 ]; then
					publish "$id" "$verb" "$app" ok "$command_detail"
				else
					publish "$id" "$verb" "$app" failed "$command_detail"
				fi
				;;
		esac
		return 0
	fi

	podman container exists "$app" 2>/dev/null || {
		publish "$id" "$verb" "$app" refused container_unknown
		return 0
	}

	if [ "$verb" = activate ]; then
		# Switching versions of something that exists: the image must be a
		# minted version of THIS app, and the container's own mounts say
		# whether it held the ops capability -- the agent copies that fact,
		# it never grants it.
		podman image exists "localhost/$app:$arg" 2>/dev/null || {
			publish "$id" "$verb" "$app" refused image_unknown
			return 0
		}
		previous=$(podman inspect --format '{{.Image}}' "$app" 2>/dev/null) || {
			publish "$id" "$verb" "$app" refused image_unavailable
			return 0
		}
		previous=${previous#sha256:}
		case $previous in
			'' | *[!0-9a-f]*) publish "$id" "$verb" "$app" refused image_unavailable; return 0 ;;
		esac
		if [ "${#previous}" -ne 64 ] || ! podman image exists "$previous" 2>/dev/null; then
			publish "$id" "$verb" "$app" refused image_unavailable
			return 0
		fi
		mounts=$(podman inspect --format '{{range .Mounts}}{{.Source}} {{end}}' "$app" 2>/dev/null) ||
			mounts=
		ops_flag=
		case $mounts in
			*'/var/lib/ajo-ops/requests'*) ops_flag=--ops ;;
		esac
		# Bare rm, never forced: a running container refuses it, so the only
		# path to activate is stop first -- the same discipline as remove.
		if command_output=$(timeout 60 podman rm "$app" 2>&1); then
			activation_detail=launch_failed
			activation_status=0
			if command_output=$(timeout 120 /usr/local/libexec/ajo/app-launch \
				"$app" "localhost/$app:$arg" $ops_flag --unverified 2>&1); then
				activation_detail=update_required
				command_output=$(timeout 30 doas /usr/local/libexec/ajo/app-domain \
					verify "$app" --wait 9>&- 2>&1) || activation_status=$?
			else
				activation_status=$?
			fi
			if [ "$activation_status" -eq 0 ]; then
				publish "$id" "$verb" "$app" ok "$arg"
			else
				# Restore the previous image when candidate readiness fails.
				rollback_status=0
				if podman container exists "$app" 2>/dev/null; then
					timeout 60 podman stop "$app" >/dev/null 2>&1 || rollback_status=$?
					if [ "$rollback_status" -eq 0 ]; then
						timeout 60 podman rm "$app" >/dev/null 2>&1 || rollback_status=$?
					fi
				fi
				if [ "$rollback_status" -eq 0 ]; then
					timeout 120 /usr/local/libexec/ajo/app-launch "$app" "$previous" \
						$ops_flag --unverified >/dev/null 2>&1 || rollback_status=$?
				fi
				if [ "$rollback_status" -eq 0 ] &&
					! timeout 30 doas /usr/local/libexec/ajo/app-domain \
						verify "$app" --wait 9>&- >/dev/null 2>&1; then
					rollback_status=1
					timeout 60 podman update --restart=no "$app" >/dev/null 2>&1 || true
					timeout 60 podman stop "$app" >/dev/null 2>&1 || true
				fi
				if [ "$rollback_status" -eq 0 ]; then
					publish "$id" "$verb" "$app" failed "${activation_detail}_rolled_back"
				else
					publish "$id" "$verb" "$app" failed "${activation_detail}_rollback_failed"
				fi
			fi
		else
			command_status=$?
			command_detail=$(printf '%s' "$command_output" | tail -n 1 | tr -d '\t' | cut -c 1-120)
			publish "$id" "$verb" "$app" failed "exit_${command_status} was_${previous##*:} ${command_detail}"
		fi
	else
		# The restart policy is the durable record of the operator's intent
		# (podman's own stopped-by-user bit dies with the boot state): a
		# typed start raises it before starting, a typed stop lowers it
		# after stopping, and the boot hook relaunches exactly the `always`
		# set. Start and restart use a one-shot prepared launcher; restart is
		# deliberately stop followed by resume, never podman's bare restart.
		start_intent_status=0
		if [ "$verb" = start ]; then
			if command_output=$(timeout 60 podman update --restart=always \
				"$app" 2>&1)
			then
				:
			else
				start_intent_status=$?
			fi
		fi
		if [ "$start_intent_status" -ne 0 ]; then
			command_detail=$(printf '%s' "$command_output" | tail -n 1 | tr -d '\t' | cut -c 1-160)
			publish "$id" "$verb" "$app" failed "intent_exit_${start_intent_status} ${command_detail}"
		else
			lifecycle_status=0
			case $verb in
				start)
					command_output=$(timeout 120 \
						/usr/local/libexec/ajo/app-resume "$app" 2>&1) ||
						lifecycle_status=$?
					;;
				restart)
					if command_output=$(timeout 60 podman stop "$app" 2>&1) &&
						command_output=$(timeout 120 \
							/usr/local/libexec/ajo/app-resume "$app" 2>&1)
					then
						:
					else
						lifecycle_status=$?
					fi
					;;
				stop)
					command_output=$(timeout 60 podman stop "$app" 2>&1) ||
						lifecycle_status=$?
					;;
				remove)
					# Bare rm, never forced: a running container refuses it,
					# preserving the explicit stop-first contract.
					command_output=$(timeout 60 podman rm "$app" 2>&1) ||
						lifecycle_status=$?
					;;
			esac
			if [ "$lifecycle_status" -eq 0 ]; then
				case $verb in
					start | restart)
						if ! timeout 30 doas /usr/local/libexec/ajo/app-domain \
							verify "$app" --wait 9>&- >/dev/null 2>&1; then
							lifecycle_status=1
							command_output=update_required
							shutdown_status=0
							timeout 60 podman update --restart=no "$app" >/dev/null 2>&1 || shutdown_status=$?
							timeout 60 podman stop "$app" >/dev/null 2>&1 || shutdown_status=$?
							if [ "$shutdown_status" -ne 0 ]; then command_output=update_required_stop_failed; fi
						fi
						;;
				esac
			fi
			if [ "$lifecycle_status" -ne 0 ]; then
				command_detail=$(printf '%s' "$command_output" | tail -n 1 | tr -d '\t' | cut -c 1-160)
				publish "$id" "$verb" "$app" failed "exit_${lifecycle_status} ${command_detail}"
			else
				intent_status=0
				if [ "$verb" = stop ]; then
					if command_output=$(timeout 60 podman update \
						--restart=no "$app" 2>&1)
					then
						:
					else
						intent_status=$?
					fi
				fi
				if [ "$intent_status" -ne 0 ]; then
					command_detail=$(printf '%s' "$command_output" | tail -n 1 | tr -d '\t' | cut -c 1-160)
					publish "$id" "$verb" "$app" failed "intent_exit_${intent_status} ${command_detail}"
				else
					publish "$id" "$verb" "$app" ok ''
				fi
			fi
		fi
	fi
	# The state just changed; the projection says so now rather than at the
	# next cron minute. Best-effort: the cron rewrite is the reliability net.
	/usr/local/libexec/ajo/apps-projection || true
	/usr/local/libexec/ajo/images-projection || true
	doas /usr/local/libexec/ajo/app-domain project >/dev/null 2>&1 || true
	return 0
}

# Reconcile durable work before accepting another typed operation after boot.
/usr/local/libexec/ajo/app-deploy recover || exit 1
doas /usr/local/libexec/ajo/app-domain recover || exit 1

# The inner loop holds the FIFO open across a burst of lines; EOF -- every
# writer gone -- falls through to the outer loop, which reopens and blocks.
# Idle is a blocked open: zero polling.
while :; do
	while IFS= read -r request_line; do
		[ -n "$request_line" ] || continue
		(handle "$request_line")
	done < "$fifo"
done
