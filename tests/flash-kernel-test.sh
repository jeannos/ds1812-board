#!/bin/bash
# Test ds1812-flash-kernel against a copy of a boot flash image on a loop device, with a
# fake /boot. Needs root (losetup, mount, fsck.fat). The image must have /debian with a
# kernel and initrd (written before 0.5.1 is fine: no SHA256SUMS).
# Usage: sudo tests/flash-kernel-test.sh <flash.img>     SCRIPT=<path>: test another copy
set -eEuo pipefail
img=${1:?usage: $0 <flash image>}
here=$(cd "$(dirname "$0")/.." && pwd)
w=$(mktemp -d)
trap 'umount "$w/m" 2>/dev/null || true; [ -n "${lo:-}" ] && losetup -d "$lo"; rm -rf "$w"' EXIT
cp "$img" "$w/flash.img"; chmod 600 "$w/flash.img"
lo=$(losetup -fP --show "$w/flash.img")
mkdir -p "$w/boot" "$w/m" "$w/run"
# the script, pointed at the loop device, the fake /boot, its own mount point and lock
sed -e "s|^dev=\$(find_flash).*|dev=$lo|" -e 's|\${dev}\([12]\)|${dev}p\1|g' \
    -e "s|/boot/vmlinuz|$w/boot/vmlinuz|g" -e "s|/boot/initrd|$w/boot/initrd|g" \
    -e "s|^MNT=.*|MNT=$w/run|" -e "s|^LOCK=.*|LOCK=$w/lock|" \
    "${SCRIPT:-$here/files/usr/sbin/ds1812-flash-kernel}" > "$w/fk"
# run, keep the output (grep -q on a pipe would kill the script under test with SIGPIPE)
mkdir -p "$w/bin"; printf '#!/bin/sh\necho "$*" >> %s/mount.log\nexec /usr/bin/mount "$@"\n' "$w" > "$w/bin/mount"
chmod 755 "$w/bin/mount"
fko() { out=$(PATH="$w/bin:$PATH" bash "$w/fk" "$@" 2>&1) && rc=0 || rc=$?; echo "$out"; return $rc; }
fk() { fko >/dev/null; }
# expect PATTERN [ARGS]: one run whose output contains PATTERN (never grep -q on a pipe here)
expect() { local pat=$1 o; shift; o=$(fko "$@" || true); grep -q -- "$pat" <<<"$o"; }
V=6.12.121+deb13-amd64
on() { mount "${lo}p2" "$w/m"; D=$w/m/debian; }; off() { umount "$w/m"; }
ok() { echo "PASS: $*"; }; ko() { echo "FAIL: $*"; exit 1; }
newinitrd() { head -c "$1" /dev/urandom > "$w/boot/initrd.img-$V"; }
sum() { sha256sum < "$1" | cut -d' ' -f1; }
tmp_left() { [ -n "$(find "$D" -name '*.tmp')" ]; }
on; cp "$D/vmlinuz" "$w/boot/vmlinuz-$V"; cp "$D/initrd.img" "$w/boot/initrd.img-$V"
rm -rf "$D/prev"; rm -f "$D/SHA256SUMS"; off       # start: a 0.5.0 flash, in sync, no prev/

echo "== 1. copy from before 0.5.1, in sync: markers written once, then nothing to do"
expect "VERSION and SHA256SUMS written" && ok "markers written" || ko "markers"
expect "nothing to do" && ok "then in sync" || ko "in sync"

echo "== 2. new initrd: verified current rotated to prev/ with its markers"
on; old=$(sum "$D/initrd.img"); off
newinitrd 15000000; fk
on; [ "$(sum "$D/prev/initrd.img")" = "$old" ] && (cd "$D/prev" && sha256sum --quiet -c SHA256SUMS) \
    && ok "old initrd in prev/, verified" || ko "prev"
cmp -s "$D/initrd.img" "$w/boot/initrd.img-$V" && [ "$(cat "$D/VERSION")" = "$V" ] \
    && (cd "$D" && sha256sum --quiet -c SHA256SUMS) && ok "new initrd + markers" || ko "current"; off

echo "== 3. half-failed update (markers gone, current corrupt): prev/ kept"
on; good_prev=$(sum "$D/prev/initrd.img"); rm "$D/VERSION" "$D/SHA256SUMS"
head -c 1000 /dev/urandom > "$D/initrd.img"; off
newinitrd 15100000; expect "not verified" && ok "unverified current detected" || ko "detect"
on; [ "$(sum "$D/prev/initrd.img")" = "$good_prev" ] && ok "prev/ kept" || ko "prev/ overwritten"
cmp -s "$D/initrd.img" "$w/boot/initrd.img-$V" && [ -f "$D/SHA256SUMS" ] && ok "installed + markers" || ko "install"; off

echo "== 4. 0.5.0 failure (VERSION says the new version, no SHA256SUMS, current corrupt): prev/ kept"
on; good_prev=$(sum "$D/prev/initrd.img"); rm "$D/SHA256SUMS"; head -c 1000 /dev/urandom > "$D/initrd.img"; off
newinitrd 15150000; expect "not verified" && ok "old-style VERSION not trusted" || ko "trusted"
on; [ "$(sum "$D/prev/initrd.img")" = "$good_prev" ] && ok "prev/ kept" || ko "prev/ overwritten"; off

echo "== 5. verified copy damaged later (sums mismatch): not rotated"
on; good_prev=$(sum "$D/prev/initrd.img"); printf 'x' | dd of="$D/initrd.img" bs=1 seek=100 conv=notrunc status=none; off
newinitrd 15160000; expect "not verified" && ok "damage detected" || ko "damage"
on; [ "$(sum "$D/prev/initrd.img")" = "$good_prev" ] && ok "prev/ kept" || ko "prev/ overwritten"; off

echo "== 6. leftover *.tmp (27 MB): free for --dry-run, removed by a real run"
on; head -c 12000000 /dev/zero > "$D/vmlinuz.tmp"; head -c 15000000 /dev/zero > "$D/prev/initrd.img.tmp"; off
newinitrd 15200000
expect "would move" --dry-run && ok "dry run counts *.tmp as free" || ko "dry run"
on; [ -f "$D/vmlinuz.tmp" ] && ok "dry run leaves the flash alone" || ko "dry run wrote"; off
fk; on; tmp_left && ko "*.tmp still there" || ok "*.tmp removed"; off

echo "== 7. leftovers are not counted twice: a real shortage still stops before touching prev/"
on; free=$(( $(stat -f -c '%a * %S' "$w/m") )); prev_sum=$(sum "$D/prev/initrd.img")
cur=$(( $(stat -c %s "$D/vmlinuz") + $(stat -c %s "$D/initrd.img") ))
oldprev=$(( $(stat -c %s "$D/prev/vmlinuz") + $(stat -c %s "$D/prev/initrd.img") ))
need=$(( 12195776 + 15300000 ))
# real free space once the *.tmp go: 3 MB short of the rotation; 5 MB of it held by *.tmp
# (counted twice, free would look 2 MB above the need)
target=$(( need + cur + 1048576 - oldprev - 3000000 ))
filler=$(( free - target )); [ "$target" -gt 5000000 ] || ko "test setup: flash too full"
head -c "$filler" /dev/zero > "$w/m/filler"; head -c 5000000 /dev/zero > "$D/initrd.img.tmp"; off
newinitrd 15300000
if expect "not enough space"; then ok "refused"; else ko "space counted twice"; fi
on; [ "$(sum "$D/prev/initrd.img")" = "$prev_sum" ] && (cd "$D" && sha256sum --quiet -c SHA256SUMS) \
    && ok "prev/ and current untouched" || ko "touched"; tmp_left && ko "*.tmp left" || ok "no *.tmp left"
rm "$w/m/filler"; off

echo "== 8. files right but markers missing (remount failed after the read-back): markers only"
fk; on; rm "$D/VERSION" "$D/SHA256SUMS"; m=$(stat -c %Y "$D/initrd.img"); off
expect "VERSION and SHA256SUMS written" && ok "markers rewritten" || ko "markers"
on; [ "$(stat -c %Y "$D/initrd.img")" = "$m" ] && ok "files not rewritten" || ko "rewritten"; off

echo "== 9. damaged FAT (FAT copies differ): nothing written"
newinitrd 15400000
python3 - "${lo}p2" <<'EOF'
import sys, struct
with open(sys.argv[1], "r+b") as f:
    bs = f.read(64); reserved = struct.unpack_from("<H", bs, 14)[0]; sec = struct.unpack_from("<H", bs, 11)[0]
    f.seek(reserved * sec + 4000); b = f.read(1); f.seek(reserved * sec + 4000); f.write(bytes([b[0] ^ 0xff]))
EOF
on; before=$(sum "$D/initrd.img"); off
expect "fsck.fat" && ok "refused on fsck.fat" || ko "wrote on a damaged FAT"
on; [ "$(sum "$D/initrd.img")" = "$before" ] && ok "flash untouched" || ko "touched"; off
python3 - "${lo}p2" <<'EOF'
import sys, struct
with open(sys.argv[1], "r+b") as f:
    bs = f.read(64); reserved = struct.unpack_from("<H", bs, 14)[0]; sec = struct.unpack_from("<H", bs, 11)[0]
    f.seek(reserved * sec + 4000); b = f.read(1); f.seek(reserved * sec + 4000); f.write(bytes([b[0] ^ 0xff]))
EOF

echo "== 10. lock: a second run waits for the first"
flock "$w/lock" sleep 4 & sleep 0.5
t0=$SECONDS; fk; [ $(( SECONDS - t0 )) -ge 3 ] && ok "waited for the lock" || ko "did not wait"; wait

echo "== 11. a run with nothing to do never mounts read-write (rw sets the FAT dirty bit)"
fk; : > "$w/mount.log"
expect "nothing to do" && ok "in sync" || ko "in sync"
grep -q -- "-o ro" "$w/mount.log" || ko "mount wrapper saw nothing"
grep -q "rw" "$w/mount.log" && ko "mounted rw: $(cat "$w/mount.log")" || ok "read-only mounts only"

echo "== 12. neither copy verified (no prev/, /boot regenerated): current goes to prev/ unverified"
on; rm -rf "$D/prev"; rm -f "$D/SHA256SUMS"; cur_sum=$(sum "$D/initrd.img"); off
newinitrd 15500000
expect "goes to prev/ unverified" && ok "detected" || ko "detect"
on; [ "$(sum "$D/prev/initrd.img")" = "$cur_sum" ] && ok "running copy kept in prev/" || ko "lost"
[ ! -f "$D/prev/SHA256SUMS" ] && ok "prev/ not claimed as verified" || ko "prev/ claimed verified"
(cd "$D" && sha256sum --quiet -c SHA256SUMS) && ok "new copy verified" || ko "new copy"; off

echo "== 13. in sync at the end"
expect "nothing to do" && ok "in sync" || ko "final"
echo "ALL PASSED"
