#!/usr/bin/env bash
# Full functional verification of tower (host rules, "Functional verification"), run on fastpi after a reboot or an update; never wakes tower.
# Usage: bin/tower-verify.sh [expected Unraid version]     Exit 0 all pass, 1 something failed (last line "FAILED: <ids>").
# Env: TV_SSH, TV_HEALTH_WAIT (300 s, only while a container is still starting), TV_TIMEOUT (60 s per remote command, the scan 900 s), TV_SCAN=0 (skip the ClamAV scan).
set -uo pipefail
case "${1:-}" in -h|--help) sed -n '2,4p' "$0" | sed 's/^# //'; echo "Next: bin/tower-post-update-check.sh all (part of this run)"; exit 0 ;; esac
HERE=$(cd "$(dirname "$0")" && pwd)
SSH=${TV_SSH:-ssh -o BatchMode=yes -o ConnectTimeout=5 tower-direct}
T() { timeout "${TV_TIMEOUT:-60}" $SSH "$@" < /dev/null 2>&1; }
PASS=0; FAILED=()
check() { if [[ $3 =~ $2 ]]; then printf '  PASS %-24s %s\n' "$1" "${3:0:70}"; PASS=$((PASS+1)); else printf '  FAIL %-24s got: %s\n' "$1" "${3:0:90}"; FAILED+=("$1"); fi; }

check ssh '^ok$' "$(T 'echo ok')"
[[ -n ${1:-} ]] && check version "^${1//./\\.}$" "$(T "sed -n 's/^version=\"\\(.*\\)\"/\\1/p' /etc/unraid-version")"
check array '^mdState="STARTED"$' "$(T 'grep ^mdState= /var/local/emhttp/var.ini')"
# every assigned disk DISK_OK (unassigned parity slots have no device)
check disks '^all DISK_OK$' "$(T "awk -F= '/^\\[/{d=\"\";s=\"\"} /^device=/{d=\$2} /^status=/{s=\$2; if (d != \"\\\"\\\"\" && s != \"\\\"DISK_OK\\\"\") bad=bad\" \"\$0} END{print bad==\"\" ? \"all DISK_OK\" : bad}' /var/local/emhttp/disks.ini")"
check mounts '^ok ok$' "$(T 'mountpoint -q /mnt/data && echo ok; mountpoint -q /mnt/disk1 && echo ok' | xargs)"
# any btrfs error counter is a hardware alarm (host rules): stop, no writes
check btrfs-stats '^0 errors$' "$(T "btrfs device stats /mnt/data | awk '\$2 != 0 {n++} END {print n+0, \"errors\"}'")"
check docker '^up$' "$(T 'docker info >/dev/null 2>&1 && echo up')"
# Docker restarts these at array start; one that is not running did not survive the boot (2026-12-17: nextcloud's secrets were in RAM)
check restart-policy '^all running$' "$(T 'docker ps -aq | xargs -r docker inspect -f "{{.Name}} {{.HostConfig.RestartPolicy.Name}} {{.State.Status}}"' | sed 's|^/||' | awk '$2 ~ /^(always|unless-stopped)$/ && $3 != "running" {b=b" "$1" "$3} END {print b == "" ? "all running" : "down:"b}')"
# wait only while a healthcheck is still starting; anything exited or unhealthy fails at once
end=$((SECONDS + ${TV_HEALTH_WAIT:-300}))
while :; do
  bad=$(T 'docker ps -a --format "{{.Names}} {{.Status}}" | grep -vE " Up .*\((healthy)\)$| Up [^(]*$"')
  [[ -z $bad || $SECONDS -ge $end ]] && break
  grep -qv 'health: starting' <<< "$bad" && break
  sleep "${TV_POLL:-15}"
done
check containers '^all up/healthy$' "${bad:-all up/healthy}"
check nc-status '"installed":true,"maintenance":false,"needsDbUpgrade":false' "$(curl -s -m 15 https://cloud.holy-grail.ch/status.php)"
check nc-login '^302 https://cloud\.holy-grail\.ch/apps/user_oidc/login/[0-9]+ 303 https://sso\.holy-grail\.ch/' "$(a=$(curl -s -m 15 -o /dev/null -w '%{http_code} %{redirect_url}' https://cloud.holy-grail.ch/login); b=$(curl -s -m 15 -o /dev/null -w '%{http_code} %{redirect_url}' "${a#* }"); echo "$a $b")"
check occ-status '^installed: true maintenance: false needsDbUpgrade: false$' "$(T 'docker exec -u www-data nextcloud php occ status' | grep -E 'installed:|maintenance:|needsDbUpgrade:' | sed 's/^ *- //' | xargs)"
check occ-setupchecks '^0 errors$' "$(T 'docker exec -u www-data nextcloud php occ setupchecks' | grep -c '✗' | sed 's/$/ errors/')"
[[ ${TV_SCAN:-1} == 1 ]] && check clamav-scan '^rc=0$' "$(TV_TIMEOUT=900 T 'docker exec clamav /scan.sh new >/dev/null 2>&1; echo rc=$?')"
post=$(timeout 600 ${TV_POSTCHECK:-$HERE/tower-post-update-check.sh} all 2>&1); check customizations '^post-update: 0 failed' "$(grep '^post-update:' <<< "$post")"
pol=$(timeout 120 ${TV_POLICY:-python3 $HERE/../checks/scripts/tower_policy.py} 2>&1); check policy '^policy: 0 violations, [0-9]+ excepted, 0 stale' "$(tail -n +1 <<< "$pol" | grep '^policy:')"

echo "verify: ${#FAILED[@]} failed, $PASS passed"
(( ${#FAILED[@]} == 0 )) || { echo "FAILED: ${FAILED[*]}"; exit 1; }
