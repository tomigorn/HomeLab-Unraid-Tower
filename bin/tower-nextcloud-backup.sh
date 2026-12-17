#!/usr/bin/env bash
# Backup before a change to the Nextcloud stack, run on fastpi: pg_dump (custom format) + globals to ~/backups/tower-nextcloud-db/<date>-<label>*, read-only btrfs snapshots .snapshots/{nextcloud,appdata}/<label>-<yyyymmdd> on tower. Prints the files and snapshots; exit 1 if anything is missing or too small.
set -uo pipefail
usage() {
  cat <<'EOF'
Usage: bin/tower-nextcloud-backup.sh <label>     e.g. pre-fixed-ip (letters, digits, dot, dash)
Environment: TNB_SSH (ssh command), TNB_DEST (~/backups/tower-nextcloud-db), TNB_MIN_BYTES (500000: smallest dump accepted).
Next: the change, then on failure: docs/03-recovery.md (restore the dump, or the snapshots).
EOF
}
case "${1:-}" in -h|--help) usage; exit 0 ;; ""|-*) usage >&2; exit 2 ;; esac
label=$1; [[ $label =~ ^[A-Za-z0-9.-]+$ ]] || { usage >&2; exit 2; }
SSH=${TNB_SSH:-ssh -o BatchMode=yes -o ConnectTimeout=5 tower-direct}
DEST=${TNB_DEST:-$HOME/backups/tower-nextcloud-db}
MIN=${TNB_MIN_BYTES:-500000}
umask 077; mkdir -p "$DEST"; chmod 700 "$DEST"
base="$DEST/$(date +%F)-$label"
env='set -a; . /boot/config/secrets/nextcloud.env; set +a'
$SSH "$env; docker exec nextcloud-db pg_dump -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\" -Fc" < /dev/null > "$base.dump"; rc1=$?
$SSH "$env; docker exec nextcloud-db pg_dumpall -U \"\$POSTGRES_USER\" --globals-only" < /dev/null > "$base-globals.sql"; rc2=$?
size=$(stat -c %s "$base.dump" 2>/dev/null || echo 0)
fail=""
(( rc1 == 0 && size >= MIN )) && [[ $(head -c 5 "$base.dump") == PGDMP ]] || fail+=" dump(rc=$rc1,${size}B)"
(( rc2 == 0 )) && grep -q 'CREATE ROLE' "$base-globals.sql" || fail+=" globals(rc=$rc2)"
snap="$label-$(date +%Y%m%d)"
for sv in nextcloud appdata; do
  $SSH "test -e /mnt/data/.snapshots/$sv/$snap || btrfs subvolume snapshot -r /mnt/data/$sv /mnt/data/.snapshots/$sv/$snap >/dev/null && btrfs subvolume show /mnt/data/.snapshots/$sv/$snap >/dev/null" < /dev/null || fail+=" snapshot:$sv"
done
echo "dump: $base.dump (${size} bytes), globals: $base-globals.sql, snapshots: .snapshots/{nextcloud,appdata}/$snap"
[[ -z $fail ]] || { echo "BACKUP FAILED:$fail"; exit 1; }
echo "backup OK"
