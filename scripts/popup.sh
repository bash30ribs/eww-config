#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
HOVER_TOKEN="$STATE_DIR/eww-hover-token"
POPUP_TOKEN="$STATE_DIR/eww-popup-token"
RETRACT_TOKEN="$STATE_DIR/eww-retract-token"
FOLD_TOKEN="$STATE_DIR/eww-fold-token"
BAR_HOVERED="$STATE_DIR/eww-bar-hovered"
POPUP_HOVERED="$STATE_DIR/eww-popup-hovered"
POPUP_LOCK="$STATE_DIR/eww-popup.lock"
CLIP_SCROLL_STATE="$STATE_DIR/eww-clip-scroll"
CLIP_DATA_CACHE="$STATE_DIR/eww-clip-data.json"
CLIP_ANIM_TOKEN="$STATE_DIR/eww-clip-anim-token"
CLIP_ANIM_PID="$STATE_DIR/eww-clip-anim-pid"
CLIP_STATE_FILE="$STATE_DIR/eww-clip-state"
CLIP_LEAVE_CLOSE_SEC="${CLIP_LEAVE_CLOSE_SEC:-3.0}"
CC_OPEN_FLAG="$STATE_DIR/eww-cc-open"
MEDIA_OPEN_FLAG="$STATE_DIR/eww-media-open"
LAUNCHER_OPEN_FLAG="$STATE_DIR/eww-launcher-open"
LAUNCHER_READY_FILE="$STATE_DIR/eww-launcher-ready"
LAUNCHER_ANIM_TOKEN="$STATE_DIR/eww-launcher-anim-token"
LAUNCHER_ANIM_PID="$STATE_DIR/eww-launcher-anim-pid"
LAUNCHER_STATE_FILE="$STATE_DIR/eww-launcher-state"
PM_OPEN_FLAG="$STATE_DIR/eww-pm-open"
PM_ANIM_TOKEN="$STATE_DIR/eww-pm-anim-token"
PM_ANIM_PID="$STATE_DIR/eww-pm-anim-pid"
PM_STATE_FILE="$STATE_DIR/eww-pm-state"
PM_LAUNCHING_FLAG="$STATE_DIR/eww-pm-launching"
MEDIA_HOVER_TOKEN="$STATE_DIR/eww-media-hover-token"
MEDIA_OPEN_BY_HOVER="$STATE_DIR/eww-media-hover-opened"
MEDIA_DISMISS_AT="$STATE_DIR/eww-media-dismiss-at"
MEDIA_HOVER_OPEN_SEC=0.22
MEDIA_HOVER_CLOSE_SEC=0.45
MEDIA_DISMISS_COOLDOWN_MS=500
CLIP_STEP_TICKS="${CLIP_STEP_TICKS:-4}"
CLIP_RESET_MS="${CLIP_RESET_MS:-420}"
CLIP_COOLDOWN_MS="${CLIP_COOLDOWN_MS:-750}"
AUTO_CLOSE_SEC="${POPUP_AUTO_CLOSE_SEC:-2}"
ALL_POPUPS=(popup_calendar popup_cc popup_audio popup_brightness popup_battery popup_network popup_bluetooth popup_clipboard clip_drop_anim popup_media popup_launcher popup_snip popup_notifs popup_keybinds)

with_lock() {
  exec 8>"$POPUP_LOCK"
  flock -w 0.5 8 || exit 0
}

try_lock() {
  exec 8>"$POPUP_LOCK"
  flock -n 8 || exit 0
}

force_lock() {
  exec 8>"$POPUP_LOCK"
  flock -w 0.3 8 || true
}

close_lock_fd() {
  exec 8>&- 2>/dev/null || true
}

eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

eww_query() {
  timeout 1.0 eww --config "$EWW_CFG" --no-daemonize "$@" 2>/dev/null || true
}

clear_open_flags() {
  rm -f "$CC_OPEN_FLAG" "$MEDIA_OPEN_FLAG"
}

set_open_flag() {
  clear_open_flags
  case "$1" in
    cc)    echo 1 > "$CC_OPEN_FLAG" ;;
    media) echo 1 > "$MEDIA_OPEN_FLAG" ;;
  esac
}

close_from_snapshot() {
  local active="$1" skip="${2:-}" include_backdrop="${3:-0}" include_pm="${4:-0}"
  local to_close=()
  for p in "${ALL_POPUPS[@]}"; do
    if [[ "$p" != "$skip" ]] && grep -q "^${p}:" <<< "$active"; then
      to_close+=("$p")
    fi
  done
  if (( include_pm == 1 )) && grep -q "^powermenu:" <<< "$active"; then
    to_close+=(powermenu)
  fi
  if (( include_backdrop == 1 )) && grep -q "^popup_backdrop:" <<< "$active"; then
    to_close+=(popup_backdrop)
  fi
  if ((${#to_close[@]} > 0)); then
    eww_cmd close "${to_close[@]}"
  fi
}

run_fold_cascade() {
  local name="$1"
  local tok="$$:$(date +%s%N)"
  echo "$tok" > "$FOLD_TOKEN"
  (
    exec 8>&-
    _alive() { [[ -r "$FOLD_TOKEN" && "$(< "$FOLD_TOKEN")" == "$tok" ]]; }
    # Paint frame 0 collapsed beneath the clicked bar pill, then stagger fold 1->4
    # briskly so the rolling carpet unfolds top-to-bottom within ~250ms.
    sleep 0.008
    _alive || exit 0
    timeout 0.8 eww --config "$EWW_CFG" --no-daemonize update popup_revealed="$name" popup_fold=1 >/dev/null 2>&1 || exit 0
    sleep 0.012
    _alive || exit 0
    timeout 0.8 eww --config "$EWW_CFG" --no-daemonize update popup_fold=2 >/dev/null 2>&1 || exit 0
    sleep 0.012
    _alive || exit 0
    timeout 0.8 eww --config "$EWW_CFG" --no-daemonize update popup_fold=3 >/dev/null 2>&1 || exit 0
    sleep 0.012
    _alive || exit 0
    timeout 0.8 eww --config "$EWW_CFG" --no-daemonize update popup_fold=4 >/dev/null 2>&1 || exit 0
  ) </dev/null >/dev/null 2>&1 &
}

kill_launcher_anim() {
  rm -f "$LAUNCHER_ANIM_TOKEN"
  if [[ -r "$LAUNCHER_ANIM_PID" ]]; then
    local apid=""
    IFS= read -r apid < "$LAUNCHER_ANIM_PID" || true
    if [[ "$apid" =~ ^[0-9]+$ ]] && (( apid != BASHPID )); then
      kill "$apid" 2>/dev/null || true
    fi
    rm -f "$LAUNCHER_ANIM_PID"
  fi
}

kill_pm_anim() {
  rm -f "$PM_ANIM_TOKEN"
  if [[ -r "$PM_ANIM_PID" ]]; then
    local apid=""
    IFS= read -r apid < "$PM_ANIM_PID" || true
    if [[ "$apid" =~ ^[0-9]+$ ]] && (( apid != BASHPID )); then
      kill "$apid" 2>/dev/null || true
    fi
    rm -f "$PM_ANIM_PID"
  fi
}

kill_clip_anim() {
  rm -f "$CLIP_ANIM_TOKEN"
  if [[ -r "$CLIP_ANIM_PID" ]]; then
    local apid=""
    IFS= read -r apid < "$CLIP_ANIM_PID" || true
    if [[ "$apid" =~ ^[0-9]+$ ]] && (( apid != BASHPID )); then
      kill "$apid" 2>/dev/null || true
    fi
    rm -f "$CLIP_ANIM_PID"
  fi
}

open_clipboard_seq() {
  local active="$1" tab="${2:-image}" tok
  case "$tab" in image|text|file) ;; *) tab="image" ;; esac
  kill_launcher_anim
  kill_pm_anim
  kill_clip_anim
  tok="$$:$(date +%s%N)"
  echo "$tok" > "$CLIP_ANIM_TOKEN"
  echo "opening" > "$CLIP_STATE_FILE"
  rm -f "$POPUP_HOVERED" "$FOLD_TOKEN" "$RETRACT_TOKEN" "$POPUP_TOKEN" "$MEDIA_HOVER_TOKEN" "$MEDIA_OPEN_BY_HOVER"
  leave_launcher_submap
  clear_open_flags
  # Close other popups AND backdrop so drag-out to apps underneath is never blocked
  close_from_snapshot "$active" "clip_drop_anim" 1 1

  # Only push clip_data if cache changed, daemon restarted, OR eww reloaded since last push.
  local pushed_sig_file="$STATE_DIR/eww-clip-pushed-sig"
  local eww_pid="" reload_mark="" cur_sig="" prev_sig="" cached_clip=""
  eww_pid=$(pgrep -x eww 2>/dev/null | head -n1 || echo "")
  reload_mark=$(grep -c "Reloading windows" /tmp/eww-daemon.log 2>/dev/null || echo "0")
  if [[ -r "$CLIP_DATA_CACHE" ]]; then
    cur_sig="${eww_pid}:${reload_mark}:$(stat -c '%Y:%s' "$CLIP_DATA_CACHE" 2>/dev/null || echo "")"
    [[ -r "$pushed_sig_file" ]] && prev_sig=$(< "$pushed_sig_file")
    if [[ "$cur_sig" != "$prev_sig" ]]; then
      cached_clip=$(< "$CLIP_DATA_CACHE")
    fi
  else
    cached_clip=$("$HOME/.config/eww/scripts/clipboard.sh" get 2>/dev/null || echo "")
  fi
  local upd_args=(
    active_popup="clipboard" popup_revealed="" popup_fold=0
    clip_tab="$tab" clip_drop_stage=0
    launcher_active=false launcher_stage=0 launcher_content=false
    pm_active=false pm_stage=0 pm_content=false
  )
  if [[ -n "$cached_clip" ]]; then
    upd_args+=(clip_data="$cached_clip")
    [[ -n "$cur_sig" ]] && printf '%s' "$cur_sig" > "$pushed_sig_file" || true
  fi
  eww_cmd update "${upd_args[@]}"

  if ! grep -q "^clip_drop_anim:" <<< "$active"; then
    eww_cmd open clip_drop_anim
  fi

  (
    exec 8>&-
    _check() { [[ -r "$CLIP_ANIM_TOKEN" && "$(< "$CLIP_ANIM_TOKEN")" == "$tok" ]]; }
    # Stage 1: Notch detaches and drops cleanly with gravity to landing zone
    sleep 0.010
    _check || exit 0
    eww_cmd update clip_drop_stage=1
    # Stage 2: Capsule blooms proportionally into exact popup_clipboard rectangle
    sleep 0.145
    _check || exit 0
    eww_cmd update clip_drop_stage=2
    # Open popup_clipboard with content fade-in right as the bloom lands (no blank box stall)
    sleep 0.165
    _check || exit 0
    eww_cmd open popup_clipboard
    eww_cmd update popup_revealed="clipboard" popup_fold=2
    echo "open" > "$CLIP_STATE_FILE"
    sleep 0.025
    _check || exit 0
    rm -f "$CLIP_ANIM_TOKEN" "$CLIP_ANIM_PID"
    eww_cmd close clip_drop_anim
    eww_cmd update clip_drop_stage=0
    # Refresh screenshots/timestamps AFTER animation completes so zero IPC hits mid-bloom
    "$HOME/.config/eww/scripts/clipboard.sh" sync >/dev/null 2>&1 || true
  ) </dev/null >/dev/null 2>&1 &
  echo $! > "$CLIP_ANIM_PID"
}

retract_clip_async() {
  local tok
  kill_clip_anim
  tok="$$:$(date +%s%N)"
  echo "$tok" > "$CLIP_ANIM_TOKEN"
  echo "closing" > "$CLIP_STATE_FILE"
  rm -f "$FOLD_TOKEN" "$POPUP_TOKEN" "$POPUP_HOVERED" "$RETRACT_TOKEN"
  # Fade content out cleanly inside popup_clipboard first, then swap invisibly to clip_drop_anim
  eww_cmd update active_popup="" popup_revealed=""
  (
    exec 8>&-
    _check() { [[ -r "$CLIP_ANIM_TOKEN" && "$(< "$CLIP_ANIM_TOKEN")" == "$tok" ]]; }
    sleep 0.055
    _check || exit 0
    eww_cmd update clip_drop_stage=2
    eww_cmd open clip_drop_anim
    sleep 0.016
    _check || exit 0
    eww_cmd close popup_clipboard
    eww_cmd update popup_fold=0 clip_drop_stage=3
    # Stage 3: subtle +5px dip, then Stage 4: squeeze & glide straight UP into top notch
    sleep 0.060
    _check || exit 0
    eww_cmd update clip_drop_stage=4
    sleep 0.230
    _check || exit 0
    force_lock
    if _check; then
      rm -f "$CLIP_ANIM_TOKEN" "$CLIP_ANIM_PID" "$CLIP_STATE_FILE"
      eww_cmd close clip_drop_anim
      eww_cmd update clip_drop_stage=0
    fi
  ) </dev/null >/dev/null 2>&1 &
  echo $! > "$CLIP_ANIM_PID"
}

close_all_now() {
  local active="${1:-}"
  [[ -z "$active" ]] && active=$(eww_query active-windows)
  local was_launcher=0
  grep -q "^popup_launcher:" <<< "$active" && was_launcher=1
  if [[ -e "$MEDIA_OPEN_FLAG" ]] || grep -q "^popup_media:" <<< "$active"; then
    date +%s%3N > "$MEDIA_DISMISS_AT"
  fi
  kill_launcher_anim
  kill_pm_anim
  kill_clip_anim
  rm -f "$FOLD_TOKEN" "$POPUP_TOKEN" "$RETRACT_TOKEN" "$POPUP_HOVERED" "$MEDIA_HOVER_TOKEN" "$MEDIA_OPEN_BY_HOVER" "$LAUNCHER_OPEN_FLAG" "$LAUNCHER_STATE_FILE" "$PM_OPEN_FLAG" "$PM_STATE_FILE" "$PM_LAUNCHING_FLAG" "$CLIP_STATE_FILE"
  leave_launcher_submap
  clear_open_flags
  # Close immediately with zero sleep while holding any lock so backdrop/keys never get stuck.
  eww_cmd update active_popup="" popup_revealed="" popup_fold=0 clip_drop_stage=0 launcher_active=false launcher_stage=0 launcher_content=false pm_active=false pm_stage=0 pm_content=false wifi_selected="" wifi_pass="" wifi_error="" wifi_update=false wifi_qr_open=false wifi_qr_path=""
  close_from_snapshot "$active" "" 1 1
  if [[ ! -e "$BAR_HOVERED" ]]; then
    eww_cmd update bar_expanded=false
  fi
  if (( was_launcher == 1 )); then
    ( exec 8>&-; "$HOME/.config/eww/scripts/launcher.py" warm ) </dev/null >/dev/null 2>&1 &
  fi
}

open_launcher_seq() {
  local active="$1" tok interrupted=0
  # Alt+Space during the exit fall: reopen from wherever the shell
  # currently is instead of snapping back to the notch first.
  if [[ -r "$LAUNCHER_STATE_FILE" && "$(< "$LAUNCHER_STATE_FILE")" == "closing" ]]; then
    interrupted=1
  fi
  kill_launcher_anim
  tok="$$:$(date +%s%N)"
  echo "$tok" > "$LAUNCHER_ANIM_TOKEN"
  echo "opening" > "$LAUNCHER_STATE_FILE"
  rm -f "$POPUP_HOVERED" "$FOLD_TOKEN" "$RETRACT_TOKEN" "$POPUP_TOKEN"
  : > "$LAUNCHER_OPEN_FLAG"
  close_from_snapshot "$active" "popup_launcher" 0 1
  clear_open_flags
  # Always refresh the app list on open. The ready flag survives an Eww
  # reload while launcher_data resets to empty, which left the drawer
  # with no app names until the user typed. Refreshing in the background
  # also keeps the frequent-apps order current; it lands before the
  # content fade at 160ms and does not block the morph.
  printf 'apps' > "$STATE_DIR/eww-launcher-mode"
  : > "$STATE_DIR/eww-launcher-query"
  if (( interrupted )); then
    eww_cmd update launcher_content=false launcher_active=true active_popup="launcher" popup_revealed="" popup_fold=0 launcher_mode="apps" launcher_query=""
  else
    eww_cmd update launcher_content=false launcher_stage=0 active_popup="launcher" popup_revealed="" popup_fold=0 launcher_mode="apps" launcher_query=""
  fi
  ( exec 8>&-; "$HOME/.config/eww/scripts/launcher.py" open-bg ) </dev/null >/dev/null 2>&1 &
  # Map the backdrop and launcher over the notch before hiding the notch,
  # so the handoff has no blank frame.
  if grep -q "^popup_backdrop:" <<< "$active"; then
    if ! grep -q "^popup_launcher:" <<< "$active"; then
      eww_cmd open popup_launcher
    fi
  else
    if ! grep -q "^popup_launcher:" <<< "$active"; then
      eww_cmd open-many popup_backdrop popup_launcher
    else
      eww_cmd open popup_backdrop
    fi
  fi
  enter_launcher_submap
  (
    exec 8>&-
    _check() { [[ -r "$LAUNCHER_ANIM_TOKEN" && "$(< "$LAUNCHER_ANIM_TOKEN")" == "$tok" ]]; }
    # Waterfall entrance:
    #   12ms  stage 1: pill detaches and falls, accelerating (190ms)
    #  138ms  stage 2: bloom begins before the fall lands, so the
    #          droplet pours open into the drawer (320ms spring)
    #  288ms  content fades in once the shape is nearly there;
    #          the vessel leads, the content follows
    if (( interrupted )); then
      # Grow straight back into the drawer from the falling position.
      _check || exit 0
      eww_cmd update launcher_stage=2
    else
      sleep 0.012
      _check || exit 0
      eww_cmd update launcher_active=true launcher_stage=1
      sleep 0.126
    fi
    _check || exit 0
    eww_cmd update launcher_stage=2
    sleep 0.150
    _check || exit 0
    echo "open" > "$LAUNCHER_STATE_FILE"
    eww_cmd update launcher_content=true
  ) </dev/null >/dev/null 2>&1 &
  echo $! > "$LAUNCHER_ANIM_PID"
}

retract_launcher_async() {
  local tok
  kill_launcher_anim
  tok="$$:$(date +%s%N)"
  echo "$tok" > "$LAUNCHER_ANIM_TOKEN"
  echo "closing" > "$LAUNCHER_STATE_FILE"
  rm -f "$FOLD_TOKEN" "$POPUP_TOKEN" "$POPUP_HOVERED" "$LAUNCHER_OPEN_FLAG"
  leave_launcher_submap
  # Loop exit timeline:
  #    0ms  content fades while the drawer keeps its full shape
  #   32ms  stage 3: freeze shell height for one invisible frame
  #   48ms  stage 4: collapse into a droplet and fall, accelerating
  #          off the bottom of the screen (380ms)
  #  428ms  stage 5: reposition above the screen, invisible frame
  #  444ms  stage 0: land smoothly into the notch (240ms), clock
  #          materialising as it settles
  #  660ms  restore the real notch beneath the landed pill
  #  690ms  unmap the launcher and backdrop
  if [[ -e /run/user/1000/eww-launching ]]; then
    rm -f /run/user/1000/eww-launching
    # Single clean fade-out so the drawer gets out of the way before
    # Hyprland plays the launched app's open animation.
    eww_cmd update active_popup="" launcher_stage=6 launcher_active=false
    (
      exec 8>&-
      _check() { [[ -r "$LAUNCHER_ANIM_TOKEN" && "$(< "$LAUNCHER_ANIM_TOKEN")" == "$tok" ]]; }
      sleep 0.17
      _check || exit 0
      force_lock
      if _check; then
        rm -f "$LAUNCHER_ANIM_TOKEN" "$LAUNCHER_ANIM_PID" "$LAUNCHER_STATE_FILE"
        eww_cmd close popup_launcher popup_backdrop
        eww_cmd update launcher_content=false launcher_stage=0
      fi
    ) </dev/null >/dev/null 2>&1 &
    echo $! > "$LAUNCHER_ANIM_PID"
    return
  fi
  eww_cmd update launcher_content=false active_popup=""
  (
    exec 8>&-
    _check() { [[ -r "$LAUNCHER_ANIM_TOKEN" && "$(< "$LAUNCHER_ANIM_TOKEN")" == "$tok" ]]; }
    sleep 0.032
    _check || exit 0
    eww_cmd update launcher_stage=3
    sleep 0.120
    _check || exit 0
    eww_cmd update launcher_stage=4
    sleep 0.300
    _check || exit 0
    eww_cmd update launcher_stage=5
    sleep 0.016
    _check || exit 0
    eww_cmd update launcher_stage=0
    sleep 0.256
    _check || exit 0
    eww_cmd update launcher_active=false
    sleep 0.030
    _check || exit 0
    force_lock
    if _check; then
      rm -f "$LAUNCHER_ANIM_TOKEN" "$LAUNCHER_ANIM_PID" "$LAUNCHER_STATE_FILE"
      eww_cmd close popup_launcher popup_backdrop
      if [[ ! -e "$LAUNCHER_READY_FILE" ]]; then
        ( exec 8>&-; "$HOME/.config/eww/scripts/launcher.py" warm ) </dev/null >/dev/null 2>&1 &
      fi
    fi
  ) </dev/null >/dev/null 2>&1 &
  echo $! > "$LAUNCHER_ANIM_PID"
}

open_pm_seq() {
  local active="$1" tab="${2:-session}" tok interrupted=0
  case "$tab" in session|themes|wallpapers) ;; *) tab="session" ;; esac
  if [[ -r "$PM_STATE_FILE" && "$(< "$PM_STATE_FILE")" == "closing" ]]; then
    interrupted=1
  fi
  kill_launcher_anim
  kill_pm_anim
  tok="$$:$(date +%s%N)"
  echo "$tok" > "$PM_ANIM_TOKEN"
  echo "opening" > "$PM_STATE_FILE"
  rm -f "$POPUP_HOVERED" "$FOLD_TOKEN" "$RETRACT_TOKEN" "$POPUP_TOKEN" "$LAUNCHER_OPEN_FLAG" "$LAUNCHER_STATE_FILE" "$PM_LAUNCHING_FLAG"
  : > "$PM_OPEN_FLAG"
  echo "$tab" > "$STATE_DIR/eww-pm-tab"
  close_from_snapshot "$active" "powermenu" 0 0
  clear_open_flags

  # Resolve thumbnails/selection synchronously from fast cache so zero heavy
  # JSON updates fire mid-bloom.
  local payload sel_part rest rest2 cnt_part vis_part extra_var=""
  payload=$("$HOME/.config/eww/scripts/powermenu.sh" fast-prepare "$tab" 2>/dev/null || printf '0\t0\t\t[]')
  rest="${payload#*$'\t'}"
  sel_part="${rest%%$'\t'*}"; rest2="${rest#*$'\t'}"
  cnt_part="${rest2%%$'\t'*}"; vis_part="${rest2#*$'\t'}"
  [[ -z "$sel_part" ]] && sel_part=0
  [[ -z "$vis_part" ]] && vis_part="[]"
  [[ "$tab" == "themes" ]] && extra_var="pm_themes"
  [[ "$tab" == "wallpapers" ]] && extra_var="pm_wallpapers"

  local upd_args=(
    pm_content=false active_popup="" popup_revealed="" popup_fold=0
    launcher_active=false launcher_stage=0 launcher_content=false
    wifi_selected="" wifi_pass="" wifi_error="" wifi_update=false wifi_qr_open=false wifi_qr_path=""
    pm_tab="$tab" pm_sel="$sel_part" pm_counter="$cnt_part" pm_items="$vis_part"
  )
  [[ -n "$extra_var" ]] && upd_args+=("${extra_var}=$vis_part")
  if (( interrupted )); then
    upd_args+=(pm_active=true)
  else
    upd_args+=(pm_stage=0)
  fi
  eww_cmd update "${upd_args[@]}"

  if grep -q "^popup_backdrop:" <<< "$active"; then
    if ! grep -q "^powermenu:" <<< "$active"; then
      eww_cmd open powermenu
    fi
  else
    if ! grep -q "^powermenu:" <<< "$active"; then
      eww_cmd open-many popup_backdrop powermenu
    else
      eww_cmd open popup_backdrop
    fi
  fi
  enter_powermenu_submap
  (
    exec 8>&-
    _check() { [[ -r "$PM_ANIM_TOKEN" && "$(< "$PM_ANIM_TOKEN")" == "$tok" ]]; }
    if (( interrupted )); then
      _check || exit 0
      eww_cmd update pm_stage=1
      sleep 0.115
    else
      sleep 0.010
      _check || exit 0
      eww_cmd update pm_active=true pm_stage=1
      sleep 0.145
    fi
    _check || exit 0
    eww_cmd update pm_stage=2
    sleep 0.130
    _check || exit 0
    echo "open" > "$PM_STATE_FILE"
    eww_cmd update pm_content=true
  ) </dev/null >/dev/null 2>&1 &
  echo $! > "$PM_ANIM_PID"
}

retract_pm_async() {
  local tok
  kill_pm_anim
  tok="$$:$(date +%s%N)"
  echo "$tok" > "$PM_ANIM_TOKEN"
  echo "closing" > "$PM_STATE_FILE"
  rm -f "$FOLD_TOKEN" "$POPUP_TOKEN" "$POPUP_HOVERED" "$PM_OPEN_FLAG" "$PM_LAUNCHING_FLAG"
  leave_launcher_submap
  # Upward return (both dismiss AND selection):
  #   0ms   fade content out over +6px dip (80ms)
  #  80ms   stage 4: squeeze to capsule and glide UP cleanly to exact top notch (290ms)
  # 370ms   restore top_bar seamlessly behind the landed pill
  # 400ms   unmap powermenu & backdrop
  eww_cmd update pm_content=false active_popup="" pm_stage=3
  (
    exec 8>&-
    _check() { [[ -r "$PM_ANIM_TOKEN" && "$(< "$PM_ANIM_TOKEN")" == "$tok" ]]; }
    sleep 0.080
    _check || exit 0
    eww_cmd update pm_stage=4
    sleep 0.290
    _check || exit 0
    eww_cmd update pm_active=false pm_stage=0
    sleep 0.030
    _check || exit 0
    force_lock
    if _check; then
      rm -f "$PM_ANIM_TOKEN" "$PM_ANIM_PID" "$PM_STATE_FILE"
      eww_cmd close powermenu popup_backdrop
    fi
  ) </dev/null >/dev/null 2>&1 &
  echo $! > "$PM_ANIM_PID"
}

retract_and_close_async() {
  local tok="$$:$(date +%s%N)"
  echo "$tok" > "$RETRACT_TOKEN"
  rm -f "$FOLD_TOKEN" "$POPUP_TOKEN" "$POPUP_HOVERED" "$MEDIA_HOVER_TOKEN" "$MEDIA_OPEN_BY_HOVER"
  if [[ -e "$MEDIA_OPEN_FLAG" ]]; then
    date +%s%3N > "$MEDIA_DISMISS_AT"
  fi
  leave_launcher_submap
  eww_cmd update popup_fold=0 popup_revealed=""
  (
    exec 8>&-
    sleep 0.195
    if [[ -r "$RETRACT_TOKEN" && "$(< "$RETRACT_TOKEN")" == "$tok" ]]; then
      force_lock
      if [[ -r "$RETRACT_TOKEN" && "$(< "$RETRACT_TOKEN")" == "$tok" ]]; then
        rm -f "$RETRACT_TOKEN"
        close_all_now ""
      fi
    fi
  ) </dev/null >/dev/null 2>&1 &
}

enter_launcher_submap() {
  hyprctl dispatch 'hl.dsp.submap("eww-launcher")' >/dev/null 2>&1 || true
}

enter_powermenu_submap() {
  hyprctl dispatch 'hl.dsp.submap("eww-powermenu")' >/dev/null 2>&1 || true
}

leave_launcher_submap() {
  local sm
  sm=$(hyprctl submap 2>/dev/null || echo "")
  if [[ "$sm" == "eww-launcher" || "$sm" == "eww-powermenu" ]]; then
    hyprctl dispatch 'hl.dsp.submap("reset")' >/dev/null 2>&1 || true
  fi
}

popup_width() {
  case "$1" in
    audio)      echo 290 ;;
    battery)    echo 276 ;;
    bluetooth)  echo 276 ;;
    brightness) echo 276 ;;
    calendar)   echo 532 ;;
    cc)         echo 308 ;;
    media)      echo 318 ;;
    network)    echo 324 ;;
    notifs)     echo 360 ;;
    clipboard)  echo 780 ;;
    snip)       echo 344 ;;
    launcher)   echo 560 ;;
    keybinds)   echo 600 ;;
    *)          echo 300 ;;
  esac
}

calc_popup_pos() {
  local name="$1"
  local w mon_w cx cy pos_x pos_y cur_bs
  w=$(popup_width "$name")
  cur_bs=""
  [[ -r "$EWW_CFG/bar-style" ]] && cur_bs=$(tr -d '[:space:]' < "$EWW_CFG/bar-style" 2>/dev/null || echo "")
  case "$name" in
    launcher)
      pos_y=0
      ;;
    snip)
      [[ "$cur_bs" == "compact" ]] && pos_y=36 || pos_y=40
      ;;
    *)
      [[ "$cur_bs" == "compact" ]] && pos_y=31 || pos_y=36
      ;;
  esac
  read -r mon_w cx cy < <(
    python3 - <<'PY' 2>/dev/null || echo "1920 960 999"
import json, subprocess
try:
    mons = json.loads(subprocess.check_output(["hyprctl", "monitors", "-j"], timeout=0.6))
    mon = next((m for m in mons if m.get("focused")), mons[0])
    mw = int(mon["width"] / (mon.get("scale") or 1))
    mx = int(mon.get("x", 0))
    my = int(mon.get("y", 0))
    cp = subprocess.check_output(["hyprctl", "cursorpos"], text=True, timeout=0.6).strip()
    cx, cy = [int(p.strip()) for p in cp.split(",")]
    print(f"{mw} {cx - mx} {cy - my}")
except Exception:
    print("1920 960 999")
PY
  )
  # If clicked on/near the top bar, anchor directly beneath the clicked button.
  # For centered overlays (launcher/clipboard/snip/keybinds) or hotkey launches, center cleanly.
  if [[ "$name" != "launcher" && "$name" != "clipboard" && "$name" != "snip" && "$name" != "keybinds" ]] && (( cy <= 56 )); then
    pos_x=$(( cx - w / 2 ))
  else
    pos_x=$(( (mon_w - w) / 2 ))
  fi
  local max_x=$(( mon_w - w - 12 ))
  (( max_x < 12 )) && max_x=12
  (( pos_x < 12 )) && pos_x=12
  (( pos_x > max_x )) && pos_x=$max_x
  local origin_x
  if [[ "$name" != "launcher" && "$name" != "clipboard" && "$name" != "snip" && "$name" != "keybinds" ]] && (( cy <= 56 )); then
    origin_x=$(( cx - pos_x - 16 ))
  else
    origin_x=$(( w / 2 - 16 ))
  fi
  local max_ox=$(( w - 48 ))
  (( max_ox < 16 )) && max_ox=16
  (( origin_x < 16 )) && origin_x=16
  (( origin_x > max_ox )) && origin_x=$max_ox
  echo "${pos_x}x${pos_y} ${origin_x}"
}

schedule_popup_close() {
  local delay="${1:-$AUTO_CLOSE_SEC}"
  local tok="$$:$(date +%s%N)"
  echo "$tok" > "$POPUP_TOKEN"
  (
    exec 8>&-
    sleep "$delay"
    with_lock
    if [[ -r "$POPUP_TOKEN" && "$(< "$POPUP_TOKEN")" == "$tok" && ! -e "$POPUP_HOVERED" ]]; then
      rm -f "$POPUP_TOKEN"
      if [[ -r "$CLIP_STATE_FILE" && "$(< "$CLIP_STATE_FILE")" == "open" ]]; then
        retract_clip_async
      else
        retract_and_close_async
      fi
    fi
  ) </dev/null >/dev/null 2>&1 &
}

refresh_popup() {
  local name="$1"
  case "$name" in
    calendar)   "$HOME/.config/eww/scripts/calendar.sh" today >/dev/null 2>&1 || true ;;
    cc)         "$HOME/.config/eww/scripts/sysinfo.sh" refresh >/dev/null 2>&1 || true ;;
    audio)      eww_cmd update audio="$("$HOME/.config/eww/scripts/audio.sh" get)" ;;
    brightness) eww_cmd update brightness="$("$HOME/.config/eww/scripts/brightness.sh" get)" ;;
    battery)    eww_cmd update battery="$("$HOME/.config/eww/scripts/battery.sh" get)" ;;
    network)    eww_cmd update network="$("$HOME/.config/eww/scripts/network.sh" get)" ;;
    bluetooth)  eww_cmd update bluetooth="$("$HOME/.config/eww/scripts/bluetooth.sh" get)" ;;
    clipboard)  "$HOME/.config/eww/scripts/clipboard.sh" sync >/dev/null 2>&1 || true ;;
    media)      eww_cmd update media="$("$HOME/.config/eww/scripts/media.sh" get)" ;;
    launcher)
      # Prepared synchronously before open so typing never gets wiped
      true
      ;;
    snip)       "$HOME/.config/eww/scripts/snipping.sh" state >/dev/null 2>&1 || true ;;
    notifs)     "$HOME/.config/eww/scripts/notify.sh" refresh >/dev/null 2>&1 || true ;;
    keybinds)   eww_cmd update keybinds_data="$("$HOME/.config/eww/scripts/keybinds.py")" ;;
  esac
}

open_target_fast() {
  local active="$1" name="$2" target="$3" extra_vars=("${@:4}")
  if [[ "$name" == "launcher" ]]; then
    open_launcher_seq "$active"
    return
  fi
  if [[ "$name" == "clipboard" ]]; then
    open_clipboard_seq "$active" "image"
    return
  fi
  local pos origin_x
  rm -f "$POPUP_HOVERED" "$FOLD_TOKEN" "$RETRACT_TOKEN" "$MEDIA_HOVER_TOKEN"
  if [[ "$name" != "media" ]]; then
    rm -f "$MEDIA_OPEN_BY_HOVER"
  fi
  if [[ "$name" != "launcher" ]]; then
    leave_launcher_submap
  fi
  close_from_snapshot "$active" "$target" 0 1
  set_open_flag "$name"
  read -r pos origin_x < <(calc_popup_pos "$name")
  eww_cmd update bar_expanded=true active_popup="$name" popup_revealed="" popup_fold=0 popup_origin_x="$origin_x" "${extra_vars[@]}"
  if ! grep -q "^popup_backdrop:" <<< "$active"; then
    eww_cmd open popup_backdrop
  fi
  if [[ "$name" == "launcher" ]]; then
    "$HOME/.config/eww/scripts/launcher.py" open >/dev/null 2>&1 || true
  fi
  eww_cmd open "$target" --anchor "top left" --pos "$pos"
  if [[ "$name" == "launcher" ]]; then
    enter_launcher_submap
  else
    # Paint frame 0 collapsed at the exact clicked button, then unroll carpet & cascade folds
    run_fold_cascade "$name"
  fi
  ( exec 8>&-; refresh_popup "$name" ) </dev/null >/dev/null 2>&1 &
  # Launcher, Snipping HUD & Keybinds HUD stay open until acted on, Esc, or backdrop clicked
  if [[ "$name" != "launcher" && "$name" != "snip" && "$name" != "keybinds" ]]; then
    schedule_popup_close
  else
    rm -f "$POPUP_TOKEN"
  fi
}

cmd="${1:-close-all}"
case "$cmd" in
  hover-enter)
    echo 1 > "$BAR_HOVERED"
    echo "$$:$(date +%s%N)" > "$HOVER_TOKEN"
    eww_cmd update bar_expanded=true
    ;;
  hover-leave)
    rm -f "$BAR_HOVERED"
    tok="$$:$(date +%s%N)"
    echo "$tok" > "$HOVER_TOKEN"
    (
      exec 8>&-
      sleep 0.42
      if [[ -r "$HOVER_TOKEN" && "$(< "$HOVER_TOKEN")" == "$tok" && ! -e "$POPUP_HOVERED" ]]; then
        ap=$(eww_query get active_popup)
        if [[ -z "$ap" ]]; then
          eww_cmd update bar_expanded=false
        fi
      fi
    ) </dev/null >/dev/null 2>&1 &
    ;;
  popup-enter)
    # Lock-free so hover events never stall clicks or time out past 200ms
    echo 1 > "$POPUP_HOVERED"
    rm -f "$POPUP_TOKEN" "$HOVER_TOKEN" "$MEDIA_HOVER_TOKEN"
    ;;
  popup-leave)
    # Lock-free so hover-lost never blocks or times out
    rm -f "$POPUP_HOVERED"
    if [[ -r "$CLIP_STATE_FILE" && "$(< "$CLIP_STATE_FILE")" == "open" ]]; then
      schedule_popup_close "$CLIP_LEAVE_CLOSE_SEC"
    else
      schedule_popup_close
    fi
    ;;
  media-hover-enter)
    # Debounce hover preview so brushing past the bar doesn't flash the popup,
    # and ignore re-triggers right after closing.
    now_ms=$(date +%s%3N)
    if [[ -r "$MEDIA_DISMISS_AT" ]]; then
      last_d=$(< "$MEDIA_DISMISS_AT" || echo 0)
      if [[ "$last_d" =~ ^[0-9]+$ ]] && (( now_ms - last_d < MEDIA_DISMISS_COOLDOWN_MS )); then
        exit 0
      fi
    fi
    tok="$$:$(date +%s%N)"
    echo "$tok" > "$MEDIA_HOVER_TOKEN"
    rm -f "$POPUP_TOKEN"
    (
      exec 8>&-
      sleep "$MEDIA_HOVER_OPEN_SEC"
      with_lock
      if [[ -r "$MEDIA_HOVER_TOKEN" && "$(< "$MEDIA_HOVER_TOKEN")" == "$tok" && -e "$BAR_HOVERED" ]]; then
        active=$(eww_query active-windows)
        if ! grep -q "^popup_media:" <<< "$active"; then
          echo 1 > "$MEDIA_OPEN_BY_HOVER"
          open_target_fast "$active" "media" "popup_media"
          rm -f "$POPUP_TOKEN"
        fi
      fi
    ) </dev/null >/dev/null 2>&1 &
    ;;
  media-hover-leave)
    # Cancel any pending hover-open immediately; close preview after brief grace
    # so the pointer can glide smoothly down into popup_media without closing it.
    tok="$$:$(date +%s%N)"
    echo "$tok" > "$MEDIA_HOVER_TOKEN"
    (
      exec 8>&-
      sleep "$MEDIA_HOVER_CLOSE_SEC"
      with_lock
      if [[ -r "$MEDIA_HOVER_TOKEN" && "$(< "$MEDIA_HOVER_TOKEN")" == "$tok" && ! -e "$POPUP_HOVERED" && -e "$MEDIA_OPEN_BY_HOVER" ]]; then
        active=$(eww_query active-windows)
        if grep -q "^popup_media:" <<< "$active"; then
          date +%s%3N > "$MEDIA_DISMISS_AT"
          rm -f "$POPUP_TOKEN" "$MEDIA_OPEN_BY_HOVER"
          retract_and_close_async
        fi
      fi
    ) </dev/null >/dev/null 2>&1 &
    ;;
  toggle)
    name="${2:-}"
    if [[ "$name" == "powermenu" ]]; then
      exec "$0" powermenu
    fi
    target="popup_${name}"
    with_lock
    active=$(eww_query active-windows)
    if [[ "$name" == "launcher" ]]; then
      lstate="closed"
      [[ -r "$LAUNCHER_STATE_FILE" ]] && IFS= read -r lstate < "$LAUNCHER_STATE_FILE" || lstate="closed"
      if grep -q "^popup_launcher:" <<< "$active" && [[ "$lstate" != "closing" ]]; then
        retract_launcher_async
      else
        open_launcher_seq "$active"
      fi
      exit 0
    fi
    if [[ "$name" == "media" ]]; then
      # Cancel any queued hover-open timer so click always wins cleanly.
      rm -f "$MEDIA_HOVER_TOKEN"
      if grep -q "^popup_media:" <<< "$active"; then
        if [[ -e "$MEDIA_OPEN_BY_HOVER" ]]; then
          # Clicking a hover-previewed popup pins it open instead of closing it.
          rm -f "$MEDIA_OPEN_BY_HOVER" "$POPUP_TOKEN"
          exit 0
        fi
        date +%s%3N > "$MEDIA_DISMISS_AT"
        retract_and_close_async
        exit 0
      fi
      rm -f "$MEDIA_OPEN_BY_HOVER"
      open_target_fast "$active" "media" "popup_media"
      exit 0
    fi
    if [[ "$name" == "clipboard" ]]; then
      cstate="closed"
      [[ -r "$CLIP_STATE_FILE" ]] && IFS= read -r cstate < "$CLIP_STATE_FILE" || cstate="closed"
      if grep -q "^popup_clipboard:" <<< "$active" && [[ "$cstate" != "closing" ]]; then
        retract_clip_async
      else
        open_clipboard_seq "$active" "image"
      fi
      exit 0
    fi
    if grep -q "^${target}:" <<< "$active"; then
      rm -f "$MEDIA_HOVER_TOKEN"
      retract_and_close_async
      exit 0
    fi
    open_target_fast "$active" "$name" "$target"
    ;;
  open-clip)
    tab="${2:-image}"
    case "$tab" in image|text|file) ;; *) tab="image" ;; esac
    with_lock
    active=$(eww_query active-windows)
    cstate="closed"
    [[ -r "$CLIP_STATE_FILE" ]] && IFS= read -r cstate < "$CLIP_STATE_FILE" || cstate="closed"
    if grep -q "^popup_clipboard:" <<< "$active" && [[ "$cstate" != "closing" ]]; then
      eww_cmd update clip_tab="$tab"
    else
      open_clipboard_seq "$active" "$tab"
    fi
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

    if (( now_ms < cooldown_until )); then
      exit 0
    fi

    if [[ "$prev_dir" != "$dir" ]] || (( now_ms - last_ms > CLIP_RESET_MS )); then
      count=1
    else
      count=$(( count + 1 ))
    fi

    if (( count < CLIP_STEP_TICKS )); then
      printf '%s %s %s %s\n' "$dir" "$count" "$now_ms" "$cooldown_until" > "$CLIP_SCROLL_STATE"
      exit 0
    fi

    printf '%s %s %s %s\n' "$dir" 0 "$now_ms" $(( now_ms + CLIP_COOLDOWN_MS )) > "$CLIP_SCROLL_STATE"
    active=$(eww_query active-windows)
    is_open=0
    grep -q "^popup_clipboard:" <<< "$active" && is_open=1
    tab=$(eww_query get clip_tab)
    [[ -z "$tab" ]] && tab="image"
    if [[ "$dir" == "up" ]]; then
      if (( is_open == 0 )); then
        open_clipboard_seq "$active" "image"
      elif [[ "$tab" == "image" ]]; then
        eww_cmd update clip_tab="text"
      elif [[ "$tab" == "text" ]]; then
        eww_cmd update clip_tab="file"
      fi
    else
      if (( is_open == 1 )); then
        if [[ "$tab" == "file" ]]; then
          eww_cmd update clip_tab="text"
        elif [[ "$tab" == "text" ]]; then
          eww_cmd update clip_tab="image"
        else
          rm -f "$POPUP_TOKEN" "$POPUP_HOVERED"
          retract_clip_async
        fi
      fi
    fi
    ;;
  clip-step)
    # Single-step clipboard drawer trigger for 3-finger vertical swipe gesture
    try_lock
    STEP_CD="$STATE_DIR/eww-clip-step-cd"
    now_ms=$(date +%s%3N)
    last_ms=0
    [[ -r "$STEP_CD" ]] && last_ms=$(< "$STEP_CD" || echo 0)
    if [[ "$last_ms" =~ ^[0-9]+$ ]] && (( now_ms - last_ms < 400 )); then
      exit 0
    fi
    echo "$now_ms" > "$STEP_CD"
    cstate="closed"
    [[ -r "$CLIP_STATE_FILE" ]] && IFS= read -r cstate < "$CLIP_STATE_FILE" || cstate="closed"
    # Never interrupt or restart an in-flight opening/closing animation
    if [[ "$cstate" == "opening" || "$cstate" == "closing" ]]; then
      exit 0
    fi
    active=$(eww_query active-windows)
    if ! grep -q "^popup_clipboard:" <<< "$active"; then
      open_clipboard_seq "$active" "image"
    else
      tab=$(eww_query get clip_tab)
      [[ -z "$tab" ]] && tab="image"
      case "$tab" in
        image) eww_cmd update clip_tab="text" ;;
        text)  eww_cmd update clip_tab="file" ;;
        *)     eww_cmd update clip_tab="image" ;;
      esac
    fi
    ;;
  powermenu)
    tab="${2:-session}"
    with_lock
    active=$(eww_query active-windows)
    pstate="closed"
    [[ -r "$PM_STATE_FILE" ]] && IFS= read -r pstate < "$PM_STATE_FILE" || pstate="closed"
    if grep -q "^powermenu:" <<< "$active" && [[ "$pstate" != "closing" ]]; then
      cur_tab=$(eww_query get pm_tab)
      if [[ -n "${2:-}" && "$cur_tab" != "$tab" ]]; then
        ( exec 8>&-; "$HOME/.config/eww/scripts/powermenu.sh" tab "$tab" ) </dev/null >/dev/null 2>&1 &
      else
        retract_pm_async
      fi
    else
      open_pm_seq "$active" "$tab"
    fi
    ;;
  close-pm)
    with_lock
    active=$(eww_query active-windows)
    pstate="closed"
    [[ -r "$PM_STATE_FILE" ]] && IFS= read -r pstate < "$PM_STATE_FILE" || pstate="closed"
    if grep -q "^powermenu:" <<< "$active"; then
      [[ "$pstate" == "closing" ]] || retract_pm_async
    else
      close_all_now "$active"
    fi
    ;;
  dismiss)
    with_lock
    active=$(eww_query active-windows)
    if grep -q "^popup_launcher:" <<< "$active"; then
      lstate="closed"
      [[ -r "$LAUNCHER_STATE_FILE" ]] && IFS= read -r lstate < "$LAUNCHER_STATE_FILE" || lstate="closed"
      [[ "$lstate" == "closing" ]] || retract_launcher_async
    elif grep -q "^powermenu:" <<< "$active"; then
      pstate="closed"
      [[ -r "$PM_STATE_FILE" ]] && IFS= read -r pstate < "$PM_STATE_FILE" || pstate="closed"
      [[ "$pstate" == "closing" ]] || retract_pm_async
    elif grep -q "^popup_clipboard:" <<< "$active"; then
      cstate="closed"
      [[ -r "$CLIP_STATE_FILE" ]] && IFS= read -r cstate < "$CLIP_STATE_FILE" || cstate="closed"
      [[ "$cstate" == "closing" ]] || retract_clip_async
    elif [[ -n "$(eww_query get active_popup)" ]]; then
      retract_and_close_async
    else
      close_all_now "$active"
    fi
    ;;
  toggle-bar)
    with_lock
    active=$(eww_query active-windows)
    if grep -q "^top_bar:" <<< "$active"; then
      rm -f "$POPUP_TOKEN" "$RETRACT_TOKEN" "$POPUP_HOVERED" "$BAR_HOVERED"
      clear_open_flags
      close_from_snapshot "$active" "" 1 1
      eww_cmd close top_bar
    else
      eww_cmd open top_bar
    fi
    ;;
  close-launcher)
    with_lock
    active=$(eww_query active-windows)
    lstate="closed"
    [[ -r "$LAUNCHER_STATE_FILE" ]] && IFS= read -r lstate < "$LAUNCHER_STATE_FILE" || lstate="closed"
    if grep -q "^popup_launcher:" <<< "$active"; then
      [[ "$lstate" == "closing" ]] || retract_launcher_async
    else
      close_all_now "$active"
    fi
    ;;
  close-all)
    # Emergency & backdrop dismiss: ALWAYS reset submap and tokens before lock,
    # never sleep while holding the lock, and never silently drop on lock contention.
    kill_launcher_anim
    kill_pm_anim
    kill_clip_anim
    rm -f "$FOLD_TOKEN" "$POPUP_TOKEN" "$RETRACT_TOKEN" "$POPUP_HOVERED" "$PM_OPEN_FLAG" "$PM_STATE_FILE" "$PM_LAUNCHING_FLAG" "$CLIP_STATE_FILE"
    leave_launcher_submap
    force_lock
    close_all_now ""
    ;;
esac
