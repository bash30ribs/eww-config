#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
CACHE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
WIFI_CACHE="$CACHE_DIR/eww-wifi-list.json"
WIFI_STATE_CACHE="$CACHE_DIR/eww-wifi-state.json"

eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

build_state_json() {
  local rescan="${1:-no}"
  python3 - "$rescan" "$WIFI_CACHE" <<'PY'
import json, os, re, subprocess, sys, time

rescan = sys.argv[1] if len(sys.argv) > 1 else "no"
cache_path = sys.argv[2] if len(sys.argv) > 2 else "/tmp/eww-wifi-list.json"

def run(args, timeout=8):
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        return r.stdout if r.returncode == 0 else ""
    except Exception:
        return ""

def split_nmcli(line):
    out, cur, esc = [], "", False
    for ch in line:
        if esc:
            cur += ch
            esc = False
        elif ch == "\\":
            esc = True
        elif ch == ":":
            out.append(cur)
            cur = ""
        else:
            cur += ch
    out.append(cur)
    return out

def band_from_freq(freq_str):
    m = re.search(r"(\d+)", freq_str or "")
    if not m:
        return ""
    f = int(m.group(1))
    if f >= 5925:
        return "6G"
    if f >= 4900:
        return "5G"
    if f >= 2400:
        return "2.4G"
    return ""

def short_sec(security="", key_mgmt=""):
    s = (security or "").strip()
    if s and s != "--" and "open" not in s.lower():
        if "WPA3" in s: return "WPA3"
        if "WPA2" in s: return "WPA2"
        if "WPA" in s:  return "WPA"
        if "WEP" in s:  return "WEP"
        if "802.1X" in s: return "802.1X"
        return s.split()[0]
    km = (key_mgmt or "").strip().lower()
    if km == "sae": return "WPA3"
    if km == "wpa-psk": return "WPA2"
    if km == "wpa-eap": return "802.1X"
    if km == "none": return "WEP"
    return ""

def fmt_last_seen(ts):
    if not ts or ts <= 0:
        return "Never"
    diff = int(time.time()) - int(ts)
    if diff < 60:
        return "Just now"
    if diff < 3600:
        return f"{diff // 60}m ago"
    if diff < 86400:
        return f"{diff // 3600}h ago"
    days = diff // 86400
    if days < 30:
        return f"{days}d ago"
    if days < 365:
        return f"{days // 30}mo ago"
    return f"{days // 365}y ago"

def load_saved_profiles():
    active_out = run(["nmcli", "-t", "-f", "UUID,TYPE", "connection", "show", "--active"])
    active_uuids = set()
    for line in active_out.splitlines():
        p = split_nmcli(line.strip())
        if len(p) >= 2 and "802-11-wireless" in p[1]:
            active_uuids.add(p[0].strip())

    all_out = run(["nmcli", "-t", "-f", "UUID,TYPE", "connection", "show"])
    uuids = []
    for line in all_out.splitlines():
        p = split_nmcli(line.strip())
        if len(p) >= 2 and "802-11-wireless" in p[1] and p[0].strip():
            uuids.append(p[0].strip())

    saved = {}
    if not uuids:
        return saved

    # Place key-mgmt LAST so open networks (which omit the 7th line) parse cleanly.
    prof_out = run([
        "nmcli", "-e", "no", "-g",
        "connection.uuid,connection.id,802-11-wireless.ssid,connection.timestamp,connection.autoconnect,802-11-wireless.mode,802-11-wireless-security.key-mgmt",
        "connection", "show", "uuid", *uuids
    ])
    for blk in re.split(r"\n\s*\n", prof_out.strip()):
        if not blk:
            continue
        f = blk.split("\n")
        if len(f) < 6:
            continue
        uuid = f[0].strip()
        name = f[1].strip()
        ssid = f[2]  # do NOT strip: SSIDs may end in spaces
        try:
            ts = int(f[3].strip() or 0)
        except ValueError:
            ts = 0
        autoconnect = (f[4].strip() == "yes")
        mode = f[5].strip().lower()
        key_mgmt = f[6].strip() if len(f) >= 7 else ""

        # Skip hotspot (AP) and adhoc profiles
        if not uuid or not ssid or (mode and mode != "infrastructure"):
            continue

        is_active = uuid in active_uuids
        secured = bool(key_mgmt)
        sec_label = short_sec("", key_mgmt)

        existing = saved.get(ssid)
        if not existing:
            saved[ssid] = {
                "ssid": ssid,
                "uuid": uuid,
                "active_uuid": uuid if is_active else "",
                "name": name,
                "uuids": [uuid],
                "ts": ts,
                "autoconnect": autoconnect,
                "secured": secured,
                "security": sec_label,
                "active": is_active,
            }
        else:
            existing["uuids"].append(uuid)
            if is_active:
                existing["active"] = True
                existing["active_uuid"] = uuid
                existing["uuid"] = uuid
                existing["name"] = name
                existing["ts"] = max(existing["ts"], ts)
                existing["autoconnect"] = autoconnect
                existing["secured"] = secured
                if sec_label:
                    existing["security"] = sec_label
            elif not existing["active"] and ts > existing["ts"]:
                existing["uuid"] = uuid
                existing["name"] = name
                existing["ts"] = ts
                existing["autoconnect"] = autoconnect
                existing["secured"] = secured
                if sec_label:
                    existing["security"] = sec_label
            elif ts > existing["ts"]:
                existing["ts"] = ts
    return saved

def load_scanned_aps(do_rescan):
    scanned = {}
    raw = run(["nmcli", "-t", "-f", "active,ssid,signal,security,freq", "dev", "wifi", "list", "--rescan", do_rescan], timeout=14)
    for line in raw.splitlines():
        w = line.strip()
        if not w:
            continue
        p = split_nmcli(w)
        if len(p) < 3:
            continue
        active = (p[0] == "yes")
        ssid = p[1]
        if not ssid:
            continue
        try:
            sig = int(p[2])
        except ValueError:
            sig = 0
        sec = p[3] if len(p) > 3 else ""
        freq = p[4] if len(p) > 4 else ""
        secured = bool(sec and sec != "--" and "open" not in sec.lower())
        band = band_from_freq(freq)
        sec_label = short_sec(sec, "")
        prev = scanned.get(ssid)
        if not prev:
            scanned[ssid] = {
                "ssid": ssid, "signal": sig, "active": active,
                "secured": secured, "security": sec_label, "band": band, "freq": freq,
            }
        elif (active and not prev["active"]) or (active == prev["active"] and sig > prev["signal"]):
            scanned[ssid] = {
                "ssid": ssid, "signal": sig, "active": active or prev["active"],
                "secured": secured or prev["secured"],
                "security": sec_label or prev["security"],
                "band": band or prev["band"],
                "freq": freq or prev["freq"],
            }
    return scanned

def get_wifi_ip():
    dev_out = run(["nmcli", "-t", "-f", "DEVICE,TYPE,STATE", "device", "status"])
    wifi_dev = ""
    for line in dev_out.splitlines():
        p = split_nmcli(line.strip())
        if len(p) >= 3 and p[1] == "wifi" and p[2].startswith("connected"):
            wifi_dev = p[0]
            break
    args = ["nmcli", "-t", "-f", "IP4.ADDRESS", "dev", "show"]
    if wifi_dev:
        args.append(wifi_dev)
    out = run(args)
    for line in out.splitlines():
        if ":" in line:
            val = line.split(":", 1)[1].strip().split("/")[0]
            if val and val != "127.0.0.1":
                return val
    return ""

radio = run(["nmcli", "radio", "wifi"]).strip()
enabled = (radio == "enabled")

saved_by_ssid = load_saved_profiles()
scanned = {}
scanned_is_live = False
if enabled:
    scanned = load_scanned_aps(rescan)
    if scanned:
        scanned_is_live = True
        try:
            with open(cache_path, "w") as f:
                json.dump(scanned, f)
        except Exception:
            pass
    elif os.path.exists(cache_path):
        try:
            with open(cache_path) as f:
                loaded = json.load(f)
            if isinstance(loaded, dict):
                scanned = loaded
        except Exception:
            pass

known = []
other = []
offline = []

active_ssid = ""
active_sig = 0
active_band = ""
active_sec = ""
active_uuid = ""

# In-range networks split strictly into KNOWN (saved) vs AVAILABLE (unsaved)
if enabled:
    for ssid, ap in scanned.items():
        s = saved_by_ssid.get(ssid)
        # Never trust a cached ap["active"] flag; always derive active state from live NM data.
        is_known = bool((scanned_is_live and ap["active"]) or s)
        is_active = bool(s and s["active"]) or (scanned_is_live and not s and ap["active"])
        item = {
            "ssid": ssid,
            "uuid": (s["active_uuid"] or s["uuid"]) if s else "",
            "signal": ap["signal"],
            "band": ap["band"],
            "security": ap["security"] or (s["security"] if s else ""),
            "active": is_active,
            "secured": bool(ap["secured"] or (s["secured"] if s else False)),
            "saved": is_known,
            "in_range": True,
            "dups": len(s["uuids"]) if s else 0,
            "ts": s["ts"] if s else 0,
            "last_seen": fmt_last_seen(s["ts"]) if s else "",
        }
        if is_active:
            active_ssid = ssid
            active_sig = ap["signal"]
            active_band = ap["band"]
            active_sec = item["security"]
            active_uuid = (s["active_uuid"] or s["uuid"]) if s else ""
        if is_known:
            known.append(item)
        else:
            other.append(item)

# Saved profiles NOT visible in the current scan (plus active hidden networks)
for ssid, s in saved_by_ssid.items():
    if enabled and ssid in scanned:
        continue
    if enabled and s["active"]:
        active_ssid = ssid
        active_sec = s["security"]
        active_uuid = s["active_uuid"] or s["uuid"]
        known.append({
            "ssid": ssid,
            "uuid": s["uuid"],
            "signal": active_sig or 50,
            "band": active_band,
            "security": s["security"],
            "active": True,
            "secured": s["secured"],
            "saved": True,
            "in_range": True,
            "dups": len(s["uuids"]),
            "ts": s["ts"],
            "last_seen": fmt_last_seen(s["ts"]),
        })
    else:
        offline.append({
            "ssid": ssid,
            "uuid": s["uuid"],
            "signal": 0,
            "band": "",
            "security": s["security"],
            "active": False,
            "secured": s["secured"],
            "saved": True,
            "in_range": False,
            "dups": len(s["uuids"]),
            "ts": s["ts"],
            "last_seen": fmt_last_seen(s["ts"]),
        })

known.sort(key=lambda x: (not x["active"], -x["signal"], x["ssid"].lower()))
other.sort(key=lambda x: (-x["signal"], x["ssid"].lower()))
offline.sort(key=lambda x: (-x["ts"], x["ssid"].lower()))

for i, item in enumerate(other):
    item["idx"] = i

ip_addr = get_wifi_ip() if active_ssid else ""
dns_provider = "DHCP"
try:
    dns_out = run(["qdeck-dns"], timeout=2).strip()
    if dns_out:
        dns_provider = dns_out
except Exception:
    pass

if not enabled:
    icon = "󰤭"
    sub = "Off"
elif not active_ssid:
    icon = "󰤯"
    sub = "Not connected"
else:
    if active_sig >= 75:   icon = "󰤨"
    elif active_sig >= 50: icon = "󰤥"
    elif active_sig >= 25: icon = "󰤢"
    else:                  icon = "󰤟"
    parts = [active_ssid]
    if active_sig > 0:
        parts.append(f"{active_sig}%")
    if active_band:
        parts.append(active_band)
    if ip_addr:
        parts.append(ip_addr)
    sub = " · ".join(parts)

payload = {
    "enabled": enabled,
    "connected": bool(active_ssid),
    "ssid": active_ssid,
    "uuid": active_uuid,
    "signal": active_sig,
    "band": active_band,
    "security": active_sec,
    "ip": ip_addr,
    "dns": dns_provider,
    "icon": icon,
    "sub": sub,
    "known_count": len(known),
    "other_count": len(other),
    "offline_count": len(offline),
    "known_networks": known,
    "other_networks": other,
    "offline_networks": offline,
    "networks": known + other,
}
try:
    with open(os.path.join(os.path.dirname(cache_path), "eww-wifi-state.json"), "w") as f:
        json.dump(payload, f)
except Exception:
    pass
print(json.dumps(payload))
PY
}

get_state() {
  build_state_json "${1:-no}"
}

refresh_cache_and_push() {
  local rescan="${1:-no}"
  local res
  res=$(build_state_json "$rescan")
  eww_cmd update network="$res"
}

find_saved_uuids_by_ssid() {
  local target_ssid="$1"
  python3 - "$target_ssid" <<'PY'
import re, subprocess, sys
target = sys.argv[1]
def run(args):
    r = subprocess.run(args, capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else ""
def split_nmcli(line):
    out, cur, esc = [], "", False
    for ch in line:
        if esc: cur += ch; esc = False
        elif ch == "\\": esc = True
        elif ch == ":": out.append(cur); cur = ""
        else: cur += ch
    out.append(cur)
    return out
all_out = run(["nmcli", "-t", "-f", "UUID,TYPE", "connection", "show"])
uuids = [split_nmcli(l.strip())[0].strip() for l in all_out.splitlines() if len(split_nmcli(l.strip())) >= 2 and "802-11-wireless" in split_nmcli(l.strip())[1]]
if not uuids:
    sys.exit(0)
active_out = run(["nmcli", "-t", "-f", "UUID,TYPE", "connection", "show", "--active"])
active_set = {split_nmcli(l.strip())[0].strip() for l in active_out.splitlines() if len(split_nmcli(l.strip())) >= 2 and "802-11-wireless" in split_nmcli(l.strip())[1]}
prof = run(["nmcli", "-e", "no", "-g", "connection.uuid,802-11-wireless.ssid,connection.timestamp,802-11-wireless.mode", "connection", "show", "uuid", *uuids])
matches = []
for blk in re.split(r"\n\s*\n", prof.strip()):
    f = blk.split("\n")
    if len(f) < 4:
        continue
    u, s, ts_s, mode = f[0].strip(), f[1], f[2].strip(), f[3].strip().lower()
    if s == target and (not mode or mode == "infrastructure"):
        try: ts = int(ts_s or 0)
        except ValueError: ts = 0
        matches.append((u in active_set, ts, u))
matches.sort(reverse=True)
for _, _, u in matches:
    print(u)
PY
}

parse_error() {
  local raw="$1" used_pw="$2"
  local lower="${raw,,}"
  if [[ "$lower" == *"secrets were required"* || "$lower" == *"no secret provided"* || "$lower" == *"bad password"* || "$lower" == *"wrong password"* || ( "$lower" == *"psk"* && "$lower" == *"required"* ) ]]; then
    if [[ "$used_pw" == "1" ]]; then
      echo "AUTH:Wrong password — try again"
    else
      echo "AUTH:Password required"
    fi
  elif [[ "$lower" == *"association took too long"* || "$lower" == *"timed out"* || "$lower" == *"timeout"* ]]; then
    echo "ERR:Connection timed out"
  elif [[ "$lower" == *"no network with ssid"* || "$lower" == *"not found"* ]]; then
    echo "ERR:Network not in range"
  elif [[ "$lower" == *"not authorized"* || "$lower" == *"insufficient privileges"* ]]; then
    echo "ERR:Not authorized"
  else
    echo "ERR:Connection failed"
  fi
}

do_connect() {
  local ssid="$1" pw="${2:-}"
  [[ -z "$ssid" ]] && return 0

  eww_cmd update wifi_connecting="$ssid" wifi_error=""

  local saved_uuids=()
  while IFS= read -r u; do
    [[ -n "$u" ]] && saved_uuids+=("$u")
  done < <(find_saved_uuids_by_ssid "$ssid")

  local err_out="" rc=0 used_pw=0 is_saved=false
  (( ${#saved_uuids[@]} > 0 )) && is_saved=true
  [[ -n "$pw" ]] && used_pw=1

  if [[ "$is_saved" == "true" && -z "$pw" ]]; then
    # Reconnect by exact newest saved profile UUID — never prompts or duplicates
    if ! err_out=$(timeout 25 nmcli connection up uuid "${saved_uuids[0]}" 2>&1); then
      rc=$?
    fi
  elif [[ "$is_saved" == "true" && -n "$pw" ]]; then
    # Update existing profile password in place instead of spawning "<SSID> 1/2"
    if timeout 10 nmcli connection modify uuid "${saved_uuids[0]}" \
        802-11-wireless-security.key-mgmt wpa-psk \
        802-11-wireless-security.psk "$pw" >/dev/null 2>&1; then
      if ! err_out=$(timeout 25 nmcli connection up uuid "${saved_uuids[0]}" 2>&1); then
        rc=$?
      fi
    else
      if ! err_out=$(timeout 25 nmcli dev wifi connect "$ssid" password "$pw" 2>&1); then
        rc=$?
      fi
    fi
  else
    if [[ -n "$pw" ]]; then
      if ! err_out=$(timeout 25 nmcli dev wifi connect "$ssid" password "$pw" 2>&1); then
        rc=$?
      fi
    else
      if ! err_out=$(timeout 25 nmcli dev wifi connect "$ssid" 2>&1); then
        rc=$?
      fi
    fi
  fi

  if (( rc == 0 )); then
    eww_cmd update wifi_connecting="" wifi_selected="" wifi_pass="" wifi_error="" wifi_update=false
    "$HOME/.config/eww/scripts/osd.sh" show "󰤨" "Connected: $ssid" -1 >/dev/null 2>&1 &
  else
    local parsed kind msg
    parsed=$(parse_error "$err_out" "$used_pw")
    kind="${parsed%%:*}"
    msg="${parsed#*:}"
    if [[ "$kind" == "AUTH" ]]; then
      eww_cmd update wifi_connecting="" wifi_selected="$ssid" wifi_pass="" wifi_update="$is_saved" wifi_error="$msg"
    else
      eww_cmd update wifi_connecting="" wifi_error="$msg"
    fi
  fi

  refresh_cache_and_push no
}

cmd="${1:-get}"
case "$cmd" in
  get) get_state no ;;
  listen)
    last_out=$(get_state no)
    printf '%s\n' "$last_out"
    if command -v nmcli >/dev/null 2>&1; then
      exec 3< <(exec nmcli monitor 2>/dev/null)
      MON_PID=$!
      trap 'kill "$MON_PID" 2>/dev/null || true' EXIT TERM INT
      matched_pattern() {
        case "$1" in
          *"connected"*|*"disconnected"*|*"unavailable"*|*"enabled"*|*"disabled"*|*"primary"*|*"connectivity"*|*"using connection"*)
            return 0 ;;
          *)
            return 1 ;;
        esac
      }
      while read -r line <&3; do
        if matched_pattern "$line"; then
          # Coalesce rapid state-transition bursts without dropping the final event.
          deadline_ms=$(( $(date +%s%3N) + 350 ))
          while true; do
            rem_ms=$(( deadline_ms - $(date +%s%3N) ))
            (( rem_ms <= 0 )) && break
            printf -v rem_s '%d.%03d' $(( rem_ms / 1000 )) $(( rem_ms % 1000 ))
            read -r -t "$rem_s" _next <&3 || break
          done
          cur_out=$(get_state no)
          if [[ "$cur_out" != "$last_out" ]]; then
            last_out="$cur_out"
            printf '%s\n' "$cur_out"
          fi
        fi
      done
    else
      while true; do
        sleep 6
        cur_out=$(get_state no)
        if [[ "$cur_out" != "$last_out" ]]; then
          last_out="$cur_out"
          printf '%s\n' "$cur_out"
        fi
      done
    fi
    ;;
  scan)
    eww_cmd update net_scanning=true
    res=$(get_state yes)
    eww_cmd update network="$res" net_scanning=false
    ;;
  toggle)
    if [[ "$(nmcli radio wifi 2>/dev/null || echo disabled)" == "enabled" ]]; then
      nmcli radio wifi off >/dev/null 2>&1 || true
      eww_cmd update wifi_selected="" wifi_pass="" wifi_error="" wifi_connecting="" wifi_update=false
    else
      nmcli radio wifi on >/dev/null 2>&1 || true
      sleep 0.6
      refresh_cache_and_push yes
      exit 0
    fi
    refresh_cache_and_push no
    ;;
  connect)
    do_connect "${2:-}" "${3:-}"
    ;;
  connect-uuid)
    target_uuid="${2:-}"
    if [[ -n "$target_uuid" ]]; then
      target_ssid=$(nmcli -e no -g 802-11-wireless.ssid connection show uuid "$target_uuid" 2>/dev/null || echo "")
      if [[ -n "$target_ssid" ]]; then
        do_connect "$target_ssid" ""
      fi
    fi
    ;;
  select-other)
    # Index-based click handler — immune to special chars/quotes in SSIDs
    idx="${2:-}"
    if [[ "$idx" =~ ^[0-9]+$ && -r "$WIFI_STATE_CACHE" ]]; then
      IFS=$'\x1f' read -r real_ssid real_saved real_sec < <(python3 - "$WIFI_STATE_CACHE" "$idx" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
i = int(sys.argv[2])
arr = d.get("other_networks") or []
if 0 <= i < len(arr):
    it = arr[i]
    sys.stdout.write(f"{it.get('ssid', '')}\x1f{str(bool(it.get('saved'))).lower()}\x1f{str(bool(it.get('secured'))).lower()}\n")
PY
      )
      if [[ -n "${real_ssid:-}" ]]; then
        if [[ "$real_saved" == "true" || "$real_sec" == "false" ]]; then
          do_connect "$real_ssid" ""
        else
          eww_cmd update wifi_selected="$real_ssid" wifi_pass="" wifi_error="" wifi_update=false
        fi
      fi
    fi
    ;;
  submit-pw)
    # Reads wifi_selected & wifi_pass directly from Eww — immune to quotes/special chars in passwords
    sel=$(timeout 1 eww --config "$EWW_CFG" --no-daemonize get wifi_selected 2>/dev/null || echo "")
    pw=$(timeout 1 eww --config "$EWW_CFG" --no-daemonize get wifi_pass 2>/dev/null || echo "")
    if [[ -n "$sel" ]]; then
      do_connect "$sel" "$pw"
    fi
    ;;
  select)
    # Smart row click: saved or open connects immediately; only unsaved+secured asks password
    ssid="${2:-}"
    saved="${3:-false}"
    secured="${4:-true}"
    if [[ -z "$ssid" ]]; then
      exit 0
    fi
    if [[ "$saved" == "true" || "$secured" == "false" ]]; then
      do_connect "$ssid" ""
    else
      eww_cmd update wifi_selected="$ssid" wifi_pass="" wifi_error="" wifi_update=false
    fi
    ;;
  disconnect)
    target="${2:-}"
    if [[ -n "$target" ]]; then
      if [[ "$target" =~ ^[0-9a-fA-F-]{36}$ ]]; then
        nmcli connection down uuid "$target" >/dev/null 2>&1 || true
      else
        while IFS= read -r u; do
          [[ -n "$u" ]] && nmcli connection down uuid "$u" >/dev/null 2>&1 || true
        done < <(find_saved_uuids_by_ssid "$target")
      fi
    fi
    refresh_cache_and_push no
    ;;
  forget)
    target="${2:-}"
    if [[ -n "$target" ]]; then
      if [[ "$target" =~ ^[0-9a-fA-F-]{36}$ ]]; then
        # Resolve SSID so ALL duplicate profiles for the same network are removed
        resolved_ssid=$(nmcli -e no -g 802-11-wireless.ssid connection show uuid "$target" 2>/dev/null || echo "")
        if [[ -n "$resolved_ssid" ]]; then
          all_u=()
          while IFS= read -r u; do
            [[ -n "$u" ]] && all_u+=("$u")
          done < <(find_saved_uuids_by_ssid "$resolved_ssid")
          (( ${#all_u[@]} > 0 )) && nmcli connection delete uuid "${all_u[@]}" >/dev/null 2>&1 || true
        else
          nmcli connection delete uuid "$target" >/dev/null 2>&1 || true
        fi
      else
        all_u=()
        while IFS= read -r u; do
          [[ -n "$u" ]] && all_u+=("$u")
        done < <(find_saved_uuids_by_ssid "$target")
        if (( ${#all_u[@]} > 0 )); then
          nmcli connection delete uuid "${all_u[@]}" >/dev/null 2>&1 || true
        else
          nmcli connection delete id "$target" >/dev/null 2>&1 || true
        fi
      fi
    fi
    eww_cmd update wifi_selected="" wifi_pass="" wifi_error="" wifi_update=false
    refresh_cache_and_push no
    ;;
  cancel-pw)
    eww_cmd update wifi_selected="" wifi_pass="" wifi_error="" wifi_update=false
    ;;
  toggle-offline)
    cur=$(timeout 1 eww --config "$EWW_CFG" --no-daemonize get wifi_offline_open 2>/dev/null || echo "true")
    if [[ "$cur" == "true" ]]; then
      eww_cmd update wifi_offline_open=false
    else
      eww_cmd update wifi_offline_open=true
    fi
    ;;
  dns)
    prov="${2:-DHCP}"
    if command -v qdeck-dns >/dev/null 2>&1; then
      qdeck-dns "$prov" >/dev/null 2>&1 || true
      "$HOME/.config/eww/scripts/osd.sh" show "󰇖" "DNS: $prov" -1 >/dev/null 2>&1 &
    fi
    refresh_cache_and_push no
    ;;
  toggle-qr)
    cur_qr=$(timeout 1 eww --config "$EWW_CFG" --no-daemonize get wifi_qr_open 2>/dev/null || echo "false")
    if [[ "$cur_qr" == "true" ]]; then
      eww_cmd update wifi_qr_open=false wifi_qr_path=""
      exit 0
    fi
    if ! command -v qrencode >/dev/null 2>&1; then
      eww_cmd update wifi_error="qrencode not installed"
      exit 0
    fi
    qr_file="$CACHE_DIR/eww-wifi-qr.png"
    qr_info=$(python3 - <<'PY'
import json, os, subprocess
st_path = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "eww-wifi-state.json")
try:
    st = json.load(open(st_path))
except Exception:
    st = {}
ssid = st.get("ssid") or ""
uuid = st.get("uuid") or ""
sec = st.get("security") or ""
if not ssid:
    print("")
    raise SystemExit(0)
psk = ""
if uuid:
    try:
        psk = subprocess.check_output(
            ["nmcli", "-s", "-e", "no", "-g", "802-11-wireless-security.psk", "connection", "show", "uuid", uuid],
            text=True, timeout=2.0
        ).strip()
    except Exception:
        psk = ""
def esc(s):
    for ch in ("\\", ";", ",", ":", '"'):
        s = s.replace(ch, "\\" + ch)
    return s
t = "nopass" if not psk else ("WEP" if "WEP" in sec else "WPA")
print(f"WIFI:T:{t};S:{esc(ssid)};P:{esc(psk)};;")
PY
    )
    if [[ -n "$qr_info" ]]; then
      qrencode -t PNG -l M -s 5 -m 2 -o "$qr_file" "$qr_info" >/dev/null 2>&1 || true
      if [[ -s "$qr_file" ]]; then
        eww_cmd update wifi_qr_path="$qr_file" wifi_qr_open=true
      fi
    fi
    ;;
esac
