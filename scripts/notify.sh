#!/usr/bin/env bash
set -euo pipefail

cmd="${1:-dismiss}"
case "$cmd" in
  dismiss)
    id="${2:-0}"
    gdbus call --session \
      --dest org.freedesktop.Notifications \
      --object-path /org/freedesktop/Notifications \
      --method org.freedesktop.Notifications.CloseNotification \
      "$id" >/dev/null 2>&1 || true
    ;;
  clear)
    gdbus call --session \
      --dest org.freedesktop.Notifications \
      --object-path /org/freedesktop/Notifications \
      --method org.freedesktop.Notifications.ClearHistory >/dev/null 2>&1 || true
    ;;
  remove)
    hid="${2:-}"
    if [[ -n "$hid" ]]; then
      gdbus call --session \
        --dest org.freedesktop.Notifications \
        --object-path /org/freedesktop/Notifications \
        --method org.freedesktop.Notifications.DismissHistory \
        "$hid" >/dev/null 2>&1 || true
    fi
    ;;
  refresh)
    gdbus call --session \
      --dest org.freedesktop.Notifications \
      --object-path /org/freedesktop/Notifications \
      --method org.freedesktop.Notifications.RefreshHistory >/dev/null 2>&1 || true
    ;;
  test)
    summary="${2:-Hello}"
    body="${3:-Your notch notification is working smoothly}"
    notify-send "$summary" "$body"
    ;;
esac
