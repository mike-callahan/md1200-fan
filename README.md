# MD1200 Fan Controller

A Bash daemon that automatically controls the fan speed of a **Dell MD1200 disk enclosure** based on the average temperature of its drives. It communicates with the enclosure over a serial connection and supports configurable temperature curves, fail-safe behavior, and syslog alerting.

---

## Features

- **Temperature-driven fan control** — samples drive temps via `smartctl` and maps them to a fan speed percentage using a configurable power curve
- **Decoupled timers** — slow temperature sampling (e.g. every 90 s) and fast serial heartbeat (e.g. every 5 s) run independently
- **Burst sending** — sends each speed command multiple times per tick to work around unreliable serial delivery
- **Fail-safe mode** — if too many drives fail to report a temperature, the fan is immediately forced to `MAX_SPEED` and a syslog alert is triggered
- **Persistent drive paths** — uses `/dev/disk/by-id/` symlinks instead of ephemeral `/dev/sdX` names
- **Boot validation** — checks all configured drive paths at startup and warns on any that are missing or incorrect

---

## Requirements

- **`smartctl`** (from `smartmontools`) — used to query drive temperatures over SCSI
- **`awk`** — standard; used for temperature averaging and curve math
- A serial device (default `/dev/ttyUSB0`) connected to the MD1200 enclosure

---

## Configuration

All settings are at the top of the script under `# -------- Config --------`.

| Variable | Default | Description |
|---|---|---|
| `SERIAL` | `/dev/ttyUSB0` | Serial device path to the MD1200 |
| `DRIVES` | *(array)* | List of `/dev/disk/by-id/` paths for the enclosure's drives |
| `MIN_SPEED` | `15` | Minimum fan speed (%) |
| `MAX_SPEED` | `60` | Maximum fan speed (%) |
| `DEFAULT` | `MIN_SPEED` | Fan speed used at startup before first temp sample |
| `MIN_TEMP` | `20` | Temperature (°C) below which fan runs at `MIN_SPEED` |
| `MAX_TEMP` | `45` | Temperature (°C) above which fan runs at `MAX_SPEED` |
| `CURVE_EXP` | `2` | Exponent for the fan curve (see [Fan Curve](#fan-curve)) |
| `TEMP_INTERVAL` | `90` | How often to sample drive temperatures (seconds) |
| `SEND_INTERVAL` | `5` | How often to send the current speed command (seconds) |
| `SEND_BURST` | `3` | Number of times to send the command per tick |
| `SEND_BURST_DELAY` | `0.5` | Delay between burst sends (seconds) |
| `FAIL_THRESHOLD` | `1` | Number of failed temp reads that triggers fail-safe mode |
| `LOG_TAG` | `md1200-fan` | Tag used in syslog messages |
| `USE_SYSLOG` | `1` | Set to `0` to disable `logger` and echo-only logging |

### Finding Your Drive Paths

```bash
ls -la /dev/disk/by-id/ | grep -v part
```

Prefer `wwn-*` entries. Fall back to `scsi-*` if no WWN is available. Populate the `DRIVES` array with the full paths, e.g.:

```bash
DRIVES=(
  /dev/disk/by-id/wwn-0x5000c500abcdef01
  /dev/disk/by-id/wwn-0x5000c500abcdef02
  ...
)
```

---

## Fan Curve

The fan speed is mapped from the average drive temperature using a power curve:

```
speed = MIN_SPEED + (MAX_SPEED - MIN_SPEED) × ((temp - MIN_TEMP) / (MAX_TEMP - MIN_TEMP)) ^ CURVE_EXP
```

| `CURVE_EXP` | Behavior |
|---|---|
| `1` | Linear ramp |
| `2` | Quadratic — quiet at low temps, ramps up quickly when hot |
| `0.5` | Square root — aggressive early response |

---

## Fail-Safe Mode

If the number of drives that fail to report a temperature reaches `FAIL_THRESHOLD` during any sampling cycle, the controller:

1. Forces the fan to `MAX_SPEED` immediately
2. Logs a `FAIL-SAFE ON` alert to stderr and syslog
3. Stays in fail-safe until all (or enough) drives recover

When drives come back, a `RECOVERY` message is logged and normal curve control resumes.

---

## Usage

Make the script executable and run it as root (required for `smartctl` raw device access):

```bash
chmod +x md1200_fan.sh
sudo ./md1200_fan.sh
```

To run as a persistent service, create a systemd unit:

```ini
[Unit]
Description=MD1200 Fan Controller
After=multi-user.target

[Service]
ExecStart=/usr/local/bin/md1200_fan.sh
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
```

---

## Status Output

On each temperature sample, the script prints a status line to stdout:

```
[MD1200 Fan] Drives Reporting Temps: 9 / 9 | Temp Unavailable: 0 | Avg Temp: 34°C | Target: 36% | State: NORMAL
```

Alerts and recovery events are also written to syslog (tagged `md1200-fan`) when `USE_SYSLOG=1`.

---

## License

MIT — use freely, modify as needed.