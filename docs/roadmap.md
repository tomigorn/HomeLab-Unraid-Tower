# Roadmap (tower)

## Tower
- 🔨 Update automation, tower part: plugins and Cup agent images from fastpi, Nextcloud and Unraid reported only (725e77b 57ed5c5, [docs/updates.md](updates.md)); next: owner answer below → [fastpi spec](https://github.com/tomigorn/HomeLab-FastPi/blob/main/docs/specs/update-automation.md)
- 📋 Nextcloud admin split phase 3 (SSO groups and policies, attended)

## Open questions
- Tower updater changes tower for real while the hardware is still marked suspect (`hosts/tower.md` in claude-config): ⭐ mark the fault closed and take the new host file (proposal `~/backups/batch-2026-11-30/tower.md.proposed`, diff next to it; burn-in run 11 and the data check passed) · switch the updater to report only.
- Tower board (the reminders): ⭐ keep it, run 11 and the data check passed · replace it.
- Nextcloud 34.0.5 → 34.0.6 (one-way, DB dump exists): ⭐ apply with you watching: `fastpi, ~: ssh tower-direct 'docker tag nextcloud:34.0.6-apache nextcloud:stable-apache && bash /boot/config/scripts/stacks/nextcloud/up.sh'` · wait.
- Offsite backup for tower (~41 GB of data): ⭐ Hetzner Storage Box BX11 (1 TB, €3.20/month, restic encrypts; enrolling is your yes) · Backblaze B2 + rclone · a box at family or friends.

## By hand
- ✋ Unraid webGUI, Settings, Notifications, Telegram, Test: one message must arrive ([spec](specs/archive/back-to-normal.md)).
- ✋ Burn-in cleanup and NVMe swap (ShiJi out, Intel in): list in [spec](specs/archive/back-to-normal.md).

## Done
- ✅ Tower: back to normal after the burn-in, Unraid 7.4.1 (2026-11-30) → [spec](specs/archive/back-to-normal.md)
- ✅ Tower: waker parity, idle check fixed, tower sleeps again (2026-11-30) → [fastpi spec](https://github.com/tomigorn/HomeLab-FastPi/blob/main/docs/specs/archive/tower-waker-parity.md)
