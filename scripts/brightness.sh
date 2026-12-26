#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

get_pct() {
  for dev in /sys/class/backlight/*; do
    if [[ -r "$dev/brightness" && -r "$dev/max_brightness" ]]; then
      local cur max
      cur=$(< "$dev/brightness")
      max=$(< "$dev/max_brightness")
      if [[ "$max" -gt 0 ]]; then
        echo $(( cur * 100 / max ))
        return
      fi
    fi
  done
  echo 100
}

get_state() {
  local pct mon_json
  pct=$(get_pct)
  mon_json=$(hyprctl monitors -j 2>/dev/null || echo "[]")
  jq -cn --argjson pct "$pct" --argjson mons "$mon_json" '
    ($mons[0] // {}) as $m
    | ($m.availableModes // [] | map(capture("@(?<hz>[0-9]+)\\.")?.hz | tonumber?) | unique | sort) as $rates
    | {
        pct: $pct,
        name: ($m.name // "Display"),
        mode: "\($m.width // 1920)×\($m.height // 1200)",
        hz: (($m.refreshRate // 60) | round),
        min_hz: ($rates[0] // 60),
        max_hz: ($rates[-1] // 60),
        has_high_hz: (($rates | length) > 1)
      }
  '
}

cmd="${1:-get}"
case "$cmd" in
  get) get_state ;;
  listen)
    get_state
    if command -v udevadm >/dev/null 2>&1; then
      exec 3< <(exec udevadm monitor --udev --subsystem-match=backlight 2>/dev/null)
      MON_PID=$!
      trap 'kill "$MON_PID" 2>/dev/null || true' EXIT TERM INT
      while read -r line <&3; do
        case "$line" in
          UDEV*backlight*)
            get_state
            ;;
        esac
      done
    else
      while true; do
        sleep 3
        get_state
      done
    fi
    ;;
  set)
    target="${2:-50}"
    (( target < 1 )) && target=1
    (( target > 100 )) && target=100
    brightnessctl -c backlight set "${target}%" >/dev/null 2>&1 || true
    eww_cmd update brightness="$(get_state)"
    ;;
  raise)
    step="${2:-5}"
    brightnessctl -c backlight set "${step}%+" >/dev/null 2>&1 || true
    eww_cmd update brightness="$(get_state)"
    ;;
  lower)
    step="${2:-5}"
    brightnessctl -c backlight set "${step}%-" >/dev/null 2>&1 || true
    eww_cmd update brightness="$(get_state)"
    ;;
  cycle)
    cur=$(get_pct)
    if (( cur < 35 )); then
      next=60
    elif (( cur < 85 )); then
      next=100
    else
      next=25
    fi
    brightnessctl -c backlight set "${next}%" >/dev/null 2>&1 || true
    eww_cmd update brightness="$(get_state)"
    ;;
  set-hz)
    next="${2:-60}"
    st=$(get_state)
    mon=$(echo "$st" | jq -r '.name')
    w=$(hyprctl monitors -j | jq -r '.[0].width // 1920')
    h=$(hyprctl monitors -j | jq -r '.[0].height // 1200')
    sc=$(hyprctl monitors -j | jq -r '.[0].scale // 1')
    hyprctl eval "hl.monitor({ output = \"$mon\", mode = \"${w}x${h}@${next}\", position = \"0x0\", scale = $sc })" >/dev/null 2>&1 || true
    "$HOME/.config/eww/scripts/osd.sh" show "󰍹" "${next} Hz" -1 >/dev/null 2>&1 &
    eww_cmd update brightness="$(get_state)"
    ;;
  toggle-hz)
    st=$(get_state)
    hz=$(echo "$st" | jq -r '.hz')
    min_hz=$(echo "$st" | jq -r '.min_hz')
    max_hz=$(echo "$st" | jq -r '.max_hz')
    mon=$(echo "$st" | jq -r '.name')
    if [[ "$max_hz" -gt "$min_hz" ]]; then
      next="$max_hz"
      (( hz >= max_hz - 2 )) && next="$min_hz"
      w=$(hyprctl monitors -j | jq -r '.[0].width // 1920')
      h=$(hyprctl monitors -j | jq -r '.[0].height // 1200')
      sc=$(hyprctl monitors -j | jq -r '.[0].scale // 1')
      hyprctl eval "hl.monitor({ output = \"$mon\", mode = \"${w}x${h}@${next}\", position = \"0x0\", scale = $sc })" >/dev/null 2>&1 || true
      "$HOME/.config/eww/scripts/osd.sh" show "󰍹" "${next} Hz" -1 >/dev/null 2>&1 &
    fi
    eww_cmd update brightness="$(get_state)"
    ;;
esac
