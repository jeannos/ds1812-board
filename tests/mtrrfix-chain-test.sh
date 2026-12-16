#!/bin/bash
# Test ds1812-mtrrfix against a copy of a boot flash image on a loop device. Needs root
# (losetup, mount, fsck.fat) and a built efi/mtrrfix.efi (make -C efi). The image is your own
# flash backup: partition 1 with EFI/boot/SynoBootLoader.efi and a menu with a DEBIAN entry.
# Usage: sudo tests/mtrrfix-chain-test.sh <flash.img>      SCRIPT=<path>: test another copy
set -eEuo pipefail
img=${1:?usage: $0 <flash image>}
here=$(cd "$(dirname "$0")/.." && pwd)
efi=$here/efi/mtrrfix.efi
[ -s "$efi" ] || { echo "build efi/mtrrfix.efi first (make -C efi mtrrfix.efi)" >&2; exit 1; }
w=$(mktemp -d)
trap 'umount "$w/m" 2>/dev/null || true; umount "$w/run" 2>/dev/null || true; [ -n "${lo:-}" ] && losetup -d "$lo"; rm -rf "$w"' EXIT
cp "$img" "$w/flash.img"; chmod 600 "$w/flash.img"
lo=$(losetup -fP --show "$w/flash.img")
mkdir -p "$w/m" "$w/run" "$w/bin"
# the script, pointed at the loop device, its own mount point and lock
sed -e "s|^    dev=\$(find_flash).*|    dev=$lo|" -e 's|PART=\${dev}1|PART=${dev}p1|' \
    -e "s|^MNT=.*|MNT=$w/run|" \
    "${SCRIPT:-$here/files/usr/sbin/ds1812-mtrrfix}" > "$w/mf"
printf '#!/bin/sh\necho "$*" >> %s/mount.log\nexec /usr/bin/mount "$@"\n' "$w" > "$w/bin/mount"; chmod 755 "$w/bin/mount"
export FLASH_LOCK=$w/lock DS1812_MTRRFIX_EFI=$efi
# run, keep the output (grep -q on a pipe would kill the script under test with SIGPIPE)
mfo() { out=$(PATH="$w/bin:$PATH" bash "$w/mf" "$@" 2>&1) && rc=0 || rc=$?; echo "$out"; return $rc; }
mf() { mfo "$@" >/dev/null; }
expect() { local pat=$1 o; shift; o=$(mfo "$@" || true); grep -q -- "$pat" <<<"$o" || { echo "$o" | sed 's/^/    | /'; return 1; }; }
refused() { local pat=$1; shift; ! mf "$@" && expect "$pat" "$@"; }
on() { mount "${lo}p1" "$w/m"; B=$w/m/EFI/boot; }; off() { umount "$w/m"; }
ok() { echo "PASS: $*"; }; ko() { echo "FAIL: $*"; exit 1; }
M='memmap=1G$0x40000000'
kline() { awk '/^title /{ e = ($0 == "title DEBIAN") } e && /kernel /{ print; exit }' "$1"; }

on; cp "$B/SynoBootLoader.conf" "$w/box.conf"
# a reader's menu from part 1: no memmap, DSM kept as the fallback
cat > "$w/reader.conf" <<'EOF'
serial --unit=0 --speed=115200
terminal serial
default 0
timeout 3
fallback 2

title DEBIAN
	root (hd0,1)
	kernel /debian/vmlinuz root=LABEL=ds1812-root ro console=ttyS0,115200n8
	initrd /debian/initrd.img

title SYNOLOGY_1
	root (hd0,0)
	kernel /zImage root=/dev/md0 ihd_num=0 netif_num=2 syno_hw_version=DS1812+
	initrd /rd.gz

title SYNOLOGY_2
	root (hd0,1)
	kernel /zImage root=/dev/md0 ihd_num=0 netif_num=2 syno_hw_version=DS1812+
	initrd /rd.gz
EOF
rm -rf "$w/m/EFI/ds1812" "$B"/Debian* "$B/SynoBootLoader.default" "$B/SynoBootLoader.conf.before-chain"; off

# chain_cycle MENU INDEX: the whole life of the chain on one menu
chain_cycle() {
    local menu=$1 n=$2
    on; cp "$menu" "$B/SynoBootLoader.conf"; off
    expect "installed in test mode" install && ok "install"
    on
    [ "$(grep -c '^title ' "$B/SynoBootLoader.conf")" = $((n + 1)) ] && [ "$(sed -n '$p' "$B/SynoBootLoader.conf")" = $'\tchainloader /EFI/ds1812/mtrrfix.efi' ] \
        && ok "chain appended as entry $n" || ko "chain entry"
    grep -qx 'default saved' "$B/SynoBootLoader.conf" && [ "$(cat "$B/SynoBootLoader.default")" = 0 ] && ok "test mode, disarmed" || ko "disarmed"
    cmp -s "$menu" "$B/SynoBootLoader.conf.before-chain" && ok "menu kept as .before-chain" || ko "before-chain"
    [[ $(kline "$B/DebianSafe.conf") == *" $M" ]] && [[ $(kline "$B/DebianBoot.conf") != *memmap=* ]] && ok "memmap in DebianSafe only" || ko "memmaps"
    diff <(grep -v 'kernel ' "$menu") <(grep -v 'kernel ' "$B/DebianSafe.conf") >/dev/null \
        && diff <(grep -v 'kernel ' "$menu") <(grep -v 'kernel ' "$B/DebianBoot.conf") >/dev/null \
        && [ "$(grep -c kernel "$menu")" = "$(grep -c kernel "$B/DebianBoot.conf")" ] && ok "copies differ from the menu on the DEBIAN kernel line only" || ko "copies"
    [ "$(diff "$menu" "$B/DebianSafe.conf" | grep -c '^>')" -le 1 ] && ok "only one line changed" || ko "more than one line"
    off
    refused "already installed" install && ok "second install refused"
    expect "armed" arm && on && [ "$(cat "$B/SynoBootLoader.default")" = "$n" ] && off && ok "armed: entry $n" || ko "arm"
    expect "test mode, ARMED" status && ok "status armed"
    expect "disarmed" disarm && on && [ "$(cat "$B/SynoBootLoader.default")" = 0 ] && off && ok "disarm" || ko "disarm"
    mf arm; expect "permanent" permanent && on && grep -qx "default $n" "$B/SynoBootLoader.conf" && [ ! -e "$B/SynoBootLoader.default" ] && off \
        && ok "permanent: default $n, no .default" || ko "permanent"
    expect "PERMANENT" status && expect "same as the packaged" status && expect "files:    complete" status && ok "status permanent"
    refused "permanent mode" arm && ok "arm refused when permanent"
    expect "already has the packaged" update && ok "update: nothing to do"
    cp "$efi" "$w/new.efi"; printf 'x' >> "$w/new.efi"
    DS1812_MTRRFIX_EFI=$w/new.efi refused "test mode first" update && ok "update refused when permanent"
    expect "test mode, disarmed" test && on && grep -qx 'default saved' "$B/SynoBootLoader.conf" && [ "$(cat "$B/SynoBootLoader.default")" = 0 ] && off \
        && ok "back to test mode" || ko "test"
    DS1812_MTRRFIX_EFI=$w/new.efi expect "mtrrfix.efi updated" update && on && cmp -s "$w/new.efi" "$w/m/EFI/ds1812/mtrrfix.efi" && off && ok "update" || ko "update"
    expect "DIFFERS from the packaged" status && ok "status sees the difference"
    mf update
    on; rm "$B/DebianSafe.efi"; off
    refused "DebianSafe.efi missing" arm && refused "DebianSafe.efi missing" permanent && ok "arm and permanent refused on an incomplete chain"
    expect "INCOMPLETE" status && ok "status incomplete"
    on; echo "report" > "$w/m/EFI/ds1812/mtrrfix.txt"; off
    expect "menu is back" remove && on && cmp -s "$menu" "$B/SynoBootLoader.conf" \
        && [ -z "$(ls "$B" | grep -E 'Debian|\.default|before-chain' || true)" ] && [ ! -e "$w/m/EFI/ds1812" ] && off \
        && ok "remove: menu byte for byte, no chain file left" || ko "remove"
    refused "not installed" remove && ok "second remove refused"
}

echo "== 1. my menu (memmap on DEBIAN, DEBIAN-NO-MEMMAP second)"
chain_cycle "$w/box.conf" 2
echo "== 2. a reader's menu (no memmap, DSM entries, fallback)"
chain_cycle "$w/reader.conf" 3

echo "== 3. menus it must refuse"
on; sed 's/^default 0$/default 1/' "$w/reader.conf" > "$B/SynoBootLoader.conf"; off
refused "default 0" install && ok "default other than 0"
on; sed 's/ttyS0,115200n8$/ttyS0,115200n8 memmap=512M$0x40000000/;' "$w/reader.conf" > "$B/SynoBootLoader.conf"; off
refused "memmap= other than" install && ok "another memmap"
on; { sed -n '1,6p' "$w/reader.conf"; sed -n '/^title SYNOLOGY_1/,$p' "$w/reader.conf"; echo; sed -n '/^title DEBIAN/,/^$/p' "$w/reader.conf"; } > "$B/SynoBootLoader.conf"; off
refused "first entry" install && ok "DEBIAN not first"
on; cp "$w/box.conf" "$B/SynoBootLoader.conf"; mkdir -p "$w/m/EFI/ds1812"; echo x > "$w/m/EFI/ds1812/mtrrfix.efi"; off
refused "already exists" install && ok "leftover chain file"
on; rm -rf "$w/m/EFI/ds1812"; off

echo "== 4. damaged FAT on partition 1: nothing written"
fat_flip() { python3 - "${lo}p1" <<'EOF'
import sys, struct
with open(sys.argv[1], "r+b") as f:
    bs = f.read(64); reserved = struct.unpack_from("<H", bs, 14)[0]; sec = struct.unpack_from("<H", bs, 11)[0]
    f.seek(reserved * sec + 600); b = f.read(1); f.seek(reserved * sec + 600); f.write(bytes([b[0] ^ 0xff]))
EOF
}
fat_flip; on; s0=$(sha256sum < "$B/SynoBootLoader.conf"); off
refused "fsck.fat" install && on && [ "$(sha256sum < "$B/SynoBootLoader.conf")" = "$s0" ] && [ ! -e "$w/m/EFI/ds1812" ] && off \
    && ok "refused on a damaged FAT, flash untouched" || ko "wrote on a damaged FAT"
fat_flip

echo "== 5. status mounts read-only only (a rw mount sets the FAT dirty bit)"
mf install; : > "$w/mount.log"; mf status
grep -q -- "-o ro" "$w/mount.log" && ! grep -q rw "$w/mount.log" && ok "read-only" || ko "mount log: $(cat "$w/mount.log")"
mf remove

echo "== 6. lock: waits for ds1812-flash-kernel"
flock "$w/lock" sleep 4 & sleep 0.5
t0=$SECONDS; mf status; [ $(( SECONDS - t0 )) -ge 3 ] && ok "waited for the lock" || ko "did not wait"; wait

echo "== 7. --flash-dir: a partition 1 mounted by hand"
on
o=$(bash "$here/files/usr/sbin/ds1812-mtrrfix" --flash-dir "$w/m" install 2>&1) && grep -q "installed in test mode" <<<"$o" && ok "install" || { echo "$o"; ko "install"; }
o=$(bash "$here/files/usr/sbin/ds1812-mtrrfix" --flash-dir "$w/m" status 2>&1) && grep -q "disarmed" <<<"$o" && ! grep -q "^running:" <<<"$o" \
    && ok "status (no running-system lines)" || { echo "$o"; ko "status"; }
bash "$here/files/usr/sbin/ds1812-mtrrfix" --flash-dir "$w/m" remove 2>/dev/null && cmp -s "$w/box.conf" "$B/SynoBootLoader.conf" && ok "remove" || ko "remove"
off
echo "ALL PASSED"
