# Runs ON TOWER (sh), sent by bin/tower-os-update.sh: Unraid's manual update method. The staged files in /boot/next-<v> (checked against the manifest after dropping caches) replace bz* + changes.txt, the current ones move to /boot/previous (Tools, Update OS, Restore). On any mismatch the old version is moved back.
# Usage: sh tower-os-swap.sh <version> <manifest>   Last line: OK ... | FAIL ... (nothing changed or reverted) | BROKEN ... (do not reboot)
# Same steps as the burn-in stager's swap.sh that applied 7.4.0 (2026-11).
set -u
V=$1; M=$2; B=${BOOT:-/boot}; N=$B/next-$V
FILES="bzfirmware bzfirmware.sha256 bzimage bzimage.sha256 bzmodules bzmodules.sha256 bzroot bzroot-gui bzroot-gui.sha256 bzroot.sha256 changes.txt"
want() { grep "  $1$" "$M" | cut -c1-64; }
check() { for f in $FILES; do [ "$(sha256sum "$1/$f" | cut -c1-64)" = "$(want $f)" ] || { echo "mismatch $1/$f"; return 1; }; done; }
selfcheck() { for s in "$1"/bz*.sha256; do f=${s%.sha256}; [ "$(sha256sum "$f" | cut -c1-64)" = "$(cut -c1-64 "$s")" ] || return 1; done; }
sync; echo 3 > /proc/sys/vm/drop_caches
check "$N" || { echo "FAIL staged files on the stick do not match"; exit 1; }
for f in bzimage bzroot bzmodules bzfirmware changes.txt; do [ -f "$B/$f" ] || { echo "FAIL current $f missing"; exit 1; }; done
selfcheck "$B" || { echo "FAIL current boot files fail their own checksums"; exit 1; }
rm -rf "$B/previous.old"
[ -d "$B/previous" ] && mv "$B/previous" "$B/previous.old"
mkdir "$B/previous"
mv "$B"/bz* "$B/changes.txt" "$B/previous/"
mv "$N"/bz* "$N/changes.txt" "$B/"
sync -f "$B/bzimage"; sync; echo 3 > /proc/sys/vm/drop_caches
if check "$B" && selfcheck "$B"; then
  rm -rf "$B/previous.old" "$N"; sync
  echo "OK $V staged, $(head -1 "$B/previous/changes.txt" | cut -c3-) in /boot/previous"; exit 0
fi
mv "$B"/bz* "$B/changes.txt" "$N/" 2>/dev/null
mv "$B"/previous/bz* "$B/previous/changes.txt" "$B/"
rmdir "$B/previous" && { [ -d "$B/previous.old" ] && mv "$B/previous.old" "$B/previous"; }
sync; echo 3 > /proc/sys/vm/drop_caches
selfcheck "$B" && echo "FAIL in-place checksum after the swap, reverted to the old version" || echo "BROKEN in-place checksum after the swap, revert incomplete"
