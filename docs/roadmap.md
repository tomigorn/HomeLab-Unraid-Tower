# Roadmap (tower)

## Tower
- 🔨 Same setup as fastpi/beefy: template (scripts stay), runtime container policy, container policy, post-update checks, weekly auto-update with rollback and alerts → [spec](specs/same-setup-as-fastpi.md)
- 🔨 Update automation, tower part: plugins and Cup agent images from fastpi, Nextcloud and Unraid reported only (725e77b 57ed5c5, [docs/updates.md](updates.md)) → [fastpi spec](https://github.com/tomigorn/HomeLab-FastPi/blob/main/docs/specs/update-automation.md)
- ⏸️ Offsite backup (~41 GB of data): waits for the owner to enrol (⭐ Hetzner Storage Box BX11 + restic); tracked in the batch backlog
- 📋 Nextcloud admin split phase 3 (SSO groups and policies, attended)

## By hand
- ✋ Log in once at `https://cloud.holy-grail.ch` (LAN) with Holy Grail and see Files: closes item 6 of [spec](specs/archive/token-auth-enforced.md) (the canary stopped at the SSO consent page).
- ✋ Unraid webGUI, Settings, Notifications, Telegram, Test: one message must arrive ([spec](specs/archive/back-to-normal.md)).
- ✋ Burn-in cleanup and NVMe swap (ShiJi out, Intel in): list in [spec](specs/archive/back-to-normal.md).

## Done
- ✅ Tower: Nextcloud WebDAV/OCS take app passwords only, `token_auth_enforced` (2026-12-21) → [spec](specs/archive/token-auth-enforced.md)
- ✅ Tower: Nextcloud on direct `/mnt/data` mounts, no `shfs`: `status.php` 71 → 16 ms, PROPFIND 127 → 52 ms p50 on the LAN (2026-12-01) → notes `latency-resource-review-2026-11.md` T1
- ✅ Tower: idle power-off after 15 min instead of 30, SMR HDD keeps 30 min without writes (2026-12-01)
- ✅ Tower: Nextcloud 34.0.5 → 34.0.6 (2026-12-01, owner OK 2026-11-30; DB dump and snapshots taken first)
- ✅ Tower: Nextcloud 34.0.6 → 35.0.4 and postgres image rebuild (2026-12-17, owner OK; dump + snapshots first)
- ✅ Tower: hardware fault closed, board kept, cause was the PSU (2026-12-01); updater keeps applying
- ✅ Tower: back to normal after the burn-in, Unraid 7.4.1 (2026-11-30) → [spec](specs/archive/back-to-normal.md)
- ✅ Tower: waker parity, idle check fixed, tower sleeps again (2026-11-30) → [fastpi spec](https://github.com/tomigorn/HomeLab-FastPi/blob/main/docs/specs/archive/tower-waker-parity.md)
