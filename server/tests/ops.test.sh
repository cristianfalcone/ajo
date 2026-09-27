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
  apps-projection|images-projection) exit 0 ;;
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
  world=$work/$1; mkdir -p "$world/bin" "$world/lib" "$world/var/lib/ajo-ops/deploy" "$world/var/lib/ajo-state/ops"
  export AJO_OPS_WORLD=$world
  : > "$world/var/lib/ajo-ops/deploy/lock"
  : > "$world/container"; : > "$world/running"; printf '%s\n' "$OLD" > "$world/image"
  printf 'localhost/demo:v1\n' > "$world/image-name"; : > "$world/calls"
  for c in podman timeout doas flock; do ln -s "$work/mock" "$world/bin/$c"; done
  for c in app-deploy app-domain app-launch apps-projection images-projection; do ln -s "$work/mock" "$world/lib/$c"; done
  awk '/^# Reconcile durable work before accepting/{exit} {print}' "$subject" |
    sed -e "s|/var/lib/|$world/var/lib/|g" -e "s|/usr/local/libexec/ajo|$world/lib|g" > "$world/agent"
  cp "$root/src/guest/lib.sh" "$world/lib/lib.sh"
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
expect() {
  grep -Fxq "status	$1" "$world/var/lib/ajo-state/ops/last.tsv" || { cat "$world/var/lib/ajo-state/ops/last.tsv" >&2; fail "$2 status"; }
  grep -Fxq "detail	$3" "$world/var/lib/ajo-state/ops/last.tsv" || { cat "$world/var/lib/ajo-state/ops/last.tsv" >&2; fail "$2 detail"; }
}

# Start and restart resume the prepared launcher and answer from its status
# alone; the running App's Host admission is the runtime's, not a host probe.
new_case start
run_request s1 start
expect ok start ''
grep -qx 'app-launch --resume demo' "$world/calls" || fail 'start did not resume'
[ "$(grep '^app-domain ' "$world/calls")" = 'app-domain project' ] || fail 'start probed the runtime'

new_case restart
run_request r1 restart
expect ok restart ''
[ -f "$world/stop-attempted" ] || fail 'restart did not stop first'
grep -qx 'app-launch --resume demo' "$world/calls" || fail 'restart did not resume through the launcher'
[ "$(grep '^app-domain ' "$world/calls")" = 'app-domain project' ] || fail 'restart probed the runtime'

# Platform and environment identities cross lifecycle unchanged.
for app in admin staging.demo preview.demo; do
  new_case "identity-$app"
  AJO_REQUEST=$(printf 'ajo.ops.request/v1\tidentity\tstart\t%s' "$app")
  export AJO_REQUEST
  PATH=$world/bin:$PATH "$world/agent"
  expect ok "identity-$app" ''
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
activate activate-ready 'app-deploy: succeeded ready v2' ok v2
activate activate-protected 'app-deploy: refused target_protected v2' refused target_protected
activate activate-rolled-back 'app-deploy: failed previous_restored v2' failed previous_restored
activate activate-incomplete '' failed outcome_missing
activate activate-other-version 'app-deploy: succeeded ready v3' failed outcome_missing

echo '[ajo] ops lifecycle tests passed'
