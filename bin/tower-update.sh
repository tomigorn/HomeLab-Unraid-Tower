#!/usr/bin/env bash
# Tower updates, run on fastpi, never wakes tower: plugins (plugin update, rollback = old .plg forced) and the Cup agent images (skopeo amd64, throttled load, up.sh, rollback = old image re-tagged). Nextcloud stack and Unraid OS are only reported. Results as auto_update_result{host="tower"} for fastpi's digest.
set -uo pipefail

usage() {
  cat <<'EOF'
Usage: bin/tower-update.sh            check only: what is new (plugins, images), nothing changed on tower
       bin/tower-update.sh --apply    also apply plugin updates and Cup agent images past the cool-down, with checks and rollback
       bin/tower-update.sh -h|--help
Environment: TU_COOLDOWN_HOURS (24), TU_PROM (metrics file), TU_STATE (state dir), TU_OUT (image tars).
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
AGENT_CONTAINERS="cup-agent cup-socket-proxy-ro cup-socket-proxy-unix"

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
# remote config digest (= docker image id) of the amd64 image behind a tag
remote_id() {
  local c
  c=$($SKOPEO inspect --override-arch amd64 --override-os linux --raw --config "docker://$1" 2>/dev/null) || { sleep "${TU_RETRY_SECS:-20}"; c=$($SKOPEO inspect --override-arch amd64 --override-os linux --raw --config "docker://$1" 2>/dev/null); }
  printf '%s' "$c" | sha256sum | sed 's/^/sha256:/; s/ .*//'
}
local_id() { remote "docker image inspect -f '{{.Id}}' '$1' 2>/dev/null"; }
image_refs() { remote "sed -n 's/^[A-Z_]*IMAGE=\"\\([^\"]*\\)\".*/\\1/p' $STACK/$1/up.sh"; }
seen_since() { local f="$STATE/seen-$(tr '/:@' '___' <<< "$1")-${2#sha256:}"; [[ -e $f ]] || echo "$NOW" > "$f"; cat "$f"; }
agents_ok() {
  local c
  for c in $AGENT_CONTAINERS; do [[ $(remote "docker inspect -f '{{.State.Running}} {{.RestartCount}}' $c 2>/dev/null") == "true 0" ]] || return 1; done
  curl -sf -m 10 http://192.168.1.101:8000/api/v3/json 2>/dev/null | grep -q '"images"'
}

due=(); dueold=(); duenew=()
for ref in $(image_refs cup-agent); do
  rid=$(remote_id "$ref"); lid=$(local_id "$ref")
  if [[ $rid == "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" || -z $lid ]]; then row cup-agent auto "$ref" error "${lid:0:19}" "" "registry or tower did not answer" ""; continue; fi
  [[ $rid == "$lid" ]] && { row cup-agent auto "$ref" current "${lid:7:12}" "${lid:7:12}" "" ""; continue; }
  since=$(seen_since "$ref" "$rid")
  if (( NOW - since < COOLDOWN )); then row cup-agent auto "$ref" waiting "${lid:7:12}" "${rid:7:12}" "cool-down" ""; continue; fi
  if ((APPLY == 0)); then row cup-agent auto "$ref" available "${lid:7:12}" "${rid:7:12}" "check only" "bin/tower-update.sh --apply"; continue; fi
  due+=("$ref"); dueold+=("$lid"); duenew+=("$rid")
done
if ((${#due[@]})); then
  inhibit
  failed=""
  for i in "${!due[@]}"; do
    ref=${due[$i]}; tar="$OUT/$(tr '/:@' '___' <<< "$ref").tar"
    log "image $ref -> ${duenew[$i]:7:12}: copy, tag the old one, load"
    if ! $SKOPEO copy -q --override-arch amd64 --override-os linux "docker://$ref" "docker-archive:$tar:$ref" >/dev/null 2>&1; then failed="copy $ref"; break; fi
    remote "docker tag '${dueold[$i]}' 'rollback.invalid/${ref%%[:@]*}:$DAY-tower'" || { failed="rollback tag $ref"; break; }
    if ! pv -q -L 8m "$tar" | remote_in 'docker load' >/dev/null 2>&1; then failed="load $ref"; break; fi
  done
  if [[ -z $failed ]]; then
    remote "bash $STACK/cup-agent/up.sh" >/dev/null 2>&1
    sleep "$WAIT"
    if agents_ok; then
      for i in "${!due[@]}"; do row cup-agent auto "${due[$i]}" updated "${dueold[$i]:7:12}" "${duenew[$i]:7:12}" "" ""; done
    else failed="check after up.sh"; fi
  fi
  if [[ -n $failed ]]; then
    log "cup-agent update failed ($failed), rolling back"
    for i in "${!due[@]}"; do remote "docker tag '${dueold[$i]}' '${due[$i]}'"; done
    remote "bash $STACK/cup-agent/up.sh" >/dev/null 2>&1
    sleep "$WAIT"
    if agents_ok; then res=rolled_back; else res=rollback_failed; fi
    for i in "${!due[@]}"; do row cup-agent auto "${due[$i]}" "$res" "${dueold[$i]:7:12}" "${duenew[$i]:7:12}" "$failed" "$([[ $res == rollback_failed ]] && echo "ssh tower-direct bash $STACK/cup-agent/up.sh")"; done
  fi
fi

# Nextcloud: stateful (occ upgrade on a new image), its up.sh recreates the whole stack: report only.
for ref in $(image_refs nextcloud); do
  rid=$(remote_id "$ref"); lid=$(local_id "$ref")
  [[ -z $lid || $rid == "$lid" ]] && { row nextcloud notify "$ref" current "${lid:7:12}" "${lid:7:12}" "" ""; continue; }
  row nextcloud notify "$ref" available "${lid:7:12}" "${rid:7:12}" "stateful: back up appdata + DB, then load and up.sh by hand" "docs/02-build-order.md (skopeo, pv -L 8m, docker load, up.sh)"
done

write_prom
echo "$DAY" > "$STATE/done-day"
printf '%s\n' "${rows[@]}" | sed 's/^auto_update_result{host="tower",project="\([^"]*\)",tier="[^"]*",ref="\([^"]*\)",result="\([^"]*\)".*/\1 \2 \3/'
[[ " ${rows[*]} " != *'result="rollback_failed"'* ]]
