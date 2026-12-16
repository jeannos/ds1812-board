#!/bin/bash
# Test ds1812-mtrrfix against a copy of a boot flash image on a loop device. Needs root
# (losetup, mount, fsck.fat) and a built efi/mtrrfix.efi (make -C efi). The image is your own
# flash backup: partition 1 with EFI/boot/SynoBootLoader.efi and a menu with a DEBIAN entry.
# The running system (/proc/mtrr, /proc/cmdline) is faked; a test boot is simulated by
# writing what mtrrfix.efi writes (the entry file back to 0, its report).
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
# the script, pointed at the loop device, its own mount point, a fake running system
sed -e "s|^    dev=\$(find_flash).*|    dev=$lo|" -e 's|PART=\${dev}1|PART=${dev}p1|' \
    -e "s|^MNT=.*|MNT=$w/run|" -e "s|/proc/mtrr|$w/mtrr|g" -e "s|/proc/cmdline|$w/cmdline|g" \
    "${SCRIPT:-$here/files/usr/sbin/ds1812-mtrrfix}" > "$w/mf"
grep -q "dev=$lo" "$w/mf" && grep -q "$w/mtrr" "$w/mf" || { echo "test setup: the script did not take the test paths" >&2; exit 1; }
printf '#!/bin/sh\necho "$*" >> %s/mount.log\nexec /usr/bin/mount "$@"\n' "$w" > "$w/bin/mount"; chmod 755 "$w/bin/mount"
export FLASH_LOCK=$w/lock DS1812_MTRRFIX_EFI=$efi
M='memmap=1G$0x40000000'
sys_fixed() { printf 'reg00: base=0x000000000 (    0MB), size= 2048MB, count=1: write-back\nreg01: base=0x0ffe00000 ( 4094MB), size=    2MB, count=1: write-protect\nreg06: base=0x080000000 ( 2048MB), size= 1024MB, count=1: write-back\n' > "$w/mtrr"
              echo "BOOT_IMAGE=/vmlinuz root=/dev/mapper/sys-root ro" > "$w/cmdline"; }
sys_faulty() { printf 'reg01: base=0x000000000 (    0MB), size= 3072MB, count=1: write-back\n' > "$w/mtrr"
               echo "BOOT_IMAGE=/vmlinuz root=/dev/mapper/sys-root ro" > "$w/cmdline"; }
sys_fixed
# run, keep the output (grep -q on a pipe would kill the script under test with SIGPIPE)
mfo() { out=$(PATH="$w/bin:$PATH" bash "$w/mf" "$@" 2>&1) && rc=0 || rc=$?; echo "$out"; return $rc; }
mf() { mfo "$@" >/dev/null; }
expect() { local pat=$1 o; shift; o=$(mfo "$@" || true); grep -q -- "$pat" <<<"$o" || { echo "$o" | sed 's/^/    | /'; return 1; }; }
refused() { local pat=$1; shift; ! mf "$@" && expect "$pat" "$@"; }
on() { mount "${lo}p1" "$w/m"; B=$w/m/EFI/boot; }; off() { umount "$w/m"; }
ok() { echo "PASS: $*"; }; ko() { echo "FAIL: $*"; exit 1; }
kline() { awk '/^title /{ e = ($0 == "title DEBIAN") } e && /kernel /{ print; exit }' "$1"; }
# what mtrrfix.efi does on a test boot: entry file back to 0, report
REPORT_OK=$'mtrrfix 2\ntest mode, disarm ok\napplied: registers 1 and 6 read back as option B\nnext: DebianBoot (no memmap)\n'
REPORT_NA=$'mtrrfix 2\ntest mode, disarm ok\nnot applied: state not the known bug\nnext: DebianSafe (memmap)\n'
test_boot() { on; printf 0 > "$B/SynoBootLoader.default"; printf '%s' "${1:-$REPORT_OK}" > "$w/m/EFI/ds1812/mtrrfix.txt"; off; }
set_menu() { on; cp "$1" "$B/SynoBootLoader.conf"; off; }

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
    set_menu "$menu"
    expect "installed in test mode" install && ok "install" || ko "install"
    on
    [ "$(grep -c '^title ' "$B/SynoBootLoader.conf")" = $((n + 1)) ] && [ "$(sed -n '$p' "$B/SynoBootLoader.conf")" = $'\tchainloader /EFI/ds1812/mtrrfix.efi' ] \
        && ok "chain appended as entry $n" || ko "chain entry"
    grep -qx 'default saved' "$B/SynoBootLoader.conf" && [ "$(cat "$B/SynoBootLoader.default")" = 0 ] && ok "test mode, disarmed" || ko "disarmed"
    fb=$(grep '^fallback' "$menu" || true)
    [ "$(grep '^fallback' "$B/SynoBootLoader.conf")" = "fallback 0${fb#fallback}" ] && ok "fallback 0 first ($(grep '^fallback' "$B/SynoBootLoader.conf"))" || ko "fallback"
    cmp -s "$menu" "$B/SynoBootLoader.conf.before-chain" && ok "menu kept as .before-chain" || ko "before-chain"
    [[ $(kline "$B/DebianSafe.conf") == *" $M" ]] && [[ $(kline "$B/DebianBoot.conf") != *memmap=* ]] && ok "memmap in DebianSafe only" || ko "memmaps"
    [ "$(diff "$menu" "$B/DebianSafe.conf" | grep -c '^>' || true)" -le 1 ] && [ "$(diff "$menu" "$B/DebianBoot.conf" | grep -c '^>' || true)" -le 1 ] \
        && [ "$(diff "$menu" "$B/DebianSafe.conf" | grep '^>' | grep -vc kernel || true)" = 0 ] && ok "copies differ from the menu on the DEBIAN kernel line only" || ko "copies"
    off
    refused "already installed" install && ok "second install refused" || ko "second install"
    refused "never tried" permanent && ok "permanent refused before any test boot" || ko "permanent untested"
    expect "armed" arm && on && [ "$(cat "$B/SynoBootLoader.default")" = "$n" ] && off && ok "armed: entry $n" || ko "arm"
    expect "test mode, ARMED" status && expect "armed for a test boot of this program" status && ok "status armed" || ko "status armed"
    refused "still armed" permanent && ok "permanent refused while armed (no boot yet)" || ko "permanent armed"
    expect "disarmed" disarm && on && [ "$(cat "$B/SynoBootLoader.default")" = 0 ] && off && ok "disarm" || ko "disarm"
    refused "no report" permanent && ok "permanent refused after a manual disarm (no test boot)" || ko "permanent disarmed"
    mf arm; test_boot "$REPORT_NA"
    refused "did not apply" permanent && ok "permanent refused when the test boot did not apply the fix" || ko "permanent not applied"
    mf arm; test_boot; sys_faulty
    refused "running system does not have the fix" permanent && ok "permanent refused when the running system lacks the fix" || ko "permanent running"
    sys_fixed
    expect "permanent: every boot" permanent && on && grep -qx "default $n" "$B/SynoBootLoader.conf" && [ ! -e "$B/SynoBootLoader.default" ] \
        && [ ! -e "$w/m/EFI/ds1812/armed.sha256" ] && off && ok "permanent: default $n, no .default, marker used up" || ko "permanent"
    expect "PERMANENT" status && expect "same as the packaged" status && expect "files:    complete" status && ok "status permanent" || ko "status permanent"
    refused "not in test mode" arm && ok "arm refused when permanent" || ko "arm permanent"
    expect "already has the packaged" update && ok "update: nothing to do" || ko "update same"
    cp "$efi" "$w/new.efi"; printf 'x' >> "$w/new.efi"
    DS1812_MTRRFIX_EFI=$w/new.efi refused "in test mode, disarmed" update && ok "update refused when permanent" || ko "update permanent"
    expect "test mode, disarmed" test && on && grep -qx 'default saved' "$B/SynoBootLoader.conf" && [ "$(cat "$B/SynoBootLoader.default")" = 0 ] && off \
        && ok "back to test mode" || ko "test"
    mf arm; test_boot   # a test boot of the OLD program
    DS1812_MTRRFIX_EFI=$w/new.efi expect "mtrrfix.efi updated" update && on && cmp -s "$w/new.efi" "$w/m/EFI/ds1812/mtrrfix.efi" && off && ok "update" || ko "update"
    DS1812_MTRRFIX_EFI=$w/new.efi refused "never tried" permanent && ok "permanent refused for the new program (only the old one was tried)" || ko "permanent after update"
    expect "DIFFERS from the packaged" status && ok "status sees the difference" || ko "status differs"
    mf update; mf arm; test_boot; mf permanent
    # the menu edited after install (new root=): copies stale, refresh rebuilds them
    on; sed -i 's|root=\([^ ]*\)|root=/dev/NEWROOT|' "$B/SynoBootLoader.conf"; off
    expect "does not match SynoBootLoader.conf" status && ok "status sees a menu edited since install" || ko "status drift"
    mf test; refused "does not match" arm && ok "arm refused on stale copies" || ko "arm drift"
    expect "rebuilt" refresh && on && grep -q 'root=/dev/NEWROOT' "$B/DebianBoot.conf" && grep -q 'root=/dev/NEWROOT' "$B/DebianSafe.conf" && off \
        && ok "refresh: copies follow the menu" || ko "refresh"
    expect "files:    complete" status && ok "complete again" || ko "complete after refresh"
    on; rm "$B/DebianSafe.efi"; off
    refused "DebianSafe.efi missing" arm && refused "DebianSafe.efi missing" permanent && ok "arm and permanent refused on an incomplete chain" || ko "incomplete"
    expect "INCOMPLETE" status && ok "status incomplete" || ko "status incomplete"
    expect "menu is back" remove && on && [ -z "$(ls "$B" | grep -E 'Debian|\.default|before-chain' || true)" ] && [ ! -e "$w/m/EFI/ds1812" ] \
        && grep -q 'root=/dev/NEWROOT' "$B/SynoBootLoader.conf" && sed 's|root=/dev/NEWROOT|X|' "$B/SynoBootLoader.conf" | cmp -s - <(sed 's|root=[^ ]*|X|' "$menu") && off \
        && ok "remove: the edited menu without the chain, no chain file left" || ko "remove"
    refused "not installed" remove && ok "second remove refused" || ko "second remove"
    set_menu "$menu"; mf install; mf remove; on; cmp -s "$menu" "$B/SynoBootLoader.conf" && off && ok "install + remove: menu byte for byte" || ko "byte for byte"
}

echo "== 1. my menu (memmap on DEBIAN, DEBIAN-NO-MEMMAP second)"
chain_cycle "$w/box.conf" 2
echo "== 2. a reader's menu (no memmap, DSM entries, fallback)"
chain_cycle "$w/reader.conf" 3

echo "== 3. menus it must refuse"
sed 's/^default 0$/default 1/' "$w/reader.conf" > "$w/bad"; set_menu "$w/bad"
refused "default 0" install && ok "default other than 0" || ko "default 1"
sed 's/ttyS0,115200n8$/ttyS0,115200n8 memmap=512M$0x40000000/' "$w/reader.conf" > "$w/bad"; set_menu "$w/bad"
refused "memmap other than" install && ok "another memmap" || ko "another memmap"
sed 's/ttyS0,115200n8$/ttyS0,115200n8 memmap=1G$0x400000000/' "$w/reader.conf" > "$w/bad"; set_menu "$w/bad"
refused "memmap other than" install && ok "a memmap that only starts like ours" || ko "memmap prefix"
{ sed -n '1,6p' "$w/reader.conf"; sed -n '/^title SYNOLOGY_1/,$p' "$w/reader.conf"; echo; sed -n '/^title DEBIAN/,/^$/p' "$w/reader.conf"; } > "$w/bad"; set_menu "$w/bad"
refused "first entry" install && ok "DEBIAN not first" || ko "DEBIAN not first"
for t in $'\ttitle SYNOLOGY_1' $'title\tSYNOLOGY_1' 'title=SYNOLOGY_1' ' title SYNOLOGY_1'; do
    sed "s/^title SYNOLOGY_1\$/$t/" "$w/reader.conf" > "$w/bad"; set_menu "$w/bad"
    refused "entries must start with" install && ok "title line $(printf %q "$t") refused" || ko "title $(printf %q "$t")"
done
sed 's/^default 0$/ default 0/' "$w/reader.conf" > "$w/bad"; set_menu "$w/bad"
refused "default" install && ok "indented default refused" || ko "indented default"
set_menu "$w/box.conf"; on; mkdir -p "$w/m/EFI/ds1812"; echo x > "$w/m/EFI/ds1812/mtrrfix.efi"; off
refused "already exists" install && ok "leftover chain file" || ko "leftover"
on; rm -rf "$w/m/EFI/ds1812"; off
mf install; on; printf '\ntitle AFTER\n\troot (hd0,1)\n' >> "$B/SynoBootLoader.conf"; off
refused "not the last entry" arm && refused "not the last entry" remove && ok "chain entry no longer last: refused" || ko "chain not last"
on; cp "$B/SynoBootLoader.conf.before-chain" "$B/SynoBootLoader.conf"; rm -rf "$w/m/EFI/ds1812" "$B"/Debian* "$B/SynoBootLoader.default" "$B/SynoBootLoader.conf.before-chain"; off

echo "== 3b. GRUB entry counting, savedefault, menu-level lines"
sed 's/^title SYNOLOGY_1$/title ----\ntitle SYNOLOGY_1/' "$w/reader.conf" > "$w/bad"; set_menu "$w/bad"
refused "GRUB would not count it" install && ok "title with no command refused" || ko "empty title"
sed 's/ttyS0,115200n8$/ttyS0,115200n8 \\/' "$w/reader.conf" > "$w/bad"; set_menu "$w/bad"
refused "backslash" install && ok "line continuation refused" || ko "backslash"
sed 's|^\tinitrd /rd.gz$|\tinitrd /rd.gz\n\tsavedefault|' "$w/reader.conf" > "$w/bad"; set_menu "$w/bad"
refused "savedefault" install && ok "savedefault refused" || ko "savedefault"
printf '\nfallback 0\n' | cat "$w/reader.conf" - > "$w/bad"; set_menu "$w/bad"
refused "before the first entry" install && ok "fallback inside an entry refused" || ko "fallback in entry"

echo "== 3c. modes the menu can drift into"
set_menu "$w/reader.conf"; mf install
on; printf 1 > "$B/SynoBootLoader.default"; off
expect "SynoBootLoader.default says 1" status && ok "status: .default holds another entry" || ko "saved-other status"
refused "never tried" permanent && ok "permanent refused" || ko "saved-other permanent"
expect "disarmed" disarm && expect "test mode, disarmed" status && ok "disarm clears it" || ko "saved-other disarm"
mf arm; test_boot; mf permanent
on; awk '/^title DEBIAN-MTRRFIX$/{ print "title DEBIAN-PREV\n\troot (hd0,1)\n\tkernel /debian/prev/vmlinuz root=X ro\n" } 1' "$B/SynoBootLoader.conf" > "$w/x"; cp "$w/x" "$B/SynoBootLoader.conf"; off
expect "entry inserted" status && ok "status: entry inserted before the chain in permanent mode" || ko "stray status"
refused "not the chain" refresh && refused "not in test mode" arm && ok "refresh and arm refused" || ko "stray refusals"
expect "test mode, disarmed" test && on && grep -qx 'default saved' "$B/SynoBootLoader.conf" && off && ok "test recovers it" || ko "stray test"
expect "rebuilt" refresh && on && grep -q DEBIAN-PREV "$B/DebianSafe.conf" && off && ok "refresh: the inserted entry reaches the chain's menus" || ko "stray refresh"
expect "armed" arm && ok "then arm works (chain = entry 4)" && on && [ "$(cat "$B/SynoBootLoader.default")" = 4 ] && off || ko "stray arm"
mf disarm; mf remove

echo "== 3d. a chain written before 0.6.0 (flash-chain.sh: no fallback line), permanent"
set_menu "$w/box.conf"; mf install; mf arm; test_boot; mf permanent
on; sed -i '/^fallback 0$/d' "$B/SynoBootLoader.conf"; off
expect "PERMANENT" status && expect "no 'fallback 0'" status && expect "files:    complete" status && ok "legacy chain read, flagged" || ko "legacy status"
expect "still permanent" refresh && on && grep -qx 'fallback 0' "$B/SynoBootLoader.conf" && grep -qx 'default 2' "$B/SynoBootLoader.conf" && off \
    && ok "refresh adds fallback 0, stays permanent" || ko "legacy refresh"
expect "menu is back" remove && on && cmp -s "$w/box.conf" "$B/SynoBootLoader.conf" && off && ok "remove: byte for byte" || ko "legacy remove"

echo "== 3e. arm checks the whole program, not only its first bytes"
mf install; on; head -c 4096 "$efi" > "$w/m/EFI/ds1812/mtrrfix.efi"; off
refused "differs from the packaged" arm && ok "damaged program refused" || ko "damaged program"
mf update; expect "armed" arm && ok "after update, arm works" || ko "arm after update"; mf disarm; mf remove

echo "== 3f. an install that stopped half-way: remove cleans up, install works again"
on; mkdir -p "$w/m/EFI/ds1812"; cp "$efi" "$w/m/EFI/ds1812/mtrrfix.efi"; cp "$B/SynoBootLoader.efi" "$B/DebianBoot.efi"; cp "$B/SynoBootLoader.conf" "$B/SynoBootLoader.conf.before-chain"; off
refused "already exists" install && ok "install refused on leftovers" || ko "leftover install"
expect "left from an earlier chain" status && ok "status lists the leftovers" || ko "leftover status"
expect "menu is back" remove && on && [ ! -e "$w/m/EFI/ds1812" ] && [ ! -e "$B/DebianBoot.efi" ] && cmp -s "$w/box.conf" "$B/SynoBootLoader.conf" && off \
    && ok "remove cleans the leftovers, menu untouched" || ko "leftover remove"
expect "installed in test mode" install && mf remove && ok "install works again" || ko "reinstall"

echo "== 3g. partition 1 mounted elsewhere: refused"
mount -o ro "${lo}p1" "$w/m"
refused "unmount it first" install && refused "unmount it first" status && ok "refused while mounted elsewhere" || ko "mounted elsewhere"
umount "$w/m"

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
