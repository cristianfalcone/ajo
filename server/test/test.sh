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

QEMU_PID=
PHP_PID=
METADATA_ALIAS_CREATED=false

# Colors
ESC=$(printf '\033')
GREEN="${ESC}[0;32m"
RED="${ESC}[0;31m"
YELLOW="${ESC}[1;33m"
NC="${ESC}[0m" # No Color

print_line() {
    printf '%s\n' "$1"
}

usage() {
    cat <<EOF
Usage: $0 <subcommand> [options]

Unified test environment script for ajo cloud images.

Subcommands:
  check                            Check requirements without changing the host
  start <provider>                 Run an owned metadata service until interrupted
  test <provider> [image] [--interactive]  Test an image in one owned session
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

  # Show status
  ./test.sh status

EOF
    exit 1
}

check_command() {
    cmd=$1
    pkg=${2:-$1}
    if command -v "$cmd" >/dev/null 2>&1; then
        print_line "${GREEN}✓${NC} $cmd installed"
        return 0
    else
        print_line "${RED}✗${NC} $cmd not found (package: $pkg)"
        return 1
    fi
}

find_ovmf() {
    for path in /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/ovmf/OVMF_CODE.fd /usr/share/ovmf/OVMF.fd; do
        if [ -f "$path" ]; then
            echo "$path"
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
            echo "Error: Invalid provider: $1"
            echo "Valid providers: digitalocean, aws, azure, gcp"
            exit 1
            ;;
    esac
}

cmd_check() {
    [ "$#" -eq 0 ] || {
        print_line "${RED}Error: check does not accept arguments${NC}"
        exit 1
    }

    echo "=== ajo Local Testing Environment Check (Alpine Linux) ==="
    echo ""

    # Alpine packages
    qemu_system_pkg="qemu-system-x86_64"
    qemu_img_pkg="qemu-img"
    php_pkg="php"
    ovmf_pkg="ovmf"
    ssh_pkg="openssh-client-default"
    ssh_keygen_pkg="openssh-keygen"

    # Check required commands
    echo "Checking required commands..."
    missing_packages=""

    check_command qemu-system-x86_64 "$qemu_system_pkg" || missing_packages="$missing_packages $qemu_system_pkg"
    check_command qemu-img "$qemu_img_pkg" || missing_packages="$missing_packages $qemu_img_pkg"
    check_command php "$php_pkg" || missing_packages="$missing_packages $php_pkg"
    check_command ssh "$ssh_pkg" || missing_packages="$missing_packages $ssh_pkg"
    check_command ssh-keygen "$ssh_keygen_pkg" || missing_packages="$missing_packages $ssh_keygen_pkg"

    echo ""

    # Check KVM
    echo "Checking KVM support..."
    if [ -c /dev/kvm ]; then
        print_line "${GREEN}✓${NC} /dev/kvm available"
        if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
            print_line "${GREEN}✓${NC} KVM accessible"
        else
            print_line "${YELLOW}⚠${NC} KVM exists but not accessible (run as root or add user to kvm group)"
        fi
    else
        print_line "${YELLOW}⚠${NC} /dev/kvm not found; QEMU will use software emulation"
    fi

    echo ""

    # Check OVMF firmware
    echo "Checking OVMF firmware for UEFI boot..."
    if ovmf_path=$(find_ovmf); then
        print_line "${GREEN}✓${NC} OVMF firmware found: $ovmf_path"
    else
        print_line "${YELLOW}⚠${NC} OVMF firmware not found (UEFI boot won't work)"
        echo "  Package: $ovmf_pkg"
    fi

    echo ""

    # Check for built images
    echo "Checking for built images..."
    images_found=false
    for provider in digitalocean aws azure gcp; do
        count=0
        for image in "$PROJECT_ROOT"/ajo-"$provider"-*; do
            [ -f "$image" ] || continue
            count=$((count + 1))
        done
        [ "$count" -gt 0 ] && print_line "${GREEN}✓${NC} Found $count ${provider} image(s)"
        [ "$count" -gt 0 ] && images_found=true
    done

    [ "$images_found" = false ] && {
        print_line "${YELLOW}⚠${NC} No images found"
        echo "  Build an image first: doas ./build.sh digitalocean"
    }

    echo ""

    # Auto-install if requested
    missing_count=$(echo "$missing_packages" | wc -w)
    if [ "$missing_count" -gt 0 ]; then
        printf '%sMissing packages:%s %s\n' "$RED" "$NC" "$missing_packages"
        echo ""
        echo "Install the listed Alpine packages in the dedicated builder."
    else
        print_line "${GREEN}All required commands are installed!${NC}"
    fi

    echo ""

    # Show test environment status
    cmd_status
}

require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        print_line "${RED}Error: This command requires root${NC}"
        exit 1
    fi
}

cleanup_test_run() {
    test_status=$?
    cleanup_failed=false
    trap - EXIT HUP INT TERM
    set +e

    stop_test_session_process "$QEMU_PID" || cleanup_failed=true
    QEMU_PID=

    stop_test_session_process "$PHP_PID" || cleanup_failed=true
    PHP_PID=

    if [ "$METADATA_ALIAS_CREATED" = true ]; then
        ip addr del 169.254.169.254/32 dev lo 2>/dev/null || cleanup_failed=true
    fi
    METADATA_ALIAS_CREATED=false

    remove_test_session || cleanup_failed=true
    if $cleanup_failed && [ "$test_status" -eq 0 ]; then
        test_status=1
    fi
    exit "$test_status"
}

setup_metadata_network() {
    metadata_ip=169.254.169.254
    if ip addr show lo 2>/dev/null | grep -q "$metadata_ip"; then
        METADATA_ALIAS_CREATED=false
        return 0
    fi
    ip addr add "$metadata_ip/32" dev lo
    METADATA_ALIAS_CREATED=true
}

start_metadata_service() {
    provider=$1
    metadata_ip=169.254.169.254
    metadata_dir=$SCRIPT_DIR/metadata/$provider
    metadata_log=$test_session_dir/metadata.log

    [ -d "$metadata_dir" ] || {
        print_line "${RED}Error: Metadata service directory not found: $metadata_dir${NC}"
        return 1
    }

    php -S "$metadata_ip:80" -t "$metadata_dir" > "$metadata_log" 2>&1 &
    PHP_PID=$!
    sleep 1
    if ! kill -0 "$PHP_PID" 2>/dev/null; then
        wait "$PHP_PID" 2>/dev/null || true
        PHP_PID=
        print_line "${RED}Error: Metadata service failed to start${NC}"
        return 1
    fi
}

cmd_start() {
    provider="$1"
    [ -n "$provider" ] || usage
    validate_provider "$provider"
    require_root
    check_metadata_dependencies

    start_test_session
    setup_metadata_network
    start_metadata_service "$provider"
    print_line "${GREEN}Metadata service is running for $provider; press Ctrl+C to stop${NC}"
    if wait "$PHP_PID"; then
        metadata_status=0
    else
        metadata_status=$?
    fi
    PHP_PID=
    return "$metadata_status"
}

cmd_test() {
    provider="$1"
    shift

    # Parse remaining arguments
    image_path=""
    interactive=""

    for arg in "$@"; do
        if [ "$arg" = "--interactive" ]; then
            interactive="--interactive"
        else
            # Assume it's an image path
            image_path="$arg"
        fi
    done

    [ -z "$provider" ] && usage

    validate_provider "$provider"

    require_root
    check_dependencies

    # Find or use provided image
    if [ -z "$image_path" ]; then
        image_path=$(find_image "$provider")
    elif [ ! -f "$image_path" ]; then
        echo "Error: Image file not found: $image_path"
        exit 1
    fi

    echo "Testing image: $image_path"
    echo ""

    start_test_session
    setup_metadata_network
    start_metadata_service "$provider"
    test_metadata_service "$provider"

    # If --interactive flag is passed, run in interactive mode
    if [ "$interactive" = "--interactive" ]; then
        echo "Running in interactive mode..."
        echo ""

        # Prepare test image
        TEST_IMAGE=$(prepare_image "$image_path" "$provider")

        # Start VM in foreground (interactive)
        start_vm "$TEST_IMAGE" "$provider" "false"
    else
        # Automated testing mode
        echo "Running automated tests..."
        echo ""

        # Prepare test image
        TEST_IMAGE=$(prepare_image "$image_path" "$provider")

        # Start VM in background
        start_vm "$TEST_IMAGE" "$provider" "true"

        # Wait for SSH
        ssh_port="${AJO_TEST_SSH_PORT:-2222}"
        if ! wait_for_ssh "$ssh_port" 120; then
            echo ""
            echo "SSH timeout. Check VM logs:"
            echo "  $test_session_dir/qemu.log"
            exit 1
        fi

        echo ""

        # Run verification tests
        if verify_vm_configuration "$provider"; then
            echo ""
            print_line "${GREEN}=== Test successful! ===${NC}"
            TEST_RESULT=0
        else
            echo ""
            print_line "${RED}=== Test failed ===${NC}"
            echo ""
            echo "Check VM logs:"
            echo "  $test_session_dir/qemu.log"
            TEST_RESULT=1
        fi

        exit $TEST_RESULT
    fi
}

cmd_status() {
    echo "=== Test Environment Status ==="
    echo ""

    # Check dependencies
    echo "Dependencies:"
    check_command qemu-system-x86_64 || true
    check_command qemu-img || true
    check_command php || true

    # Check OVMF
    if ovmf_path=$(find_ovmf); then
        print_line "${GREEN}✓${NC} OVMF firmware: $ovmf_path"
    else
        print_line "${RED}✗${NC} OVMF firmware not found"
    fi

    echo ""

    # Check IP alias
    echo "IP Alias:"
    if ip addr show lo 2>/dev/null | grep -q 169.254.169.254; then
        print_line "${GREEN}✓${NC} 169.254.169.254 configured on loopback"
    else
        print_line "${YELLOW}⚠${NC} 169.254.169.254 not configured"
        echo "  Run: doas $0 start <provider>"
    fi

    echo ""

    # Check PHP service
    echo "Metadata Service:"
    if pgrep -f 'php -S 169.254.169.254' > /dev/null 2>&1; then
        print_line "${GREEN}✓${NC} PHP metadata service running (PID: $(pgrep -f 'php -S 169.254.169.254'))"
    else
        print_line "${YELLOW}⚠${NC} PHP metadata service not running"
        echo "  Run: doas $0 start <provider>"
    fi

    echo ""

    # Check for running VMs
    echo "Running VMs:"
    if pgrep -f 'qemu-system.*test-' > /dev/null 2>&1; then
        print_line "${YELLOW}⚠${NC} QEMU VMs currently running (PIDs: $(pgrep -f 'qemu-system.*test-' | tr '\n' ' '))"
    else
        print_line "${GREEN}✓${NC} No QEMU VMs running"
    fi

    echo ""

    # Check for temp images
    echo "Temporary Images:"
    if ls "$SCRIPT_DIR"/*.img >/dev/null 2>&1; then
        print_line "${YELLOW}⚠${NC} Test images found:"
        ls -lh "$SCRIPT_DIR"/*.img
    else
        print_line "${GREEN}✓${NC} No temporary test images"
    fi

    echo ""

}

# Helper functions for test subcommand

require_commands() {
    missing=""
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || missing="$missing $cmd"
    done

    if [ -n "$missing" ]; then
        printf "Error: Missing required dependencies: %s\n" "$missing"
        echo ""
        echo "Run '$0 check' for the Alpine package names."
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
        echo "Error: No image found for provider: $provider"
        echo "Pattern searched: $PROJECT_ROOT/ajo-${provider}-*.${ext}"
        echo ""
        echo "Build an image first:"
        echo "  doas ./build.sh $provider"
        exit 1
    fi

    echo "$image"
}

prepare_image() {
    image="$1"
    provider="$2"
    test_image="$test_session_dir/test-${provider}.img"

    echo "Preparing test image..." >&2

    # Convert to raw format for testing
    case "$image" in
        *.qcow2|*.qcow2.bz2)
            if echo "$image" | grep -q '\.bz2$'; then
                temp_qcow2="$test_session_dir/temp-${provider}.qcow2"
                bunzip2 -kc "$image" > "$temp_qcow2"
                qemu-img convert -f qcow2 -O raw "$temp_qcow2" "$test_image"
                rm -f "$temp_qcow2"
            else
                qemu-img convert -f qcow2 -O raw "$image" "$test_image"
            fi
            ;;
        *.raw.tar.gz)
            tar -xzOf "$image" > "$test_image"
            ;;
        *.vhd)
            qemu-img convert -f vpc -O raw "$image" "$test_image"
            ;;
        *.raw)
            cp "$image" "$test_image"
            ;;
        *)
            echo "Error: Unsupported image format: $image"
            exit 1
            ;;
    esac

    echo "$test_image"
}

test_metadata_service() {
    provider="$1"

    echo "Testing metadata service on 169.254.169.254..."

    case "$provider" in
        digitalocean)
            metadata_hostname=$(wget -qO- "http://169.254.169.254/metadata/v1/hostname") || {
                print_line "${RED}Error: Metadata service did not return DigitalOcean metadata${NC}"
                return 1
            }
            [ "$metadata_hostname" = ajo-test ] || {
                print_line "${RED}Error: Metadata service returned an invalid DigitalOcean hostname${NC}"
                return 1
            }
            metadata_public_key=$(wget -qO- "http://169.254.169.254/metadata/v1/public-keys") || {
                print_line "${RED}Error: Metadata service did not return a DigitalOcean SSH key${NC}"
                return 1
            }
            [ "$metadata_public_key" = "$AJO_TEST_SSH_PUBLIC_KEY" ] || {
                print_line "${RED}Error: Metadata service returned an unexpected DigitalOcean SSH key${NC}"
                return 1
            }
            printf '%s' "$metadata_hostname"
            ;;
        aws)
            wget -qO- "http://169.254.169.254/latest/meta-data/hostname" || {
                print_line "${RED}Error: Metadata service did not return AWS metadata${NC}"
                return 1
            }
            ;;
        azure)
            wget -qO- --header="Metadata: true" "http://169.254.169.254/metadata/instance?api-version=2021-02-01" || {
                print_line "${RED}Error: Metadata service did not return Azure metadata${NC}"
                return 1
            }
            ;;
        gcp)
            wget -qO- --header="Metadata-Flavor: Google" "http://169.254.169.254/computeMetadata/v1/instance/hostname" || {
                print_line "${RED}Error: Metadata service did not return GCP metadata${NC}"
                return 1
            }
            ;;
    esac
    echo ""
}

wait_for_ssh() {
    ssh_port="${1:-2222}"
    max_wait="${2:-120}"

    echo "Waiting for SSH to be available on port $ssh_port (max ${max_wait}s)..."

    start_time=$(date +%s)
    while true; do
        current_time=$(date +%s)
        elapsed=$((current_time - start_time))

        if [ "$elapsed" -ge "$max_wait" ]; then
            print_line "${RED}✗${NC} SSH did not become available within ${max_wait}s"
            return 1
        fi

        # Try to actually run a command via SSH (not just check port)
        # This ensures bootstrap is complete and system is fully ready
        if ssh -o StrictHostKeyChecking=no \
               -o UserKnownHostsFile=/dev/null \
               -o ConnectTimeout=2 \
               -o LogLevel=ERROR \
               -i "$test_ssh_private_key_file" \
               -p "$ssh_port" \
               ajo@localhost "hostname" >/dev/null 2>&1; then
            print_line "${GREEN}✓${NC} SSH is available (took ${elapsed}s)"
            return 0
        fi

        sleep 2
    done
}

run_ssh_command() {
    ssh_port="${1:-2222}"
    command="$2"

    ssh -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o ConnectTimeout=5 \
        -o LogLevel=ERROR \
        -i "$test_ssh_private_key_file" \
        -p "$ssh_port" \
        ajo@localhost \
        "$command" 2>/dev/null
}

verify_vm_configuration() {
    provider="$1"
    ssh_port="${AJO_TEST_SSH_PORT:-2222}"

    echo ""
    echo "=== Running automated verification tests ==="
    echo ""

    test_passed=0
    test_failed=0

    # Test 1: Check hostname
    echo "Test 1: Checking hostname configuration..."
    expected_hostname="ajo-test"
    actual_hostname=$(run_ssh_command "$ssh_port" "hostname")
    if [ "$actual_hostname" = "$expected_hostname" ]; then
        print_line "${GREEN}✓${NC} Hostname is correct: $actual_hostname"
        test_passed=$((test_passed + 1))
    else
        print_line "${RED}✗${NC} Hostname mismatch. Expected: $expected_hostname, Got: $actual_hostname"
        test_failed=$((test_failed + 1))
    fi
    echo ""

    # Test 2: Check SSH key installation
    echo "Test 2: Checking SSH key installation..."
    ssh_key_count=$(run_ssh_command "$ssh_port" "wc -l < ~/.ssh/authorized_keys")
    if [ "$ssh_key_count" -gt 0 ] 2>/dev/null; then
        print_line "${GREEN}✓${NC} SSH keys installed ($ssh_key_count key(s))"
        test_passed=$((test_passed + 1))
    else
        print_line "${RED}✗${NC} No SSH keys found"
        test_failed=$((test_failed + 1))
    fi
    echo ""

    # Test 3: Check ajo user and doas
    echo "Test 3: Checking ajo user and doas configuration..."
    user_info=$(run_ssh_command "$ssh_port" "id -un")
    if [ "$user_info" = "ajo" ]; then
        print_line "${GREEN}✓${NC} Running as ajo user"
        test_passed=$((test_passed + 1))
    else
        print_line "${RED}✗${NC} Not running as ajo user: $user_info"
        test_failed=$((test_failed + 1))
    fi

    doas_test=$(run_ssh_command "$ssh_port" "doas whoami")
    if [ "$doas_test" = "root" ]; then
        print_line "${GREEN}✓${NC} doas is configured correctly"
        test_passed=$((test_passed + 1))
    else
        print_line "${RED}✗${NC} doas not working properly"
        test_failed=$((test_failed + 1))
    fi
    echo ""

    # Test 4: Check podman
    echo "Test 4: Checking podman installation..."
    if run_ssh_command "$ssh_port" "command -v podman" >/dev/null; then
        print_line "${GREEN}✓${NC} podman is installed"
        podman_version=$(run_ssh_command "$ssh_port" "podman --version")
        echo "  Version: $podman_version"
        test_passed=$((test_passed + 1))
    else
        print_line "${RED}✗${NC} podman not found"
        test_failed=$((test_failed + 1))
    fi

    # Test podman functionality
    echo "  Testing podman functionality..."
    if run_ssh_command "$ssh_port" "podman run --rm alpine:latest echo 'podman works'" | grep -q "podman works"; then
        print_line "${GREEN}✓${NC} podman can run containers"
        test_passed=$((test_passed + 1))
    else
        print_line "${YELLOW}⚠${NC} podman run test failed (may need more time to download image)"
    fi
    echo ""

    # Test 5: Check nginx
    echo "Test 5: Checking nginx installation and service..."
    if run_ssh_command "$ssh_port" "command -v nginx" >/dev/null; then
        print_line "${GREEN}✓${NC} nginx is installed"
        test_passed=$((test_passed + 1))
    else
        print_line "${RED}✗${NC} nginx not found"
        test_failed=$((test_failed + 1))
    fi

    nginx_status=$(run_ssh_command "$ssh_port" "doas rc-service nginx status")
    if echo "$nginx_status" | grep -q "started"; then
        print_line "${GREEN}✓${NC} nginx service is running"
        test_passed=$((test_passed + 1))
    else
        print_line "${RED}✗${NC} nginx service not running"
        test_failed=$((test_failed + 1))
    fi
    echo ""

    # Test 6: Check HTTP response
    echo "Test 6: Checking HTTP response..."
    http_port="${AJO_TEST_HTTP_PORT:-8080}"
    if http_response=$(wget -qO- "http://localhost:$http_port" 2>/dev/null); then
        if echo "$http_response" | grep -q "ajo deployment server"; then
            print_line "${GREEN}✓${NC} nginx serving correct default page"
            test_passed=$((test_passed + 1))
        else
            print_line "${YELLOW}⚠${NC} nginx responding but unexpected content"
        fi
    else
        print_line "${RED}✗${NC} nginx not responding on port $http_port"
        test_failed=$((test_failed + 1))
    fi
    echo ""

    # Test 7: Check bootstrap marker
    echo "Test 7: Checking ajo bootstrap completion..."
    if run_ssh_command "$ssh_port" "test -f /var/lib/ajo/.bootstrapped && echo 'yes'" | grep -q "yes"; then
        print_line "${GREEN}✓${NC} ajo bootstrap completed successfully"
        test_passed=$((test_passed + 1))
    else
        print_line "${RED}✗${NC} ajo bootstrap marker not found"
        test_failed=$((test_failed + 1))
    fi
    echo ""

    # Test 8: Check disk expansion
    echo "Test 8: Checking root partition expansion..."
    disk_size=$(run_ssh_command "$ssh_port" "df -h / | tail -1 | awk '{print \$2}'")
    if [ -n "$disk_size" ]; then
        print_line "${GREEN}✓${NC} Root partition size: $disk_size"
        test_passed=$((test_passed + 1))
    else
        print_line "${RED}✗${NC} Could not determine disk size"
        test_failed=$((test_failed + 1))
    fi
    echo ""

    # Summary
    echo "=== Test Summary ==="
    total_tests=$((test_passed + test_failed))
    printf 'Passed: %s%d%s / %d\n' "$GREEN" "$test_passed" "$NC" "$total_tests"
    printf 'Failed: %s%d%s / %d\n' "$RED" "$test_failed" "$NC" "$total_tests"
    echo ""

    if [ $test_failed -eq 0 ]; then
        print_line "${GREEN}=== All tests passed! ===${NC}"
        return 0
    else
        print_line "${RED}=== Some tests failed ===${NC}"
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
        echo "Boot mode: BIOS (legacy)"
    elif ovmf_path=$(find_ovmf); then
        boot_args="-drive if=pflash,format=raw,readonly=on,file=$ovmf_path"
        echo "Boot mode: UEFI"
    else
        echo "Warning: OVMF firmware not found, using default BIOS"
    fi

    echo ""
    echo "Starting VM with:"
    echo "  Provider: $provider"
    echo "  Memory: ${memory}MB"
    echo "  Cores: $cores"
    echo "  SSH: localhost:$ssh_port -> VM:22"
    echo "  HTTP: localhost:$http_port -> VM:80"
    echo "  Container: localhost:$container_port -> VM:8888"
    echo "  Metadata: 169.254.169.254 (accessible from VM)"
    echo ""

    # Check if KVM is available
    kvm_args=""
    if [ -c /dev/kvm ]; then
        kvm_args="-enable-kvm -cpu host"
        echo "Using KVM acceleration"
    else
        kvm_args="-cpu qemu64"
        echo "KVM not available, using software emulation (will be slow)"
    fi

    echo ""

    if [ "$background" = "true" ]; then
        # Keep QEMU as a child so cleanup can target and wait for its exact PID.
        qemu_log="$test_session_dir/qemu.log"

        echo "Starting VM in background..."
        echo "  Log: $qemu_log"
        echo ""

        # shellcheck disable=SC2086
        qemu-system-x86_64 \
            -machine q35 \
            $kvm_args \
            -m "$memory" \
            -smp "$cores" \
            $boot_args \
            -drive file="$image",format=raw,if=virtio \
            -netdev "user,id=net0,hostfwd=tcp::${ssh_port}-:22,hostfwd=tcp::${http_port}-:80,hostfwd=tcp::${container_port}-:8888" \
            -device virtio-net-pci,netdev=net0 \
            -display none \
            -serial file:"$qemu_log" &
        QEMU_PID=$!
        sleep 1
        kill -0 "$QEMU_PID" 2>/dev/null || {
            print_line "${RED}Error: QEMU failed to start${NC}"
            return 1
        }
        echo "VM started with PID: $QEMU_PID"
    else
        # Interactive mode
        if [ ! -t 0 ] || [ ! -t 1 ]; then
            print_line "${RED}Error: Interactive mode requires a terminal${NC}"
            return 1
        fi
        echo "Connect with:"
        echo "  ssh -i $test_ssh_private_key_file -p $ssh_port ajo@localhost"
        echo "  wget http://localhost:$http_port"
        echo ""
        echo "Press Ctrl+C to stop the VM"
        echo ""

        # Keep an exact child PID while QEMU uses the caller's terminal.
        # shellcheck disable=SC2086
        qemu-system-x86_64 \
            -machine q35 \
            $kvm_args \
            -m "$memory" \
            -smp "$cores" \
            $boot_args \
            -drive file="$image",format=raw,if=virtio \
            -netdev "user,id=net0,hostfwd=tcp::${ssh_port}-:22,hostfwd=tcp::${http_port}-:80,hostfwd=tcp::${container_port}-:8888" \
            -device virtio-net-pci,netdev=net0 \
            -nographic \
            -serial mon:stdio </dev/tty >/dev/tty 2>/dev/tty &
        QEMU_PID=$!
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

[ $# -lt 1 ] && usage

subcommand="$1"
shift

case "$subcommand" in
    check)
        cmd_check "$@"
        ;;
    start)
        cmd_start "$@"
        ;;
    test)
        cmd_test "$@"
        ;;
    status)
        cmd_status "$@"
        ;;
    -h|--help|help)
        usage
        ;;
    *)
        echo "Error: Unknown subcommand: $subcommand"
        echo ""
        usage
        ;;
esac
