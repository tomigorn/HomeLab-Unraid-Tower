# Updates on tower

| What | How | When |
|---|---|---|
| Plugins (Community Applications, Fix Common Problems, Tips and Tweaks, User Scripts) | `bin/tower-update.sh --apply` on fastpi: `plugin checkall`, `plugin update <name>.plg`; check = new version registered + web UI answers; rollback = the old `.plg` (kept on fastpi in `~/backups/tower-images/plugins/<date>/`) `plugin install … forced` | automatic |
| Cup agent images (`cup`, `docker-socket-proxy`, `socat`, refs from `stacks/cup-agent/up.sh` on tower) | new digest of the same tag (amd64 config digest via `skopeo inspect`) → 24 h cool-down → `skopeo copy --override-arch amd64` to a tar on fastpi → old image tagged `rollback.invalid/<repo>:<date>-tower` → `pv -L 8m \| docker load` → `up.sh`; check = 3 containers running with 0 restarts + `http://192.168.1.101:8000/api/v3/json` lists images; rollback = old image re-tagged + `up.sh` | automatic |
| Nextcloud stack (`nextcloud`, `postgres`, `redis`) | reported only: Nextcloud migrates its data on a new image and `up.sh` recreates the whole stack | by hand (docs/02-build-order.md) |
| Unraid OS | reported only (`UnraidUpdateAvailable`, weekly digest) | by hand, manual zip method (tower host rules) |
| clamav-local | `bin/clamav-image.sh` | by hand |

| | |
|---|---|
| Timer | fastpi user timer `tower-update.timer` (`fastpi/tower-update/`): hourly 22:41–05:41 except 02:xx; the script runs once a day and only while tower is awake (`ssh tower-direct` never wakes it) |
| Idle shutdown | while applying, the script sets `/boot/config/no-autoshutdown` and removes it again (only its own) |
| Results | `auto_update_result{host="tower"}` in `/var/lib/node-exporter/textfile/auto_update_tower.prom` → fastpi's 19:00 digest ("automatic updates last night"); `rollback_failed` → `AutoUpdateRollbackFailed` (critical, Telegram) |
| Install | `install -m 0644 fastpi/tower-update/tower-update.{service,timer} ~/.config/systemd/user/ && systemctl --user daemon-reload && systemctl --user enable --now tower-update.timer` |
| By hand | `bin/tower-update.sh` (check only, changes nothing), `bin/tower-update.sh --apply`; `TU_ONCE_A_DAY=0` for a second run the same day |
| Test | `bash bin/test_tower_update.sh` (fake tower, registry, curl, pv) |
| Pause | `systemctl --user disable --now tower-update.timer` |

## Decisions
- 2026-12-01 owner: hardware fault closed (cause was the PSU), board kept, the updater keeps applying changes.
- 2026-12-01 owner: Nextcloud 34.0.6 applied (34.0.6.2).

