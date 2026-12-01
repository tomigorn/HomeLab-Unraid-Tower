#!/usr/bin/env bash
# Runs the idle-shutdown User Script against fake system tools and files. Usage: bin/test_idle_shutdown.sh
HERE=$(cd "$(dirname "$0")" && pwd)
S="$HERE/../boot/config/plugins/user.scripts/scripts/idle-shutdown/script"
grep -q 'POWERDOWN=${POWERDOWN:-' "$S" || { echo "script has no POWERDOWN override, refusing to run it here"; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1 ${2:-}"; }

stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
mkdir -p "$T/bin" "$T/data"
stub logger ':'
stub who ':'
stub smbstatus ':'
stub smartctl ':'
stub pgrep 'exit 1'
stub ethtool 'echo "ethtool $*" >> "$T/calls"; [[ $# == 1 ]] && echo "	Wake-on: g"; exit 0'
stub ss 'for p in ${FAKE_SS:-}; do [[ "$*" == *":$p )"* ]] && echo "0 0 192.168.1.101:$p 192.168.1.50:5000"; done; exit 0'
stub docker 'case "$1" in
  ps) echo nextcloud ;;
  logs) cat "$T/nclog" ;;
  exec) exit 1 ;;
esac'
# btrfs find-new is inclusive: it lists extents whose generation is >= the one given.
stub btrfs 'if [[ "$1 $2" == "subvolume find-new" ]]; then
  if [[ $4 == 18446744073709551615 ]]; then echo "transid marker was $(cat "$T/gen")"; exit 0; fi
  awk -v g="$4" "\$14 >= g" "$T/extents"; echo "transid marker was $(cat "$T/gen")"
fi; exit 0'
stub powerdown 'echo powerdown >> "$T/calls"'

export T PATH="$T/bin:$PATH" INHIBIT_FILE="$T/no-autoshutdown" STATE_FILE="$T/state" METRICS_FILE="$T/tower-idle.prom" \
  DISKSTATS="$T/diskstats" VAR_INI="$T/var.ini" NC_DATA="$T/data" POWERDOWN="$T/bin/powerdown" NOTIFY_LIB=/nonexistent

disks() { printf '   8      16 sdb 1 0 100 0 1 0 %s 0 0 0 0\n   8      32 sdc 1 0 100 0 1 0 %s 0 0 0 0\n   8      48 sdd 1 0 100 0 1 0 %s 0 0 0 0\n' "$1" "$2" "$2" > "$T/diskstats"; }
extent() { echo "inode 595 file offset 0 len $3 disk start 1 offset 0 gen $1 flags COMPRESS $2" >> "$T/extents"; }
reset() { rm -f "$T/state" "$T/calls" "$T/no-autoshutdown" "$T/tower-idle.prom"; : > "$T/extents"; : > "$T/nclog"; echo 'mdResync="0"' > "$T/var.ini"; echo 1346 > "$T/gen"; disks 1000 5000; unset FAKE_SS; }
run() { bash "$S" > "$T/out" 2>&1; }
busy() { grep -q "BUSY" "$T/out" && grep -q "$1" "$T/out"; }
metric() { grep -qF -- "$1" "$T/tower-idle.prom" 2>/dev/null; }

echo "first run: no state yet"
reset; run
grep -q "idle for 5m (1/3 checks)" "$T/out" && ok "counts the first idle check" || bad "counts the first idle check" "$(cat "$T/out")"
metric 'tower_idle_checks 1' && metric 'tower_idle_required_checks 3' && ok "metrics: idle checks" || bad "metrics: idle checks" "$(cat "$T/tower-idle.prom" 2>/dev/null)"
metric 'tower_idle_updated_timestamp_seconds ' && metric 'tower_boot_time_seconds ' && ok "metrics: timestamps" || bad "metrics: timestamps"
! grep -q 'tower_idle_busy{' "$T/tower-idle.prom" && ok "metrics: no busy reason while idle" || bad "metrics: no busy reason while idle"

echo "probes and Nextcloud's own requests are not use"
cat > "$T/nclog" <<'EOF'
192.168.1.2 - - [30/Nov/2026:01:40:55 +0000] "GET /login HTTP/1.1" 302 1435 "-" "Blackbox-Exporter/0.29.1"
192.168.1.2 - - [30/Nov/2026:01:41:00 +0000] "GET /login HTTP/1.1" 302 1435 "-" "Blackbox Exporter/0.24.0"
192.168.1.101 - - [30/Nov/2026:01:41:05 +0000] "GET /data/.ncdata HTTP/1.1" 200 120 "-" "Nextcloud-Server-Crawler/34.0.5"
192.168.1.2 - - [30/Nov/2026:01:41:07 +0000] "GET /status.php HTTP/1.1" 200 120 "-" "Mozilla/5.0"
EOF
run
grep -q "idle for 10m (2/3 checks)" "$T/out" && ok "probe, crawler and status.php ignored" || bad "probe, crawler and status.php ignored" "$(cat "$T/out")"

echo "a real Nextcloud request is use"
echo '192.168.1.2 - - [30/Nov/2026:01:42:00 +0000] "GET /apps/files/ HTTP/1.1" 200 9000 "-" "Mozilla/5.0 (X11; Linux x86_64) Firefox/140.0"' >> "$T/nclog"
run
busy "1 Nextcloud request(s)" && ok "browser request counts" || bad "browser request counts" "$(cat "$T/out")"
metric 'tower_idle_busy{reason="nextcloud_requests"} 1' && metric 'tower_idle_checks 0' && ok "metrics: busy reason and reset counter" || bad "metrics: busy reason and reset counter" "$(cat "$T/tower-idle.prom")"

echo "user data subvolume: only new user data counts"
reset; extent 1346 data/appdata_ocug7ks3rc7y/appstore/apps.json 7143424; extent 1346 data/alice/files/old.pdf 2097152
run; disks 1016 5000; run; run
grep -q "idle for 5m (1/3 checks)" "$T/out" && ok "extents of the generation already seen are not new" || bad "extents of the generation already seen are not new" "$(cat "$T/out")"
echo 1347 > "$T/gen"; extent 1347 data/appdata_ocug7ks3rc7y/preview/1/2/3/4096-4096.jpg 5242880; extent 1347 data/nextcloud.log 2097152
run
grep -q "idle for 10m (2/3 checks)" "$T/out" && ok "app data and logs are not user data" || bad "app data and logs are not user data" "$(cat "$T/out")"
echo 1348 > "$T/gen"; extent 1348 'data/alice/files/My Photos/new one.jpg' 2097152
run
busy "received 2048 KiB" && ok "a new user file counts" || bad "a new user file counts" "$(cat "$T/out")"
metric 'tower_idle_busy{reason="user_data"} 1' && ok "metrics: user_data reason" || bad "metrics: user_data reason"

echo "connections, inhibit file, chunked uploads"
reset; FAKE_SS="22 445" run
busy "1 SSH connection(s)" && busy "1 SMB connection(s)" && ok "ssh and smb connections count" || bad "ssh and smb connections count" "$(cat "$T/out")"
metric 'tower_idle_busy{reason="ssh"} 1' && metric 'tower_idle_busy{reason="smb"} 1' && ok "metrics: ssh and smb reasons" || bad "metrics: ssh and smb reasons"
reset; touch "$T/no-autoshutdown"; run
busy "inhibit file present" && metric 'tower_idle_busy{reason="inhibit"} 1' && ok "inhibit file keeps it awake" || bad "inhibit file keeps it awake" "$(cat "$T/out")"
reset; mkdir -p "$T/data/alice/uploads/web-file-upload-1"; touch "$T/data/alice/uploads/web-file-upload-1/00001"; run
busy "upload in progress" && metric 'tower_idle_busy{reason="nextcloud_upload"} 1' && ok "chunked upload keeps it awake" || bad "chunked upload keeps it awake" "$(cat "$T/out")"
rm -rf "$T/data/alice"

echo "SMR disk writes"
reset; run; disks 1016 5000; run
busy "sdb wrote 16 sectors" && metric 'tower_idle_busy{reason="hdd_writes"} 1' && ok "any HDD write resets" || bad "any HDD write resets" "$(cat "$T/out")"

echo "power down after 15 min when the SMR disk is settled"
reset; for _ in 1 2; do run; done
[[ ! -e "$T/calls" ]] && ok "no power down before 3 checks" || bad "no power down before 3 checks" "$(cat "$T/calls")"
run
grep -q "idle threshold reached" "$T/out" && grep -qx powerdown "$T/calls" && ok "powers down at the 3rd idle check" || bad "powers down at the 3rd idle check" "$(cat "$T/out")"
grep -q "ethtool -s eth0 wol g" "$T/calls" && ok "re-arms WoL before powerdown" || bad "re-arms WoL before powerdown"
metric 'tower_idle_checks 3' && metric 'tower_idle_powerdown_timestamp_seconds ' && ok "metrics: power down recorded" || bad "metrics: power down recorded" "$(cat "$T/tower-idle.prom")"

echo "after an HDD write the SMR disk gets 30 min without writes"
reset; run; disks 1016 5000; run
metric 'tower_idle_hdd_quiet_checks 0' && metric 'tower_idle_hdd_required_checks 6' && ok "metrics: HDD settle reset" || bad "metrics: HDD settle reset" "$(cat "$T/tower-idle.prom")"
for _ in 1 2 3; do run; done
[[ ! -e "$T/calls" ]] && grep -q "SMR settle 3/6" "$T/out" && ok "no power down after 15 min idle while the HDD settles" || bad "no power down after 15 min idle while the HDD settles" "$(cat "$T/out")"
FAKE_SS=22 run; run
[[ ! -e "$T/calls" ]] && metric 'tower_idle_hdd_quiet_checks 5' && ok "other busy reasons do not reset the HDD settle" || bad "other busy reasons do not reset the HDD settle" "$(cat "$T/tower-idle.prom")"
run
[[ ! -e "$T/calls" ]] && ok "idle counter still restarts after the other reason" || bad "idle counter still restarts after the other reason" "$(cat "$T/out")"
run
grep -qx powerdown "$T/calls" 2>/dev/null && ok "powers down once 30 min HDD quiet and 15 min idle" || bad "powers down once 30 min HDD quiet and 15 min idle" "$(cat "$T/out")"

echo
echo "$PASS passed, $FAIL failed"
[[ $FAIL == 0 ]]
