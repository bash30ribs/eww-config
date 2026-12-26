#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
CPU_STATE="$STATE_DIR/eww-cpu-prev.json"
KA_PID_FILE="$STATE_DIR/eww-keepawake.pid"
LISTEN_PID_FILE="$STATE_DIR/eww-sysinfo-listen.pid"
NIGHTLIGHT_SHADER="$HOME/.config/hypr/shaders/nightlight.glsl"
NIGHTLIGHT_FILE="$STATE_DIR/eww-nightlight"
DND_FILE="$HOME/.local/state/eww/notifications.json"
LEGACY_DND_FILE="$HOME/.local/state/quickshell/notifications.json"
if [[ ! -e "$DND_FILE" && -r "$LEGACY_DND_FILE" ]]; then
  mkdir -p "$(dirname "$DND_FILE")"
  cp -f "$LEGACY_DND_FILE" "$DND_FILE" 2>/dev/null || true
fi

get_cpu_and_peak() {
  python3 - "$CPU_STATE" <<'PY'
import json, os, sys, tempfile

state_path = sys.argv[1]

with open("/proc/stat", "r", encoding="utf-8") as f:
    parts = [int(x) for x in f.readline().split()[1:]]
total = sum(parts)
idle = parts[3] + (parts[4] if len(parts) > 4 else 0)
busy = total - idle

cur_procs = {}
for name in os.listdir("/proc"):
    if not name.isdigit():
        continue
    try:
        with open(f"/proc/{name}/stat", "r", encoding="utf-8") as f:
            s = f.read()
        lp = s.find("(")
        rp = s.rfind(")")
        if lp == -1 or rp == -1:
            continue
        comm = s[lp + 1 : rp]
        fields = s[rp + 2 :].split()
        # fields[11]=utime, fields[12]=stime (1-based indices 14,15 in proc manpage)
        ticks = int(fields[11]) + int(fields[12])
        cur_procs[name] = [comm, ticks]
    except Exception:
        continue

prev = {}
if os.path.isfile(state_path):
    try:
        with open(state_path, "r", encoding="utf-8") as f:
            prev = json.load(f)
    except Exception:
        prev = {}

cpu_pct = 0
peak_name = "-"
peak_pct = 0.0

p_total = int(prev.get("total", 0) or 0)
p_busy = int(prev.get("busy", 0) or 0)
p_procs = prev.get("procs") or {}

dt = total - p_total
db = busy - p_busy
if p_total > 0 and dt > 0:
    cpu_pct = max(0, min(100, round(db * 100 / dt)))
    best_delta = 0
    for pid, (comm, ticks) in cur_procs.items():
        if pid in p_procs and p_procs[pid][0] == comm:
            d = ticks - int(p_procs[pid][1])
            if d > best_delta:
                best_delta = d
                peak_name = comm
    if best_delta > 0:
        peak_pct = min(100.0, best_delta * 100.0 / dt)

# Atomic state write
try:
    d = os.path.dirname(state_path) or "/tmp"
    fd, tmp = tempfile.mkstemp(prefix=".eww-cpu-", dir=d)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump({"total": total, "busy": busy, "procs": cur_procs}, f)
    os.replace(tmp, state_path)
except Exception:
    pass

print(json.dumps({
    "cpu": cpu_pct,
    "peak_name": peak_name,
    "peak_cpu": f"{peak_pct:.1f}%",
}))
PY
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
  if hyprctl getoption decoration:blur:enabled 2>/dev/null | grep -qE "int: 1|bool: true"; then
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

is_nightlight() {
  local sh
  sh=$(hyprctl getoption decoration:screen_shader 2>/dev/null | awk -F'str: ' 'NF>1{print $2; exit}' || echo "")
  if [[ -n "$sh" && "$sh" != "[[EMPTY]]" && "$sh" != *"[EMPTY]"* ]]; then
    echo true
  else
    echo false
  fi
}

get_hw_extras() {
  local gpu_t=0 fan_lbl="Passive"
  for h in /sys/class/hwmon/hwmon*; do
    [[ -r "$h/name" ]] || continue
    if [[ "$(< "$h/name")" == "acer" ]]; then
      if [[ -r "$h/temp2_input" ]]; then
        gpu_t=$(( $(< "$h/temp2_input") / 1000 ))
      fi
      local f1=0 f2=0
      [[ -r "$h/fan1_input" ]] && f1=$(< "$h/fan1_input")
      [[ -r "$h/fan2_input" ]] && f2=$(< "$h/fan2_input")
      if (( f1 > 0 || f2 > 0 )); then
        fan_lbl="${f1} · ${f2} RPM"
      fi
      break
    fi
  done
  printf '%s\t%s\n' "$gpu_t" "$fan_lbl"
}

notify_refresh() {
  if [[ -r "$LISTEN_PID_FILE" ]]; then
    local lpid=""
    IFS= read -r lpid < "$LISTEN_PID_FILE" || true
    if [[ "$lpid" =~ ^[0-9]+$ ]] && kill -USR1 "$lpid" 2>/dev/null; then
      return 0
    fi
  fi
  eww_cmd update sysinfo="$("$0" get)"
}

cmd="${1:-get}"
case "$cmd" in
  refresh)
    notify_refresh
    ;;
  listen)
    # Single persistent Python loop: scans /proc/[pid]/stat only when popup_cc is open
    # Supports SIGUSR1 for instant, sparkline-preserving refreshes on CC toggles/open
    CC_OPEN_FLAG="$STATE_DIR/eww-cc-open"
    exec python3 - "$CPU_STATE" "$KA_PID_FILE" "$DND_FILE" "$CC_OPEN_FLAG" "$LISTEN_PID_FILE" <<'PY'
import glob, json, os, signal, subprocess, sys, threading, time

cpu_state_path, ka_pid_file, dnd_file, cc_open_flag, listen_pid_file = sys.argv[1:6]
try:
    with open(listen_pid_file, "w", encoding="utf-8") as f:
        f.write(str(os.getpid()))
except Exception:
    pass

wake_ev = threading.Event()
def _on_usr1(*_):
    wake_ev.set()
signal.signal(signal.SIGUSR1, _on_usr1)

def _cleanup(*_):
    try:
        if os.path.isfile(listen_pid_file) and open(listen_pid_file).read().strip() == str(os.getpid()):
            os.remove(listen_pid_file)
    except Exception:
        pass
    sys.exit(0)
signal.signal(signal.SIGTERM, _cleanup)
signal.signal(signal.SIGINT, _cleanup)

prev_total = 0
prev_busy = 0
prev_procs = {}
last_peak_name = "-"
last_peak_cpu = "0.0%"

def read_cpu(scan_procs):
    global prev_total, prev_busy, prev_procs, last_peak_name, last_peak_cpu
    with open("/proc/stat", "r", encoding="utf-8") as f:
        parts = [int(x) for x in f.readline().split()[1:]]
    total = sum(parts)
    idle = parts[3] + (parts[4] if len(parts) > 4 else 0)
    busy = total - idle
    cpu_pct = 0
    dt, db = total - prev_total, busy - prev_busy
    if prev_total > 0 and dt > 0:
        cpu_pct = max(0, min(100, round(db * 100 / dt)))
    prev_total, prev_busy = total, busy

    if not scan_procs:
        return cpu_pct, last_peak_name, last_peak_cpu

    cur_procs = {}
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        try:
            with open(f"/proc/{name}/stat", "r", encoding="utf-8") as f:
                s = f.read()
            lp, rp = s.find("("), s.rfind(")")
            if lp == -1 or rp == -1:
                continue
            comm = s[lp + 1 : rp]
            fields = s[rp + 2 :].split()
            cur_procs[name] = (comm, int(fields[11]) + int(fields[12]))
        except Exception:
            continue
    if prev_procs and dt > 0:
        best = 0
        pk_name = "-"
        for pid, (comm, ticks) in cur_procs.items():
            old = prev_procs.get(pid)
            if old and old[0] == comm:
                d = ticks - old[1]
                if d > best:
                    best = d
                    pk_name = comm
        pk_pct = min(100.0, best * 100.0 / dt) if best > 0 else 0.0
        last_peak_name, last_peak_cpu = pk_name, f"{pk_pct:.1f}%"
    prev_procs = cur_procs
    return cpu_pct, last_peak_name, last_peak_cpu

def read_mem():
    mt = ma = 0
    with open("/proc/meminfo", "r", encoding="utf-8") as f:
        for line in f:
            if line.startswith("MemTotal:"):
                mt = int(line.split()[1])
            elif line.startswith("MemAvailable:"):
                ma = int(line.split()[1])
            if mt and ma:
                break
    used = max(0, mt - ma)
    pct = (used * 100 // mt) if mt > 0 else 0
    return pct, f"{used / 1048576:.1f}"

def read_temp():
    fallback = 0
    for tz in sorted(glob.glob("/sys/class/thermal/thermal_zone*")):
        try:
            with open(os.path.join(tz, "type"), "r") as f:
                tname = f.read().strip()
            with open(os.path.join(tz, "temp"), "r") as f:
                val = int(f.read().strip()) // 1000
            if tname == "x86_pkg_temp":
                return val
            if fallback == 0 and val > 0:
                fallback = val
        except Exception:
            continue
    return fallback

def read_hw_extras():
    gpu_t, fan_lbl = 0, "Passive"
    for hw in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
        try:
            with open(os.path.join(hw, "name"), "r") as f:
                if f.read().strip() != "acer":
                    continue
            t2p = os.path.join(hw, "temp2_input")
            if os.path.isfile(t2p):
                gpu_t = int(open(t2p).read().strip()) // 1000
            f1 = int(open(os.path.join(hw, "fan1_input")).read().strip()) if os.path.isfile(os.path.join(hw, "fan1_input")) else 0
            f2 = int(open(os.path.join(hw, "fan2_input")).read().strip()) if os.path.isfile(os.path.join(hw, "fan2_input")) else 0
            if f1 > 0 or f2 > 0:
                fan_lbl = f"{f1} · {f2} RPM"
            break
        except Exception:
            continue
    return gpu_t, fan_lbl

def read_uptime():
    try:
        with open("/proc/uptime", "r") as f:
            secs = int(float(f.read().split()[0]))
        d, rem = divmod(secs, 86400)
        h, rem = divmod(rem, 3600)
        m = rem // 60
        parts = []
        if d: parts.append(f"{d}d")
        if h: parts.append(f"{h}h")
        if m or not parts: parts.append(f"{m}m")
        return " ".join(parts)
    except Exception:
        return ""

def run_cmd(args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=1.5).stdout.strip()
    except Exception:
        return ""

def is_ka():
    try:
        with open(ka_pid_file) as f:
            pid = int(f.read().strip())
        os.kill(pid, 0)
        return True
    except Exception:
        return False

def is_dnd():
    try:
        with open(dnd_file) as f:
            return bool(json.load(f).get("dnd") is True)
    except Exception:
        return False

# Refresh slower external states only when popup_cc is open, signaled, or every ~20s
cached_profile, cached_blur, cached_nl = "balanced", True, False
BLOCKS = "▁▂▃▄▅▆▇█"
cpu_hist = []
tick = 0
while True:
    forced = wake_ev.is_set()
    wake_ev.clear()
    cc_open = os.path.exists(cc_open_flag)
    cpu, pk_name, pk_cpu = read_cpu(cc_open or forced)
    if not forced or not cpu_hist:
        cpu_hist.append(cpu)
        if len(cpu_hist) > 14:
            cpu_hist = cpu_hist[-14:]
    spark = "".join(BLOCKS[min(7, max(0, int(v * 7 / 100)))] for v in cpu_hist)
    ram_pct, ram_gb = read_mem()
    temp = read_temp()
    gpu_temp, fan_label = read_hw_extras() if (cc_open or forced or tick % 5 == 0) else (0, "Passive")
    if not (cc_open or forced or tick % 5 == 0) and 'last_hw' in locals():
        gpu_temp, fan_label = last_hw
    last_hw = (gpu_temp, fan_label)
    if cc_open or forced or tick % 10 == 0:
        p = run_cmd(["powerprofilesctl", "get"]) or "balanced"
        cached_profile = p
        b = run_cmd(["hyprctl", "getoption", "decoration:blur:enabled"])
        cached_blur = ("int: 1" in b or "bool: true" in b)
        nl_out = run_cmd(["hyprctl", "getoption", "decoration:screen_shader"])
        cached_nl = ("str:" in nl_out and "[[EMPTY]]" not in nl_out and "[EMPTY]" not in nl_out and "str: \n" not in nl_out and not nl_out.splitlines()[0].endswith("str:"))
    plabel = "SAVER" if cached_profile == "power-saver" else ("TURBO" if cached_profile == "performance" else "BALANCED")
    print(json.dumps({
        "cpu": cpu,
        "spark": spark,
        "ram_pct": ram_pct,
        "ram_gb": ram_gb,
        "temp": temp,
        "gpu_temp": gpu_temp,
        "fan_label": fan_label,
        "profile": cached_profile,
        "profile_label": plabel,
        "uptime": read_uptime(),
        "peak_name": pk_name,
        "peak_cpu": pk_cpu,
        "keep_awake": is_ka(),
        "blur": cached_blur,
        "night_light": cached_nl,
        "dnd": is_dnd(),
    }), flush=True)
    tick += 1
    wake_ev.wait(2.0)
PY
    ;;
  get)
    cpu_json=$(get_cpu_and_peak)
    cpu=$(jq -r '.cpu' <<< "$cpu_json")
    peak_name=$(jq -r '.peak_name' <<< "$cpu_json")
    peak_cpu=$(jq -r '.peak_cpu' <<< "$cpu_json")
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
    ka=$(is_keepawake)
    blur=$(is_blur)
    nl=$(is_nightlight)
    dnd=$(is_dnd)
    IFS=$'\t' read -r gpu_t fan_lbl < <(get_hw_extras)
    jq -cn \
      --argjson cpu "$cpu" \
      --arg spark "" \
      --argjson ram_pct "$ram_pct" \
      --arg ram_gb "$ram_gb" \
      --argjson temp "$temp" \
      --argjson gpu_temp "$gpu_t" \
      --arg fan_label "$fan_lbl" \
      --arg profile "$profile" \
      --arg profile_label "$profile_label" \
      --arg uptime "$uptime_str" \
      --arg peak_name "${peak_name:--}" \
      --arg peak_cpu "${peak_cpu:-0.0%}" \
      --argjson keep_awake "$ka" \
      --argjson blur "$blur" \
      --argjson night_light "$nl" \
      --argjson dnd "$dnd" \
      '{
        cpu: $cpu,
        spark: $spark,
        ram_pct: $ram_pct,
        ram_gb: $ram_gb,
        temp: $temp,
        gpu_temp: $gpu_temp,
        fan_label: $fan_label,
        profile: $profile,
        profile_label: $profile_label,
        uptime: $uptime,
        peak_name: $peak_name,
        peak_cpu: $peak_cpu,
        keep_awake: $keep_awake,
        blur: $blur,
        night_light: $night_light,
        dnd: $dnd
      }'
    ;;
  profile)
    target="${2:-balanced}"
    powerprofilesctl set "$target" >/dev/null 2>&1 || true
    pl="Balanced"
    [[ "$target" == "power-saver" ]] && pl="Saver"
    [[ "$target" == "performance" ]] && pl="Turbo"
    "$HOME/.config/eww/scripts/osd.sh" show "󰓅" "$pl" -1 >/dev/null 2>&1 &
    notify_refresh
    ;;
  toggle-turbo)
    cur=$(powerprofilesctl get 2>/dev/null || echo "balanced")
    if [[ "$cur" == "performance" ]]; then
      next="balanced"; pl="Balanced"
    else
      next="performance"; pl="Turbo"
    fi
    powerprofilesctl set "$next" >/dev/null 2>&1 || true
    "$HOME/.config/eww/scripts/osd.sh" show "󰓅" "$pl" -1 >/dev/null 2>&1 &
    notify_refresh
    ;;
  cycle-profile)
    dir="${2:-next}"
    cur=$(powerprofilesctl get 2>/dev/null || echo "balanced")
    if [[ "$dir" == "next" ]]; then
      case "$cur" in
        power-saver) next="balanced"; pl="Balanced" ;;
        balanced)    next="performance"; pl="Turbo" ;;
        *)           next="power-saver"; pl="Saver" ;;
      esac
    else
      case "$cur" in
        performance) next="balanced"; pl="Balanced" ;;
        balanced)    next="power-saver"; pl="Saver" ;;
        *)           next="performance"; pl="Turbo" ;;
      esac
    fi
    powerprofilesctl set "$next" >/dev/null 2>&1 || true
    "$HOME/.config/eww/scripts/osd.sh" show "󰓅" "$pl" -1 >/dev/null 2>&1 &
    notify_refresh
    ;;
  toggle-keepawake)
    if [[ "$(is_keepawake)" == "true" ]]; then
      kill "$(< "$KA_PID_FILE")" 2>/dev/null || true
      rm -f "$KA_PID_FILE"
      "$HOME/.config/eww/scripts/osd.sh" show "󰒲" "Sleep On" -1 >/dev/null 2>&1 &
    else
      nohup systemd-inhibit --what=idle --who="eww" --why="Keep awake toggled" sleep infinity >/dev/null 2>&1 &
      echo $! > "$KA_PID_FILE"
      "$HOME/.config/eww/scripts/osd.sh" show "󰅶" "Keep Awake" -1 >/dev/null 2>&1 &
    fi
    notify_refresh
    ;;
  toggle-blur)
    if [[ "$(is_blur)" == "true" ]]; then
      hyprctl eval 'hl.config({ decoration = { blur = { enabled = false } } })' >/dev/null 2>&1 || hyprctl keyword decoration:blur:enabled 0 >/dev/null 2>&1 || true
      "$HOME/.config/eww/scripts/osd.sh" show "󰂵" "Blur Off" -1 >/dev/null 2>&1 &
    else
      hyprctl eval 'hl.config({ decoration = { blur = { enabled = true } } })' >/dev/null 2>&1 || hyprctl keyword decoration:blur:enabled 1 >/dev/null 2>&1 || true
      "$HOME/.config/eww/scripts/osd.sh" show "󰂵" "Blur On" -1 >/dev/null 2>&1 &
    fi
    notify_refresh
    ;;
  toggle-nightlight)
    if [[ "$(is_nightlight)" == "true" ]]; then
      hyprctl eval 'hl.config({ decoration = { screen_shader = "" } })' >/dev/null 2>&1 || true
      rm -f "$NIGHTLIGHT_FILE"
      "$HOME/.config/eww/scripts/osd.sh" show "󰖨" "Night Light Off" -1 >/dev/null 2>&1 &
    elif [[ -r "$NIGHTLIGHT_SHADER" ]]; then
      hyprctl eval "hl.config({ decoration = { screen_shader = \"$NIGHTLIGHT_SHADER\" } })" >/dev/null 2>&1 || true
      echo 1 > "$NIGHTLIGHT_FILE"
      "$HOME/.config/eww/scripts/osd.sh" show "󰌵" "Night Light On" -1 >/dev/null 2>&1 &
    fi
    notify_refresh
    ;;
  toggle-dnd)
    mkdir -p "$(dirname "$DND_FILE")"
    cur=$(is_dnd)
    if [[ "$cur" == "true" ]]; then
      printf '{"dnd":false}\n' > "$DND_FILE"
      "$HOME/.config/eww/scripts/osd.sh" show "󰂚" "Alerts On" -1 >/dev/null 2>&1 &
    else
      printf '{"dnd":true}\n' > "$DND_FILE"
      "$HOME/.config/eww/scripts/osd.sh" show "󰂛" "DND On" -1 >/dev/null 2>&1 &
    fi
    notify_refresh
    ;;
esac
