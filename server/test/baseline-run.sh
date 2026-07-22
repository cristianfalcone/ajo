#!/bin/sh
# Sourced by test/test.sh after shared harness state is initialized.
# shellcheck disable=SC2034,SC2154

baseline_nbd_sys_root=/sys/block

baseline_original_project_root=
baseline_original_script_dir=
baseline_original_project_identity=
baseline_source_root=
baseline_source_prefix=
baseline_source_identity=
baseline_source_archive=
baseline_source_archive_identity=
baseline_source_git_dir=
baseline_source_git_info_identity=
baseline_source_expected_tree=
baseline_source_exclude_file=
baseline_source_exclude_identity=
baseline_source_allowed_pristine=
baseline_source_allowed_compressed=
baseline_output_pristine_path=
baseline_output_pristine_identity=
baseline_output_compressed_path=
baseline_output_compressed_identity=
baseline_outputs_committed=false
baseline_published_pristine_identity=
baseline_published_compressed_identity=
baseline_published_pristine_sha256=
baseline_published_compressed_sha256=
baseline_output_integrity_status_recorded=false

validate_git_object_id() {
    case ${1:-} in
        *[!0-9a-f]*) return 1 ;;
    esac
    [ "${#1}" -eq 40 ] || [ "${#1}" -eq 64 ]
}

baseline_checkout_git() (
    baseline_checkout_root=$1
    shift
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
        git -c "safe.directory=$baseline_checkout_root" \
        -C "$baseline_checkout_root" "$@"
)

baseline_source_directory_is_private() {
    baseline_source_private_path=$1
    [ -d "$baseline_source_private_path" ] && \
        [ ! -L "$baseline_source_private_path" ] || return 1
    baseline_source_private_owner=$(id -u 2>/dev/null) || return 1
    [ "$(stat -c '%u:%a:%F' -- "$baseline_source_private_path" 2>/dev/null)" = \
        "$baseline_source_private_owner:700:directory" ]
}

baseline_source_is_owned() {
    [ -n "$baseline_source_root" ] && \
        [ -n "$baseline_source_identity" ] || return 1
    baseline_source_current_identity=$(baseline_artifact_directory_identity \
        "$baseline_source_root") || return 1
    [ "$baseline_source_current_identity" = "$baseline_source_identity" ] && \
        baseline_source_directory_is_private "$baseline_source_root"
}

baseline_source_original_is_owned() {
    [ -n "$baseline_original_project_root" ] && \
        [ -n "$baseline_original_project_identity" ] || return 1
    baseline_original_current_identity=$(baseline_artifact_directory_identity \
        "$baseline_original_project_root") || return 1
    [ "$baseline_original_current_identity" = \
        "$baseline_original_project_identity" ]
}

baseline_source_is_same_filesystem() {
    [ "${baseline_source_identity%%:*}" = \
        "${baseline_original_project_identity%%:*}" ]
}

baseline_source_mount_path() {
    printf '%s\n' "$1" | awk '
        NR == 1 {
            slash = sprintf("%c", 92)
            encoded = ""
            for (i = 1; i <= length($0); i++) {
                character = substr($0, i, 1)
                if (character == slash) encoded = encoded slash "134"
                else if (character == " ") encoded = encoded slash "040"
                else encoded = encoded character
            }
            print encoded
            found = 1
        }
        END { if (!found || NR != 1) exit 1 }
    '
}

baseline_source_has_mounts() {
    [ -r /proc/self/mountinfo ] || return 2
    baseline_source_mount_root=$(baseline_source_mount_path "$1") || return 2
    awk -v root="$baseline_source_mount_root" '
        $5 == root || index($5, root "/") == 1 { found = 1 }
        END { exit found ? 0 : 1 }
    ' /proc/self/mountinfo 2>/dev/null
}

verify_baseline_source() {
    baseline_source_is_owned || {
        error 'Immutable baseline source directory identity changed'
        return 1
    }
    [ -d "$baseline_source_git_dir" ] && \
        [ ! -L "$baseline_source_git_dir" ] || {
            error 'Immutable baseline source index is unavailable'
            return 1
        }
    baseline_source_git_info=$baseline_source_git_dir/info
    baseline_source_git_info_current=$(baseline_artifact_directory_identity \
        "$baseline_source_git_info") || {
            error 'Immutable baseline source index metadata is unavailable'
            return 1
        }
    [ "$baseline_source_git_info_current" = \
        "$baseline_source_git_info_identity" ] || {
            error 'Immutable baseline source index metadata changed'
            return 1
        }
    if [ -n "$baseline_source_exclude_identity" ]; then
        baseline_artifact_file_is_unchanged "$baseline_source_exclude_file" \
            "$baseline_source_exclude_identity" || {
                error 'Immutable baseline source allowlist changed'
                return 1
            }
        if ! awk -v pristine="/$baseline_source_allowed_pristine" \
            -v compressed="/$baseline_source_allowed_compressed" '
            NR == 1 && $0 == pristine { next }
            NR == 2 && $0 == compressed { next }
            { invalid = 1 }
            END { if (invalid || NR != 2) exit 1 }
        ' "$baseline_source_exclude_file" >/dev/null 2>&1; then
            error 'Immutable baseline source allowlist is invalid'
            return 1
        fi
    fi
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
        git -C "$baseline_source_root" \
        --git-dir="$baseline_source_git_dir" \
        --work-tree="$baseline_source_root" \
        -c core.autocrlf=false -c core.safecrlf=false \
        add -A -f >/dev/null 2>&1 || {
            error 'Cannot inspect immutable baseline source tree'
            return 1
        }
    if [ -n "$baseline_source_exclude_identity" ] && \
        ! GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
            git -C "$baseline_source_root" \
            --git-dir="$baseline_source_git_dir" \
            --work-tree="$baseline_source_root" \
            update-index --force-remove -- \
            "$baseline_source_allowed_pristine" \
            "$baseline_source_allowed_compressed" >/dev/null 2>&1; then
        error 'Cannot apply immutable baseline source output allowlist'
        return 1
    fi
    baseline_source_observed_tree=$(
        GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
            git --git-dir="$baseline_source_git_dir" \
            --work-tree="$baseline_source_root" write-tree 2>/dev/null
    ) || {
        error 'Cannot resolve immutable baseline source tree'
        return 1
    }
    validate_git_object_id "$baseline_source_observed_tree" && \
        [ "$baseline_source_observed_tree" = "$baseline_source_expected_tree" ] || {
            error 'Immutable baseline source tree changed'
            return 1
        }
    baseline_source_is_owned || {
        error 'Immutable baseline source directory identity changed during verification'
        return 1
    }
}

cleanup_baseline_source() {
    [ -n "$baseline_source_root" ] || return 0
    case $baseline_source_root in
        "$baseline_source_prefix"*) ;;
        *)
            error 'Refusing to remove an unexpected immutable baseline source directory'
            return 1
            ;;
    esac
    baseline_source_suffix=${baseline_source_root#"$baseline_source_prefix"}
    case $baseline_source_suffix in
        ''|*/*)
            error 'Refusing to remove an unexpected immutable baseline source directory'
            return 1
            ;;
    esac
    baseline_source_is_owned || {
        error 'Refusing to remove a replaced immutable baseline source directory'
        return 1
    }
    if baseline_source_has_mounts "$baseline_source_root"; then
        error 'Refusing to remove an immutable baseline source containing a mount'
        return 1
    else
        baseline_source_mount_status=$?
    fi
    [ "$baseline_source_mount_status" -eq 1 ] || {
        error 'Cannot inspect mounts below the immutable baseline source'
        return 1
    }
    baseline_source_is_owned || {
        error 'Refusing to remove a replaced immutable baseline source directory'
        return 1
    }
    if ! rm -rf -- "$baseline_source_root" 2>/dev/null; then
        error 'Cannot remove owned immutable baseline source directory'
        return 1
    fi
    if [ -e "$baseline_source_root" ] || [ -L "$baseline_source_root" ]; then
        error 'Immutable baseline source directory still exists after cleanup'
        return 1
    fi
    PROJECT_ROOT=$baseline_original_project_root
    SCRIPT_DIR=$baseline_original_script_dir
    baseline_source_root=
    baseline_source_prefix=
    baseline_source_identity=
    baseline_source_archive=
    baseline_source_archive_identity=
    baseline_source_git_dir=
    baseline_source_git_info_identity=
    baseline_source_expected_tree=
    baseline_source_exclude_file=
    baseline_source_exclude_identity=
    baseline_source_allowed_pristine=
    baseline_source_allowed_compressed=
}

rollback_baseline_source() {
    cleanup_baseline_source || return 1
    return 1
}

start_baseline_source() {
    baseline_requested_commit=$1
    baseline_requested_tree=$2
    if ! validate_git_object_id "$baseline_requested_commit" || \
        ! validate_git_object_id "$baseline_requested_tree"; then
        error 'Immutable baseline source has invalid Git object identifiers'
        return 1
    fi
    [ -z "$baseline_source_root" ] || {
        error 'An immutable baseline source is already active'
        return 1
    }
    baseline_original_project_root=$PROJECT_ROOT
    baseline_original_script_dir=$SCRIPT_DIR
    baseline_original_project_identity=$(baseline_artifact_directory_identity \
        "$baseline_original_project_root") || {
            error 'Cannot identify baseline source checkout'
            return 1
        }
    case $baseline_original_project_root in
        /*/*)
            baseline_source_parent=${baseline_original_project_root%/*}
            baseline_source_name=${baseline_original_project_root##*/}
            ;;
        *)
            error 'Baseline source checkout has an unsafe path'
            return 1
            ;;
    esac
    if ! printf '%s' "$baseline_source_parent/$baseline_source_name" | \
        LC_ALL=C awk '/[[:cntrl:]]/ { invalid = 1 } END { exit invalid ? 1 : 0 }'; then
        error 'Baseline source checkout path contains control characters'
        return 1
    fi
    baseline_source_prefix=$baseline_source_parent/.ajo-baseline-source.$baseline_source_name.
    case $$ in ''|*[!0-9]*|0|1) error 'Invalid baseline process identity'; return 1 ;; esac
    baseline_source_candidate=$baseline_source_prefix$$
    baseline_source_root=$baseline_source_candidate
    case $baseline_source_root in
        "$baseline_source_prefix"*) ;;
        *)
            error 'Temporary command returned an unexpected immutable source path'
            return 1
            ;;
    esac
    if [ -e "$baseline_source_root" ] || [ -L "$baseline_source_root" ]; then
        error 'Immutable baseline source directory already exists'
        baseline_source_root=
        return 1
    fi
    baseline_source_identity=
    baseline_begin_creation_section
    if baseline_create_private_directory "$baseline_source_root"; then
        baseline_source_identity=$baseline_created_directory_identity
    else
        baseline_source_create_result=$?
        error 'Cannot create immutable baseline source directory'
        if [ "$baseline_source_create_result" -eq 1 ]; then
            baseline_source_root=
        fi
        baseline_finish_creation_section 1
        return $?
    fi
    baseline_finish_creation_section 0 || return 1
    baseline_source_is_same_filesystem || {
            error 'Immutable baseline source is not on the checkout filesystem'
            rollback_baseline_source
            return 1
        }
    baseline_source_archive=$test_session_dir/baseline-source.tar
    baseline_source_git_dir=$test_session_dir/baseline-source.git
    baseline_source_template=$test_session_dir/baseline-source-template
    for baseline_source_private_entry in \
        "$baseline_source_archive" \
        "$baseline_source_git_dir" \
        "$baseline_source_template"; do
        if [ -e "$baseline_source_private_entry" ] || \
            [ -L "$baseline_source_private_entry" ]; then
            error 'Immutable baseline source staging already exists'
            rollback_baseline_source
            return 1
        fi
    done
    if ! (umask 077; mkdir -- "$baseline_source_template") 2>/dev/null; then
        error 'Cannot create immutable baseline source Git template'
        rollback_baseline_source
        return 1
    fi
    if ! baseline_checkout_git "$baseline_original_project_root" \
        archive --format=tar \
        --output="$baseline_source_archive" "$baseline_requested_commit" \
        2>/dev/null; then
        error 'Cannot archive immutable baseline source commit'
        rollback_baseline_source
        return 1
    fi
    baseline_source_archive_identity=$(baseline_artifact_file_identity \
        "$baseline_source_archive") || {
            error 'Cannot identify immutable baseline source archive'
            rollback_baseline_source
            return 1
        }
    if ! tar -xf "$baseline_source_archive" -C "$baseline_source_root" \
        2>/dev/null; then
        error 'Cannot materialize immutable baseline source archive'
        rollback_baseline_source
        return 1
    fi
    baseline_artifact_file_is_unchanged "$baseline_source_archive" \
        "$baseline_source_archive_identity" || {
            error 'Immutable baseline source archive changed during extraction'
            rollback_baseline_source
            return 1
        }
    baseline_source_is_owned || {
        error 'Immutable baseline source directory changed during extraction'
        rollback_baseline_source
        return 1
    }
    if ! GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
        git init -q --bare --template="$baseline_source_template" \
        "$baseline_source_git_dir" 2>/dev/null; then
        error 'Cannot initialize immutable baseline source index'
        rollback_baseline_source
        return 1
    fi
    baseline_source_git_info=$baseline_source_git_dir/info
    if ! (umask 077; mkdir -- "$baseline_source_git_info") 2>/dev/null; then
        error 'Cannot create immutable baseline source index metadata'
        rollback_baseline_source
        return 1
    fi
    baseline_source_git_info_identity=$(baseline_artifact_directory_identity \
        "$baseline_source_git_info") || {
            error 'Cannot identify immutable baseline source index metadata'
            rollback_baseline_source
            return 1
        }
    if ! GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
        git --git-dir="$baseline_source_git_dir" \
        --work-tree="$baseline_source_root" \
        -c core.autocrlf=false -c core.safecrlf=false \
        add -A >/dev/null 2>&1; then
        error 'Cannot index immutable baseline source tree'
        rollback_baseline_source
        return 1
    fi
    baseline_source_expected_tree=$baseline_requested_tree
    if ! verify_baseline_source; then
        rollback_baseline_source
        return 1
    fi
    PROJECT_ROOT=$baseline_source_root
    SCRIPT_DIR=$baseline_source_root/test
}

allow_baseline_source_outputs() {
    baseline_allowed_pristine_path=$1
    baseline_allowed_compressed_path=$2
    for baseline_allowed_path in \
        "$baseline_allowed_pristine_path" \
        "$baseline_allowed_compressed_path"; do
        case $baseline_allowed_path in
            "$baseline_source_root"/*)
                baseline_allowed_name=${baseline_allowed_path#"$baseline_source_root"/}
                case $baseline_allowed_name in
                    ''|*/*|*[!a-z0-9._-]*) return 1 ;;
                esac
                ;;
            *) return 1 ;;
        esac
    done
    baseline_source_allowed_pristine=${baseline_allowed_pristine_path##*/}
    baseline_source_allowed_compressed=${baseline_allowed_compressed_path##*/}
    case $baseline_source_allowed_pristine:$baseline_source_allowed_compressed in
        ajo-digitalocean-*.qcow2:ajo-digitalocean-*.qcow2.bz2) ;;
        *) return 1 ;;
    esac
    [ "$baseline_source_allowed_compressed" = \
        "$baseline_source_allowed_pristine.bz2" ] || return 1
    baseline_source_exclude_file=$baseline_source_git_dir/info/exclude
    if [ -e "$baseline_source_exclude_file" ] || \
        [ -L "$baseline_source_exclude_file" ]; then
        error 'Immutable baseline source allowlist already exists'
        return 1
    fi
    if ! (umask 077; set -C; {
        printf '/%s\n' "$baseline_source_allowed_pristine"
        printf '/%s\n' "$baseline_source_allowed_compressed"
    } > "$baseline_source_exclude_file") 2>/dev/null; then
        error 'Cannot create immutable baseline source output allowlist'
        return 1
    fi
    baseline_source_exclude_identity=$(baseline_artifact_file_identity \
        "$baseline_source_exclude_file") || {
            error 'Cannot identify immutable baseline source output allowlist'
            return 1
        }
    verify_baseline_source
}

baseline_build_output_is_owned() {
    baseline_output_checked_path=$1
    baseline_output_expected_identity=$2
    [ -n "$baseline_output_expected_identity" ] || return 1
    baseline_output_observed_identity=$(baseline_artifact_file_identity \
        "$baseline_output_checked_path") || return 1
    [ "$baseline_output_observed_identity" = \
        "$baseline_output_expected_identity" ]
}

verify_published_baseline_build_outputs() {
    [ "$baseline_outputs_committed" = true ] || return 1
    baseline_source_original_is_owned || {
        error 'Baseline output checkout identity changed'
        return 1
    }
    if ! baseline_build_output_is_owned "$baseline_output_pristine_path" \
        "$baseline_published_pristine_identity" || \
        ! baseline_build_output_is_owned "$baseline_output_compressed_path" \
            "$baseline_published_compressed_identity"; then
        error 'Published baseline build output identity changed'
        return 1
    fi
    baseline_published_pristine_current_sha256=$(baseline_artifact_sha256 \
        "$baseline_output_pristine_path") || return 1
    baseline_published_compressed_current_sha256=$(baseline_artifact_sha256 \
        "$baseline_output_compressed_path") || return 1
    if [ "$baseline_published_pristine_current_sha256" != \
        "$baseline_published_pristine_sha256" ] || \
        [ "$baseline_published_compressed_current_sha256" != \
            "$baseline_published_compressed_sha256" ]; then
        error 'Published baseline build output content changed'
        return 1
    fi
    if ! baseline_build_output_is_owned "$baseline_output_pristine_path" \
        "$baseline_published_pristine_identity" || \
        ! baseline_build_output_is_owned "$baseline_output_compressed_path" \
            "$baseline_published_compressed_identity"; then
        error 'Published baseline build output identity changed during digest'
        return 1
    fi
}

cleanup_baseline_build_output() {
    baseline_output_cleanup_path=$1
    baseline_output_cleanup_identity=$2
    [ -n "$baseline_output_cleanup_identity" ] || return 0
    baseline_source_original_is_owned || {
        error 'Refusing to remove a build output below a replaced checkout'
        return 1
    }
    if [ ! -e "$baseline_output_cleanup_path" ] && \
        [ ! -L "$baseline_output_cleanup_path" ]; then
        return 0
    fi
    baseline_build_output_is_owned "$baseline_output_cleanup_path" \
        "$baseline_output_cleanup_identity" || {
            error 'Refusing to remove a replaced baseline build output'
            return 1
        }
    baseline_source_original_is_owned || {
        error 'Refusing to remove a build output below a replaced checkout'
        return 1
    }
    if ! rm -f -- "$baseline_output_cleanup_path" 2>/dev/null; then
        error 'Cannot remove owned baseline build output'
        return 1
    fi
    if [ -e "$baseline_output_cleanup_path" ] || \
        [ -L "$baseline_output_cleanup_path" ]; then
        error 'Baseline build output still exists after rollback'
        return 1
    fi
}

cleanup_baseline_build_outputs() {
    [ "$baseline_outputs_committed" = false ] || return 0
    baseline_output_cleanup_status=0
    cleanup_baseline_build_output "$baseline_output_compressed_path" \
        "$baseline_output_compressed_identity" || \
        baseline_output_cleanup_status=1
    cleanup_baseline_build_output "$baseline_output_pristine_path" \
        "$baseline_output_pristine_identity" || \
        baseline_output_cleanup_status=1
    [ "$baseline_output_cleanup_status" -eq 0 ] || return 1
    baseline_output_pristine_path=
    baseline_output_pristine_identity=
    baseline_output_compressed_path=
    baseline_output_compressed_identity=
    baseline_published_pristine_identity=
    baseline_published_compressed_identity=
    baseline_published_pristine_sha256=
    baseline_published_compressed_sha256=
}

baseline_defer_output_signal() {
    [ -n "$pending_test_signal_status" ] || pending_test_signal_status=$1
}

baseline_finish_output_section() {
    baseline_output_section_status=$1
    baseline_restore_test_run_traps
    if [ -n "$pending_test_signal_status" ]; then
        exit "$pending_test_signal_status"
    fi
    return "$baseline_output_section_status"
}

baseline_link_build_output() {
    baseline_output_source_path=$1
    baseline_output_source_identity=$2
    baseline_output_destination_path=$3
    baseline_output_link_created=false
    if ! baseline_source_is_owned || ! baseline_source_original_is_owned; then
        error 'Baseline source identity changed before build output publication'
        return 1
    fi
    baseline_artifact_file_is_unchanged "$baseline_output_source_path" \
        "$baseline_output_source_identity" || {
            error 'Baseline build output changed before publication'
            return 1
        }
    if [ -e "$baseline_output_destination_path" ] || \
        [ -L "$baseline_output_destination_path" ]; then
        error 'Baseline build output destination already exists'
        return 1
    fi
    # Record the only inode this call may own before invoking an interruptible
    # helper. An absent path is harmless to roll back; a different inode is
    # always preserved as foreign state.
    baseline_output_link_created=true
    baseline_output_link_identity=$baseline_output_source_identity
    if ln -T -- "$baseline_output_source_path" \
        "$baseline_output_destination_path" 2>/dev/null; then
        baseline_output_link_status=0
    else
        baseline_output_link_status=$?
    fi
    baseline_output_current_identity=$(baseline_artifact_file_identity \
        "$baseline_output_destination_path") || baseline_output_current_identity=
    if [ "$baseline_output_current_identity" != \
        "$baseline_output_source_identity" ]; then
        if [ "$baseline_output_link_status" -eq 0 ]; then
            error 'Published baseline build output identity changed; preserving destination'
        else
            error 'Cannot publish baseline build output without replacing its destination'
        fi
        if [ -n "$baseline_output_current_identity" ] || \
            [ -L "$baseline_output_destination_path" ] || \
            { [ -e "$baseline_output_destination_path" ] && \
                [ ! -f "$baseline_output_destination_path" ]; }; then
            baseline_output_link_created=false
            baseline_output_link_identity=
        fi
        return 1
    fi
    if ! baseline_source_is_owned || ! baseline_source_original_is_owned; then
        error 'Baseline source identity changed during build output publication'
        return 1
    fi
}

publish_baseline_build_outputs() {
    baseline_output_pristine_source=$1
    baseline_output_compressed_source=$2
    baseline_output_pristine_source_identity=$3
    baseline_output_compressed_source_identity=$4
    baseline_output_pristine_expected_sha256=$5
    baseline_output_compressed_expected_sha256=$6
    validate_sha256 "$baseline_output_pristine_expected_sha256" && \
        validate_sha256 "$baseline_output_compressed_expected_sha256" || return 1
    [ "$baseline_outputs_committed" = false ] && \
        [ -z "$baseline_output_pristine_identity" ] && \
        [ -z "$baseline_output_compressed_identity" ] || {
            error 'Baseline build output publication is already active'
            return 1
        }
    for baseline_output_source_path in \
        "$baseline_output_pristine_source" \
        "$baseline_output_compressed_source"; do
        case $baseline_output_source_path in
            "$baseline_source_root"/*)
                baseline_output_name=${baseline_output_source_path#"$baseline_source_root"/}
                case $baseline_output_name in
                    ''|*/*) return 1 ;;
                esac
                ;;
            *) return 1 ;;
        esac
    done
    baseline_output_pristine_path=$baseline_original_project_root/${baseline_output_pristine_source##*/}
    baseline_output_compressed_path=$baseline_original_project_root/${baseline_output_compressed_source##*/}
    [ "$baseline_output_pristine_path" != "$baseline_output_compressed_path" ] || {
        error 'Baseline build outputs resolve to the same destination'
        return 1
    }

    trap 'baseline_defer_output_signal 129' HUP
    trap 'baseline_defer_output_signal 130' INT
    trap 'baseline_defer_output_signal 143' TERM
    baseline_output_section_status=0
    if baseline_link_build_output "$baseline_output_pristine_source" \
        "$baseline_output_pristine_source_identity" \
        "$baseline_output_pristine_path"; then
        baseline_output_pristine_identity=$baseline_output_link_identity
    else
        if [ "$baseline_output_link_created" = true ]; then
            baseline_output_pristine_identity=$baseline_output_pristine_source_identity
        fi
        baseline_output_section_status=1
    fi
    if [ "$baseline_output_section_status" -eq 0 ]; then
        if baseline_link_build_output "$baseline_output_compressed_source" \
            "$baseline_output_compressed_source_identity" \
            "$baseline_output_compressed_path"; then
            baseline_output_compressed_identity=$baseline_output_link_identity
        else
            if [ "$baseline_output_link_created" = true ]; then
                baseline_output_compressed_identity=$baseline_output_compressed_source_identity
            fi
            baseline_output_section_status=1
        fi
    fi
    if [ "$baseline_output_section_status" -eq 0 ]; then
        if ! baseline_build_output_is_owned "$baseline_output_pristine_path" \
            "$baseline_output_pristine_identity" || \
            ! baseline_build_output_is_owned "$baseline_output_compressed_path" \
                "$baseline_output_compressed_identity" || \
            ! baseline_source_is_owned || ! baseline_source_original_is_owned; then
            error 'Baseline build output identity changed before commit'
            baseline_output_section_status=1
        fi
    fi
    if [ "$baseline_output_section_status" -ne 0 ]; then
        cleanup_baseline_build_outputs || baseline_output_section_status=1
        baseline_finish_output_section "$baseline_output_section_status"
        return $?
    fi
    baseline_outputs_committed=true
    baseline_published_pristine_identity=$baseline_output_pristine_identity
    baseline_published_compressed_identity=$baseline_output_compressed_identity
    baseline_published_pristine_sha256=$baseline_output_pristine_expected_sha256
    baseline_published_compressed_sha256=$baseline_output_compressed_expected_sha256
    if ! verify_published_baseline_build_outputs; then
        baseline_outputs_committed=false
        cleanup_baseline_build_outputs || baseline_output_section_status=1
        baseline_finish_output_section 1
        return $?
    fi
    baseline_output_pristine_identity=
    baseline_output_compressed_identity=
    baseline_finish_output_section 0
}

is_uint() {
    case ${1:-} in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

validate_baseline_ports() {
    baseline_ssh_port=${AJO_TEST_SSH_PORT:-2222}
    baseline_http_port=${AJO_TEST_HTTP_PORT:-8080}
    baseline_container_port=${AJO_TEST_CONTAINER_PORT:-8888}

    for baseline_port in \
        "$baseline_ssh_port" "$baseline_http_port" "$baseline_container_port"; do
        if ! is_uint "$baseline_port" || \
            ! [ "$baseline_port" -ge 1 ] 2>/dev/null || \
            ! [ "$baseline_port" -le 65535 ] 2>/dev/null; then
            error 'Baseline test ports must be integers from 1 through 65535'
            return 1
        fi
    done
    if [ "$baseline_ssh_port" = "$baseline_http_port" ] || \
        [ "$baseline_ssh_port" = "$baseline_container_port" ] || \
        [ "$baseline_http_port" = "$baseline_container_port" ]; then
        error 'Baseline test ports must be distinct'
        return 1
    fi
}

require_regular_executable() {
    required_executable_path=$1
    if [ ! -f "$required_executable_path" ] || \
        [ -L "$required_executable_path" ] || \
        [ ! -x "$required_executable_path" ]; then
        error "Required executable is missing or unsafe: $required_executable_path"
        return 1
    fi
}

baseline_artifact_file_is_unchanged() {
    baseline_checked_path=$1
    baseline_checked_expected_identity=$2
    baseline_checked_current_identity=$(baseline_artifact_file_identity \
        "$baseline_checked_path") || return 1
    [ "$baseline_checked_current_identity" = "$baseline_checked_expected_identity" ]
}

monotonic_ms() {
    awk '
        NR == 1 && $1 ~ /^[0-9]+([.][0-9]+)?$/ {
            split($1, part, ".")
            fraction = part[2] "000"
            print (part[1] * 1000) + substr(fraction, 1, 3)
            found = 1
        }
        END { if (!found) exit 1 }
    ' /proc/uptime 2>/dev/null
}

extract_qemu_info_number() {
    info_file=$1
    field_name=$2
    awk -v field="\"$field_name\"" '
        index($0, field ":") {
            value = $0
            sub(/^[^:]*:[[:space:]]*/, "", value)
            sub(/,[[:space:]]*$/, "", value)
        }
        END {
            if (value ~ /^[0-9]+$/) {
                print value
            } else {
                exit 1
            }
        }
    ' "$info_file"
}

extract_qemu_info_format() {
    info_file=$1
    awk '
        /^[[:space:]]*"format":[[:space:]]*"[^"]+",?[[:space:]]*$/ {
            value = $0
            sub(/^[^"]*"format":[[:space:]]*"/, "", value)
            sub(/"[,]?[[:space:]]*$/, "", value)
        }
        END {
            if (value != "") {
                print value
            } else {
                exit 1
            }
        }
    ' "$info_file"
}

validate_sha256() {
    printf '%s\n' "$1" | grep -Eq '^[0-9a-f]{64}$'
}

extract_tsv_uint() {
    baseline_extract_file=$1
    baseline_extract_key=$2
    awk -F '\t' -v expected_key="$baseline_extract_key" '
        NF == 2 && $1 == expected_key && $2 ~ /^[0-9]+$/ {
            value = $2
            count++
        }
        END { if (count == 1) print value; else exit 1 }
    ' "$baseline_extract_file" 2>/dev/null
}

baseline_nbd_device_suffix() {
    case $1 in
        /dev/nbd*) baseline_nbd_suffix=${1#/dev/nbd} ;;
        *) return 1 ;;
    esac
    case $baseline_nbd_suffix in
        ''|*[!0-9]*) return 1 ;;
    esac
    printf '%s\n' "$baseline_nbd_suffix"
}

baseline_nbd_devices() {
    for baseline_nbd_candidate in /dev/nbd*; do
        [ -b "$baseline_nbd_candidate" ] || continue
        baseline_nbd_device_suffix "$baseline_nbd_candidate" >/dev/null || continue
        printf '%s\n' "$baseline_nbd_candidate"
    done
    return 0
}

baseline_read_nbd_size() {
    baseline_nbd_read_size=$(blockdev --getsize64 "$1" 2>/dev/null) || return 1
}

baseline_read_nbd_pid_state() {
    baseline_nbd_read_pid_file=$baseline_nbd_sys_root/nbd$1/pid
    baseline_nbd_read_pid_state=
    baseline_nbd_read_pid=
    if [ -e "$baseline_nbd_read_pid_file" ] || \
        [ -L "$baseline_nbd_read_pid_file" ]; then
        [ -r "$baseline_nbd_read_pid_file" ] || return 1
        IFS= read -r baseline_nbd_read_pid < "$baseline_nbd_read_pid_file" || \
            return 1
        baseline_nbd_read_pid_state=present
    else
        if [ -e "$baseline_nbd_read_pid_file" ] || \
            [ -L "$baseline_nbd_read_pid_file" ]; then
            return 1
        fi
        baseline_nbd_read_pid_state=absent
    fi
}

baseline_observe_nbd_state() {
    baseline_nbd_observed_device=$1
    baseline_nbd_observed_state=
    baseline_nbd_observed_size=
    baseline_nbd_observed_pid=
    baseline_nbd_observed_suffix=$(baseline_nbd_device_suffix \
        "$baseline_nbd_observed_device") || return 1
    [ -d "$baseline_nbd_sys_root/nbd$baseline_nbd_observed_suffix" ] || return 1
    baseline_read_nbd_size "$baseline_nbd_observed_device" || return 1
    baseline_nbd_first_size=$baseline_nbd_read_size
    is_uint "$baseline_nbd_first_size" || return 1
    baseline_read_nbd_pid_state "$baseline_nbd_observed_suffix" || return 1
    baseline_nbd_first_pid_state=$baseline_nbd_read_pid_state
    baseline_nbd_first_pid=$baseline_nbd_read_pid
    case $baseline_nbd_first_pid_state in
        absent) [ -z "$baseline_nbd_first_pid" ] || return 1 ;;
        present) is_uint "$baseline_nbd_first_pid" || return 1 ;;
        *) return 1 ;;
    esac
    baseline_read_nbd_size "$baseline_nbd_observed_device" || return 1
    baseline_nbd_second_size=$baseline_nbd_read_size
    is_uint "$baseline_nbd_second_size" || return 1
    baseline_read_nbd_pid_state "$baseline_nbd_observed_suffix" || return 1
    baseline_nbd_second_pid_state=$baseline_nbd_read_pid_state
    baseline_nbd_second_pid=$baseline_nbd_read_pid
    case $baseline_nbd_second_pid_state in
        absent) [ -z "$baseline_nbd_second_pid" ] || return 1 ;;
        present) is_uint "$baseline_nbd_second_pid" || return 1 ;;
        *) return 1 ;;
    esac
    [ -d "$baseline_nbd_sys_root/nbd$baseline_nbd_observed_suffix" ] || return 1
    [ "$baseline_nbd_first_size" = "$baseline_nbd_second_size" ] || return 1
    [ "$baseline_nbd_first_pid_state" = "$baseline_nbd_second_pid_state" ] || \
        return 1
    [ "$baseline_nbd_first_pid" = "$baseline_nbd_second_pid" ] || return 1
    if [ "$baseline_nbd_first_size" -eq 0 ] 2>/dev/null && \
        [ "$baseline_nbd_first_pid_state" = absent ]; then
        baseline_nbd_observed_state=free
    elif [ "$baseline_nbd_first_size" -gt 0 ] 2>/dev/null && \
        [ "$baseline_nbd_first_pid_state" = present ] && \
        [ "$baseline_nbd_first_pid" -gt 0 ] 2>/dev/null; then
        baseline_nbd_observed_state=connected
    else
        return 1
    fi
    baseline_nbd_observed_size=$baseline_nbd_first_size
    baseline_nbd_observed_pid=$baseline_nbd_first_pid
}

capture_build_resource_snapshot() {
    baseline_resource_output=$1
    baseline_resource_raw=$test_session_dir/build-resources.raw
    baseline_resource_sorted=$test_session_dir/build-resources.sorted
    baseline_resource_staged=$test_session_dir/build-resources.tsv

    if ! : > "$baseline_resource_raw" 2>/dev/null; then
        error 'Cannot stage build resource snapshot'
        return 1
    fi
    if ! baseline_nbd_list=$(baseline_nbd_devices); then
        error 'Cannot inspect builder NBD devices'
        rm -f -- "$baseline_resource_raw" 2>/dev/null
        return 1
    fi
    for baseline_nbd_device in $baseline_nbd_list; do
        if ! baseline_observe_nbd_state "$baseline_nbd_device"; then
            error "Builder NBD state is ambiguous: $baseline_nbd_device"
            rm -f -- "$baseline_resource_raw" 2>/dev/null
            return 1
        fi
        if [ "$baseline_nbd_observed_state" = connected ]; then
            printf 'nbd\t%s\t%s:%s\n' "$baseline_nbd_device" \
                "$baseline_nbd_observed_size" "$baseline_nbd_observed_pid" >> \
                "$baseline_resource_raw" 2>/dev/null || {
                    error 'Cannot stage builder NBD state'
                    rm -f -- "$baseline_resource_raw" 2>/dev/null
                    return 1
                }
        fi
    done
    if ! awk '
        $5 ~ "^/tmp/make[.][^/]+(/|$)" {
            if ($3 !~ /^[0-9]+:[0-9]+$/) exit 1
            print "mount\t" $1 ":" $5 "\t" $3
        }
    ' /proc/self/mountinfo >> "$baseline_resource_raw" 2>/dev/null; then
        error 'Cannot inspect builder mount state'
        rm -f -- "$baseline_resource_raw" 2>/dev/null
        return 1
    fi
    for baseline_make_entry in /tmp/make.* /tmp/tmp.*
    do
        [ -e "$baseline_make_entry" ] || [ -L "$baseline_make_entry" ] || continue
        if ! printf '%s' "$baseline_make_entry" | \
            LC_ALL=C awk '/[[:space:]]/ { invalid = 1 } END { exit invalid ? 1 : 0 }'; then
            error 'Builder temporary path contains whitespace'
            rm -f -- "$baseline_resource_raw" 2>/dev/null
            return 1
        fi
        if [ -L "$baseline_make_entry" ]; then
            baseline_make_type=symlink
        elif [ -d "$baseline_make_entry" ]; then
            baseline_make_type=directory
        elif [ -f "$baseline_make_entry" ]; then
            baseline_make_type=regular
        else
            baseline_make_type=other
        fi
        baseline_make_identity=$(stat -c '%d:%i' -- \
            "$baseline_make_entry" 2>/dev/null) || {
                error 'Cannot identify builder temporary state'
                rm -f -- "$baseline_resource_raw" 2>/dev/null
                return 1
            }
        case $baseline_make_identity in
            :*|*:|*:*:*|*[!0-9:]*)
                error 'Builder temporary state has an invalid identity'
                rm -f -- "$baseline_resource_raw" 2>/dev/null
                return 1
                ;;
            *:*) ;;
            *)
                error 'Builder temporary state has an invalid identity'
                rm -f -- "$baseline_resource_raw" 2>/dev/null
                return 1
                ;;
        esac
        if ! printf 'entry\t%s\t%s:%s\n' "$baseline_make_entry" \
            "$baseline_make_type" "$baseline_make_identity" >> \
            "$baseline_resource_raw" 2>/dev/null; then
            error 'Cannot stage builder temporary state'
            rm -f -- "$baseline_resource_raw" 2>/dev/null
            return 1
        fi
    done
    if ! LC_ALL=C sort "$baseline_resource_raw" > "$baseline_resource_sorted" 2>/dev/null; then
        error 'Cannot sort build resource snapshot'
        rm -f -- "$baseline_resource_raw" "$baseline_resource_sorted" 2>/dev/null
        return 1
    fi
    if ! {
        printf 'schema\tajo.baseline.build-resources.v2\n'
        printf 'kind\tidentifier\tvalue\n'
        cat "$baseline_resource_sorted"
    } > "$baseline_resource_staged" 2>/dev/null; then
        error 'Cannot write build resource snapshot'
        rm -f -- "$baseline_resource_raw" "$baseline_resource_sorted" \
            "$baseline_resource_staged" 2>/dev/null
        return 1
    fi
    if ! mv -- "$baseline_resource_staged" "$baseline_resource_output" 2>/dev/null; then
        error 'Cannot publish build resource snapshot'
        rm -f -- "$baseline_resource_raw" "$baseline_resource_sorted" \
            "$baseline_resource_staged" 2>/dev/null
        return 1
    fi
    rm -f -- "$baseline_resource_raw" "$baseline_resource_sorted" 2>/dev/null || {
        error 'Cannot clean build resource snapshot staging'
        return 1
    }
}


capture_artifact_metrics() {
    baseline_image=$1
    baseline_pristine_qcow2=${2:-}
    baseline_qcow2=$baseline_image
    baseline_metrics_qcow2=$baseline_image
    baseline_image_identity=$(baseline_artifact_file_identity "$baseline_image") || {
        error 'Baseline source image is not a regular file'
        return 1
    }
    baseline_pristine_identity=
    if [ -n "$baseline_pristine_qcow2" ]; then
        baseline_pristine_identity=$(baseline_artifact_file_identity \
            "$baseline_pristine_qcow2") || {
                error 'Pristine baseline qcow2 image is not a regular file'
                return 1
            }
    fi
    baseline_metrics_identity=$baseline_image_identity
    baseline_source_encoding=none

    case $baseline_image in
        *.qcow2.bz2)
            baseline_source_encoding=bzip2
            baseline_qcow2=$test_session_dir/baseline.qcow2
            baseline_artifact_file_is_unchanged \
                "$baseline_image" "$baseline_image_identity" || {
                    error 'Baseline source image identity changed before decompression'
                    return 1
                }
            if ! bunzip2 -kc -- "$baseline_image" > "$baseline_qcow2" 2>/dev/null; then
                error 'Cannot decompress baseline image'
                return 1
            fi
            baseline_artifact_file_is_unchanged \
                "$baseline_image" "$baseline_image_identity" || {
                    error 'Baseline source image identity changed during decompression'
                    return 1
                }
            if [ -n "$baseline_pristine_qcow2" ]; then
                baseline_artifact_file_is_unchanged \
                    "$baseline_pristine_qcow2" "$baseline_pristine_identity" || {
                        error 'Pristine baseline qcow2 image identity changed before comparison'
                        return 1
                    }
                if ! cmp "$baseline_qcow2" "$baseline_pristine_qcow2" >/dev/null 2>&1; then
                    error 'Compressed baseline image does not match pristine qcow2'
                    return 1
                fi
                baseline_artifact_file_is_unchanged \
                    "$baseline_pristine_qcow2" "$baseline_pristine_identity" || {
                        error 'Pristine baseline qcow2 image identity changed during comparison'
                        return 1
                    }
                baseline_metrics_qcow2=$baseline_pristine_qcow2
                baseline_metrics_identity=$baseline_pristine_identity
            fi
            ;;
        *.qcow2) ;;
        *)
            error 'Baseline requires a qcow2 or qcow2.bz2 DigitalOcean image'
            return 1
            ;;
    esac

    baseline_qemu_info=$test_session_dir/qemu-info.json
    baseline_artifact_file_is_unchanged \
        "$baseline_metrics_qcow2" "$baseline_metrics_identity" || {
            error 'Baseline qcow2 image identity changed before inspection'
            return 1
        }
    if ! qemu-img info --output=json "$baseline_metrics_qcow2" > "$baseline_qemu_info" 2>/dev/null; then
        error 'Cannot inspect baseline qcow2 image'
        return 1
    fi
    baseline_artifact_file_is_unchanged \
        "$baseline_metrics_qcow2" "$baseline_metrics_identity" || {
            error 'Baseline qcow2 image identity changed during inspection'
            return 1
        }
    baseline_qcow2_format=$(extract_qemu_info_format "$baseline_qemu_info") || {
        error 'Cannot parse baseline image format'
        return 1
    }
    [ "$baseline_qcow2_format" = qcow2 ] || {
        error 'Baseline image is not qcow2'
        return 1
    }
    baseline_virtual_bytes=$(extract_qemu_info_number "$baseline_qemu_info" virtual-size) || {
        error 'Cannot parse baseline virtual size'
        return 1
    }
    baseline_allocated_bytes=$(extract_qemu_info_number "$baseline_qemu_info" actual-size) || {
        error 'Cannot parse baseline allocated size'
        return 1
    }
    baseline_artifact_file_is_unchanged \
        "$baseline_image" "$baseline_image_identity" || {
            error 'Baseline source image identity changed before size measurement'
            return 1
        }
    baseline_source_bytes=$(stat -c %s -- "$baseline_image" 2>/dev/null) || {
        error 'Cannot measure baseline source size'
        return 1
    }
    baseline_artifact_file_is_unchanged \
        "$baseline_image" "$baseline_image_identity" || {
            error 'Baseline source image identity changed during size measurement'
            return 1
        }
    baseline_artifact_file_is_unchanged \
        "$baseline_metrics_qcow2" "$baseline_metrics_identity" || {
            error 'Baseline qcow2 image identity changed before size measurement'
            return 1
        }
    baseline_qcow2_bytes=$(stat -c %s -- "$baseline_metrics_qcow2" 2>/dev/null) || {
        error 'Cannot measure baseline qcow2 size'
        return 1
    }
    baseline_artifact_file_is_unchanged \
        "$baseline_metrics_qcow2" "$baseline_metrics_identity" || {
            error 'Baseline qcow2 image identity changed during size measurement'
            return 1
        }
    baseline_artifact_file_is_unchanged \
        "$baseline_image" "$baseline_image_identity" || {
            error 'Baseline source image identity changed before digest'
            return 1
        }
    baseline_source_sha256=$(sha256sum "$baseline_image" 2>/dev/null | awk '{print $1}') || {
        error 'Cannot digest baseline source image'
        return 1
    }
    baseline_artifact_file_is_unchanged \
        "$baseline_image" "$baseline_image_identity" || {
            error 'Baseline source image identity changed during digest'
            return 1
        }
    baseline_artifact_file_is_unchanged \
        "$baseline_metrics_qcow2" "$baseline_metrics_identity" || {
            error 'Baseline qcow2 image identity changed before digest'
            return 1
        }
    baseline_qcow2_sha256=$(sha256sum "$baseline_metrics_qcow2" 2>/dev/null | awk '{print $1}') || {
        error 'Cannot digest baseline qcow2 image'
        return 1
    }
    baseline_artifact_file_is_unchanged \
        "$baseline_metrics_qcow2" "$baseline_metrics_identity" || {
            error 'Baseline qcow2 image identity changed during digest'
            return 1
        }

    for baseline_number in \
        "$baseline_virtual_bytes" \
        "$baseline_allocated_bytes" \
        "$baseline_source_bytes" \
        "$baseline_qcow2_bytes"; do
        is_uint "$baseline_number" || {
            error 'Baseline image measurement is not an unsigned integer'
            return 1
        }
    done
    if ! validate_sha256 "$baseline_source_sha256" || \
        ! validate_sha256 "$baseline_qcow2_sha256"; then
        error 'Baseline image digest is invalid'
        return 1
    fi
}

append_baseline_status() {
    baseline_check_name=$1
    baseline_check_status=$2
    append_baseline_field "${baseline_check_name}_status" "$baseline_check_status"
    if [ "$baseline_check_status" = fail ]; then
        baseline_result=fail
        [ -n "$baseline_failure_stage" ] || baseline_failure_stage=$baseline_check_name
        if [ -n "$baseline_failed_checks" ]; then
            baseline_failed_checks=$baseline_failed_checks,$baseline_check_name
        else
            baseline_failed_checks=$baseline_check_name
        fi
    fi
}

run_ssh_script() {
    ssh_port=$1
    remote_command=$2
    host_timeout=${3:-70}
    is_uint "$host_timeout" && [ "$host_timeout" -gt 0 ] 2>/dev/null || return 1
    [ "$host_timeout" -le 3600 ] 2>/dev/null || return 1

    busybox timeout -s KILL "$host_timeout" \
        ssh -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o ConnectTimeout=5 \
        -o ServerAliveInterval=5 \
        -o ServerAliveCountMax=3 \
        -o LogLevel=ERROR \
        -i "$test_ssh_private_key_file" \
        -p "$ssh_port" \
        ajo@127.0.0.1 \
        "$remote_command"
}

wait_for_bootstrap() {
    ssh_port=$1
    max_wait=$2
    start_time=$3
    is_uint "$max_wait" && [ "$max_wait" -gt 0 ] 2>/dev/null || return 1
    [ "$max_wait" -le 3600 ] 2>/dev/null || return 1
    is_uint "$start_time" || return 1

    while true; do
        current_time=$(monotonic_ms) || return 1
        elapsed=$((current_time - start_time))
        [ "$elapsed" -ge 0 ] 2>/dev/null || return 1
        if [ "$elapsed" -ge "$((max_wait * 1000))" ]; then
            return 1
        fi
        bootstrap_remaining_ms=$((max_wait * 1000 - elapsed))
        bootstrap_attempt_timeout=$(( (bootstrap_remaining_ms + 999) / 1000 ))
        [ "$bootstrap_attempt_timeout" -le 5 ] || bootstrap_attempt_timeout=5
        if run_ssh_command "$ssh_port" \
            'test -f /var/lib/ajo/.bootstrapped' "$bootstrap_attempt_timeout"; then
            current_time=$(monotonic_ms) || return 1
            baseline_bootstrap_duration_ms=$((current_time - start_time))
            [ "$baseline_bootstrap_duration_ms" -le "$((max_wait * 1000))" ] || return 1
            return 0
        fi
        current_time=$(monotonic_ms) || return 1
        elapsed=$((current_time - start_time))
        [ "$elapsed" -lt "$((max_wait * 1000))" ] || return 1
        sleep 1
    done
}

capture_guest_inventory() {
    ssh_port=$1
    if ! baseline_artifact_capture_files processes.tsv processes.stderr \
        run_ssh_script "$ssh_port" \
        'busybox timeout -s KILL 60 ash -s -- processes' \
        < "$SCRIPT_DIR/guest-baseline.sh"; then
        error 'Cannot capture guest processes inventory'
        return 1
    fi
    guest_metrics_file=$baseline_artifact_work_dir/host.txt
    if ! baseline_artifact_capture_files host.txt host.stderr \
        run_ssh_script "$ssh_port" \
        'busybox timeout -s KILL 60 ash -s -- host --format text' \
        < "$PROJECT_ROOT/measure.sh"; then
        error 'Cannot capture guest host metrics'
        return 1
    fi
    baseline_guest_memory_total_kib=$(baseline_text_field_value \
        host.txt memory_total_kib) || return 1
    for guest_inventory_name in filesystem packages package-closures services world; do
        case $guest_inventory_name in
            filesystem) guest_inventory_file=filesystem.tsv ;;
            packages) guest_inventory_file=packages.tsv ;;
            package-closures) guest_inventory_file=package-closures.tsv ;;
            services) guest_inventory_file=services.tsv ;;
            world) guest_inventory_file=world.txt ;;
        esac
        if ! baseline_artifact_capture_files "$guest_inventory_file" \
            "$guest_inventory_name.stderr" run_ssh_script "$ssh_port" \
            "busybox timeout -s KILL 60 ash -s -- $guest_inventory_name" \
            < "$SCRIPT_DIR/guest-baseline.sh"; then
            error "Cannot capture guest $guest_inventory_name inventory"
            return 1
        fi
    done

    baseline_filesystem_total_kib=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/filesystem.tsv" total_kib) || return 1
    baseline_filesystem_used_kib=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/filesystem.tsv" used_kib) || return 1
    baseline_filesystem_available_kib=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/filesystem.tsv" available_kib) || return 1
    baseline_filesystem_reserved_kib=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/filesystem.tsv" reserved_kib) || return 1
    baseline_package_values=$(awk -F '\t' '
        NR <= 2 { next }
        NF == 5 && $3 ~ /^[0-9]+$/ { count++; bytes += $3; next }
        { exit 1 }
        END { if (count > 0) print count " " bytes; else exit 1 }
    ' "$baseline_artifact_work_dir/packages.tsv") || return 1
    IFS=' ' read -r baseline_package_count baseline_package_installed_bytes <<EOF
$baseline_package_values
EOF
    baseline_process_sampled=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/processes.tsv" sampled_count) || return 1
    baseline_process_skipped=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/processes.tsv" skipped_count) || return 1
    baseline_process_rss_sum_kib=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/processes.tsv" rss_sum_kib) || return 1
    baseline_process_excluded_count=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/processes.tsv" excluded_count) || return 1
    baseline_process_excluded_rss_sum_kib=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/processes.tsv" excluded_rss_sum_kib) || return 1
    baseline_openrc_runlevel_link_count=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/services.tsv" runlevel_link_count) || return 1
    baseline_openrc_enabled_service_count=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/services.tsv" enabled_service_count) || return 1
    baseline_openrc_started_service_count=$(extract_tsv_uint \
        "$baseline_artifact_work_dir/services.tsv" started_service_count) || return 1
    if ! is_uint "$baseline_filesystem_total_kib" || \
        ! is_uint "$baseline_filesystem_used_kib" || \
        ! is_uint "$baseline_filesystem_available_kib" || \
        ! is_uint "$baseline_filesystem_reserved_kib" || \
        ! is_uint "$baseline_package_count" || \
        ! is_uint "$baseline_package_installed_bytes" || \
        ! is_uint "$baseline_process_sampled" || \
        ! is_uint "$baseline_process_skipped" || \
        ! is_uint "$baseline_process_rss_sum_kib" || \
        ! is_uint "$baseline_process_excluded_count" || \
        ! is_uint "$baseline_process_excluded_rss_sum_kib" || \
        ! is_uint "$baseline_openrc_runlevel_link_count" || \
        ! is_uint "$baseline_openrc_enabled_service_count" || \
        ! is_uint "$baseline_openrc_started_service_count"; then
        error 'Guest inventory counts are invalid'
        return 1
    fi
}

wait_for_guest_quiescence() {
    sleep "$baseline_guest_quiescence_seconds"
}

capture_podman_baseline() {
    ssh_port=$1
    baseline_container_digest=sha256:e0baf8c394150ac5a14925e179100519f5e37c53547f647acbd9f8eb3e5c4528
    baseline_container_reference=docker.io/library/alpine@$baseline_container_digest
    baseline_podman_pull_timeout_seconds=600
    baseline_podman_start_timeout_seconds=120
    baseline_podman_pull_started=$(monotonic_ms) || return 1
    if baseline_artifact_capture_files podman-pull.txt podman-pull.stderr \
        run_ssh_script "$ssh_port" \
        "busybox timeout -s KILL $baseline_podman_pull_timeout_seconds podman pull $baseline_container_reference" \
        "$((baseline_podman_pull_timeout_seconds + 10))"; then
        baseline_podman_pull_status=pass
    else
        baseline_podman_pull_status=fail
    fi
    baseline_podman_pull_finished=$(monotonic_ms) || return 1
    baseline_podman_pull_duration_ms=$((baseline_podman_pull_finished - baseline_podman_pull_started))

    baseline_podman_start_started=$(monotonic_ms) || return 1
    if baseline_artifact_capture_files podman-start.txt podman-start.stderr \
        run_ssh_script "$ssh_port" \
        "busybox timeout -s KILL $baseline_podman_start_timeout_seconds podman run --pull=never --rm $baseline_container_reference true" \
        "$((baseline_podman_start_timeout_seconds + 10))"; then
        baseline_podman_start_status=pass
    else
        baseline_podman_start_status=fail
    fi
    baseline_podman_start_finished=$(monotonic_ms) || return 1
    baseline_podman_start_duration_ms=$((baseline_podman_start_finished - baseline_podman_start_started))
    if ! is_uint "$baseline_podman_pull_duration_ms" || \
        ! is_uint "$baseline_podman_start_duration_ms"; then
        error 'Podman timing is invalid'
        return 1
    fi

    if baseline_resolved_container_digest=$(run_ssh_command "$ssh_port" \
        "busybox timeout -s KILL $baseline_podman_start_timeout_seconds podman image inspect --format '{{.Digest}}' $baseline_container_reference"); then
        case $baseline_resolved_container_digest in
            sha256:????????????????????????????????????????????????????????????????) ;;
            *) baseline_resolved_container_digest=unavailable ;;
        esac
    else
        baseline_resolved_container_digest=unavailable
    fi
    if ! baseline_artifact_write_file workload.tsv printf \
        'schema\tajo.baseline.workload.v1\nreference\t%s\nexpected_digest\t%s\nresolved_digest\t%s\npull_timeout_seconds\t%s\npull_status\t%s\npull_duration_ms\t%s\nstart_timeout_seconds\t%s\nstart_status\t%s\nstart_duration_ms\t%s\n' \
        "$baseline_container_reference" \
        "$baseline_container_digest" \
        "$baseline_resolved_container_digest" \
        "$baseline_podman_pull_timeout_seconds" \
        "$baseline_podman_pull_status" \
        "$baseline_podman_pull_duration_ms" \
        "$baseline_podman_start_timeout_seconds" \
        "$baseline_podman_start_status" \
        "$baseline_podman_start_duration_ms" 2>/dev/null; then
        error 'Cannot write baseline workload evidence'
        return 1
    fi
}

capture_nginx_baseline() {
    ssh_port=$1
    http_port=${AJO_TEST_HTTP_PORT:-8080}
    baseline_nginx_requests=100
    baseline_nginx_timeout_seconds=60
    baseline_nginx_total_ms=not_measured
    baseline_nginx_mean_us=not_measured
    baseline_nginx_requests_per_second=not_measured

    baseline_nginx_status_file=$baseline_artifact_work_dir/nginx-service-status.txt
    # The guest shell, not this runner, expands the quoted service script.
    # shellcheck disable=SC2016
    if ! baseline_artifact_capture_files nginx-service-status.txt \
        nginx-service-status.stderr run_ssh_command "$ssh_port" '
        if ! command -v nginx >/dev/null 2>&1; then
            printf "absent\n"
            exit 0
        fi
        doas rc-service --exists nginx >/dev/null 2>&1 || exit 1
        nginx_status_code=0
        if nginx_status=$(doas rc-service nginx status 2>&1); then
            nginx_status_code=0
        else
            nginx_status_code=$?
        fi
        printf "%s\n%s\n" "$nginx_status_code" "$nginx_status"
    '; then
        error 'Cannot query nginx service status'
        return 1
    fi
    baseline_nginx_state=$(awk '
        NR == 1 && $0 == "absent" { state = "absent"; absent = 1; next }
        NR == 1 && ($0 == "0" || $0 == "3") { code = $0; next }
        NR == 2 && NF == 3 && $1 == "*" && $2 == "status:" &&
            ($3 == "started" || $3 == "stopped") { service = $3; next }
        { invalid = 1 }
        END {
            if (!invalid && absent && NR == 1) print state
            else if (!invalid && NR == 2 &&
                ((code == "0" && service == "started") ||
                 (code == "3" && service == "stopped"))) print service
            else exit 1
        }
    ' "$baseline_nginx_status_file" 2>/dev/null) || {
        error 'Cannot parse nginx service status'
        return 1
    }
    case $baseline_nginx_state in
        started) baseline_nginx_active=true ;;
        stopped|absent)
            baseline_nginx_active=false
            baseline_nginx_probe_status=skipped
            baseline_nginx_requests=0
            return 0
            ;;
    esac

    if ! wait_for_http "$http_port" 15; then
        baseline_nginx_probe_status=fail
        return 0
    fi

    baseline_nginx_timing=$baseline_artifact_work_dir/nginx-time.txt
    # The bounded child shell expands request counters and positional arguments.
    # shellcheck disable=SC2016
    if baseline_artifact_capture_stderr_file nginx-time.txt \
        busybox time -p busybox timeout -s KILL \
        "$baseline_nginx_timeout_seconds" sh -c '
        request=0
        while [ "$request" -lt "$1" ]; do
            busybox timeout -s KILL 2 \
                wget -T 2 -qO /dev/null "http://127.0.0.1:$2" || exit 1
            request=$((request + 1))
        done
    ' baseline-nginx "$baseline_nginx_requests" "$http_port"; then
        baseline_nginx_probe_status=pass
    else
        baseline_nginx_probe_status=fail
        return 0
    fi

    baseline_nginx_total_ms=$(awk '
        $1 == "real" && $2 ~ /^[0-9]+([.][0-9]+)?$/ {
            split($2, part, ".")
            fraction = part[2] "000"
            print (part[1] * 1000) + substr(fraction, 1, 3)
            found = 1
        }
        END { if (!found) exit 1 }
    ' "$baseline_nginx_timing") || {
        baseline_nginx_probe_status=fail
        baseline_nginx_total_ms=not_measured
        return 0
    }
    is_uint "$baseline_nginx_total_ms" || {
        baseline_nginx_probe_status=fail
        baseline_nginx_total_ms=not_measured
        return 0
    }
    if [ "$baseline_nginx_total_ms" -gt 0 ]; then
        baseline_nginx_mean_us=$((baseline_nginx_total_ms * 1000 / baseline_nginx_requests))
        baseline_nginx_requests_per_second=$((baseline_nginx_requests * 1000 / baseline_nginx_total_ms))
    fi
}

validate_baseline_measurement_evidence() {
    baseline_measurement_required_files='
artifact.tsv build.log build-resources-after.tsv build-resources-before.tsv
builder-host.txt builder.tsv filesystem.tsv host.txt nginx.tsv package-closures.tsv
packages.tsv processes.tsv services.tsv workload.tsv world.txt'
    for baseline_measurement_required_file in $baseline_measurement_required_files; do
        [ -s "$baseline_artifact_work_dir/$baseline_measurement_required_file" ] || {
            error "Baseline measurement is missing evidence: $baseline_measurement_required_file"
            return 1
        }
    done

    baseline_configured_memory_mib=$(baseline_field_value memory_mib) || return 1
    baseline_configured_cpu_count=$(baseline_field_value cpu_count) || return 1
    is_uint "$baseline_configured_memory_mib" && \
        is_uint "$baseline_configured_cpu_count" || return 1
    baseline_configured_memory_kib=$((baseline_configured_memory_mib * 1024))
    baseline_minimum_memory_kib=$((baseline_configured_memory_kib * 7 / 8))
    baseline_observed_memory_kib=$(baseline_text_field_value \
        host.txt memory_total_kib) || return 1
    [ "$(baseline_text_field_value host.txt cpu_logical_count)" = \
        "$baseline_configured_cpu_count" ] && \
        [ "$baseline_observed_memory_kib" = "$baseline_guest_memory_total_kib" ] && \
        [ "$baseline_observed_memory_kib" -ge "$baseline_minimum_memory_kib" ] 2>/dev/null && \
        [ "$baseline_observed_memory_kib" -le "$baseline_configured_memory_kib" ] 2>/dev/null && \
        [ "$(baseline_text_field_value host.txt root_total_kib)" = \
            "$baseline_filesystem_total_kib" ] && \
        [ "$(baseline_text_field_value host.txt apk_installed_packages)" = \
            "$baseline_package_count" ] && \
        [ "$(baseline_text_field_value host.txt openrc_runlevel_links)" = \
            "$baseline_openrc_runlevel_link_count" ] || {
            error 'Baseline guest host evidence disagrees with inventory'
            return 1
        }
    [ "$baseline_process_skipped" -eq 0 ] 2>/dev/null || {
        error 'Baseline measurement contains skipped process rows'
        return 1
    }

    [ "$baseline_container_digest" = "$baseline_resolved_container_digest" ] || {
        error 'Baseline measurement resolved an unexpected container digest'
        return 1
    }
    case $baseline_container_reference in
        *"@$baseline_container_digest") ;;
        *)
            error 'Baseline measurement container reference is not digest pinned'
            return 1
            ;;
    esac
    for baseline_measurement_digest in \
        "$baseline_source_sha256" \
        "$baseline_qcow2_sha256" \
        "$baseline_container_digest" \
        "$baseline_resolved_container_digest"; do
        case $baseline_measurement_digest in
            sha256:*) baseline_measurement_digest=${baseline_measurement_digest#sha256:} ;;
        esac
        validate_sha256 "$baseline_measurement_digest" || {
            error 'Baseline measurement contains an invalid digest'
            return 1
        }
    done

    if ! {
        baseline_validate_host_text builder-host.txt && \
            baseline_validate_host_text host.txt && \
            baseline_validate_artifact_evidence && \
            baseline_validate_build_resource_evidence && \
            baseline_validate_builder_evidence && \
            baseline_validate_filesystem_evidence && \
            baseline_validate_package_closures_evidence && \
            baseline_validate_packages_evidence && \
            baseline_validate_processes_evidence && \
            baseline_validate_services_evidence && \
            baseline_validate_workload_evidence && \
            baseline_validate_nginx_evidence && \
            baseline_validate_nginx_timing && \
            baseline_validate_world_evidence
    }; then
        error 'Baseline measurement evidence is inconsistent'
        return 1
    fi
}

generate_baseline_checksums() {
    (
        CDPATH='' cd -- "$baseline_artifact_work_dir" || exit 1
        LC_ALL=C
        export LC_ALL
        for baseline_evidence_file in *; do
            [ -f "$baseline_evidence_file" ] || continue
            case $baseline_evidence_file in
                checksums.sha256) continue ;;
            esac
            sha256sum "$baseline_evidence_file" || exit 1
        done
    )
}

write_baseline_checksums() {
    if ! baseline_artifact_capture_file checksums.sha256 \
        generate_baseline_checksums 2>/dev/null; then
        error 'Cannot write baseline evidence checksums'
        return 1
    fi
    [ -s "$baseline_artifact_work_dir/checksums.sha256" ] || {
        error 'Baseline has no evidence files to checksum'
        return 1
    }
}

publish_failed_baseline() {
    baseline_process_cleanup_complete=true
    if [ -n "$QEMU_PID" ]; then
        if stop_test_session_process "$QEMU_PID"; then
            QEMU_PID=
            append_baseline_status qemu_stop pass || return 1
        else
            append_baseline_status qemu_stop fail || return 1
            baseline_process_cleanup_complete=false
        fi
    fi
    if [ -n "$PHP_PID" ]; then
        if stop_test_session_process "$PHP_PID"; then
            PHP_PID=
            append_baseline_status metadata_stop pass || return 1
        else
            append_baseline_status metadata_stop fail || return 1
            baseline_process_cleanup_complete=false
        fi
    fi
    qemu_log=$test_session_dir/qemu.log
    if [ -f "$qemu_log" ]; then
        copy_baseline_file "$qemu_log" qemu.log || return 1
    fi
    metadata_log=$test_session_dir/metadata.log
    if [ -f "$metadata_log" ]; then
        copy_baseline_file "$metadata_log" metadata.log || return 1
    fi
    if remove_metadata_network; then
        append_baseline_status metadata_network_cleanup pass || return 1
    else
        append_baseline_status metadata_network_cleanup fail || return 1
    fi
    if [ "$baseline_outputs_committed" = true ] && \
        [ "$baseline_output_integrity_status_recorded" = false ]; then
        if verify_published_baseline_build_outputs; then
            append_baseline_status build_output_integrity pass || return 1
        else
            append_baseline_status build_output_integrity fail || return 1
        fi
        baseline_output_integrity_status_recorded=true
    fi
    if [ "$baseline_source_tree_status_recorded" = false ] && \
        { [ "$baseline_result" = pass ] || \
            [ "$baseline_failure_stage" = budget ]; }; then
        if verify_baseline_source; then
            append_baseline_status source_tree pass || return 1
        else
            append_baseline_status source_tree fail || return 1
        fi
        baseline_source_tree_status_recorded=true
    fi
    if cleanup_baseline_build_outputs; then
        baseline_output_cleanup_complete=true
    else
        append_baseline_status build_output_cleanup fail || return 1
        baseline_output_cleanup_complete=false
    fi
    if [ "$baseline_output_cleanup_complete" = true ] && \
        cleanup_baseline_source; then
        append_baseline_status source_cleanup pass || return 1
        baseline_source_cleanup_complete=true
    else
        append_baseline_status source_cleanup fail || return 1
        baseline_source_cleanup_complete=false
    fi
    if [ "$baseline_process_cleanup_complete" = true ] && \
        [ "$baseline_source_cleanup_complete" = true ] && \
        remove_test_session; then
        append_baseline_status test_session_cleanup pass || return 1
    else
        append_baseline_status test_session_cleanup fail || return 1
    fi
    append_baseline_field failure_stage "${baseline_failure_stage:-none}" || return 1
    append_baseline_field failed_checks "$baseline_failed_checks" || return 1
    append_baseline_field result "$baseline_result" || return 1
    write_baseline_checksums || return 1
    published_baseline_dir=$baseline_artifact_output_dir
    publish_baseline_artifact "$baseline_result" || return 1
    if ! verify_published_baseline_artifact \
        "$published_baseline_dir" "$baseline_result"; then
        error 'Published baseline failed independent verification'
        return 1
    fi
    log "Baseline artifact: $published_baseline_dir"
}

run_baseline_image_build() {
    (CDPATH='' cd -- "$PROJECT_ROOT" && ./build.sh digitalocean)
}

run_baseline_repository_gate() {
    baseline_gate_current_uid=$(id -u 2>/dev/null) || {
        error 'Cannot identify repository gate caller'
        return 1
    }
    case $baseline_gate_current_uid in
        ''|*[!0-9]*)
            error 'Repository gate caller has an invalid user ID'
            return 1
            ;;
    esac
    if [ "$baseline_gate_current_uid" -ne 0 ] 2>/dev/null; then
        (CDPATH='' cd -- "$PROJECT_ROOT" && ./check.sh)
        return
    fi

    baseline_gate_operator=${DOAS_USER:-}
    case $baseline_gate_operator in
        ''|root|-*|*[!A-Za-z0-9_.-]*)
            error 'Baseline requires a non-root doas operator for the repository gate'
            return 1
            ;;
    esac
    baseline_gate_operator_uid=$(id -u "$baseline_gate_operator" 2>/dev/null) || {
        error 'Cannot resolve repository gate operator'
        return 1
    }
    baseline_gate_operator_gid=$(id -g "$baseline_gate_operator" 2>/dev/null) || {
        error 'Cannot resolve repository gate operator group'
        return 1
    }
    baseline_gate_checkout_uid=$(stat -c '%u' -- "$PROJECT_ROOT" 2>/dev/null) || {
        error 'Cannot identify repository checkout owner'
        return 1
    }
    case $baseline_gate_operator_uid:$baseline_gate_operator_gid:$baseline_gate_checkout_uid in
        *[!0-9:]*|:*|*:|*:*:*:*)
            error 'Repository gate ownership is invalid'
            return 1
            ;;
    esac
    if [ "$baseline_gate_operator_uid" -eq 0 ] 2>/dev/null || \
        [ "$baseline_gate_operator_gid" -eq 0 ] 2>/dev/null || \
        [ "$baseline_gate_operator_uid" != "$baseline_gate_checkout_uid" ]; then
        error 'Repository gate operator must own the checkout and use non-root IDs'
        return 1
    fi
    (
        CDPATH='' cd -- "$PROJECT_ROOT" || {
            error 'Cannot enter repository gate checkout'
            exit 1
        }
        setpriv \
            --reuid="$baseline_gate_operator_uid" \
            --regid="$baseline_gate_operator_gid" \
            --clear-groups \
            --inh-caps=-all \
            --bounding-set=-all \
            --no-new-privs \
            env -i \
            HOME=/nonexistent \
            LOGNAME="$baseline_gate_operator" \
            PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
            SHELL=/bin/ash \
            USER="$baseline_gate_operator" \
            GIT_CONFIG_NOSYSTEM=1 \
            GIT_CONFIG_GLOBAL=/dev/null \
            "$PROJECT_ROOT/check.sh"
    )
}

discover_baseline_image_name() {
    baseline_image_count=0
    baseline_discovered_image=
    for baseline_image_candidate in \
        "$PROJECT_ROOT"/ajo-digitalocean-*.qcow2.bz2; do
        if [ ! -e "$baseline_image_candidate" ] && \
            [ ! -L "$baseline_image_candidate" ]; then
            continue
        fi
        baseline_image_count=$((baseline_image_count + 1))
        baseline_discovered_image=${baseline_image_candidate##*/}
    done
    [ "$baseline_image_count" -eq 1 ] || {
        error 'Build must produce exactly one compressed DigitalOcean image'
        return 1
    }
    printf '%s\n' "$baseline_discovered_image" | LC_ALL=C grep -Eq \
        '^ajo-digitalocean-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}[.]qcow2[.]bz2$' || {
            error 'Built DigitalOcean image name is invalid'
            return 1
        }
    printf '%s\n' "$baseline_discovered_image"
}

cmd_baseline() {
    if [ "${1:-}" = verify ]; then
        [ "$#" -eq 2 ] || {
            error 'Usage: test/test.sh baseline verify <artifact-dir>'
            exit 2
        }
        if verify_published_baseline_artifact "$2" pass; then
            log "Baseline artifact verified: $2"
            return 0
        fi
        exit 1
    fi
    [ "$#" -eq 3 ] || {
        error 'Usage: test/test.sh baseline digitalocean --output <new-dir>'
        exit 2
    }
    provider=$1
    output_option=$2
    output_dir=$3
    validate_provider "$provider"
    [ "$provider" = digitalocean ] || {
        error 'Baseline currently supports only the active DigitalOcean profile'
        exit 2
    }
    [ "$output_option" = --output ] || {
        error 'Baseline requires --output followed by a new directory'
        exit 2
    }
    validate_baseline_ports || exit 1

    require_root
    check_dependencies
    require_commands \
        ash apk awk base64 basename blkid blockdev bzip2 bunzip2 busybox cat \
        chmod chroot cmp cp date dd df env grep git head id ln mkdir mkfs.ext4 mkfs.vfat \
        mktemp mount mv partx qemu-nbd rm rmdir sed setpriv sfdisk sha256sum shellcheck sleep sort stat \
        sync tar tr umount
    require_regular_executable /sbin/apk.static || exit 1
    [ -x "$PROJECT_ROOT/check.sh" ] || {
        error 'Repository gate is missing or not executable'
        exit 1
    }
    [ -x "$PROJECT_ROOT/measure.sh" ] || {
        error 'Host measurement collector is missing or not executable'
        exit 1
    }
    [ -x "$SCRIPT_DIR/guest-baseline.sh" ] || {
        error 'Guest baseline collector is missing or not executable'
        exit 1
    }
    if repository_changes=$(baseline_checkout_git "$PROJECT_ROOT" \
        status --porcelain --untracked-files=all); then
        [ -z "$repository_changes" ] || {
            error 'Baseline requires a clean repository checkout'
            exit 1
        }
    else
        error 'Cannot inspect baseline source checkout'
        exit 1
    fi
    baseline_repository_root=$(baseline_checkout_git "$PROJECT_ROOT" \
        rev-parse --show-toplevel \
        2>/dev/null) || {
            error 'Cannot resolve baseline source checkout root'
            exit 1
        }
    [ "$baseline_repository_root" = "$PROJECT_ROOT" ] || {
        error 'Baseline source path is not the repository root'
        exit 1
    }
    baseline_source_commit=$(baseline_checkout_git "$PROJECT_ROOT" \
        rev-parse --verify \
        'HEAD^{commit}' 2>/dev/null) || {
        error 'Cannot resolve baseline source commit'
        exit 1
    }
    baseline_source_tree=$(baseline_checkout_git "$PROJECT_ROOT" \
        rev-parse --verify \
        "$baseline_source_commit^{tree}" 2>/dev/null) || {
            error 'Cannot resolve baseline source tree'
            exit 1
        }
    validate_git_object_id "$baseline_source_commit" && \
        validate_git_object_id "$baseline_source_tree" && \
        [ "${#baseline_source_commit}" -eq "${#baseline_source_tree}" ] || {
            error 'Baseline source commit or tree has an invalid object identifier'
            exit 1
        }
    for baseline_existing_artifact in "$PROJECT_ROOT"/ajo-digitalocean-*; do
        { [ ! -e "$baseline_existing_artifact" ] && \
            [ ! -L "$baseline_existing_artifact" ]; } || {
            error 'Baseline requires a checkout without existing DigitalOcean artifacts'
            exit 1
        }
    done

    AJO_TEST_MEMORY=512
    AJO_TEST_CORES=1
    export AJO_TEST_MEMORY AJO_TEST_CORES
    baseline_result=pass
    baseline_failed_checks=
    baseline_failure_stage=
    baseline_source_tree_status_recorded=false
    baseline_outputs_committed=false
    baseline_output_pristine_path=
    baseline_output_pristine_identity=
    baseline_output_compressed_path=
    baseline_output_compressed_identity=
    baseline_published_pristine_identity=
    baseline_published_compressed_identity=
    baseline_published_pristine_sha256=
    baseline_published_compressed_sha256=
    baseline_output_integrity_status_recorded=false
    if ! baseline_captured_at=$(date +%s 2>/dev/null); then
        error 'Cannot capture baseline wall-clock timestamp'
        exit 1
    fi
    is_uint "$baseline_captured_at" || {
        error 'Cannot capture baseline wall-clock timestamp'
        exit 1
    }

    start_test_session
    start_baseline_artifact "$output_dir"

    append_baseline_field schema ajo.baseline.digitalocean.v2
    append_baseline_field captured_at_unix "$baseline_captured_at"
    append_baseline_field source_commit "$baseline_source_commit"
    append_baseline_field source_tree "$baseline_source_tree"
    append_baseline_field provider digitalocean
    append_baseline_field memory_mib 512
    append_baseline_field cpu_count 1
    append_baseline_field qemu_machine q35
    if [ -c /dev/kvm ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
        baseline_acceleration=kvm
    else
        baseline_acceleration=tcg
    fi
    append_baseline_field qemu_acceleration "$baseline_acceleration"

    if baseline_artifact_capture_files repository-check.log \
        repository-check.stderr run_baseline_repository_gate; then
        append_baseline_status repository_gate pass
    else
        append_baseline_status repository_gate fail
        publish_failed_baseline
        exit 1
    fi

    if start_baseline_source "$baseline_source_commit" "$baseline_source_tree"; then
        append_baseline_status source_snapshot pass
    else
        append_baseline_status source_snapshot fail
        publish_failed_baseline
        exit 1
    fi
    if baseline_artifact_capture_file builder-host.txt \
        "$PROJECT_ROOT/measure.sh" host --format text; then
        append_baseline_status builder_metrics pass
    else
        append_baseline_status builder_metrics fail
        publish_failed_baseline
        exit 1
    fi
    if ! baseline_builder_kernel=$(awk -F '=' '
        $1 == "kernel_release" { value = $2; count++ }
        END { if (count == 1 && value != "") print value; else exit 1 }
    ' "$baseline_artifact_work_dir/builder-host.txt"); then
        error 'Cannot parse builder kernel release'
        append_baseline_status builder_tools fail
        publish_failed_baseline
        exit 1
    fi
    if ! baseline_builder_alpine_status=$(awk -F '=' '
        $1 == "alpine_release_file_status" { value = $2; count++ }
        END { if (count == 1 && value != "") print value; else exit 1 }
    ' "$baseline_artifact_work_dir/builder-host.txt") ||
        [ "$baseline_builder_alpine_status" != present ]; then
        error 'Builder Alpine release marker is absent or invalid'
        append_baseline_status builder_tools fail
        publish_failed_baseline
        exit 1
    fi
    if ! baseline_builder_alpine=$(awk -F '=' '
        $1 == "alpine_release" { value = $2; count++ }
        END { if (count == 1 && value != "") print value; else exit 1 }
    ' "$baseline_artifact_work_dir/builder-host.txt"); then
        error 'Cannot parse builder Alpine release'
        append_baseline_status builder_tools fail
        publish_failed_baseline
        exit 1
    fi
    baseline_tool_raw=$test_session_dir/baseline-tool-version
    if qemu-system-x86_64 --version > "$baseline_tool_raw" 2>/dev/null; then
        baseline_qemu_version=$(sed -n '1p' "$baseline_tool_raw")
    else
        error 'Cannot capture QEMU version'
        append_baseline_status builder_tools fail
        publish_failed_baseline
        exit 1
    fi
    if apk --version > "$baseline_tool_raw" 2>/dev/null; then
        baseline_apk_version=$(sed -n '1p' "$baseline_tool_raw")
    else
        error 'Cannot capture APK version'
        append_baseline_status builder_tools fail
        publish_failed_baseline
        exit 1
    fi
    append_baseline_field builder_kernel_release "$baseline_builder_kernel"
    append_baseline_field builder_alpine_release "$baseline_builder_alpine"
    append_baseline_field builder_qemu_version "$baseline_qemu_version"
    append_baseline_field builder_apk_version "$baseline_apk_version"
    if ! baseline_artifact_write_file builder.tsv printf \
        'schema\tajo.baseline.builder.v1\nkernel_release\t%s\nalpine_release\t%s\nqemu_version\t%s\napk_version\t%s\nqemu_machine\tq35\nqemu_acceleration\t%s\n' \
        "$baseline_builder_kernel" \
        "$baseline_builder_alpine" \
        "$baseline_qemu_version" \
        "$baseline_apk_version" \
        "$baseline_acceleration" 2>/dev/null; then
        error 'Cannot write baseline builder evidence'
        append_baseline_status builder_tools fail
        publish_failed_baseline
        exit 1
    fi
    append_baseline_status builder_tools pass

    baseline_resources_before=$baseline_artifact_work_dir/build-resources-before.tsv
    baseline_resources_after=$baseline_artifact_work_dir/build-resources-after.tsv
    baseline_resources_before_source=$test_session_dir/build-resources-before.tsv
    baseline_resources_after_source=$test_session_dir/build-resources-after.tsv
    if ! capture_build_resource_snapshot "$baseline_resources_before_source" || \
        ! copy_baseline_file "$baseline_resources_before_source" \
            build-resources-before.tsv; then
        append_baseline_status build fail
        publish_failed_baseline
        exit 1
    fi
    baseline_build_started=$(monotonic_ms) || {
        error 'Cannot read monotonic build start time'
        append_baseline_status build_clock fail
        publish_failed_baseline
        exit 1
    }
    if baseline_artifact_capture_combined_file build.log \
        run_baseline_image_build; then
        baseline_build_command_status=pass
    else
        baseline_build_command_status=fail
    fi
    baseline_build_output_status=skipped
    if [ "$baseline_build_command_status" = pass ]; then
        if image_name=$(discover_baseline_image_name); then
            image_path=$PROJECT_ROOT/$image_name
            pristine_qcow2=${image_path%.bz2}
            if baseline_built_image_identity=$(baseline_artifact_file_identity \
                "$image_path") && \
                baseline_built_pristine_identity=$(baseline_artifact_file_identity \
                    "$pristine_qcow2"); then
                baseline_build_output_status=pass
            else
                error 'Built DigitalOcean outputs must be regular files'
                baseline_build_output_status=fail
            fi
        else
            baseline_build_output_status=fail
        fi
        append_baseline_status build_output_discovery \
            "$baseline_build_output_status"
    fi
    baseline_build_finished=$(monotonic_ms) || {
        error 'Cannot read monotonic build finish time'
        append_baseline_status build_clock fail
        publish_failed_baseline
        exit 1
    }
    baseline_build_duration_ms=$((baseline_build_finished - baseline_build_started))
    is_uint "$baseline_build_duration_ms" || {
        error 'Build duration is invalid'
        append_baseline_status build_clock fail
        publish_failed_baseline
        exit 1
    }
    append_baseline_field build_duration_ms "$baseline_build_duration_ms"
    baseline_build_resources_status=pass
    if ! capture_build_resource_snapshot "$baseline_resources_after_source" || \
        ! copy_baseline_file "$baseline_resources_after_source" \
            build-resources-after.tsv; then
        baseline_build_resources_status=fail
    elif ! cmp "$baseline_resources_before" "$baseline_resources_after" >/dev/null 2>&1; then
        error 'Build changed NBD, mount, or temporary resource state'
        baseline_build_resources_status=fail
    fi
    if [ "$baseline_build_command_status" = pass ] && \
        [ "$baseline_build_output_status" = pass ] && \
        [ "$baseline_build_resources_status" = pass ]; then
        append_baseline_status build pass
    else
        append_baseline_status build fail
    fi
    if [ "$baseline_result" = fail ]; then
        publish_failed_baseline
        exit 1
    fi

    if capture_artifact_metrics "$image_path" "$pristine_qcow2"; then
        if baseline_artifact_file_is_unchanged \
            "$image_path" "$baseline_built_image_identity" && \
            baseline_artifact_file_is_unchanged \
                "$pristine_qcow2" "$baseline_built_pristine_identity"; then
            append_baseline_status artifact pass
        else
            error 'Baseline build output identity changed during measurement'
            append_baseline_status artifact fail
            publish_failed_baseline
            exit 1
        fi
    else
        append_baseline_status artifact fail
        publish_failed_baseline
        exit 1
    fi
    append_baseline_field artifact_source_encoding "$baseline_source_encoding"
    append_baseline_field artifact_source_bytes "$baseline_source_bytes"
    append_baseline_field artifact_source_sha256 "$baseline_source_sha256"
    append_baseline_field artifact_qcow2_bytes "$baseline_qcow2_bytes"
    append_baseline_field artifact_qcow2_allocated_bytes "$baseline_allocated_bytes"
    append_baseline_field artifact_qcow2_virtual_bytes "$baseline_virtual_bytes"
    append_baseline_field artifact_qcow2_sha256 "$baseline_qcow2_sha256"
    if ! baseline_artifact_write_file artifact.tsv printf \
        'schema\tajo.baseline.artifact.v1\nsource_encoding\t%s\nsource_bytes\t%s\nsource_sha256\t%s\nqcow2_file_bytes\t%s\nqcow2_allocated_bytes\t%s\nqcow2_virtual_bytes\t%s\nqcow2_sha256\t%s\n' \
        "$baseline_source_encoding" \
        "$baseline_source_bytes" \
        "$baseline_source_sha256" \
        "$baseline_qcow2_bytes" \
        "$baseline_allocated_bytes" \
        "$baseline_virtual_bytes" \
        "$baseline_qcow2_sha256" 2>/dev/null; then
        error 'Cannot write baseline artifact evidence'
        append_baseline_status artifact_evidence fail
        publish_failed_baseline
        exit 1
    fi
    append_baseline_status artifact_evidence pass

    if ! allow_baseline_source_outputs "$pristine_qcow2" "$image_path"; then
        append_baseline_status source_tree fail
        baseline_source_tree_status_recorded=true
        publish_failed_baseline
        exit 1
    fi

    if publish_baseline_build_outputs "$pristine_qcow2" "$image_path" \
        "$baseline_built_pristine_identity" "$baseline_built_image_identity" \
        "$baseline_qcow2_sha256" "$baseline_source_sha256"; then
        append_baseline_status build_output_publication pass
    else
        append_baseline_status build_output_publication fail
        publish_failed_baseline
        exit 1
    fi

    if setup_metadata_network && \
        start_metadata_service "$provider" && \
        test_metadata_service "$provider"; then
        append_baseline_status metadata pass
    else
        append_baseline_status metadata fail
        publish_failed_baseline
        exit 1
    fi
    if TEST_IMAGE=$(prepare_image "$baseline_qcow2" "$provider"); then
        append_baseline_status test_image pass
    else
        append_baseline_status test_image fail
        publish_failed_baseline
        exit 1
    fi

    baseline_vm_started=$(monotonic_ms) || {
        append_baseline_status qemu_clock fail
        publish_failed_baseline
        exit 1
    }
    if ! start_vm "$TEST_IMAGE" "$provider" true; then
        append_baseline_status qemu_start fail
        publish_failed_baseline
        exit 1
    fi
    append_baseline_status qemu_start pass
    ssh_port=${AJO_TEST_SSH_PORT:-2222}
    if wait_for_ssh "$ssh_port" 120; then
        baseline_ssh_ready=$(monotonic_ms) || {
            append_baseline_status qemu_clock fail
            publish_failed_baseline
            exit 1
        }
        baseline_ssh_duration_ms=$((baseline_ssh_ready - baseline_vm_started))
        append_baseline_status ssh pass
    else
        baseline_ssh_duration_ms=not_ready
        append_baseline_status ssh fail
    fi
    append_baseline_field ssh_ready_duration_ms "$baseline_ssh_duration_ms"

    if [ "$baseline_ssh_duration_ms" = not_ready ]; then
        append_baseline_status bootstrap skipped
        append_baseline_field bootstrap_ready_duration_ms not_ready
        append_baseline_status guest_inventory skipped
        append_baseline_status podman_pull skipped
        append_baseline_status podman_start skipped
        append_baseline_status nginx_probe skipped
        publish_failed_baseline
        exit 1
    fi

    if wait_for_bootstrap "$ssh_port" 120 "$baseline_vm_started"; then
        append_baseline_status bootstrap pass
    else
        baseline_bootstrap_duration_ms=not_ready
        append_baseline_status bootstrap fail
    fi
    append_baseline_field bootstrap_ready_duration_ms "$baseline_bootstrap_duration_ms"
    append_baseline_field bootstrap_semantics first_post_ssh_observation_of_marker

    baseline_guest_quiescence_seconds=5
    if wait_for_guest_quiescence && capture_guest_inventory "$ssh_port"; then
        append_baseline_status guest_inventory pass
        append_baseline_field guest_measurement_point idle_pre_workload_after_quiescence
        append_baseline_field guest_quiescence_seconds "$baseline_guest_quiescence_seconds"
        append_baseline_field guest_memory_total_kib "$baseline_guest_memory_total_kib"
        append_baseline_field filesystem_total_kib "$baseline_filesystem_total_kib"
        append_baseline_field filesystem_used_kib "$baseline_filesystem_used_kib"
        append_baseline_field filesystem_available_kib "$baseline_filesystem_available_kib"
        append_baseline_field filesystem_reserved_kib "$baseline_filesystem_reserved_kib"
        append_baseline_field package_count "$baseline_package_count"
        append_baseline_field package_installed_bytes "$baseline_package_installed_bytes"
        append_baseline_field process_sampled_count "$baseline_process_sampled"
        append_baseline_field process_skipped_count "$baseline_process_skipped"
        append_baseline_field process_rss_sum_kib "$baseline_process_rss_sum_kib"
        append_baseline_field process_excluded_count "$baseline_process_excluded_count"
        append_baseline_field process_excluded_rss_sum_kib "$baseline_process_excluded_rss_sum_kib"
        append_baseline_field openrc_runlevel_link_count "$baseline_openrc_runlevel_link_count"
        append_baseline_field openrc_enabled_service_count "$baseline_openrc_enabled_service_count"
        append_baseline_field openrc_started_service_count "$baseline_openrc_started_service_count"
    else
        append_baseline_status guest_inventory fail
        append_baseline_field guest_measurement_point unavailable
        append_baseline_field guest_quiescence_seconds "$baseline_guest_quiescence_seconds"
        append_baseline_field guest_memory_total_kib unavailable
        append_baseline_field filesystem_total_kib unavailable
        append_baseline_field filesystem_used_kib unavailable
        append_baseline_field filesystem_available_kib unavailable
        append_baseline_field filesystem_reserved_kib unavailable
        append_baseline_field package_count unavailable
        append_baseline_field package_installed_bytes unavailable
        append_baseline_field process_sampled_count unavailable
        append_baseline_field process_skipped_count unavailable
        append_baseline_field process_rss_sum_kib unavailable
        append_baseline_field process_excluded_count unavailable
        append_baseline_field process_excluded_rss_sum_kib unavailable
        append_baseline_field openrc_runlevel_link_count unavailable
        append_baseline_field openrc_enabled_service_count unavailable
        append_baseline_field openrc_started_service_count unavailable
    fi

    if ! capture_podman_baseline "$ssh_port"; then
        baseline_podman_pull_timeout_seconds=${baseline_podman_pull_timeout_seconds:-600}
        baseline_podman_start_timeout_seconds=${baseline_podman_start_timeout_seconds:-120}
        baseline_podman_pull_status=fail
        baseline_podman_start_status=fail
        baseline_podman_pull_duration_ms=unavailable
        baseline_podman_start_duration_ms=unavailable
        baseline_container_reference=unavailable
        baseline_container_digest=unavailable
        baseline_resolved_container_digest=unavailable
    fi
    append_baseline_field podman_pull_timeout_seconds "$baseline_podman_pull_timeout_seconds"
    append_baseline_status podman_pull "$baseline_podman_pull_status"
    append_baseline_field podman_pull_duration_ms "$baseline_podman_pull_duration_ms"
    append_baseline_field podman_start_timeout_seconds "$baseline_podman_start_timeout_seconds"
    append_baseline_status podman_start "$baseline_podman_start_status"
    append_baseline_field podman_start_duration_ms "$baseline_podman_start_duration_ms"
    append_baseline_field container_reference "$baseline_container_reference"
    append_baseline_field container_digest "$baseline_container_digest"
    append_baseline_field container_resolved_digest "$baseline_resolved_container_digest"

    if ! capture_nginx_baseline "$ssh_port"; then
        baseline_nginx_active=unknown
        baseline_nginx_probe_status=fail
        baseline_nginx_requests=100
        baseline_nginx_total_ms=not_measured
        baseline_nginx_mean_us=not_measured
        baseline_nginx_requests_per_second=not_measured
    fi
    append_baseline_field nginx_active "$baseline_nginx_active"
    append_baseline_status nginx_probe "$baseline_nginx_probe_status"
    append_baseline_field nginx_requests "$baseline_nginx_requests"
    append_baseline_field nginx_timeout_seconds "$baseline_nginx_timeout_seconds"
    append_baseline_field nginx_total_ms "$baseline_nginx_total_ms"
    append_baseline_field nginx_mean_us "$baseline_nginx_mean_us"
    append_baseline_field nginx_requests_per_second "$baseline_nginx_requests_per_second"
    if ! baseline_artifact_write_file nginx.tsv printf \
        'schema\tajo.baseline.nginx.v1\nmeasurement_point\tpost_workload\nclient\tbusybox-wget\nprotocol\thttp/1.1\nconcurrency\t1\ntimeout_seconds\t%s\nactive\t%s\nprobe_status\t%s\nrequests\t%s\ntotal_ms\t%s\nmean_us\t%s\nrequests_per_second\t%s\n' \
        "$baseline_nginx_timeout_seconds" \
        "$baseline_nginx_active" \
        "$baseline_nginx_probe_status" \
        "$baseline_nginx_requests" \
        "$baseline_nginx_total_ms" \
        "$baseline_nginx_mean_us" \
        "$baseline_nginx_requests_per_second" 2>/dev/null; then
        error 'Cannot write baseline nginx evidence'
        append_baseline_status nginx_evidence fail
    else
        append_baseline_status nginx_evidence pass
    fi

    if [ "$baseline_result" = pass ]; then
        if validate_baseline_measurement_evidence; then
            append_baseline_status evidence_validation pass
        else
            append_baseline_status evidence_validation fail
        fi
    else
        append_baseline_status evidence_validation skipped
    fi

    append_baseline_field budget_profile ajo.baseline.digitalocean.phase2.v1 || return 1
    if [ "$baseline_result" = pass ]; then
        if baseline_evaluate_budgets; then
            append_baseline_status budget "$baseline_budget_result" || return 1
            if awk -F '\t' '
                $2 == "monitor" && $6 == "fail" { found = 1 }
                END { exit !found }
            ' "$baseline_artifact_work_dir/budgets.tsv"; then
                warning 'Baseline monitor thresholds were exceeded; inspect budgets.tsv'
            fi
        else
            append_baseline_status budget fail || return 1
        fi
    else
        append_baseline_status budget skipped || return 1
    fi

    publish_failed_baseline || return 1
    [ "$baseline_result" = pass ]
}
