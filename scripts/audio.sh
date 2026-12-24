#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

get_state() {
  local raw vol_pct muted mic_raw mic_vol mic_muted icon sinks
  raw=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null || echo "Volume: 0.00")
  vol_pct=$(echo "$raw" | awk '{ printf "%d", ($2 * 100 + 0.5) }')
  muted=false
  [[ "$raw" == *"[MUTED]"* ]] && muted=true

  mic_raw=$(wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>/dev/null || echo "Volume: 0.00")
  mic_vol=$(echo "$mic_raw" | awk '{ printf "%d", ($2 * 100 + 0.5) }')
  mic_muted=false
  [[ "$mic_raw" == *"[MUTED]"* ]] && mic_muted=true

  if [[ "$muted" == "true" || "$vol_pct" -le 0 ]]; then
    icon="󰝟"
  elif [[ "$vol_pct" -lt 35 ]]; then
    icon="󰕿"
  elif [[ "$vol_pct" -lt 70 ]]; then
    icon="󰖀"
  else
    icon="󰕾"
  fi

  sinks=$(wpctl status 2>/dev/null | python3 -c '
import json, re, sys
text = sys.stdin.read()
sinks = []
in_sinks = False
for line in text.splitlines():
    if "Sinks:" in line:
        in_sinks = True
        continue
    if in_sinks:
        if "Sources:" in line or "Filters:" in line or "Streams:" in line or line.strip() == "│" or not line.strip():
            if sinks and ("Sources:" in line or "Filters:" in line or "Streams:" in line or not line.strip()):
                break
            if "Sources:" in line:
                break
            continue
        m = re.search(r"(\*)?\s*(\d+)\.\s+(.*?)\s+\[vol:", line)
        if m:
            active = bool(m.group(1))
            sid = int(m.group(2))
            name = re.sub(r"^700 Series Chipset Family HD Audio\s+", "", m.group(3)).strip()
            name = re.sub(r"\s*\(Stereo\)$", "", name).strip()
            sinks.append({"id": sid, "name": name, "active": active})
print(json.dumps(sinks))
' 2>/dev/null || echo "[]")

  jq -cn \
    --argjson vol "$vol_pct" \
    --argjson muted "$muted" \
    --argjson mic_vol "$mic_vol" \
    --argjson mic_muted "$mic_muted" \
    --arg icon "$icon" \
    --argjson sinks "$sinks" \
    '{vol: $vol, muted: $muted, mic_vol: $mic_vol, mic_muted: $mic_muted, icon: $icon, sinks: $sinks}'
}

cmd="${1:-get}"
case "$cmd" in
  get) get_state ;;
  listen)
    last_out=$(get_state)
    printf '%s\n' "$last_out"
    if command -v pactl >/dev/null 2>&1; then
      exec 3< <(exec pactl subscribe 2>/dev/null)
      MON_PID=$!
      trap 'kill "$MON_PID" 2>/dev/null || true' EXIT TERM INT
      last_ms=0
      while read -r line <&3; do
        case "$line" in
          *"'change' on sink "*|*"'new' on sink "*|*"'remove' on sink "*|*"'change' on source "*|*"'change' on server "*)
            now_ms=$(date +%s%3N)
            if (( now_ms - last_ms >= 30 )); then
              last_ms="$now_ms"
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
    pct=$(awk -v v="$val" 'BEGIN { if (v < 0) v = 0; if (v > 100) v = 100; printf "%.2f", v / 100 }')
    wpctl --no-osd set-volume @DEFAULT_AUDIO_SOURCE@ "$pct" >/dev/null 2>&1 || true
    eww_cmd update audio="$(get_state)"
    ;;
  sink)
    wpctl set-default "${2}" >/dev/null 2>&1 || true
    eww_cmd update audio="$(get_state)"
    ;;
esac
