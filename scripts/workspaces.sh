#!/usr/bin/env bash
set -euo pipefail

cmd="${1:-listen}"

emit() {
  local ws active
  ws=$(hyprctl workspaces -j 2>/dev/null || echo "[]")
  active=$(hyprctl activeworkspace -j 2>/dev/null || echo '{"id":1}')
  jq -cn --argjson ws "$ws" --argjson active "$active" '
    ($active.id // 1) as $aid
    | ([1,2,3,4] + ($ws | map(.id))) | unique | sort
    | map(. as $id | {
        id: $id,
        active: ($id == $aid),
        occupied: (($ws | map(select(.id == $id and .windows > 0)) | length) > 0)
      })
  '
}

emit_win() {
  local submap="${1:-}"
  local aw title cls
  aw=$(hyprctl activewindow -j 2>/dev/null || echo '{}')
  title=$(jq -r '.title // ""' <<< "$aw" 2>/dev/null || echo "")
  cls=$(jq -r '.class // ""' <<< "$aw" 2>/dev/null || echo "")
  # Prefer concise title/class truncated cleanly so GTK never collapses it to "..."
  if [[ -z "$title" ]]; then
    title="$cls"
  fi
  if (( ${#title} > 18 )); then
    title="${title:0:17}…"
  fi
  jq -cn --arg title "$title" --arg cls "$cls" --arg submap "$submap" \
    '{title: $title, class: $cls, submap: $submap, has_title: ($title != "")}'
}

listen_sock() {
  local mode="$1"
  local cur_submap=""
  if [[ "$mode" == "ws" ]]; then
    emit
  else
    emit_win "$cur_submap"
  fi
  local sock="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr/${HYPRLAND_INSTANCE_SIGNATURE:-}/.socket2.sock"
  if [[ -S "$sock" ]] && command -v socat >/dev/null 2>&1; then
    exec 3< <(exec socat -U - "UNIX-CONNECT:$sock" 2>/dev/null)
    MON_PID=$!
    trap 'kill "$MON_PID" 2>/dev/null || true' EXIT TERM INT
    while read -r line <&3; do
      if [[ "$mode" == "ws" ]]; then
        case "$line" in
          workspace*|createworkspace*|destroyworkspace*|movewindow*|openwindow*|closewindow*|focusedmon*)
            emit
            ;;
        esac
      else
        case "$line" in
          submap*)
            cur_submap="${line#submap>>}"
            [[ "$cur_submap" == "default" || "$cur_submap" == "eww-launcher" || "$cur_submap" == "eww-powermenu" ]] && cur_submap=""
            emit_win "$cur_submap"
            ;;
          activewindow*|activewindowv2*|focusedmon*|closewindow*|workspace*)
            emit_win "$cur_submap"
            ;;
        esac
      fi
    done
  else
    while true; do
      sleep 1
      if [[ "$mode" == "ws" ]]; then emit; else emit_win ""; fi
    done
  fi
}

case "$cmd" in
  switch)
    target="${2:-1}"
    case "$target" in
      next) hyprctl dispatch 'hl.dsp.focus({ workspace = "+1" })' >/dev/null 2>&1 || hyprctl dispatch workspace e+1 >/dev/null 2>&1 || true ;;
      prev) hyprctl dispatch 'hl.dsp.focus({ workspace = "-1" })' >/dev/null 2>&1 || hyprctl dispatch workspace e-1 >/dev/null 2>&1 || true ;;
      *)    hyprctl dispatch "hl.dsp.focus({ workspace = \"$target\" })" >/dev/null 2>&1 || hyprctl dispatch workspace "$target" >/dev/null 2>&1 || true ;;
    esac
    ;;
  once)
    emit
    ;;
  win-once)
    emit_win ""
    ;;
  listen)
    listen_sock ws
    ;;
  win-listen)
    listen_sock win
    ;;
esac
