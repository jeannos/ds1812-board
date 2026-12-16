#!/bin/bash
# Boot a copy of a DS1812+ flash image in QEMU (OVMF) through the real Synology GRUB and the
# mtrrfix chain, on the box's MTRR state (test-mtrrbreak.efi loads it into a 36-bit guest)
# and on a normal one. Checks which loader and which kernel line each case reaches, and what
# the program left on the flash. The Debian kernel on the image starts, then stops for lack
# of its disks: only its command line matters.
# Needs root, KVM, ovmf, efi-shell-x64, mtools, and make -C efi mtrrfix.efi tests.
# Usage: sudo tests/qemu-mtrrfix.sh <flash.img> [box|reader]
#   box    the menu of the image (must have DEBIAN first, 'default 0')
#   reader a part 1 reader's menu: DEBIAN without memmap, DSM entries kept
set -eEuo pipefail
img=${1:?usage: $0 <flash image> [box|reader]}
menu=${2:-box}
here=$(cd "$(dirname "$0")/.." && pwd)
E=$here/efi
for f in mtrrfix.efi mtrrfix-testhang.efi test-mtrrbreak.efi; do
    [ -s "$E/$f" ] || { echo "build $f first (make -C efi mtrrfix.efi tests)" >&2; exit 1; }
done
SHELL_EFI=/usr/share/efi-shell-x64/shellx64.efi
w=$(mktemp -d)
trap 'umount "$w/m" 2>/dev/null || true; [ -n "${lo:-}" ] && losetup -d "$lo" 2>/dev/null; rm -rf "$w"' EXIT
mkdir -p "$w/m"
MF() { FLASH_LOCK=$w/lock DS1812_MTRRFIX_EFI=${PROGRAM:-$E/mtrrfix.efi} bash "$here/files/usr/sbin/ds1812-mtrrfix" --flash-dir "$w/m" "$@" 2>/dev/null; }
on() { lo=$(losetup -fP --show "$w/flash.img"); mount "${lo}p1" "$w/m"; B=$w/m/EFI/boot; }
off() { umount "$w/m"; losetup -d "$lo"; lo=""; }
ok() { echo "PASS: $*"; }; ko() { echo "FAIL: $*"; sed 's/^/    | /' "$w/last.txt"; exit 1; }

# prep FAULTY(1/0) MODE(permanent|armed): fresh copy, the shell starts the loader (the
# firmware of the box starts it directly), the chain installed with ds1812-mtrrfix
prep() {
    cp "$img" "$w/flash.img"; chmod 600 "$w/flash.img"
    on
    rm -rf "$w/m/EFI/ds1812" "$B"/Debian* "$B/SynoBootLoader.default" "$B/SynoBootLoader.conf.before-chain"
    if [ "$menu" = reader ]; then
        printf 'serial --unit=0 --speed=115200\nterminal serial\ndefault 0\ntimeout 3\nfallback 2\n\ntitle DEBIAN\n\troot (hd0,1)\n\tkernel /debian/vmlinuz root=LABEL=ds1812-root ro console=ttyS0,115200n8\n\tinitrd /debian/initrd.img\n\ntitle SYNOLOGY_1\n\troot (hd0,0)\n\tkernel /zImage root=/dev/md0\n\tinitrd /rd.gz\n\ntitle SYNOLOGY_2\n\troot (hd0,1)\n\tkernel /zImage root=/dev/md0\n\tinitrd /rd.gz\n' > "$B/SynoBootLoader.conf"
    fi
    mkdir -p "$w/m/EFI/BOOT"; cp "$SHELL_EFI" "$w/m/EFI/BOOT/BOOTX64.EFI"
    if [ "$1" = 1 ]; then
        cp "$E/test-mtrrbreak.efi" "$w/m/"
        printf 'fs0:\r\n\\test-mtrrbreak.efi\r\n\\EFI\\boot\\SynoBootLoader.efi\r\n' > "$w/m/startup.nsh"
    else
        printf 'fs0:\r\n\\EFI\\boot\\SynoBootLoader.efi\r\n' > "$w/m/startup.nsh"
    fi
    MF install || { off; echo "FAIL: install"; exit 1; }
    MF arm
    if [ "$2" = permanent ]; then
        # permanent needs a test boot of this program that applied the fix: written here as
        # mtrrfix.efi writes it (the real one is case T1), then the report is cleared again
        printf 0 > "$B/SynoBootLoader.default"
        printf 'test mode, disarm ok\napplied: registers 1 and 6 read back as option B\nnext: DebianBoot (no memmap)\n' > "$w/m/EFI/ds1812/mtrrfix.txt"
        MF permanent || { off; echo "FAIL: permanent"; exit 1; }
        rm "$w/m/EFI/ds1812/mtrrfix.txt"
    fi
    off
}
# boot NAME FAULTY [SECONDS]: what the console showed, in $w/last.txt
boot() {
    local cpu=host
    cp /usr/share/OVMF/OVMF_VARS_4M.fd "$w/vars.fd"
    [ "$2" = 1 ] && cpu=host,host-phys-bits=off,phys-bits=36
    timeout "${3:-60}" qemu-system-x86_64 -machine q35 -enable-kvm -cpu "$cpu" -m 2048 -nographic -no-reboot \
        -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
        -drive if=pflash,format=raw,file="$w/vars.fd" -drive format=raw,file="$w/flash.img",if=ide -net none \
        > "$w/$1.log" 2>&1 || true
    tr -d '\033' < "$w/$1.log" | sed 's/\[[0-9;]*[A-Za-z]//g' | tr -s '\r\n' '\n' \
        | grep -aE "Booting '|mtrrfix:|mtrrbreak:|Command line:|Error [0-9]+:|Press any key" > "$w/last.txt" || true
}
saw() { grep -qaE -- "$1" "$w/last.txt"; }
kernel_memmap() { grep -a "Command line:" "$w/last.txt" | grep -qaF 'memmap=1G$0x40000000'; }
booted_kernel() { grep -qa "Command line:" "$w/last.txt"; }
report() { on; grep -E "$1" "$w/m/EFI/ds1812/mtrrfix.txt" >/dev/null 2>&1 && r=0 || r=1; off; return $r; }
default_file() { on; cat "$B/SynoBootLoader.default" 2>/dev/null || echo absent; off; }

echo "== menu: $menu"
echo "== P1 permanent, faulty state: fixed, DebianBoot, no memmap, nothing written"
prep 1 permanent; boot P1 1
saw "load .*DebianBoot.efi: Success" && booted_kernel && ! kernel_memmap && ok "DebianBoot, no memmap" || ko "P1 boot"
on; [ ! -e "$w/m/EFI/ds1812/mtrrfix.txt" ] && [ ! -e "$B/SynoBootLoader.default" ] && off && ok "flash untouched" || { off; ko "P1 wrote"; }

echo "== P2 permanent, normal state: not applied, DebianSafe, memmap, report written"
prep 0 permanent; boot P2 0
saw "load .*DebianSafe.efi: Success" && kernel_memmap && ok "DebianSafe, memmap" || ko "P2 boot"
report "^not applied: state not the known bug" && ok "report says why" || ko "P2 report"

echo "== P3 permanent, faulty, DebianBoot.efi missing: falls back to DebianSafe"
prep 1 permanent; on; rm "$B/DebianBoot.efi"; off; boot P3 1
saw "load .*DebianBoot.efi: Not Found" && saw "load .*DebianSafe.efi: Success" && kernel_memmap && ok "DebianSafe after the failed load" || ko "P3"

echo "== T1 test mode, armed, faulty: disarm, fix, DebianBoot; next boot usual"
prep 1 armed; boot T1 1
saw "test mode, disarm .*Success" && saw "load .*DebianBoot.efi: Success" && ! kernel_memmap && ok "disarmed then fixed" || ko "T1 boot"
[ "$(default_file)" = 0 ] && report "^applied: registers 1 and 6 read back" && ok "disarmed on the flash, report" || ko "T1 flash"

echo "== T2 test mode, armed, faulty, SynoBootLoader.default read-only: disarm fails, MTRRs left alone"
prep 1 armed; lo=$(losetup -fP --show "$w/flash.img"); mattrib -i "${lo}p1" +r ::/EFI/boot/SynoBootLoader.default; losetup -d "$lo"; lo=""
boot T2 1
saw "load .*DebianSafe.efi: Success" && kernel_memmap && ok "DebianSafe, memmap" || ko "T2 boot"
report "^not applied: disarm failed" && ok "report: not applied" || ko "T2 report"

echo "== T3 test mode, armed, a build that hangs after the disarm: power cycle = usual boot"
PROGRAM=$E/mtrrfix-testhang.efi prep 1 armed; boot T3 1 40
saw "TEST_HANG" && ! booted_kernel && ok "hung" || ko "T3 hang"
boot T3b 1
! saw "mtrrfix:" && booted_kernel && ok "power cycle: usual DEBIAN entry, no chain" || ko "T3 power cycle"
echo "== F test mode, armed, mtrrfix.efi damaged (loader refuses it): 'fallback 0' boots DEBIAN"
prep 1 armed; on; head -c 4096 "$E/mtrrfix.efi" > "$w/m/EFI/ds1812/mtrrfix.efi"; off; boot F 1
# (with the menu shown, its redraw can hide the "Booting" line: the error, then a kernel)
saw "Error [0-9]+:" && booted_kernel && ! saw "mtrrfix:" && ! saw "Press any key" && ok "fell back to DEBIAN, no 'Press any key'" || ko "F fallback"
echo "ALL PASSED ($menu)"
