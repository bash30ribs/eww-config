#!/usr/bin/env bash
set -euo pipefail

BAT=""
for d in /sys/class/power_supply/BAT*; do
  [[ -d "$d" ]] && BAT="$d" && break
done

if [[ -z "$BAT" ]]; then
  echo '{"pct":100,"status":"Full","charging":false,"health":100,"cycles":0,"rate":"-","eta":"-","source":"AC"}'
  exit 0
fi

read_num() { [[ -r "$1" ]] && cat "$1" || echo 0; }

pct=$(read_num "$BAT/capacity")
status=$([[ -r "$BAT/status" ]] && cat "$BAT/status" || echo "Unknown")
ac_online=0
for a in /sys/class/power_supply/AC* /sys/class/power_supply/ADP*; do
  if [[ -r "$a/online" && "$(< "$a/online")" == "1" ]]; then
    ac_online=1
    break
  fi
done

charging=false
[[ "$status" == "Charging" || ( "$ac_online" -eq 1 && "$pct" -lt 100 ) ]] && charging=true

full=$(read_num "$BAT/charge_full")
design=$(read_num "$BAT/charge_full_design")
now=$(read_num "$BAT/charge_now")
curr=$(read_num "$BAT/current_now")
volt=$(read_num "$BAT/voltage_now")
cycles=$(read_num "$BAT/cycle_count")

health=100
if [[ "$design" -gt 0 ]]; then
  health=$(( full * 100 / design ))
fi

rate="-"
eta="Idle"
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

source_label="Battery"
[[ "$ac_online" -eq 1 ]] && source_label="AC Power"

jq -cn \
  --argjson pct "$pct" \
  --arg status "$status" \
  --argjson charging "$charging" \
  --argjson health "$health" \
  --argjson cycles "$cycles" \
  --arg rate "$rate" \
  --arg eta "$eta" \
  --arg source "$source_label" \
  '{
    pct: $pct,
    status: $status,
    charging: $charging,
    health: $health,
    cycles: $cycles,
    rate: $rate,
    eta: $eta,
    source: $source
  }'
