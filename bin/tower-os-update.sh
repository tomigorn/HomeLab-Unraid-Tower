#!/usr/bin/env bash
# Unraid OS patch/minor update of tower, run on fastpi (weekly maintenance), never wakes tower: newest release of the same major from releases.unraid.net, zip md5+sha256 checked, /boot backed up to fastpi, Unraid's manual method (bin/tower-os-swap.sh: bz* + changes.txt, the old ones to /boot/previous), reboot, full functional verification (bin/tower-verify.sh). A new major is one-way: only reported. Never `plugin check unRAIDServer.plg` (offers a downgrade).
set -uo pipefail
usage() {
  cat <<'EOF'
Usage: bin/tower-os-update.sh            check only: is there a newer Unraid of the same major (or a new major), nothing changed
       bin/tower-os-update.sh --apply    also apply it: back up /boot, swap the boot files, reboot, verify (bin/tower-verify.sh)
       bin/tower-os-update.sh -h|--help
Environment: TOS_BOOT_WAIT (900 s), TOS_PROM, TOS_STATE, TOS_OUT (zips), TOS_FLASH (~/backups/tower-flash).
Doc: docs/updates.md. Next: cat /var/lib/node-exporter/textfile/tower_os_update.prom ; rollback: /boot/previous (Tools, Update OS, Restore) or the boot.tar in ~/backups/tower-flash/auto-<date>-pre-<version>/.
EOF
}
APPLY=0
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --apply) APPLY=1 ;;
  "") ;;
  *) usage >&2; exit 2 ;;
esac
HERE=$(cd "$(dirname "$0")" && pwd)
SSH=${TOS_SSH:-ssh -o BatchMode=yes -o ConnectTimeout=5 tower-direct}
SCP=${TOS_SCP:-scp -q -o BatchMode=yes}
VERIFY=${TOS_VERIFY:-$HERE/tower-verify.sh}
RELEASES=${TOS_RELEASES:-https://releases.unraid.net/json}
PROM=${TOS_PROM:-/var/lib/node-exporter/textfile/tower_os_update.prom}
STATE=${TOS_STATE:-$HOME/.local/state/tower-os-update}
OUT=${TOS_OUT:-$HOME/backups/tower-os}
FLASH=${TOS_FLASH:-$HOME/backups/tower-flash}
BOOT_WAIT=${TOS_BOOT_WAIT:-900}
POLL=${TOS_POLL:-15}
NOW=${TOS_NOW:-$(date +%s)}
INHIBIT=/boot/config/no-autoshutdown
remote() { $SSH "$@" < /dev/null; }
log() { echo "$(date '+%F %T') $*"; }
umask 077; mkdir -p "$STATE" "$OUT"

result() { # result <result> <from> <to> <reason>: the metric line, written at once
  local tmp; mkdir -p "$(dirname "$PROM")"; tmp=$(mktemp "$PROM.XXXXXX") || return 1
  { echo '# TYPE tower_os_update_result gauge'
    printf 'tower_os_update_result{result="%s",from="%s",to="%s",reason="%s"} 1\n' "$1" "$2" "$3" "${4//\"/\'}"
    echo '# TYPE tower_os_update_last_run_timestamp_seconds gauge'
    echo "tower_os_update_last_run_timestamp_seconds $NOW"
    # the same result as a row of the update digest (AutoUpdateNightly lists auto_update_result{host="tower"}); same TYPE line as tower-update.sh's file
    echo '# TYPE auto_update_result gauge'
    printf 'auto_update_result{host="tower",project="unraid-os",tier="%s",ref="unRAIDServer",result="%s",from="%s",to="%s",reason="%s",command="%s"} 1\n' \
      "$([[ $1 == major_held ]] && echo notify || echo auto)" "$1" "$2" "$3" "${4//\"/\'}" "$([[ $1 == major_held ]] && echo 'by hand: Unraid manual zip method (tower host rules)')"; } > "$tmp"
  chmod 0644 "$tmp"; mv "$tmp" "$PROM"; log "result: $1 $2 -> $3 ${4:+($4)}"
}

if ! remote true 2>/dev/null; then log "tower asleep or unreachable: nothing checked (never woken)"; exit 0; fi
cur=$(remote "sed -n 's/^version=\"\\(.*\\)\"/\\1/p' /etc/unraid-version")
[[ $cur =~ ^[0-9]+\.[0-9]+ ]] || { log "could not read tower's version"; exit 1; }
feed=$(curl -fsS -m 60 "$RELEASES") || { result error "$cur" "" "releases.unraid.net did not answer"; exit 1; }
# newest published release of the same major, and the newest of a higher major
read -r same major < <(python3 -c '
import json, sys
cur = [int(x) for x in sys.argv[1].split(".")]
def v(s):
    try: return [int(x) for x in s.split(".")]
    except ValueError: return None
rel = [r for r in json.loads(sys.stdin.read()) if r.get("published") and r.get("public") and v(r.get("version", ""))]
newer = lambda r: v(r["version"]) > cur
same = max((r for r in rel if v(r["version"])[0] == cur[0] and newer(r)), key=lambda r: v(r["version"]), default=None)
major = max((r for r in rel if v(r["version"])[0] > cur[0]), key=lambda r: v(r["version"]), default=None)
print(same["version"] if same else "-", major["version"] if major else "-")' "$cur" <<< "$feed")
if [[ $same == - ]]; then
  if [[ $major != - ]]; then result major_held "$cur" "$major" "major: by hand (one-way)"; else result current "$cur" "$cur" ""; fi
  exit 0
fi
if ((APPLY == 0)); then result available "$cur" "$same" "check only"; exit 0; fi
field() { python3 -c 'import json,sys; print(next(r for r in json.loads(sys.stdin.read()) if r.get("version")==sys.argv[1]).get(sys.argv[2],""))' "$same" "$1" <<< "$feed"; }

own_inhibit=0
remote "test -e $INHIBIT" || { remote "touch $INHIBIT" && own_inhibit=1; }
trap '((own_inhibit)) && remote "rm -f $INHIBIT"' EXIT

if [[ -n $(remote "pgrep -x rsync >/dev/null && echo BUSY; pgrep -f mover >/dev/null && echo BUSY") ]]; then
  result skipped "$cur" "$same" "tower busy (rsync running)"; exit 0
fi

# 1. download and check the zip against releases.unraid.net, keep only the boot files
dir="$OUT/$same"; zip="$OUT/unRAIDServer-$same-x86_64.zip"
log "download $same"
curl -fsS -m 3600 -o "$zip" "$(field url)" || { result error "$cur" "$same" "download failed, nothing changed"; exit 1; }
if [[ $(md5sum "$zip" | cut -c1-32) != "$(field md5)" || $(sha256sum "$zip" | cut -c1-64) != "$(field sha256)" ]]; then
  rm -f "$zip"; result error "$cur" "$same" "zip sha256/md5 does not match releases.unraid.net, nothing changed"; exit 1
fi
rm -rf "$dir"; mkdir -p "$dir"
unzip -q -o "$zip" 'bz*' changes.txt -d "$dir" || { result error "$cur" "$same" "unzip failed, nothing changed"; exit 1; }
(cd "$dir" && sha256sum bz* changes.txt | grep -v '\.sha256$') > "$dir.manifest"
(cd "$dir" && sha256sum bz*.sha256) >> "$dir.manifest"
for s in "$dir"/bz*.sha256; do [[ $(sha256sum "${s%.sha256}" | cut -c1-64) == "$(cut -c1-64 "$s")" ]] || { result error "$cur" "$same" "$(basename "$s") does not match its file, nothing changed"; exit 1; }; done

# 2. /boot to fastpi (rollback: the boot.tar)
bk="$FLASH/auto-$(date -d "@$NOW" +%F)-pre-$same"; mkdir -p "$bk"
remote "tar -C /boot -cf - ." > "$bk/boot.tar"
names=$(tar -tf "$bk/boot.tar" 2>/dev/null)
for n in ./bzimage ./bzroot ./config/disk.cfg; do grep -qxF "$n" <<< "$names" || { result error "$cur" "$same" "/boot backup incomplete ($n), nothing changed"; exit 1; }; done
log "/boot backed up: $bk/boot.tar"

# 3. stage and swap on tower (manual method)
[[ $(remote "rm -rf /boot/next-$same && mkdir -p /boot/next-$same && echo ok") == ok ]] || { result error "$cur" "$same" "could not create /boot/next-$same, nothing changed"; exit 1; }
$SCP "$dir"/bz* "$dir/changes.txt" "tower-direct:/boot/next-$same/" && $SCP "$dir.manifest" "tower-direct:/tmp/tower-os-$same.sha256" && $SCP "$HERE/tower-os-swap.sh" "tower-direct:/tmp/tower-os-swap.sh" \
  || { result error "$cur" "$same" "upload failed, nothing changed"; exit 1; }
swap=$(remote "sh /tmp/tower-os-swap.sh $same /tmp/tower-os-$same.sha256 2>&1 | tail -1")
case $swap in
  OK*) log "swap: $swap" ;;
  BROKEN*) result error "$cur" "$same" "swap: $swap; do NOT reboot, fix /boot from $bk/boot.tar"; exit 1 ;;
  *) result error "$cur" "$same" "swap: ${swap:-no answer}"; exit 1 ;;
esac

# 4. reboot (Unraid stops the array cleanly), wait for the array
log "reboot"
remote "setsid /sbin/reboot >/dev/null 2>&1 &" || true
start=$SECONDS; down=0
while (( SECONDS - start < BOOT_WAIT )); do
  sleep "$POLL"
  if remote true 2>/dev/null; then (( down )) && remote "mountpoint -q /mnt/disk1 && grep -q '^mdState=\"STARTED\"' /var/local/emhttp/var.ini" 2>/dev/null && break
  else down=1; fi
done
if ! (( down )) || ! remote true 2>/dev/null; then result error "$cur" "$same" "not back within $BOOT_WAIT s after the reboot (plug cut 60 s needs the owner)"; exit 1; fi

# 5. functional verification (host rules)
now_v=$(remote "sed -n 's/^version=\"\\(.*\\)\"/\\1/p' /etc/unraid-version")
[[ $now_v == "$same" ]] || { result verify_failed "$cur" "$same" "booted ${now_v:-?}, not $same"; exit 1; }
out=$($VERIFY "$same" 2>&1); rc=$?
echo "$out" > "$STATE/verify.log"
if (( rc != 0 )); then result verify_failed "$cur" "$same" "$(sed -n 's/^FAILED: //p' <<< "$out" | tail -1)"; exit 1; fi
rm -f "$zip"
result updated "$cur" "$same" ""
