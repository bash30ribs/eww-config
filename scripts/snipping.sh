#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

SCRIPTS="$HOME/.config/eww/scripts"
SHOT_DIR="$HOME/Pictures/Screenshots"
REC_DIR="$HOME/Videos/Recordings"
STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
MODE_FILE="$STATE_DIR/eww-snip-mode"
DELAY_FILE="$STATE_DIR/eww-snip-delay"
CURSOR_FILE="$STATE_DIR/eww-snip-cursor"
ANNOT_FILE="$STATE_DIR/eww-snip-annot"
REC_PID_FILE="$STATE_DIR/eww-snip-rec.pid"
REC_FILE_FILE="$STATE_DIR/eww-snip-rec.file"
REC_LOG="/tmp/eww-wf-recorder.log"

mkdir -p "$SHOT_DIR" "$REC_DIR"

get_val() {
  local f="$1" def="$2"
  [[ -r "$f" ]] && tr -d '[:space:]' < "$f" || echo "$def"
}

suspend_shader() {
  local sh
  sh=$(hyprctl getoption decoration:screen_shader 2>/dev/null | awk -F'str: ' 'NF>1{print $2; exit}' || echo "")
  if [[ -n "$sh" && "$sh" != "[[EMPTY]]" && "$sh" != *"[EMPTY]"* ]]; then
    hyprctl eval 'hl.config({ decoration = { screen_shader = "" } })' >/dev/null 2>&1 || true
    printf '%s' "$sh"
  fi
}

restore_shader() {
  local sh="${1:-}"
  if [[ -n "$sh" && -r "$sh" ]]; then
    hyprctl eval "hl.config({ decoration = { screen_shader = \"$sh\" } })" >/dev/null 2>&1 || true
  fi
}

is_recording() {
  if [[ -r "$REC_PID_FILE" ]]; then
    local pid comm
    pid=$(tr -d '[:space:]' < "$REC_PID_FILE" 2>/dev/null || echo "")
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
      comm=$(cat "/proc/$pid/comm" 2>/dev/null || echo "")
      if [[ "$comm" == "wf-recorder" ]]; then
        return 0
      fi
    fi
    rm -f "$REC_PID_FILE" "$REC_FILE_FILE"
  fi
  # Catch any orphaned/untracked wf-recorder process so it can never run silently
  if pgrep -x wf-recorder >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

push_state() {
  local rec="false"
  is_recording && rec="true"
  eww_cmd update \
    snip_mode="$(get_val "$MODE_FILE" rect)" \
    snip_delay="$(get_val "$DELAY_FILE" 0)" \
    snip_cursor="$(get_val "$CURSOR_FILE" false)" \
    snip_annot="$(get_val "$ANNOT_FILE" false)" \
    snip_recording="$rec"
}

stop_recording() {
  local pid="" rec_file=""
  if [[ -r "$REC_PID_FILE" ]]; then
    pid=$(tr -d '[:space:]' < "$REC_PID_FILE" 2>/dev/null || echo "")
  fi
  if [[ -r "$REC_FILE_FILE" ]]; then
    rec_file=$(cat "$REC_FILE_FILE" 2>/dev/null || echo "")
  fi
  if ! is_recording && [[ -z "$pid" ]]; then
    push_state
    return 0
  fi
  # SIGINT lets wf-recorder finalize the container cleanly (sweeps both tracked PID and any orphan)
  if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
    kill -INT "$pid" 2>/dev/null || true
  fi
  pkill -INT -x wf-recorder 2>/dev/null || true
  for _ in $(seq 1 35); do
    pgrep -x wf-recorder >/dev/null 2>&1 || break
    sleep 0.1
  done
  if pgrep -x wf-recorder >/dev/null 2>&1; then
    pkill -TERM -x wf-recorder 2>/dev/null || true
    sleep 0.3
  fi
  rm -f "$REC_PID_FILE" "$REC_FILE_FILE"
  push_state
  if [[ -n "$rec_file" && -s "$rec_file" ]]; then
    local final_file="$rec_file"
    if [[ "$rec_file" == *.mkv ]]; then
      local mp4_file="${rec_file%.mkv}.mp4"
      if command -v ffmpeg >/dev/null 2>&1; then
        # Fast lossless remux to MP4 with moov atom at front (+faststart)
        if ffmpeg -y -loglevel error -i "$rec_file" -c:v copy -c:a copy -movflags +faststart "$mp4_file" >/dev/null 2>&1 && [[ -s "$mp4_file" ]]; then
          rm -f "$rec_file"
          final_file="$mp4_file"
        elif ffmpeg -y -loglevel error -i "$rec_file" \
            -vf "scale=trunc(iw/2)*2:trunc(ih/2)*2" \
            -c:v libx264 -profile:v high -level 4.1 -pix_fmt yuv420p -crf 20 -preset fast \
            -c:a aac -b:a 128k -movflags +faststart "$mp4_file" >/dev/null 2>&1 && [[ -s "$mp4_file" ]]; then
          rm -f "$rec_file"
          final_file="$mp4_file"
        fi
      fi
    fi
    notify-send -a "Screen Recording" "Recording Saved" "$(basename "$final_file") · ~/Videos/Recordings" >/dev/null 2>&1 || true
  else
    notify-send -a "Screen Recording" "Recording Stopped" >/dev/null 2>&1 || true
  fi
}

cmd="${1:-state}"
case "$cmd" in
  state)
    push_state
    ;;
  mode)
    m="${2:-rect}"
    case "$m" in rect|window|full) ;; *) m="rect" ;; esac
    echo "$m" > "$MODE_FILE"
    push_state
    ;;
  delay)
    d="${2:-0}"
    case "$d" in 0|3|5) ;; *) d=0 ;; esac
    echo "$d" > "$DELAY_FILE"
    push_state
    ;;
  toggle-cursor)
    cur=$(get_val "$CURSOR_FILE" false)
    [[ "$cur" == "true" ]] && echo false > "$CURSOR_FILE" || echo true > "$CURSOR_FILE"
    push_state
    ;;
  toggle-annot)
    cur=$(get_val "$ANNOT_FILE" false)
    [[ "$cur" == "true" ]] && echo false > "$ANNOT_FILE" || echo true > "$ANNOT_FILE"
    push_state
    ;;
  instant-full)
    # Direct instant capture: NEVER closes popups/notifications and NEVER triggers notify-send
    # BEFORE grim so active notch notifications & menus are captured cleanly pixel-for-pixel.
    ts=$(date +%Y%m%d-%H%M%S)
    out="$SHOT_DIR/screenshot-${ts}.png"
    saved_sh=$(suspend_shader)
    grim "$out"
    restore_shader "$saved_sh"
    if [[ -s "$out" ]]; then
      wl-copy --type image/png < "$out" >/dev/null 2>&1 || true
      ( "$SCRIPTS/clipboard.sh" sync >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 &
      notify-send -a "Screenshot" -r 992 "Screenshot Saved" "$(basename "$out")" >/dev/null 2>&1 || true
    fi
    ;;
  instant-region)
    ts=$(date +%Y%m%d-%H%M%S)
    out="$SHOT_DIR/screenshot-${ts}.png"
    geom=$(slurp 2>/dev/null || true)
    [[ -z "$geom" ]] && exit 0
    saved_sh=$(suspend_shader)
    grim -g "$geom" "$out"
    restore_shader "$saved_sh"
    if [[ -s "$out" ]]; then
      wl-copy --type image/png < "$out" >/dev/null 2>&1 || true
      ( "$SCRIPTS/clipboard.sh" sync >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 &
      notify-send -a "Screenshot" -r 992 "Region Copied" "$(basename "$out")" >/dev/null 2>&1 || true
    fi
    ;;
  pick-color)
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    if ! command -v hyprpicker >/dev/null 2>&1; then
      "$SCRIPTS/osd.sh" show "󰀨" "hyprpicker missing" -1 >/dev/null 2>&1 &
      exit 1
    fi
    saved_sh=$(suspend_shader)
    hex=$(hyprpicker -a -n 2>/dev/null || true)
    restore_shader "$saved_sh"
    hex=$(tr -d '[:space:]' <<< "$hex")
    if [[ -n "$hex" ]]; then
      ( "$SCRIPTS/clipboard.sh" sync >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 &
      "$SCRIPTS/osd.sh" show "󰌁" "$hex" -1 >/dev/null 2>&1 &
    fi
    ;;
  stop-record)
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    stop_recording
    ;;
  record)
    if is_recording; then
      "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
      stop_recording
      exit 0
    fi
    if ! command -v wf-recorder >/dev/null 2>&1; then
      "$SCRIPTS/osd.sh" show "󰀨" "wf-recorder missing" -1 >/dev/null 2>&1 &
      exit 1
    fi
    mode="${2:-$(get_val "$MODE_FILE" rect)}"
    delay=$(get_val "$DELAY_FILE" 0)
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true

    (
      if [[ "$delay" -gt 0 ]]; then
        for s in $(seq "$delay" -1 1); do
          "$SCRIPTS/osd.sh" show "󰑊" "Record in ${s}s" -1 >/dev/null 2>&1 || true
          sleep 1
        done
      else
        sleep 0.22
      fi

      ts=$(date +%Y%m%d-%H%M%S)
      # Record crash-safely to MKV in universal H.264/yuv420p/level 4.1/even dims,
      # then losslessly remux to faststart MP4 on clean SIGINT stop.
      out="$REC_DIR/recording-${ts}.mkv"
      rec_args=(
        -y
        -r 60
        -c libx264
        -x yuv420p
        -p profile=high
        -p level=4.1
        -p crf=20
        -p preset=veryfast
        -p color_range=tv
        -F "scale=trunc(iw/2)*2:trunc(ih/2)*2:out_color_matrix=bt709:out_range=tv,format=yuv420p"
        -f "$out"
      )

      geom=""
      case "$mode" in
        rect)
          geom=$(slurp 2>/dev/null || true)
          [[ -z "$geom" ]] && exit 0
          rec_args+=(-g "$geom")
          ;;
        window)
          rects=$(hyprctl clients -j 2>/dev/null | jq -r '.[] | "\(.at[0]),\(.at[1]) \(.size[0])x\(.size[1])"' 2>/dev/null || true)
          geom=$(slurp <<< "$rects" 2>/dev/null || true)
          [[ -z "$geom" ]] && exit 0
          rec_args+=(-g "$geom")
          ;;
        full)
          ;;
      esac

      wf-recorder "${rec_args[@]}" >"$REC_LOG" 2>&1 </dev/null &
      wpid=$!
      sleep 0.25
      if ! kill -0 "$wpid" 2>/dev/null; then
        "$SCRIPTS/osd.sh" show "󰀨" "Recording failed" -1 >/dev/null 2>&1 &
        exit 1
      fi
      echo "$wpid" > "$REC_PID_FILE"
      echo "$out" > "$REC_FILE_FILE"
      push_state
      "$SCRIPTS/osd.sh" show "󰑊" "Recording..." -1 >/dev/null 2>&1 &

      # Keep state clean if wf-recorder exits externally
      while kill -0 "$wpid" 2>/dev/null; do
        sleep 0.5
      done
      if [[ -r "$REC_PID_FILE" && "$(tr -d '[:space:]' < "$REC_PID_FILE" 2>/dev/null || echo "")" == "$wpid" ]]; then
        rm -f "$REC_PID_FILE" "$REC_FILE_FILE"
        push_state
      fi
    ) </dev/null >/dev/null 2>&1 &
    ;;
  capture)
    mode="${2:-$(get_val "$MODE_FILE" rect)}"
    delay=$(get_val "$DELAY_FILE" 0)
    cursor=$(get_val "$CURSOR_FILE" false)
    annot=$(get_val "$ANNOT_FILE" false)
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true

    (
      if [[ "$delay" -gt 0 ]]; then
        for s in $(seq "$delay" -1 1); do
          "$SCRIPTS/osd.sh" show "󰄀" "Snip in ${s}s" -1 >/dev/null 2>&1 || true
          sleep 1
        done
      else
        sleep 0.22
      fi

      ts=$(date +%Y%m%d-%H%M%S)
      out="$SHOT_DIR/screenshot-${ts}.png"
      args=()
      [[ "$cursor" == "true" ]] && args+=(-c)

      geom=""
      case "$mode" in
        rect)
          geom=$(slurp 2>/dev/null || true)
          [[ -z "$geom" ]] && exit 0
          saved_sh=$(suspend_shader)
          grim "${args[@]}" -g "$geom" "$out"
          restore_shader "$saved_sh"
          ;;
        window)
          rects=$(hyprctl clients -j 2>/dev/null | jq -r '.[] | "\(.at[0]),\(.at[1]) \(.size[0])x\(.size[1])"' 2>/dev/null || true)
          geom=$(slurp <<< "$rects" 2>/dev/null || true)
          [[ -z "$geom" ]] && exit 0
          saved_sh=$(suspend_shader)
          grim "${args[@]}" -g "$geom" "$out"
          restore_shader "$saved_sh"
          ;;
        full)
          saved_sh=$(suspend_shader)
          grim "${args[@]}" "$out"
          restore_shader "$saved_sh"
          ;;
      esac

      if [[ -f "$out" ]]; then
        wl-copy < "$out" >/dev/null 2>&1 || true
        "$SCRIPTS/clipboard.sh" sync >/dev/null 2>&1 || true
        if [[ "$annot" == "true" ]] && command -v swappy >/dev/null 2>&1; then
          setsid -f swappy -f "$out" >/dev/null 2>&1 </dev/null
        else
          notify-send -a "Screenshot" "Screenshot Saved" "$(basename "$out") · copied to clipboard" >/dev/null 2>&1 || true
        fi
      fi
    ) </dev/null >/dev/null 2>&1 &
    ;;
esac
