#!/bin/bash
# Test ds1812-flash-kernel against a copy of a boot flash image on a loop device, with a
# fake /boot. Needs root (losetup, mount). Usage: sudo tests/flash-kernel-test.sh <flash.img>
set -eEuo pipefail
img=${1:?usage: $0 <flash image>}
here=$(cd "$(dirname "$0")/.." && pwd)
w=$(mktemp -d); trap 'umount "$w/m" 2>/dev/null || true; [ -n "${lo:-}" ] && losetup -d "$lo"; rm -rf "$w"' EXIT
cp "$img" "$w/flash.img"; chmod 600 "$w/flash.img"
lo=$(losetup -fP --show "$w/flash.img")
mkdir -p "$w/boot" "$w/m" "$w/run"
# the script, pointed at the loop device, the fake /boot and its own mount point
sed -e "s|^dev=\$(find_flash).*|dev=$lo|" -e 's|\${dev}\([12]\)|${dev}p\1|g' \
    -e "s|/boot/vmlinuz|$w/boot/vmlinuz|g" -e "s|/boot/initrd|$w/boot/initrd|g" -e "s|^MNT=.*|MNT=$w/run|" \
    "${SCRIPT:-$here/files/usr/sbin/ds1812-flash-kernel}" > "$w/fk"   # SCRIPT=: test another copy
fk() { bash "$w/fk"; }
# run, keep the output (grep -q on a pipe would kill the script under test with SIGPIPE)
fko() { out=$(bash "$w/fk" "$@" 2>&1) || true; echo "$out"; }
V=6.12.121+deb13-amd64
mount "${lo}p2" "$w/m"; D=$w/m/debian
cp "$D/vmlinuz" "$w/boot/vmlinuz-$V"; cp "$D/initrd.img" "$w/boot/initrd.img-$V"
umount "$w/m"
on() { mount "${lo}p2" "$w/m"; }; off() { umount "$w/m"; }
ok() { echo "PASS: $*"; }; ko() { echo "FAIL: $*"; exit 1; }
newinitrd() { head -c "$1" /dev/urandom > "$w/boot/initrd.img-$V"; }

echo "== 1. in sync: nothing to do"
fko | grep -q "nothing to do" && ok "in sync" || ko "in sync"

echo "== 2. new initrd, verified current: rotated to prev/, VERSION written last"
on; old_sum=$(sha256sum < "$D/initrd.img"); off
newinitrd 15000000; fk
on; [ "$(sha256sum < "$D/prev/initrd.img")" = "$old_sum" ] && ok "old initrd in prev/" || ko "prev"
cmp -s "$D/initrd.img" "$w/boot/initrd.img-$V" && [ "$(cat "$D/VERSION")" = "$V" ] && ok "new initrd + VERSION" || ko "current"
off

echo "== 3. failed half-way (VERSION gone, current corrupt): prev/ must be kept"
on; good_prev=$(sha256sum < "$D/prev/initrd.img"); rm "$D/VERSION"; head -c 1000 /dev/urandom > "$D/initrd.img"; off
newinitrd 15100000; fko | grep -q "not verified" && ok "unverified current detected" || ko "detect"
on; [ "$(sha256sum < "$D/prev/initrd.img")" = "$good_prev" ] && ok "prev/ kept" || ko "prev/ overwritten"
cmp -s "$D/initrd.img" "$w/boot/initrd.img-$V" && [ -f "$D/VERSION" ] && ok "installed + VERSION" || ko "install"; off

echo "== 4. leftover *.tmp (27 MB) after an interrupted run: counted as free, removed"
on; head -c 12000000 /dev/zero > "$D/vmlinuz.tmp"; head -c 15000000 /dev/zero > "$D/prev/initrd.img.tmp"; off
newinitrd 15200000
fko --dry-run | grep -q "would move" && ok "dry run counts *.tmp as free" || ko "dry run"
on; [ -f "$D/vmlinuz.tmp" ] && ok "dry run leaves the flash alone" || ko "dry run wrote"; off
fk
on; ls "$D"/*.tmp "$D"/prev/*.tmp >/dev/null 2>&1 && ko "*.tmp still there" || ok "*.tmp removed"; off

echo "== 5. no room: dies, leaves no *.tmp"
on; head -c 50000000 /dev/zero > "$w/m/filler" 2>/dev/null || true; off   # fills the partition
newinitrd 15300000
if fk 2>/dev/null; then ko "should fail"; else ok "refused"; fi
on; ls "$D"/*.tmp "$D"/prev/*.tmp >/dev/null 2>&1 && ko "*.tmp left" || ok "no *.tmp left"
[ -f "$D/VERSION" ] && ok "VERSION untouched (current still verified)" || ko "VERSION"; rm "$w/m/filler"; off

echo "== 6. in sync again after the room came back + an update"
fk >/dev/null 2>&1; fko | grep -q "nothing to do" && ok "in sync" || ko "final"
echo "ALL PASSED"
