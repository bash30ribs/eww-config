#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

SCRIPTS="$HOME/.config/eww/scripts"
SHOT_DIR="$HOME/Pictures/Screenshots"
STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
MODE_FILE="$STATE_DIR/eww-snip-mode"
DELAY_FILE="$STATE_DIR/eww-snip-delay"
CURSOR_FILE="$STATE_DIR/eww-snip-cursor"
ANNOT_FILE="$STATE_DIR/eww-snip-annot"

mkdir -p "$SHOT_DIR"

get_val() {
  local f="$1" def="$2"
  [[ -r "$f" ]] && tr -d '[:space:]' < "$f" || echo "$def"
}

push_state() {
  eww_cmd update \
    snip_mode="$(get_val "$MODE_FILE" rect)" \
    snip_delay="$(get_val "$DELAY_FILE" 0)" \
    snip_cursor="$(get_val "$CURSOR_FILE" false)" \
    snip_annot="$(get_val "$ANNOT_FILE" false)"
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
          grim "${args[@]}" -g "$geom" "$out"
          ;;
        window)
          rects=$(hyprctl clients -j 2>/dev/null | jq -r '.[] | "\(.at[0]),\(.at[1]) \(.size[0])x\(.size[1])"' 2>/dev/null || true)
          geom=$(slurp <<< "$rects" 2>/dev/null || true)
          [[ -z "$geom" ]] && exit 0
          grim "${args[@]}" -g "$geom" "$out"
          ;;
        full)
          grim "${args[@]}" "$out"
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
