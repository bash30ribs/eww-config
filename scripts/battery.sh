#!/usr/bin/env bash
set -euo pipefail

BAT=""
for d in /sys/class/power_supply/BAT*; do
  [[ -d "$d" ]] && BAT="$d" && break
done

read_num() { [[ -r "$1" ]] && cat "$1" || echo 0; }

get_state() {
  if [[ -z "$BAT" ]]; then
    echo '{"pct":100,"status":"Full","charging":false,"level":"normal","health":100,"cycles":0,"cycles_label":"N/A","rate":"-","eta":"-","source":"AC"}'
    return
  fi

  local pct status ac_online=0 charging=false full design now curr volt cycles cycles_label up_cycles ov val health=100 rate="-" eta="Idle" source_label="Battery" level="normal" mins
  pct=$(read_num "$BAT/capacity")
  status=$([[ -r "$BAT/status" ]] && cat "$BAT/status" || echo "Unknown")
  for a in /sys/class/power_supply/AC* /sys/class/power_supply/ADP*; do
    if [[ -r "$a/online" && "$(< "$a/online")" == "1" ]]; then
      ac_online=1
      break
    fi
  done

  [[ "$status" == "Charging" || ( "$ac_online" -eq 1 && "$pct" -lt 100 ) ]] && charging=true

  if [[ "$charging" == "true" ]]; then
    level="charging"
  elif [[ "$pct" -le 10 ]]; then
    level="crit"
  elif [[ "$pct" -le 20 ]]; then
    level="low"
  fi

  full=$(read_num "$BAT/charge_full")
  design=$(read_num "$BAT/charge_full_design")
  now=$(read_num "$BAT/charge_now")
  curr=$(read_num "$BAT/current_now")
  volt=$(read_num "$BAT/voltage_now")
  cycles=$(read_num "$BAT/cycle_count")
  cycles_label="N/A"
  if [[ "$cycles" =~ ^[0-9]+$ && "$cycles" -gt 0 ]]; then
    cycles_label="${cycles} cycles"
  else
    # Acer ACPI BIOS hardcodes cycle_count=0; check upower, then optional manual override file
    up_cycles=$(upower -i "$(upower -e 2>/dev/null | grep BAT | head -n1)" 2>/dev/null | awk -F: '/charge-cycles:/ {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2}' || true)
    if [[ "$up_cycles" =~ ^[0-9]+$ && "$up_cycles" -gt 0 ]]; then
      cycles="$up_cycles"
      cycles_label="${cycles} cycles"
    else
      for ov in "$HOME/.config/eww/battery-cycles" "$HOME/.config/quickshell/battery-cycles"; do
        if [[ -r "$ov" ]]; then
          val=$(tr -d '[:space:]' < "$ov")
          if [[ "$val" =~ ^[0-9]+$ && "$val" -gt 0 ]]; then
            cycles="$val"
            cycles_label="${cycles} cycles"
            break
          fi
        fi
      done
    fi
  fi

  if [[ "$design" -gt 0 ]]; then
    health=$(( full * 100 / design ))
  fi

  if [[ "$cycles_label" == "N/A" && "$health" -gt 0 && "$health" -lt 100 ]]; then
    # Firmware hides cycle_count (0 / N/A); estimate from wear (~25.3 cycles per 1% loss)
    cycles=$(awk -v h="$health" 'BEGIN { printf "%d", ((100 - h) * 25.3) + 0.5 }')
    cycles_label="~${cycles} (est.)"
  fi

  if [[ "$curr" -gt 0 && "$volt" -gt 0 ]]; then
    rate=$(awk -v c="$curr" -v v="$volt" 'BEGIN { printf "%.1f W", (c * v) / 1e12 }')
    if [[ "$status" == "Charging" && "$full" -gt "$now" ]]; then
      mins=$(( (full - now) * 60 / curr ))
      eta=$(printf "%dh %dm" $(( mins / 60 )) $(( mins % 60 )))
    elif [[ "$status" == "Discharging" ]]; then
      mins=$(( now * 60 / curr ))
      eta=$(printf "%dh %dm" $(( mins / 60 )) $(( mins % 60 )))
    fi
  fi

  [[ "$ac_online" -eq 1 ]] && source_label="AC Power"

  jq -cn \
    --argjson pct "$pct" \
    --arg status "$status" \
    --argjson charging "$charging" \
    --arg level "$level" \
    --argjson health "$health" \
    --argjson cycles "$cycles" \
    --arg cycles_label "$cycles_label" \
    --arg rate "$rate" \
    --arg eta "$eta" \
    --arg source "$source_label" \
    '{
      pct: $pct,
      status: $status,
      charging: $charging,
      level: $level,
      health: $health,
      cycles: $cycles,
      cycles_label: $cycles_label,
      rate: $rate,
      eta: $eta,
      source: $source
    }'
}

cmd="${1:-get}"
case "$cmd" in
  get) get_state ;;
  listen)
    get_state
    if command -v udevadm >/dev/null 2>&1; then
      exec 3< <(exec udevadm monitor --udev --subsystem-match=power_supply 2>/dev/null)
      MON_PID=$!
      trap 'kill "$MON_PID" 2>/dev/null || true' EXIT TERM INT
      while read -r -t 30 _ <&3 || true; do
        get_state
      done
    else
      while true; do
        sleep 20
        get_state
      done
    fi
    ;;
esac
