#!/usr/bin/env bash
# Every stack under boot/config/scripts/stacks has the template's parts: up.sh, down.sh, .env.example (= the secrets file's keys, no values), secrets only in the gitignored /boot/config/secrets (600, checked on tower), fixed IPs, no secret value in env.
# Usage: checks/tests/test_stack_template.sh            repo only
#        TOWER=1 checks/tests/test_stack_template.sh    also the live secrets files on tower (ssh tower-direct, never wakes it)
REPO=$(cd "$(dirname "$0")/../.." && pwd)
STACKS=${STACKS_DIR:-$REPO/boot/config/scripts/stacks}
SSH=${TT_SSH:-ssh -o BatchMode=yes -o ConnectTimeout=5 tower-direct}
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1 ${2:-}"; }
keys() { sed -n 's/^\([A-Z][A-Z0-9_]*\)=.*/\1/p' | sort; }

for d in "$STACKS"/*/; do
  s=$(basename "$d"); up=$d/up.sh
  echo "== $s"
  for f in up.sh down.sh .env.example; do [[ -f $d/$f ]] && ok "$s: $f" || bad "$s: $f" "missing"; done
  [[ -f $up ]] || continue
  runs=$(grep -c 'docker run -d' "$up"); ips=$(grep -cE '^\s*--ip "?[0-9$]' "$up")
  [[ $runs -gt 0 && $runs == "$ips" ]] && ok "$s: fixed IP on every container ($runs)" || bad "$s: fixed IP on every container" "docker run -d: $runs, --ip: $ips"
  nets=$(grep -c 'docker network create' "$up"); subs=$(grep 'docker network create' "$up" | grep -c -- '--subnet')
  [[ $nets == "$subs" ]] && ok "$s: every network has a fixed subnet ($nets)" || bad "$s: every network has a fixed subnet" "$nets created, $subs with --subnet"
  grep -nE -- '-e [A-Z_]*(PASSWORD|SECRET|TOKEN|KEY)=' "$up" | grep -v '_FILE=' > /tmp/tt.$$ && bad "$s: no secret passed as env value" "$(cat /tmp/tt.$$)" || ok "$s: no secret passed as env value"
  rm -f /tmp/tt.$$
  # Docker restarts containers at array start before any up.sh runs: a bind source in RAM (/run, /tmp) is gone then, and Docker makes an empty dir in its place (2026-12-17 reboot: nextcloud exit 127)
  ram=$(python3 - "$up" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
defs = dict(re.findall(r'^\s*([A-Z_][A-Z0-9_]*)="([^"$]*)"', src, re.M))
for m in re.finditer(r'-v\s+"?([^":\s]+)', src):
    path = re.sub(r'\$\{?([A-Z_][A-Z0-9_]*)\}?', lambda v: defs.get(v.group(1), v.group(0)), m.group(1))
    if re.match(r'/(run|tmp|dev/shm)/', path):
        print(path)
PY
)
  [[ -z $ram ]] && ok "$s: no bind mount from RAM (survives a reboot)" || bad "$s: no bind mount from RAM (survives a reboot)" "$(xargs <<< "$ram")"
  sec=$(grep -oE '/boot/config/secrets/[A-Za-z0-9_.-]+\.env' "$up" | head -1)
  example=$(keys < "$d/.env.example" 2>/dev/null)
  if [[ -z $sec ]]; then
    [[ -z $example ]] && ok "$s: no secrets, .env.example lists none" || bad "$s: .env.example lists keys but up.sh reads no secrets file"
    continue
  fi
  git -C "$REPO" check-ignore -q "boot${sec#/boot}" && ok "$s: $sec is gitignored" || bad "$s: $sec is gitignored"
  [[ -n $example ]] && ok "$s: .env.example lists the keys" || bad "$s: .env.example lists the keys"
  grep -qE '^[A-Z][A-Z0-9_]*=.+' "$d/.env.example" && bad "$s: .env.example holds no values" || ok "$s: .env.example holds no values"
  if [[ ${TOWER:-0} == 1 ]]; then
    live=$($SSH "sed -n 's/^\\([A-Z][A-Z0-9_]*\\)=.*/\\1/p' $sec | sort; stat -c 'MODE=%a' $sec" < /dev/null 2>/dev/null)
    [[ -n $live ]] || { bad "$s: live $sec readable on tower" "tower asleep or file missing"; continue; }
    [[ $(grep -v '^MODE=' <<<"$live") == "$example" ]] && ok "$s: .env.example keys = live $sec keys" || bad "$s: .env.example keys = live keys" "live: $(grep -v '^MODE=' <<<"$live" | xargs)"
    [[ $(grep '^MODE=' <<<"$live") == MODE=600 ]] && ok "$s: live $sec is 600" || bad "$s: live $sec is 600" "$(grep '^MODE=' <<<"$live")"
  fi
done
echo "passed $PASS, failed $FAIL"
[[ $FAIL == 0 ]]
