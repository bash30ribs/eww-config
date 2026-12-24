#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

get_state() {
  local powered=false devices="[]" connected_count=0 icon="󰂲"
  if bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; then
    powered=true
    devices=$(python3 -c '
import json, re, subprocess
def run(args):
    return subprocess.run(args, capture_output=True, text=True, timeout=2.0).stdout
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
    is_conn = mac in connected
    batt = -1
    if is_conn:
        try:
            info = run(["bluetoothctl", "info", mac])
            m = re.search(r"Battery Percentage:.*?\((\d+)\)", info)
            if m:
                batt = int(m.group(1))
        except Exception:
            pass
    devs.append({"mac": mac, "name": name, "connected": is_conn, "battery": batt})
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
  listen)
    prev_state=$(get_state)
    echo "$prev_state"
    prev_conn=$(echo "$prev_state" | jq -r '[.devices[]? | select(.connected == true) | .name] | sort | join("|")' 2>/dev/null || echo "")
    if command -v dbus-monitor >/dev/null 2>&1; then
      exec 3< <(exec dbus-monitor --system "type='signal',sender='org.bluez'" 2>/dev/null)
      MON_PID=$!
      trap 'kill "$MON_PID" 2>/dev/null || true' EXIT TERM INT
      last_emit=0
      while read -r line <&3; do
        case "$line" in
          *"PropertiesChanged"*|*"InterfacesAdded"*|*"InterfacesRemoved"*)
            now=$(date +%s)
            if (( now - last_emit >= 1 )); then
              last_emit="$now"
              cur_state=$(get_state)
              if [[ "$cur_state" != "$prev_state" ]]; then
                prev_state="$cur_state"
                printf '%s\n' "$cur_state"
                cur_conn=$(echo "$cur_state" | jq -r '[.devices[]? | select(.connected == true) | .name] | sort | join("|")' 2>/dev/null || echo "")
                if [[ "$cur_conn" != "$prev_conn" ]]; then
                  # Emit subtle BT connect / disconnect OSD toast
                  if [[ -n "$cur_conn" ]]; then
                    first=$(cut -d'|' -f1 <<< "$cur_conn")
                    "$HOME/.config/eww/scripts/osd.sh" show "󰂱" "$first" -1 >/dev/null 2>&1 &
                  elif [[ -n "$prev_conn" ]]; then
                    first=$(cut -d'|' -f1 <<< "$prev_conn")
                    "$HOME/.config/eww/scripts/osd.sh" show "󰂲" "$first" -1 >/dev/null 2>&1 &
                  fi
                  prev_conn="$cur_conn"
                fi
              fi
            fi
            ;;
        esac
      done
    else
      while true; do
        sleep 6
        get_state
      done
    fi
    ;;
  toggle)
    if bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; then
      bluetoothctl power off >/dev/null 2>&1 || true
    else
      bluetoothctl power on >/dev/null 2>&1 || true
    fi
    eww_cmd update bluetooth="$(get_state)"
    ;;
  connect)
    mac="${2:-}"
    [[ -n "$mac" ]] && bluetoothctl connect "$mac" >/dev/null 2>&1 || true
    eww_cmd update bluetooth="$(get_state)"
    ;;
  disconnect)
    mac="${2:-}"
    [[ -n "$mac" ]] && bluetoothctl disconnect "$mac" >/dev/null 2>&1 || true
    eww_cmd update bluetooth="$(get_state)"
    ;;
  forget)
    mac="${2:-}"
    [[ -n "$mac" ]] && bluetoothctl remove "$mac" >/dev/null 2>&1 || true
    eww_cmd update bluetooth="$(get_state)"
    ;;
  scan)
    eww_cmd update bt_scanning=true
    timeout 6 bluetoothctl scan on >/dev/null 2>&1 || true
    eww_cmd update bluetooth="$(get_state)" bt_scanning=false
    ;;
esac
