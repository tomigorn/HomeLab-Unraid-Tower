# Roadmap (tower)

## Tower
- 🔨 Update automation, tower part: plugins and Cup agent images from fastpi, Nextcloud and Unraid reported only (725e77b 57ed5c5, [docs/updates.md](updates.md)) → [fastpi spec](https://github.com/tomigorn/HomeLab-FastPi/blob/main/docs/specs/update-automation.md)
- ⏸️ Offsite backup (~41 GB of data): waits for the owner to enrol (⭐ Hetzner Storage Box BX11 + restic); tracked in the batch backlog
- 📋 Nextcloud admin split phase 3 (SSO groups and policies, attended)
- ⏸️ Nextcloud PHP latency (70–80 ms per request): about half is the `shfs` FUSE layer of `/mnt/user` (43 ms CPU per `status.php`); fix prepared: `up.sh` mounts `/mnt/data/...` directly, needs the stack recreated (waits for a yes) → notes `latency-resource-review-2026-11.md` T1

## Open questions
- Recreate the Nextcloud stack with direct `/mnt/data` mounts (T1)? ⭐ yes, attended: `up.sh` change only, not one-way; or keep `/mnt/user` and its ~40 ms per request

## By hand
- ✋ Unraid webGUI, Settings, Notifications, Telegram, Test: one message must arrive ([spec](specs/archive/back-to-normal.md)).
- ✋ Burn-in cleanup and NVMe swap (ShiJi out, Intel in): list in [spec](specs/archive/back-to-normal.md).

## Done
- ✅ Tower: idle power-off after 15 min instead of 30, SMR HDD keeps 30 min without writes (2026-12-01)
- ✅ Tower: Nextcloud 34.0.5 → 34.0.6 (2026-12-01, owner OK 2026-11-30; DB dump and snapshots taken first)
- ✅ Tower: hardware fault closed, board kept, cause was the PSU (2026-12-01); updater keeps applying
- ✅ Tower: back to normal after the burn-in, Unraid 7.4.1 (2026-11-30) → [spec](specs/archive/back-to-normal.md)
- ✅ Tower: waker parity, idle check fixed, tower sleeps again (2026-11-30) → [fastpi spec](https://github.com/tomigorn/HomeLab-FastPi/blob/main/docs/specs/archive/tower-waker-parity.md)
