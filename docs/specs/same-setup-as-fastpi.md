# Same project setup, updates and rollback as fastpi and beefy

## Goal
tower's containers follow the same template, container rules and secret handling as fastpi and beefy, and update themselves in the weekly maintenance wake with automatic rollback; a failed or rolled-back update notifies the owner.

## Done-list
| # | Item | Verified by |
|---|---|---|
| 1 | Containers stay on `up.sh`/`down.sh` (`docker run`, owner 2026-12-17); every stack has the same parts as the template: `up.sh`, `down.sh`, `.env.example` (= `.env` without secret values), secrets only in gitignored `secrets/` (600), fixed IPs | template test over `boot/config/scripts/stacks/*` |
| 2 | Container rules checked on the running containers (`docker inspect`: user, read-only, cap_drop, no-new-privileges, memory limit, fixed IP, no `docker.sock` except via proxy), same rules and exception format as fastpi's `policy_check.py`; tower exceptions with reasons; 0 violations | the real command on tower |
| 3 | Shared logic stays identical where it can: the rule list and exception parser come from fastpi's `policy_check.py` (copy), only the input differs | parity test |
| 4 | `CUSTOMIZATIONS.md` + `post-update-check.sh`, one check per customization | `post-update-check.sh all` green |
| 5 | `bin/tower-update.sh --apply` gets the same rollback as `update-project.sh`: old image kept as `rollback.invalid/…`, data backup first for stateful stacks, verify, on failure re-tag the old image and rerun `up.sh`; rollback drill | drill output |
| 6 | Weekly maintenance wake (Sat 03:20, exists) runs: plugin updates, Unraid OS patch/minor (host file method), container digests with rollback, reboot when needed with the full functional verification | first real run's log |
| 7 | Notification: failed update, rollback, failed verification or missed weekly run → Telegram + email (fastpi Alertmanager) | forced failure → alert arrives |
| 8 | One-way updates (Nextcloud `occ upgrade`, Postgres major, Unraid major) never automatic: listed in the weekly digest | digest |
| 9 | Parity test against fastpi's copies; docs (README, updates.md, host file) | test, review |

## Untouched
- Nextcloud data and DB content; the array and pool; backup jobs.
- Waker logic and idle power-off.

## Decisions
- 2026-12-17 owner: "same setup on ai-server and on tower … secrets don't leak"; "updating everything possible automatically, with rollback; on fail, notify me".
- 2026-12-17 owner: keep the `docker run` scripts (1B), check the rules on the running containers; shared scripts as identical copies + parity test (2A).
- 2026-12-17 owner OK ("as you recommend"): spec approved, weekly run (existing Sat 03:20 wake).

## Status (2026-12-17, verifier 9/9)
| # | State | Evidence |
|---|---|---|
| 1 | ✅ | `TOWER=1 checks/tests/test_stack_template.sh` 25/0; networks recreated on their subnets after dump + snapshots `pre-fixed-ip-20261217`; Nextcloud status, occ, SSO redirect ok |
| 2 | ✅ | `python3 checks/scripts/tower_policy.py`: 0 violations, 16 reviewed exceptions |
| 3 | 🔨 | parity test green; the `policy_check.py` copy is not committed: the pre-commit leak hook flags its regex lines (owner decision) |
| 4 | ✅ | `bin/tower-post-update-check.sh all` 26/0 |
| 5 | ✅ | drill 23:15: forced failure on socat, old image re-tagged, `up.sh`, `rolled_back` verified |
| 6 | 🔨 | real maintenance run 23:24: 5/5 steps (OS current); reboot branch tested with fakes only, live after the next Unraid patch |
| 7 | ✅ | `TowerUpdateFailed` fired 23:14:19, Telegram + email sent 23:14:51 |
| 8 | 🔨 | `major_held` rows in the nightly update digest; the Monday weekly digest (fastpi `weekly-digest.yml`) does not list them yet |
| 9 | 🔨 | tests, README, updates.md done; host file (claude-config) not changed |

