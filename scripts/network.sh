#!/usr/bin/env bash
set -euo pipefail

CACHE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
WIFI_CACHE="$CACHE_DIR/eww-wifi-list.json"

list_networks() {
  local rescan="${1:-no}"
  nmcli -t -f ACTIVE,SSID,SIGNAL,SECURITY dev wifi list --rescan "$rescan" 2>/dev/null | python3 -c '
import json, sys
seen = {}
for line in sys.stdin:
    parts = line.rstrip("\n").split(":")
    if len(parts) < 4:
        continue
    active = (parts[0] == "yes")
    ssid = parts[1].strip()
    if not ssid:
        continue
    try:
        sig = int(parts[2])
    except ValueError:
        sig = 0
    sec = parts[3].strip()
    secured = bool(sec and sec != "--")
    if ssid not in seen or active or sig > seen[ssid]["signal"]:
        seen[ssid] = {"ssid": ssid, "signal": sig, "active": active, "secured": secured}
items = sorted(seen.values(), key=lambda x: (not x["active"], -x["signal"]))[:8]
print(json.dumps(items))
' 2>/dev/null || echo "[]"
}

get_state() {
  local rescan="${1:-no}"
  local wifi_radio active_ssid active_sig icon networks ip_addr
  wifi_radio=$(nmcli radio wifi 2>/dev/null || echo "disabled")
  local enabled=false
  [[ "$wifi_radio" == "enabled" ]] && enabled=true

  networks="[]"
  if [[ "$enabled" == "true" ]]; then
    if [[ "$rescan" == "yes" || ! -r "$WIFI_CACHE" ]]; then
      networks=$(list_networks "$rescan")
      printf '%s\n' "$networks" > "$WIFI_CACHE"
    else
      networks=$(< "$WIFI_CACHE")
    fi
  fi

  active_ssid=$(echo "$networks" | jq -r '[.[] | select(.active == true)][0].ssid // ""' 2>/dev/null || echo "")
  active_sig=$(echo "$networks" | jq -r '[.[] | select(.active == true)][0].signal // 0' 2>/dev/null || echo 0)
  ip_addr=$(nmcli -t -f IP4.ADDRESS dev show 2>/dev/null | head -n 1 | cut -d: -f2 | cut -d/ -f1 || echo "")
  dns_provider="DHCP"
  if command -v qdeck-dns >/dev/null 2>&1; then
    dns_provider=$(qdeck-dns 2>/dev/null || echo "DHCP")
  fi

  if [[ "$enabled" != "true" ]]; then
    icon="󰤭"
  elif [[ -z "$active_ssid" ]]; then
    icon="󰤯"
  elif [[ "$active_sig" -ge 75 ]]; then
    icon="󰤨"
  elif [[ "$active_sig" -ge 50 ]]; then
    icon="󰤥"
  elif [[ "$active_sig" -ge 25 ]]; then
    icon="󰤢"
  else
    icon="󰤟"
  fi

  jq -cn \
    --argjson enabled "$enabled" \
    --arg ssid "$active_ssid" \
    --argjson signal "$active_sig" \
    --arg ip "${ip_addr:-}" \
    --arg dns "$dns_provider" \
    --arg icon "$icon" \
    --argjson networks "$networks" \
    '{enabled: $enabled, connected: ($ssid != ""), ssid: $ssid, signal: $signal, ip: $ip, dns: $dns, icon: $icon, networks: $networks}'
}

cmd="${1:-get}"
case "$cmd" in
  get) get_state no ;;
  listen)
    get_state no
    if command -v nmcli >/dev/null 2>&1; then
      exec 3< <(exec nmcli monitor 2>/dev/null)
      MON_PID=$!
      trap 'kill "$MON_PID" 2>/dev/null || true' EXIT TERM INT
      last_ms=0
      while read -r line <&3; do
        case "$line" in
          *"connected"*|*"disconnected"*|*"unavailable"*|*"enabled"*|*"disabled"*|*"primary"*|*"connectivity"*)
            now_ms=$(date +%s%3N)
            if (( now_ms - last_ms >= 400 )); then
              last_ms="$now_ms"
              get_state no
            fi
            ;;
        esac
      done
    else
      while true; do
        sleep 6
        get_state no
      done
    fi
    ;;
  scan)
    eww update net_scanning=true >/dev/null 2>&1 || true
    res=$(get_state yes)
    eww update network="$res" net_scanning=false >/dev/null 2>&1 || true
    ;;
  toggle)
    if [[ "$(nmcli radio wifi 2>/dev/null || echo disabled)" == "enabled" ]]; then
      nmcli radio wifi off >/dev/null 2>&1 || true
    else
      nmcli radio wifi on >/dev/null 2>&1 || true
    fi
    eww update network="$(get_state no)" >/dev/null 2>&1 || true
    ;;
  connect)
    ssid="${2:-}"
    pw="${3:-}"
    if [[ -n "$ssid" ]]; then
      if [[ -n "$pw" ]]; then
        nmcli dev wifi connect "$ssid" password "$pw" >/dev/null 2>&1 || true
      else
        nmcli dev wifi connect "$ssid" >/dev/null 2>&1 || nmcli connection up "$ssid" >/dev/null 2>&1 || true
      fi
    fi
    eww update network="$(get_state no)" >/dev/null 2>&1 || true
    ;;
  disconnect)
    ssid="${2:-}"
    [[ -n "$ssid" ]] && nmcli connection down "$ssid" >/dev/null 2>&1 || true
    eww update network="$(get_state no)" >/dev/null 2>&1 || true
    ;;
  forget)
    ssid="${2:-}"
    [[ -n "$ssid" ]] && nmcli connection delete "$ssid" >/dev/null 2>&1 || true
    eww update network="$(get_state no)" >/dev/null 2>&1 || true
    ;;
  dns)
    prov="${2:-DHCP}"
    if command -v qdeck-dns >/dev/null 2>&1; then
      qdeck-dns "$prov" >/dev/null 2>&1 || true
      "$HOME/.config/eww/scripts/osd.sh" show "󰇖" "DNS: $prov" -1 >/dev/null 2>&1 &
    fi
    eww update network="$(get_state no)" >/dev/null 2>&1 || true
    ;;
esac
