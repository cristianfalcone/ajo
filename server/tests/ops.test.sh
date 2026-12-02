#!/bin/sh
# Lifecycle operations against a private typed-operation world.
# shellcheck source=lib.sh
. "$(dirname -- "$0")/lib.sh"
subject=$root/src/guest/ops-agent.sh
OLD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

cat > "$work/mock" <<'MOCK'
#!/bin/sh
set -eu
w=$AJO_OPS_WORLD
cmd=${0##*/}
printf '%s %s\n' "$cmd" "$*" >> "$w/calls"
case $cmd in
  flock) exit 0 ;;
  timeout) shift; exec "$@" ;;
  doas) exec "$@" ;;
  app-deploy)
    [ "$1" = activate ] && [ -f "$w/deploy-out" ] && cat "$w/deploy-out"; exit 0 ;;
  projections) exit 0 ;;
  app-launch)
    if [ "$1" = --resume ]; then : > "$w/running"; exit 0; fi
    printf '%s\n' "$2" > "$w/image"; : > "$w/container"; : > "$w/running"; exit 0 ;;
  app-domain)
    case $1 in recover|project) exit 0 ;; *) exit 97 ;; esac ;;
  podman)
    case "$1 $2" in
      'container exists') [ -f "$w/container" ] ;;
      'image exists') exit 0 ;;
      'inspect --format')
        case $3 in
          *ImageName*) cat "$w/image-name" ;;
          *Image*) cat "$w/image" ;;
          *Mounts*) [ ! -f "$w/ops" ] || printf '%s/var/lib/ajo-ops/requests\n' "$w" ;;
          *) exit 2 ;;
        esac ;;
      'rm demo')
        [ ! -f "$w/running" ] || exit 1
        rm -f "$w/container" "$w/image" ;;
      'stop demo') : > "$w/stop-attempted"; rm -f "$w/running" ;;
      'update --restart=always' | 'update --restart=no') exit 0 ;;
      *) echo "unexpected podman $*" >&2; exit 2 ;;
    esac ;;
  *) echo "unexpected $cmd $*" >&2; exit 2 ;;
esac
MOCK
chmod 0755 "$work/mock"

new_case() {
  world=$work/$1; mkdir -p "$world/bin" "$world/lib" "$world/var/lib/ajo-ops/deploy" "$world/var/lib/ajo-ops/results"
  export AJO_OPS_WORLD=$world
  : > "$world/var/lib/ajo-ops/deploy/lock"
  : > "$world/container"; : > "$world/running"; printf '%s\n' "$OLD" > "$world/image"
  printf 'localhost/demo:v1\n' > "$world/image-name"; : > "$world/calls"
  for c in podman timeout doas flock; do ln -s "$work/mock" "$world/bin/$c"; done
  for c in app-deploy app-domain app-launch projections; do ln -s "$work/mock" "$world/lib/$c"; done
  awk '/^# Reconcile durable work before accepting/{exit} {print}' "$subject" |
    sed -e "s|/var/lib/|$world/var/lib/|g" -e "s|/usr/local/libexec/ajo|$world/lib|g" > "$world/agent"
  sed -e "s|/var/lib/|$world/var/lib/|g" "$root/src/guest/lib.sh" > "$world/lib/lib.sh"
  # The generated harness reads its request only when invoked.
  # shellcheck disable=SC2016
  printf '\nhandle "$AJO_REQUEST"\n' >> "$world/agent"
  chmod 0755 "$world/agent"
}
run_request() {
  AJO_REQUEST=$(printf 'ajo.ops.request/v1\t%s\t%s\tdemo%s' "$1" "$2" "${3-}")
  export AJO_REQUEST
  PATH=$world/bin:$PATH "$world/agent"
}
# expect <state> <case> <detail>: the one lifecycle receipt of this case's world.
expect() {
  set -- "$1" "$2" "$3" "$world"/var/lib/ajo-ops/results/ops.*.json
  [ "$#" -eq 4 ] && [ -f "$4" ] || fail "$2 did not leave exactly one receipt"
  jq -e --arg state "$1" --arg detail "$3" --arg name "${4##*/}" \
    '.schema == "ajo.receipt/v1" and .kind == "ops" and $name == "ops.\(.id).json" and
    .state == $state and .detail == $detail' "$4" >/dev/null || { cat "$4" >&2; fail "$2 receipt"; }
}

# Start and restart resume the prepared launcher and answer from its status
# alone; the running App's Host admission is the runtime's, not a host probe.
new_case start
run_request s1 start
expect succeeded start ''
grep -qx 'app-launch --resume demo' "$world/calls" || fail 'start did not resume'
[ "$(grep '^app-domain ' "$world/calls")" = 'app-domain project' ] || fail 'start probed the runtime'

new_case restart
run_request r1 restart
expect succeeded restart ''
[ -f "$world/stop-attempted" ] || fail 'restart did not stop first'
grep -qx 'app-launch --resume demo' "$world/calls" || fail 'restart did not resume through the launcher'
[ "$(grep '^app-domain ' "$world/calls")" = 'app-domain project' ] || fail 'restart probed the runtime'

# Platform and environment identities cross lifecycle unchanged.
for app in admin staging.demo preview.demo; do
  new_case "identity-$app"
  AJO_REQUEST=$(printf 'ajo.ops.request/v1\tidentity\tstart\t%s' "$app")
  export AJO_REQUEST
  PATH=$world/bin:$PATH "$world/agent"
  expect succeeded "identity-$app" ''
  grep -qx "app-launch --resume $app" "$world/calls" || fail "$app did not resume"
done

# Admission refuses what no deploy can create before podman sees it: a second
# environment label, a label over 32 characters and the legacy hold names.
long=$(printf 'a%.0s' $(seq 1 33))
for app in a.staging.demo "$long" "staging.$long" "demo.ajo-legacy-$(printf '%.32s' "$OLD")" Demo; do
  new_case "inadmissible-${#app}"
  AJO_REQUEST=$(printf 'ajo.ops.request/v1\tinadmissible\tstart\t%s' "$app")
  export AJO_REQUEST
  PATH=$world/bin:$PATH "$world/agent"
  expect refused "inadmissible $app" app_invalid
  ! grep -q '^podman ' "$world/calls" || fail "inadmissible $app reached podman"
done

# Activation crosses into app-deploy's journal with only the validated App and
# version; the agent maps its one-line outcome and never launches on its own.
activate() {
  new_case "$1"
  [ -z "$2" ] || printf '%s\n' "$2" > "$world/deploy-out"
  run_request "$1" activate "$(printf '\tv2')"
  expect "$3" "$1" "$4"
  journal_id=$(printf '%s' "$1" | sha256sum | cut -c 1-32)
  grep -qx "app-deploy activate $journal_id demo v2" "$world/calls" || fail "$1 was not forwarded to the journal"
  ! grep -Eq '^(app-launch|podman rm|podman stop) ' "$world/calls" || fail "$1 replaced the App outside the journal"
}
activate activate-ready 'app-deploy: succeeded ready v2' succeeded v2
activate activate-protected 'app-deploy: refused target_protected v2' refused target_protected
activate activate-rolled-back 'app-deploy: failed previous_restored v2' failed previous_restored
activate activate-incomplete '' failed outcome_missing
activate activate-other-version 'app-deploy: succeeded ready v3' failed outcome_missing

# Every lifecycle request keeps its own receipt: a later operation never
# replaces an earlier outcome. A line without a well-formed ID has nowhere to
# answer and executes nothing.
new_case per-id
results=$world/var/lib/ajo-ops/results
run_request first stop
run_request second start
jq -e '.id == "first" and .operation == "stop" and .target == "demo" and .state == "succeeded"' \
  "$results/ops.first.json" >/dev/null || fail 'a later operation replaced an earlier receipt'
jq -e '.id == "second" and .operation == "start"' "$results/ops.second.json" >/dev/null ||
  fail 'the second operation left no receipt of its own'
[ "$(stat -c %a "$results/ops.first.json")" = 644 ] || fail 'a receipt cannot cross the read-only mount'
: > "$world/calls"
run_request 'bad/id' stop
run_request "${OLD}a" stop
! grep -q '^podman ' "$world/calls" || fail 'a request without a valid ID executed'
[ "$(find "$results" -type f | wc -l)" -eq 2 ] || fail 'a request without a valid ID left a receipt'

# Lifecycle receipts live an hour, at most 128 of them. Retirement touches only
# regular lifecycle receipts: never another kind, a link or the file it names.
new_case retention
results=$world/var/lib/ajo-ops/results
count=0
while [ "$count" -lt 130 ]; do printf '{}\n' > "$results/ops.fill-$count.json"; count=$((count + 1)); done
printf '{}\n' > "$results/ops.old.json"
printf '{}\n' > "$results/domain.old.json"
printf 'kept\n' > "$world/outside"
ln -s "$world/outside" "$results/ops.link.json"
touch -d @1 "$results/ops.old.json" "$results/domain.old.json" "$world/outside"
run_request kept stop
[ ! -e "$results/ops.old.json" ] || fail 'an expired lifecycle receipt was kept'
[ -f "$results/ops.kept.json" ] || fail 'retirement removed the new receipt'
[ -L "$results/ops.link.json" ] && [ "$(cat "$world/outside")" = kept ] || fail 'retirement followed or removed a link'
[ -f "$results/domain.old.json" ] || fail 'lifecycle retirement removed another kind'
[ "$(find "$results" -type f -name 'ops.*' | wc -l)" -eq 128 ] || fail 'lifecycle receipts are not kept at 128'

# Well under the count bound, age alone retires a receipt.
new_case retention-age
results=$world/var/lib/ajo-ops/results
printf '{}\n' > "$results/ops.recent.json"
printf '{}\n' > "$results/ops.expired.json"
touch -d "@$(($(date -u +%s) - 3700))" "$results/ops.expired.json"
run_request fresh stop
[ ! -e "$results/ops.expired.json" ] || fail 'a lifecycle receipt older than an hour was kept'
[ -f "$results/ops.recent.json" ] && [ -f "$results/ops.fresh.json" ] || fail 'age retirement removed a recent receipt'

echo '[ajo] ops lifecycle tests passed'
