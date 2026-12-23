#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
OSD_TOKEN="$STATE_DIR/eww-osd-token"
OSD_LOCK="$STATE_DIR/eww-osd.lock"
SCRIPTS="$HOME/.config/eww/scripts"

with_lock() {
  exec 7>"$OSD_LOCK"
  flock -w 1 7 || exit 0
}

show_osd() {
  local icon="$1" label="$2" pct="${3:--1}"
  local tok="$$:$(date +%s%N)"
  local need_open=0
  with_lock
  [[ ! -e "$OSD_TOKEN" ]] && need_open=1
  echo "$tok" > "$OSD_TOKEN"
  eww update osd_icon="$icon" osd_label="$label" osd_pct="$pct" >/dev/null 2>&1 || true
  if (( need_open == 1 )); then
    local active
    active=$(eww active-windows 2>/dev/null || true)
    if ! grep -q "^osd_win:" <<< "$active"; then
      eww open osd_win >/dev/null 2>&1 || true
    fi
  fi
  (
    exec 7>&-
    sleep 1.4
    with_lock
    if [[ -r "$OSD_TOKEN" && "$(< "$OSD_TOKEN")" == "$tok" ]]; then
      rm -f "$OSD_TOKEN"
      eww close osd_win >/dev/null 2>&1 || true
    fi
  ) </dev/null >/dev/null 2>&1 &
}

domain="${1:-show}"
case "$domain" in
  volume)
    act="${2:-raise}"
    step="${3:-5}"
    case "$act" in
      raise) wpctl --no-osd set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ "${step}%+" >/dev/null 2>&1 || true ;;
      lower) wpctl --no-osd set-volume @DEFAULT_AUDIO_SINK@ "${step}%-" >/dev/null 2>&1 || true ;;
      mute)  wpctl --no-osd set-mute @DEFAULT_AUDIO_SINK@ toggle >/dev/null 2>&1 || true ;;
    esac
    raw=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null || echo "Volume: 0.00")
    vol=$(awk '{ printf "%d", ($2 * 100 + 0.5) }' <<< "$raw")
    muted=false
    [[ "$raw" == *"[MUTED]"* ]] && muted=true
    if [[ "$muted" == "true" || "$vol" -le 0 ]]; then
      icon="󰝟"
    elif [[ "$vol" -lt 35 ]]; then
      icon="󰕿"
    elif [[ "$vol" -lt 70 ]]; then
      icon="󰖀"
    else
      icon="󰕾"
    fi
    if [[ "$muted" == "true" ]]; then
      show_osd "$icon" "Muted" 0
    else
      show_osd "$icon" "${vol}%" "$vol"
    fi
    ;;
  brightness)
    act="${2:-raise}"
    step="${3:-5}"
    case "$act" in
      raise) brightnessctl -c backlight set "${step}%+" >/dev/null 2>&1 || true ;;
      lower) brightnessctl -c backlight set "${step}%-" >/dev/null 2>&1 || true ;;
    esac
    pct=100
    for dev in /sys/class/backlight/*; do
      if [[ -r "$dev/brightness" && -r "$dev/max_brightness" ]]; then
        cur=$(< "$dev/brightness")
        max=$(< "$dev/max_brightness")
        (( max > 0 )) && pct=$(( cur * 100 / max ))
        break
      fi
    done
    show_osd "󰃠" "${pct}%" "$pct"
    ;;
  show)
    show_osd "${2:-󰋼}" "${3:-}" "${4:--1}"
    ;;
esac
