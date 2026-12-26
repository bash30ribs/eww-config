#!/usr/bin/env bash
set -euo pipefail

BAT=""
for d in /sys/class/power_supply/BAT*; do
  [[ -d "$d" ]] && BAT="$d" && break
done

STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
BAT_NOTIFY_STATE="$STATE_DIR/eww-bat-notify-state"

read_num() {
  if [[ -r "$1" ]]; then
    local v=""
    IFS= read -r v < "$1" || true
    printf '%s' "${v:-0}"
  else
    printf '0'
  fi
}

UPOWER_PROBED=0
UPOWER_CYCLES=0

battery_icon() {
  local pct="$1" charging="$2" plugged="$3"
  if [[ "$charging" == "true" ]]; then
    printf '󱐋'
  elif [[ "$plugged" == "true" ]]; then
    printf '󰚥'
  elif (( pct >= 95 )); then
    printf '󰁹'
  elif (( pct >= 85 )); then
    printf '󰂂'
  elif (( pct >= 75 )); then
    printf '󰂁'
  elif (( pct >= 65 )); then
    printf '󰂀'
  elif (( pct >= 55 )); then
    printf '󰁿'
  elif (( pct >= 45 )); then
    printf '󰁾'
  elif (( pct >= 35 )); then
    printf '󰁽'
  elif (( pct >= 25 )); then
    printf '󰁼'
  elif (( pct >= 15 )); then
    printf '󰁻'
  elif (( pct >= 6 )); then
    printf '󰁺'
  else
    printf '󰂎'
  fi
}

get_state() {
  if [[ -z "$BAT" ]]; then
    echo '{"pct":100,"status":"Full","status_label":"Full · On AC","charging":false,"plugged":true,"discharging":false,"level":"plugged","icon":"󰚥","health":100,"cycles":0,"cycles_label":"N/A","rate":"-","eta":"Full","source":"AC Power","has_limiter":false,"limiter":false}'
    return
  fi

  local pct status="Unknown" status_label ac_online=0 charging=false plugged=false discharging=false
  local full design now curr volt pwr cycles cycles_label ov val="" health=100 rate="-" eta="Idle" source_label="Battery" level="normal" mins icon
  local limiter_path="/sys/devices/platform/acer-wmi/predator_sense/battery_limiter" has_limiter=false limiter=false

  if [[ -e "$limiter_path" ]]; then
    has_limiter=true
    if [[ "$(read_num "$limiter_path")" == "1" ]]; then
      limiter=true
    fi
  fi

  pct=$(read_num "$BAT/capacity")
  [[ "$pct" =~ ^[0-9]+$ ]] || pct=0
  [[ -r "$BAT/status" ]] && IFS= read -r status < "$BAT/status" || true

  for a in /sys/class/power_supply/AC* /sys/class/power_supply/ADP*; do
    if [[ -r "$a/online" && "$(< "$a/online")" == "1" ]]; then
      ac_online=1
      break
    fi
  done

  [[ "$ac_online" -eq 1 ]] && plugged=true
  # Only mark charging when the battery is actually charging (not on AC charge-limit hold)
  [[ "$status" == "Charging" ]] && charging=true
  [[ "$status" == "Discharging" && "$plugged" == "false" ]] && discharging=true

  if [[ "$charging" == "true" ]]; then
    level="charging"
    status_label="Charging"
  elif [[ "$plugged" == "true" ]]; then
    level="plugged"
    if [[ "$status" == "Full" || "$pct" -ge 100 ]]; then
      status_label="Full · On AC"
    elif [[ "$limiter" == "true" ]]; then
      status_label="On AC · 80% Limit"
    else
      status_label="On AC · Charge hold"
    fi
  elif [[ "$pct" -le 10 ]]; then
    level="crit"
    status_label="Discharging · Critical"
  elif [[ "$pct" -le 20 ]]; then
    level="low"
    status_label="Discharging · Low"
  else
    level="normal"
    status_label="Discharging"
  fi

  icon=$(battery_icon "$pct" "$charging" "$plugged")

  full=$(read_num "$BAT/charge_full")
  design=$(read_num "$BAT/charge_full_design")
  now=$(read_num "$BAT/charge_now")
  curr=$(read_num "$BAT/current_now")
  volt=$(read_num "$BAT/voltage_now")
  pwr=$(read_num "$BAT/power_now")

  # Fallback for energy_* sysfs drivers
  if [[ "$full" -eq 0 ]]; then
    full=$(read_num "$BAT/energy_full")
    design=$(read_num "$BAT/energy_full_design")
    now=$(read_num "$BAT/energy_now")
  fi

  cycles=$(read_num "$BAT/cycle_count")
  cycles_label="N/A"
  if [[ "$cycles" =~ ^[0-9]+$ && "$cycles" -gt 0 ]]; then
    cycles_label="${cycles} cycles"
  else
    # Acer ACPI BIOS hardcodes cycle_count=0; probe upower once per listener session
    if (( UPOWER_PROBED == 0 )); then
      local up_dev up_cycles
      up_dev=$(upower -e 2>/dev/null | grep -m1 BAT || true)
      if [[ -n "$up_dev" ]]; then
        up_cycles=$(upower -i "$up_dev" 2>/dev/null | awk -F: '/charge-cycles:/ {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2}' || true)
        if [[ "$up_cycles" =~ ^[0-9]+$ && "$up_cycles" -gt 0 ]]; then
          UPOWER_CYCLES="$up_cycles"
        fi
      fi
      UPOWER_PROBED=1
    fi
    if (( UPOWER_CYCLES > 0 )); then
      cycles="$UPOWER_CYCLES"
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
    if [[ "$charging" == "true" && "$full" -gt "$now" ]]; then
      mins=$(( (full - now) * 60 / curr ))
      eta=$(printf "%dh %dm" $(( mins / 60 )) $(( mins % 60 )))
    elif [[ "$discharging" == "true" ]]; then
      mins=$(( now * 60 / curr ))
      eta=$(printf "%dh %dm" $(( mins / 60 )) $(( mins % 60 )))
    fi
  elif [[ "$pwr" -gt 0 ]]; then
    rate=$(awk -v p="$pwr" 'BEGIN { printf "%.1f W", p / 1e6 }')
    if [[ "$charging" == "true" && "$full" -gt "$now" ]]; then
      mins=$(( (full - now) * 60 / pwr ))
      eta=$(printf "%dh %dm" $(( mins / 60 )) $(( mins % 60 )))
    elif [[ "$discharging" == "true" ]]; then
      mins=$(( now * 60 / pwr ))
      eta=$(printf "%dh %dm" $(( mins / 60 )) $(( mins % 60 )))
    fi
  fi

  if [[ "$eta" == "Idle" ]]; then
    if [[ "$plugged" == "true" && "$charging" == "false" ]]; then
      if [[ "$status" == "Full" || "$pct" -ge 100 ]]; then
        eta="Full"
      else
        eta="Paused (AC)"
      fi
    elif [[ "$discharging" == "true" ]]; then
      eta="Calculating…"
    fi
  fi

  [[ "$plugged" == "true" ]] && source_label="AC Power"

  jq -cn \
    --argjson pct "$pct" \
    --arg status "$status" \
    --arg status_label "$status_label" \
    --argjson charging "$charging" \
    --argjson plugged "$plugged" \
    --argjson discharging "$discharging" \
    --arg level "$level" \
    --arg icon "$icon" \
    --argjson health "$health" \
    --argjson cycles "$cycles" \
    --arg cycles_label "$cycles_label" \
    --arg rate "$rate" \
    --arg eta "$eta" \
    --arg source "$source_label" \
    --argjson has_limiter "$has_limiter" \
    --argjson limiter "$limiter" \
    '{
      pct: $pct,
      status: $status,
      status_label: $status_label,
      charging: $charging,
      plugged: $plugged,
      discharging: $discharging,
      level: $level,
      icon: $icon,
      health: $health,
      cycles: $cycles,
      cycles_label: $cycles_label,
      rate: $rate,
      eta: $eta,
      source: $source,
      has_limiter: $has_limiter,
      limiter: $limiter
    }'
}

# Send a single notch notification when transitioning into Discharging (never spams)
maybe_notify_discharge() {
  local json="$1"
  local is_dis pct eta prev=""
  is_dis=$(jq -r '.discharging // false' <<< "$json" 2>/dev/null || echo "false")
  pct=$(jq -r '.pct // 0' <<< "$json" 2>/dev/null || echo "0")
  eta=$(jq -r '.eta // ""' <<< "$json" 2>/dev/null || echo "")

  [[ -r "$BAT_NOTIFY_STATE" ]] && IFS= read -r prev < "$BAT_NOTIFY_STATE" || true

  if [[ "$is_dis" == "true" ]]; then
    if [[ "$prev" != "discharging" ]]; then
      printf 'discharging\n' > "$BAT_NOTIFY_STATE"
      if command -v notify-send >/dev/null 2>&1; then
        local body="${pct}% remaining"
        if [[ -n "$eta" && "$eta" != "Idle" && "$eta" != "Calculating…" && "$eta" != "Paused (AC)" && "$eta" != "Full" ]]; then
          body="${pct}% · ${eta} remaining"
        fi
        notify-send -a "Battery" -u normal -i battery-discharging "Battery discharging" "$body" >/dev/null 2>&1 &
      fi
    fi
  else
    # Reset arm state once plugged back in (AC / Charging / Full / Not charging)
    if [[ "$prev" != "ac" ]]; then
      printf 'ac\n' > "$BAT_NOTIFY_STATE"
    fi
  fi
}

cmd="${1:-get}"
case "$cmd" in
  get) get_state ;;
  toggle-limiter)
    limiter_path="/sys/devices/platform/acer-wmi/predator_sense/battery_limiter"
    if [[ -w "$limiter_path" ]]; then
      cur=$(read_num "$limiter_path")
      if [[ "$cur" == "1" ]]; then
        printf '0' > "$limiter_path" 2>/dev/null || true
        "$HOME/.config/eww/scripts/osd.sh" show "󰂄" "Charge Limit: 100%" -1 >/dev/null 2>&1 &
      else
        printf '1' > "$limiter_path" 2>/dev/null || true
        "$HOME/.config/eww/scripts/osd.sh" show "󰂄" "Charge Limit: 80%" -1 >/dev/null 2>&1 &
      fi
    fi
    timeout 1.5 eww --config "${EWW_CFG:-$HOME/.config/eww}" --no-daemonize update battery="$(get_state)" >/dev/null 2>&1 || true
    ;;
  listen)
    last_out=$(get_state)
    # Seed state file without firing a spurious notification on startup/reload
    if [[ ! -r "$BAT_NOTIFY_STATE" ]]; then
      if [[ "$(jq -r '.discharging // false' <<< "$last_out" 2>/dev/null || echo false)" == "true" ]]; then
        printf 'discharging\n' > "$BAT_NOTIFY_STATE"
      else
        printf 'ac\n' > "$BAT_NOTIFY_STATE"
      fi
    fi
    printf '%s\n' "$last_out"
    if command -v udevadm >/dev/null 2>&1; then
      exec 3< <(exec udevadm monitor --udev --subsystem-match=power_supply 2>/dev/null)
      MON_PID=$!
      trap 'kill "$MON_PID" 2>/dev/null || true' EXIT TERM INT
      last_ms=0
      while true; do
        rc=0
        IFS= read -r -t 30 line <&3 || rc=$?
        if (( rc > 128 )); then
          cur_out=$(get_state)
          maybe_notify_discharge "$cur_out"
          if [[ "$cur_out" != "$last_out" ]]; then
            last_out="$cur_out"
            printf '%s\n' "$cur_out"
          fi
        elif (( rc == 0 )); then
          case "$line" in
            UDEV*power_supply*)
              now_ms=$(date +%s%3N)
              if (( now_ms - last_ms >= 350 )); then
                last_ms="$now_ms"
                cur_out=$(get_state)
                maybe_notify_discharge "$cur_out"
                if [[ "$cur_out" != "$last_out" ]]; then
                  last_out="$cur_out"
                  printf '%s\n' "$cur_out"
                fi
              fi
              ;;
          esac
        else
          break
        fi
      done
    else
      while true; do
        sleep 20
        cur_out=$(get_state)
        maybe_notify_discharge "$cur_out"
        if [[ "$cur_out" != "$last_out" ]]; then
          last_out="$cur_out"
          printf '%s\n' "$cur_out"
        fi
      done
    fi
    ;;
esac
