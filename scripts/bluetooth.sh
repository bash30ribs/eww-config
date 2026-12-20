#!/usr/bin/env bash
set -euo pipefail

get_state() {
  local powered=false devices="[]" connected_count=0 icon="󰂲"
  if bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; then
    powered=true
    devices=$(python3 -c '
import json, subprocess
def run(args):
    return subprocess.run(args, capture_output=True, text=True).stdout
paired = {}
for line in run(["bluetoothctl", "devices", "Paired"]).splitlines():
    parts = line.split(None, 2)
    if len(parts) >= 3 and parts[0] == "Device":
        paired[parts[1]] = parts[2]
connected = set()
for line in run(["bluetoothctl", "devices", "Connected"]).splitlines():
    parts = line.split(None, 2)
    if len(parts) >= 2 and parts[0] == "Device":
        connected.add(parts[1])
devs = []
for mac, name in paired.items():
    devs.append({"mac": mac, "name": name, "connected": mac in connected})
devs.sort(key=lambda d: (not d["connected"], d["name"].lower()))
print(json.dumps(devs))
' 2>/dev/null || echo "[]")
    connected_count=$(echo "$devices" | jq '[.[] | select(.connected == true)] | length' 2>/dev/null || echo 0)
    if [[ "$connected_count" -gt 0 ]]; then
      icon="󰂱"
    else
      icon="󰂯"
    fi
  fi

  jq -cn \
    --argjson powered "$powered" \
    --argjson connected "$connected_count" \
    --arg icon "$icon" \
    --argjson devices "$devices" \
    '{powered: $powered, connected: $connected, icon: $icon, devices: $devices}'
}

cmd="${1:-get}"
case "$cmd" in
  get) get_state ;;
  toggle)
    if bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; then
      bluetoothctl power off >/dev/null 2>&1 || true
    else
      bluetoothctl power on >/dev/null 2>&1 || true
    fi
    eww update bluetooth="$(get_state)" >/dev/null 2>&1 || true
    ;;
  connect)
    mac="${2:-}"
    [[ -n "$mac" ]] && bluetoothctl connect "$mac" >/dev/null 2>&1 || true
    eww update bluetooth="$(get_state)" >/dev/null 2>&1 || true
    ;;
  disconnect)
    mac="${2:-}"
    [[ -n "$mac" ]] && bluetoothctl disconnect "$mac" >/dev/null 2>&1 || true
    eww update bluetooth="$(get_state)" >/dev/null 2>&1 || true
    ;;
  scan)
    timeout 6 bluetoothctl scan on >/dev/null 2>&1 || true
    eww update bluetooth="$(get_state)" >/dev/null 2>&1 || true
    ;;
esac
