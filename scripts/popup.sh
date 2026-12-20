#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
HOVER_TOKEN="$STATE_DIR/eww-hover-token"
POPUP_TOKEN="$STATE_DIR/eww-popup-token"
BAR_HOVERED="$STATE_DIR/eww-bar-hovered"
POPUP_HOVERED="$STATE_DIR/eww-popup-hovered"
POPUP_LOCK="$STATE_DIR/eww-popup.lock"
CLIP_SCROLL_STATE="$STATE_DIR/eww-clip-scroll"
CLIP_STEP_TICKS="${CLIP_STEP_TICKS:-4}"
CLIP_RESET_MS="${CLIP_RESET_MS:-420}"
CLIP_COOLDOWN_MS="${CLIP_COOLDOWN_MS:-750}"
AUTO_CLOSE_SEC="${POPUP_AUTO_CLOSE_SEC:-2}"
ALL_POPUPS=(popup_calendar popup_cc popup_audio popup_brightness popup_battery popup_network popup_bluetooth popup_clipboard)

with_lock() {
  exec 8>"$POPUP_LOCK"
  flock -w 1 8 || exit 0
}

try_lock() {
  exec 8>"$POPUP_LOCK"
  flock -n 8 || exit 0
}

close_open_popups() {
  local skip="${1:-}"
  local active
  active=$(eww active-windows 2>/dev/null || true)
  local to_close=()
  for p in "${ALL_POPUPS[@]}"; do
    if [[ "$p" != "$skip" ]] && grep -q "^${p}:" <<< "$active"; then
      to_close+=("$p")
    fi
  done
  if ((${#to_close[@]} > 0)); then
    eww close "${to_close[@]}" >/dev/null 2>&1 || true
  fi
}

close_all_popups() {
  close_open_popups ""
  eww update active_popup="" >/dev/null 2>&1 || true
}

close_powermenu_if_open() {
  if eww active-windows 2>/dev/null | grep -q "^powermenu:"; then
    eww close powermenu >/dev/null 2>&1 || true
  fi
}

schedule_popup_close() {
  local tok="$$:$(date +%s%N)"
  echo "$tok" > "$POPUP_TOKEN"
  (
    exec 8>&-
    sleep "$AUTO_CLOSE_SEC"
    with_lock
    if [[ -r "$POPUP_TOKEN" && "$(< "$POPUP_TOKEN")" == "$tok" && ! -e "$POPUP_HOVERED" ]]; then
      rm -f "$POPUP_TOKEN"
      close_all_popups
      close_powermenu_if_open
      if [[ ! -e "$BAR_HOVERED" ]]; then
        eww update bar_expanded=false >/dev/null 2>&1 || true
      fi
    fi
  ) </dev/null >/dev/null 2>&1 &
}

refresh_popup() {
  local name="$1"
  case "$name" in
    calendar)   "$HOME/.config/eww/scripts/calendar.sh" today >/dev/null 2>&1 || true ;;
    cc)         eww update sysinfo="$("$HOME/.config/eww/scripts/sysinfo.sh" get)" >/dev/null 2>&1 || true ;;
    audio)      eww update audio="$("$HOME/.config/eww/scripts/audio.sh" get)" >/dev/null 2>&1 || true ;;
    brightness) eww update brightness="$("$HOME/.config/eww/scripts/brightness.sh" get)" >/dev/null 2>&1 || true ;;
    battery)    eww update battery="$("$HOME/.config/eww/scripts/battery.sh")" >/dev/null 2>&1 || true ;;
    network)    eww update network="$("$HOME/.config/eww/scripts/network.sh" get)" >/dev/null 2>&1 || true ;;
    bluetooth)  eww update bluetooth="$("$HOME/.config/eww/scripts/bluetooth.sh" get)" >/dev/null 2>&1 || true ;;
    clipboard)  "$HOME/.config/eww/scripts/clipboard.sh" sync >/dev/null 2>&1 || true ;;
  esac
}

cmd="${1:-close-all}"
case "$cmd" in
  hover-enter)
    echo 1 > "$BAR_HOVERED"
    echo "$$:$(date +%s%N)" > "$HOVER_TOKEN"
    eww update bar_expanded=true >/dev/null 2>&1 || true
    ;;
  hover-leave)
    rm -f "$BAR_HOVERED"
    tok="$$:$(date +%s%N)"
    echo "$tok" > "$HOVER_TOKEN"
    (
      sleep 0.42
      if [[ -r "$HOVER_TOKEN" && "$(< "$HOVER_TOKEN")" == "$tok" && ! -e "$POPUP_HOVERED" ]]; then
        ap=$(eww get active_popup 2>/dev/null || echo "")
        if [[ -z "$ap" ]]; then
          eww update bar_expanded=false >/dev/null 2>&1 || true
        fi
      fi
    ) </dev/null >/dev/null 2>&1 &
    ;;
  popup-enter)
    with_lock
    echo 1 > "$POPUP_HOVERED"
    rm -f "$POPUP_TOKEN" "$HOVER_TOKEN"
    ;;
  popup-leave)
    with_lock
    rm -f "$POPUP_HOVERED"
    schedule_popup_close
    ;;
  toggle)
    name="${2:-}"
    target="popup_${name}"
    with_lock
    active=$(eww active-windows 2>/dev/null || true)
    cur=$(eww get active_popup 2>/dev/null || echo "")
    if [[ "$cur" == "$name" ]] || grep -q "^${target}:" <<< "$active"; then
      rm -f "$POPUP_TOKEN" "$POPUP_HOVERED"
      close_all_popups
      exit 0
    fi
    rm -f "$POPUP_HOVERED"
    close_open_popups "$target"
    eww update bar_expanded=true active_popup="$name" >/dev/null 2>&1 || true
    eww open "$target" >/dev/null 2>&1 || true
    ( exec 8>&-; refresh_popup "$name" ) </dev/null >/dev/null 2>&1 &
    schedule_popup_close
    ;;
  clip-scroll)
    dir="${2:-up}"
    try_lock
    now_ms=$(date +%s%3N)
    prev_dir=""
    count=0
    last_ms=0
    cooldown_until=0
    if [[ -r "$CLIP_SCROLL_STATE" ]]; then
      read -r prev_dir count last_ms cooldown_until < "$CLIP_SCROLL_STATE" || true
    fi
    [[ "$count" =~ ^[0-9]+$ ]] || count=0
    [[ "$last_ms" =~ ^[0-9]+$ ]] || last_ms=0
    [[ "$cooldown_until" =~ ^[0-9]+$ ]] || cooldown_until=0

    # Ignore momentum ticks during cooldown after a stage switch
    if (( now_ms < cooldown_until )); then
      exit 0
    fi

    # Reset accumulator if direction changed or idle between strokes
    if [[ "$prev_dir" != "$dir" ]] || (( now_ms - last_ms > CLIP_RESET_MS )); then
      count=1
    else
      count=$(( count + 1 ))
    fi

    if (( count < CLIP_STEP_TICKS )); then
      printf '%s %s %s %s\n' "$dir" "$count" "$now_ms" "$cooldown_until" > "$CLIP_SCROLL_STATE"
      exit 0
    fi

    # Threshold reached: step exactly one stage and arm cooldown
    printf '%s %s %s %s\n' "$dir" 0 "$now_ms" $(( now_ms + CLIP_COOLDOWN_MS )) > "$CLIP_SCROLL_STATE"
    active=$(eww active-windows 2>/dev/null || true)
    is_open=0
    if grep -q "^popup_clipboard:" <<< "$active"; then
      is_open=1
    fi
    tab=$(eww get clip_tab 2>/dev/null || echo "image")
    if [[ "$dir" == "up" ]]; then
      # Two-finger pull down (natural_scroll=true): open -> Screenshots -> Text -> Files
      if (( is_open == 0 )); then
        rm -f "$POPUP_HOVERED"
        close_open_popups "popup_clipboard"
        eww update bar_expanded=true active_popup="clipboard" clip_tab="image" >/dev/null 2>&1 || true
        eww open popup_clipboard >/dev/null 2>&1 || true
        ( exec 8>&-; "$HOME/.config/eww/scripts/clipboard.sh" sync ) </dev/null >/dev/null 2>&1 &
        schedule_popup_close
      elif [[ "$tab" == "image" ]]; then
        eww update clip_tab="text" >/dev/null 2>&1 || true
        schedule_popup_close
      elif [[ "$tab" == "text" ]]; then
        eww update clip_tab="file" >/dev/null 2>&1 || true
        schedule_popup_close
      fi
    else
      # Two-finger push up (natural_scroll=true): Files -> Text -> Screenshots -> Close
      if (( is_open == 1 )); then
        if [[ "$tab" == "file" ]]; then
          eww update clip_tab="text" >/dev/null 2>&1 || true
          schedule_popup_close
        elif [[ "$tab" == "text" ]]; then
          eww update clip_tab="image" >/dev/null 2>&1 || true
          schedule_popup_close
        else
          rm -f "$POPUP_TOKEN" "$POPUP_HOVERED"
          close_all_popups
          if [[ ! -e "$BAR_HOVERED" ]]; then
            eww update bar_expanded=false >/dev/null 2>&1 || true
          fi
        fi
      fi
    fi
    ;;
  powermenu)
    tab="${2:-session}"
    with_lock
    if eww active-windows 2>/dev/null | grep -q "^powermenu:"; then
      rm -f "$POPUP_TOKEN" "$POPUP_HOVERED"
      eww close powermenu >/dev/null 2>&1 || true
    else
      rm -f "$POPUP_HOVERED"
      close_all_popups
      "$HOME/.config/eww/scripts/powermenu.sh" tab "$tab"
      eww open powermenu >/dev/null 2>&1 || true
      schedule_popup_close
    fi
    ;;
  toggle-bar)
    with_lock
    if eww active-windows 2>/dev/null | grep -q "^top_bar:"; then
      rm -f "$POPUP_TOKEN" "$POPUP_HOVERED" "$BAR_HOVERED"
      close_all_popups
      eww close top_bar >/dev/null 2>&1 || true
    else
      eww open top_bar >/dev/null 2>&1 || true
    fi
    ;;
  close-all)
    with_lock
    rm -f "$POPUP_TOKEN" "$POPUP_HOVERED"
    close_all_popups
    close_powermenu_if_open
    if [[ ! -e "$BAR_HOVERED" ]]; then
      eww update bar_expanded=false >/dev/null 2>&1 || true
    fi
    ;;
esac
