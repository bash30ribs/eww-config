#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
LOCK_STATE_FILE="$HOME/.local/state/eww/mic-lock.json"

eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

read_mic_lock() {
  python3 - "$LOCK_STATE_FILE" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
    print(("true" if d.get("locked") else "false"), int(d.get("target", 100)))
except Exception:
    print("false 100")
PY
}

write_mic_lock() {
  local locked="$1" target="$2"
  mkdir -p "$(dirname "$LOCK_STATE_FILE")"
  python3 - "$LOCK_STATE_FILE" "$locked" "$target" <<'PY'
import json, os, sys
p, l, t = sys.argv[1], sys.argv[2] == "true", max(0, min(100, int(float(sys.argv[3]))))
tmp = p + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump({"locked": l, "target": t}, f)
os.replace(tmp, p)
PY
}

get_state() {
  local raw vol_pct muted mic_raw mic_vol mic_muted icon mic_locked mic_target
  raw=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null || echo "Volume: 0.00")
  vol_pct=$(awk '{ v=int($2 * 100 + 0.5); if(v<0)v=0; if(v>100)v=100; printf "%d", v }' <<< "$raw")
  muted=false
  [[ "$raw" == *"[MUTED]"* ]] && muted=true

  mic_raw=$(wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>/dev/null || echo "Volume: 0.00")
  mic_vol=$(awk '{ v=int($2 * 100 + 0.5); if(v<0)v=0; if(v>100)v=100; printf "%d", v }' <<< "$mic_raw")
  mic_muted=false
  [[ "$mic_raw" == *"[MUTED]"* ]] && mic_muted=true

  read -r mic_locked mic_target < <(read_mic_lock)

  if [[ "$muted" == "true" || "$vol_pct" -le 0 ]]; then
    icon="󰝟"
  elif [[ "$vol_pct" -lt 35 ]]; then
    icon="󰕿"
  elif [[ "$vol_pct" -lt 70 ]]; then
    icon="󰖀"
  else
    icon="󰕾"
  fi

  local wp_status so_list
  wp_status=$(wpctl status 2>/dev/null || echo "")
  so_list=$(pactl list source-outputs 2>/dev/null || echo "")

  python3 - "$wp_status" "$so_list" "$vol_pct" "$muted" "$mic_vol" "$mic_muted" "$icon" "$mic_locked" "$mic_target" <<'PY'
import json, re, sys

wp_text, so_text, vol_s, muted_s, mvol_s, mmuted_s, icon, mlock_s, mtarget_s = sys.argv[1:10]

sinks = []
sources = []
section = None

def clean_dev(name):
    n = re.sub(r"^700 Series Chipset Family HD Audio\s+", "", name).strip()
    n = re.sub(r"\s*\(Stereo\)$", "", n).strip()
    n = re.sub(r"\s*Digital Microphone$", "Digital Mic", n)
    n = re.sub(r"\s*Stereo Microphone$", "Headset Mic", n)
    return n or name

for line in wp_text.splitlines():
    if line.strip() == "Audio":
        continue
    if line.strip() == "Video":
        break
    if re.search(r"[├└─\s]Sinks:", line):
        section = "sinks"
        continue
    if re.search(r"[├└─\s]Sources:", line):
        section = "sources"
        continue
    if re.search(r"[├└─\s](Filters|Streams|Devices|Settings):", line):
        section = None
        continue
    if section in ("sinks", "sources"):
        m = re.search(r"(\*)?\s*(\d+)\.\s+(.*?)\s+\[vol:", line)
        if m:
            active = bool(m.group(1))
            did = int(m.group(2))
            raw_name = m.group(3).strip()
            entry = {"id": did, "name": clean_dev(raw_name), "active": active}
            if section == "sinks":
                sinks.append(entry)
            else:
                sources.append(entry)

active_mic = next((s["name"] for s in sources if s["active"]), "Microphone")

apps = []
for block in re.split(r"(?=Source Output #\d+)", so_text):
    if not block.strip():
        continue
    if "Corked: yes" in block:
        continue
    m_app = re.search(r'application\.name\s*=\s*"([^"]+)"', block)
    if m_app:
        app = m_app.group(1).strip()
        app = re.sub(r"\s+input$", "", app, flags=re.I)
        if app and app not in apps:
            apps.append(app)

mic_in_use = len(apps) > 0
mic_app = ", ".join(apps[:2])

print(json.dumps({
    "vol": int(vol_s),
    "muted": (muted_s == "true"),
    "mic_vol": int(mvol_s),
    "mic_muted": (mmuted_s == "true"),
    "mic_name": active_mic,
    "mic_locked": (mlock_s == "true"),
    "mic_target": int(mtarget_s),
    "mic_in_use": mic_in_use,
    "mic_app": mic_app,
    "icon": icon,
    "sinks": sinks,
    "sources": sources,
}, ensure_ascii=False))
PY
}

enforce_mic_lock() {
  local locked target cur_raw cur_vol
  read -r locked target < <(read_mic_lock)
  [[ "$locked" == "true" ]] || return 0
  cur_raw=$(wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>/dev/null || echo "")
  [[ -n "$cur_raw" ]] || return 0
  cur_vol=$(awk '{ printf "%d", ($2 * 100 + 0.5) }' <<< "$cur_raw")
  if (( cur_vol != target )); then
    local pct
    pct=$(awk -v v="$target" 'BEGIN { if (v<0) v=0; if (v>100) v=100; printf "%.2f", v / 100 }')
    wpctl --no-osd set-volume @DEFAULT_AUDIO_SOURCE@ "$pct" >/dev/null 2>&1 || true
  fi
}

cmd="${1:-get}"
case "$cmd" in
  get) get_state ;;
  listen)
    enforce_mic_lock
    last_out=$(get_state)
    printf '%s\n' "$last_out"
    if command -v pactl >/dev/null 2>&1; then
      exec 3< <(exec pactl subscribe 2>/dev/null)
      MON_PID=$!
      trap 'kill "$MON_PID" 2>/dev/null || true' EXIT TERM INT
      last_ms=0
      while read -r line <&3; do
        case "$line" in
          *"'change' on sink "*|*"'new' on sink "*|*"'remove' on sink "*|*"'change' on source "*|*"'new' on source "*|*"'remove' on source "*|*"'new' on source-output "*|*"'remove' on source-output "*|*"'change' on server "*)
            now_ms=$(date +%s%3N)
            if (( now_ms - last_ms >= 35 )); then
              last_ms="$now_ms"
              if [[ "$line" == *"source"* ]]; then
                enforce_mic_lock
              fi
              cur_out=$(get_state)
              if [[ "$cur_out" != "$last_out" ]]; then
                last_out="$cur_out"
                printf '%s\n' "$cur_out"
              fi
            fi
            ;;
        esac
      done
    else
      while true; do
        sleep 2
        cur_out=$(get_state)
        if [[ "$cur_out" != "$last_out" ]]; then
          last_out="$cur_out"
          printf '%s\n' "$cur_out"
        fi
      done
    fi
    ;;
  set)
    val="${2:-50}"
    pct=$(awk -v v="$val" 'BEGIN { if (v < 0) v = 0; if (v > 100) v = 100; printf "%.2f", v / 100 }')
    wpctl --no-osd set-volume @DEFAULT_AUDIO_SINK@ "$pct" >/dev/null 2>&1 || true
    eww_cmd update audio="$(get_state)"
    ;;
  raise)
    step="${2:-5}"
    wpctl --no-osd set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ "${step}%+" >/dev/null 2>&1 || true
    eww_cmd update audio="$(get_state)"
    ;;
  lower)
    step="${2:-5}"
    wpctl --no-osd set-volume @DEFAULT_AUDIO_SINK@ "${step}%-" >/dev/null 2>&1 || true
    eww_cmd update audio="$(get_state)"
    ;;
  mute)
    wpctl --no-osd set-mute @DEFAULT_AUDIO_SINK@ toggle >/dev/null 2>&1 || true
    eww_cmd update audio="$(get_state)"
    ;;
  mic-mute)
    wpctl --no-osd set-mute @DEFAULT_AUDIO_SOURCE@ toggle >/dev/null 2>&1 || true
    eww_cmd update audio="$(get_state)"
    ;;
  set-mic)
    val="${2:-50}"
    read -r cur_locked _ < <(read_mic_lock)
    clamped=$(awk -v v="$val" 'BEGIN { if (v < 0) v = 0; if (v > 100) v = 100; printf "%d", v + 0.5 }')
    pct=$(awk -v v="$clamped" 'BEGIN { printf "%.2f", v / 100 }')
    if [[ "$cur_locked" == "true" ]]; then
      write_mic_lock "true" "$clamped"
    fi
    wpctl --no-osd set-volume @DEFAULT_AUDIO_SOURCE@ "$pct" >/dev/null 2>&1 || true
    eww_cmd update audio="$(get_state)"
    ;;
  mic-lock)
    read -r cur_locked cur_target < <(read_mic_lock)
    if [[ "$cur_locked" == "true" ]]; then
      write_mic_lock "false" "$cur_target"
      "$HOME/.config/eww/scripts/osd.sh" show "󰍬" "Mic Gain Unlocked" -1 >/dev/null 2>&1 &
    else
      raw=$(wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>/dev/null || echo "Volume: 1.00")
      cur=$(awk '{ v=int($2 * 100 + 0.5); if(v<10) v=100; if(v>100) v=100; printf "%d", v }' <<< "$raw")
      # If user locks while stuck around AGC ~65-79% default, restore a clean 100% or keep explicit value
      target="${2:-$cur}"
      write_mic_lock "true" "$target"
      pct=$(awk -v v="$target" 'BEGIN { printf "%.2f", v / 100 }')
      wpctl --no-osd set-volume @DEFAULT_AUDIO_SOURCE@ "$pct" >/dev/null 2>&1 || true
      "$HOME/.config/eww/scripts/osd.sh" show "󰌾" "Mic Locked ${target}%" -1 >/dev/null 2>&1 &
    fi
    eww_cmd update audio="$(get_state)"
    ;;
  sink)
    wpctl set-default "${2}" >/dev/null 2>&1 || true
    eww_cmd update audio="$(get_state)"
    ;;
  source)
    wpctl set-default "${2}" >/dev/null 2>&1 || true
    enforce_mic_lock
    eww_cmd update audio="$(get_state)"
    ;;
esac
