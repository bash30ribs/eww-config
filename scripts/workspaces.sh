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
  listen)
    emit
    sock="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr/${HYPRLAND_INSTANCE_SIGNATURE:-}/.socket2.sock"
    if [[ -S "$sock" ]] && command -v socat >/dev/null 2>&1; then
      socat -U - "UNIX-CONNECT:$sock" 2>/dev/null | while read -r line; do
        case "$line" in
          workspace*|createworkspace*|destroyworkspace*|movewindow*|openwindow*|closewindow*|focusedmon*)
            emit
            ;;
        esac
      done
    else
      while true; do
        sleep 1
        emit
      done
    fi
    ;;
esac
