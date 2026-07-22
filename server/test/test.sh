#!/bin/sh
#
# Unified test environment script for ajo images
# Test images with simulated metadata services for cloud providers
#
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
test_session_dir=
test_ssh_private_key_file=

# The module path is resolved from this checkout at runtime.
# shellcheck disable=SC1090,SC1091
. "$SCRIPT_DIR/session.sh"
# shellcheck disable=SC1090,SC1091
. "$SCRIPT_DIR/baseline.sh"
# shellcheck disable=SC1090,SC1091
. "$SCRIPT_DIR/baseline-run.sh"
# shellcheck disable=SC1090,SC1091
. "$SCRIPT_DIR/readiness.sh"

QEMU_PID=
PHP_PID=
METADATA_ALIAS_CREATED=false
# Consumed by baseline lifecycle helpers in the sourced runner module.
# shellcheck disable=SC2034
BASELINE_BUILD_RECEIPT=
# shellcheck disable=SC2034
BASELINE_BUILD_RECEIPT_CREATED=false
# shellcheck disable=SC2034
BASELINE_BUILD_RECEIPT_ID=
pending_test_signal_status=
final_test_cleanup_status=0
test_cleanup_active=false
test_lifecycle_critical=false

prefix_stream() {
    local prefix=$1
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        printf '%s%s\n' "$prefix" "$line"
    done
}

log() {
    printf '%s\n' "$@" | prefix_stream '[ajo] '
}

warning() {
    printf '%s\n' "$@" | prefix_stream '[ajo] [warning] ' >&2
}

error() {
    printf '%s\n' "$@" | prefix_stream '[ajo] [error] ' >&2
}

usage_text() {
    cat <<EOF
Usage: $0 <subcommand> [options]

Unified test environment script for ajo cloud images.

Subcommands:
  check                            Check requirements without changing the host
  start <provider>                 Run an owned metadata service until interrupted
  test <provider> [image] [--interactive]  Test an image in one owned session
  baseline digitalocean --output <new-dir>  Build, capture, and enforce the 512 MiB baseline
  status                           Show current test environment status

Providers:
  digitalocean    Test DigitalOcean image (BIOS boot)
  aws             Test AWS image (UEFI boot)
  azure           Test Azure image (UEFI boot)
  gcp             Test GCP image (UEFI boot)

Test Modes:
  Automated (default): Owns metadata + VM, runs checks, then cleans the session
  Interactive (--interactive): Owns metadata + VM until the serial console exits

Environment Variables (for test subcommand):
  AJO_TEST_MEMORY    Memory for VM in MB (default: 1024)
  AJO_TEST_CORES     CPU cores for VM (default: 2)
  AJO_TEST_SSH_PORT  SSH port to forward (default: 2222)
  AJO_TEST_HTTP_PORT HTTP port to forward (default: 8080)

Examples:
  # Check requirements
  ./test.sh check

  # Run only the DigitalOcean metadata mock until Ctrl+C
  doas ./test.sh start digitalocean

  # Test latest DigitalOcean image (automated verification)
  doas ./test.sh test digitalocean

  # Test in interactive mode (serial console)
  doas ./test.sh test digitalocean --interactive

  # Test specific image file
  doas ./test.sh test aws ../ajo-aws-*.raw

  # Capture a versioned local DigitalOcean baseline artifact
  doas ./test.sh baseline digitalocean --output ../baseline-evidence

  # Show status
  ./test.sh status

EOF
}

usage() {
    local usage_status=$1
    if [ "$usage_status" -eq 0 ]; then
        usage_text | prefix_stream '[ajo] '
    else
        usage_text | prefix_stream '[ajo] [error] ' >&2
    fi
    exit "$usage_status"
}

check_command() {
    local cmd=$1
    local pkg=${2:-$1}
    local missing_level=${3:-error}
    if command -v "$cmd" >/dev/null 2>&1; then
        log "$cmd installed"
        return 0
    fi

    if [ "$missing_level" = warning ]; then
        warning "$cmd not found (package: $pkg)"
    else
        error "$cmd not found (package: $pkg)"
    fi
    return 1
}

find_ovmf() {
    for path in /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/ovmf/OVMF_CODE.fd /usr/share/ovmf/OVMF.fd; do
        if [ -f "$path" ]; then
            printf '%s\n' "$path"
            return 0
        fi
    done
    return 1
}

validate_provider() {
    case "$1" in
        digitalocean|aws|azure|gcp)
            return 0
            ;;
        *)
            error 'Invalid provider; expected digitalocean, aws, azure, or gcp'
            exit 2
            ;;
    esac
}

cmd_check() {
    [ "$#" -eq 0 ] || {
        error 'check does not accept arguments'
        exit 2
    }

    log 'Local testing environment check (Alpine Linux)'

    # Alpine packages
    qemu_system_pkg="qemu-system-x86_64"
    qemu_img_pkg="qemu-img"
    php_pkg="php"
    ovmf_pkg="ovmf"
    ssh_pkg="openssh-client-default"
    ssh_keygen_pkg="openssh-keygen"

    # Check required commands
    log 'Checking required commands'
    missing_packages=""
    check_status=0

    check_command qemu-system-x86_64 "$qemu_system_pkg" || {
        missing_packages="$missing_packages $qemu_system_pkg"
        check_status=1
    }
    check_command qemu-img "$qemu_img_pkg" || {
        missing_packages="$missing_packages $qemu_img_pkg"
        check_status=1
    }
    check_command php "$php_pkg" || {
        missing_packages="$missing_packages $php_pkg"
        check_status=1
    }
    check_command ssh "$ssh_pkg" || {
        missing_packages="$missing_packages $ssh_pkg"
        check_status=1
    }
    check_command ssh-keygen "$ssh_keygen_pkg" || {
        missing_packages="$missing_packages $ssh_keygen_pkg"
        check_status=1
    }

    # Check KVM
    log 'Checking KVM support'
    if [ -c /dev/kvm ]; then
        log '/dev/kvm available'
        if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
            log 'KVM accessible'
        else
            warning 'KVM exists but is not accessible; use root or the kvm group'
        fi
    else
        warning '/dev/kvm not found; QEMU will use software emulation'
    fi

    # Check OVMF firmware
    log 'Checking OVMF firmware for UEFI boot'
    if ovmf_path=$(find_ovmf); then
        log "OVMF firmware found: $ovmf_path"
    else
        warning "OVMF firmware not found; UEFI boot is unavailable (package: $ovmf_pkg)"
    fi

    # Check for built images
    log 'Checking for built images'
    images_found=false
    for provider in digitalocean aws azure gcp; do
        count=0
        for image in "$PROJECT_ROOT"/ajo-"$provider"-*; do
            [ -f "$image" ] || continue
            count=$((count + 1))
        done
        [ "$count" -gt 0 ] && log "Found $count ${provider} image(s)"
        [ "$count" -gt 0 ] && images_found=true
    done

    [ "$images_found" = false ] && {
        warning 'No images found; build one with: doas ./build.sh digitalocean'
    }

    missing_count=$(printf '%s\n' "$missing_packages" | wc -w)
    if [ "$missing_count" -gt 0 ]; then
        error "Missing packages:$missing_packages"
        error 'Install the listed Alpine packages in the dedicated builder'
    else
        log 'All required commands are installed'
    fi

    # Show test environment status
    cmd_status
    return "$check_status"
}

require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        error 'This command requires root'
        exit 1
    fi
}

capture_metadata_network_state() {
    run_test_signal_isolated_command ip addr show lo 2>/dev/null
}

metadata_network_state_has_alias() {
    local metadata_state=$1
    local metadata_ip=$2
    local metadata_field
    local metadata_previous=
    local metadata_found=false
    local metadata_glob_was_disabled=false

    case $- in
        *f*) metadata_glob_was_disabled=true ;;
        *) set -f ;;
    esac
    # Deliberate field splitting parses ip(8) whitespace-delimited tokens.
    # Globbing is disabled so untrusted interface names remain inert data.
    # shellcheck disable=SC2086
    set -- $metadata_state
    for metadata_field do
        if [ "$metadata_previous" = inet ] && \
            [ "$metadata_field" = "$metadata_ip/32" ]; then
            metadata_found=true
            break
        fi
        metadata_previous=$metadata_field
    done
    [ "$metadata_glob_was_disabled" = true ] || set +f
    [ "$metadata_found" = true ]
}

remove_metadata_network() {
    local metadata_ip=169.254.169.254
    local metadata_delete_status
    local metadata_state

    [ "$METADATA_ALIAS_CREATED" = true ] || return 0
    if run_test_signal_isolated_command \
        ip addr del "$metadata_ip/32" dev lo >/dev/null 2>&1; then
        metadata_delete_status=0
    else
        metadata_delete_status=$?
    fi
    if ! metadata_state=$(capture_metadata_network_state); then
        error 'Cannot reconcile owned metadata address after removal'
        return 1
    fi
    if ! metadata_network_state_has_alias "$metadata_state" "$metadata_ip"; then
        METADATA_ALIAS_CREATED=false
        return 0
    fi
    if [ "$metadata_delete_status" -ne 0 ]; then
        error 'Cannot remove owned metadata address from loopback'
    else
        error 'Owned metadata address remained after removal'
    fi
    return 1
}

exit_on_final_test_cleanup_signal() {
    if [ "$final_test_cleanup_status" -ne 0 ]; then
        exit "$final_test_cleanup_status"
    fi
    if [ -n "$pending_test_signal_status" ]; then
        exit "$pending_test_signal_status"
    fi
    exit "$1"
}

install_final_test_cleanup_signal_traps() {
    trap 'exit_on_final_test_cleanup_signal 129' HUP
    trap 'exit_on_final_test_cleanup_signal 130' INT
    trap 'exit_on_final_test_cleanup_signal 143' TERM
}

cleanup_test_worker() {
    trap '' HUP INT TERM
    cleanup_failed=false
    set +e

    remove_metadata_network || cleanup_failed=true

    abandon_baseline_artifact || cleanup_failed=true

    remove_baseline_build_receipt || cleanup_failed=true

    cleanup_baseline_build_outputs || cleanup_failed=true

    cleanup_baseline_source || cleanup_failed=true

    remove_test_session || cleanup_failed=true
    [ "$cleanup_failed" = false ]
}

wait_for_test_cleanup_worker() {
    wait_for_test_child_completion "$1"
}

cleanup_test_run() {
    test_status=$? test_cleanup_active=true
    trap - EXIT
    set +e
    cleanup_process_failed=false
    test_process_stop_result=fail
    stop_test_session_process "$QEMU_PID"
    [ "$test_process_stop_result" = pass ] || cleanup_process_failed=true
    QEMU_PID=
    test_process_stop_result=fail
    stop_test_session_process "$PHP_PID"
    [ "$test_process_stop_result" = pass ] || cleanup_process_failed=true
    PHP_PID=
    cleanup_test_worker &
    cleanup_worker_pid=$!
    if wait_for_test_cleanup_worker "$cleanup_worker_pid"; then
        cleanup_worker_status=0
    else
        cleanup_worker_status=$?
    fi
    if [ "$cleanup_process_failed" = true ] || \
        [ "$cleanup_worker_status" -ne 0 ]; then
        error 'Failed to clean up owned test resources'
        [ "$test_status" -ne 0 ] || test_status=1
    fi
    final_test_cleanup_status=$test_status
    install_final_test_cleanup_signal_traps
    if [ "$final_test_cleanup_status" -eq 0 ] && \
        [ -n "$pending_test_signal_status" ]; then
        final_test_cleanup_status=$pending_test_signal_status
    fi
    # Read by the installed signal traps in the sourced session module.
    # shellcheck disable=SC2034
    test_cleanup_active=false
    exit "$final_test_cleanup_status"
}

setup_metadata_network() {
    local metadata_ip=169.254.169.254
    local metadata_state
    local metadata_add_status
    local metadata_inspection_status

    if ! metadata_state=$(capture_metadata_network_state); then
        error 'Cannot inspect metadata address on loopback'
        return 1
    fi
    if metadata_network_state_has_alias "$metadata_state" "$metadata_ip"; then
        METADATA_ALIAS_CREATED=false
        return 0
    fi

    # The dedicated harness owns this exact alias lifecycle; another root
    # writer changing it between observations is outside the local test model.
    # Read by the installed signal traps in the sourced session module.
    # shellcheck disable=SC2034
    test_lifecycle_critical=true
    if run_test_signal_isolated_command \
        ip addr add "$metadata_ip/32" dev lo >/dev/null 2>&1; then
        metadata_add_status=0
    else
        metadata_add_status=$?
    fi
    if metadata_state=$(capture_metadata_network_state); then
        metadata_inspection_status=0
    else
        metadata_inspection_status=$?
    fi

    if [ "$metadata_add_status" -eq 0 ] || \
        [ "$metadata_inspection_status" -ne 0 ]; then
        METADATA_ALIAS_CREATED=true
    elif metadata_network_state_has_alias "$metadata_state" "$metadata_ip"; then
        METADATA_ALIAS_CREATED=true
    else
        METADATA_ALIAS_CREATED=false
    fi

    if [ "$metadata_add_status" -ne 0 ]; then
        error 'Cannot add metadata address to loopback'
        finish_test_lifecycle_critical 1 || return 1
        return 1
    fi
    if [ "$metadata_inspection_status" -ne 0 ]; then
        error 'Cannot reconcile metadata address on loopback'
        finish_test_lifecycle_critical 1 || return 1
        return 1
    fi
    if ! metadata_network_state_has_alias "$metadata_state" "$metadata_ip"; then
        error 'Metadata address was not present after creation'
        finish_test_lifecycle_critical 1 || return 1
        return 1
    fi
    finish_test_lifecycle_critical 0
}

start_metadata_service() {
    provider=$1
    metadata_ip=169.254.169.254
    metadata_dir=$SCRIPT_DIR/metadata/$provider
    metadata_log=$test_session_dir/metadata.log

    [ -d "$metadata_dir" ] || {
        error "Metadata service directory not found: $metadata_dir"
        return 1
    }

    begin_test_process_launch
    php -S "$metadata_ip:80" -t "$metadata_dir" > "$metadata_log" 2>&1 &
    PHP_PID=$!
    if ! finish_test_process_launch "$PHP_PID"; then
        error 'Cannot capture metadata service process ownership'
        return 1
    fi
    sleep 1
    if ! kill -0 "$PHP_PID" 2>/dev/null; then
        wait "$PHP_PID" 2>/dev/null || true
        PHP_PID=
        error 'Metadata service failed to start'
        return 1
    fi
}

cmd_start() {
    [ "$#" -eq 1 ] || {
        error 'Usage: test/test.sh start <provider>'
        exit 2
    }
    provider=$1
    validate_provider "$provider"
    require_root
    check_metadata_dependencies

    start_test_session
    setup_metadata_network
    start_metadata_service "$provider"
    log "Metadata service is running for $provider; press Ctrl+C to stop"
    if wait "$PHP_PID"; then
        metadata_status=0
    else
        metadata_status=$?
        error "Metadata service exited with status $metadata_status"
    fi
    PHP_PID=
    return "$metadata_status"
}

cmd_test() {
    [ "$#" -ge 1 ] || {
        error 'Usage: test/test.sh test <provider> [image] [--interactive]'
        exit 2
    }
    provider=$1
    shift
    validate_provider "$provider"

    # Parse remaining arguments
    image_path=""
    interactive=false

    for arg in "$@"; do
        case $arg in
            --interactive)
                [ "$interactive" = false ] || {
                    error 'Interactive mode may be selected only once'
                    exit 2
                }
                interactive=true
                ;;
            --*)
                error 'Unknown test option'
                exit 2
                ;;
            *)
                [ -z "$image_path" ] || {
                    error 'Only one image path may be provided'
                    exit 2
                }
                image_path=$arg
                ;;
        esac
    done

    require_root
    check_dependencies

    # Find or use provided image
    if [ -z "$image_path" ]; then
        image_path=$(find_image "$provider")
    elif [ ! -f "$image_path" ]; then
        error "Image file not found: $image_path"
        exit 1
    fi

    log "Testing image: $image_path"

    start_test_session
    setup_metadata_network
    start_metadata_service "$provider"
    test_metadata_service "$provider"

    # If --interactive flag is passed, run in interactive mode
    if [ "$interactive" = true ]; then
        log 'Running in interactive mode'

        # Prepare test image
        log 'Preparing test image'
        TEST_IMAGE=$(prepare_image "$image_path" "$provider")

        # Start VM in foreground (interactive)
        start_vm "$TEST_IMAGE" "$provider" "false"
    else
        # Automated testing mode
        log 'Running automated tests'

        # Prepare test image
        log 'Preparing test image'
        TEST_IMAGE=$(prepare_image "$image_path" "$provider")

        # Start VM in background
        start_vm "$TEST_IMAGE" "$provider" "true"

        # Wait for SSH
        ssh_port="${AJO_TEST_SSH_PORT:-2222}"
        if ! wait_for_ssh "$ssh_port" 120; then
            error "SSH timeout; VM log: $test_session_dir/qemu.log"
            exit 1
        fi

        # Run verification tests
        if verify_vm_configuration "$provider"; then
            log 'Test successful'
            TEST_RESULT=0
        else
            error "Test failed; VM log: $test_session_dir/qemu.log"
            TEST_RESULT=1
        fi

        exit $TEST_RESULT
    fi
}

cmd_status() {
    [ "$#" -eq 0 ] || {
        error 'status does not accept arguments'
        exit 2
    }
    log 'Test environment status'

    # Check dependencies
    log 'Dependencies'
    check_command qemu-system-x86_64 qemu-system-x86_64 warning || true
    check_command qemu-img qemu-img warning || true
    check_command php php warning || true

    # Check OVMF
    if ovmf_path=$(find_ovmf); then
        log "OVMF firmware: $ovmf_path"
    else
        warning 'OVMF firmware not found'
    fi

    # Check IP alias
    log 'IP alias'
    if ! command -v ip >/dev/null 2>&1; then
        warning 'ip not found; cannot inspect the metadata alias'
    elif ip addr show lo 2>/dev/null | grep -q 169.254.169.254; then
        log '169.254.169.254 configured on loopback'
    else
        warning "169.254.169.254 not configured; run: doas $0 start <provider>"
    fi

    # Check PHP service
    log 'Metadata service'
    if ! command -v pgrep >/dev/null 2>&1; then
        warning 'pgrep not found; cannot inspect the metadata service'
    elif php_pids=$(pgrep -f 'php -S 169.254.169.254'); then
        log "PHP metadata service running (PID: $php_pids)"
    else
        warning "PHP metadata service not running; run: doas $0 start <provider>"
    fi

    # Check for running VMs
    log 'Running VMs'
    if ! command -v pgrep >/dev/null 2>&1; then
        warning 'pgrep not found; cannot inspect running VMs'
    elif qemu_pids=$(pgrep -f 'qemu-system.*test-'); then
        qemu_pids=$(printf '%s\n' "$qemu_pids" | tr '\n' ' ')
        warning "QEMU VMs currently running (PIDs: $qemu_pids)"
    else
        log 'No QEMU VMs running'
    fi

    # Check for temp images
    log 'Temporary images'
    temp_images_found=false
    for temp_image in "$SCRIPT_DIR"/*.img; do
        [ -f "$temp_image" ] || continue
        temp_images_found=true
        warning "Test image found: $temp_image"
    done
    [ "$temp_images_found" = true ] || log 'No temporary test images'
}

# Helper functions for test subcommand

require_commands() {
    missing=""
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || missing="$missing $cmd"
    done

    if [ -n "$missing" ]; then
        error "Missing required dependencies:$missing"
        error "Run '$0 check' for the Alpine package names"
        exit 1
    fi
}

check_metadata_dependencies() {
    require_commands ip php ssh-keygen
}

check_dependencies() {
    require_commands ip php qemu-img qemu-system-x86_64 ssh ssh-keygen wget
}

find_image() {
    provider="$1"

    # Map provider to expected file extension
    case "$provider" in
        digitalocean) ext="qcow2.bz2" ;;
        aws) ext="raw" ;;
        azure) ext="vhd" ;;
        gcp) ext="tar.gz" ;;
        *) ext="*" ;;
    esac

    # Find most recent image for provider
    image=
    for candidate in "$PROJECT_ROOT"/ajo-"$provider"-*."$ext"; do
        [ -f "$candidate" ] || continue
        if [ -z "$image" ] || [ "$candidate" -nt "$image" ]; then
            image=$candidate
        fi
    done

    if [ -z "$image" ]; then
        error "No image found for provider: $provider"
        error "Pattern searched: $PROJECT_ROOT/ajo-${provider}-*.${ext}"
        error "Build an image first: doas ./build.sh $provider"
        exit 1
    fi

    printf '%s\n' "$image"
}

prepare_image() {
    local image="$1"
    local provider="$2"
    local test_image="$test_session_dir/test-${provider}.img"
    local temp_qcow2=
    local prepare_status=0

    if [ -e "$test_image" ] || [ -L "$test_image" ]; then
        error 'Prepared test image path already exists'
        return 1
    fi

    # Convert to raw format for testing
    case "$image" in
        *.qcow2|*.qcow2.bz2)
            case $image in
                *.bz2)
                    temp_qcow2="$test_session_dir/temp-${provider}.qcow2"
                    if [ -e "$temp_qcow2" ] || [ -L "$temp_qcow2" ]; then
                        error 'Temporary qcow2 path already exists'
                        return 1
                    fi
                    if ! bunzip2 -kc "$image" > "$temp_qcow2" 2>/dev/null; then
                        error 'Cannot decompress test image'
                        prepare_status=1
                    elif ! qemu-img convert -f qcow2 -O raw \
                        "$temp_qcow2" "$test_image" >/dev/null 2>&1; then
                        error 'Cannot convert qcow2 test image to raw'
                        prepare_status=1
                    fi
                    if [ -e "$temp_qcow2" ] || [ -L "$temp_qcow2" ]; then
                        if ! rm -f -- "$temp_qcow2" 2>/dev/null; then
                            error 'Cannot remove temporary qcow2 test image'
                            prepare_status=1
                        fi
                    fi
                    ;;
                *)
                    if ! qemu-img convert -f qcow2 -O raw \
                        "$image" "$test_image" >/dev/null 2>&1; then
                        error 'Cannot convert qcow2 test image to raw'
                        prepare_status=1
                    fi
                    ;;
            esac
            ;;
        *.raw.tar.gz)
            if ! tar -xzOf "$image" > "$test_image" 2>/dev/null; then
                error 'Cannot extract raw test image'
                prepare_status=1
            fi
            ;;
        *.vhd)
            if ! qemu-img convert -f vpc -O raw \
                "$image" "$test_image" >/dev/null 2>&1; then
                error 'Cannot convert VHD test image to raw'
                prepare_status=1
            fi
            ;;
        *.raw)
            if ! cp -- "$image" "$test_image" 2>/dev/null; then
                error 'Cannot copy raw test image'
                prepare_status=1
            fi
            ;;
        *)
            error "Unsupported image format: $image"
            prepare_status=1
            ;;
    esac

    if [ "$prepare_status" -eq 0 ] && \
        { [ ! -f "$test_image" ] || [ -L "$test_image" ]; }; then
        error 'Prepared raw test image is not a regular file'
        prepare_status=1
    fi
    if [ "$prepare_status" -ne 0 ]; then
        if [ -e "$test_image" ] || [ -L "$test_image" ]; then
            if ! rm -f -- "$test_image" 2>/dev/null; then
                error 'Cannot remove partial raw test image'
            fi
        fi
        return 1
    fi

    printf '%s\n' "$test_image"
}

test_metadata_service() {
    provider="$1"

    log 'Testing metadata service on 169.254.169.254'

    case "$provider" in
        digitalocean)
            metadata_hostname=$(wget -qO- "http://169.254.169.254/metadata/v1/hostname") || {
                error 'Metadata service did not return DigitalOcean metadata'
                return 1
            }
            [ "$metadata_hostname" = ajo-test ] || {
                error 'Metadata service returned an invalid DigitalOcean hostname'
                return 1
            }
            metadata_public_key=$(wget -qO- "http://169.254.169.254/metadata/v1/public-keys") || {
                error 'Metadata service did not return a DigitalOcean SSH key'
                return 1
            }
            [ "$metadata_public_key" = "$AJO_TEST_SSH_PUBLIC_KEY" ] || {
                error 'Metadata service returned an unexpected DigitalOcean SSH key'
                return 1
            }
            ;;
        aws)
            wget -qO /dev/null "http://169.254.169.254/latest/meta-data/hostname" || {
                error 'Metadata service did not return AWS metadata'
                return 1
            }
            ;;
        azure)
            wget -qO /dev/null --header="Metadata: true" "http://169.254.169.254/metadata/instance?api-version=2021-02-01" || {
                error 'Metadata service did not return Azure metadata'
                return 1
            }
            ;;
        gcp)
            wget -qO /dev/null --header="Metadata-Flavor: Google" "http://169.254.169.254/computeMetadata/v1/instance/hostname" || {
                error 'Metadata service did not return GCP metadata'
                return 1
            }
            ;;
    esac
    log "Metadata service responded for $provider"
}

run_ssh_command() {
    ssh_port="${1:-2222}"
    command="$2"
    ssh_command_timeout=${3:-120}

    case $ssh_port in
        ''|0|*[!0-9]*) return 1 ;;
    esac
    [ "$ssh_port" -le 65535 ] 2>/dev/null || return 1
    case $ssh_command_timeout in
        ''|0|*[!0-9]*) return 1 ;;
    esac
    [ "$ssh_command_timeout" -le 3600 ] 2>/dev/null || return 1

    busybox timeout -s KILL "$ssh_command_timeout" \
        ssh -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o ConnectTimeout=5 \
        -o ServerAliveInterval=5 \
        -o ServerAliveCountMax=3 \
        -o LogLevel=ERROR \
        -i "$test_ssh_private_key_file" \
        -p "$ssh_port" \
        ajo@127.0.0.1 \
        "$command" 2>/dev/null
}

verify_vm_configuration() {
    provider="$1"
    ssh_port="${AJO_TEST_SSH_PORT:-2222}"

    log 'Running automated verification tests'

    test_passed=0
    test_failed=0

    # Test 1: Check hostname
    log 'Test 1: checking hostname configuration'
    expected_hostname="ajo-test"
    actual_hostname=$(run_ssh_command "$ssh_port" "hostname")
    if [ "$actual_hostname" = "$expected_hostname" ]; then
        log "Hostname is correct: $actual_hostname"
        test_passed=$((test_passed + 1))
    else
        error "Hostname mismatch; expected: $expected_hostname, got: $actual_hostname"
        test_failed=$((test_failed + 1))
    fi
    # Test 2: Check SSH key installation
    log 'Test 2: checking SSH key installation'
    ssh_key_count=$(run_ssh_command "$ssh_port" "wc -l < ~/.ssh/authorized_keys")
    if [ "$ssh_key_count" -gt 0 ] 2>/dev/null; then
        log "SSH keys installed ($ssh_key_count key(s))"
        test_passed=$((test_passed + 1))
    else
        error 'No SSH keys found'
        test_failed=$((test_failed + 1))
    fi
    # Test 3: Check ajo user and doas
    log 'Test 3: checking ajo user and doas configuration'
    user_info=$(run_ssh_command "$ssh_port" "id -un")
    if [ "$user_info" = "ajo" ]; then
        log 'Running as ajo user'
        test_passed=$((test_passed + 1))
    else
        error "Not running as ajo user: $user_info"
        test_failed=$((test_failed + 1))
    fi

    doas_test=$(run_ssh_command "$ssh_port" "doas whoami")
    if [ "$doas_test" = "root" ]; then
        log 'doas is configured correctly'
        test_passed=$((test_passed + 1))
    else
        error 'doas not working properly'
        test_failed=$((test_failed + 1))
    fi
    # Test 4: Check podman
    log 'Test 4: checking podman installation'
    if run_ssh_command "$ssh_port" "command -v podman" >/dev/null; then
        log 'podman is installed'
        podman_version=$(run_ssh_command "$ssh_port" "podman --version")
        log "podman version: $podman_version"
        test_passed=$((test_passed + 1))
    else
        error 'podman not found'
        test_failed=$((test_failed + 1))
    fi

    # Test podman functionality
    log 'Testing podman functionality'
    if run_ssh_command "$ssh_port" "podman run --rm alpine:latest echo 'podman works'" | grep -q "podman works"; then
        log 'podman can run containers'
        test_passed=$((test_passed + 1))
    else
        error 'podman cannot run the verification container'
        test_failed=$((test_failed + 1))
    fi

    # Test 5: Check nginx
    log 'Test 5: checking nginx installation and service'
    if run_ssh_command "$ssh_port" "command -v nginx" >/dev/null; then
        log 'nginx is installed'
        test_passed=$((test_passed + 1))
    else
        error 'nginx not found'
        test_failed=$((test_failed + 1))
    fi

    nginx_status=$(run_ssh_command "$ssh_port" "doas rc-service nginx status")
    if printf '%s\n' "$nginx_status" | grep -q "started"; then
        log 'nginx service is running'
        test_passed=$((test_passed + 1))
    else
        error 'nginx service not running'
        test_failed=$((test_failed + 1))
    fi
    # Test 6: Check HTTP response
    log 'Test 6: checking HTTP response'
    http_port="${AJO_TEST_HTTP_PORT:-8080}"
    if wait_for_http "$http_port" 15 && \
        http_response=$(fetch_http_body "$http_port" 15); then
        if printf '%s\n' "$http_response" | grep -q "ajo deployment server"; then
            log 'nginx is serving the expected default page'
            test_passed=$((test_passed + 1))
        else
            error 'nginx responded with unexpected content'
            test_failed=$((test_failed + 1))
        fi
    else
        error "nginx is not responding on port $http_port"
        test_failed=$((test_failed + 1))
    fi
    # Test 7: Check bootstrap marker
    log 'Test 7: checking ajo bootstrap completion'
    if run_ssh_command "$ssh_port" "test -f /var/lib/ajo/.bootstrapped && echo 'yes'" | grep -q "yes"; then
        log 'ajo bootstrap completed successfully'
        test_passed=$((test_passed + 1))
    else
        error 'ajo bootstrap marker not found'
        test_failed=$((test_failed + 1))
    fi
    # Test 8: Check disk expansion
    log 'Test 8: checking root partition expansion'
    disk_size=$(run_ssh_command "$ssh_port" "df -h / | tail -1 | awk '{print \$2}'")
    if [ -n "$disk_size" ]; then
        log "Root partition size: $disk_size"
        test_passed=$((test_passed + 1))
    else
        error 'Could not determine disk size'
        test_failed=$((test_failed + 1))
    fi
    # Summary
    log 'Test summary'
    total_tests=$((test_passed + test_failed))
    log "Passed: $test_passed / $total_tests"
    log "Failed: $test_failed / $total_tests"

    if [ "$test_failed" -eq 0 ]; then
        log 'All tests passed'
        return 0
    else
        error 'Some tests failed'
        return 1
    fi
}

start_vm() {
    image="$1"
    provider="$2"
    background="${3:-false}"
    memory="${AJO_TEST_MEMORY:-1024}"
    cores="${AJO_TEST_CORES:-2}"
    ssh_port="${AJO_TEST_SSH_PORT:-2222}"
    http_port="${AJO_TEST_HTTP_PORT:-8080}"
    container_port="${AJO_TEST_CONTAINER_PORT:-8888}"

    # Determine boot mode
    boot_args=""
    if [ "$provider" = "digitalocean" ]; then
        log 'Boot mode: BIOS (legacy)'
    elif ovmf_path=$(find_ovmf); then
        boot_args="-drive if=pflash,format=raw,readonly=on,file=$ovmf_path"
        log 'Boot mode: UEFI'
    else
        error 'OVMF firmware is required for this provider'
        return 1
    fi

    log 'Starting VM'
    log "Provider: $provider"
    log "Memory: ${memory}MB"
    log "Cores: $cores"
    log "SSH: 127.0.0.1:$ssh_port -> VM:22"
    log "HTTP: 127.0.0.1:$http_port -> VM:80"
    log "Container: 127.0.0.1:$container_port -> VM:8888"
    log 'Metadata: 169.254.169.254 (accessible from VM)'

    # Check if KVM is available
    kvm_args=""
    if [ -c /dev/kvm ]; then
        kvm_args="-enable-kvm -cpu host"
        log 'Using KVM acceleration'
    else
        kvm_args="-cpu qemu64"
        warning 'KVM not available; using slower software emulation'
    fi

    if [ "$background" = "true" ]; then
        # Keep QEMU as a child so cleanup can target and wait for its exact PID.
        qemu_log="$test_session_dir/qemu.log"

        log 'Starting VM in background'
        log "QEMU log: $qemu_log"

        begin_test_process_launch
        # shellcheck disable=SC2086
        qemu-system-x86_64 \
            -machine q35 \
            $kvm_args \
            -m "$memory" \
            -smp "$cores" \
            $boot_args \
            -drive file="$image",format=raw,if=virtio \
            -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${ssh_port}-:22,hostfwd=tcp:127.0.0.1:${http_port}-:80,hostfwd=tcp:127.0.0.1:${container_port}-:8888" \
            -device virtio-net-pci,netdev=net0 \
            -display none \
            -serial file:"$qemu_log" &
        QEMU_PID=$!
        if ! finish_test_process_launch "$QEMU_PID"; then
            error 'Cannot capture QEMU process ownership'
            return 1
        fi
        sleep 1
        kill -0 "$QEMU_PID" 2>/dev/null || {
            error 'QEMU failed to start'
            return 1
        }
        log "VM started with PID: $QEMU_PID"
    else
        # Interactive mode
        if [ ! -t 0 ] || [ ! -t 1 ]; then
            error 'Interactive mode requires a terminal'
            return 1
        fi
        log 'Connect with:'
        log "ssh -i $test_ssh_private_key_file -p $ssh_port ajo@127.0.0.1"
        log "wget http://127.0.0.1:$http_port"
        log 'Press Ctrl+C to stop the VM'

        # Keep an exact child PID while QEMU uses the caller's terminal.
        begin_test_process_launch
        # shellcheck disable=SC2086
        qemu-system-x86_64 \
            -machine q35 \
            $kvm_args \
            -m "$memory" \
            -smp "$cores" \
            $boot_args \
            -drive file="$image",format=raw,if=virtio \
            -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${ssh_port}-:22,hostfwd=tcp:127.0.0.1:${http_port}-:80,hostfwd=tcp:127.0.0.1:${container_port}-:8888" \
            -device virtio-net-pci,netdev=net0 \
            -nographic \
            -serial mon:stdio </dev/tty >/dev/tty 2>/dev/tty &
        QEMU_PID=$!
        if ! finish_test_process_launch "$QEMU_PID"; then
            error 'Cannot capture QEMU process ownership'
            return 1
        fi
        if wait "$QEMU_PID"; then
            qemu_status=0
        else
            qemu_status=$?
        fi
        QEMU_PID=
        return "$qemu_status"
    fi
}

# Main command routing

[ "$#" -ge 1 ] || usage 2

subcommand="$1"
shift

case "$subcommand" in
    check)
        cmd_check "$@"
        ;;
    start)
        cmd_start "$@"
        ;;
    baseline)
        cmd_baseline "$@"
        ;;
    test)
        cmd_test "$@"
        ;;
    status)
        cmd_status "$@"
        ;;
    -h|--help|help)
        [ "$#" -eq 0 ] || {
            error 'help does not accept arguments'
            exit 2
        }
        usage 0
        ;;
    *)
        error 'Unknown subcommand'
        usage 2
        ;;
esac
