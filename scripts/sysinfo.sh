#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
CPU_FILE="$STATE_DIR/eww-cpu-prev"
KA_PID_FILE="$STATE_DIR/eww-keepawake.pid"
DND_FILE="$HOME/.local/state/quickshell/notifications.json"

get_cpu() {
  local line user nice sys idle iowait irq softirq steal
  read -r _ user nice sys idle iowait irq softirq steal _ < /proc/stat
  local total=$(( user + nice + sys + idle + iowait + irq + softirq + steal ))
  local busy=$(( total - idle - iowait ))
  local pct=0
  if [[ -r "$CPU_FILE" ]]; then
    local p_total p_busy
    read -r p_total p_busy < "$CPU_FILE" || true
    local dt=$(( total - ${p_total:-0} ))
    local db=$(( busy - ${p_busy:-0} ))
    if [[ "$dt" -gt 0 ]]; then
      pct=$(( db * 100 / dt ))
    fi
  fi
  printf '%s %s\n' "$total" "$busy" > "$CPU_FILE"
  (( pct < 0 )) && pct=0
  (( pct > 100 )) && pct=100
  echo "$pct"
}

get_temp() {
  local tz
  for tz in /sys/class/thermal/thermal_zone*; do
    [[ -r "$tz/type" && -r "$tz/temp" ]] || continue
    if [[ "$(< "$tz/type")" == "x86_pkg_temp" ]]; then
      echo $(( $(< "$tz/temp") / 1000 ))
      return
    fi
  done
  if [[ -r /sys/class/thermal/thermal_zone0/temp ]]; then
    echo $(( $(< /sys/class/thermal/thermal_zone0/temp) / 1000 ))
    return
  fi
  echo 0
}

is_keepawake() {
  if [[ -r "$KA_PID_FILE" ]]; then
    local pid
    pid=$(< "$KA_PID_FILE")
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      echo true
      return
    fi
  fi
  echo false
}

is_blur() {
  if hyprctl getoption decoration:blur:enabled 2>/dev/null | grep -q "int: 1"; then
    echo true
  else
    echo false
  fi
}

is_dnd() {
  if [[ -r "$DND_FILE" ]]; then
    jq -r 'if .dnd == true then "true" else "false" end' "$DND_FILE" 2>/dev/null || echo false
  else
    echo false
  fi
}

cmd="${1:-get}"
case "$cmd" in
  get)
    cpu=$(get_cpu)
    mem_total=$(awk '/MemTotal:/ {print $2}' /proc/meminfo)
    mem_avail=$(awk '/MemAvailable:/ {print $2}' /proc/meminfo)
    mem_used=$(( mem_total - mem_avail ))
    ram_pct=$(( mem_total > 0 ? mem_used * 100 / mem_total : 0 ))
    ram_gb=$(awk -v u="$mem_used" 'BEGIN { printf "%.1f", u / 1048576 }')
    temp=$(get_temp)
    profile=$(powerprofilesctl get 2>/dev/null || echo "balanced")
    profile_label="BALANCED"
    case "$profile" in
      power-saver) profile_label="SAVER" ;;
      performance) profile_label="TURBO" ;;
    esac
    uptime_str=$(uptime -p 2>/dev/null | sed -E 's/^up //; s/ hours?/h/g; s/ minutes?/m/g; s/ days?/d/g; s/,//g' || echo "")
    read -r peak_name peak_cpu < <(ps -eo comm,%cpu --sort=-%cpu --no-headers 2>/dev/null | head -n 1 || echo "- 0.0")
    ka=$(is_keepawake)
    blur=$(is_blur)
    dnd=$(is_dnd)
    jq -cn \
      --argjson cpu "$cpu" \
      --argjson ram_pct "$ram_pct" \
      --arg ram_gb "$ram_gb" \
      --argjson temp "$temp" \
      --arg profile "$profile" \
      --arg profile_label "$profile_label" \
      --arg uptime "$uptime_str" \
      --arg peak_name "${peak_name:--}" \
      --arg peak_cpu "${peak_cpu:-0.0}%" \
      --argjson keep_awake "$ka" \
      --argjson blur "$blur" \
      --argjson dnd "$dnd" \
      '{
        cpu: $cpu,
        ram_pct: $ram_pct,
        ram_gb: $ram_gb,
        temp: $temp,
        profile: $profile,
        profile_label: $profile_label,
        uptime: $uptime,
        peak_name: $peak_name,
        peak_cpu: $peak_cpu,
        keep_awake: $keep_awake,
        blur: $blur,
        dnd: $dnd
      }'
    ;;
  profile)
    powerprofilesctl set "${2:-balanced}" >/dev/null 2>&1 || true
    eww update sysinfo="$("$0" get)" >/dev/null 2>&1 || true
    ;;
  toggle-keepawake)
    if [[ "$(is_keepawake)" == "true" ]]; then
      kill "$(< "$KA_PID_FILE")" 2>/dev/null || true
      rm -f "$KA_PID_FILE"
    else
      nohup systemd-inhibit --what=idle --who="eww" --why="Keep awake toggled" sleep infinity >/dev/null 2>&1 &
      echo $! > "$KA_PID_FILE"
    fi
    eww update sysinfo="$("$0" get)" >/dev/null 2>&1 || true
    ;;
  toggle-blur)
    if [[ "$(is_blur)" == "true" ]]; then
      hyprctl eval 'hl.config({ decoration = { blur = { enabled = false } } })' >/dev/null 2>&1 || hyprctl keyword decoration:blur:enabled 0 >/dev/null 2>&1 || true
    else
      hyprctl eval 'hl.config({ decoration = { blur = { enabled = true } } })' >/dev/null 2>&1 || hyprctl keyword decoration:blur:enabled 1 >/dev/null 2>&1 || true
    fi
    eww update sysinfo="$("$0" get)" >/dev/null 2>&1 || true
    ;;
  toggle-dnd)
    mkdir -p "$(dirname "$DND_FILE")"
    cur=$(is_dnd)
    if [[ "$cur" == "true" ]]; then
      printf '{"dnd":false}\n' > "$DND_FILE"
    else
      printf '{"dnd":true}\n' > "$DND_FILE"
    fi
    eww update sysinfo="$("$0" get)" >/dev/null 2>&1 || true
    ;;
esac
