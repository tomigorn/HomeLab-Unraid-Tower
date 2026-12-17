#!/usr/bin/env bash
# Tower updates, run on fastpi, never wakes tower: plugins (plugin update, rollback = old .plg forced) and the images of the cup-agent and nextcloud stacks (skopeo amd64, throttled load, up.sh, verify with bin/tower-post-update-check.sh, rollback = old image re-tagged + up.sh; nextcloud: dump + snapshots first; a new Nextcloud version or Postgres major is one-way and only reported). Unraid OS: bin/tower-os-update.sh. Results as auto_update_result{host="tower"} for fastpi's digest.
set -uo pipefail

usage() {
  cat <<'EOF'
Usage: bin/tower-update.sh            check only: what is new (plugins, images), nothing changed on tower
       bin/tower-update.sh --apply    also apply plugin updates and stack images past the cool-down, with backup, checks and rollback
       bin/tower-update.sh -h|--help
Environment: TU_COOLDOWN_HOURS (24), TU_STACKS (cup-agent nextcloud), TU_FORCE_FAIL=<stack> (rollback drill), TU_PROM, TU_STATE, TU_OUT.
Doc: docs/updates.md. Next: cat /var/lib/node-exporter/textfile/auto_update_tower.prom, or the 19:00 digest ("automatic updates last night", tower).
EOF
}
APPLY=0
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --apply) APPLY=1 ;;
  "") ;;
  *) usage >&2; exit 2 ;;
esac

SSH=${TU_SSH:-ssh -o BatchMode=yes -o ConnectTimeout=5 tower-direct}
SKOPEO=${TU_SKOPEO:-skopeo}
PROM=${TU_PROM:-/var/lib/node-exporter/textfile/auto_update_tower.prom}
STATE=${TU_STATE:-$HOME/.local/state/tower-update}
OUT=${TU_OUT:-$HOME/backups/tower-images}
COOLDOWN=$(( ${TU_COOLDOWN_HOURS:-24} * 3600 ))
NOW=${TU_NOW:-$(date +%s)}
DAY=$(date -d "@$NOW" +%F)
WAIT=${TU_WAIT_SECS:-30}
STACK=/boot/config/scripts/stacks

remote() { $SSH "$@" < /dev/null; }
remote_in() { $SSH "$@"; }
log() { echo "$(date '+%F %T') $*"; }
rows=()
row() { rows+=("$(printf 'auto_update_result{host="tower",project="%s",tier="%s",ref="%s",result="%s",from="%s",to="%s",reason="%s",command="%s"} 1' "$@")"); }
write_prom() {
  mkdir -p "$(dirname "$PROM")"
  local tmp; tmp=$(mktemp "$PROM.XXXXXX") || return 1
  # same TYPE lines as auto_update.py writes: node-exporter refuses a family whose files disagree
  { echo "# TYPE auto_update_result gauge"; printf '%s\n' "${rows[@]}"; echo "# TYPE auto_update_last_run_timestamp_seconds gauge"; echo "auto_update_last_run_timestamp_seconds{host=\"tower\"} $NOW"; } > "$tmp"
  chmod 0644 "$tmp"; mv "$tmp" "$PROM"
}
mkdir -p "$STATE" "$OUT"

if [[ ${TU_ONCE_A_DAY:-1} == 1 && $(cat "$STATE/done-day" 2>/dev/null) == "$DAY" ]]; then log "already ran today ($DAY)"; exit 0; fi
if ! remote true 2>/dev/null; then log "tower asleep or unreachable: nothing checked (never woken)"; exit 0; fi
# tower's idle-shutdown must not power it off mid-update; only our own inhibit is removed again
INHIBIT=/boot/config/no-autoshutdown
own_inhibit=0
inhibit() { ((APPLY)) || return 0; ((own_inhibit)) && return 0; remote "test -e $INHIBIT" && return 0; remote "touch $INHIBIT" && own_inhibit=1; }
trap '((own_inhibit)) && remote "rm -f $INHIBIT"' EXIT

# --- plugins -----------------------------------------------------------------
plugins=$(remote 'plugin checkall >/dev/null 2>&1; grep -m1 -H "ENTITY version" /var/log/plugins/*.plg /tmp/plugins/*.plg 2>/dev/null')
declare -A have=() latest=()
while IFS= read -r line; do
  [[ $line =~ ^(/var/log/plugins|/tmp/plugins)/([^/]+)\.plg:.*\"([^\"]+)\" ]] || continue
  name=${BASH_REMATCH[2]}; [[ $name == unRAIDServer* ]] && continue
  if [[ ${BASH_REMATCH[1]} == /var/log/plugins ]]; then have[$name]=${BASH_REMATCH[3]}; else latest[$name]=${BASH_REMATCH[3]}; fi
done <<< "$plugins"
gui_ok() { [[ $(remote "curl -s -o /dev/null -m 10 -w '%{http_code}' http://localhost/login") =~ ^(200|302)$ ]]; }
for name in $(printf '%s\n' "${!have[@]}" | sort); do
  old=${have[$name]}; new=${latest[$name]:-}
  # Unraid compares plugin versions as strings (dates such as 2026.11.22)
  if [[ -z $new || ! $new > $old ]]; then row "plugin:$name" auto "$name.plg" current "$old" "$old" "" ""; continue; fi
  if ((APPLY == 0)); then row "plugin:$name" auto "$name.plg" available "$old" "$new" "check only" "bin/tower-update.sh --apply"; continue; fi
  inhibit
  bak="$OUT/plugins/$DAY"; mkdir -p "$bak"
  if ! remote "cat /boot/config/plugins/$name.plg" > "$bak/$name.plg" || [[ ! -s $bak/$name.plg ]]; then
    row "plugin:$name" auto "$name.plg" error "$old" "$new" "backup of the old .plg failed, nothing changed" ""; continue
  fi
  log "plugin $name $old -> $new"
  remote "plugin update $name.plg" >/dev/null 2>&1
  now_v=$(remote "grep -m1 'ENTITY version' /var/log/plugins/$name.plg" | sed -n 's/.*"\(.*\)".*/\1/p')
  if [[ $now_v == "$new" ]] && gui_ok; then row "plugin:$name" auto "$name.plg" updated "$old" "$new" "" ""; continue; fi
  log "plugin $name failed its check (version ${now_v:-?}), rolling back"
  remote_in "cat > /tmp/$name.rollback.plg" < "$bak/$name.plg"
  remote "plugin install /tmp/$name.rollback.plg forced" >/dev/null 2>&1
  back_v=$(remote "grep -m1 'ENTITY version' /var/log/plugins/$name.plg" | sed -n 's/.*"\(.*\)".*/\1/p')
  if [[ $back_v == "$old" ]] && gui_ok; then row "plugin:$name" auto "$name.plg" rolled_back "$old" "$new" "version ${now_v:-?} or web UI check failed" ""
  else row "plugin:$name" auto "$name.plg" rollback_failed "$old" "$new" "rollback left version ${back_v:-?}" "plugin install $bak/$name.plg forced (copy to tower first)"; fi
done

# --- images -------------------------------------------------------------------
# Every stack named in TU_STACKS whose image a registry serves (clamav-local is built on fastpi: bin/clamav-image.sh). A one-way image (a new Nextcloud version runs occ upgrade, a new Postgres major) is never applied: major_held row, by hand.
# Apply per stack: backup first (nextcloud: bin/tower-nextcloud-backup.sh), old image tagged rollback.invalid/<repo>:<date>-tower, throttled load, up.sh, verify (containers running, 0 restarts, healthy, bin/tower-post-update-check.sh <stack>); on failure the old images are re-tagged and up.sh runs again.
REPO=$(cd "$(dirname "$0")/.." && pwd)
STACKS_AUTO=${TU_STACKS:-cup-agent nextcloud}
POSTCHECK=${TU_POSTCHECK:-$REPO/bin/tower-post-update-check.sh}
NC_BACKUP=${TU_NC_BACKUP:-$REPO/bin/tower-nextcloud-backup.sh}
TRIES=${TU_CHECK_TRIES:-12}
KEEP=${TU_ROLLBACK_KEEP:-3}

# raw config of the amd64 image behind a tag; its sha256 is the docker image id
remote_cfg() {
  $SKOPEO inspect --override-arch amd64 --override-os linux --raw --config "docker://$1" 2>/dev/null || { sleep "${TU_RETRY_SECS:-20}"; $SKOPEO inspect --override-arch amd64 --override-os linux --raw --config "docker://$1" 2>/dev/null; }
}
cfg_id() { printf '%s' "$1" | sha256sum | sed 's/^/sha256:/; s/ .*//'; }
cfg_env() { python3 -c 'import json,sys; c=json.loads(sys.argv[1] or "{}"); print(next((e.split("=",1)[1] for e in (c.get("config") or {}).get("Env") or [] if e.startswith(sys.argv[2]+"=")), ""))' "$1" "$2" 2>/dev/null; }
local_env() { remote "docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' '$1' 2>/dev/null" | sed -n "s/^$2=//p"; }
local_id() { remote "docker image inspect -f '{{.Id}}' '$1' 2>/dev/null"; }
image_refs() { remote "sed -n 's/^[A-Z_]*IMAGE=\"\\([^\"]*\\)\".*/\\1/p' $STACK/$1/up.sh"; }
# the env key whose change makes an image one-way
one_way_key() { case ${1%%[:@]*} in nextcloud|*/nextcloud) echo NEXTCLOUD_VERSION ;; postgres|*/postgres) echo PG_MAJOR ;; esac; }
seen_since() { local f="$STATE/seen-$(tr '/:@' '___' <<< "$1")-${2#sha256:}"; [[ -e $f ]] || echo "$NOW" > "$f"; cat "$f"; }
names() { sed -n 's/^[[:space:]]*--name "\{0,1\}\([A-Za-z0-9_.-]*\).*/\1/p' "$REPO/boot/config/scripts/stacks/$1/up.sh"; }
containers_ok() {
  local c
  for c in $(names "$1"); do
    [[ $(remote "docker inspect -f '{{.State.Status}} {{.RestartCount}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' $c 2>/dev/null") =~ ^running\ 0\ (healthy|none)$ ]] || return 1
  done
}
stack_ok() {
  local i
  for ((i = 1; i <= TRIES; i++)); do
    sleep "$WAIT"
    containers_ok "$1" && $POSTCHECK "$1" > "$STATE/postcheck-$1.log" 2>&1 && return 0
  done
  return 1
}

declare -a due=() dueold=() duenew=() duestack=()
for stack in $STACKS_AUTO; do
  for ref in $(image_refs "$stack"); do
    cfg=$(remote_cfg "$ref"); rid=$(cfg_id "$cfg"); lid=$(local_id "$ref")
    if [[ -z $cfg || -z $lid ]]; then row "$stack" auto "$ref" error "${lid:7:12}" "" "registry or tower did not answer" ""; continue; fi
    [[ $rid == "$lid" ]] && { row "$stack" auto "$ref" current "${lid:7:12}" "${lid:7:12}" "" ""; continue; }
    key=$(one_way_key "$ref")
    if [[ -n $key ]]; then
      old_v=$(local_env "$ref" "$key"); new_v=$(cfg_env "$cfg" "$key")
      if [[ $old_v != "$new_v" ]]; then
        row "$stack" notify "$ref" major_held "${old_v:-?}" "${new_v:-?}" "one-way: $key changes ($([[ $key == NEXTCLOUD_VERSION ]] && echo 'occ upgrade' || echo 'Postgres major')), by hand" "bin/tower-nextcloud-backup.sh pre-${new_v:-update}, then docs/updates.md"
        continue
      fi
    fi
    since=$(seen_since "$ref" "$rid")
    if (( NOW - since < COOLDOWN )); then row "$stack" auto "$ref" waiting "${lid:7:12}" "${rid:7:12}" "cool-down" ""; continue; fi
    if ((APPLY == 0)); then row "$stack" auto "$ref" available "${lid:7:12}" "${rid:7:12}" "check only" "bin/tower-update.sh --apply"; continue; fi
    due+=("$ref"); dueold+=("$lid"); duenew+=("$rid"); duestack+=("$stack")
  done
done

apply_stack() { # apply_stack <stack>: the due images of one stack, with backup, verify and rollback
  local stack=$1 i ref tar failed="" res repo idx=()
  for i in "${!due[@]}"; do [[ ${duestack[$i]} == "$stack" ]] && idx+=("$i"); done
  ((${#idx[@]})) || return 0
  inhibit
  if [[ $stack == nextcloud ]] && ! $NC_BACKUP pre-update >> "$STATE/backup.log" 2>&1; then
    for i in "${idx[@]}"; do row "$stack" auto "${due[$i]}" error "${dueold[$i]:7:12}" "${duenew[$i]:7:12}" "backup failed, nothing changed" "bin/tower-nextcloud-backup.sh pre-update"; done
    return 0
  fi
  for i in "${idx[@]}"; do
    ref=${due[$i]}; tar="$OUT/$(tr '/:@' '___' <<< "$ref").tar"; repo=${ref%%[:@]*}
    log "$stack: image $ref -> ${duenew[$i]:7:12}: copy, tag the old one, load"
    rm -f "$tar"   # skopeo refuses to add to an existing docker-archive
    if ! $SKOPEO copy -q --override-arch amd64 --override-os linux "docker://$ref" "docker-archive:$tar:$ref" >/dev/null 2>&1; then failed="copy $ref"; break; fi
    remote "docker tag '${dueold[$i]}' 'rollback.invalid/$repo:$DAY-tower'" || { failed="rollback tag $ref"; break; }
    remote "docker image ls --format '{{.Repository}}:{{.Tag}}' 'rollback.invalid/$repo' | grep -- '-tower\$' | sort -r | tail -n +$((KEEP + 1)) | xargs -r docker image rm" >/dev/null 2>&1
    if ! pv -q -L 8m "$tar" | remote_in 'docker load' >/dev/null 2>&1; then failed="load $ref"; break; fi
  done
  if [[ -z $failed ]]; then
    remote "bash $STACK/$stack/up.sh" >/dev/null 2>&1
    if [[ ${TU_FORCE_FAIL:-} == "$stack" ]]; then failed="forced (rollback drill)"
    elif ! stack_ok "$stack"; then failed="verify after up.sh: $(sed -n 's/^FAILED: //p' "$STATE/postcheck-$stack.log" 2>/dev/null | tail -1)"; failed=${failed%: }; fi
  fi
  if [[ -z $failed ]]; then
    for i in "${idx[@]}"; do row "$stack" auto "${due[$i]}" updated "${dueold[$i]:7:12}" "${duenew[$i]:7:12}" "" ""; done
    return 0
  fi
  log "$stack update failed ($failed), rolling back"
  for i in "${idx[@]}"; do remote "docker tag '${dueold[$i]}' '${due[$i]}'"; done
  remote "bash $STACK/$stack/up.sh" >/dev/null 2>&1
  if stack_ok "$stack"; then res=rolled_back; else res=rollback_failed; fi
  log "$stack: $res"
  for i in "${idx[@]}"; do row "$stack" auto "${due[$i]}" "$res" "${dueold[$i]:7:12}" "${duenew[$i]:7:12}" "$failed" "$([[ $res == rollback_failed ]] && echo "ssh tower-direct bash $STACK/$stack/up.sh; bin/tower-post-update-check.sh $stack")"; done
}
for stack in $STACKS_AUTO; do apply_stack "$stack"; done

write_prom
echo "$DAY" > "$STATE/done-day"
printf '%s\n' "${rows[@]}" | sed 's/^auto_update_result{host="tower",project="\([^"]*\)",tier="[^"]*",ref="\([^"]*\)",result="\([^"]*\)".*/\1 \2 \3/'
[[ " ${rows[*]} " != *'result="rollback_failed"'* ]]
