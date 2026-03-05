#!/usr/bin/env bash
set -uo pipefail

# -------- Config --------
SERIAL="/dev/ttyUSB0"

# Use persistent by-id paths instead of /dev/sdX.
# To find yours: ls -la /dev/disk/by-id/ | grep -v part
# Prefer wwn-* entries; fall back to scsi-* if no WWN is available.
DRIVES=(
  /dev/disk/by-id/wwn-0x0000000000000001
  /dev/disk/by-id/wwn-0x0000000000000002
  /dev/disk/by-id/wwn-0x0000000000000003
  /dev/disk/by-id/wwn-0x0000000000000004
  /dev/disk/by-id/wwn-0x0000000000000005
  /dev/disk/by-id/wwn-0x0000000000000006
  /dev/disk/by-id/wwn-0x0000000000000007
  /dev/disk/by-id/wwn-0x0000000000000008
  /dev/disk/by-id/wwn-0x0000000000000009
)

# Fan speed bounds (%)
MIN_SPEED=15
MAX_SPEED=60
DEFAULT=$MIN_SPEED

# Temp range (°C) for curve scaling
MIN_TEMP=20
MAX_TEMP=45

# Curve shape:
#   1   = linear ramp
#   2   = quadratic (quiet early, ramps faster when hot)
#   0.5 = sqrt (aggressive early)
CURVE_EXP=2

# Timers (seconds)
TEMP_INTERVAL=90     # sample drive temps every N seconds (30/60/90)
SEND_INTERVAL=5      # send set_speed every N seconds
SEND_BURST=3         # how many times per send tick
SEND_BURST_DELAY=0.5 # delay between burst sends (seconds)

# Safety / alerting
FAIL_THRESHOLD=1     # if this many drives fail to report temp in a sample -> MAX fan + alert
LOG_TAG="md1200-fan"
USE_SYSLOG=1         # set 0 to disable syslog 'logger' and just echo

# -------- Helpers --------
now_ts() { date +%s; }

notify() {
  local msg="$1"
  echo "[${LOG_TAG}] $msg" >&2
  if (( USE_SYSLOG )); then
    logger -t "$LOG_TAG" -- "$msg" 2>/dev/null || true
  fi
}

get_temp() {
  # Resolve the by-id symlink to a real block device, then query via smartctl.
  # This handles the case where the symlink exists but the device is absent.
  local byid_path="$1"
  local resolved
  resolved=$(readlink -f "$byid_path" 2>/dev/null) || return 1
  [[ -b "$resolved" ]] || return 1
  smartctl -a -d scsi "$resolved" 2>/dev/null | awk '/Current Drive Temperature/ {print $4; exit}'
}

average_numbers() {
  awk '{s+=$1; c++} END {if(c==0){print 0}else{print int(s/c + 0.5)}}' <(printf "%s\n" "$@")
}

map_speed() {
  local temp=$1
  local tmin=$2 tmax=$3 smin=$4 smax=$5 exp=$6
  if (( temp <= tmin )); then echo "$smin"; return; fi
  if (( temp >= tmax )); then echo "$smax"; return; fi
  awk -v t="$temp" -v tmin="$tmin" -v tmax="$tmax" \
      -v smin="$smin" -v smax="$smax" -v p="$exp" \
      'BEGIN { x=(t-tmin)/(tmax-tmin); y=x^p; print int(smin + (smax-smin)*y + 0.5) }'
}

wake_serial() {
  echo -ne "\r" > "$SERIAL" 2>/dev/null || true
  sleep 0.3
}

send_speed() {
  local spd=$1
  echo -ne "set_speed $spd\r" > "$SERIAL" 2>/dev/null
}

# -------- Boot --------
# Validate that all configured by-id paths resolve to real block devices.
# Warn on missing drives but don't abort — a drive may be absent intentionally.
notify "Validating drive paths..."
for d in "${DRIVES[@]}"; do
  resolved=$(readlink -f "$d" 2>/dev/null) || { notify "WARNING: symlink missing for $d — drive absent or path wrong"; continue; }
  [[ -b "$resolved" ]] || notify "WARNING: $d -> $resolved is not a block device"
done

wake_serial
for i in {1..10}; do
  send_speed "$DEFAULT"
  sleep 0.3
done

# Initial state
SPEED_TARGET=$DEFAULT
CURRENT_TEMP=$MIN_TEMP
last_temp_ts=$(now_ts)
last_send_ts=0
ALERT_ACTIVE=0   # 0=normal, 1=fail-safe (max fan)

# -------- Main loop (decoupled timers + fail-safe) --------
while true; do
  now=$(now_ts)

  # 1) Sample temps on the slow cadence
  if (( now - last_temp_ts >= TEMP_INTERVAL )); then
    temps=()
    failed=0

    for d in "${DRIVES[@]}"; do
      t=$(get_temp "$d" || true)
      if [[ -n "${t:-}" ]]; then
        temps+=("$t")
      else
        (( failed++ ))
      fi
    done

    # Fail-safe logic
    if (( failed >= FAIL_THRESHOLD )); then
      if (( ALERT_ACTIVE == 0 )); then
        notify "FAIL-SAFE ON: ${failed}/${#DRIVES[@]} temp probes failed (>= ${FAIL_THRESHOLD}). Forcing fan to MAX (${MAX_SPEED}%)."
      fi
      ALERT_ACTIVE=1
      SPEED_TARGET=$MAX_SPEED
    else
      if (( ALERT_ACTIVE == 1 )); then
        notify "RECOVERY: temp probes restored (${failed} failures). Returning to curve control."
      fi
      ALERT_ACTIVE=0

      if (( ${#temps[@]} == 0 )); then
        : "${CURRENT_TEMP:=$MIN_TEMP}"
      else
        CURRENT_TEMP=$(average_numbers "${temps[@]}")
      fi
      SPEED_TARGET=$(map_speed "$CURRENT_TEMP" "$MIN_TEMP" "$MAX_TEMP" "$MIN_SPEED" "$MAX_SPEED" "$CURVE_EXP")
    fi

    echo "[MD1200 Fan] Drives Reporting Temps: $(( ${#DRIVES[@]} - failed )) / ${#DRIVES[@]} | Temp Unavailable: ${failed} | Avg Temp: ${CURRENT_TEMP}°C | Target: ${SPEED_TARGET}% | State: $([[ $ALERT_ACTIVE -eq 1 ]] && echo 'FAIL-SAFE' || echo 'NORMAL')"

    last_temp_ts=$now
  fi

  # 2) Send set_speed on fast cadence (even if target unchanged)
  if (( now - last_send_ts >= SEND_INTERVAL )); then
    for i in $(seq 1 "$SEND_BURST"); do
      send_speed "$SPEED_TARGET"
      sleep "$SEND_BURST_DELAY"
    done
    last_send_ts=$now
  fi

  sleep 1
done