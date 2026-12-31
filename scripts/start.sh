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
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-launcher-state \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-pm-open \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-pm-launching \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-pm-anim-token \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-pm-anim-pid \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-pm-state \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-clip-anim-token \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-clip-anim-pid \
        "${XDG_RUNTIME_DIR:-/tmp}"/eww-clip-state
  cur_sm=$(hyprctl submap 2>/dev/null || echo "")
  if [[ "$cur_sm" == "eww-launcher" || "$cur_sm" == "eww-powermenu" ]]; then
    hyprctl dispatch 'hl.dsp.submap("reset")' >/dev/null 2>&1 || true
  fi
  pkill -x eww 2>/dev/null || true
  # Reap any orphaned Eww deflisten/daemon children left behind by a prior SIGKILL
  python3 - <<'PY' 2>/dev/null || true
import os, signal
me = os.getpid()
ppid_map = {}
parent_of = {}
procs = {}
for p in os.listdir("/proc"):
    if not p.isdigit(): continue
    pid = int(p)
    try:
        args = open(f"/proc/{pid}/cmdline", "rb").read().decode("utf-8", "ignore").split("\x00")
        args = [a for a in args if a]
        st = open(f"/proc/{pid}/status").read()
        pp = int(next(l.split()[1] for l in st.splitlines() if l.startswith("PPid:")))
        procs[pid] = args
        parent_of[pid] = pp
        ppid_map.setdefault(pp, []).append(pid)
    except Exception:
        pass
ancestors = set()
cur = me
while cur > 1 and cur not in ancestors:
    ancestors.add(cur)
    cur = parent_of.get(cur, 0)
targets = set()
def is_eww_listener(args):
    if not args or (len(args) >= 2 and args[1] == "-c"):
        return False
    a1 = args[1] if len(args) > 1 else args[0]
    if "/eww/scripts/" in a1 and (args[-1] in ("listen", "win-listen") or a1.endswith("notifyd.py")):
        return True
    rest = " ".join(args[1:])
    if "eww-sysinfo-listen.pid" in rest or "eww-media-pinned" in rest:
        return True
    return False
for pid, args in procs.items():
    if pid not in ancestors and is_eww_listener(args):
        targets.add(pid)
        for ch in ppid_map.get(pid, []):
            if ch not in ancestors:
                targets.add(ch)
for pid in targets:
    try: os.kill(pid, signal.SIGTERM)
    except Exception: pass
PY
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

chmod +x "$CFG/scripts/"*.py "$CFG/scripts/"*.sh 2>/dev/null || true

# Clean stale disconnected USB default source from WirePlumber once if still active
if wpctl status 2>/dev/null | grep -q "Audio/Source.*usb-Generic_AB13X"; then
  wpctl set-default "$(wpctl status 2>/dev/null | awk '/Sources:/{f=1;next} f&&/\*/{match($0,/([0-9]+)\./,a); print a[1]; exit}')" >/dev/null 2>&1 || true
fi

if ! pgrep -x hypridle >/dev/null 2>&1 && command -v hypridle >/dev/null 2>&1; then
  ( exec 9>&-; setsid -f hypridle >/tmp/hypridle.log 2>&1 </dev/null )
fi

if [[ -r "${XDG_RUNTIME_DIR:-/tmp}/eww-nightlight" && -r "$HOME/.config/hypr/shaders/nightlight.glsl" ]]; then
  hyprctl eval "hl.config({ decoration = { screen_shader = \"$HOME/.config/hypr/shaders/nightlight.glsl\" } })" >/dev/null 2>&1 || true
fi

( exec 9>&-; "$CFG/scripts/clipboard.sh" sync >/dev/null 2>&1 & )
( exec 9>&-; "$CFG/scripts/launcher.py" warm >/dev/null 2>&1 & )
( exec 9>&-; "$CFG/scripts/powermenu.sh" warm >/dev/null 2>&1 & )
( exec 9>&-; "$CFG/scripts/snipping.sh" state >/dev/null 2>&1 & )
