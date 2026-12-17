# Updates on tower

| What | How | When |
|---|---|---|
| Plugins (Community Applications, Fix Common Problems, Tips and Tweaks, User Scripts) | `bin/tower-update.sh --apply` on fastpi: `plugin checkall`, `plugin update <name>.plg`; check = new version registered + web UI answers; rollback = the old `.plg` (kept on fastpi in `~/backups/tower-images/plugins/<date>/`) `plugin install … forced` | automatic |
| Stack images: `cup-agent` (`cup`, `docker-socket-proxy`, `socat`), `nextcloud` (`nextcloud`, `postgres`, `redis`); refs from `stacks/<stack>/up.sh` on tower | new digest of the same tag (amd64 config digest via `skopeo inspect`) → 24 h cool-down → nextcloud: `bin/tower-nextcloud-backup.sh pre-update` first (pg_dump + globals to `~/backups/tower-nextcloud-db/`, read-only snapshots `pre-update-<date>`; failed = nothing changed) → `skopeo copy --override-arch amd64` → old image tagged `rollback.invalid/<repo>:<date>-tower` (newest 3 kept) → `pv -L 8m \| docker load` → `up.sh`; check = every container of the stack running, 0 restarts, healthy + `bin/tower-post-update-check.sh <stack>` (customizations + container policy); rollback = old image re-tagged + `up.sh`, checked the same way. Data is not restored: only images that keep the Nextcloud version and the Postgres major are applied | automatic (weekly maintenance and nightly while awake) |
| One-way images: new Nextcloud version (`occ upgrade`), new Postgres major | `major_held` row with from/to, never applied | by hand: backup script, then load + `up.sh` (docs/02-build-order.md) |
| Unraid OS patch/minor (same major) | `bin/tower-os-update.sh --apply`, last step of the weekly maintenance after the backups: newest release of the same major from `releases.unraid.net/json` → zip md5 + sha256 checked → `/boot` to `~/backups/tower-flash/auto-<date>-pre-<v>/boot.tar` → manual method (`bin/tower-os-swap.sh`: bz* + changes.txt, old ones to `/boot/previous`) → reboot → `bin/tower-verify.sh` (host rules' functional verification). Rollback by hand: `/boot/previous` or the boot.tar | automatic (weekly) |
| Unraid OS major | `major_held` row, never applied | by hand (yes first) |
| clamav-local | `bin/clamav-image.sh` | by hand |

| | |
|---|---|
| Timer | fastpi user timer `tower-update.timer` (`fastpi/tower-update/`): hourly 22:41–05:41 except 02:xx; the script runs once a day and only while tower is awake (`ssh tower-direct` never wakes it) |
| Idle shutdown | while applying, the script sets `/boot/config/no-autoshutdown` and removes it again (only its own) |
| Results | `auto_update_result{host="tower"}` in `/var/lib/node-exporter/textfile/auto_update_tower.prom` and (project `unraid-os`) `tower_os_update.prom` → fastpi's digest ("automatic updates last night", one-way ones ✋) |
| Alerts (Telegram + email, critical) | `TowerUpdateFailed` (rolled_back or error, a day after the run), `TowerOsUpdateFailed` (error, verify_failed), `AutoUpdateRollbackFailed` (rollback_failed), `TowerMaintenanceFailed`/`Stale`/`NeverRan` (fastpi `grafana/prometheus/rules/tower-updates.yml`, `tower-maintenance.yml`) |
| Weekly | fastpi `tower-maintenance.timer` Sat 03:20 (Docker/Tower-Waker README "Weekly maintenance"): wake, updater, flash backup, backup-local, then the OS update |
| Checks | `bin/tower-post-update-check.sh all` (checks/CUSTOMIZATIONS.md), `python3 checks/scripts/tower_policy.py`, `bin/tower-verify.sh [version]` |
| Install | `install -m 0644 fastpi/tower-update/tower-update.{service,timer} ~/.config/systemd/user/ && systemctl --user daemon-reload && systemctl --user enable --now tower-update.timer` |
| By hand | `bin/tower-update.sh` (check only, changes nothing), `bin/tower-update.sh --apply`; `TU_ONCE_A_DAY=0` for a second run the same day; `bin/tower-os-update.sh` (check only) |
| Rollback drill | `TU_ONCE_A_DAY=0 TU_COOLDOWN_HOURS=0 TU_STACKS=cup-agent TU_FORCE_FAIL=cup-agent bin/tower-update.sh --apply` (needs a due image; never on nextcloud) |
| Test | `bash bin/test_tower_update.sh`, `bash bin/test_tower_os_update.sh` (fake tower, registry, release feed), `python3 checks/tests/test_tower_policy.py` (incl. parity with fastpi), `TOWER=1 checks/tests/test_stack_template.sh` |
| Pause | `systemctl --user disable --now tower-update.timer` |

## Decisions
- 2026-12-01 owner: hardware fault closed (cause was the PSU), board kept, the updater keeps applying changes.
- 2026-12-01 owner: Nextcloud 34.0.6 applied (34.0.6.2).

- 2026-12-17 owner OK: Nextcloud 34.0.6.2 → 35.0.4.3 (major, PHP 8.5.13, entrypoint ran the upgrade) and postgres:16-alpine rebuilt image (16.16 → 16.16, no on-disk change). Before: `pg_dump` + globals in fastpi `~/backups/tower-nextcloud-db/2026-12-17-pre-35.0.4*`, read-only snapshots `pre-35-20261217` of `nextcloud` + `appdata`. Rollback images `rollback.invalid/{nextcloud,postgres}:2026-12-17-tower`. Apps updated with it: user_oidc 8.13.0 unchanged, files_lock 35.0.1, office 1.1.0, twofactor_totp 17.1.0.
- 2026-12-17 owner OK (safe updates only): Unraid 7.4.1 and all plugins already current; `alpine/socat:latest` new digest (updater, cool-down skipped: image from 12-12); `nextcloud:stable-apache` rebuild, Nextcloud 35.0.4.3 unchanged (`version.php` equal, no `occ upgrade`), PHP 8.5.13 → 8.5.14; before: `~/backups/tower-nextcloud-db/2026-12-17-pre-php8.5.14*`, snapshots `pre-php8514-20261217`; rollback `rollback.invalid/nextcloud:2026-12-17b-tower`. `clamav-local` rebuilt on Alpine 3.24.4 → 3.25.1 (ClamAV 1.4.7 unchanged), rollback `rollback.invalid/clamav-local:2026-12-17-tower`.
- 2026-12-17 owner OK (spec same-setup-as-fastpi): stack images update themselves with backup and rollback, Unraid patch/minor weekly with reboot and verification; one-way updates stay by hand. Drill 23:15: socat new image loaded, forced failure, old image re-tagged, `up.sh`, verified (`rolled_back`); then updated for real (23:18).
