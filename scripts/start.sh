#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
CFG="$HOME/.config/eww"
LOCK="${XDG_RUNTIME_DIR:-/tmp}/eww-start.lock"

exec 9>"$LOCK"
flock -n 9 || exit 0

if ! eww --config "$CFG" ping >/dev/null 2>&1; then
  pkill -x eww 2>/dev/null || true
  sleep 0.2
  ( exec 9>&-; setsid -f eww --config "$CFG" daemon >/tmp/eww-daemon.log 2>&1 </dev/null )
  ready=0
  for _ in $(seq 1 50); do
    if eww --config "$CFG" ping >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 0.1
  done
  [[ "$ready" -eq 1 ]] || exit 1
  sleep 0.2
fi

if ! eww --config "$CFG" active-windows 2>/dev/null | grep -q "^top_bar:"; then
  eww --config "$CFG" --no-daemonize open top_bar >/dev/null 2>&1 || true
fi

if [[ -r "$CFG/bar-style" ]]; then
  bs=$(tr -d '[:space:]' < "$CFG/bar-style")
  case "$bs" in
    notch|island|compact) eww --config "$CFG" update bar_style="$bs" >/dev/null 2>&1 || true ;;
  esac
fi

if [[ -r "$CFG/theme-preset" ]]; then
  tp=$(tr -d '[:space:]' < "$CFG/theme-preset")
  case "$tp" in
    obsidian|slate|frost|wall) eww --config "$CFG" update bar_theme="$tp" >/dev/null 2>&1 || true ;;
  esac
fi

( exec 9>&-; "$CFG/scripts/clipboard.sh" sync >/dev/null 2>&1 & )
