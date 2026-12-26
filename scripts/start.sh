#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
CFG="$HOME/.config/eww"
LOCK="${XDG_RUNTIME_DIR:-/tmp}/eww-start.lock"

exec 9>"$LOCK"
flock -n 9 || exit 0

if ! eww --config "$CFG" --no-daemonize ping >/dev/null 2>&1; then
  # Ensure no competing notification daemons steal org.freedesktop.Notifications from notifyd.py
  pkill -x swaync dunst mako >/dev/null 2>&1 || true
  # Clear any stale lock/token files or stuck launcher submap from a prior crash
  rm -f "${XDG_RUNTIME_DIR:-/tmp}"/eww-popup*.lock "${XDG_RUNTIME_DIR:-/tmp}"/eww-osd*.lock \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-popup-token "${XDG_RUNTIME_DIR:-/tmp}"/eww-retract-token \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-fold-token "${XDG_RUNTIME_DIR:-/tmp}"/eww-popup-hovered \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-osd-token "${XDG_RUNTIME_DIR:-/tmp}"/eww-hover-token \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-cc-open "${XDG_RUNTIME_DIR:-/tmp}"/eww-media-open \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-launcher-open "${XDG_RUNTIME_DIR:-/tmp}"/eww-launcher-ready \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-launcher-anim-token "${XDG_RUNTIME_DIR:-/tmp}"/eww-launcher-anim-pid \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-launcher-state
  cur_sm=$(hyprctl submap 2>/dev/null || echo "")
  if [[ "$cur_sm" == "eww-launcher" || "$cur_sm" == "eww-powermenu" ]]; then
    hyprctl dispatch 'hl.dsp.submap("reset")' >/dev/null 2>&1 || true
  fi
  pkill -x eww 2>/dev/null || true
  sleep 0.2
  ( exec 9>&-; setsid -f eww --config "$CFG" daemon >/tmp/eww-daemon.log 2>&1 </dev/null )
  ready=0
  for _ in $(seq 1 50); do
    if eww --config "$CFG" --no-daemonize ping >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 0.1
  done
  [[ "$ready" -eq 1 ]] || exit 1
  sleep 0.2
fi

if ! eww --config "$CFG" --no-daemonize active-windows 2>/dev/null | grep -q "^top_bar:"; then
  eww --config "$CFG" --no-daemonize open top_bar >/dev/null 2>&1 || true
fi

if [[ -r "$CFG/bar-style" ]]; then
  bs=$(tr -d '[:space:]' < "$CFG/bar-style")
  case "$bs" in
    notch|island|compact) eww --config "$CFG" --no-daemonize update bar_style="$bs" >/dev/null 2>&1 || true ;;
  esac
fi

if [[ -r "$CFG/theme-preset" ]]; then
  tp=$(tr -d '[:space:]' < "$CFG/theme-preset")
  case "$tp" in
    obsidian|slate|frost|wall) "$CFG/scripts/theme.sh" set "$tp" >/dev/null 2>&1 || true ;;
  esac
fi

( exec 9>&-; "$CFG/scripts/clipboard.sh" sync >/dev/null 2>&1 & )
( exec 9>&-; "$CFG/scripts/launcher.py" warm >/dev/null 2>&1 & )
( exec 9>&-; "$CFG/scripts/snipping.sh" state >/dev/null 2>&1 & )
