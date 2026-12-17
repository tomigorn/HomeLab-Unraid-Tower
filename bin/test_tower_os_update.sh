#!/usr/bin/env bash
# Runs tower-os-update.sh against a fake tower (ssh, scp), a fake release feed (file://) and a fake zip. Usage: bin/test_tower_os_update.sh
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1 ${2:-}"; }
has() { grep -qF -- "$2" "$T/out.prom" 2>/dev/null && ok "$1" || bad "$1" "missing: $2 / have: $(grep result "$T/out.prom" 2>/dev/null)"; }
logged() { grep -qF -- "$2" "$T/ssh.log" && ok "$1" || bad "$1" "not run: $2"; }
notlogged() { grep -qF -- "$2" "$T/ssh.log" && bad "$1" "ran: $2" || ok "$1"; }

mkdir -p "$T/zip" "$T/bin" "$T/boot/config"
for f in bzfirmware bzimage bzmodules bzroot bzroot-gui changes.txt; do echo "new $f" > "$T/zip/$f"; done
for f in bzfirmware bzimage bzmodules bzroot bzroot-gui; do sha256sum "$T/zip/$f" | sed "s|  .*|  $f|" > "$T/zip/$f.sha256"; done
echo "x" > "$T/zip/license.txt"
(cd "$T/zip" && zip -q "$T/unRAIDServer-7.4.2-x86_64.zip" ./*)
MD5=$(md5sum "$T/unRAIDServer-7.4.2-x86_64.zip" | cut -c1-32); SHA=$(sha256sum "$T/unRAIDServer-7.4.2-x86_64.zip" | cut -c1-64)
feed() { # feed <md5> <sha256> [extra versions as json objects]
  printf '[%s{"version":"7.4.2","basefile":"unRAIDServer-7.4.2-x86_64.zip","url":"file://%s/unRAIDServer-7.4.2-x86_64.zip","md5":"%s","sha256":"%s","public":true,"published":true},{"version":"7.4.1","url":"file:///nope","md5":"","sha256":"","public":true,"published":true},{"version":"7.3.6","url":"file:///nope","md5":"","sha256":"","public":true,"published":true}]' "${3:+$3,}" "$T" "$1" "$2" > "$T/releases.json"; }
echo bzimage > "$T/boot/bzimage"; echo bzroot > "$T/boot/bzroot"; echo disk > "$T/boot/config/disk.cfg"

cat > "$T/ssh" <<'EOF'
#!/usr/bin/env bash
cmd=${*: -1}; echo "$cmd" >> "$T/ssh.log"
[[ -n ${FAKE_DOWN:-} ]] && exit 255
# after the reboot: down for 2 probes, then up on the new version
if [[ -e $T/rebooted ]]; then n=$(cat "$T/rebooted"); echo $((n + 1)) > "$T/rebooted"; (( n < 2 )) && exit 255; [[ -n ${FAKE_NO_BOOT:-} ]] && exit 255; fi
case "$cmd" in
  true) exit 0 ;;
  *"/etc/unraid-version"*) if [[ -e $T/rebooted ]]; then echo "${FAKE_BOOTED_VER:-7.4.2}"; else echo "${FAKE_VER:-7.4.1}"; fi ;;
  *"pgrep -x rsync"*) [[ -n ${FAKE_BUSY:-} ]] && echo BUSY; exit 0 ;;
  "tar -C /boot -cf - .") tar -C "$T/boot" -cf - . ;;
  "rm -rf /boot/next-"*) echo ok ;;
  *"sh /tmp/tower-os-swap.sh"*) echo "${FAKE_SWAP:-OK 7.4.2 staged, 7.4.1 in /boot/previous}" ;;
  *"/sbin/reboot"*) echo 0 > "$T/rebooted" ;;
  *"mountpoint -q /mnt/disk1"*) exit 0 ;;
  "test -e /boot/config/no-autoshutdown") [[ -n ${FAKE_INHIBITED:-} ]] ;;
  "touch /boot/config/no-autoshutdown"|"rm -f /boot/config/no-autoshutdown") : ;;
  *) echo "unexpected: $cmd" >&2; exit 1 ;;
esac
EOF
printf '#!/usr/bin/env bash\necho "scp $*" >> "$T/scp.log"\n' > "$T/scp"
printf '#!/usr/bin/env bash\necho "verify $*" >> "$T/verify.log"\n[[ -z ${FAKE_VERIFY_BAD:-} ]] || { echo "FAILED: btrfs device stats not 0"; exit 1; }\necho "verify: all ok"\n' > "$T/verify"
chmod +x "$T/ssh" "$T/scp" "$T/verify"
export T TOS_SSH="$T/ssh" TOS_SCP="$T/scp" TOS_VERIFY="$T/verify" TOS_RELEASES="file://$T/releases.json" TOS_PROM="$T/out.prom" TOS_STATE="$T/state" \
  TOS_OUT="$T/out" TOS_FLASH="$T/flash" TOS_BOOT_WAIT=60 TOS_POLL=0 TOS_NOW=1000000

run() { : > "$T/ssh.log"; : > "$T/scp.log"; rm -f "$T/out.prom" "$T/rebooted" "$T/verify.log"; bash "$HERE/tower-os-update.sh" "$@" > "$T/stdout" 2>&1; echo $? > "$T/rc"; }
rc() { [[ $(cat "$T/rc") == "$2" ]] && ok "$1" || bad "$1" "rc=$(cat "$T/rc"): $(tail -3 "$T/stdout")"; }

echo "== tower asleep"
feed "$MD5" "$SHA"; FAKE_DOWN=1 run --apply
[[ ! -e $T/out.prom && $(wc -l < "$T/ssh.log") == 1 ]] && ok "one probe, nothing written, never a wake" || bad "asleep" "$(cat "$T/ssh.log")"
rc "exit 0 while asleep" 0

echo "== current"
FAKE_VER=7.4.2 run --apply
has "current" 'tower_os_update_result{result="current",from="7.4.2",to="7.4.2",reason=""} 1'
has "last run" 'tower_os_update_last_run_timestamp_seconds 1000000'
[[ ! -d $T/out/7.4.2 ]] && ok "nothing downloaded" || bad "nothing downloaded"

echo "== check only"
run
has "patch offered" 'tower_os_update_result{result="available",from="7.4.1",to="7.4.2",reason="check only"} 1'
notlogged "check mode never reboots" "/sbin/reboot"

echo "== a new major is never applied"
feed "$MD5" "$SHA" '{"version":"8.0.0","url":"file:///nope","md5":"","sha256":"","public":true,"published":true}'
FAKE_VER=7.4.2 run --apply
has "major held, listed" 'tower_os_update_result{result="major_held",from="7.4.2",to="8.0.0",reason="major: by hand (one-way)"} 1'
notlogged "no reboot for a major" "/sbin/reboot"
has "major listed in the update digest (auto_update_result row)" 'auto_update_result{host="tower",project="unraid-os",tier="notify",ref="unRAIDServer",result="major_held",from="7.4.2",to="8.0.0",reason="major: by hand (one-way)",command="by hand: Unraid manual zip method (tower host rules)"} 1'
grep -q '^auto_update_last_run_timestamp_seconds' "$T/out.prom" && bad "no second last-run series (tower-update.sh owns it)" || ok "no second last-run series (tower-update.sh owns it)"
feed "$MD5" "$SHA"

echo "== apply: manual zip method, reboot, verify"
run --apply
has "updated" 'tower_os_update_result{result="updated",from="7.4.1",to="7.4.2",reason=""} 1'
has "digest row for the applied update" 'auto_update_result{host="tower",project="unraid-os",tier="auto",ref="unRAIDServer",result="updated",from="7.4.1",to="7.4.2",reason="",command=""} 1'
[[ -s $T/out/7.4.2/bzroot && -s $T/out/7.4.2/changes.txt && ! -e $T/out/7.4.2/license.txt ]] && ok "only bz* + changes.txt extracted" || bad "extracted" "$(ls "$T/out/7.4.2" 2>&1)"
tar -tf "$T"/flash/auto-*-pre-7.4.2/boot.tar 2>/dev/null | grep -qx './config/disk.cfg' && ok "/boot backed up to fastpi first" || bad "/boot backed up first"
grep -q 'bzroot' "$T/scp.log" && grep -q ':/boot/next-7.4.2/' "$T/scp.log" && ok "uploaded to /boot/next-7.4.2" || bad "uploaded" "$(cat "$T/scp.log")"
logged "swap per the manual method" "sh /tmp/tower-os-swap.sh 7.4.2"
logged "reboot" "/sbin/reboot"
grep -q 'verify 7.4.2' "$T/verify.log" 2>/dev/null && ok "full verification after the boot, on the new version" || bad "verification after the boot"
rc "exit 0" 0
[[ $(grep -n '/sbin/reboot' "$T/ssh.log" | cut -d: -f1) -gt $(grep -n 'tower-os-swap' "$T/ssh.log" | cut -d: -f1) ]] && ok "swap before reboot" || bad "swap before reboot"

echo "== tower busy (rsync): nothing done"
FAKE_BUSY=1 run --apply
has "skipped" 'tower_os_update_result{result="skipped",from="7.4.1",to="7.4.2",reason="tower busy (rsync running)"} 1'
notlogged "no reboot while busy" "/sbin/reboot"

echo "== checksum mismatch: nothing uploaded"
feed "$MD5" "0000000000000000000000000000000000000000000000000000000000000000"; rm -rf "$T/out"
run --apply
has "error, checksum" 'tower_os_update_result{result="error",from="7.4.1",to="7.4.2",reason="zip sha256/md5 does not match releases.unraid.net, nothing changed"} 1'
[[ ! -s $T/scp.log ]] && ok "nothing uploaded" || bad "nothing uploaded"
notlogged "no reboot" "/sbin/reboot"
rc "exit 1" 1
feed "$MD5" "$SHA"

echo "== swap failed or broken: no reboot"
FAKE_SWAP="FAIL staged files on the stick do not match" run --apply
has "swap FAIL: error, old version stays" 'tower_os_update_result{result="error",from="7.4.1",to="7.4.2",reason="swap: FAIL staged files on the stick do not match"} 1'
notlogged "no reboot after FAIL" "/sbin/reboot"
FAKE_SWAP="BROKEN in-place checksum after the swap, revert incomplete" run --apply
grep -qF 'reason="swap: BROKEN in-place checksum after the swap, revert incomplete; do NOT reboot, fix /boot from' "$T/out.prom" && ok "BROKEN says do not reboot" || bad "BROKEN says do not reboot" "$(cat "$T/out.prom")"
notlogged "no reboot after BROKEN" "/sbin/reboot"

echo "== verification fails after the boot"
FAKE_VERIFY_BAD=1 run --apply
has "verify_failed" 'tower_os_update_result{result="verify_failed",from="7.4.1",to="7.4.2",reason="btrfs device stats not 0"} 1'
rc "exit 1" 1

echo "== boots the wrong version"
FAKE_BOOTED_VER=7.4.1 run --apply
has "verify_failed on the old version" 'tower_os_update_result{result="verify_failed",from="7.4.1",to="7.4.2",reason="booted 7.4.1, not 7.4.2"} 1'

echo "== does not come back"
FAKE_NO_BOOT=1 run --apply
has "error, not back" 'tower_os_update_result{result="error",from="7.4.1",to="7.4.2",reason="not back within 60 s after the reboot (plug cut 60 s needs the owner)"} 1'
rc "exit 1" 1

echo "== inhibit"
run --apply
logged "keeps tower awake" "touch /boot/config/no-autoshutdown"
logged "releases its own inhibit" "rm -f /boot/config/no-autoshutdown"
FAKE_INHIBITED=1 run --apply
notlogged "leaves someone else's inhibit" "rm -f /boot/config/no-autoshutdown"

echo "== tower-os-swap.sh on a fake /boot"
B=$T/swapboot; mkdir -p "$B/next-7.4.2" "$B/previous"
for f in bzfirmware bzimage bzmodules bzroot bzroot-gui changes.txt; do echo "old $f" > "$B/$f"; done
for f in bzfirmware bzimage bzmodules bzroot bzroot-gui; do sha256sum "$B/$f" | sed "s|  .*|  $f|" > "$B/$f.sha256"; done
echo old-previous > "$B/previous/bzimage"
cp "$T"/zip/bz* "$T/zip/changes.txt" "$B/next-7.4.2/"
(cd "$B/next-7.4.2" && sha256sum bz* changes.txt) > "$T/manifest"
out=$(BOOT=$B sh "$HERE/tower-os-swap.sh" 7.4.2 "$T/manifest" 2>/dev/null | tail -1)
[[ $out == OK* && $(cat "$B/bzroot") == "new bzroot" && $(cat "$B/previous/bzroot") == "old bzroot" && ! -d $B/next-7.4.2 ]] && ok "swap: new files in /boot, old ones in /boot/previous" || bad "swap OK" "$out"
mkdir -p "$B/next-7.4.3"; cp "$T"/zip/bz* "$T/zip/changes.txt" "$B/next-7.4.3/"; echo tampered > "$B/next-7.4.3/bzroot"
out=$(BOOT=$B sh "$HERE/tower-os-swap.sh" 7.4.3 "$T/manifest" 2>/dev/null | tail -1)
[[ $out == FAIL* && $(cat "$B/bzroot") == "new bzroot" ]] && ok "swap: staged mismatch changes nothing" || bad "swap FAIL" "$out"

echo "== --help"
bash "$HERE/tower-os-update.sh" --help | grep -q Usage && ok "--help" || bad "--help"
bash "$HERE/tower-os-update.sh" --bogus >/dev/null 2>&1; [[ $? == 2 ]] && ok "unknown option: exit 2" || bad "unknown option"

echo "passed $PASS, failed $FAIL"
[[ $FAIL == 0 ]]
