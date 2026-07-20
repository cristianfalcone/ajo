#!/bin/sh
set -eu

export LC_ALL=C

repo_root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
subject=$repo_root/check.sh

log() {
    printf '[ajo] %s\n' "$*"
}

fail() {
    printf '[ajo] [error] %s\n' "$*" >&2
    exit 1
}

test -f "$subject" || fail 'check.sh is missing'
command -v ash >/dev/null || fail 'ash is required to test check.sh'
command -v shellcheck >/dev/null || fail 'shellcheck is required to test check.sh'
command -v git >/dev/null || fail 'git is required to test check.sh'

temp_parent=${TMPDIR:-/tmp}
temp_root=$(mktemp -d "$temp_parent/ajo-check-test.XXXXXX")
case $temp_root in
    "$temp_parent"/ajo-check-test.*) ;;
    *) fail "unexpected test directory: $temp_root" ;;
esac
output=$temp_root/output
test_home=$temp_root/home
mkdir -p "$test_home"
export HOME=$test_home
export XDG_CONFIG_HOME=$test_home/config
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null

cleanup() {
    trap - EXIT HUP INT TERM
    rm -rf -- "$temp_root"
}
trap cleanup EXIT HUP INT TERM

new_repo() {
    case_name=$1
    case_root=$temp_root/$case_name
    mkdir -p "$case_root/subdir"
    cp "$subject" "$case_root/check.sh"
    chmod +x "$case_root/check.sh"
    cat > "$case_root/z-tracked.sh" <<'EOF'
#!/bin/sh
set -eu
printf '%s\n' pass
EOF
    chmod +x "$case_root/z-tracked.sh"
    printf 'ignored.sh\n' > "$case_root/.gitignore"
    printf 'baseline\n' > "$case_root/README.md"
    git -C "$case_root" init -q
    git -C "$case_root" config user.email test@ajo.dev
    git -C "$case_root" config user.name ajo-check-test
    git -C "$case_root" add .
    git -C "$case_root" commit -qm baseline
    printf '%s\n' "$case_root"
}

run_command() {
    if "$@" > "$output" 2>&1; then
        command_status=0
    else
        command_status=$?
    fi
}

expect_success() {
    case_name=$1
    shift
    run_command "$@"
    if test "$command_status" -ne 0; then
        sed 's/^/[ajo] [error] /' "$output" >&2
        fail "$case_name: expected success, got $command_status"
    fi
    log "$case_name: ok"
}

expect_failure() {
    case_name=$1
    expected=$2
    shift 2
    run_command "$@"
    test "$command_status" -ne 0 || fail "$case_name: expected failure"
    grep -F "$expected" "$output" >/dev/null || {
        sed 's/^/[ajo] [error] /' "$output" >&2
        fail "$case_name: missing diagnostic: $expected"
    }
    log "$case_name: ok"
}

expect_output_absent() {
    case_name=$1
    unexpected=$2
    if grep -F "$unexpected" "$output" >/dev/null; then
        sed 's/^/[ajo] [error] /' "$output" >&2
        fail "$case_name: unexpected diagnostic: $unexpected"
    fi
}

path_without() {
    missing_command=$1
    fake_bin=$temp_root/path-without-$missing_command
    mkdir "$fake_bin"
    for command_name in ash shellcheck git sort; do
        [ "$command_name" = "$missing_command" ] && continue
        ln -s "$(command -v "$command_name")" "$fake_bin/$command_name"
    done
    printf '%s\n' "$fake_bin"
}

run_from_subdir() {
    case_root=$1
    (cd "$case_root/subdir" && ../check.sh)
}

clean=$(new_repo clean)
expect_success root "$clean/check.sh"
expect_success subdir run_from_subdir "$clean"
expect_failure arguments 'usage: ./check.sh' "$clean/check.sh" unexpected

for missing_command in ash shellcheck git sort; do
    missing=$(new_repo missing-$missing_command)
    fake_bin=$(path_without "$missing_command")
    expect_failure "missing-$missing_command" \
        "required command not found: $missing_command" \
        env PATH="$fake_bin" "$missing/check.sh"
done

scripts=$(new_repo script-set)
printf '#!/bin/sh\nif\n' > "$scripts/z-tracked.sh"
printf '#!/bin/sh\nif\n' > "$scripts/a-untracked.sh"
printf '#!/bin/sh\nif\n' > "$scripts/ignored.sh"
expect_failure untracked-order 'ash -n failed: a-untracked.sh' "$scripts/check.sh"
expect_output_absent untracked-order 'ash -n failed: z-tracked.sh'
rm -f "$scripts/a-untracked.sh"
expect_failure tracked-script 'ash -n failed: z-tracked.sh' "$scripts/check.sh"
cat > "$scripts/z-tracked.sh" <<'EOF'
#!/bin/sh
set -eu
printf '%s\n' pass
EOF
expect_success ignored-script "$scripts/check.sh"

lint=$(new_repo lint)
cat > "$lint/unquoted.sh" <<'EOF'
#!/bin/sh
value='two words'
printf '%s\n' $value
EOF
expect_failure shellcheck 'ShellCheck failed: unquoted.sh' "$lint/check.sh"

unstaged=$(new_repo unstaged-whitespace)
printf 'trailing   \n' >> "$unstaged/README.md"
expect_failure unstaged-whitespace 'git diff --check failed' "$unstaged/check.sh"

staged=$(new_repo staged-whitespace)
printf 'trailing   \n' >> "$staged/README.md"
git -C "$staged" add README.md
expect_failure staged-whitespace 'git diff --cached --check failed' "$staged/check.sh"

log 'check.sh integration tests passed'
