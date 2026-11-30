#!/usr/bin/env bash
# Runs tower-update.sh against a fake tower (ssh), registry (skopeo), curl and pv. Usage: bin/test_tower_update.sh
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1 ${2:-}"; }
has() { grep -qF -- "$2" "$T/out.prom" 2>/dev/null && ok "$1" || bad "$1" "missing: $2"; }
logged() { grep -qF -- "$2" "$T/ssh.log" && ok "$1" || bad "$1" "not run: $2"; }

mkdir -p "$T/bin"
cat > "$T/ssh" <<'EOF'
#!/usr/bin/env bash
cmd=${*: -1}; echo "$cmd" >> "$T/ssh.log"
[[ -n ${FAKE_DOWN:-} ]] && exit 255
case "$cmd" in
  true) exit 0 ;;
  *"plugin checkall"*) printf '%s\n' '/var/log/plugins/user.scripts.plg:<!ENTITY version "2025.06.21">' '/var/log/plugins/unRAIDServer.plg:<!ENTITY version "7.4.1">' '/var/log/plugins/fix.common.problems.plg:<!ENTITY version "2026.10.12">' \
                         '/tmp/plugins/user.scripts.plg:<!ENTITY version "2026.01.02">' '/tmp/plugins/fix.common.problems.plg:<!ENTITY version "2026.10.12">' ;;
  "cat /boot/config/plugins/user.scripts.plg") echo '<?xml version="1.0"?><PLUGIN version="2025.06.21"/>' ;;
  "grep -m1 'ENTITY version' /var/log/plugins/user.scripts.plg") if [[ -e $T/plugin-updated && -z ${FAKE_PLUGIN_BAD:-} ]] || [[ -e $T/plugin-rolled ]]; then
        [[ -e $T/plugin-rolled ]] && echo '<!ENTITY version "2025.06.21">' || echo '<!ENTITY version "2026.01.02">'; else echo '<!ENTITY version "2025.06.21">'; fi ;;
  "plugin update user.scripts.plg") touch "$T/plugin-updated" ;;
  "plugin install /tmp/user.scripts.rollback.plg forced") touch "$T/plugin-rolled" ;;
  "cat > /tmp/user.scripts.rollback.plg") cat > "$T/rolled.plg" ;;
  *"curl -s -o /dev/null"*) echo 302 ;;
  "test -e /boot/config/no-autoshutdown") [[ -n ${FAKE_INHIBITED:-} ]] ;;
  "touch /boot/config/no-autoshutdown"|"rm -f /boot/config/no-autoshutdown") : ;;
  *"stacks/cup-agent/up.sh" | *"stacks/nextcloud/up.sh") [[ $cmd == sed* ]] || { touch "$T/up-ran"; exit 0; }
     [[ $cmd == *cup-agent* ]] && printf '%s\n' 'ghcr.io/sergi0g/cup:v3.6.0' 'alpine/socat:latest' || printf '%s\n' 'nextcloud:34.0.6-apache' ;;
  "docker image inspect -f '{{.Id}}' 'ghcr.io/sergi0g/cup:v3.6.0' 2>/dev/null") echo sha256:cupold ;;
  "docker image inspect -f '{{.Id}}' 'alpine/socat:latest' 2>/dev/null") echo "$SOCAT_ID" ;;
  "docker image inspect -f '{{.Id}}' 'nextcloud:34.0.6-apache' 2>/dev/null") echo sha256:ncold ;;
  "docker inspect -f '{{.State.Running}} {{.RestartCount}}' "*) echo "true 0" ;;
  docker\ tag*) : ;;
  "docker load") cat > "$T/loaded.tar" ;;
  *) echo "unexpected: $cmd" >&2; exit 1 ;;
esac
EOF
cat > "$T/bin/skopeo" <<'EOF'
#!/usr/bin/env bash
echo "skopeo $*" >> "$T/skopeo.log"
[[ $1 == copy ]] && { d=${*: -1}; d=${d#docker-archive:}; echo tar > "${d%%:*}"; exit 0; }
case "${@: -1}" in
  docker://ghcr.io/sergi0g/cup:v3.6.0) printf 'cupnew' ;;
  docker://alpine/socat:latest) printf 'socat' ;;
  docker://nextcloud:34.0.6-apache) printf 'ncnew' ;;
esac
EOF
printf '#!/usr/bin/env bash\n[[ -n ${FAKE_CUP_DOWN:-} ]] && exit 22\necho "{\\"images\\":[]}"\n' > "$T/bin/curl"
printf '#!/usr/bin/env bash\ncat "${@: -1}"\n' > "$T/bin/pv"
chmod +x "$T/ssh" "$T/bin/"*
SOCAT_ID="sha256:$(printf socat | sha256sum | cut -d' ' -f1)"
export PATH="$T/bin:$PATH" T TU_SSH="$T/ssh" TU_PROM="$T/out.prom" TU_STATE="$T/state" TU_OUT="$T/out" TU_WAIT_SECS=0 TU_RETRY_SECS=0 TU_ONCE_A_DAY=0 SOCAT_ID

run() { : > "$T/ssh.log"; : > "$T/skopeo.log"; rm -f "$T/out.prom" "$T/up-ran"; bash "$HERE/tower-update.sh" "$@" > "$T/stdout" 2>&1; echo $? > "$T/rc"; }

echo "== tower asleep"
FAKE_DOWN=1 run
[[ ! -e $T/out.prom ]] && ok "nothing written while tower sleeps" || bad "nothing written while tower sleeps"
[[ $(wc -l < "$T/ssh.log") == 1 ]] && ok "one probe, never a wake" || bad "one probe" "$(cat "$T/ssh.log")"

echo "== first sight of a new digest: cool-down"
TU_NOW=1000000 run
has "plugin update offered in check mode" 'project="plugin:user.scripts",tier="auto",ref="user.scripts.plg",result="available",from="2025.06.21",to="2026.01.02"'
has "current plugin" 'project="plugin:fix.common.problems",tier="auto",ref="fix.common.problems.plg",result="current"'
grep -q unRAIDServer "$T/out.prom" && bad "Unraid OS is not a plugin here" || ok "Unraid OS is not a plugin here"
has "new cup digest waits out the cool-down" 'ref="ghcr.io/sergi0g/cup:v3.6.0",result="waiting"'
has "socat current" 'ref="alpine/socat:latest",result="current"'
has "nextcloud only reported" 'project="nextcloud",tier="notify",ref="nextcloud:34.0.6-apache",result="available"'
has "last run" 'auto_update_last_run_timestamp_seconds{host="tower"} 1000000'
[[ $(grep -c '^# TYPE auto_update_\(result\|last_run_timestamp_seconds\) gauge$' "$T/out.prom") == 2 && $(grep -c '^# HELP' "$T/out.prom") == 0 ]] && ok "TYPE lines like auto_update.py, no HELP (node-exporter merges the files)" || bad "TYPE lines" "$(grep '^#' "$T/out.prom")"
grep -qE '^(plugin update|docker (tag|load))' "$T/ssh.log" && bad "check mode changes nothing" "$(cat "$T/ssh.log")" || ok "check mode changes nothing"

echo "== apply after the cool-down"
TU_NOW=$((1000000 + 90000)) run --apply
has "plugin updated" 'project="plugin:user.scripts",tier="auto",ref="user.scripts.plg",result="updated"'
[[ -s $T/out/plugins/1970-01-13/user.scripts.plg ]] && ok "old .plg kept on fastpi" || bad "old .plg kept on fastpi" "$(ls -R "$T/out")"
has "cup image updated" 'ref="ghcr.io/sergi0g/cup:v3.6.0",result="updated"'
logged "old image tagged for rollback first" "docker tag 'sha256:cupold' 'rollback.invalid/ghcr.io/sergi0g/cup:1970-01-13-tower'"
grep -q 'skopeo copy -q --override-arch amd64 --override-os linux docker://ghcr.io/sergi0g/cup:v3.6.0 docker-archive:' "$T/skopeo.log" && ok "amd64 copy on fastpi" || bad "amd64 copy" "$(cat "$T/skopeo.log")"
[[ -e $T/up-ran ]] && ok "stack recreated with its up.sh" || bad "stack recreated"
grep -q tar "$T/loaded.tar" && ok "image tar streamed into docker load" || bad "image tar streamed into docker load"
logged "nextcloud never recreated" "sed -n" ; grep -q '^bash .*nextcloud/up.sh' "$T/ssh.log" && bad "nextcloud up.sh never run" || ok "nextcloud up.sh never run"
[[ $(cat "$T/rc") == 0 ]] && ok "exit 0" || bad "exit 0"
logged "idle shutdown inhibited while updating" "touch /boot/config/no-autoshutdown"
logged "and released again" "rm -f /boot/config/no-autoshutdown"
rm -f "$T/plugin-updated"
FAKE_INHIBITED=1 TU_NOW=$((1000000 + 90000)) run --apply
grep -q 'no-autoshutdown$' <(grep -E '^(touch|rm)' "$T/ssh.log") && bad "someone else's inhibit is left alone" "$(cat "$T/ssh.log")" || ok "someone else's inhibit is left alone"

echo "== failed checks roll back"
rm -f "$T/plugin-updated" "$T/plugin-rolled"
FAKE_PLUGIN_BAD=1 FAKE_CUP_DOWN=1 TU_NOW=$((1000000 + 90000)) run --apply
has "plugin rolled back" 'project="plugin:user.scripts",tier="auto",ref="user.scripts.plg",result="rolled_back"'
logged "old .plg reinstalled forced" "plugin install /tmp/user.scripts.rollback.plg forced"
grep -q 'version="2025.06.21"' "$T/rolled.plg" && ok "old .plg content copied back to tower" || bad "old .plg content copied back"
has "image rollback failed when the agent stays down" 'ref="ghcr.io/sergi0g/cup:v3.6.0",result="rollback_failed"'
logged "old image re-tagged" "docker tag 'sha256:cupold' 'ghcr.io/sergi0g/cup:v3.6.0'"
[[ $(cat "$T/rc") == 1 ]] && ok "exit 1 on a failed rollback" || bad "exit 1" "rc=$(cat "$T/rc")"

echo "== once a day"
TU_ONCE_A_DAY=1 TU_NOW=2000000 run
TU_ONCE_A_DAY=1 TU_NOW=2000000 run
grep -q 'already ran today' "$T/stdout" && [[ $(wc -l < "$T/ssh.log") == 0 ]] && ok "second run the same day does nothing" || bad "second run the same day" "$(cat "$T/stdout")"

echo "== --help"
bash "$HERE/tower-update.sh" --help | grep -q Usage && ok "--help" || bad "--help"
bash "$HERE/tower-update.sh" --bogus >/dev/null 2>&1; [[ $? == 2 ]] && ok "unknown option: exit 2" || bad "unknown option"

echo "passed $PASS, failed $FAIL"
[[ $FAIL == 0 ]]
