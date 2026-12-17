#!/usr/bin/env bash
# Customization checks of tower's stacks, run on fastpi: checks/scripts/post-update-check.sh (identical copy of fastpi's) with tower's policy check (checks/scripts/tower_policy.py) as its gate.
# Usage: bin/tower-post-update-check.sh <stack|all|--list>   (stack = folder under boot/config/scripts/stacks)
# Exit 0 all pass, 1 something missing (last line "FAILED: <ids>"), 2 unknown stack. Never wakes tower: asleep = every check fails.
HERE=$(cd "$(dirname "$0")/.." && pwd)
case "${1:-}" in -h|--help) sed -n '2,4p' "$0" | sed 's/^# //'; echo "Next: checks/CUSTOMIZATIONS.md (what each id guards)"; exit 0 ;; esac
export POLICY_CHECK="python3 $HERE/checks/scripts/tower_policy.py"
exec bash "$HERE/checks/scripts/post-update-check.sh" "$@"
