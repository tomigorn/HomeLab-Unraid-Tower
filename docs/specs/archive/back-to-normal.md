# Tower back to normal after the burn-in, Unraid 7.4.1

End of the burn-in: normal operation, current Unraid and containers. Details: `README.md`, `docs/live-state.md`, `docs/updates.md`.

## What it does now
- Burn-in controller off (`tower-burnin.timer` on fastpi disabled), idle-shutdown on again, no `no-autoshutdown` flag.
- Unraid 7.4.1 (manual zip method, checksums ok), CA plugin updated; Postgres 16.16, Redis 7.4.12, ClamAV 1.4.7, Cup agent v3.6.0 (rollback tags excluded from Cup, 3aba3b7).
- `clamav-image.sh` never imports an unreadable tar as an empty image (948e5e2).
- Nextcloud stays on 34.0.5.1: 34.0.6 is staged, not applied (one-way, DB dump `~/backups/tower-nextcloud-db/2026-11-30-pre-update.dump`, 1.2 MB of disk space).
- `/boot` backed up twice before the changes (2.48 GB and 2.47 GB of disk space each, `~/backups/tower-flash/manual-2026-11-30-*`).

## Done-list
- ✅ Burn-in restore checked, controller timer off, idle-shutdown cron present
- ✅ Clean reboot 109 s, no plug cut; array started, ZFS and disks ok
- ✅ Burn-in data check rerun (it had silently not run on 11-29): scrub clean 81 GiB, 29,610 files 0 mismatches, SMART pass
- ✅ Unraid 7.4.0 to 7.4.1, reboot 129 s; all containers up
- ✅ Nextcloud login redirects to the SSO, `occ status` ok, AV path end to end ok
- ✅ Docs: README and `live-state.md` say 7.4.1; commits signed (3aba3b7 948e5e2 8fdcd67); verifier 6/6
- ✋ Unraid webGUI, Settings, Notifications, Telegram, Test (owner hand test)
- ✋ Burn-in cleanup: fastpi grafana `rules/tower-burnin.yml` + test, `~/.config/systemd/user/tower-burnin.*`, `/var/lib/node-exporter/textfile/tower_burnin.prom`, `~/tower-burnin/unraid-7.4.0*`; swap the ShiJi NVMe for the Intel one

## Open questions
In the roadmap: Nextcloud 34.0.6, offsite backup, tower board, updater vs hardware note.

## Decisions
- 2026-11-30 owner (backlog): after the burn-in take tower back to normal and update it.
- 2026-11-30 batch: Nextcloud 34.0.6 not applied (one-way, needs the owner watching).
- 2026-11-30 batch: Cup agent rollback tags `prev-` crashed Cup; untagged (same image ids as the `rollback.invalid/` tags), Cup restarted 01:32.
