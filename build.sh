#!/bin/bash
# Build dist/ds1812-board_<version>_all.deb from files/ and debian/ (no debhelper).
set -eEuo pipefail
cd "$(dirname "$0")"
VERSION=$(sed -n '1s/^ds1812-board (\([^)]*\)).*/\1/p' debian/changelog)
[ -n "$VERSION" ] || { echo "no version in debian/changelog" >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root=$work/root
cp -a files "$root"
# mtrrfix.efi, the EFI program of the MTRR fix chain (gnu-efi; the build is reproducible:
# the same sources and toolchain give the same file)
[ -f /usr/lib/crt0-efi-x86_64.o ] || { echo "gnu-efi is needed to build mtrrfix.efi" >&2; exit 1; }
cp -a efi "$work/efi"
make -s -C "$work/efi" clean mtrrfix.efi >/dev/null
install -D -m 644 "$work/efi/mtrrfix.efi" "$root/usr/lib/ds1812-board/mtrrfix.efi"
doc=$root/usr/share/doc/ds1812-board
install -d "$doc" "$root/DEBIAN"
install -m 644 README.md debian/copyright "$doc/"
gzip -9n -c debian/changelog > "$doc/changelog.Debian.gz"
install -m 644 debian/conffiles "$root/DEBIAN/"
install -m 755 debian/postinst debian/prerm debian/postrm "$root/DEBIAN/"
chmod -R u=rwX,go=rX "$root"
size=$(du -sk --exclude=DEBIAN "$root" | cut -f1)
sed -e "s/@VERSION@/$VERSION/" -e "s/@SIZE@/$size/" debian/control.in > "$root/DEBIAN/control"
# reproducible: fixed owners, modes and times
find "$root" -exec touch -h -d "@$(git log -1 --format=%ct 2>/dev/null || echo 0)" {} +
mkdir -p dist
out=dist/ds1812-board_${VERSION}_all.deb
dpkg-deb --root-owner-group -Zxz --build "$root" "$out" >/dev/null
echo "$out"
