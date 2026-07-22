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
command -v grep >/dev/null || fail 'grep is required to test check.sh'
command -v mktemp >/dev/null || fail 'mktemp is required to test check.sh'
command -v rm >/dev/null || fail 'rm is required to test check.sh'

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
unset GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE
unset GIT_TEMPLATE_DIR GIT_CEILING_DIRECTORIES GIT_CONFIG_COUNT

temp_parent=${TMPDIR:-/tmp}
temp_parent=$(CDPATH='' cd -- "$temp_parent" && pwd -P) || fail 'cannot resolve temporary directory'
temp_prefix=$temp_parent/ajo-check-test.
temp_root=$(mktemp -d "$temp_parent/ajo-check-test.XXXXXX")
case $temp_root in
    "$temp_prefix"*)
        temp_suffix=${temp_root#"$temp_prefix"}
        case $temp_suffix in
            ''|*/*) fail "unexpected test directory: $temp_root" ;;
        esac
        ;;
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
    cleanup_status=$?
    trap - EXIT HUP INT TERM
    set +e
    case $temp_root in
        "$temp_prefix"*)
            temp_suffix=${temp_root#"$temp_prefix"}
            case $temp_suffix in
                ''|*/*)
                    printf '[ajo] [error] refusing to remove unexpected test directory\n' >&2
                    [ "$cleanup_status" -ne 0 ] || cleanup_status=1
                    ;;
                *)
                    if ! rm -rf -- "$temp_root"; then
                        printf '[ajo] [error] cannot remove test directory\n' >&2
                        [ "$cleanup_status" -ne 0 ] || cleanup_status=1
                    fi
                    ;;
            esac
            ;;
        *)
            printf '[ajo] [error] refusing to remove unexpected test directory\n' >&2
            [ "$cleanup_status" -ne 0 ] || cleanup_status=1
            ;;
    esac
    exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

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
        fail "$case_name: missing diagnostic: $expected"
    }
    log "$case_name: ok"
}

expect_output_absent() {
    case_name=$1
    unexpected=$2
    if grep -F "$unexpected" "$output" >/dev/null; then
        fail "$case_name: unexpected diagnostic: $unexpected"
    fi
}

path_without() {
    missing_command=$1
    fake_bin=$temp_root/path-without-$missing_command
    mkdir "$fake_bin"
    for command_name in ash shellcheck git grep mktemp rm sort; do
        [ "$command_name" = "$missing_command" ] && continue
        ln -s "$(command -v "$command_name")" "$fake_bin/$command_name"
    done
    printf '%s\n' "$fake_bin"
}

path_with_broken_git() {
    fake_name=$1
    broken_argument=$2
    broken_status=$3
    fake_bin=$temp_root/path-with-broken-git-$fake_name
    mkdir "$fake_bin"
    for command_name in ash shellcheck grep mktemp rm sort; do
        ln -s "$(command -v "$command_name")" "$fake_bin/$command_name"
    done
    real_git=$(command -v git)
    cat > "$fake_bin/git" <<EOF
#!/bin/sh
for argument in "\$@"; do
    if [ "\$argument" = "$broken_argument" ]; then
        printf '%s\n' 'simulated raw Git diagnostic: $fake_name' >&2
        exit $broken_status
    fi
done
exec "$real_git" "\$@"
EOF
    chmod +x "$fake_bin/git"
    printf '%s\n' "$fake_bin"
}

path_with_broken_grep() {
    fake_bin=$temp_root/path-with-broken-grep
    mkdir "$fake_bin"
    for command_name in ash shellcheck git mktemp rm sort; do
        ln -s "$(command -v "$command_name")" "$fake_bin/$command_name"
    done
    cat > "$fake_bin/grep" <<'EOF'
#!/bin/sh
printf '%s\n' 'simulated raw grep diagnostic' >&2
exit 2
EOF
    chmod +x "$fake_bin/grep"
    printf '%s\n' "$fake_bin"
}

append_fragments() {
    fragment_file=$1
    shift
    for fragment in "$@"; do
        printf '%s' "$fragment" >> "$fragment_file"
    done
    printf '\n' >> "$fragment_file"
}

write_fragments() {
    fragment_file=$1
    shift
    : > "$fragment_file"
    append_fragments "$fragment_file" "$@"
}

expect_secret_paths() {
    case_name=$1
    shift
    secret_prefix='[ajo] [error] secret material detected: '
    actual_paths=$(grep -F "$secret_prefix" "$output" || true)
    expected_paths=$(
        for expected_path in "$@"; do
            printf '%s%s\n' "$secret_prefix" "$expected_path"
        done
    )
    [ "$actual_paths" = "$expected_paths" ] || {
        fail "$case_name: secret paths are not ordered, complete, and unique"
    }
}

run_from_subdir() {
    case_root=$1
    (cd "$case_root/subdir" && ../check.sh)
}

clean=$(new_repo clean)
expect_success root "$clean/check.sh"
expect_success subdir run_from_subdir "$clean"
space_repo=$(new_repo 'repo with spaces')
expect_success repo-path-with-spaces "$space_repo/check.sh"
expect_failure arguments 'usage: ./check.sh' "$clean/check.sh" unexpected

logging_gate=$(new_repo logging-gate)
mkdir "$logging_gate/test"
cat > "$logging_gate/test/logging.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] logging fixture passed\n'
EOF
chmod +x "$logging_gate/test/logging.test.sh"
expect_success logging-contract "$logging_gate/check.sh"
cat > "$logging_gate/test/logging.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] [error] simulated logging contract failure\n' >&2
exit 1
EOF
expect_failure logging-contract-failure 'logging contract failed' "$logging_gate/check.sh"

measurement_gate=$(new_repo measurement-gate)
mkdir "$measurement_gate/test"
cat > "$measurement_gate/test/measure.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] measurement fixture passed\n'
EOF
chmod +x "$measurement_gate/test/measure.test.sh"
expect_success measurement-contract "$measurement_gate/check.sh"
cat > "$measurement_gate/test/measure.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] [error] simulated measurement contract failure\n' >&2
exit 1
EOF
expect_failure measurement-contract-failure 'host measurement contract failed' "$measurement_gate/check.sh"

session_gate=$(new_repo session-gate)
mkdir "$session_gate/test"
cat > "$session_gate/test/session.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] test session fixture passed\n'
EOF
chmod +x "$session_gate/test/session.test.sh"
expect_success session-contract "$session_gate/check.sh"
cat > "$session_gate/test/session.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] [error] simulated test session contract failure\n' >&2
exit 1
EOF
expect_failure session-contract-failure 'test session contract failed' "$session_gate/check.sh"

baseline_gate=$(new_repo baseline-gate)
mkdir "$baseline_gate/test"
cat > "$baseline_gate/test/baseline.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] baseline artifact fixture passed\n'
EOF
chmod +x "$baseline_gate/test/baseline.test.sh"
expect_success baseline-artifact-contract "$baseline_gate/check.sh"
cat > "$baseline_gate/test/baseline.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] [error] simulated baseline artifact contract failure\n' >&2
exit 1
EOF
expect_failure baseline-artifact-contract-failure 'baseline artifact contract failed' "$baseline_gate/check.sh"

baseline_runner_gate=$(new_repo baseline-runner-gate)
mkdir "$baseline_runner_gate/test"
cat > "$baseline_runner_gate/test/baseline-run.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] baseline runner fixture passed\n'
EOF
chmod +x "$baseline_runner_gate/test/baseline-run.test.sh"
expect_success baseline-runner-contract "$baseline_runner_gate/check.sh"
cat > "$baseline_runner_gate/test/baseline-run.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] [error] simulated baseline runner contract failure\n' >&2
exit 1
EOF
expect_failure baseline-runner-contract-failure 'baseline runner contract failed' "$baseline_runner_gate/check.sh"

baseline_ci_gate=$(new_repo baseline-ci-gate)
mkdir "$baseline_ci_gate/test"
cat > "$baseline_ci_gate/test/baseline-ci.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] baseline CI fixture passed\n'
EOF
chmod +x "$baseline_ci_gate/test/baseline-ci.test.sh"
expect_success baseline-ci-contract "$baseline_ci_gate/check.sh"
cat > "$baseline_ci_gate/test/baseline-ci.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] [error] simulated baseline CI contract failure\n' >&2
exit 1
EOF
expect_failure baseline-ci-contract-failure 'baseline CI contract failed' "$baseline_ci_gate/check.sh"

readiness_gate=$(new_repo readiness-gate)
mkdir "$readiness_gate/test"
cat > "$readiness_gate/test/readiness.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] readiness fixture passed\n'
EOF
chmod +x "$readiness_gate/test/readiness.test.sh"
expect_success readiness-contract "$readiness_gate/check.sh"
cat > "$readiness_gate/test/readiness.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] [error] simulated readiness contract failure\n' >&2
exit 1
EOF
expect_failure readiness-contract-failure 'readiness contract failed' "$readiness_gate/check.sh"

guest_baseline_gate=$(new_repo guest-baseline-gate)
mkdir "$guest_baseline_gate/test"
cat > "$guest_baseline_gate/test/guest-baseline.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] guest baseline fixture passed\n'
EOF
chmod +x "$guest_baseline_gate/test/guest-baseline.test.sh"
expect_success guest-baseline-contract "$guest_baseline_gate/check.sh"
cat > "$guest_baseline_gate/test/guest-baseline.test.sh" <<'EOF'
#!/bin/sh
set -eu
printf '[ajo] [error] simulated guest baseline contract failure\n' >&2
exit 1
EOF
expect_failure guest-baseline-contract-failure 'guest baseline contract failed' "$guest_baseline_gate/check.sh"

for missing_command in ash shellcheck git grep mktemp rm sort; do
    missing=$(new_repo missing-$missing_command)
    fake_bin=$(path_without "$missing_command")
    expect_failure "missing-$missing_command" \
        "required command not found: $missing_command" \
        env PATH="$fake_bin" "$missing/check.sh"
done

scan_error=$(new_repo secret-scan-error)
broken_scan_path=$(path_with_broken_git secret-scan-error grep 2)
expect_failure secret-scan-error 'secret content scan failed: index' env PATH="$broken_scan_path" "$scan_error/check.sh"
expect_output_absent secret-scan-error 'simulated raw Git diagnostic: secret-scan-error'

scan_status_one=$(new_repo secret-scan-status-one)
status_one_path=$(path_with_broken_git secret-scan-status-one grep 1)
expect_failure secret-scan-status-one 'secret content scan failed: index' env PATH="$status_one_path" "$scan_status_one/check.sh"
expect_output_absent secret-scan-status-one 'simulated raw Git diagnostic: secret-scan-status-one'

enumeration_error=$(new_repo filename-enumeration-error)
enumeration_error_path=$(path_with_broken_git filename-enumeration-error ls-files 2)
expect_failure filename-enumeration-error 'publishable filename enumeration failed' env PATH="$enumeration_error_path" "$enumeration_error/check.sh"
expect_output_absent filename-enumeration-error 'simulated raw Git diagnostic: filename-enumeration-error'

path_grep_error=$(new_repo filename-content-scan-error)
broken_grep_path=$(path_with_broken_grep)
expect_failure filename-content-scan-error 'publishable filename content scan failed' env PATH="$broken_grep_path" "$path_grep_error/check.sh"
expect_output_absent filename-content-scan-error 'simulated raw grep diagnostic'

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

utf8_script=$(new_repo utf8-script)
mkdir "$utf8_script/á"
cat > "$utf8_script/á/ok.sh" <<'EOF'
#!/bin/sh
set -eu
printf '%s\n' pass
EOF
expect_success utf8-script "$utf8_script/check.sh"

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

indexed_secret=$(new_repo indexed-secret)
write_fragments "$indexed_secret/indexed.txt" '-----BE' 'GIN OPENSSH PRIVATE KEY-----'
git -C "$indexed_secret" add indexed.txt
printf '%s\n' innocent > "$indexed_secret/indexed.txt"
expect_failure indexed-secret 'secret material detected: indexed.txt' "$indexed_secret/check.sh"
expect_secret_paths indexed-secret indexed.txt

unstaged_secret=$(new_repo unstaged-secret)
write_fragments "$unstaged_secret/README.md" '-----BE' 'GIN PRIVATE KEY-----'
expect_failure unstaged-secret 'secret material detected: README.md' "$unstaged_secret/check.sh"
expect_secret_paths unstaged-secret README.md

opaque_tail='0123456789abcdefghijklmnop'
binary_secret=$(new_repo binary-secret)
printf '\000' > "$binary_secret/indexed.bin"
append_fragments "$binary_secret/indexed.bin" 'gh' 'p_' "$opaque_tail"
git -C "$binary_secret" add indexed.bin
printf '\000innocent\n' > "$binary_secret/indexed.bin"
printf '\000' > "$binary_secret/worktree.bin"
append_fragments "$binary_secret/worktree.bin" 'gh' 'p_' "$opaque_tail"
expect_failure binary-secret 'secret material detected: indexed.bin' "$binary_secret/check.sh"
expect_secret_paths binary-secret indexed.bin worktree.bin
expect_output_absent binary-secret "$opaque_tail"

provider_secrets=$(new_repo provider-secrets)
write_fragments "$provider_secrets/a-cloudflare.txt" 'cf' 'at_' "$opaque_tail"
write_fragments "$provider_secrets/b-digitalocean.txt" 'do' 'p_v1_' "$opaque_tail"
write_fragments "$provider_secrets/c-github.txt" 'gh' 'p_' "$opaque_tail"
write_fragments "$provider_secrets/d-npm.txt" 'np' 'm_' "$opaque_tail"
write_fragments "$provider_secrets/e-generic.txt" 'client_' 'secret=' "$opaque_tail"
write_fragments "$provider_secrets/f-aws.txt" 'AWS_' 'SECRET_' 'ACCESS_' 'KEY=' "$opaque_tail"
write_fragments "$provider_secrets/g-camel.txt" 'secret' 'Key=' "$opaque_tail"
write_fragments "$provider_secrets/h-json.txt" '"' 'api_token' '": "' "$opaque_tail" '"'
git -C "$provider_secrets" add c-github.txt
expect_failure provider-secrets 'secret material detected: a-cloudflare.txt' "$provider_secrets/check.sh"
expect_secret_paths provider-secrets a-cloudflare.txt b-digitalocean.txt c-github.txt d-npm.txt e-generic.txt f-aws.txt g-camel.txt h-json.txt
expect_output_absent provider-secrets "$opaque_tail"

assignment_variants=$(new_repo assignment-variants)
write_fragments "$assignment_variants/a-api-key.txt" 'api_key=' "$opaque_tail"
write_fragments "$assignment_variants/b-access-token.txt" 'access-token: ' "$opaque_tail"
write_fragments "$assignment_variants/c-auth-token.txt" 'auth token=' "$opaque_tail"
write_fragments "$assignment_variants/d-private-key.txt" 'private_key=' "$opaque_tail"
write_fragments "$assignment_variants/e-secret.txt" 'secret=' "$opaque_tail"
write_fragments "$assignment_variants/f-passwd.txt" 'passwd=' "$opaque_tail"
write_fragments "$assignment_variants/g-db-password.txt" 'dbPassword=' "$opaque_tail"
write_fragments "$assignment_variants/h-oauth-secret.txt" 'oauthClientSecret=' "$opaque_tail"
expect_failure assignment-variants 'secret material detected: a-api-key.txt' "$assignment_variants/check.sh"
expect_secret_paths assignment-variants a-api-key.txt b-access-token.txt c-auth-token.txt d-private-key.txt e-secret.txt f-passwd.txt g-db-password.txt h-oauth-secret.txt
expect_output_absent assignment-variants "$opaque_tail"

provider_threshold=$(new_repo provider-threshold)
provider_short=a1B2c3D4e5F6g7H8i9J
provider_long=${provider_short}K
write_fragments "$provider_threshold/s-do.txt" 'do' 'p_v1_' "$provider_short"
write_fragments "$provider_threshold/s-cf.txt" 'cf' 'at_' "$provider_short"
write_fragments "$provider_threshold/s-gh.txt" 'gh' 'p_' "$provider_short"
write_fragments "$provider_threshold/s-npm.txt" 'np' 'm_' "$provider_short"
expect_success provider-threshold-short "$provider_threshold/check.sh"
write_fragments "$provider_threshold/a-do.txt" 'do' 'p_v1_' "$provider_long"
write_fragments "$provider_threshold/b-cf.txt" 'cf' 'at_' "$provider_long"
write_fragments "$provider_threshold/c-gh.txt" 'gh' 'p_' "$provider_long"
write_fragments "$provider_threshold/d-npm.txt" 'np' 'm_' "$provider_long"
expect_failure provider-threshold-long 'secret material detected: a-do.txt' "$provider_threshold/check.sh"
expect_secret_paths provider-threshold-long a-do.txt b-cf.txt c-gh.txt d-npm.txt
expect_output_absent provider-threshold-long "$provider_long"

signature_variants=$(new_repo signature-variants)
write_fragments "$signature_variants/a-ssh2.txt" '---- BE' 'GIN SSH2 ENCRYPTED PRIVATE KEY ----'
write_fragments "$signature_variants/b-rsa.txt" '-----BE' 'GIN RSA PRIVATE KEY-----'
write_fragments "$signature_variants/c-dsa.txt" '-----BE' 'GIN DSA PRIVATE KEY-----'
write_fragments "$signature_variants/d-ec.txt" '-----BE' 'GIN EC PRIVATE KEY-----'
write_fragments "$signature_variants/e-encrypted.txt" '-----BE' 'GIN ENCRYPTED PRIVATE KEY-----'
write_fragments "$signature_variants/f-pgp.txt" '-----BE' 'GIN PGP PRIVATE KEY BLOCK-----'
write_fragments "$signature_variants/g-putty-v2.txt" 'PuTTY-User-' 'Key-File-2:'
write_fragments "$signature_variants/g-putty-v3.txt" 'PuTTY-User-' 'Key-File-3:'
write_fragments "$signature_variants/h-age.txt" 'AGE-SECRET-' 'KEY-1'
write_fragments "$signature_variants/i-do-owner.txt" 'do' 'o_v1_' "$opaque_tail"
write_fragments "$signature_variants/j-do-refresh.txt" 'do' 'r_v1_' "$opaque_tail"
write_fragments "$signature_variants/k-cf-api.txt" 'cf' 'k_' "$opaque_tail"
write_fragments "$signature_variants/l-cf-user.txt" 'cf' 'ut_' "$opaque_tail"
write_fragments "$signature_variants/m-gh-oauth.txt" 'gh' 'o_' "$opaque_tail"
write_fragments "$signature_variants/n-gh-user.txt" 'gh' 'u_' "$opaque_tail"
write_fragments "$signature_variants/o-gh-server.txt" 'gh' 's_' "$opaque_tail"
write_fragments "$signature_variants/p-gh-refresh.txt" 'gh' 'r_' "$opaque_tail"
write_fragments "$signature_variants/q-gh-fine.txt" 'gh' 'ithub_pat_' "$opaque_tail"
expect_failure signature-variants 'secret material detected: a-ssh2.txt' "$signature_variants/check.sh"
expect_secret_paths signature-variants a-ssh2.txt b-rsa.txt c-dsa.txt d-ec.txt e-encrypted.txt f-pgp.txt g-putty-v2.txt g-putty-v3.txt h-age.txt i-do-owner.txt j-do-refresh.txt k-cf-api.txt l-cf-user.txt m-gh-oauth.txt n-gh-user.txt o-gh-server.txt p-gh-refresh.txt q-gh-fine.txt
expect_output_absent signature-variants "$opaque_tail"

worktree_secret_path=$(new_repo worktree-secret-path)
filename_tail='q1w2e3r4t5y6u7i8o9p0asdfgh'
filename_secret_dir=ghp_$filename_tail
mkdir "$worktree_secret_path/$filename_secret_dir"
write_fragments "$worktree_secret_path/$filename_secret_dir/app.txt" 'np' 'm_' "$opaque_tail"
expect_failure worktree-secret-path 'secret material detected in a publishable filename' "$worktree_secret_path/check.sh"
expect_output_absent worktree-secret-path "$filename_tail"
expect_output_absent worktree-secret-path "$opaque_tail"
expect_output_absent worktree-secret-path '[ajo] [error] secret material detected: '

indexed_secret_path=$(new_repo indexed-secret-path)
index_filename_tail='mnbvcxzlkjhgfdsapoiuytrewq'
index_secret_name=dop_v1_$index_filename_tail.txt
printf '%s\n' innocent > "$indexed_secret_path/$index_secret_name"
git -C "$indexed_secret_path" add "$index_secret_name"
rm "$indexed_secret_path/$index_secret_name"
expect_failure indexed-secret-path 'secret material detected in a publishable filename' "$indexed_secret_path/check.sh"
expect_output_absent indexed-secret-path "$index_filename_tail"
expect_output_absent indexed-secret-path '[ajo] [error] secret material detected: '

redaction=$(new_repo secret-redaction)
redaction_tail='zyxwvutsrqponmlkjihgfedcba'
printf '#!/bin/sh\n' > "$redaction/leak.sh"
append_fragments "$redaction/leak.sh" 'token=' 'gh' 'p_' "$redaction_tail"
expect_failure secret-redaction 'secret material detected: leak.sh' "$redaction/check.sh"
expect_output_absent secret-redaction "$redaction_tail"
expect_output_absent secret-redaction 'ShellCheck failed: leak.sh'

private_names=$(new_repo private-filenames)
mkdir "$private_names/nested"
mkdir "$private_names/á"
printf '%s\n' innocent > "$private_names/id_ed25519"
printf '%s\n' innocent > "$private_names/id_dsa"
printf '%s\n' innocent > "$private_names/id_ecdsa"
printf '%s\n' innocent > "$private_names/id_ecdsa_sk"
printf '%s\n' innocent > "$private_names/bundle.p12"
printf '%s\n' innocent > "$private_names/nested/ID_RSA"
printf '%s\n' innocent > "$private_names/nested/id_ed25519_sk"
printf '%s\n' innocent > "$private_names/nested/key.ppk"
printf '%s\n' innocent > "$private_names/nested/my bundle.PFX"
printf '%s\n' innocent > "$private_names/á/id_ed25519"
git -C "$private_names" add bundle.p12
rm "$private_names/bundle.p12"
expect_failure private-filenames 'secret material detected: bundle.p12' "$private_names/check.sh"
expect_secret_paths private-filenames bundle.p12 id_dsa id_ecdsa id_ecdsa_sk id_ed25519 nested/ID_RSA nested/id_ed25519_sk nested/key.ppk 'nested/my bundle.PFX' 'á/id_ed25519'

safe_public=$(new_repo safe-public-material)
write_fragments "$safe_public/id_ed25519.pub" 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE' 'XAMPLEPUBLICMATERIALONLY'
write_fragments "$safe_public/certificate.pem" '-----BEGIN CERTIFICATE-----'
expect_success safe-public-material "$safe_public/check.sh"

ignored_secret=$(new_repo ignored-secret)
printf '%s\n' ignored-secret.txt >> "$ignored_secret/.gitignore"
write_fragments "$ignored_secret/ignored-secret.txt" 'np' 'm_' "$opaque_tail"
expect_success ignored-secret "$ignored_secret/check.sh"

short_placeholders=$(new_repo short-placeholders)
printf '%s\n' 'API_TOKEN=REQUIRED' 'dop_v1_REQUIRED' > "$short_placeholders/placeholders.txt"
expect_success short-placeholders "$short_placeholders/check.sh"

generic_threshold=$(new_repo generic-threshold)
short_value=a1B2c3D4e5F6g7H8i9J0kLm
long_value=${short_value}N
write_fragments "$generic_threshold/short.txt" 'apiToken=' "$short_value"
expect_success generic-threshold-short "$generic_threshold/check.sh"
write_fragments "$generic_threshold/long.txt" 'apiToken=' "$long_value"
expect_failure generic-threshold-long 'secret material detected: long.txt' "$generic_threshold/check.sh"
expect_secret_paths generic-threshold-long long.txt
expect_output_absent generic-threshold-long "$long_value"

generic_punctuation=$(new_repo generic-punctuation)
punctuated_value=!$short_value
write_fragments "$generic_punctuation/a-bang.txt" 'PASSWORD="' "$punctuated_value" '"'
write_fragments "$generic_punctuation/b-paren.txt" 'PASSWORD=' '(' "$short_value"
write_fragments "$generic_punctuation/c-bracket.txt" 'PASSWORD=' '[' "$short_value"
write_fragments "$generic_punctuation/d-brace.txt" 'PASSWORD=' '{' "$short_value"
backslash=$(printf '\134')
write_fragments "$generic_punctuation/e-backslash.txt" 'PASSWORD=' "$backslash" "$short_value"
expect_failure generic-punctuation 'secret material detected: a-bang.txt' "$generic_punctuation/check.sh"
expect_secret_paths generic-punctuation a-bang.txt b-paren.txt c-bracket.txt d-brace.txt e-backslash.txt
expect_output_absent generic-punctuation "$punctuated_value"

log 'check.sh integration tests passed'
