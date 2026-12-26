#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
OSD_TOKEN="$STATE_DIR/eww-osd-token"
OSD_LATEST="$STATE_DIR/eww-osd-latest"
OSD_LOCK="$STATE_DIR/eww-osd.lock"

eww_cmd() {
  timeout 0.8 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

eww_query() {
  timeout 0.6 eww --config "$EWW_CFG" --no-daemonize "$@" 2>/dev/null || true
}

# Non-blocking latest-value-wins OSD updater with smooth slideup enter & retract exit:
# Hardware volume/brightness changes apply IMMEDIATELY with zero lock wait.
publish_osd() {
  local icon="$1" label="$2" pct="${3:--1}"
  local tmp="${OSD_LATEST}.$$"
  printf '%s\t%s\t%s\n' "$icon" "$label" "$pct" > "$tmp"
  mv -f "$tmp" "$OSD_LATEST"

  local tok="$$:$(date +%s%N)"
  echo "$tok" > "$OSD_TOKEN"

  exec 7>"$OSD_LOCK"
  if ! flock -n 7; then
    exit 0
  fi

  local last_line="" cur_line cur_icon cur_label cur_pct need_open active
  need_open=0
  active=$(eww_query active-windows)
  if ! grep -q "^osd_win:" <<< "$active"; then
    need_open=1
  fi

  while [[ -r "$OSD_LATEST" ]]; do
    cur_line=""
    IFS= read -r cur_line < "$OSD_LATEST" || true
    [[ -z "$cur_line" || "$cur_line" == "$last_line" ]] && break
    last_line="$cur_line"
    IFS=$'\t' read -r cur_icon cur_label cur_pct <<< "$cur_line"
    if (( need_open == 1 )); then
      eww_cmd update osd_revealed=false osd_icon="$cur_icon" osd_label="$cur_label" osd_pct="$cur_pct"
      eww_cmd open osd_win
      sleep 0.008
      eww_cmd update osd_revealed=true
      need_open=0
    else
      eww_cmd update osd_icon="$cur_icon" osd_label="$cur_label" osd_pct="$cur_pct" osd_revealed=true
    fi
  done

  local close_tok="$tok"
  if [[ -r "$OSD_TOKEN" ]]; then
    IFS= read -r close_tok < "$OSD_TOKEN" || close_tok="$tok"
  fi
  exec 7>&-
  setsid -f bash -c '
    sleep 1.25
    token_file="$1"; latest_file="$2"; lock_file="$3"; expected="$4"; cfg="$5"
    if [[ -r "$token_file" && "$(< "$token_file")" == "$expected" ]]; then
      exec 7>"$lock_file"
      if flock -n 7; then
        if [[ -r "$token_file" && "$(< "$token_file")" == "$expected" ]]; then
          timeout 0.8 eww --config "$cfg" --no-daemonize update osd_revealed=false >/dev/null 2>&1 || true
          sleep 0.125
          if [[ -r "$token_file" && "$(< "$token_file")" == "$expected" ]]; then
            rm -f "$token_file" "$latest_file"
            timeout 0.8 eww --config "$cfg" --no-daemonize close osd_win >/dev/null 2>&1 || true
          fi
        fi
      fi
    fi
  ' _ "$OSD_TOKEN" "$OSD_LATEST" "$OSD_LOCK" "$close_tok" "$EWW_CFG" </dev/null >/dev/null 2>&1 || true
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
      publish_osd "$icon" "Muted" 0
    else
      publish_osd "$icon" "${vol}%" "$vol"
    fi
    ;;
  mic-mute|mic)
    act="${2:-mute}"
    if [[ "$domain" == "mic-mute" || "$act" == "mute" ]]; then
      wpctl --no-osd set-mute @DEFAULT_AUDIO_SOURCE@ toggle >/dev/null 2>&1 || true
    elif [[ "$act" == "raise" ]]; then
      wpctl --no-osd set-volume -l 1.0 @DEFAULT_AUDIO_SOURCE@ "${3:-5}%+" >/dev/null 2>&1 || true
    elif [[ "$act" == "lower" ]]; then
      wpctl --no-osd set-volume @DEFAULT_AUDIO_SOURCE@ "${3:-5}%-" >/dev/null 2>&1 || true
    fi
    raw=$(wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>/dev/null || echo "Volume: 0.00")
    mvol=$(awk '{ printf "%d", ($2 * 100 + 0.5) }' <<< "$raw")
    mmuted=false
    [[ "$raw" == *"[MUTED]"* ]] && mmuted=true
    if [[ "$mmuted" == "true" ]]; then
      publish_osd "󰍭" "Mic Muted" 0
    else
      publish_osd "󰍬" "Mic ${mvol}%" "$mvol"
    fi
    ;;
  brightness)
    act="${2:-raise}"
    step="${3:-5}"
    case "$act" in
      raise) brightnessctl -c backlight set "${step}%+" >/dev/null 2>&1 || true ;;
      lower) brightnessctl -c backlight set "${step}%-" >/dev/null 2>&1 || true ;;
      cycle) "$HOME/.config/eww/scripts/brightness.sh" cycle >/dev/null 2>&1 || true ;;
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
    publish_osd "󰃠" "${pct}%" "$pct"
    ;;
  show)
    icon="${2:-󰋼}"
    label="${3:-}"
    pct="${4:--1}"
    if [[ "$pct" =~ ^-?[0-9]+$ ]] && (( pct >= 0 )); then
      publish_osd "$icon" "$label" "$pct"
    elif [[ -n "$label" ]] && command -v notify-send >/dev/null 2>&1; then
      # Non-meter status badges route straight into the top notch bar (notifyd.py)
      notify-send -a "System" -r 991 "$label" >/dev/null 2>&1 || true
    else
      publish_osd "$icon" "$label" "$pct"
    fi
    ;;
esac
