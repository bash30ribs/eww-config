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
    ($mons | map(select(.focused))[0] // $mons[0] // {}) as $m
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

apply_hz() {
  local next="$1"
  local mon_info mon w h sc
  mon_info=$(hyprctl monitors -j 2>/dev/null | jq -r '(map(select(.focused))[0] // .[0] // {}) | "\(.name // "eDP-1") \(.width // 1920) \(.height // 1200) \(.scale // 1)"')
  read -r mon w h sc <<< "$mon_info"
  hyprctl eval "hl.monitor({ output = \"$mon\", mode = \"${w}x${h}@${next}\", position = \"0x0\", scale = $sc })" >/dev/null 2>&1 || true

  # Wait for Hyprland/DRM to commit the new mode before publishing state.
  local st cur_hz
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    st=$(get_state)
    cur_hz=$(jq -r '.hz' <<< "$st")
    if (( cur_hz >= next - 2 && cur_hz <= next + 2 )); then
      break
    fi
    sleep 0.08
  done
  "$HOME/.config/eww/scripts/osd.sh" show "󰍹" "${cur_hz} Hz" -1 >/dev/null 2>&1 &
  eww_cmd update brightness="$st"
}

cmd="${1:-get}"
case "$cmd" in
  get) get_state ;;
  listen)
    last_state=$(get_state)
    echo "$last_state"
    if command -v udevadm >/dev/null 2>&1; then
      exec 3< <(exec udevadm monitor --udev --subsystem-match=backlight 2>/dev/null)
      MON_PID=$!
      trap 'kill "$MON_PID" 2>/dev/null || true' EXIT TERM INT
      while true; do
        if read -t 2 -r line <&3; then
          case "$line" in
            UDEV*backlight*)
              new_state=$(get_state)
              if [[ "$new_state" != "$last_state" ]]; then
                last_state="$new_state"
                echo "$last_state"
              fi
              ;;
          esac
        else
          # Periodically catch external refresh rate/mode changes (e.g. hyprctl / nwg-displays).
          new_state=$(get_state)
          if [[ "$new_state" != "$last_state" ]]; then
            last_state="$new_state"
            echo "$last_state"
          fi
        fi
      done
    else
      while true; do
        sleep 2
        new_state=$(get_state)
        if [[ "$new_state" != "$last_state" ]]; then
          last_state="$new_state"
          echo "$last_state"
        fi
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
    apply_hz "$next"
    ;;
  toggle-hz)
    st=$(get_state)
    hz=$(jq -r '.hz' <<< "$st")
    min_hz=$(jq -r '.min_hz' <<< "$st")
    max_hz=$(jq -r '.max_hz' <<< "$st")
    if [[ "$max_hz" -gt "$min_hz" ]]; then
      next="$max_hz"
      (( hz >= max_hz - 2 )) && next="$min_hz"
      apply_hz "$next"
    else
      eww_cmd update brightness="$st"
    fi
    ;;
esac
