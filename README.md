# ds1812-board

Debian 13 platform support for the Synology DS1812+, without DSM.

| Program | What it does |
|---|---|
| `ds1812-boardd` | daemon: fan level from the CPU and disk temperatures, fan speed watch (both rear fans), status and power LEDs, bay LEDs 1-8, beeper, power button (hold 2 s = clean shutdown) |
| `ds1812-board-macs` | gives LAN1 and LAN2 the unit's own MAC addresses, read from the `vender` file on the boot flash (systemd `.link` files) |
| `ds1812-flash-kernel` | copies the newest kernel and initrd to the boot flash, keeps the previous one in `/debian/prev` (only a copy verified on the device, `SHA256SUMS` next to it, goes there); one run at a time, never on a damaged FAT; run by the kernel and initramfs hooks |
| `ds1812-board` | sends one command to the front-panel microcontroller by hand |
| `ds1812-mtrrfix` | installs and manages the boot chain that corrects the BIOS MTRR bug (below); never run automatically |

**Only for a DS1812+.** The daemon checks the machine first (DMI product "GRANITE WELL", Atom
D2700, Synology boot flash) and does not start otherwise; the MAC tool and the kernel hook do
nothing without the Synology boot flash.

Settings: `/etc/ds1812-board.conf`. State: `/run/ds1812-board/state`. Log: `journalctl -u ds1812-boardd`.

**Disk groups.** Disks of different kinds can have their own temperature range: a
`[disks <name>]` section lists model and/or serial glob patterns with a `low` and a `high`
temperature. A disk joins the first group that matches it; disks in no group use
`disk_low`/`disk_high` of `[fans]`. For example, to let SSDs run warmer than the hard disks:

```ini
[disks ssd]
models =
    SK hynix SC210*
    APPLE SSD *
low = 55
high = 70
```

The log names each disk's group when the daemon first sees it.

**Metrics.** With `prometheus-node-exporter` installed, the daemon also writes
`/var/lib/prometheus/node-exporter/ds1812-board.prom` for its textfile collector:

| Metric | What |
|---|---|
| `ds1812_board_fan_duty_percent` | fan level sent to the microcontroller |
| `ds1812_board_fan_rpm{fan}` | speed of each rear fan |
| `ds1812_board_fan_fault` | 1 while a rear fan is seen stopped |
| `ds1812_board_cpu_temp_mean_celsius` | CPU temperature mean used by the fan curve |
| `ds1812_board_bay_led{bay,disk}` | bay LED: 0 off, 1 green, 2 orange |
| `ds1812_board_bay_disk_temp_celsius{bay,disk}` | temperature of the disk in each bay |

The file is removed when the daemon stops.

## The BIOS MTRR bug and `ds1812-mtrrfix`

With 4 GB of RAM, the DS1812+ BIOS covers the memory below 4 GB with a wrong MTRR mask
(`NOT(3 GB - 1)` = `0xF40000000`, which has a hole): the second gigabyte, 1-2 GB, is left
**uncachable**, and memory there is about 100 times slower. Linux uses it like any other RAM,
so the whole box is slow at random. To see it: `cat /proc/mtrr` shows one write-back range
of 3072 MB at base 0 that does not really cover 1-2 GB.

Two ways out:

- **`memmap=1G$0x40000000`** on the kernel line of the `DEBIAN` entry: Linux never uses that
  gigabyte. Safe and simple; 1 GB is lost (about 2.9 GB left).
- **The chain**: a small EFI program, `mtrrfix.efi`, started by the boot loader before Linux,
  writes the textbook layout (0-2 GB and 2-3 GB write-back) with the procedure of the Intel
  SDM (11.11.8), then starts Linux without `memmap` (about 3.9 GB). It writes the registers
  only on the exact faulty state; in every other case, and if any file is missing, it starts
  Linux **with** `memmap`. In permanent mode it writes nothing to the flash at boot.

```text
firmware -> SynoBootLoader.efi (GRUB 0.97), entry DEBIAN-MTRRFIX
         -> /EFI/ds1812/mtrrfix.efi
         -> DebianBoot.efi (a copy of the loader, menu without memmap) when fixed
            DebianSafe.efi (a copy of the loader, menu with memmap) otherwise
         -> Linux
```

The package never changes the boot path by itself. To install the chain, after a **backup of
the whole flash module**:

```sh
sudo ds1812-mtrrfix install     # test mode, disarmed: the next boot is still the usual one
sudo ds1812-mtrrfix arm         # the next boot only goes through the chain
sudo reboot
sudo ds1812-mtrrfix status      # "running: fix in place ... no memmap"
sudo ds1812-mtrrfix permanent   # every boot goes through the chain
```

In test mode the program first puts the menu back on the usual entry: if anything hangs, a
power cycle (hold the power button) gives the usual boot. `permanent` refuses until the
program on the flash has done such a test boot and applied the fix (its report says so, and
the running system has the fix). `remove` puts the menu back without the chain. Removing the
package leaves the chain on the flash, so the box keeps booting.

When a new package brings a different `mtrrfix.efi`, `status` says so; it is tried once in
test mode before it becomes permanent: `test`, `update`, `arm`, reboot, `status`,
`permanent`.

The chain's two menus are derived from `SynoBootLoader.conf` (the same menu, with and without
`memmap` on `DEBIAN`). To edit that menu: `ds1812-mtrrfix test`, edit it (new entries go
**before** the `DEBIAN-MTRRFIX` entry, which stays last), `ds1812-mtrrfix refresh`, then
`arm`, reboot, `permanent`. Until `refresh`, `status` reports the difference and `arm` and
`permanent` refuse. The tool refuses menus it might read differently from GRUB 0.97: indented,
tab or `title=` entries, an entry without a `root`/`kernel`/`chainloader` line (GRUB does not
count it), lines ending in a backslash, `savedefault`, `DEBIAN` not first, another `memmap`.

The menu with the chain says `fallback 0` first: if the loader cannot start a damaged
`mtrrfix.efi`, it boots `DEBIAN` instead of waiting at "Press any key". A **missing** file is
different: Synology's loader then retries and resets forever. `arm` checks the program read
back from the device, and the monitoring should alert when a chain file disappears (the
`status` line `files:`).

`/EFI/ds1812/mtrrfix.txt` on partition 1 is the program's report (in test mode, or when the
fix could not be applied). The source is in `efi/` (gnu-efi); `tests/mtrrfix-chain-test.sh`
tests the tool on a loop copy of a flash image, `tests/qemu-mtrrfix.sh` boots such a copy
in QEMU through the real loader on the faulty MTRR state.

## Requirements

- A DS1812+ booted by its own flash module, with a `title DEBIAN` entry in
  `EFI/boot/SynoBootLoader.conf` loading `/debian/vmlinuz` and `/debian/initrd.img`
  from the second partition.
- A backup of the whole flash module before anything else.

## Install

From the signed repository at <https://pkg.lubatti.eu>, on Debian 13 (trixie). Check the key's
fingerprint on that page before you trust it.

```sh
curl -fsSL https://pkg.lubatti.eu/key.gpg | sudo tee /usr/share/keyrings/lubatti.gpg >/dev/null
echo "deb [signed-by=/usr/share/keyrings/lubatti.gpg] https://pkg.lubatti.eu/deb trixie main" \
  | sudo tee /etc/apt/sources.list.d/lubatti.list
sudo apt update && sudo apt install ds1812-board
```

Each release is also on the GitHub release page, with `SHA256SUMS` and its signature
`SHA256SUMS.asc` (same key).

## Build

```sh
./build.sh          # writes dist/ds1812-board_<version>_all.deb
```

Needs `gnu-efi`, `gcc` and `binutils` for `mtrrfix.efi`. The build is reproducible: the same
sources and toolchain give the same file, so `status` can compare the flash copy with the
packaged one.

## Licence

MIT, see `LICENSE`. Not made or supported by Synology.
