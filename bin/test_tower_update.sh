#!/usr/bin/env bash
# Runs tower-update.sh against a fake tower (ssh), registry (skopeo), curl, pv, backup and post-update check. Usage: bin/test_tower_update.sh
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1 ${2:-}"; }
has() { grep -qF -- "$2" "$T/out.prom" 2>/dev/null && ok "$1" || bad "$1" "missing: $2"; }
logged() { grep -qF -- "$2" "$T/ssh.log" && ok "$1" || bad "$1" "not run: $2"; }

mkdir -p "$T/bin"
cfg() { printf '{"config":{"Env":["PATH=/usr/bin"%s]},"id":"%s"}' "${2:+,\"$2\"}" "$1"; }
sid() { printf '%s' "$1" | sha256sum | sed 's/^/sha256:/; s/ .*//'; }
CUP_NEW=$(cfg cupnew); SOCAT=$(cfg socat); PG=$(cfg pg PG_MAJOR=16); REDIS=$(cfg redis)
SOCAT_ID=$(sid "$SOCAT"); PG_ID=$(sid "$PG"); REDIS_ID=$(sid "$REDIS")
export CUP_NEW SOCAT PG REDIS SOCAT_ID PG_ID REDIS_ID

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
  sed*stacks/cup-agent/up.sh) printf '%s\n' 'ghcr.io/sergi0g/cup:v3.6.0' 'alpine/socat:latest' ;;
  sed*stacks/nextcloud/up.sh) printf '%s\n' 'nextcloud:stable-apache' 'postgres:16-alpine' 'redis:7-alpine' ;;
  "bash /boot/config/scripts/stacks/"*/up.sh) s=${cmd#bash /boot/config/scripts/stacks/}; echo "${s%%/*}" >> "$T/up.log" ;;
  "docker image inspect -f '{{.Id}}' 'ghcr.io/sergi0g/cup:v3.6.0' 2>/dev/null") echo sha256:cupold ;;
  "docker image inspect -f '{{.Id}}' 'alpine/socat:latest' 2>/dev/null") echo "$SOCAT_ID" ;;
  "docker image inspect -f '{{.Id}}' 'nextcloud:stable-apache' 2>/dev/null") echo sha256:ncold ;;
  "docker image inspect -f '{{.Id}}' 'postgres:16-alpine' 2>/dev/null") echo "$PG_ID" ;;
  "docker image inspect -f '{{.Id}}' 'redis:7-alpine' 2>/dev/null") echo "$REDIS_ID" ;;
  "docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' 'nextcloud:stable-apache' 2>/dev/null") printf 'PATH=/usr/bin\nNEXTCLOUD_VERSION=35.0.4.3\n' ;;
  "docker inspect -f '{{.State.Status}} {{.RestartCount}} "*) [[ -n ${FAKE_UNHEALTHY:-} ]] && echo "running 0 unhealthy" || echo "running 0 healthy" ;;
  "docker tag '"*"' 'nextcloud:stable-apache'") touch "$T/retagged" ;;
  docker\ tag*) : ;;
  "docker image ls --format"*) : ;;
  "docker load") cat > "$T/loaded.tar"; echo load >> "$T/load.log" ;;
  *) echo "unexpected: $cmd" >&2; exit 1 ;;
esac
EOF
cat > "$T/bin/skopeo" <<'EOF'
#!/usr/bin/env bash
echo "skopeo $*" >> "$T/skopeo.log"
[[ $1 == copy ]] && { d=${*: -1}; d=${d#docker-archive:}; [[ -e ${d%%:*} ]] && { echo "docker-archive doesn't support modifying existing images" >&2; exit 1; }; echo tar > "${d%%:*}"; exit 0; }
case "${@: -1}" in
  docker://ghcr.io/sergi0g/cup:v3.6.0) printf '%s' "$CUP_NEW" ;;
  docker://alpine/socat:latest) printf '%s' "$SOCAT" ;;
  docker://nextcloud:stable-apache) printf '{"config":{"Env":["PATH=/usr/bin","NEXTCLOUD_VERSION=%s"]},"id":"ncnew"}' "${FAKE_NC_V:-35.0.4.3}" ;;
  docker://postgres:16-alpine) printf '%s' "$PG" ;;
  docker://redis:7-alpine) printf '%s' "$REDIS" ;;
esac
EOF
printf '#!/usr/bin/env bash\necho "{\\"images\\":[]}"\n' > "$T/bin/curl"
printf '#!/usr/bin/env bash\ncat "${@: -1}"\n' > "$T/bin/pv"
cat > "$T/bin/postcheck" <<'EOF'
#!/usr/bin/env bash
echo "$1" >> "$T/postcheck.log"
if [[ ${FAKE_POSTCHECK_BAD:-} == "$1" && ! -e $T/retagged ]]; then echo "FAILED: $1.api"; exit 1; fi
echo "post-update: 0 failed"
EOF
cat > "$T/bin/ncbackup" <<'EOF'
#!/usr/bin/env bash
echo "backup $*" >> "$T/backup.log"
[[ -z ${FAKE_BACKUP_BAD:-} ]]
EOF
chmod +x "$T/ssh" "$T/bin/"*
export PATH="$T/bin:$PATH" T TU_SSH="$T/ssh" TU_PROM="$T/out.prom" TU_STATE="$T/state" TU_OUT="$T/out" TU_WAIT_SECS=0 TU_RETRY_SECS=0 TU_ONCE_A_DAY=0 \
  TU_POSTCHECK="$T/bin/postcheck" TU_NC_BACKUP="$T/bin/ncbackup" TU_CHECK_TRIES=2

run() { : > "$T/ssh.log"; : > "$T/skopeo.log"; rm -f "$T/out.prom" "$T/up.log" "$T/load.log" "$T/backup.log" "$T/postcheck.log" "$T/retagged"; bash "$HERE/tower-update.sh" "$@" > "$T/stdout" 2>&1; echo $? > "$T/rc"; }
ups() { cat "$T/up.log" 2>/dev/null | grep -cx -- "$1"; }

echo "== tower asleep"
FAKE_DOWN=1 run
[[ ! -e $T/out.prom ]] && ok "nothing written while tower sleeps" || bad "nothing written while tower sleeps"
[[ $(wc -l < "$T/ssh.log") == 1 ]] && ok "one probe, never a wake" || bad "one probe" "$(cat "$T/ssh.log")"

echo "== first sight of a new digest: cool-down"
TU_NOW=1000000 run
has "plugin update offered in check mode" 'project="plugin:user.scripts",tier="auto",ref="user.scripts.plg",result="available",from="2025.06.21",to="2026.01.02"'
has "current plugin" 'project="plugin:fix.common.problems",tier="auto",ref="fix.common.problems.plg",result="current"'
grep -q unRAIDServer "$T/out.prom" && bad "Unraid OS is not a plugin here" || ok "Unraid OS is not a plugin here"
has "new cup digest waits out the cool-down" 'project="cup-agent",tier="auto",ref="ghcr.io/sergi0g/cup:v3.6.0",result="waiting"'
has "socat current" 'ref="alpine/socat:latest",result="current"'
has "nextcloud same version: automatic, waits out the cool-down" 'project="nextcloud",tier="auto",ref="nextcloud:stable-apache",result="waiting"'
has "postgres current" 'project="nextcloud",tier="auto",ref="postgres:16-alpine",result="current"'
has "last run" 'auto_update_last_run_timestamp_seconds{host="tower"} 1000000'
[[ $(grep -c '^# TYPE auto_update_\(result\|last_run_timestamp_seconds\) gauge$' "$T/out.prom") == 2 && $(grep -c '^# HELP' "$T/out.prom") == 0 ]] && ok "TYPE lines like auto_update.py, no HELP (node-exporter merges the files)" || bad "TYPE lines" "$(grep '^#' "$T/out.prom")"
grep -qE '^(plugin update|docker (tag|load))' "$T/ssh.log" && bad "check mode changes nothing" "$(cat "$T/ssh.log")" || ok "check mode changes nothing"

echo "== one-way: a new Nextcloud version is never applied"
FAKE_NC_V=35.0.5.1 TU_NOW=$((1000000 + 90000)) run --apply
has "new Nextcloud version held, listed with from/to" 'project="nextcloud",tier="notify",ref="nextcloud:stable-apache",result="major_held",from="35.0.4.3",to="35.0.5.1",reason="one-way: NEXTCLOUD_VERSION changes (occ upgrade), by hand"'
[[ $(ups nextcloud) == 0 && ! -s $T/backup.log ]] && ok "nextcloud stack untouched" || bad "nextcloud stack untouched" "up: $(ups nextcloud)"

echo "== apply after the cool-down"
rm -f "$T/plugin-updated"
TU_NOW=$((1000000 + 90000)) run --apply
has "plugin updated" 'project="plugin:user.scripts",tier="auto",ref="user.scripts.plg",result="updated"'
[[ -s $T/out/plugins/1970-01-13/user.scripts.plg ]] && ok "old .plg kept on fastpi" || bad "old .plg kept on fastpi" "$(ls -R "$T/out")"
has "cup image updated" 'project="cup-agent",tier="auto",ref="ghcr.io/sergi0g/cup:v3.6.0",result="updated"'
has "nextcloud image (same version) updated" 'project="nextcloud",tier="auto",ref="nextcloud:stable-apache",result="updated"'
logged "old image tagged for rollback first" "docker tag 'sha256:cupold' 'rollback.invalid/ghcr.io/sergi0g/cup:1970-01-13-tower'"
logged "old nextcloud image tagged for rollback" "docker tag 'sha256:ncold' 'rollback.invalid/nextcloud:1970-01-13-tower'"
logged "only the newest rollback tags kept" "docker image ls --format '{{.Repository}}:{{.Tag}}' 'rollback.invalid/nextcloud' | grep -- '-tower\$' | sort -r | tail -n +4 | xargs -r docker image rm"
grep -q 'backup pre-update' "$T/backup.log" 2>/dev/null && ok "nextcloud backup (dump + snapshots) before the change" || bad "nextcloud backup first"
grep -q 'skopeo copy -q --override-arch amd64 --override-os linux docker://ghcr.io/sergi0g/cup:v3.6.0 docker-archive:' "$T/skopeo.log" && ok "amd64 copy on fastpi" || bad "amd64 copy" "$(cat "$T/skopeo.log")"
[[ $(ups cup-agent) == 1 && $(ups nextcloud) == 1 ]] && ok "each stack recreated once with its up.sh" || bad "each stack recreated once" "$(cat "$T/up.log" 2>/dev/null)"
grep -q tar "$T/loaded.tar" && ok "image tar streamed into docker load" || bad "image tar streamed into docker load"
grep -qx nextcloud "$T/postcheck.log" 2>/dev/null && grep -qx cup-agent "$T/postcheck.log" && ok "post-update check per stack" || bad "post-update check per stack"
[[ $(cat "$T/rc") == 0 ]] && ok "exit 0" || bad "exit 0"
logged "idle shutdown inhibited while updating" "touch /boot/config/no-autoshutdown"
logged "and released again" "rm -f /boot/config/no-autoshutdown"
rm -f "$T/plugin-updated"
FAKE_INHIBITED=1 TU_NOW=$((1000000 + 90000)) run --apply
grep -q 'no-autoshutdown$' <(grep -E '^(touch|rm)' "$T/ssh.log") && bad "someone else's inhibit is left alone" "$(cat "$T/ssh.log")" || ok "someone else's inhibit is left alone"

echo "== a tar left from an earlier run does not block the copy"
TU_STACKS=cup-agent TU_NOW=$((1000000 + 90000)) run --apply
has "second update of the same ref" 'project="cup-agent",tier="auto",ref="ghcr.io/sergi0g/cup:v3.6.0",result="updated"'

echo "== backup failed: nothing changed"
FAKE_BACKUP_BAD=1 TU_NOW=$((1000000 + 90000)) run --apply
has "error row" 'project="nextcloud",tier="auto",ref="nextcloud:stable-apache",result="error",from="ncold",to="'
grep -q "rollback.invalid/nextcloud" "$T/ssh.log" && bad "no tag, no load after a failed backup" || ok "no tag, no load after a failed backup"
[[ $(ups nextcloud) == 0 ]] && ok "nextcloud up.sh not run" || bad "nextcloud up.sh not run"

echo "== rollback drill (forced failure)"
TU_FORCE_FAIL=cup-agent TU_NOW=$((1000000 + 90000)) run --apply
has "forced failure rolled back" 'project="cup-agent",tier="auto",ref="ghcr.io/sergi0g/cup:v3.6.0",result="rolled_back",from="cupold",to="'
grep -qF 'reason="forced (rollback drill)"' "$T/out.prom" && ok "reason says drill" || bad "reason says drill"
logged "old image re-tagged" "docker tag 'sha256:cupold' 'ghcr.io/sergi0g/cup:v3.6.0'"
[[ $(ups cup-agent) == 2 ]] && ok "up.sh again on the old image" || bad "up.sh again" "$(ups cup-agent)"
has "the other stack still updated" 'project="nextcloud",tier="auto",ref="nextcloud:stable-apache",result="updated"'
[[ $(cat "$T/rc") == 0 ]] && ok "exit 0 after a verified rollback" || bad "exit 0 after a verified rollback"

echo "== failed post-update check rolls back"
FAKE_POSTCHECK_BAD=nextcloud TU_STACKS=nextcloud TU_NOW=$((1000000 + 90000)) run --apply
has "rolled back after the failed check, reason names it" 'project="nextcloud",tier="auto",ref="nextcloud:stable-apache",result="rolled_back",from="ncold",to="'
grep -qF 'nextcloud.api' "$T/out.prom" && ok "reason names the failed check" || bad "reason names the failed check" "$(grep nextcloud:stable "$T/out.prom")"
logged "old nextcloud image re-tagged" "docker tag 'sha256:ncold' 'nextcloud:stable-apache'"

echo "== failed checks roll back, rollback fails too"
rm -f "$T/plugin-updated" "$T/plugin-rolled"
FAKE_PLUGIN_BAD=1 FAKE_UNHEALTHY=1 TU_STACKS=cup-agent TU_NOW=$((1000000 + 90000)) run --apply
has "plugin rolled back" 'project="plugin:user.scripts",tier="auto",ref="user.scripts.plg",result="rolled_back"'
logged "old .plg reinstalled forced" "plugin install /tmp/user.scripts.rollback.plg forced"
grep -q 'version="2025.06.21"' "$T/rolled.plg" && ok "old .plg content copied back to tower" || bad "old .plg content copied back"
has "image rollback failed when the stack stays unhealthy" 'project="cup-agent",tier="auto",ref="ghcr.io/sergi0g/cup:v3.6.0",result="rollback_failed"'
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
