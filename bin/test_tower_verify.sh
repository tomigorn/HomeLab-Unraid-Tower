#!/usr/bin/env bash
# Runs tower-verify.sh against a fake tower (ssh), curl and checks. Usage: bin/test_tower_verify.sh
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1 ${2:-}"; }
mkdir -p "$T/bin"
cat > "$T/ssh" <<'EOF'
#!/usr/bin/env bash
cmd=${*: -1}
case "$cmd" in
  "echo ok") echo ok ;;
  *unraid-version*) echo 7.4.1 ;;
  *"^mdState="*) echo 'mdState="STARTED"' ;;
  *disks.ini*) echo "all DISK_OK" ;;
  *"mountpoint -q /mnt/data"*) printf 'ok\nok\n' ;;
  *"btrfs device stats"*) echo "0 errors" ;;
  *"docker info"*) echo up ;;
  *"RestartPolicy"*) if [[ -n ${FAKE_NC_DOWN:-} ]]; then printf 'nextcloud unless-stopped exited\nclamav unless-stopped running\n'; else printf 'nextcloud unless-stopped running\nclamav unless-stopped running\n'; fi ;;
  *"docker ps -a --format"*) if [[ -n ${FAKE_NC_DOWN:-} ]]; then echo "nextcloud Exited (127) 3 minutes ago"; fi ;;
  *"occ status"*) [[ -n ${FAKE_NC_DOWN:-} ]] && { echo "Error response from daemon: container is not running"; exit 1; }; printf '  - installed: true\n  - maintenance: false\n  - needsDbUpgrade: false\n' ;;
  *"occ setupchecks"*) [[ -n ${FAKE_NC_DOWN:-} ]] && exit 1; echo "✓ fine" ;;
  *"/scan.sh new"*) echo rc=0 ;;
  *) echo "unexpected: $cmd" >&2; exit 1 ;;
esac
EOF
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
url=${*: -1}
[[ -n ${FAKE_NC_DOWN:-} ]] && { echo "503 "; exit 0; }
case "$url" in
  */status.php) echo '{"installed":true,"maintenance":false,"needsDbUpgrade":false}' ;;
  */login) echo "302 https://cloud.holy-grail.ch/apps/user_oidc/login/1" ;;
  */user_oidc/login/1) echo "303 https://sso.holy-grail.ch/application/o/authorize/?x" ;;
esac
EOF
printf '#!/usr/bin/env bash\necho "post-update: 0 failed, 3 passed"\n' > "$T/bin/postcheck"
printf '#!/usr/bin/env bash\necho "policy: 0 violations, 1 excepted, 0 stale exceptions"\n' > "$T/bin/policy"
chmod +x "$T/ssh" "$T/bin/"*
export PATH="$T/bin:$PATH" TV_SSH="$T/ssh" TV_POSTCHECK="$T/bin/postcheck" TV_POLICY="$T/bin/policy" TV_HEALTH_WAIT=300 TV_POLL=1

echo "== healthy tower"
out=$(bash "$HERE/tower-verify.sh" 7.4.1 2>&1); rc=$?
[[ $rc == 0 ]] && grep -q 'verify: 0 failed' <<< "$out" && ok "all pass" || bad "all pass" "$(grep FAIL <<< "$out")"
grep -q 'PASS restart-policy' <<< "$out" && ok "restart-policy checked" || bad "restart-policy checked"

echo "== a container Docker should have restarted is down (the 2026-12-17 reboot)"
start=$SECONDS
out=$(FAKE_NC_DOWN=1 timeout 120 bash "$HERE/tower-verify.sh" 7.4.1 2>&1); rc=$?
(( SECONDS - start < 30 )) && ok "fails fast, no 300 s health wait ($((SECONDS - start)) s)" || bad "fails fast" "$((SECONDS - start)) s, rc=$rc"
[[ $rc == 1 ]] && ok "exit 1" || bad "exit 1" "rc=$rc"
grep -q 'FAIL restart-policy .*nextcloud' <<< "$out" && ok "names the container that is down" || bad "names the container" "$(grep restart <<< "$out")"
grep -q '^FAILED: .*restart-policy' <<< "$out" && ok "listed in FAILED" || bad "listed in FAILED" "$(tail -1 <<< "$out")"

echo "passed $PASS, failed $FAIL"
[[ $FAIL == 0 ]]
