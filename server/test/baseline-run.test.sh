#!/bin/sh
set -eu
export LC_ALL=C
unset CI

fail() {
	printf '[ajo] [error] baseline runner test: %s\n' "$*" >&2
	exit 1
}

error() {
	printf '[ajo] [error] %s\n' "$*" >&2
}

log() {
	printf '[ajo] %s\n' "$*"
}

warning() {
	printf '[ajo] [warning] %s\n' "$*" >&2
}

assert_tsv_field() {
	assert_tsv_file=$1
	assert_tsv_key=$2
	assert_tsv_value=$3
	awk -F '\t' -v key="$assert_tsv_key" -v value="$assert_tsv_value" '
		$1 == key {
			count++
			if ($0 != key "\t" value) invalid = 1
		}
		END { exit !(count == 1 && !invalid) }
	' "$assert_tsv_file" ||
		fail "expected one exact $assert_tsv_key field in ${assert_tsv_file##*/}"
}

prepare_artifact_work_fixture() {
	baseline_artifact_work_dir=$1
	mkdir -m 0700 -- "$baseline_artifact_work_dir" || \
		fail 'cannot create private artifact work fixture'
	baseline_artifact_work_identity=$(baseline_artifact_directory_identity \
		"$baseline_artifact_work_dir") || \
		fail 'cannot identify private artifact work fixture'
	baseline_artifact_directory_is_private "$baseline_artifact_work_dir" || \
		fail 'artifact work fixture is not private'
}

case $0 in
	*/*) test_dir=${0%/*} ;;
	*) test_dir=. ;;
esac
test_dir=$(CDPATH='' cd -- "$test_dir" && pwd -P) || fail 'cannot resolve test directory'

# shellcheck disable=SC1091
. "$test_dir/baseline.sh"
# shellcheck disable=SC1091
. "$test_dir/baseline-run.sh"

if [ -n "${AJO_BASELINE_SOURCE_HARNESS_ACTION:-}" ]; then
	source_harness_session=$AJO_BASELINE_SOURCE_HARNESS_SESSION
	# Installed as the harness EXIT trap below.
	# shellcheck disable=SC2329
	source_harness_cleanup() {
		source_harness_status=$?
		trap - EXIT HUP INT TERM
		set +e
		cleanup_baseline_build_outputs >/dev/null 2>&1 || \
			[ "$source_harness_status" -ne 0 ] || source_harness_status=1
		cleanup_baseline_source >/dev/null 2>&1 || \
			[ "$source_harness_status" -ne 0 ] || source_harness_status=1
		case $source_harness_session in
			/tmp/ajo-server-baseline-runner-test.*/source-signal-session-*|\
			/tmp/ajo-server-baseline-runner-test.*/source-identity-session-*)
				rm -rf -- "$source_harness_session" >/dev/null 2>&1 || \
					[ "$source_harness_status" -ne 0 ] || source_harness_status=1
				;;
			*) [ "$source_harness_status" -ne 0 ] || source_harness_status=1 ;;
		esac
		exit "$source_harness_status"
	}
	if [ "${AJO_BASELINE_SOURCE_HARNESS_RESTORE:-false}" = true ]; then
		# start_baseline_source calls this through the sourced runner module.
		# shellcheck disable=SC2329
		install_test_run_traps() {
			trap source_harness_cleanup EXIT
			trap 'exit 77' HUP
			trap 'exit 78' INT
			trap 'exit 79' TERM
		}
	fi
	trap source_harness_cleanup EXIT
	PROJECT_ROOT=$AJO_BASELINE_SOURCE_HARNESS_PROJECT_ROOT
	SCRIPT_DIR=$PROJECT_ROOT/test
	test_session_dir=$source_harness_session
	start_baseline_source "$AJO_BASELINE_SOURCE_HARNESS_COMMIT" \
		"$AJO_BASELINE_SOURCE_HARNESS_TREE"
	if [ "${AJO_BASELINE_SOURCE_HARNESS_RESTORE:-false}" = true ]; then
		kill -HUP $$
		exit 94
	fi
	exit 99
fi

real_setsid=$(command -v setsid) || fail 'cannot locate setsid'
test_shell=${TEST_SHELL:-$(command -v sh)}
[ -n "$test_shell" ] || fail 'cannot locate test shell'

test_root=
test_root_identity=
resource_make_stage=
resource_make_stage_identity=
resource_tmp_stage=
resource_tmp_stage_identity=
gate_probe_dir=
gate_probe_identity=

cleanup_gate_probe() {
	[ -n "$gate_probe_dir" ] || return 0
	[ "$gate_probe_dir" = "/tmp/ajo-server-baseline-gate-probe.$$" ] || {
		printf '[ajo] [error] refusing unexpected repository gate probe path\n' >&2
		return 1
	}
	gate_probe_current_identity=$(baseline_artifact_directory_identity \
		"$gate_probe_dir" 2>/dev/null) || {
		printf '[ajo] [error] cannot identify repository gate probe\n' >&2
		return 1
	}
	[ "$gate_probe_current_identity" = "$gate_probe_identity" ] || {
		printf '[ajo] [error] refusing replaced repository gate probe\n' >&2
		return 1
	}
	rm -rf -- "$gate_probe_dir" 2>/dev/null || return 1
	[ ! -e "$gate_probe_dir" ] && [ ! -L "$gate_probe_dir" ] || return 1
	gate_probe_dir=
	gate_probe_identity=
}

cleanup() {
	cleanup_status=$?
	trap - EXIT HUP INT TERM
	set +e
	cleanup_gate_probe || [ "$cleanup_status" -ne 0 ] || cleanup_status=1
	if [ -n "$resource_make_stage" ] && \
		{ [ -e "$resource_make_stage" ] || [ -L "$resource_make_stage" ]; }; then
		resource_cleanup_identity=$(baseline_artifact_directory_identity \
			"$resource_make_stage" 2>/dev/null)
		if [ "$resource_cleanup_identity" = "$resource_make_stage_identity" ]; then
			rmdir -- "$resource_make_stage" 2>/dev/null || \
				[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		else
			printf '[ajo] [error] refusing replaced make residue fixture\n' >&2
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		fi
	fi
	if [ -n "$resource_tmp_stage" ] && \
		{ [ -e "$resource_tmp_stage" ] || [ -L "$resource_tmp_stage" ]; }; then
		resource_cleanup_identity=$(baseline_artifact_file_identity \
			"$resource_tmp_stage" 2>/dev/null)
		if [ "$resource_cleanup_identity" = "$resource_tmp_stage_identity" ]; then
			rm -f -- "$resource_tmp_stage" 2>/dev/null || \
				[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		else
			printf '[ajo] [error] refusing replaced tmp residue fixture\n' >&2
			[ "$cleanup_status" -ne 0 ] || cleanup_status=1
		fi
	fi
	case ${test_root:-} in
		/tmp/ajo-server-baseline-runner-test.*)
			test_suffix=${test_root#/tmp/ajo-server-baseline-runner-test.}
			case $test_suffix in
				''|*/*) [ "$cleanup_status" -ne 0 ] || cleanup_status=1 ;;
				*)
					test_root_current_identity=$(baseline_artifact_directory_identity \
						"$test_root" 2>/dev/null) || test_root_current_identity=
					if [ -n "$test_root_identity" ] && \
						[ "$test_root_current_identity" = "$test_root_identity" ] && \
						baseline_artifact_directory_is_private "$test_root" && \
						rm -rf -- "$test_root" 2>/dev/null; then
						:
					else
						printf '[ajo] [error] cannot remove baseline runner test directory\n' >&2
						[ "$cleanup_status" -ne 0 ] || cleanup_status=1
					fi
					;;
			esac
			;;
		*) [ "$cleanup_status" -ne 0 ] || cleanup_status=1 ;;
	esac
	exit "$cleanup_status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

case $$ in ''|*[!0-9]*|0|1) fail 'invalid baseline runner test process identity' ;; esac
test_root=/tmp/ajo-server-baseline-runner-test.$$
baseline_begin_creation_section
if baseline_create_private_directory "$test_root"; then
	# Set by baseline_create_private_directory in the sourced artifact module.
	# shellcheck disable=SC2154
	test_root_identity=$baseline_created_directory_identity
	test_root_create_status=0
else
	test_root_create_status=$?
fi
if baseline_finish_creation_section "$test_root_create_status"; then
	test_root_finish_status=0
else
	test_root_finish_status=$?
fi
[ "$test_root_create_status" -eq 0 ] && \
	[ "$test_root_finish_status" -eq 0 ] || fail 'cannot create owned baseline runner test directory'

PROJECT_ROOT=$test_root/project
SCRIPT_DIR=$PROJECT_ROOT/test
fake_bin=$test_root/bin
mkdir -p "$SCRIPT_DIR" "$fake_bin"

cat > "$PROJECT_ROOT/measure.sh" <<'EOF'
#!/bin/sh
alpine_release_file_status=${AJO_BASELINE_FAKE_ALPINE_RELEASE_STATUS:-present}
case $alpine_release_file_status in
	present) alpine_release=3.24.1 ;;
	absent) alpine_release= ;;
	*) exit 1 ;;
esac
printf 'schema=ajo.metrics.host.v2\n'
printf 'captured_at_unix=1\n'
printf 'kernel_release=6.12-test\n'
printf 'alpine_release_file_status=%s\n' "$alpine_release_file_status"
printf 'alpine_release=%s\n' "$alpine_release"
printf 'uptime_seconds=1\n'
printf 'cpu_logical_count=1\n'
printf 'memory_total_kib=524288\n'
printf 'memory_available_kib=400000\n'
printf 'processes_sampled=1\n'
printf 'processes_skipped=0\n'
printf 'process_rss_sum_kib=64\n'
printf 'root_total_kib=100\n'
printf 'root_used_kib=40\n'
printf 'root_available_kib=50\n'
printf 'apk_installed_packages=2\n'
printf 'openrc_runlevel_links=1\n'
EOF
cat > "$SCRIPT_DIR/guest-baseline.sh" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$PROJECT_ROOT/build.sh" <<'EOF'
#!/bin/sh
printf '[ajo] fake build started\n'
[ -z "${CI+x}" ] || exit 40
[ -z "${AJO_BASELINE_FAKE_BUILD_MARKER:-}" ] || : > "$AJO_BASELINE_FAKE_BUILD_MARKER"
[ -z "${AJO_BASELINE_FAKE_ORIGINAL_MUTATION_PATH:-}" ] || \
	printf '%s\n' original-mutated >> "$AJO_BASELINE_FAKE_ORIGINAL_MUTATION_PATH"
[ "${AJO_BASELINE_FAKE_SNAPSHOT_MUTATION:-false}" != true ] || \
	printf '%s\n' snapshot-mutated >> ./measure.sh
[ "${AJO_BASELINE_FAKE_SNAPSHOT_UNTRACKED:-false}" != true ] || \
	printf '%s\n' unexpected > ./unexpected-build-file
[ "${AJO_BASELINE_FAKE_BUILD_FAIL:-false}" != true ] || exit 42
fake_image_name=${AJO_BASELINE_FAKE_IMAGE_NAME:-ajo-digitalocean-2000-01-01-0000.qcow2.bz2}
fake_pristine_name=${fake_image_name%.bz2}
if [ -n "${AJO_BASELINE_FAKE_PRISTINE_SYMLINK_TARGET:-}" ]; then
	printf '%s\n' qcow2 > "$AJO_BASELINE_FAKE_PRISTINE_SYMLINK_TARGET"
	ln -s "$AJO_BASELINE_FAKE_PRISTINE_SYMLINK_TARGET" "$fake_pristine_name" || exit 43
else
	printf '%s\n' qcow2 > "$fake_pristine_name"
fi
if [ -n "${AJO_BASELINE_FAKE_OUTPUT_SYMLINK_TARGET:-}" ]; then
	printf '%s\n' compressed > "$AJO_BASELINE_FAKE_OUTPUT_SYMLINK_TARGET"
	ln -s "$AJO_BASELINE_FAKE_OUTPUT_SYMLINK_TARGET" "$fake_image_name" || exit 44
else
	printf '%s\n' compressed > "$fake_image_name"
fi
[ "${AJO_BASELINE_FAKE_EXTRA_OUTPUT:-false}" != true ] || \
	printf '%s\n' extra > ajo-digitalocean-2000-01-01-0001.qcow2.bz2
printf '[ajo] fake build complete\n'
EOF
cat > "$PROJECT_ROOT/check.sh" <<'EOF'
#!/bin/sh
printf '[ajo] fake repository gate started\n'
[ -z "${AJO_BASELINE_FAKE_CHECK_MARKER:-}" ] || : > "$AJO_BASELINE_FAKE_CHECK_MARKER"
[ "${AJO_BASELINE_FAKE_CHECK_FAIL:-false}" != true ] || exit 46
printf '[ajo] fake repository gate complete\n'
EOF
printf '%s\n' 'ajo-*.qcow2' 'ajo-*.qcow2.bz2' > "$PROJECT_ROOT/.gitignore"
chmod +x "$PROJECT_ROOT/measure.sh" "$SCRIPT_DIR/guest-baseline.sh" \
	"$PROJECT_ROOT/build.sh" "$PROJECT_ROOT/check.sh"

git -C "$PROJECT_ROOT" init -q || fail 'cannot initialize source fixture repository'
git -C "$PROJECT_ROOT" config user.name ajo-baseline-test
git -C "$PROJECT_ROOT" config user.email baseline-test@invalid.example
git -C "$PROJECT_ROOT" add .gitignore build.sh check.sh measure.sh \
	test/guest-baseline.sh
git -C "$PROJECT_ROOT" commit -q -m fixture || fail 'cannot commit source fixture'
expected_source_commit=$(git -C "$PROJECT_ROOT" rev-parse HEAD) || \
	fail 'cannot resolve source fixture commit'
expected_source_tree=$(git -C "$PROJECT_ROOT" rev-parse 'HEAD^{tree}') || \
	fail 'cannot resolve source fixture tree'

if [ "$(id -u)" -eq 0 ] 2>/dev/null; then
	gate_real_operator=${DOAS_USER:-}
	case $gate_real_operator in
		''|root|-*|*[!A-Za-z0-9_.-]*)
			fail 'root privilege-drop test requires a safe non-root DOAS_USER'
			;;
	esac
	gate_real_uid=$(id -u "$gate_real_operator") || \
		fail 'cannot resolve real repository gate operator UID'
	gate_real_gid=$(id -g "$gate_real_operator") || \
		fail 'cannot resolve real repository gate operator GID'
	[ "$gate_real_uid" -ne 0 ] 2>/dev/null && \
		[ "$gate_real_gid" -ne 0 ] 2>/dev/null || \
		fail 'real repository gate operator resolved to a root identity'
	gate_probe_dir=/tmp/ajo-server-baseline-gate-probe.$$
	[ ! -e "$gate_probe_dir" ] && [ ! -L "$gate_probe_dir" ] || \
		fail 'repository gate probe path already exists'
	mkdir -m 0700 -- "$gate_probe_dir" || \
		fail 'cannot create repository gate probe directory'
	gate_probe_identity=$(baseline_artifact_directory_identity "$gate_probe_dir") || \
		fail 'cannot identify repository gate probe directory'
	cat > "$gate_probe_dir/check.sh" <<'EOF'
#!/bin/sh
printf 'uid\t%s\n' "$(id -u)"
printf 'gid\t%s\n' "$(id -g)"
printf 'groups\t%s\n' "$(id -G)"
env | LC_ALL=C sort | sed 's/^/environment\t/'
awk '/^(CapInh|CapPrm|CapEff|CapBnd|CapAmb|NoNewPrivs):/ { print }' \
	/proc/self/status
EOF
	chmod 0755 "$gate_probe_dir/check.sh" || \
		fail 'cannot make repository gate probe executable'
	chown -R "$gate_real_uid:$gate_real_gid" "$gate_probe_dir" || \
		fail 'cannot assign repository gate probe ownership'
	gate_real_project_root=$PROJECT_ROOT
	DOAS_USER=root
	export DOAS_USER
	if run_baseline_repository_gate >/dev/null 2>&1; then
		fail 'repository gate accepted root as its operator'
	fi
	DOAS_USER=$gate_real_operator
	export DOAS_USER
	if run_baseline_repository_gate >/dev/null 2>&1; then
		fail 'repository gate accepted an operator who does not own the checkout'
	fi
	PROJECT_ROOT=$gate_probe_dir
	gate_real_output=$(run_baseline_repository_gate) || \
		fail 'real repository gate privilege drop failed'
	PROJECT_ROOT=$gate_real_project_root
	printf '%s\n' "$gate_real_output" | \
		grep -Fqx "$(printf 'uid\t%s' "$gate_real_uid")" || \
		fail 'repository gate retained the root UID'
	printf '%s\n' "$gate_real_output" | \
		grep -Fqx "$(printf 'gid\t%s' "$gate_real_gid")" || \
		fail 'repository gate retained the root GID'
	printf '%s\n' "$gate_real_output" | \
		grep -Fqx "$(printf 'groups\t%s' "$gate_real_gid")" || \
		fail 'repository gate retained supplementary groups'
	for gate_real_capability in CapInh CapPrm CapEff CapBnd CapAmb; do
		printf '%s\n' "$gate_real_output" | awk \
			-v key="$gate_real_capability:" '
			$1 == key && $2 ~ /^0+$/ { found = 1 }
			END { exit !found }
		' || fail "repository gate retained $gate_real_capability"
	done
	printf '%s\n' "$gate_real_output" | \
		grep -Eq '^NoNewPrivs:[[:space:]]+1$' || \
		fail 'repository gate did not set no_new_privs'
	gate_real_tab=$(printf '\t')
	gate_real_environment=$(printf '%s\n' "$gate_real_output" | \
		sed -n "s/^environment${gate_real_tab}//p")
	gate_real_expected_environment=$(printf '%s\n' \
		'GIT_CONFIG_GLOBAL=/dev/null' \
		'GIT_CONFIG_NOSYSTEM=1' \
		'HOME=/nonexistent' \
		"LOGNAME=$gate_real_operator" \
		'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin' \
		"PWD=$gate_probe_dir" \
		'SHELL=/bin/ash' \
		'SHLVL=1' \
		"USER=$gate_real_operator" | LC_ALL=C sort)
	[ "$gate_real_environment" = "$gate_real_expected_environment" ] || \
		fail 'repository gate did not provide the exact minimal environment'
	cleanup_gate_probe || fail 'cannot remove repository gate probe directory'
fi

gate_drop_log=$test_root/repository-gate-drop
if (
	# run_baseline_repository_gate invokes these identity/privilege adapters.
	# shellcheck disable=SC2329
	id() {
		if [ "$#" -eq 1 ] && [ "$1" = -u ]; then
			printf '%s\n' 0
		elif [ "$#" -eq 2 ] && [ "$1" = -u ] && \
			[ "$2" = ajo-builder ]; then
			printf '%s\n' 1000
		elif [ "$#" -eq 2 ] && [ "$1" = -g ] && \
			[ "$2" = ajo-builder ]; then
			printf '%s\n' 0
		else
			return 1
		fi
	}
	# shellcheck disable=SC2329
	stat() { printf '%s\n' 1000; }
	# shellcheck disable=SC2329
	setpriv() { return 0; }
	DOAS_USER=ajo-builder
	export DOAS_USER
	run_baseline_repository_gate >/dev/null 2>&1
); then
	fail 'repository gate accepted an operator with root as its primary group'
fi
if ! (
	# run_baseline_repository_gate invokes these identity/privilege adapters.
	# shellcheck disable=SC2329
	id() {
		if [ "$#" -eq 1 ] && [ "$1" = -u ]; then
			printf '%s\n' 0
		elif [ "$#" -eq 2 ] && \
			{ [ "$1" = -u ] || [ "$1" = -g ]; } && \
			[ "$2" = ajo-builder ]; then
			printf '%s\n' 1000
		else
			return 1
		fi
	}
	# shellcheck disable=SC2329
	stat() { printf '%s\n' 1000; }
	# shellcheck disable=SC2329
	setpriv() { printf '%s\n' "$@" > "$gate_drop_log"; }
	DOAS_USER=ajo-builder
	export DOAS_USER
	run_baseline_repository_gate >/dev/null
); then
	fail 'root baseline did not drop repository gate privileges'
fi
gate_drop_actual=$(cat "$gate_drop_log") || \
	fail 'cannot read repository gate privilege-drop arguments'
gate_drop_expected=$(printf '%s\n' \
	--reuid=1000 \
	--regid=1000 \
	--clear-groups \
	--inh-caps=-all \
	--bounding-set=-all \
	--no-new-privs \
	env \
	-i \
	HOME=/nonexistent \
	LOGNAME=ajo-builder \
	PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
	SHELL=/bin/ash \
	USER=ajo-builder \
	GIT_CONFIG_NOSYSTEM=1 \
	GIT_CONFIG_GLOBAL=/dev/null \
	"$PROJECT_ROOT/check.sh")
[ "$gate_drop_actual" = "$gate_drop_expected" ] || \
	fail 'repository gate privilege-drop arguments were not exact'
if (
	# run_baseline_repository_gate invokes this identity adapter.
	# shellcheck disable=SC2329
	id() { printf '%s\n' 0; }
	unset DOAS_USER
	run_baseline_repository_gate >/dev/null 2>&1
); then
	fail 'root baseline accepted a repository gate without a doas operator'
fi

source_mode_probe=$test_root/source-mode-probe
mkdir "$source_mode_probe"
chmod 0700 "$source_mode_probe"
baseline_runner_mode_assertions=true
if [ "$(stat -c '%a:%F' "$source_mode_probe" 2>/dev/null)" != '700:directory' ]; then
	printf '[ajo] baseline source mode assertions skipped: filesystem lacks Unix modes\n'
	baseline_runner_mode_assertions=false
	baseline_source_directory_is_private() {
		[ -d "$1" ] && [ ! -L "$1" ]
	}
	baseline_artifact_directory_is_private() {
		[ -d "$1" ] && [ ! -L "$1" ]
	}
fi
rmdir "$source_mode_probe"

start_baseline_artifact "$test_root/direct-write-replacement-output"
direct_write_staging=$baseline_artifact_work_dir
direct_write_original=$test_root/direct-write-replacement.original
mv -- "$direct_write_staging" "$direct_write_original"
mkdir -m 0700 -- "$direct_write_staging"
printf '%s\n' foreign > "$direct_write_staging/foreign"
if write_baseline_checksums >/dev/null 2>&1; then
	fail 'runner direct write accepted a replaced artifact staging directory'
fi
[ "$(cat "$direct_write_staging/foreign")" = foreign ] || \
	fail 'runner direct write modified replacement staging state'
[ ! -e "$direct_write_staging/checksums.sha256" ] || \
	fail 'runner direct write created evidence in replacement staging'
if abandon_baseline_artifact >/dev/null 2>&1; then
	fail 'artifact cleanup accepted runner direct-write replacement state'
fi
rm -rf -- "$direct_write_staging" "$direct_write_original"

if [ "$baseline_runner_mode_assertions" = true ]; then
	start_baseline_artifact "$test_root/direct-write-mode-output"
	direct_write_mode_staging=$baseline_artifact_work_dir
	chmod 0755 "$direct_write_mode_staging"
	if write_baseline_checksums >/dev/null 2>&1; then
		fail 'runner direct write accepted artifact staging mode drift'
	fi
	[ ! -e "$direct_write_mode_staging/checksums.sha256" ] || \
		fail 'runner direct write created evidence after staging mode drift'
	if abandon_baseline_artifact >/dev/null 2>&1; then
		fail 'artifact cleanup accepted runner direct-write mode drift'
	fi
	chmod 0700 "$direct_write_mode_staging"
	rm -rf -- "$direct_write_mode_staging"
fi

test_session_dir=$test_root/source-session
mkdir "$test_session_dir"
publish_test_build_outputs() {
	test_publish_pristine=$1
	test_publish_compressed=$2
	test_publish_pristine_identity=$3
	test_publish_compressed_identity=$4
	test_publish_pristine_sha256=$(baseline_artifact_sha256 \
		"$test_publish_pristine") || return 1
	test_publish_compressed_sha256=$(baseline_artifact_sha256 \
		"$test_publish_compressed") || return 1
	publish_baseline_build_outputs "$test_publish_pristine" \
		"$test_publish_compressed" "$test_publish_pristine_identity" \
		"$test_publish_compressed_identity" "$test_publish_pristine_sha256" \
		"$test_publish_compressed_sha256"
}
start_baseline_source "$expected_source_commit" "$expected_source_tree" || \
	fail 'exact committed source snapshot was rejected'
[ "$PROJECT_ROOT" = "$baseline_source_root" ] || \
	fail 'baseline did not switch to the immutable source snapshot'
[ "$SCRIPT_DIR" = "$baseline_source_root/test" ] || \
	fail 'baseline did not switch its test module path to the source snapshot'
if [ "$baseline_runner_mode_assertions" = true ]; then
	[ "$(stat -c '%u:%a' "$baseline_source_root")" = "$(id -u):700" ] || \
		fail 'immutable source snapshot is not private to its owner'
fi
verify_baseline_source || fail 'unchanged source snapshot failed tree verification'
# Set by start_baseline_source in the sourced runner module.
# shellcheck disable=SC2154
[ "$(git --git-dir="$baseline_source_git_dir" \
	--work-tree="$baseline_source_root" write-tree)" = "$expected_source_tree" ] || \
	fail 'materialized source snapshot has the wrong Git tree'
source_pristine=$baseline_source_root/ajo-digitalocean-2000-01-01-0000.qcow2
source_compressed=$source_pristine.bz2
printf '%s\n' qcow2 > "$source_pristine"
printf '%s\n' compressed > "$source_compressed"
source_pristine_identity=$(baseline_artifact_file_identity "$source_pristine") || \
	fail 'cannot identify pristine source output fixture'
source_compressed_identity=$(baseline_artifact_file_identity "$source_compressed") || \
	fail 'cannot identify compressed source output fixture'
allow_baseline_source_outputs "$source_pristine" "$source_compressed" || \
	fail 'exact owned output allowlist was rejected'
verify_baseline_source || \
	fail 'exact owned outputs changed immutable source provenance'
printf '%s\n' ignored-residue > "$baseline_source_root/version-extra"
if verify_baseline_source >/dev/null 2>&1; then
	fail 'ignored third source residue was accepted outside the exact output allowlist'
fi
rm -f -- "$baseline_source_root/version-extra"
verify_baseline_source || \
	fail 'source snapshot did not recover after removing ignored third residue'
pending_test_signal_status=
publish_test_build_outputs "$source_pristine" "$source_compressed" \
	"$source_pristine_identity" "$source_compressed_identity" || \
	fail 'verified build outputs were not published'
published_pristine=$test_root/project/${source_pristine##*/}
published_compressed=$test_root/project/${source_compressed##*/}
[ "$(baseline_artifact_file_identity "$published_pristine")" = \
	"$source_pristine_identity" ] || fail 'pristine output was not a hard link'
[ "$(baseline_artifact_file_identity "$published_compressed")" = \
	"$source_compressed_identity" ] || fail 'compressed output was not a hard link'
printf '%s\n' tampered > "$published_pristine"
if verify_published_baseline_build_outputs >/dev/null 2>&1; then
	fail 'in-place published output mutation retained valid integrity'
fi
printf '%s\n' qcow2 > "$published_pristine"
verify_published_baseline_build_outputs || \
	fail 'restored published output did not recover exact integrity'
cleanup_baseline_source || fail 'owned source snapshot cleanup failed'
[ "$PROJECT_ROOT" = "$test_root/project" ] || \
	fail 'source cleanup did not restore the original checkout path'
[ ! -e "$baseline_source_root" ] || fail 'source cleanup left its owned snapshot'
[ "$(cat "$published_pristine")" = qcow2 ] || \
	fail 'source cleanup removed the committed pristine output'
[ "$(cat "$published_compressed")" = compressed ] || \
	fail 'source cleanup removed the committed compressed output'
rm -f -- "$published_pristine" "$published_compressed"
rm -rf -- "$test_session_dir"
test_session_dir=

start_source_case() {
	test_session_dir=$(mktemp -d "$test_root/source-session.XXXXXX") || \
		fail 'cannot create source case session'
	baseline_outputs_committed=false
	# These globals are consumed by cleanup helpers in the sourced runner module.
	# shellcheck disable=SC2034
	baseline_output_pristine_path=
	# shellcheck disable=SC2034
	baseline_output_pristine_identity=
	# shellcheck disable=SC2034
	baseline_output_compressed_path=
	# shellcheck disable=SC2034
	baseline_output_compressed_identity=
	start_baseline_source "$expected_source_commit" "$expected_source_tree"
}

finish_source_case() {
	cleanup_baseline_build_outputs || return 1
	cleanup_baseline_source || return 1
	rm -rf -- "$test_session_dir" || return 1
	test_session_dir=
}

preexisting_source_root=$test_root/.ajo-baseline-source.project.$$
mkdir "$preexisting_source_root"
printf '%s\n' foreign > "$preexisting_source_root/foreign"
test_session_dir=$(mktemp -d "$test_root/source-session.XXXXXX") || \
	fail 'cannot create collision source session'
if start_baseline_source "$expected_source_commit" "$expected_source_tree" \
	>/dev/null 2>&1; then
	fail 'pre-existing exact source snapshot path was accepted'
fi
[ "$(cat "$preexisting_source_root/foreign")" = foreign ] || \
	fail 'pre-existing exact source snapshot path was modified'
rm -rf -- "$preexisting_source_root" "$test_session_dir"
test_session_dir=

if (
	test_session_dir=$(mktemp -d "$test_root/source-session.XXXXXX") || exit 1
	# start_baseline_source calls this failure adapter through the sourced module.
	# shellcheck disable=SC2329
	baseline_source_is_same_filesystem() { return 1; }
	if start_baseline_source "$expected_source_commit" "$expected_source_tree" \
		>/dev/null 2>&1; then
		exit 2
	fi
	[ -z "$baseline_source_root" ] || exit 3
	rm -rf -- "$test_session_dir"
); then
	:
else
	fail 'cross-device immutable source was not rejected and rolled back'
fi

start_source_case || fail 'cannot start mutation source case'
printf '%s\n' changed >> "$baseline_source_root/measure.sh"
if verify_baseline_source >/dev/null 2>&1; then
	fail 'mutated immutable source tree was accepted'
fi
finish_source_case || fail 'cannot clean mutation source case'

if (
	# This fixture intentionally assigns module state inside an isolated subshell.
	# shellcheck disable=SC2030
	test_session_dir=$(mktemp -d "$test_root/source-session.XXXXXX") || exit 1
	# start_baseline_source invokes the overridden archiver through the module.
	# shellcheck disable=SC2329
	tar() {
		command tar "$@" || return 1
		printf '%s\n' changed >> "$baseline_source_root/measure.sh"
	}
	if start_baseline_source "$expected_source_commit" "$expected_source_tree" \
		>/dev/null 2>&1; then
		exit 2
	fi
	[ -z "$baseline_source_root" ] || exit 3
	rm -rf -- "$test_session_dir"
); then
	:
else
	archive_mismatch_status=$?
	[ "$archive_mismatch_status" -eq 2 ] && \
		fail 'archive/tree mismatch was accepted'
	fail 'archive/tree mismatch did not roll back exact owned state'
fi

start_source_case || fail 'cannot start replacement cleanup case'
owned_source_root=$baseline_source_root
displaced_source_root=$owned_source_root.displaced
mv -- "$owned_source_root" "$displaced_source_root"
mkdir "$owned_source_root"
printf '%s\n' foreign > "$owned_source_root/foreign"
if cleanup_baseline_source >/dev/null 2>&1; then
	fail 'source cleanup accepted a replaced root'
fi
[ "$(cat "$owned_source_root/foreign")" = foreign ] || \
	fail 'source cleanup modified a replacement root'
[ -f "$displaced_source_root/measure.sh" ] || \
	fail 'source cleanup modified the displaced owned root'
rm -rf -- "$owned_source_root"
mv -- "$displaced_source_root" "$owned_source_root"
finish_source_case || fail 'cannot clean replacement source case'

if (
	start_source_case || exit 1
	# cleanup_baseline_source invokes these mount adapters through the module.
	# shellcheck disable=SC2329
	baseline_source_has_mounts() { return 0; }
	if cleanup_baseline_source >/dev/null 2>&1; then
		exit 2
	fi
	[ -f "$baseline_source_root/measure.sh" ] || exit 3
	# shellcheck disable=SC2329
	baseline_source_has_mounts() { return 1; }
	finish_source_case || exit 4
); then
	:
else
	fail 'source cleanup did not fail closed around a nested mount'
fi

source_signal_bin=$test_root/source-signal-bin
mkdir "$source_signal_bin"
source_real_mkdir=$(command -v mkdir)
cat > "$source_signal_bin/mkdir" <<'EOF'
#!/bin/sh
"$AJO_TEST_REAL_MKDIR" "$@" || exit $?
for signal_argument do signal_target=$signal_argument; done
case $signal_target in
	*"$AJO_TEST_MKDIR_MATCH"*)
		printf '%s\n' "$signal_target" > "$AJO_TEST_MKDIR_MARKER" || exit 90
		kill "-$AJO_TEST_MKDIR_SIGNAL" 0 || exit 91
		;;
esac
EOF
chmod +x "$source_signal_bin/mkdir"
for source_signal_case in HUP:129 INT:130 TERM:143; do
	source_signal=${source_signal_case%%:*}
	source_signal_status=${source_signal_case#*:}
	source_signal_marker=$test_root/source-$source_signal.path
	source_signal_session=$test_root/source-signal-session-$source_signal
	mkdir "$source_signal_session"
	if "$real_setsid" -w env \
		AJO_BASELINE_SOURCE_HARNESS_ACTION=start \
		AJO_BASELINE_SOURCE_HARNESS_SESSION="$source_signal_session" \
		AJO_BASELINE_SOURCE_HARNESS_PROJECT_ROOT="$PROJECT_ROOT" \
		AJO_BASELINE_SOURCE_HARNESS_COMMIT="$expected_source_commit" \
		AJO_BASELINE_SOURCE_HARNESS_TREE="$expected_source_tree" \
		AJO_TEST_REAL_MKDIR="$source_real_mkdir" \
		AJO_TEST_MKDIR_MATCH='.ajo-baseline-source.project.' \
		AJO_TEST_MKDIR_MARKER="$source_signal_marker" \
		AJO_TEST_MKDIR_SIGNAL="$source_signal" \
		PATH="$source_signal_bin:$PATH" \
		"$test_shell" "$0"; then
		observed_source_signal_status=0
	else
		observed_source_signal_status=$?
	fi
	[ "$observed_source_signal_status" -eq "$source_signal_status" ] || \
		fail "source creation lost $source_signal status"
	created_source_signal_path=$(cat "$source_signal_marker") || \
		fail 'source creation signal did not record its exact path'
	[ -d "$created_source_signal_path" ] || \
		fail 'ambiguous source creation was not preserved'
	rm -rf -- "$created_source_signal_path"
done

source_restore_session=$test_root/source-signal-session-restore
mkdir "$source_restore_session"
if env \
	AJO_BASELINE_SOURCE_HARNESS_ACTION=start \
	AJO_BASELINE_SOURCE_HARNESS_RESTORE=true \
	AJO_BASELINE_SOURCE_HARNESS_SESSION="$source_restore_session" \
	AJO_BASELINE_SOURCE_HARNESS_PROJECT_ROOT="$PROJECT_ROOT" \
	AJO_BASELINE_SOURCE_HARNESS_COMMIT="$expected_source_commit" \
	AJO_BASELINE_SOURCE_HARNESS_TREE="$expected_source_tree" \
	"$test_shell" "$0"; then
	source_restore_status=0
else
	source_restore_status=$?
fi
[ "$source_restore_status" -eq 77 ] || \
	fail 'source creation did not restore the harness HUP handler'
[ ! -e "$source_restore_session" ] || \
	fail 'source handler restoration leaked its owned session'

source_identity_signal_bin=$test_root/source-identity-signal-bin
mkdir "$source_identity_signal_bin"
source_real_stat=$(command -v stat)
cat > "$source_identity_signal_bin/stat" <<'EOF'
#!/bin/sh
for stat_argument do stat_target=$stat_argument; done
case $stat_target in
	*"$AJO_TEST_STAT_MATCH"*)
		stat_count=0
		[ ! -f "$AJO_TEST_STAT_COUNTER" ] || read -r stat_count < "$AJO_TEST_STAT_COUNTER"
		stat_count=$((stat_count + 1))
		printf '%s\n' "$stat_count" > "$AJO_TEST_STAT_COUNTER" || exit 90
		if [ "$stat_count" -eq "$AJO_TEST_STAT_OCCURRENCE" ]; then
			printf '%s\n' "$stat_target" > "$AJO_TEST_STAT_MARKER" || exit 91
			kill "-$AJO_TEST_STAT_SIGNAL" 0 || exit 92
		fi
		;;
esac
exec "$AJO_TEST_REAL_STAT" "$@"
EOF
chmod +x "$source_identity_signal_bin/stat"
for source_identity_signal_case in HUP:129 INT:130 TERM:143; do
	source_identity_signal=${source_identity_signal_case%%:*}
	source_identity_status=${source_identity_signal_case#*:}
	source_identity_session=$test_root/source-identity-session-$source_identity_signal
	source_identity_marker=$test_root/source-identity-$source_identity_signal.path
	source_identity_counter=$test_root/source-identity-$source_identity_signal.count
	mkdir "$source_identity_session"
	if "$real_setsid" -w env \
		AJO_BASELINE_SOURCE_HARNESS_ACTION=start \
		AJO_BASELINE_SOURCE_HARNESS_SESSION="$source_identity_session" \
		AJO_BASELINE_SOURCE_HARNESS_PROJECT_ROOT="$PROJECT_ROOT" \
		AJO_BASELINE_SOURCE_HARNESS_COMMIT="$expected_source_commit" \
		AJO_BASELINE_SOURCE_HARNESS_TREE="$expected_source_tree" \
		AJO_TEST_REAL_STAT="$source_real_stat" \
		AJO_TEST_STAT_MATCH='.ajo-baseline-source.project.' \
		AJO_TEST_STAT_MARKER="$source_identity_marker" \
		AJO_TEST_STAT_COUNTER="$source_identity_counter" \
		AJO_TEST_STAT_OCCURRENCE=2 \
		AJO_TEST_STAT_SIGNAL="$source_identity_signal" \
		PATH="$source_identity_signal_bin:$PATH" \
		"$test_shell" "$0"; then
		observed_source_identity_status=0
	else
		observed_source_identity_status=$?
	fi
	[ "$observed_source_identity_status" -eq "$source_identity_status" ] || \
		fail "source identity transfer lost $source_identity_signal status"
	source_identity_signal_path=$(cat "$source_identity_marker") || \
		fail 'source identity signal did not record its exact path'
	[ ! -e "$source_identity_signal_path" ] && \
		[ ! -L "$source_identity_signal_path" ] || \
		fail 'source identity signal leaked its exact owned directory'
	[ ! -e "$source_identity_session" ] && \
		[ ! -L "$source_identity_session" ] || \
		fail 'source identity signal leaked its owned session'
done

if (
	start_source_case || exit 1
	case_pristine=$baseline_source_root/ajo-digitalocean-2000-01-01-0001.qcow2
	case_compressed=$case_pristine.bz2
	printf '%s\n' qcow2 > "$case_pristine"
	printf '%s\n' compressed > "$case_compressed"
	case_pristine_identity=$(baseline_artifact_file_identity "$case_pristine") || exit 2
	case_compressed_identity=$(baseline_artifact_file_identity "$case_compressed") || exit 3
	# Set by start_baseline_source in the sourced runner module.
	# shellcheck disable=SC2154
	case_destination=$baseline_original_project_root/${case_pristine##*/}
	printf '%s\n' foreign > "$case_destination"
	if publish_test_build_outputs "$case_pristine" "$case_compressed" \
		"$case_pristine_identity" "$case_compressed_identity" >/dev/null 2>&1; then
		exit 4
	fi
	[ "$(cat "$case_destination")" = foreign ] || exit 5
	rm -f -- "$case_destination"
	finish_source_case || exit 6
); then
	:
else
	fail 'pre-existing build output was not preserved create-only'
fi

if (
	start_source_case || exit 1
	case_pristine=$baseline_source_root/ajo-digitalocean-2000-01-01-0005.qcow2
	case_compressed=$case_pristine.bz2
	printf '%s\n' qcow2 > "$case_pristine"
	printf '%s\n' compressed > "$case_compressed"
	case_pristine_identity=$(baseline_artifact_file_identity "$case_pristine") || exit 2
	case_compressed_identity=$(baseline_artifact_file_identity "$case_compressed") || exit 3
	case_pristine_destination=$baseline_original_project_root/${case_pristine##*/}
	case_compressed_destination=$baseline_original_project_root/${case_compressed##*/}
	# publish_test_build_outputs invokes the overridden linker through the module.
	# shellcheck disable=SC2329
	ln() {
		command ln "$@" || return 76
		return 79
	}
	publish_test_build_outputs "$case_pristine" "$case_compressed" \
		"$case_pristine_identity" "$case_compressed_identity" || exit 4
	[ "$baseline_outputs_committed" = true ] || exit 5
	[ "$(baseline_artifact_file_identity "$case_pristine_destination")" = \
		"$case_pristine_identity" ] || exit 6
	[ "$(baseline_artifact_file_identity "$case_compressed_destination")" = \
		"$case_compressed_identity" ] || exit 7
	finish_source_case || exit 8
	rm -f -- "$case_pristine_destination" "$case_compressed_destination"
); then
	:
else
	fail 'linked output with an interrupted helper status was not reconciled'
fi

if (
	start_source_case || exit 1
	case_pristine=$baseline_source_root/ajo-digitalocean-2000-01-01-0002.qcow2
	case_compressed=$case_pristine.bz2
	printf '%s\n' qcow2 > "$case_pristine"
	printf '%s\n' compressed > "$case_compressed"
	case_pristine_identity=$(baseline_artifact_file_identity "$case_pristine") || exit 2
	case_compressed_identity=$(baseline_artifact_file_identity "$case_compressed") || exit 3
	case_pristine_destination=$baseline_original_project_root/${case_pristine##*/}
	case_compressed_destination=$baseline_original_project_root/${case_compressed##*/}
	case_link_count=0
	# publish_test_build_outputs invokes the overridden linker through the module.
	# shellcheck disable=SC2329
	ln() {
		case_link_count=$((case_link_count + 1))
		[ "$case_link_count" -ne 2 ] || return 75
		command ln "$@"
	}
	if publish_test_build_outputs "$case_pristine" "$case_compressed" \
		"$case_pristine_identity" "$case_compressed_identity" >/dev/null 2>&1; then
		exit 4
	fi
	[ ! -e "$case_pristine_destination" ] && \
		[ ! -L "$case_pristine_destination" ] || exit 5
	[ ! -e "$case_compressed_destination" ] && \
		[ ! -L "$case_compressed_destination" ] || exit 6
	finish_source_case || exit 7
); then
	:
else
	fail 'second-link failure did not roll back the first owned output'
fi

if (
	start_source_case || exit 1
	case_pristine=$baseline_source_root/ajo-digitalocean-2000-01-01-0003.qcow2
	case_compressed=$case_pristine.bz2
	printf '%s\n' qcow2 > "$case_pristine"
	printf '%s\n' compressed > "$case_compressed"
	case_pristine_identity=$(baseline_artifact_file_identity "$case_pristine") || exit 2
	case_compressed_identity=$(baseline_artifact_file_identity "$case_compressed") || exit 3
	case_pristine_destination=$baseline_original_project_root/${case_pristine##*/}
	case_link_count=0
	# publish_test_build_outputs invokes the overridden linker through the module.
	# shellcheck disable=SC2329
	ln() {
		case_link_count=$((case_link_count + 1))
		if [ "$case_link_count" -eq 2 ]; then
			rm -f -- "$case_pristine_destination" || return 76
			printf '%s\n' foreign > "$case_pristine_destination" || return 77
			return 78
		fi
		command ln "$@"
	}
	if publish_test_build_outputs "$case_pristine" "$case_compressed" \
		"$case_pristine_identity" "$case_compressed_identity" >/dev/null 2>&1; then
		exit 4
	fi
	[ "$(cat "$case_pristine_destination")" = foreign ] || exit 5
	rm -f -- "$case_pristine_destination"
	finish_source_case || exit 6
); then
	:
else
	fail 'output rollback did not preserve a replacement path'
fi

if (
	start_source_case || exit 1
	case_pristine=$baseline_source_root/ajo-digitalocean-2000-01-01-0004.qcow2
	case_compressed=$case_pristine.bz2
	printf '%s\n' qcow2 > "$case_pristine"
	printf '%s\n' compressed > "$case_compressed"
	case_pristine_identity=$(baseline_artifact_file_identity "$case_pristine") || exit 2
	case_compressed_identity=$(baseline_artifact_file_identity "$case_compressed") || exit 3
	case_pristine_destination=$baseline_original_project_root/${case_pristine##*/}
	# publish_test_build_outputs invokes the overridden linker through the module.
	# shellcheck disable=SC2329
	ln() {
		printf '%s\n' foreign > "$case_pristine_destination" || return 76
		command ln "$@"
	}
	if publish_test_build_outputs "$case_pristine" "$case_compressed" \
		"$case_pristine_identity" "$case_compressed_identity" >/dev/null 2>&1; then
		exit 4
	fi
	[ "$(cat "$case_pristine_destination")" = foreign ] || exit 5
	rm -f -- "$case_pristine_destination"
	finish_source_case || exit 6
); then
	:
else
	fail 'racing build output destination was not preserved'
fi

output_signal_bin=$test_root/output-signal-bin
mkdir "$output_signal_bin"
output_real_ln=$(command -v ln)
cat > "$output_signal_bin/ln" <<'EOF'
#!/bin/sh
"$AJO_TEST_REAL_LN" "$@" || exit $?
if [ ! -e "$AJO_TEST_LINK_SIGNAL_MARKER" ]; then
	: > "$AJO_TEST_LINK_SIGNAL_MARKER" || exit 90
	kill "-$AJO_TEST_LINK_SIGNAL" "$PPID" || exit 91
fi
EOF
chmod +x "$output_signal_bin/ln"
for output_signal_case in HUP:129 INT:130 TERM:143; do
	output_signal=${output_signal_case%%:*}
	output_signal_status=${output_signal_case#*:}
	output_signal_marker=$test_root/output-$output_signal.marker
	output_signal_pristine=$PROJECT_ROOT/ajo-digitalocean-2000-01-01-01$output_signal_status.qcow2
	output_signal_compressed=$output_signal_pristine.bz2
	if (
		start_source_case || exit 1
		# Earlier fixture state is intentionally confined to its own subshell.
		# shellcheck disable=SC2031
		output_signal_session=$test_session_dir
		# Installed as the fixture EXIT trap below.
		# shellcheck disable=SC2329
		output_signal_cleanup() {
			output_signal_exit=$?
			trap - EXIT HUP INT TERM
			cleanup_baseline_build_outputs >/dev/null 2>&1 || \
				[ "$output_signal_exit" -ne 0 ] || output_signal_exit=1
			cleanup_baseline_source >/dev/null 2>&1 || \
				[ "$output_signal_exit" -ne 0 ] || output_signal_exit=1
			rm -rf -- "$output_signal_session" >/dev/null 2>&1 || \
				[ "$output_signal_exit" -ne 0 ] || output_signal_exit=1
			exit "$output_signal_exit"
		}
		trap output_signal_cleanup EXIT
		case_pristine=$baseline_source_root/${output_signal_pristine##*/}
		case_compressed=$case_pristine.bz2
		printf '%s\n' qcow2 > "$case_pristine"
		printf '%s\n' compressed > "$case_compressed"
		case_pristine_identity=$(baseline_artifact_file_identity "$case_pristine") || exit 2
		case_compressed_identity=$(baseline_artifact_file_identity "$case_compressed") || exit 3
		# This PATH mutation is intentionally confined to the signal subshell.
		# shellcheck disable=SC2030
		PATH=$output_signal_bin:$PATH
		AJO_TEST_REAL_LN=$output_real_ln
		AJO_TEST_LINK_SIGNAL=$output_signal
		AJO_TEST_LINK_SIGNAL_MARKER=$output_signal_marker
		export PATH AJO_TEST_REAL_LN AJO_TEST_LINK_SIGNAL \
			AJO_TEST_LINK_SIGNAL_MARKER
		# Consumed by signal handling in the sourced session module.
		# shellcheck disable=SC2034
		pending_test_signal_status=
		publish_test_build_outputs "$case_pristine" "$case_compressed" \
			"$case_pristine_identity" "$case_compressed_identity"
		exit 99
	); then
		observed_output_signal_status=0
	else
		observed_output_signal_status=$?
	fi
	[ "$observed_output_signal_status" -eq "$output_signal_status" ] || \
		fail "output publication lost $output_signal status"
	[ "$(cat "$output_signal_pristine")" = qcow2 ] || \
		fail "output publication did not close pristine output under $output_signal"
	[ "$(cat "$output_signal_compressed")" = compressed ] || \
		fail "output publication did not close compressed output under $output_signal"
	rm -f -- "$output_signal_pristine" "$output_signal_compressed" \
		"$output_signal_marker"
done

cat > "$fake_bin/qemu-system-x86_64" <<'EOF'
#!/bin/sh
printf '%s\n' 'QEMU emulator version 10.0.0-test'
EOF
cat > "$fake_bin/apk" <<'EOF'
#!/bin/sh
case ${1:-}:${2:-} in
	version:-c)
		[ "$#" -gt 2 ] || exit 2
		exit 0
		;;
	version:-t)
		[ "$#" -eq 5 ] && [ "$3" = -- ] || exit 2
		[ "$4" = "$5" ] || exit 3
		printf '=\n'
		;;
	*) printf '%s\n' 'apk-tools 3.0.0-test' ;;
esac
EOF
cat > "$fake_bin/bunzip2" <<'EOF'
#!/bin/sh
for fake_argument do
	fake_input=$fake_argument
done
case $(sed -n '1p' "$fake_input") in
	matching) printf '%s\n' 'qcow2 payload' ;;
	mismatching) printf '%s\n' 'different qcow2 payload' ;;
	corrupt) exit 2 ;;
	*) exit 3 ;;
esac
EOF
cat > "$fake_bin/qemu-img" <<'EOF'
#!/bin/sh
for fake_argument do
	fake_qemu_image=$fake_argument
done
[ "${AJO_BASELINE_FAKE_REPLACE_QEMU_IMAGE:-false}" != true ] || {
	fake_qemu_replacement=$fake_qemu_image.replacement
	fake_qemu_contents=$(cat "$fake_qemu_image") || exit 4
	printf '%s\n' "$fake_qemu_contents" > "$fake_qemu_replacement" || exit 5
	mv -- "$fake_qemu_replacement" "$fake_qemu_image" || exit 6
}
[ -z "${AJO_BASELINE_QEMU_INFO_CAPTURE:-}" ] || \
	printf '%s\n' "$fake_qemu_image" > "$AJO_BASELINE_QEMU_INFO_CAPTURE"
printf '%s\n' '{' \
	'  "virtual-size": 100,' \
	'  "actual-size": 20,' \
	'  "format": "qcow2"' \
	'}'
EOF
cat > "$fake_bin/busybox" <<'EOF'
#!/bin/sh
[ "$1" = timeout ] || exit 2
shift
[ "$1" = -s ] && [ "$2" = KILL ] || exit 2
shift 2
printf '%s\n' "$1" >> "$AJO_BASELINE_HOST_TIMEOUT_LOG"
shift
"$@"
EOF
cat > "$fake_bin/ssh" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$AJO_BASELINE_SSH_ARGUMENTS"
exit 0
EOF
chmod +x "$fake_bin/qemu-system-x86_64" "$fake_bin/apk" \
	"$fake_bin/bunzip2" "$fake_bin/qemu-img" "$fake_bin/busybox" "$fake_bin/ssh"
# A prior fixture changed PATH only inside its isolated subshell.
# shellcheck disable=SC2031
original_path=$PATH
# shellcheck disable=SC2031
PATH=$fake_bin:$PATH
export PATH

AJO_BASELINE_HOST_TIMEOUT_LOG=$test_root/host-timeouts
AJO_BASELINE_SSH_ARGUMENTS=$test_root/ssh-arguments
export AJO_BASELINE_HOST_TIMEOUT_LOG AJO_BASELINE_SSH_ARGUMENTS
: > "$AJO_BASELINE_HOST_TIMEOUT_LOG"
test_ssh_private_key_file=$test_root/test-key
: > "$test_ssh_private_key_file"
run_ssh_script 2222 true 7 || fail 'host-bounded SSH script wrapper failed'
[ "$(cat "$AJO_BASELINE_HOST_TIMEOUT_LOG")" = 7 ] || \
	fail 'SSH script wrapper omitted its host-side timeout'
grep -Fqx 'ajo@127.0.0.1' "$AJO_BASELINE_SSH_ARGUMENTS" || \
	fail 'SSH script wrapper did not use the IPv4 QEMU loopback target'
if grep -Fqx 'ajo@localhost' "$AJO_BASELINE_SSH_ARGUMENTS"; then
	fail 'SSH script wrapper retained ambiguous localhost routing'
fi
if run_ssh_script 2222 true 12x >/dev/null 2>&1; then
	fail 'non-numeric host SSH timeout was accepted'
fi

validate_baseline_ports || fail 'default baseline ports were rejected'
AJO_TEST_SSH_PORT=0
if validate_baseline_ports >/dev/null 2>&1; then
	fail 'zero baseline SSH port was accepted'
fi
AJO_TEST_SSH_PORT='22,hostfwd=tcp::1-:1'
if validate_baseline_ports >/dev/null 2>&1; then
	fail 'QEMU option injection in baseline SSH port was accepted'
fi
# Read by validate_baseline_ports in the sourced runner module.
# shellcheck disable=SC2034
AJO_TEST_SSH_PORT=2222
# shellcheck disable=SC2034
AJO_TEST_HTTP_PORT=2222
if validate_baseline_ports >/dev/null 2>&1; then
	fail 'duplicate baseline test ports were accepted'
fi
unset AJO_TEST_SSH_PORT AJO_TEST_HTTP_PORT AJO_TEST_CONTAINER_PORT

regular_executable=$test_root/regular-executable
printf '%s\n' '#!/bin/sh' 'exit 0' > "$regular_executable"
chmod +x "$regular_executable"
require_regular_executable "$regular_executable" || \
	fail 'regular executable preflight rejected a regular executable'
if [ "$baseline_runner_mode_assertions" = true ]; then
	chmod -x "$regular_executable"
	if require_regular_executable "$regular_executable" >/dev/null 2>&1; then
		fail 'regular executable preflight accepted a non-executable file'
	fi
	chmod +x "$regular_executable"
fi
mkdir "$test_root/executable-directory"
if require_regular_executable "$test_root/executable-directory" >/dev/null 2>&1; then
	fail 'regular executable preflight accepted a directory'
fi
if ln -s "$regular_executable" "$test_root/executable-symlink" 2>/dev/null && \
	[ -L "$test_root/executable-symlink" ]; then
	if require_regular_executable "$test_root/executable-symlink" >/dev/null 2>&1; then
		fail 'regular executable preflight accepted a symlink'
	fi
fi

test_session_dir=$test_root/artifact-session
mkdir "$test_session_dir"
artifact_source=$test_root/matching.qcow2.bz2
artifact_pristine=$test_root/matching.qcow2
printf '%s\n' matching > "$artifact_source"
printf '%s\n' 'qcow2 payload' > "$artifact_pristine"
AJO_BASELINE_QEMU_INFO_CAPTURE=$test_root/qemu-info-image
export AJO_BASELINE_QEMU_INFO_CAPTURE
capture_artifact_metrics "$artifact_source" "$artifact_pristine" || \
	fail 'matching compressed and pristine images were rejected'
[ "$baseline_source_encoding" = bzip2 ] || \
	fail 'baseline recorded the wrong source encoding'
[ "$baseline_source_bytes" -eq 9 ] || \
	fail 'baseline recorded the wrong compressed source size'
[ "$baseline_source_sha256" = \
	eac85306225732ae3093a4299d128f4f8aff5d1beae04fa0657474c8fc69269a ] || \
	fail 'baseline recorded the wrong compressed source digest'
[ "$baseline_qcow2_bytes" -eq 14 ] || \
	fail 'baseline recorded the wrong qcow2 file size'
[ "$baseline_allocated_bytes" -eq 20 ] || \
	fail 'baseline confused qcow2 allocated size'
[ "$baseline_virtual_bytes" -eq 100 ] || \
	fail 'baseline confused qcow2 virtual size'
[ "$baseline_qcow2_sha256" = \
	9cc21b31a47809103497b89199e472a528a56dffe96a8d58e783c473d87058fb ] || \
	fail 'baseline recorded the wrong qcow2 digest'
[ "$baseline_qcow2" = "$test_session_dir/baseline.qcow2" ] || \
	fail 'baseline did not select the decompressed artifact for QEMU'
cmp "$baseline_qcow2" "$artifact_pristine" >/dev/null 2>&1 || \
	fail 'baseline decompression changed the qcow2 payload'
[ "$(sed -n '1p' "$AJO_BASELINE_QEMU_INFO_CAPTURE")" = "$artifact_pristine" ] || \
	fail 'baseline measured allocated size on the decompressed boot copy'

artifact_source_symlink=$test_root/source-symlink.qcow2.bz2
artifact_pristine_symlink=$test_root/pristine-symlink.qcow2
ln -s "$artifact_source" "$artifact_source_symlink" || \
	fail 'cannot create compressed-image symlink fixture'
if capture_artifact_metrics "$artifact_source_symlink" "$artifact_pristine" \
	>/dev/null 2>&1; then
	fail 'compressed-image symlink was accepted for measurement'
fi
ln -s "$artifact_pristine" "$artifact_pristine_symlink" || \
	fail 'cannot create pristine-image symlink fixture'
if capture_artifact_metrics "$artifact_source" "$artifact_pristine_symlink" \
	>/dev/null 2>&1; then
	fail 'pristine-image symlink was accepted for measurement'
fi
rm -f -- "$artifact_source_symlink" "$artifact_pristine_symlink"

AJO_BASELINE_FAKE_REPLACE_QEMU_IMAGE=true
export AJO_BASELINE_FAKE_REPLACE_QEMU_IMAGE
if capture_artifact_metrics "$artifact_source" "$artifact_pristine" \
	>/dev/null 2>&1; then
	fail 'pristine image replacement during qemu-img inspection was accepted'
fi
unset AJO_BASELINE_FAKE_REPLACE_QEMU_IMAGE

printf '%s\n' mismatching > "$artifact_source"
if capture_artifact_metrics "$artifact_source" "$artifact_pristine" >/dev/null 2>&1; then
	fail 'mismatching compressed and pristine images were accepted'
fi
printf '%s\n' corrupt > "$artifact_source"
if capture_artifact_metrics "$artifact_source" "$artifact_pristine" >/dev/null 2>&1; then
	fail 'corrupt compressed image was accepted'
fi

resource_snapshot=$test_root/build-resources.tsv
resource_make_stage=/tmp/make.ajo-baseline-resource.$$
resource_tmp_stage=/tmp/tmp.ajo-baseline-resource.$$
# This fixture exercises only owned /tmp entries; NBD states have dedicated
# adapters and cases immediately below.
# capture_build_resource_snapshot invokes this adapter through the sourced runner.
# shellcheck disable=SC2329
baseline_nbd_devices() {
	:
}
for resource_stage in "$resource_make_stage" "$resource_tmp_stage"; do
	[ ! -e "$resource_stage" ] && [ ! -L "$resource_stage" ] || \
		fail 'build resource fixture path already exists'
done
mkdir -m 0700 -- "$resource_make_stage"
resource_make_stage_identity=$(baseline_artifact_directory_identity \
	"$resource_make_stage") || fail 'cannot identify make residue fixture'
(umask 077; set -C; : > "$resource_tmp_stage") 2>/dev/null || \
	fail 'cannot create tmp setup residue fixture'
resource_tmp_stage_identity=$(baseline_artifact_file_identity \
	"$resource_tmp_stage") || fail 'cannot identify tmp setup residue fixture'
capture_build_resource_snapshot "$resource_snapshot" || \
	fail 'build resource snapshot failed'
grep -Fqx "$(printf 'entry\t%s\tdirectory:%s' \
	"$resource_make_stage" "$resource_make_stage_identity")" \
	"$resource_snapshot" || fail 'build resource snapshot omitted make staging identity'
grep -Fqx "$(printf 'entry\t%s\tregular:%s' \
	"$resource_tmp_stage" "$resource_tmp_stage_identity")" \
	"$resource_snapshot" || fail 'build resource snapshot omitted tmp setup identity'
rmdir -- "$resource_make_stage"
rm -f -- "$resource_tmp_stage"
resource_make_stage=
resource_make_stage_identity=
resource_tmp_stage=
resource_tmp_stage_identity=

baseline_test_nbd_mode=
baseline_test_nbd_size_read_count=0
baseline_test_nbd_pid_read_count=0
baseline_nbd_sys_root=$test_root/nbd-sys
mkdir -p "$baseline_nbd_sys_root/nbd0"
[ "$(baseline_nbd_device_suffix /dev/nbd0)" = 0 ] || \
	fail 'base NBD device name was rejected'
for partition_nbd_device in /dev/nbd0p1 /dev/nbd1p16 /dev/nbd /dev/sda; do
	if baseline_nbd_device_suffix "$partition_nbd_device" >/dev/null 2>&1; then
		fail "non-base NBD device was accepted: $partition_nbd_device"
	fi
done
# capture_build_resource_snapshot invokes this adapter through the sourced runner.
# shellcheck disable=SC2329
baseline_nbd_devices() {
	printf '%s\n' /dev/nbd0
}
# baseline_observe_nbd_state invokes this adapter through the sourced runner.
# shellcheck disable=SC2329
baseline_read_nbd_size() {
	[ "$1" = /dev/nbd0 ] || return 1
	baseline_test_nbd_size_read_count=$((baseline_test_nbd_size_read_count + 1))
	# The sourced snapshot helper consumes every branch, including invalid fixtures.
	# shellcheck disable=SC2034
	case $baseline_test_nbd_mode in
		free|size-zero-pid-present) baseline_nbd_read_size=0 ;;
		connected|size-positive-pid-absent|pid-state-transition|pid-value-transition|pid-invalid|pid-read-error)
			baseline_nbd_read_size=4096
			;;
		size-transition)
			if [ "$baseline_test_nbd_size_read_count" -eq 1 ]; then
				baseline_nbd_read_size=4096
			else
				baseline_nbd_read_size=8192
			fi
			;;
		size-invalid)
			baseline_nbd_read_size=invalid
			;;
		size-read-error) return 1 ;;
		*) return 1 ;;
	esac
}
# baseline_observe_nbd_state invokes this adapter through the sourced runner.
# shellcheck disable=SC2329
baseline_read_nbd_pid_state() {
	[ "$1" = 0 ] || return 1
	baseline_test_nbd_pid_read_count=$((baseline_test_nbd_pid_read_count + 1))
	baseline_nbd_read_pid=
	# The sourced snapshot helper consumes every branch, including invalid fixtures.
	# shellcheck disable=SC2034
	case $baseline_test_nbd_mode in
		free|size-positive-pid-absent)
			baseline_nbd_read_pid_state=absent
			;;
		connected|size-zero-pid-present|size-transition|size-invalid|size-read-error)
			baseline_nbd_read_pid_state=present
			baseline_nbd_read_pid=7007
			;;
		pid-state-transition)
			if [ "$baseline_test_nbd_pid_read_count" -eq 1 ]; then
				baseline_nbd_read_pid_state=absent
			else
				baseline_nbd_read_pid_state=present
				baseline_nbd_read_pid=7007
			fi
			;;
		pid-value-transition)
			baseline_nbd_read_pid_state=present
			if [ "$baseline_test_nbd_pid_read_count" -eq 1 ]; then
				baseline_nbd_read_pid=7007
			else
				baseline_nbd_read_pid=7008
			fi
			;;
		pid-invalid)
			baseline_nbd_read_pid_state=present
			baseline_nbd_read_pid=invalid
			;;
		pid-read-error) return 1 ;;
		*) return 1 ;;
	esac
}

baseline_test_nbd_mode=free
baseline_test_nbd_size_read_count=0
baseline_test_nbd_pid_read_count=0
free_nbd_snapshot=$test_root/nbd-free.tsv
capture_build_resource_snapshot "$free_nbd_snapshot" || \
	fail 'stable 0/0 NBD snapshot was rejected'
if grep -q '^nbd	' "$free_nbd_snapshot"; then
	fail 'stable 0/0 NBD snapshot recorded a connected device'
fi

baseline_test_nbd_mode=connected
baseline_test_nbd_size_read_count=0
baseline_test_nbd_pid_read_count=0
connected_nbd_snapshot=$test_root/nbd-connected.tsv
capture_build_resource_snapshot "$connected_nbd_snapshot" || \
	fail 'stable positive NBD snapshot was rejected'
grep -Fqx 'nbd	/dev/nbd0	4096:7007' "$connected_nbd_snapshot" || \
	fail 'stable positive NBD snapshot omitted its owner'

for ambiguous_nbd_snapshot_mode in \
	size-zero-pid-present \
	size-positive-pid-absent \
	size-transition \
	pid-state-transition \
	pid-value-transition \
	size-invalid \
	size-read-error \
	pid-invalid \
	pid-read-error
do
	baseline_test_nbd_mode=$ambiguous_nbd_snapshot_mode
	baseline_test_nbd_size_read_count=0
	baseline_test_nbd_pid_read_count=0
	ambiguous_nbd_snapshot=$test_root/nbd-$ambiguous_nbd_snapshot_mode.tsv
	if capture_build_resource_snapshot "$ambiguous_nbd_snapshot" \
		>/dev/null 2>&1; then
		fail "$ambiguous_nbd_snapshot_mode NBD snapshot was accepted"
	fi
	[ ! -e "$ambiguous_nbd_snapshot" ] || \
		fail "$ambiguous_nbd_snapshot_mode published a false clean snapshot"
done

mv "$baseline_nbd_sys_root/nbd0" "$baseline_nbd_sys_root/nbd0.missing"
baseline_test_nbd_mode=free
baseline_test_nbd_size_read_count=0
baseline_test_nbd_pid_read_count=0
if capture_build_resource_snapshot "$test_root/nbd-missing-sysfs.tsv" \
	>/dev/null 2>&1; then
	fail 'missing NBD sysfs device was accepted as free'
fi
mv "$baseline_nbd_sys_root/nbd0.missing" "$baseline_nbd_sys_root/nbd0"


# Restore production inspection adapters before exercising the full runner.
# shellcheck disable=SC1090,SC1091
. "$test_dir/baseline-run.sh"

# The orchestration fixture below tests gate ordering and evidence with its
# tracked fake check; the real root boundary is exercised above. Install this
# override after reloading the production inspection adapters.
run_baseline_repository_gate() { "$PROJECT_ROOT/check.sh"; }

real_git=$(command -v git) || fail 'cannot locate Git for checkout trust tests'
git() {
	if [ "${AJO_BASELINE_ENFORCE_SAFE_GIT:-false}" = true ]; then
		safe_git_config_count=0
		safe_git_original_checkout=false
		safe_git_expected_argument=
		for safe_git_argument do
			case $safe_git_expected_argument in
				config)
					[ "$safe_git_argument" = \
						"safe.directory=$AJO_BASELINE_EXPECTED_SAFE_GIT_ROOT" ] && \
						safe_git_config_count=$((safe_git_config_count + 1))
					safe_git_expected_argument=
					continue
					;;
				directory)
					[ "$safe_git_argument" != \
						"$AJO_BASELINE_EXPECTED_SAFE_GIT_ROOT" ] || \
						safe_git_original_checkout=true
					safe_git_expected_argument=
					continue
					;;
			esac
			case $safe_git_argument in
				-c) safe_git_expected_argument=config ;;
				-C) safe_git_expected_argument=directory ;;
			esac
		done
		[ -z "$safe_git_expected_argument" ] || return 91
		if [ "$safe_git_original_checkout" = true ]; then
			[ "$safe_git_config_count" -eq 1 ] && \
				[ "${GIT_CONFIG_NOSYSTEM:-}" = 1 ] && \
				[ "${GIT_CONFIG_GLOBAL:-}" = /dev/null ] || return 92
			printf 'trusted\n' >> "$AJO_BASELINE_SAFE_GIT_LOG" || return 93
		fi
	fi
	"$real_git" "$@"
}

bootstrap_clock=$test_root/bootstrap-clock
bootstrap_timeouts=$test_root/bootstrap-timeouts
bootstrap_attempts=$test_root/bootstrap-attempts
printf '1000\n4000\n4000\n4500\n' > "$bootstrap_clock"
: > "$bootstrap_timeouts"
: > "$bootstrap_attempts"
# wait_for_bootstrap invokes this deterministic clock through the sourced module.
# shellcheck disable=SC2329
monotonic_ms() {
	IFS= read -r bootstrap_now < "$bootstrap_clock" || return 1
	tail -n +2 "$bootstrap_clock" > "$bootstrap_clock.next" || return 1
	mv "$bootstrap_clock.next" "$bootstrap_clock" || return 1
	printf '%s\n' "$bootstrap_now"
}
# wait_for_bootstrap invokes this SSH adapter through the sourced module.
# shellcheck disable=SC2329
run_ssh_command() {
	printf '%s\n' "$3" >> "$bootstrap_timeouts"
	bootstrap_attempt_count=$(awk 'END { print NR + 0 }' "$bootstrap_attempts")
	printf '%s\n' attempt >> "$bootstrap_attempts"
	[ "$bootstrap_attempt_count" -ge 1 ]
}
sleep() { :; }
wait_for_bootstrap 2222 5 1000 || fail 'bounded bootstrap readiness was rejected'
[ "$(cat "$bootstrap_timeouts")" = '5
2' ] || fail 'bootstrap readiness did not cap probes to its remaining budget'
[ "$baseline_bootstrap_duration_ms" -eq 3500 ] || \
	fail 'bootstrap readiness recorded the wrong completion duration'
if wait_for_bootstrap 2222 0 1000 || wait_for_bootstrap 2222 bad 1000 || \
	wait_for_bootstrap 2222 12x 1000 || wait_for_bootstrap 2222 1 1000x || \
	wait_for_bootstrap 2222 3601 1000; then
	fail 'invalid bootstrap readiness budget was accepted'
fi

inventory_order=$test_root/inventory-order
prepare_artifact_work_fixture "$test_root/inventory-artifact"
: > "$inventory_order"
# capture_guest_inventory invokes this adapter through the sourced module.
# shellcheck disable=SC2329
run_ssh_script() {
	printf '%s\n' "$2" >> "$inventory_order"
	case $2 in
		*'-- processes')
			printf 'schema\tajo.baseline.processes.v2\n'
			printf 'pid\tppid\tname\trss_kib\tdisposition\treason\n'
			printf '1\t0\tinit\t64\tsampled\tidle\n'
			printf '2\t1\tash\t8\texcluded\tcollector\n'
			printf 'sampled_count\t1\n'
			printf 'skipped_count\t0\n'
			printf 'rss_sum_kib\t64\n'
			printf 'excluded_count\t1\n'
			printf 'excluded_rss_sum_kib\t8\n'
			;;
		*'-- host --format text')
			printf '%s\n' 'schema=ajo.metrics.host.v2' \
				'alpine_release_file_status=absent' 'alpine_release=' \
				'memory_total_kib=524288'
			;;
		*'-- filesystem')
			printf 'schema\tajo.baseline.filesystem.v1\n'
			printf 'total_kib\t100\nused_kib\t40\navailable_kib\t50\nreserved_kib\t10\n'
			;;
		*'-- packages')
			printf 'schema\tajo.baseline.packages.v1\n'
			printf 'name\tversion\tinstalled_bytes\tdirect_dependencies\tprovided_capabilities\n'
			printf 'musl\t1.0-r0\t512\t\t\n'
			printf 'nginx\t1.0-r0\t1024\tmusl\tcmd:nginx=1.0\n'
			;;
		*'-- package-closures')
			printf 'schema\tajo.baseline.package-closures.v1\n'
			printf 'name\tversion\tinstalled_bytes\tresolved_dependencies\tdependency_closure_count\tdependency_closure_installed_bytes\n'
			printf 'musl\t1.0-r0\t512\t\t0\t0\n'
			printf 'nginx\t1.0-r0\t1024\tmusl\t1\t512\n'
			;;
		*'-- services')
			printf 'schema\tajo.baseline.services.v1\n'
			printf 'runlevel_link_count\t1\nenabled_service_count\t1\nstarted_service_count\t1\n'
			;;
		*'-- world') printf '%s\n' nginx ;;
		*) return 1 ;;
	esac
}
capture_guest_inventory 2222 || fail 'ordered guest inventory capture failed'
[ "$baseline_guest_memory_total_kib" -eq 524288 ] || \
	fail 'guest inventory recorded the wrong memory total'
[ "$baseline_filesystem_total_kib:$baseline_filesystem_used_kib:$baseline_filesystem_available_kib:$baseline_filesystem_reserved_kib" = \
	100:40:50:10 ] || fail 'guest inventory confused filesystem totals'
[ "$baseline_package_count:$baseline_package_installed_bytes" = 2:1536 ] || \
	fail 'guest inventory confused package totals'
[ "$baseline_process_sampled:$baseline_process_skipped:$baseline_process_rss_sum_kib:$baseline_process_excluded_count:$baseline_process_excluded_rss_sum_kib" = \
	1:0:64:1:8 ] || fail 'guest inventory confused process totals'
[ "$baseline_openrc_runlevel_link_count:$baseline_openrc_enabled_service_count:$baseline_openrc_started_service_count" = \
	1:1:1 ] || fail 'guest inventory confused OpenRC totals'
IFS= read -r first_inventory_probe < "$inventory_order" || \
	fail 'guest inventory did not record a probe'
case $first_inventory_probe in
	*'-- processes') ;;
	*) fail 'guest process inventory did not run immediately after quiescence' ;;
esac
rm -rf -- "$baseline_artifact_work_dir"
baseline_artifact_work_dir=
# Reset module state consumed by the sourced artifact helpers.
# shellcheck disable=SC2034
baseline_artifact_work_identity=

validate_provider() {
	[ "$1" = digitalocean ] || exit 2
}

require_root() { :; }
check_dependencies() {
	require_commands ip php qemu-img qemu-system-x86_64 ssh ssh-keygen wget
}
require_commands() {
	[ -z "${AJO_BASELINE_REQUIRED_COMMANDS_CAPTURE:-}" ] || \
		printf '%s\n' "$@" >> "$AJO_BASELINE_REQUIRED_COMMANDS_CAPTURE"
	[ -z "${AJO_BASELINE_FAKE_MISSING_COMMAND:-}" ] && return 0
	for required_command do
		[ "$required_command" != "$AJO_BASELINE_FAKE_MISSING_COMMAND" ] || {
			error "Missing required dependencies: $required_command"
			exit 1
		}
	done
}
require_regular_executable() {
	[ -z "${AJO_BASELINE_REQUIRED_EXECUTABLE_CAPTURE:-}" ] || \
		printf '%s\n' "$1" > "$AJO_BASELINE_REQUIRED_EXECUTABLE_CAPTURE"
	[ "${AJO_BASELINE_FAKE_APK_STATIC_MISSING:-false}" != true ] || {
		error "Required executable is missing or unsafe: $1"
		exit 1
	}
}
# cmd_baseline invokes this deterministic clock through the sourced module.
# shellcheck disable=SC2329
monotonic_ms() { printf '%s\n' 1000; }
# The full-runner fixture is unprivileged; production NBD inspection has its
# own state matrix above and the real baseline runs after require_root.
# shellcheck disable=SC2329
baseline_nbd_devices() { :; }

start_test_session() {
	[ -z "${AJO_BASELINE_SESSION_MARKER:-}" ] || \
		: > "$AJO_BASELINE_SESSION_MARKER"
	test_session_dir=$test_root/session
	mkdir -p "$test_session_dir"
	test_ssh_private_key_file=$test_session_dir/id_ed25519
	printf '%s\n' key > "$test_ssh_private_key_file"
}

setup_metadata_network() { METADATA_ALIAS_CREATED=true; }
remove_metadata_network() {
	[ "${AJO_BASELINE_FAKE_NETWORK_CLEANUP_FAIL:-false}" != true ] || return 1
	METADATA_ALIAS_CREATED=false
}
start_metadata_service() {
	printf '%s\n' metadata > "$test_session_dir/metadata.log"
	PHP_PID=222
}
test_metadata_service() { :; }
prepare_image() {
	printf '%s\n' "$test_session_dir/test.img"
}
start_vm() {
	[ "${AJO_TEST_MEMORY:-}" = 512 ] || return 97
	[ "${AJO_TEST_CORES:-}" = 1 ] || return 98
	printf '%s\n' qemu > "$test_session_dir/qemu.log"
	QEMU_PID=111
}
wait_for_ssh() { :; }
wait_for_bootstrap() {
	baseline_bootstrap_duration_ms=1
}
# Read by cleanup_test_run in the sourced harness.
# shellcheck disable=SC2034
stop_test_session_process() { test_process_stop_result=pass; }
remove_test_session() {
	[ "${AJO_BASELINE_FAKE_SESSION_CLEANUP_FAIL:-false}" != true ] || return 1
	rm -rf -- "$test_session_dir"
	test_session_dir=
	test_ssh_private_key_file=
}

capture_artifact_metrics() {
	baseline_source_encoding=bzip2
	baseline_source_bytes=10
	baseline_source_sha256=$(baseline_artifact_sha256 "$1") || return 1
	baseline_qcow2_bytes=20
	baseline_allocated_bytes=15
	baseline_virtual_bytes=${AJO_BASELINE_FAKE_VIRTUAL_BYTES:-100}
	baseline_qcow2_sha256=$(baseline_artifact_sha256 "$2") || return 1
	baseline_qcow2=$2
}

capture_guest_inventory() {
	AJO_BASELINE_FAKE_ALPINE_RELEASE_STATUS=absent \
		"$PROJECT_ROOT/measure.sh" host --format text > \
		"$baseline_artifact_work_dir/host.txt"
	baseline_guest_memory_total_kib=524288
	if [ "${AJO_BASELINE_FAKE_PROCESS_SKIPPED:-false}" = true ]; then
		fake_process_skipped=1
	else
		fake_process_skipped=0
	fi
	{
		printf 'schema\tajo.baseline.filesystem.v1\n'
		printf 'total_kib\t100\n'
		printf 'used_kib\t40\n'
		printf 'available_kib\t50\n'
		printf 'reserved_kib\t10\n'
	} > "$baseline_artifact_work_dir/filesystem.tsv"
	{
		printf 'schema\tajo.baseline.packages.v1\n'
		printf 'name\tversion\tinstalled_bytes\tdirect_dependencies\tprovided_capabilities\n'
		printf 'musl\t1.0-r0\t512\t\t\n'
		printf 'nginx\t1.0-r0\t1024\tmusl\tcmd:nginx=1.0\n'
	} > "$baseline_artifact_work_dir/packages.tsv"
	{
		printf 'schema\tajo.baseline.package-closures.v1\n'
		printf 'name\tversion\tinstalled_bytes\tresolved_dependencies\tdependency_closure_count\tdependency_closure_installed_bytes\n'
		printf 'musl\t1.0-r0\t512\t\t0\t0\n'
		printf 'nginx\t1.0-r0\t1024\tmusl\t1\t512\n'
	} > "$baseline_artifact_work_dir/package-closures.tsv"
	{
		printf 'schema\tajo.baseline.processes.v2\n'
		printf 'pid\tppid\tname\trss_kib\tdisposition\treason\n'
		printf '1\t0\tinit\t64\tsampled\tidle\n'
		printf '2\t1\tash\t8\texcluded\tcollector\n'
		if [ "$fake_process_skipped" -eq 1 ]; then
			printf '3\tunavailable\tunavailable\tunavailable\tskipped\tunavailable\n'
		fi
		printf 'sampled_count\t1\n'
		printf 'skipped_count\t%s\n' "$fake_process_skipped"
		printf 'rss_sum_kib\t64\n'
		printf 'excluded_count\t1\n'
		printf 'excluded_rss_sum_kib\t8\n'
	} > "$baseline_artifact_work_dir/processes.tsv"
	{
		printf 'schema\tajo.baseline.services.v1\n'
		printf 'runlevel\tservice\tenabled\tstarted\n'
		printf 'default\tnginx\ttrue\ttrue\n'
		printf 'runlevel_link_count\t1\n'
		printf 'enabled_service_count\t1\n'
		printf 'started_service_count\t1\n'
	} > "$baseline_artifact_work_dir/services.tsv"
	printf '%s\n' nginx > "$baseline_artifact_work_dir/world.txt"
	baseline_filesystem_total_kib=100
	baseline_filesystem_used_kib=40
	baseline_filesystem_available_kib=50
	baseline_filesystem_reserved_kib=10
	baseline_package_count=2
	baseline_package_installed_bytes=1536
	baseline_process_sampled=1
	baseline_process_skipped=$fake_process_skipped
	baseline_process_rss_sum_kib=64
	baseline_process_excluded_count=1
	baseline_process_excluded_rss_sum_kib=8
	baseline_openrc_runlevel_link_count=1
	baseline_openrc_enabled_service_count=1
	baseline_openrc_started_service_count=1
}

wait_for_guest_quiescence() { :; }

capture_podman_baseline() {
	baseline_container_digest=sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
	baseline_resolved_container_digest=$baseline_container_digest
	baseline_container_reference=docker.io/library/alpine@$baseline_container_digest
	baseline_podman_pull_timeout_seconds=600
	baseline_podman_start_timeout_seconds=120
	baseline_podman_pull_status=pass
	baseline_podman_start_status=pass
	baseline_podman_pull_duration_ms=${AJO_BASELINE_FAKE_PODMAN_PULL_DURATION_MS:-10}
	baseline_podman_start_duration_ms=5
	printf '%s\n' pull > "$baseline_artifact_work_dir/podman-pull.txt"
	printf '%s\n' start > "$baseline_artifact_work_dir/podman-start.txt"
	{
		printf 'schema\tajo.baseline.workload.v1\n'
		printf 'reference\t%s\n' "$baseline_container_reference"
		printf 'expected_digest\t%s\n' "$baseline_container_digest"
		printf 'resolved_digest\t%s\n' "$baseline_resolved_container_digest"
		printf 'pull_timeout_seconds\t600\n'
		printf 'pull_status\tpass\n'
		printf 'pull_duration_ms\t%s\n' "$baseline_podman_pull_duration_ms"
		printf 'start_timeout_seconds\t120\n'
		printf 'start_status\tpass\n'
		printf 'start_duration_ms\t5\n'
	} > "$baseline_artifact_work_dir/workload.tsv"
}

capture_nginx_baseline() {
	baseline_nginx_active=true
	baseline_nginx_probe_status=pass
	baseline_nginx_requests=100
	baseline_nginx_timeout_seconds=60
	baseline_nginx_total_ms=100
	baseline_nginx_mean_us=1000
	baseline_nginx_requests_per_second=1000
	printf '%s\n' 'real 0.10' 'user 0.00' 'sys 0.01' > \
		"$baseline_artifact_work_dir/nginx-time.txt"
	[ "${AJO_BASELINE_FAKE_VERIFIER_EXTRA:-false}" != true ] || \
		printf '%s\n' unexpected > "$baseline_artifact_work_dir/unexpected.txt"
}

# These globals are consumed by lifecycle helpers in the sourced runner module.
# shellcheck disable=SC2034
QEMU_PID=
# shellcheck disable=SC2034
PHP_PID=
# shellcheck disable=SC2034
METADATA_ALIAS_CREATED=false

preflight_commands_capture=$test_root/preflight-commands
preflight_commands_expected=$test_root/preflight-commands-expected
preflight_executable_capture=$test_root/preflight-executable
preflight_session_marker=$test_root/preflight-session
preflight_build_marker=$test_root/preflight-build
cat > "$preflight_commands_expected" <<'EOF'
ip
php
qemu-img
qemu-system-x86_64
ssh
ssh-keygen
wget
ash
apk
awk
base64
basename
blkid
blockdev
bzip2
bunzip2
busybox
cat
chmod
chroot
cmp
cp
date
dd
df
env
grep
git
head
id
ln
mkdir
mkfs.ext4
mkfs.vfat
mktemp
mount
mv
partx
qemu-nbd
rm
rmdir
sed
setpriv
sfdisk
sha256sum
shellcheck
sleep
sort
stat
sync
tar
tr
umount
EOF
: > "$preflight_commands_capture"
if (
	AJO_BASELINE_REQUIRED_COMMANDS_CAPTURE="$preflight_commands_capture"
	AJO_BASELINE_FAKE_MISSING_COMMAND='df'
	AJO_BASELINE_SESSION_MARKER="$preflight_session_marker"
	AJO_BASELINE_FAKE_BUILD_MARKER="$preflight_build_marker"
	export AJO_BASELINE_REQUIRED_COMMANDS_CAPTURE \
		AJO_BASELINE_FAKE_MISSING_COMMAND AJO_BASELINE_SESSION_MARKER \
		AJO_BASELINE_FAKE_BUILD_MARKER
	cmd_baseline digitalocean --output "$test_root/preflight-command-artifact"
); then
	fail 'missing df passed baseline preflight'
fi
cmp "$preflight_commands_expected" "$preflight_commands_capture" >/dev/null 2>&1 || \
	fail 'baseline command preflight does not match the DigitalOcean pipeline'
[ ! -e "$preflight_session_marker" ] || \
	fail 'missing df was rejected after starting a session'
[ ! -e "$preflight_build_marker" ] || \
	fail 'missing df was rejected after starting the build'

rm -f -- "$preflight_session_marker" "$preflight_build_marker"
if (
	AJO_BASELINE_REQUIRED_EXECUTABLE_CAPTURE=$preflight_executable_capture
	AJO_BASELINE_FAKE_APK_STATIC_MISSING=true
	AJO_BASELINE_SESSION_MARKER=$preflight_session_marker
	AJO_BASELINE_FAKE_BUILD_MARKER=$preflight_build_marker
	export AJO_BASELINE_REQUIRED_EXECUTABLE_CAPTURE \
		AJO_BASELINE_FAKE_APK_STATIC_MISSING AJO_BASELINE_SESSION_MARKER \
		AJO_BASELINE_FAKE_BUILD_MARKER
	cmd_baseline digitalocean --output "$test_root/preflight-apk-static-artifact"
); then
	fail 'missing /sbin/apk.static passed baseline preflight'
fi
[ "$(cat "$preflight_executable_capture")" = /sbin/apk.static ] || \
	fail 'baseline did not validate the exact /sbin/apk.static path'
[ ! -e "$preflight_session_marker" ] || \
	fail 'missing /sbin/apk.static was rejected after starting a session'
[ ! -e "$preflight_build_marker" ] || \
	fail 'missing /sbin/apk.static was rejected after starting the build'

printf '%s\n' dirty >> "$PROJECT_ROOT/measure.sh"
if (
	AJO_BASELINE_SESSION_MARKER=$preflight_session_marker
	AJO_BASELINE_FAKE_BUILD_MARKER=$preflight_build_marker
	export AJO_BASELINE_SESSION_MARKER AJO_BASELINE_FAKE_BUILD_MARKER
	cmd_baseline digitalocean --output "$test_root/dirty-checkout-artifact"
); then
	fail 'dirty baseline source checkout passed preflight'
fi
[ ! -e "$preflight_session_marker" ] || \
	fail 'dirty checkout was rejected after starting a session'
[ ! -e "$preflight_build_marker" ] || \
	fail 'dirty checkout was rejected after starting the build'
git -C "$PROJECT_ROOT" checkout -q -- measure.sh || \
	fail 'cannot restore dirty source fixture'

repository_gate_artifact=$test_root/repository-gate-artifact
repository_gate_marker=$test_root/repository-gate-marker
rm -f -- "$preflight_build_marker" "$repository_gate_marker"
AJO_BASELINE_FAKE_CHECK_FAIL=true
AJO_BASELINE_FAKE_CHECK_MARKER=$repository_gate_marker
AJO_BASELINE_FAKE_BUILD_MARKER=$preflight_build_marker
export AJO_BASELINE_FAKE_CHECK_FAIL AJO_BASELINE_FAKE_CHECK_MARKER \
	AJO_BASELINE_FAKE_BUILD_MARKER
if (cmd_baseline digitalocean --output "$repository_gate_artifact"); then
	fail 'failing repository gate returned baseline success'
fi
grep -Fqx 'failure_stage	repository_gate' \
	"$repository_gate_artifact/manifest.tsv" || \
	fail 'failing repository gate recorded the wrong failure stage'
grep -Fqx 'repository_gate_status	fail' \
	"$repository_gate_artifact/manifest.tsv" || \
	fail 'failing repository gate omitted its status'
if [ ! -e "$repository_gate_marker" ]; then
	while IFS= read -r repository_gate_diagnostic || \
		[ -n "$repository_gate_diagnostic" ]; do
		printf '[ajo] [error] repository gate fixture: %s\n' \
			"$repository_gate_diagnostic" >&2
	done < "$repository_gate_artifact/repository-check.stderr"
	fail 'failing repository gate fixture did not run'
fi
[ ! -e "$preflight_build_marker" ] || \
	fail 'failing repository gate started the image build'
unset AJO_BASELINE_FAKE_CHECK_FAIL AJO_BASELINE_FAKE_CHECK_MARKER \
	AJO_BASELINE_FAKE_BUILD_MARKER

builder_release_artifact=$test_root/builder-release-artifact
rm -f -- "$preflight_build_marker"
if (
	AJO_BASELINE_FAKE_ALPINE_RELEASE_STATUS=absent
	AJO_BASELINE_FAKE_BUILD_MARKER=$preflight_build_marker
	export AJO_BASELINE_FAKE_ALPINE_RELEASE_STATUS AJO_BASELINE_FAKE_BUILD_MARKER
	cmd_baseline digitalocean --output "$builder_release_artifact"
); then
	fail 'builder without an Alpine release marker returned success'
fi
grep -Fqx "$(printf 'failure_stage\tbuilder_tools')" \
	"$builder_release_artifact/manifest.tsv" || \
	fail 'absent builder Alpine release did not fail builder tool validation'
grep -Fqx "$(printf 'builder_metrics_status\tpass')" \
	"$builder_release_artifact/manifest.tsv" || \
	fail 'absent builder Alpine release did not preserve captured host evidence'
[ ! -e "$preflight_build_marker" ] || \
	fail 'absent builder Alpine release was rejected after starting the build'

original_mutation_artifact=$test_root/original-mutation-artifact
AJO_BASELINE_FAKE_ORIGINAL_MUTATION_PATH=$PROJECT_ROOT/measure.sh
safe_git_log=$test_root/safe-git-calls
: > "$safe_git_log"
AJO_BASELINE_EXPECTED_SAFE_GIT_ROOT=$PROJECT_ROOT
AJO_BASELINE_SAFE_GIT_LOG=$safe_git_log
AJO_BASELINE_ENFORCE_SAFE_GIT=true
export AJO_BASELINE_FAKE_ORIGINAL_MUTATION_PATH \
	AJO_BASELINE_EXPECTED_SAFE_GIT_ROOT AJO_BASELINE_SAFE_GIT_LOG \
	AJO_BASELINE_ENFORCE_SAFE_GIT
if ! (cmd_baseline digitalocean --output "$original_mutation_artifact"); then
	fail 'original checkout mutation affected immutable baseline input'
fi
AJO_BASELINE_ENFORCE_SAFE_GIT=false
export AJO_BASELINE_ENFORCE_SAFE_GIT
[ "$(awk 'END { print NR + 0 }' "$safe_git_log")" -eq 5 ] || \
	fail 'baseline did not scope all five original-checkout Git calls'
grep -Fqx "$(printf 'source_tree\t%s' "$expected_source_tree")" \
	"$original_mutation_artifact/manifest.tsv" || \
	fail 'original mutation baseline recorded the wrong source tree'
grep -Fqx "$(printf 'source_tree_status\tpass')" \
	"$original_mutation_artifact/manifest.tsv" || \
	fail 'original mutation baseline did not verify its immutable tree'
grep -Fqx original-mutated "$PROJECT_ROOT/measure.sh" || \
	fail 'original checkout mutation fixture did not run'
unset AJO_BASELINE_FAKE_ORIGINAL_MUTATION_PATH
unset AJO_BASELINE_EXPECTED_SAFE_GIT_ROOT AJO_BASELINE_SAFE_GIT_LOG \
	AJO_BASELINE_ENFORCE_SAFE_GIT
git -C "$PROJECT_ROOT" checkout -q -- measure.sh || \
	fail 'cannot restore original mutation fixture'
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

snapshot_mutation_artifact=$test_root/snapshot-mutation-artifact
AJO_BASELINE_FAKE_SNAPSHOT_MUTATION=true
export AJO_BASELINE_FAKE_SNAPSHOT_MUTATION
if (cmd_baseline digitalocean --output "$snapshot_mutation_artifact"); then
	fail 'mutated immutable snapshot returned success'
fi
grep -Fqx "$(printf 'failure_stage\tsource_tree')" \
	"$snapshot_mutation_artifact/manifest.tsv" || \
	fail 'snapshot mutation did not fail source tree verification'
grep -Fqx "$(printf 'source_tree_status\tfail')" \
	"$snapshot_mutation_artifact/manifest.tsv" || \
	fail 'snapshot mutation omitted its source tree failure status'
unset AJO_BASELINE_FAKE_SNAPSHOT_MUTATION
[ ! -e "$PROJECT_ROOT/ajo-digitalocean-2000-01-01-0000.qcow2" ] && \
	[ ! -e "$PROJECT_ROOT/ajo-digitalocean-2000-01-01-0000.qcow2.bz2" ] || \
	fail 'snapshot mutation published unverified build outputs'

snapshot_untracked_artifact=$test_root/snapshot-untracked-artifact
AJO_BASELINE_FAKE_SNAPSHOT_UNTRACKED=true
export AJO_BASELINE_FAKE_SNAPSHOT_UNTRACKED
if (cmd_baseline digitalocean --output "$snapshot_untracked_artifact"); then
	fail 'untracked file in immutable snapshot returned success'
fi
grep -Fqx "$(printf 'failure_stage\tsource_tree')" \
	"$snapshot_untracked_artifact/manifest.tsv" || \
	fail 'untracked snapshot file did not fail source tree verification'
unset AJO_BASELINE_FAKE_SNAPSHOT_UNTRACKED
[ ! -e "$PROJECT_ROOT/ajo-digitalocean-2000-01-01-0000.qcow2" ] && \
	[ ! -e "$PROJECT_ROOT/ajo-digitalocean-2000-01-01-0000.qcow2.bz2" ] || \
	fail 'untracked snapshot file published unverified build outputs'

symlink_target=$test_root/symlink-target
build_marker=$test_root/build-marker
if ln -s "$symlink_target" \
	"$PROJECT_ROOT/ajo-digitalocean-dangling.qcow2" 2>/dev/null && \
	[ -L "$PROJECT_ROOT/ajo-digitalocean-dangling.qcow2" ]; then
	AJO_BASELINE_FAKE_BUILD_MARKER=$build_marker
	export AJO_BASELINE_FAKE_BUILD_MARKER
	if (cmd_baseline digitalocean --output "$test_root/artifact-symlink-artifact"); then
		fail 'dangling DigitalOcean artifact symlink was accepted'
	fi
	[ ! -e "$build_marker" ] || fail 'artifact symlink was rejected after starting the build'
	[ -L "$PROJECT_ROOT/ajo-digitalocean-dangling.qcow2" ] || \
		fail 'artifact symlink was modified'
	rm -f -- "$PROJECT_ROOT/ajo-digitalocean-dangling.qcow2"
	unset AJO_BASELINE_FAKE_BUILD_MARKER

	postbuild_image=$PROJECT_ROOT/ajo-digitalocean-2000-01-01-0000.qcow2.bz2
	postbuild_pristine=${postbuild_image%.bz2}
	postbuild_output_target=$test_root/postbuild-output-target
	AJO_BASELINE_FAKE_OUTPUT_SYMLINK_TARGET=$postbuild_output_target
	export AJO_BASELINE_FAKE_OUTPUT_SYMLINK_TARGET
	postbuild_output_artifact=$test_root/postbuild-output-symlink-artifact
	if (cmd_baseline digitalocean --output "$postbuild_output_artifact"); then
		fail 'post-build compressed-image symlink was accepted'
	fi
	grep -Fqx 'failure_stage	build_output_discovery' \
		"$postbuild_output_artifact/manifest.tsv" || \
		fail 'compressed-image symlink did not fail output discovery'
	[ ! -e "$postbuild_image" ] && [ ! -L "$postbuild_image" ] || \
		fail 'snapshot-local compressed-image symlink escaped into the checkout'
	[ "$(cat "$postbuild_output_target")" = compressed ] || \
		fail 'compressed-image symlink target was modified'
	unset AJO_BASELINE_FAKE_OUTPUT_SYMLINK_TARGET
	rm -f -- "$postbuild_output_target"

	postbuild_pristine_target=$test_root/postbuild-pristine-target
	AJO_BASELINE_FAKE_PRISTINE_SYMLINK_TARGET=$postbuild_pristine_target
	export AJO_BASELINE_FAKE_PRISTINE_SYMLINK_TARGET
	postbuild_pristine_artifact=$test_root/postbuild-pristine-symlink-artifact
	if (cmd_baseline digitalocean --output "$postbuild_pristine_artifact"); then
		fail 'post-build pristine-image symlink was accepted'
	fi
	grep -Fqx 'failure_stage	build_output_discovery' \
		"$postbuild_pristine_artifact/manifest.tsv" || \
		fail 'pristine-image symlink did not fail output discovery'
	[ ! -e "$postbuild_pristine" ] && [ ! -L "$postbuild_pristine" ] || \
		fail 'snapshot-local pristine-image symlink escaped into the checkout'
	[ "$(cat "$postbuild_pristine_target")" = qcow2 ] || \
		fail 'pristine-image symlink target was modified'
	unset AJO_BASELINE_FAKE_PRISTINE_SYMLINK_TARGET
	rm -f -- "$postbuild_pristine_target"
else
	printf '[ajo] baseline runner symlink preflight skipped: symlinks unavailable\n'
fi

invalid_image_name='ajo-digitalocean-2000-01-01-0000 bad.qcow2.bz2'
AJO_BASELINE_FAKE_IMAGE_NAME=$invalid_image_name
export AJO_BASELINE_FAKE_IMAGE_NAME
invalid_name_artifact=$test_root/invalid-name-artifact
if (cmd_baseline digitalocean --output "$invalid_name_artifact"); then
	fail 'baseline accepted an image name containing whitespace'
fi
grep -Fqx 'failure_stage	build_output_discovery' \
	"$invalid_name_artifact/manifest.tsv" || \
	fail 'invalid image name did not fail output discovery'
unset AJO_BASELINE_FAKE_IMAGE_NAME
rm -f -- "$PROJECT_ROOT/$invalid_image_name" \
	"$PROJECT_ROOT/${invalid_image_name%.bz2}"

extra_output_artifact=$test_root/extra-output-artifact
AJO_BASELINE_FAKE_EXTRA_OUTPUT=true
export AJO_BASELINE_FAKE_EXTRA_OUTPUT
if (cmd_baseline digitalocean --output "$extra_output_artifact"); then
	fail 'baseline accepted multiple compressed images'
fi
grep -Fqx 'failure_stage	build_output_discovery' \
	"$extra_output_artifact/manifest.tsv" || \
	fail 'multiple compressed images did not fail output discovery'
unset AJO_BASELINE_FAKE_EXTRA_OUTPUT

skipped_process_artifact=$test_root/skipped-process-artifact
AJO_BASELINE_FAKE_PROCESS_SKIPPED=true
export AJO_BASELINE_FAKE_PROCESS_SKIPPED
if (cmd_baseline digitalocean --output "$skipped_process_artifact"); then
	fail 'baseline with skipped process evidence returned success'
fi
[ -f "$skipped_process_artifact/commit.tsv" ] || \
	fail 'skipped process evidence did not publish a committed failure artifact'
grep -Fqx "$(printf 'failure_stage\tevidence_validation')" \
	"$skipped_process_artifact/manifest.tsv" || \
	fail 'skipped process evidence recorded the wrong failure stage'
grep -Fqx "$(printf 'evidence_validation_status\tfail')" \
	"$skipped_process_artifact/manifest.tsv" || \
	fail 'skipped process evidence omitted its validation failure'
grep -Fqx "$(printf 'budget_status\tskipped')" \
	"$skipped_process_artifact/manifest.tsv" || \
	fail 'skipped process evidence did not skip budget evaluation'
grep -Fqx "$(printf 'result\tfail')" "$skipped_process_artifact/manifest.tsv" || \
	fail 'skipped process evidence did not publish a failed result'
unset AJO_BASELINE_FAKE_PROCESS_SKIPPED
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

verifier_rejection_artifact=$test_root/verifier-rejection-artifact
AJO_BASELINE_FAKE_VERIFIER_EXTRA=true
export AJO_BASELINE_FAKE_VERIFIER_EXTRA
if (cmd_baseline digitalocean --output "$verifier_rejection_artifact"); then
	fail 'baseline succeeded when independent verification rejected publication'
fi
[ -f "$verifier_rejection_artifact/commit.tsv" ] || \
	fail 'independent verifier rejection lost the committed artifact'
grep -Fqx 'result	pass' "$verifier_rejection_artifact/manifest.tsv" || \
	fail 'independent verifier fixture did not reach passing publication'
[ -f "$verifier_rejection_artifact/unexpected.txt" ] || \
	fail 'independent verifier fixture omitted its unexpected evidence'
unset AJO_BASELINE_FAKE_VERIFIER_EXTRA
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

success_artifact=$test_root/success-artifact
if ! (cmd_baseline digitalocean --output "$success_artifact"); then
	fail 'complete fake baseline command failed'
fi
[ -d "$success_artifact" ] || fail 'complete fake baseline was not published'
if ! grep -Fqx 'result	pass' "$success_artifact/manifest.tsv"; then
	fail 'complete fake baseline did not record pass'
fi
if ! (
	# cmd_baseline invokes this guard through the sourced runner module.
	# shellcheck disable=SC2329
	require_root() { exit 97; }
	cmd_baseline verify "$success_artifact"
); then
	fail 'read-only baseline verifier command rejected a complete pass artifact'
fi
if (cmd_baseline verify "$test_root/missing-artifact" >/dev/null 2>&1); then
	fail 'read-only baseline verifier command accepted a missing artifact'
fi
if (cmd_baseline verify >/dev/null 2>&1); then
	fail 'read-only baseline verifier command accepted missing arguments'
fi
grep -Fqx "$(printf 'source_commit\t%s' "$expected_source_commit")" \
	"$success_artifact/manifest.tsv" || \
	fail 'complete fake baseline recorded the wrong source commit'
grep -Fqx "$(printf 'source_tree\t%s' "$expected_source_tree")" \
	"$success_artifact/manifest.tsv" || \
	fail 'complete fake baseline recorded the wrong source tree'
for source_status in repository_gate source_snapshot source_tree source_cleanup \
	build_output_publication build_output_integrity; do
	grep -Fqx "$(printf '%s_status\tpass' "$source_status")" \
		"$success_artifact/manifest.tsv" || \
		fail "complete fake baseline omitted passing $source_status status"
done
grep -Fqx '[ajo] fake repository gate complete' \
	"$success_artifact/repository-check.log" || \
	fail 'complete fake baseline omitted repository gate evidence'
while IFS='|' read -r evidence_file evidence_key evidence_value; do
	assert_tsv_field "$success_artifact/$evidence_file" \
		"$evidence_key" "$evidence_value"
done <<EOF
manifest.tsv|schema|ajo.baseline.digitalocean.v2
manifest.tsv|provider|digitalocean
manifest.tsv|memory_mib|512
manifest.tsv|cpu_count|1
manifest.tsv|qemu_machine|q35
manifest.tsv|builder_kernel_release|6.12-test
manifest.tsv|builder_alpine_release|3.24.1
manifest.tsv|builder_qemu_version|QEMU emulator version 10.0.0-test
manifest.tsv|builder_apk_version|apk-tools 3.0.0-test
manifest.tsv|build_duration_ms|0
manifest.tsv|artifact_source_encoding|bzip2
manifest.tsv|artifact_source_bytes|10
manifest.tsv|artifact_source_sha256|3facc1ca4549e9d66be2da8cc3fbd612498f4f830bd0a46a9003c77e3db75fd5
manifest.tsv|artifact_qcow2_bytes|20
manifest.tsv|artifact_qcow2_allocated_bytes|15
manifest.tsv|artifact_qcow2_virtual_bytes|100
manifest.tsv|artifact_qcow2_sha256|d2650ce20a3ba22ed37e4beca4f49bef6e66244ee80d60ad37799743b8159918
manifest.tsv|ssh_ready_duration_ms|0
manifest.tsv|bootstrap_ready_duration_ms|1
manifest.tsv|bootstrap_semantics|first_post_ssh_observation_of_marker
manifest.tsv|guest_measurement_point|idle_pre_workload_after_quiescence
manifest.tsv|guest_quiescence_seconds|5
manifest.tsv|guest_memory_total_kib|524288
manifest.tsv|filesystem_total_kib|100
manifest.tsv|filesystem_used_kib|40
manifest.tsv|filesystem_available_kib|50
manifest.tsv|filesystem_reserved_kib|10
manifest.tsv|package_count|2
manifest.tsv|package_installed_bytes|1536
manifest.tsv|process_sampled_count|1
manifest.tsv|process_skipped_count|0
manifest.tsv|process_rss_sum_kib|64
manifest.tsv|process_excluded_count|1
manifest.tsv|process_excluded_rss_sum_kib|8
manifest.tsv|openrc_runlevel_link_count|1
manifest.tsv|openrc_enabled_service_count|1
manifest.tsv|openrc_started_service_count|1
manifest.tsv|podman_pull_timeout_seconds|600
manifest.tsv|podman_pull_status|pass
manifest.tsv|podman_pull_duration_ms|10
manifest.tsv|podman_start_timeout_seconds|120
manifest.tsv|podman_start_status|pass
manifest.tsv|podman_start_duration_ms|5
manifest.tsv|container_reference|docker.io/library/alpine@sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
manifest.tsv|container_digest|sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
manifest.tsv|container_resolved_digest|sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
manifest.tsv|nginx_active|true
manifest.tsv|nginx_probe_status|pass
manifest.tsv|nginx_requests|100
manifest.tsv|nginx_timeout_seconds|60
manifest.tsv|nginx_total_ms|100
manifest.tsv|nginx_mean_us|1000
manifest.tsv|nginx_requests_per_second|1000
manifest.tsv|budget_profile|ajo.baseline.digitalocean.phase2.v1
manifest.tsv|budget_status|pass
builder.tsv|schema|ajo.baseline.builder.v1
builder.tsv|kernel_release|6.12-test
builder.tsv|alpine_release|3.24.1
builder.tsv|qemu_version|QEMU emulator version 10.0.0-test
builder.tsv|apk_version|apk-tools 3.0.0-test
builder.tsv|qemu_machine|q35
artifact.tsv|schema|ajo.baseline.artifact.v1
artifact.tsv|source_encoding|bzip2
artifact.tsv|source_bytes|10
artifact.tsv|source_sha256|3facc1ca4549e9d66be2da8cc3fbd612498f4f830bd0a46a9003c77e3db75fd5
artifact.tsv|qcow2_file_bytes|20
artifact.tsv|qcow2_allocated_bytes|15
artifact.tsv|qcow2_virtual_bytes|100
artifact.tsv|qcow2_sha256|d2650ce20a3ba22ed37e4beca4f49bef6e66244ee80d60ad37799743b8159918
filesystem.tsv|schema|ajo.baseline.filesystem.v1
filesystem.tsv|total_kib|100
filesystem.tsv|used_kib|40
filesystem.tsv|available_kib|50
filesystem.tsv|reserved_kib|10
packages.tsv|schema|ajo.baseline.packages.v1
processes.tsv|schema|ajo.baseline.processes.v2
processes.tsv|sampled_count|1
processes.tsv|skipped_count|0
processes.tsv|rss_sum_kib|64
processes.tsv|excluded_count|1
processes.tsv|excluded_rss_sum_kib|8
services.tsv|schema|ajo.baseline.services.v1
services.tsv|runlevel_link_count|1
services.tsv|enabled_service_count|1
services.tsv|started_service_count|1
workload.tsv|schema|ajo.baseline.workload.v1
workload.tsv|reference|docker.io/library/alpine@sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
workload.tsv|expected_digest|sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
workload.tsv|resolved_digest|sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
workload.tsv|pull_timeout_seconds|600
workload.tsv|pull_status|pass
workload.tsv|pull_duration_ms|10
workload.tsv|start_timeout_seconds|120
workload.tsv|start_status|pass
workload.tsv|start_duration_ms|5
nginx.tsv|schema|ajo.baseline.nginx.v1
nginx.tsv|measurement_point|post_workload
nginx.tsv|client|busybox-wget
nginx.tsv|protocol|http/1.1
nginx.tsv|concurrency|1
nginx.tsv|timeout_seconds|60
nginx.tsv|active|true
nginx.tsv|probe_status|pass
nginx.tsv|requests|100
nginx.tsv|total_ms|100
nginx.tsv|mean_us|1000
nginx.tsv|requests_per_second|1000
budgets.tsv|schema|ajo.baseline.budgets.v1
budgets.tsv|profile|ajo.baseline.digitalocean.phase2.v1
budgets.tsv|result|pass
build-resources-before.tsv|schema|ajo.baseline.build-resources.v2
build-resources-after.tsv|schema|ajo.baseline.build-resources.v2
commit.tsv|schema|ajo.baseline.commit.v1
commit.tsv|result|pass
EOF
manifest_acceleration=$(awk -F '\t' '
	$1 == "qemu_acceleration" { value = $2; count++ }
	END { if (count == 1 && (value == "kvm" || value == "tcg")) print value; else exit 1 }
' "$success_artifact/manifest.tsv") || \
	fail 'complete fake baseline recorded invalid QEMU acceleration'
assert_tsv_field "$success_artifact/builder.tsv" \
	qemu_acceleration "$manifest_acceleration"
grep -Fqx 'nginx	1.0-r0	1024	musl	cmd:nginx=1.0' \
	"$success_artifact/packages.tsv" || \
	fail 'complete fake baseline package evidence changed'
grep -Fqx 'nginx	1.0-r0	1024	musl	1	512' \
	"$success_artifact/package-closures.tsv" || \
	fail 'complete fake baseline package closure evidence changed'
grep -Fqx '1	0	init	64	sampled	idle' \
	"$success_artifact/processes.tsv" || \
	fail 'complete fake baseline sampled-process evidence changed'
grep -Fqx '2	1	ash	8	excluded	collector' \
	"$success_artifact/processes.tsv" || \
	fail 'complete fake baseline excluded-process evidence changed'
grep -Fqx 'default	nginx	true	true' \
	"$success_artifact/services.tsv" || \
	fail 'complete fake baseline service evidence changed'
for resource_evidence in build-resources-before.tsv build-resources-after.tsv; do
	grep -Fqx 'kind	identifier	value' \
		"$success_artifact/$resource_evidence" || \
		fail "complete fake baseline malformed $resource_evidence"
done
grep -Fqx 'cpu_logical_count=1' "$success_artifact/host.txt" || \
	fail 'complete fake baseline guest host evidence changed CPU count'
grep -Fqx 'memory_total_kib=524288' "$success_artifact/host.txt" || \
	fail 'complete fake baseline guest host evidence changed memory total'
grep -Fqx 'alpine_release_file_status=absent' "$success_artifact/host.txt" || \
	fail 'complete fake baseline did not record the absent guest release marker'
grep -Fqx 'alpine_release=' "$success_artifact/host.txt" || \
	fail 'complete fake baseline invented an absent guest Alpine release'
[ "$(cat "$success_artifact/world.txt")" = nginx ] || \
	fail 'complete fake baseline world evidence changed'
grep -Fqx 'real 0.10' "$success_artifact/nginx-time.txt" || \
	fail 'complete fake baseline raw nginx timing changed'
grep -Fqx "$(printf 'artifact_qcow2_virtual_bytes\thard\tle\t2147483648\t100\tpass')" \
	"$success_artifact/budgets.tsv" || \
	fail 'complete fake baseline budget evidence changed'
cmp "$success_artifact/build-resources-before.tsv" \
	"$success_artifact/build-resources-after.tsv" >/dev/null 2>&1 || \
	fail 'complete fake baseline changed builder resource state'
success_checksums_digest=$(sha256sum "$success_artifact/checksums.sha256" | \
	awk '{ print $1 }') || fail 'cannot digest complete fake baseline checksums'
assert_tsv_field "$success_artifact/commit.tsv" \
	checksums_sha256 "$success_checksums_digest"
if ! (cd "$success_artifact" && sha256sum -c checksums.sha256 >/dev/null 2>&1); then
	fail 'complete fake baseline checksums do not verify'
fi
grep -Eq ' [* ]manifest[.]tsv$' "$success_artifact/checksums.sha256" || \
	fail 'complete fake baseline omitted its final manifest checksum'
grep -Eq ' [* ]budgets[.]tsv$' "$success_artifact/checksums.sha256" || \
	fail 'complete fake baseline omitted its budget checksum'
printf '%s\n' tampered >> "$success_artifact/manifest.tsv"
if (cd "$success_artifact" && sha256sum -c checksums.sha256 >/dev/null 2>&1); then
	fail 'tampered fake baseline manifest retained valid checksums'
fi

rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

hard_budget_artifact=$test_root/hard-budget-artifact
AJO_BASELINE_FAKE_VIRTUAL_BYTES=2147483649
export AJO_BASELINE_FAKE_VIRTUAL_BYTES
if (cmd_baseline digitalocean --output "$hard_budget_artifact"); then
	fail 'hard budget exceedance returned success'
fi
unset AJO_BASELINE_FAKE_VIRTUAL_BYTES
[ -f "$hard_budget_artifact/commit.tsv" ] || \
	fail 'hard budget exceedance did not publish committed evidence'
assert_tsv_field "$hard_budget_artifact/manifest.tsv" budget_status fail
assert_tsv_field "$hard_budget_artifact/manifest.tsv" failure_stage budget
assert_tsv_field "$hard_budget_artifact/manifest.tsv" result fail
assert_tsv_field "$hard_budget_artifact/manifest.tsv" source_tree_status pass
grep -Fqx "$(printf 'artifact_qcow2_virtual_bytes\thard\tle\t2147483648\t2147483649\tfail')" \
	"$hard_budget_artifact/budgets.tsv" || \
	fail 'hard budget exceedance was not evidenced'
if ! (cd "$hard_budget_artifact" && \
	sha256sum -c checksums.sha256 >/dev/null 2>&1); then
	fail 'hard budget failure checksums do not verify'
fi
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

monitor_budget_artifact=$test_root/monitor-budget-artifact
monitor_budget_warning=$test_root/monitor-budget-warning
AJO_BASELINE_FAKE_PODMAN_PULL_DURATION_MS=30001
export AJO_BASELINE_FAKE_PODMAN_PULL_DURATION_MS
if ! (cmd_baseline digitalocean --output "$monitor_budget_artifact") \
	2> "$monitor_budget_warning"; then
	fail 'monitor budget exceedance changed the baseline result'
fi
unset AJO_BASELINE_FAKE_PODMAN_PULL_DURATION_MS
assert_tsv_field "$monitor_budget_artifact/manifest.tsv" budget_status pass
assert_tsv_field "$monitor_budget_artifact/manifest.tsv" result pass
grep -Fqx "$(printf 'podman_pull_duration_ms\tmonitor\tle\t30000\t30001\tfail')" \
	"$monitor_budget_artifact/budgets.tsv" || \
	fail 'monitor budget exceedance was not evidenced'
assert_tsv_field "$monitor_budget_artifact/budgets.tsv" result pass
grep -Fqx '[ajo] [warning] Baseline monitor thresholds were exceeded; inspect budgets.tsv' \
	"$monitor_budget_warning" || \
	fail 'monitor budget exceedance omitted its public warning'
if ! (cd "$monitor_budget_artifact" && \
	sha256sum -c checksums.sha256 >/dev/null 2>&1); then
	fail 'monitor budget artifact checksums do not verify'
fi
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

budget_error_artifact=$test_root/budget-error-artifact
if (
	# Invoked by cmd_baseline through the sourced runner module.
	# shellcheck disable=SC2329
	baseline_evaluate_budgets() { return 1; }
	cmd_baseline digitalocean --output "$budget_error_artifact"
); then
	fail 'internal budget evaluation error returned success'
fi
[ -f "$budget_error_artifact/commit.tsv" ] || \
	fail 'internal budget evaluation error did not publish committed evidence'
assert_tsv_field "$budget_error_artifact/manifest.tsv" budget_status fail
assert_tsv_field "$budget_error_artifact/manifest.tsv" failure_stage budget
assert_tsv_field "$budget_error_artifact/manifest.tsv" result fail
assert_tsv_field "$budget_error_artifact/manifest.tsv" source_tree_status pass
[ ! -e "$budget_error_artifact/budgets.tsv" ] || \
	fail 'internal budget evaluation error published partial budget evidence'
if ! (cd "$budget_error_artifact" && \
	sha256sum -c checksums.sha256 >/dev/null 2>&1); then
	fail 'internal budget evaluation failure checksums do not verify'
fi
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

publication_error_artifact=$test_root/publication-error-artifact
if (
	# Invoked by publish_failed_baseline through the sourced artifact module.
	# shellcheck disable=SC2329
	publish_baseline_artifact() { return 1; }
	cmd_baseline digitalocean --output "$publication_error_artifact"
); then
	fail 'baseline artifact publication error returned success'
fi
[ ! -e "$publication_error_artifact" ] || \
	fail 'injected publication error exposed an output artifact'
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

failure_artifact=$test_root/failure-artifact
AJO_BASELINE_FAKE_BUILD_FAIL=true
export AJO_BASELINE_FAKE_BUILD_FAIL
if (cmd_baseline digitalocean --output "$failure_artifact"); then
	fail 'failed fake build returned success'
fi
[ -d "$failure_artifact" ] || fail 'failed fake build did not publish evidence'
if ! grep -Fqx 'result	fail' "$failure_artifact/manifest.tsv" || \
	! grep -Fqx 'failure_stage	build' "$failure_artifact/manifest.tsv"; then
	fail 'failed fake build has an incorrect result or failure stage'
fi
[ -s "$failure_artifact/build.log" ] || fail 'failed fake build omitted its log'

unset AJO_BASELINE_FAKE_BUILD_FAIL
session_cleanup_artifact=$test_root/session-cleanup-artifact
AJO_BASELINE_FAKE_SESSION_CLEANUP_FAIL=true
export AJO_BASELINE_FAKE_SESSION_CLEANUP_FAIL
if (cmd_baseline digitalocean --output "$session_cleanup_artifact"); then
	fail 'failed test-session cleanup returned success'
fi
if ! grep -Fqx 'result	fail' "$session_cleanup_artifact/manifest.tsv" || \
	! grep -Fqx 'test_session_cleanup_status	fail' \
	"$session_cleanup_artifact/manifest.tsv"; then
	fail 'failed test-session cleanup published a passing or incomplete result'
fi
unset AJO_BASELINE_FAKE_SESSION_CLEANUP_FAIL
rm -rf -- "$test_root/session"
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

network_cleanup_artifact=$test_root/network-cleanup-artifact
AJO_BASELINE_FAKE_NETWORK_CLEANUP_FAIL=true
export AJO_BASELINE_FAKE_NETWORK_CLEANUP_FAIL
if (cmd_baseline digitalocean --output "$network_cleanup_artifact"); then
	fail 'failed metadata-network cleanup returned success'
fi
if ! grep -Fqx 'result	fail' "$network_cleanup_artifact/manifest.tsv" || \
	! grep -Fqx 'metadata_network_cleanup_status	fail' \
	"$network_cleanup_artifact/manifest.tsv"; then
	fail 'failed metadata-network cleanup published a passing or incomplete result'
fi
unset AJO_BASELINE_FAKE_NETWORK_CLEANUP_FAIL
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

# cmd_baseline invokes this resource adapter through the sourced runner module.
# shellcheck disable=SC2329
capture_build_resource_snapshot() {
	{
		printf 'schema\tajo.baseline.build-resources.v2\n'
		printf 'kind\tidentifier\tvalue\n'
		printf 'nbd\t/dev/nbd7\t4096:7007\n'
	} > "$1"
}
stable_resource_artifact=$test_root/stable-resource-artifact
if ! (cmd_baseline digitalocean --output "$stable_resource_artifact"); then
	fail 'unchanged pre-existing build resource state was rejected'
fi
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

resource_snapshot_call=0
# cmd_baseline invokes this replacement adapter through the sourced module.
# shellcheck disable=SC2329
capture_build_resource_snapshot() {
	resource_snapshot_call=$((resource_snapshot_call + 1))
	{
		printf 'schema\tajo.baseline.build-resources.v2\n'
		printf 'kind\tidentifier\tvalue\n'
		[ "$resource_snapshot_call" -eq 1 ] || printf 'nbd\t/dev/nbd0\t1024:7008\n'
	} > "$1"
}
residue_artifact=$test_root/residue-artifact
if (cmd_baseline digitalocean --output "$residue_artifact"); then
	fail 'successful build with new NBD state returned success'
fi
if ! awk -F '\t' '$1 == "failure_stage" && $2 == "build" { found = 1 }
	END { if (!found) exit 1 }' "$residue_artifact/manifest.tsv"; then
	fail 'new build resource state did not fail the build stage'
fi
if cmp "$residue_artifact/build-resources-before.tsv" \
	"$residue_artifact/build-resources-after.tsv" >/dev/null 2>&1; then
	fail 'resource regression evidence did not retain the state difference'
fi
rm -f -- "$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2 \
	"$PROJECT_ROOT"/ajo-digitalocean-2000-01-01-0000.qcow2.bz2

# Restore the real nginx collector and prove that transport/diagnostic failures
# cannot be reclassified as an inactive optional service.
# shellcheck disable=SC1090,SC1091
. "$test_dir/baseline-run.sh"
prepare_artifact_work_fixture "$test_root/podman-timeouts"
podman_command_log=$test_root/podman-commands
# capture_podman_baseline invokes these adapters through the sourced module.
# shellcheck disable=SC2329
monotonic_ms() { printf '%s\n' 1000; }
# shellcheck disable=SC2329
run_ssh_script() {
	printf '%s\t%s\n' "$2" "$3" >> "$podman_command_log"
	return 0
}
# shellcheck disable=SC2329
run_ssh_command() { printf '%s\n' "$baseline_container_digest"; }
capture_podman_baseline 2222 || fail 'bounded Podman collector failed'
[ "$baseline_container_digest" = \
	sha256:e0baf8c394150ac5a14925e179100519f5e37c53547f647acbd9f8eb3e5c4528 ] || \
	fail 'Podman collector used the wrong pinned digest'
[ "$baseline_container_reference" = \
	docker.io/library/alpine@sha256:e0baf8c394150ac5a14925e179100519f5e37c53547f647acbd9f8eb3e5c4528 ] || \
	fail 'Podman collector used the wrong pinned reference'
[ "$baseline_podman_pull_timeout_seconds:$baseline_podman_start_timeout_seconds" = \
	600:120 ] || fail 'Podman collector confused timeout budgets'
[ "$baseline_podman_pull_status:$baseline_podman_start_status" = pass:pass ] || \
	fail 'Podman collector recorded the wrong statuses'
[ "$baseline_podman_pull_duration_ms:$baseline_podman_start_duration_ms" = 0:0 ] || \
	fail 'Podman collector recorded the wrong durations'
[ "$baseline_resolved_container_digest" = "$baseline_container_digest" ] || \
	fail 'Podman collector recorded the wrong resolved digest'
grep -Fqx \
	"busybox timeout -s KILL 600 podman pull $baseline_container_reference	610" \
	"$podman_command_log" || fail 'Podman pull omitted its guest-side timeout'
grep -Fqx \
	"busybox timeout -s KILL 120 podman run --pull=never --rm $baseline_container_reference true	130" \
	"$podman_command_log" || fail 'Podman start omitted its guest-side timeout'
grep -Fqx 'pull_timeout_seconds	600' \
	"$baseline_artifact_work_dir/workload.tsv" || \
	fail 'Podman evidence omitted its pull timeout'
grep -Fqx 'start_timeout_seconds	120' \
	"$baseline_artifact_work_dir/workload.tsv" || \
	fail 'Podman evidence omitted its start timeout'
assert_tsv_field "$baseline_artifact_work_dir/workload.tsv" \
	pull_duration_ms 0
assert_tsv_field "$baseline_artifact_work_dir/workload.tsv" \
	start_duration_ms 0
assert_tsv_field "$baseline_artifact_work_dir/workload.tsv" \
	resolved_digest "$baseline_container_digest"

prepare_artifact_work_fixture "$test_root/nginx-status-ssh-failure"
# capture_nginx_baseline invokes each status adapter through the sourced module.
# shellcheck disable=SC2329
run_ssh_command() { return 255; }
if capture_nginx_baseline 2222 >/dev/null 2>&1; then
	fail 'nginx SSH failure was accepted as an inactive service'
fi
prepare_artifact_work_fixture "$test_root/nginx-status-unexpected"
# shellcheck disable=SC2329
run_ssh_command() { printf '%s\n' unexpected; }
if capture_nginx_baseline 2222 >/dev/null 2>&1; then
	fail 'unexpected nginx status was accepted as inactive'
fi
prepare_artifact_work_fixture "$test_root/nginx-status-stopped-zero"
# shellcheck disable=SC2329
run_ssh_command() { printf '%s\n' 0 '* status: stopped'; }
if capture_nginx_baseline 2222 >/dev/null 2>&1; then
	fail 'stopped nginx with a success status was accepted'
fi
prepare_artifact_work_fixture "$test_root/nginx-status-started-three"
# shellcheck disable=SC2329
run_ssh_command() { printf '%s\n' 3 '* status: started'; }
if capture_nginx_baseline 2222 >/dev/null 2>&1; then
	fail 'started nginx with a stopped status was accepted'
fi
prepare_artifact_work_fixture "$test_root/nginx-status-multiline"
# shellcheck disable=SC2329
run_ssh_command() { printf '%s\n' 0 '* status: started' trailing; }
if capture_nginx_baseline 2222 >/dev/null 2>&1; then
	fail 'multiline nginx status was accepted'
fi
prepare_artifact_work_fixture "$test_root/nginx-status-substring"
# shellcheck disable=SC2329
run_ssh_command() { printf '%s\n' 0 'prefix * status: started suffix'; }
if capture_nginx_baseline 2222 >/dev/null 2>&1; then
	fail 'substring nginx status was accepted'
fi
prepare_artifact_work_fixture "$test_root/nginx-status-stopped"
# shellcheck disable=SC2329
run_ssh_command() { printf '%s\n' 3 '* status: stopped'; }
capture_nginx_baseline 2222 || fail 'exact stopped nginx status was rejected'
[ "$baseline_nginx_active:$baseline_nginx_probe_status" = false:skipped ] || \
	fail 'stopped nginx did not produce explicit skipped evidence'
prepare_artifact_work_fixture "$test_root/nginx-status-absent"
# shellcheck disable=SC2329
run_ssh_command() { printf '%s\n' absent; }
capture_nginx_baseline 2222
[ "$baseline_nginx_active:$baseline_nginx_probe_status" = false:skipped ] || \
	fail 'absent nginx did not produce explicit skipped evidence'

nginx_timeout_log=$test_root/nginx-timeouts
cat > "$fake_bin/busybox" <<'EOF'
#!/bin/sh
case ${1:-} in
	time)
		shift
		[ "${1:-}" = -p ] || exit 80
		shift
		if "$@"; then
			time_status=0
		else
			time_status=$?
		fi
		printf 'real 0.100\nuser 0.000\nsys 0.000\n' >&2
		exit "$time_status"
		;;
	timeout)
		shift
		[ "${1:-}" = -s ] && [ "${2:-}" = KILL ] || exit 81
		shift 2
		printf '%s\n' "$1" >> "$AJO_BASELINE_NGINX_TIMEOUT_LOG"
		shift
		exec "$@"
		;;
	*) exit 82 ;;
esac
EOF
cat > "$fake_bin/wget" <<'EOF'
#!/bin/sh
[ "$1" = -T ] && [ "$2" = 2 ] && [ "$3" = -qO ] && \
	[ "$4" = /dev/null ] || exit 83
case $5 in
	http://127.0.0.1:*) exit 0 ;;
	*) exit 84 ;;
esac
EOF
chmod +x "$fake_bin/busybox" "$fake_bin/wget"
AJO_BASELINE_NGINX_TIMEOUT_LOG=$nginx_timeout_log
export AJO_BASELINE_NGINX_TIMEOUT_LOG
prepare_artifact_work_fixture "$test_root/nginx-active"
# shellcheck disable=SC2329
run_ssh_command() { printf '%s\n' 0 '* status: started'; }
wait_for_http() { :; }
capture_nginx_baseline 2222 || fail 'bounded active nginx collector failed'
[ "$baseline_nginx_probe_status:$baseline_nginx_timeout_seconds" = pass:60 ] || \
	fail 'active nginx collector omitted its bounded result'
[ "$baseline_nginx_active:$baseline_nginx_requests" = true:100 ] || \
	fail 'active nginx collector recorded the wrong probe shape'
[ "$baseline_nginx_total_ms:$baseline_nginx_mean_us:$baseline_nginx_requests_per_second" = \
	100:1000:1000 ] || fail 'active nginx collector confused timing metrics'
[ "$(grep -c '^60$' "$nginx_timeout_log")" -eq 1 ] || \
	fail 'active nginx collector omitted its overall timeout'
[ "$(grep -c '^2$' "$nginx_timeout_log")" -eq 100 ] || \
	fail 'active nginx requests omitted their per-request timeout'

PATH=$original_path
export PATH
printf '[ajo] baseline runner tests passed\n'
