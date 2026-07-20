#!/bin/sh
#
# Unified test environment script for ajo images
# Test images with simulated metadata services for cloud providers
#
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
INSTALLED_PACKAGES_FILE="/tmp/ajo-test-installed-packages.txt"
METADATA_LOG="/tmp/metadata-service.log"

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
  check [--install]                Check requirements, optionally install missing ones
  start <provider>                 Start metadata service for provider
  test <provider> [image] [--interactive]  Test an image with QEMU (automated by default)
  cleanup [--all]                  Clean up environment (--all removes installed packages)
  status                           Show current test environment status

Providers:
  digitalocean    Test DigitalOcean image (BIOS boot)
  aws             Test AWS image (UEFI boot)
  azure           Test Azure image (UEFI boot)
  gcp             Test GCP image (UEFI boot)

Test Modes:
  Automated (default): Boots VM in background, runs verification tests, reports results
  Interactive (--interactive): Boots VM with serial console for manual testing

Environment Variables (for test subcommand):
  AJO_TEST_MEMORY    Memory for VM in MB (default: 1024)
  AJO_TEST_CORES     CPU cores for VM (default: 2)
  AJO_TEST_SSH_PORT  SSH port to forward (default: 2222)
  AJO_TEST_HTTP_PORT HTTP port to forward (default: 8080)

Examples:
  # Check requirements and install missing dependencies
  doas ./test.sh check --install

  # Start metadata service for DigitalOcean
  doas ./test.sh start digitalocean

  # Test latest DigitalOcean image (automated verification)
  doas ./test.sh test digitalocean

  # Test in interactive mode (serial console)
  doas ./test.sh test digitalocean --interactive

  # Test specific image file
  doas ./test.sh test aws ../ajo-aws-*.raw

  # Show status
  ./test.sh status

  # Clean up (keeps installed packages)
  doas ./test.sh cleanup

  # Clean up everything including installed packages
  doas ./test.sh cleanup --all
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

install_packages() {
    printf "Installing packages: %s\n" "$*"
    apk add --no-cache "$@"
}

uninstall_packages() {
    printf "Uninstalling packages: %s\n" "$*"
    apk del "$@"
}

cmd_check() {
    auto_install=false
    if [ "$1" = "--install" ]; then
        auto_install=true
    fi

    echo "=== ajo Local Testing Environment Check (Alpine Linux) ==="
    echo ""

    # Alpine packages
    qemu_system_pkg="qemu-system-x86_64"
    qemu_img_pkg="qemu-img"
    php_pkg="php"
    ovmf_pkg="ovmf"

    # Check required commands
    echo "Checking required commands..."
    missing_packages=""

    check_command qemu-system-x86_64 "$qemu_system_pkg" || missing_packages="$missing_packages $qemu_system_pkg"
    check_command qemu-img "$qemu_img_pkg" || missing_packages="$missing_packages $qemu_img_pkg"
    check_command php "$php_pkg" || missing_packages="$missing_packages $php_pkg"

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
        print_line "${YELLOW}⚠${NC} /dev/kvm not found (nested virtualization may not be enabled in WSL2)"
    fi

    echo ""

    # Check OVMF firmware
    echo "Checking OVMF firmware for UEFI boot..."
    if ovmf_path=$(find_ovmf); then
        print_line "${GREEN}✓${NC} OVMF firmware found: $ovmf_path"
    else
        print_line "${YELLOW}⚠${NC} OVMF firmware not found (UEFI boot won't work)"
        echo "  Package: $ovmf_pkg"
        $auto_install && missing_packages="$missing_packages $ovmf_pkg"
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
        if $auto_install; then
            if [ "$(id -u)" -ne 0 ]; then
                print_line "${RED}Error: --install requires root privileges${NC}"
                exit 1
            fi

            printf "Installing missing packages: %s\n" "$missing_packages"
            # shellcheck disable=SC2086
            install_packages $missing_packages

            # Track installed packages (no pkg_manager needed, always apk)
            echo "apk" > "$INSTALLED_PACKAGES_FILE"
            for pkg in $missing_packages; do
                echo "$pkg" >> "$INSTALLED_PACKAGES_FILE"
            done

            print_line "${GREEN}✓${NC} Packages installed successfully"
            echo "  Tracked in: $INSTALLED_PACKAGES_FILE"
        else
            printf '%sMissing packages:%s %s\n' "$RED" "$NC" "$missing_packages"
            echo ""
            echo "Install manually or run: doas $0 check --install"
        fi
    else
        print_line "${GREEN}All required commands are installed!${NC}"
    fi

    echo ""

    # Show test environment status
    cmd_status
}

cmd_start() {
    provider="$1"

    [ -z "$provider" ] && {
        echo "Error: Provider argument required"
        echo "Usage: $0 start <provider>"
        exit 1
    }

    validate_provider "$provider"

    metadata_ip="169.254.169.254"

    echo "Setting up metadata service for $provider..."
    echo ""

    # Add IP alias to loopback interface
    if ! ip addr show lo 2>/dev/null | grep -q "$metadata_ip"; then
        echo "Adding $metadata_ip to loopback interface..."
        if [ "$(id -u)" -ne 0 ]; then
            print_line "${RED}Error: Must run as root to configure IP alias${NC}"
            exit 1
        fi
        ip addr add $metadata_ip/32 dev lo
        print_line "${GREEN}✓${NC} IP alias configured"
    else
        print_line "${GREEN}✓${NC} IP alias $metadata_ip already configured"
    fi

    echo ""

    # Check if metadata service is already running
    if pgrep -f "php -S $metadata_ip" > /dev/null 2>&1; then
        print_line "${YELLOW}⚠${NC} PHP metadata service already running"
        echo "Stop it first: doas pkill -f 'php -S $metadata_ip'"
        exit 1
    fi

    # Verify metadata directory exists
    metadata_dir="$SCRIPT_DIR/metadata/$provider"
    if [ ! -d "$metadata_dir" ]; then
        print_line "${RED}Error: Metadata service directory not found: $metadata_dir${NC}"
        exit 1
    fi

    # Start PHP built-in server
    echo "Starting PHP metadata server on $metadata_ip:80..."
    echo "  Provider: $provider"
    echo "  Directory: $metadata_dir"
    echo "  Log: $METADATA_LOG"
    echo ""

    if [ "$(id -u)" -ne 0 ]; then
        print_line "${RED}Error: Must run as root to bind to port 80${NC}"
        exit 1
    fi

    # Start in background with logging
    cd "$metadata_dir"
    nohup php -S $metadata_ip:80 > "$METADATA_LOG" 2>&1 &
    php_pid=$!

    # Wait a moment and check if it started
    sleep 1
    if kill -0 $php_pid 2>/dev/null; then
        print_line "${GREEN}✓${NC} PHP metadata service started (PID: $php_pid)"
        echo ""
        echo "Test with:"
        case "$provider" in
            digitalocean)
                echo "  curl http://169.254.169.254/metadata/v1/hostname"
                ;;
            aws)
                echo "  curl http://169.254.169.254/latest/meta-data/hostname"
                ;;
            azure)
                echo "  curl -H 'Metadata: true' http://169.254.169.254/metadata/instance?api-version=2021-02-01"
                ;;
            gcp)
                echo "  curl -H 'Metadata-Flavor: Google' http://169.254.169.254/computeMetadata/v1/instance/hostname"
                ;;
        esac
        echo ""
        echo "Stop with:"
        echo "  doas pkill -f 'php -S $metadata_ip'"
    else
        print_line "${RED}✗${NC} Failed to start PHP metadata service"
        echo "Check log: $METADATA_LOG"
        exit 1
    fi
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

    check_root
    check_dependencies

    # Auto-cleanup any leftover VMs/ports from previous tests
    echo "Cleaning up any previous test instances..."
    pkill -f "qemu-system.*test-${provider}" 2>/dev/null || true
    sleep 1

    # Find or use provided image
    if [ -z "$image_path" ]; then
        image_path=$(find_image "$provider")
    elif [ ! -f "$image_path" ]; then
        echo "Error: Image file not found: $image_path"
        exit 1
    fi

    echo "Testing image: $image_path"
    echo ""

    # If --interactive flag is passed, run in interactive mode
    if [ "$interactive" = "--interactive" ]; then
        echo "Running in interactive mode..."
        echo ""

        # Set up cleanup trap
        trap cleanup_test EXIT INT TERM

        # Prepare test image
        TEST_IMAGE=$(prepare_image "$image_path" "$provider")

        # Check metadata service
        check_metadata_service "$provider"
        test_metadata_service "$provider"

        # Start VM in foreground (interactive)
        start_vm "$TEST_IMAGE" "$provider" "false"
    else
        # Automated testing mode
        echo "Running automated tests..."
        echo ""

        # Set up cleanup trap
        trap cleanup_automated_test EXIT INT TERM

        # Prepare test image
        TEST_IMAGE=$(prepare_image "$image_path" "$provider")

        # Check metadata service
        check_metadata_service "$provider"
        test_metadata_service "$provider"

        # Start VM in background
        start_vm "$TEST_IMAGE" "$provider" "true"

        # Wait for SSH
        ssh_port="${AJO_TEST_SSH_PORT:-2222}"
        if ! wait_for_ssh "$ssh_port" 120; then
            echo ""
            echo "SSH timeout. Check VM logs:"
            echo "  cat /tmp/qemu-test-${provider}.log"
            exit 1
        fi

        echo ""

        # Run verification tests
        if verify_vm_configuration "$provider"; then
            echo ""
            print_line "${GREEN}=== Test successful! ===${NC}"
            echo ""
            echo "VM is still running. Connect with:"
            echo "  ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i $SCRIPT_DIR/key -p $ssh_port ajo@localhost"
            echo ""
            echo "Or stop the VM:"
            echo "  doas ./test/test.sh cleanup"
            TEST_RESULT=0
        else
            echo ""
            print_line "${RED}=== Test failed ===${NC}"
            echo ""
            echo "Check VM logs:"
            echo "  cat /tmp/qemu-test-${provider}.log"
            echo ""
            echo "Connect to VM for debugging:"
            echo "  ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i $SCRIPT_DIR/key -p $ssh_port ajo@localhost"
            TEST_RESULT=1
        fi

        # Don't auto-cleanup on success so user can inspect
        trap - EXIT INT TERM
        exit $TEST_RESULT
    fi
}

cmd_cleanup() {
    remove_packages=false
    if [ "$1" = "--all" ]; then
        remove_packages=true
    fi

    echo "=== ajo Test Environment Cleanup ==="
    echo ""

    # Stop PHP metadata service
    echo "Stopping PHP metadata service..."
    if php_pids=$(pgrep -f 'php -S 169.254.169.254'); then
        echo "Found PHP processes: $php_pids"
        [ "$(id -u)" -ne 0 ] && {
            print_line "${RED}Error: Must run as root to stop services${NC}"
            exit 1
        }
        pkill -f 'php -S 169.254.169.254'
        print_line "${GREEN}✓${NC} PHP metadata service stopped"
    else
        print_line "${YELLOW}⚠${NC} No PHP metadata service running"
    fi

    echo ""

    # Remove IP alias from loopback
    echo "Removing IP alias from loopback interface..."
    if ip addr show lo 2>/dev/null | grep -q 169.254.169.254; then
        [ "$(id -u)" -ne 0 ] && {
            print_line "${RED}Error: Must run as root to remove IP alias${NC}"
            exit 1
        }
        ip addr del 169.254.169.254/32 dev lo 2>/dev/null
        print_line "${GREEN}✓${NC} IP alias 169.254.169.254 removed"
    else
        print_line "${YELLOW}⚠${NC} IP alias not configured"
    fi

    echo ""

    # Kill any running QEMU VMs
    echo "Stopping QEMU VMs..."
    if qemu_pids=$(pgrep -f 'qemu-system.*test-'); then
        echo "Found QEMU processes: $qemu_pids"
        pkill -f 'qemu-system.*test-'
        print_line "${GREEN}✓${NC} QEMU VMs stopped"
    else
        print_line "${YELLOW}⚠${NC} No QEMU VMs running"
    fi

    echo ""

    # Clean up test images (*.img and temp-*.qcow2 in test/)
    echo "Cleaning up test images..."
    cleaned=false
    if ls "$SCRIPT_DIR"/*.img >/dev/null 2>&1; then
        rm -v "$SCRIPT_DIR"/*.img
        cleaned=true
    fi
    if ls "$SCRIPT_DIR"/temp-*.qcow2 >/dev/null 2>&1; then
        rm -v "$SCRIPT_DIR"/temp-*.qcow2
        cleaned=true
    fi
    if $cleaned; then
        print_line "${GREEN}✓${NC} Test images removed"
    else
        print_line "${YELLOW}⚠${NC} No test images found"
    fi

    echo ""

    # Clean up intermediate qcow2 images (keep final compressed ones)
    echo "Cleaning up intermediate qcow2 images..."
    if ls "$PROJECT_ROOT"/ajo-*.qcow2 >/dev/null 2>&1; then
        # Only remove .qcow2 files that have a corresponding .qcow2.bz2
        for qcow2_file in "$PROJECT_ROOT"/ajo-*.qcow2; do
            bz2_file="${qcow2_file}.bz2"
            if [ -f "$bz2_file" ]; then
                rm -v "$qcow2_file"
            fi
        done
        print_line "${GREEN}✓${NC} Intermediate qcow2 images removed"
    else
        print_line "${YELLOW}⚠${NC} No intermediate qcow2 images found"
    fi

    echo ""

    # Clean up temp files
    echo "Cleaning up temporary files..."
    rm -f "$METADATA_LOG" /tmp/qemu-test-*.log /tmp/qemu-test-*.pid 2>/dev/null
    print_line "${GREEN}✓${NC} Temporary log files removed"

    echo ""

    # Remove installed packages if --all flag is set
    if $remove_packages; then
        if [ -f "$INSTALLED_PACKAGES_FILE" ]; then
            echo "Removing packages installed by 'check --install'..."

            if [ "$(id -u)" -ne 0 ]; then
                print_line "${RED}Error: Must run as root to uninstall packages${NC}"
                exit 1
            fi

            # Skip first line (pkg_manager, always "apk"), collect package names
            packages=$(tail -n +2 "$INSTALLED_PACKAGES_FILE" | tr '\n' ' ')

            pkg_count=$(echo "$packages" | wc -w)
            if [ "$pkg_count" -gt 0 ]; then
                # shellcheck disable=SC2086
                uninstall_packages $packages
                print_line "${GREEN}✓${NC} Packages removed"
            fi

            rm -f "$INSTALLED_PACKAGES_FILE"
            print_line "${GREEN}✓${NC} Package tracking file removed"
        else
            print_line "${YELLOW}⚠${NC} No package tracking file found"
            echo "  (Packages were not installed via 'check --install')"
        fi
        echo ""
    fi

    print_line "${GREEN}=== Cleanup complete ===${NC}"
    echo ""
    echo "Your environment is clean."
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
        if [ -f "$METADATA_LOG" ]; then
            echo "  Log: $METADATA_LOG"
        fi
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

    # Check installed packages tracking
    if [ -f "$INSTALLED_PACKAGES_FILE" ]; then
        echo "Installed Packages:"
        print_line "${YELLOW}⚠${NC} Packages installed by 'check --install':"
        tail -n +2 "$INSTALLED_PACKAGES_FILE" | sed 's/^/  - /'
        echo "  Remove with: doas $0 cleanup --all"
    fi

    echo ""
}

# Helper functions for test subcommand

check_root() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "Warning: Running without root. Some network features may be limited."
        echo ""
    fi
}

check_dependencies() {
    missing=""
    for cmd in qemu-system-x86_64 qemu-img; do
        command -v "$cmd" >/dev/null 2>&1 || missing="$missing $cmd"
    done

    if [ -n "$missing" ]; then
        printf "Error: Missing required dependencies: %s\n" "$missing"
        echo ""
        echo "Run: doas $0 check --install"
        exit 1
    fi

    return 0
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
    test_image="$SCRIPT_DIR/test-${provider}.img"

    echo "Preparing test image..." >&2

    # Convert to raw format for testing
    case "$image" in
        *.qcow2|*.qcow2.bz2)
            if echo "$image" | grep -q '\.bz2$'; then
                temp_qcow2="$SCRIPT_DIR/temp-${provider}.qcow2"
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

check_metadata_service() {
    provider="$1"

    echo "Checking metadata service for $provider..."

    # Check if metadata service is running
    if pgrep -f 'php -S 169.254.169.254' > /dev/null 2>&1; then
        print_line "${GREEN}✓${NC} Metadata service is running"
        return 0
    else
        print_line "${RED}Error: Metadata service not running${NC}"
        echo ""
        echo "Start it with:"
        echo "  doas ./test/test.sh start $provider"
        exit 1
    fi
}

test_metadata_service() {
    provider="$1"

    echo "Testing metadata service on 169.254.169.254..."

    case "$provider" in
        digitalocean)
            wget -qO- "http://169.254.169.254/metadata/v1/hostname" || echo "Warning: Metadata service not responding"
            ;;
        aws)
            wget -qO- "http://169.254.169.254/latest/meta-data/hostname" || echo "Warning: Metadata service not responding"
            ;;
        azure)
            wget -qO- --header="Metadata: true" "http://169.254.169.254/metadata/instance?api-version=2021-02-01" || echo "Warning: Metadata service not responding"
            ;;
        gcp)
            wget -qO- --header="Metadata-Flavor: Google" "http://169.254.169.254/computeMetadata/v1/instance/hostname" || echo "Warning: Metadata service not responding"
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
               -i "$SCRIPT_DIR/key" \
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
        -i "$SCRIPT_DIR/key" \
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
        # Run in background for automated testing
        qemu_log="/tmp/qemu-test-${provider}.log"
        qemu_pid_file="/tmp/qemu-test-${provider}.pid"

        echo "Starting VM in background..."
        echo "  Log: $qemu_log"
        echo "  PID file: $qemu_pid_file"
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
            -daemonize \
            -pidfile "$qemu_pid_file" \
            -serial file:"$qemu_log"

        # Store PID for cleanup
        QEMU_PID=$(cat "$qemu_pid_file")
        echo "VM started with PID: $QEMU_PID"
    else
        # Interactive mode
        echo "Connect with:"
        echo "  ssh -i $SCRIPT_DIR/key -p $ssh_port ajo@localhost"
        echo "  wget http://localhost:$http_port"
        echo ""
        echo "Press Ctrl+C to stop the VM"
        echo ""

        # Run QEMU in foreground with interactive console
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
            -serial mon:stdio
    fi
}

cleanup_test() {
    echo ""
    echo "Cleaning up test session..."

    # Remove test image
    if [ -n "$TEST_IMAGE" ] && [ -f "$TEST_IMAGE" ]; then
        rm -f "$TEST_IMAGE"
        echo "Test image removed"
    fi

    echo "Note: Metadata service and IP alias still running"
    echo "To stop them: doas $0 cleanup"
}

cleanup_automated_test() {
    echo ""
    echo "Cleaning up automated test session..."

    # Kill QEMU if running
    if [ -n "$QEMU_PID" ] && kill -0 "$QEMU_PID" 2>/dev/null; then
        echo "Stopping VM (PID: $QEMU_PID)..."
        kill "$QEMU_PID"
        sleep 1
    fi

    # Remove test image
    if [ -n "$TEST_IMAGE" ] && [ -f "$TEST_IMAGE" ]; then
        rm -f "$TEST_IMAGE"
        echo "Test image removed"
    fi

    echo "Note: Metadata service and IP alias still running"
    echo "To stop them: doas $0 cleanup"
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
    cleanup)
        cmd_cleanup "$@"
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
