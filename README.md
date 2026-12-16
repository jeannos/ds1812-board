# ds1812-board

Debian 13 platform support for the Synology DS1812+, without DSM.

| Program | What it does |
|---|---|
| `ds1812-boardd` | daemon: fan level from the CPU and disk temperatures, fan speed watch (both rear fans), status and power LEDs, bay LEDs 1-8, beeper, power button (hold 2 s = clean shutdown) |
| `ds1812-board-macs` | gives LAN1 and LAN2 the unit's own MAC addresses, read from the `vender` file on the boot flash (systemd `.link` files) |
| `ds1812-flash-kernel` | copies the newest kernel and initrd to the boot flash, keeps the previous one in `/debian/prev` (only a copy verified on the device, `SHA256SUMS` next to it, goes there); one run at a time, never on a damaged FAT; run by the kernel and initramfs hooks |
| `ds1812-board` | sends one command to the front-panel microcontroller by hand |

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

## Licence

MIT, see `LICENSE`. Not made or supported by Synology.
