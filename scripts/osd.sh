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
  local active
  with_lock
  echo "$tok" > "$OSD_TOKEN"
  eww update osd_icon="$icon" osd_label="$label" osd_pct="$pct" >/dev/null 2>&1 || true
  active=$(eww active-windows 2>/dev/null || true)
  if ! grep -q "^osd_win:" <<< "$active"; then
    eww open osd_win >/dev/null 2>&1 || true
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
    case "$act" in
      raise) "$SCRIPTS/audio.sh" raise "${3:-5}" ;;
      lower) "$SCRIPTS/audio.sh" lower "${3:-5}" ;;
      mute)  "$SCRIPTS/audio.sh" mute ;;
    esac
    st=$("$SCRIPTS/audio.sh" get)
    vol=$(echo "$st" | jq -r '.vol')
    muted=$(echo "$st" | jq -r '.muted')
    icon=$(echo "$st" | jq -r '.icon')
    if [[ "$muted" == "true" ]]; then
      show_osd "$icon" "Muted" 0
    else
      show_osd "$icon" "${vol}%" "$vol"
    fi
    ;;
  brightness)
    act="${2:-raise}"
    case "$act" in
      raise) "$SCRIPTS/brightness.sh" raise "${3:-5}" ;;
      lower) "$SCRIPTS/brightness.sh" lower "${3:-5}" ;;
    esac
    st=$("$SCRIPTS/brightness.sh" get)
    pct=$(echo "$st" | jq -r '.pct')
    show_osd "󰃠" "${pct}%" "$pct"
    ;;
  show)
    show_osd "${2:-󰋼}" "${3:-}" "${4:--1}"
    ;;
esac
