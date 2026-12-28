#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
THEMES_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/themes"
THUMB_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/eww/thumbs"
STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
PM_TAB_FILE="$STATE_DIR/eww-pm-tab"
PM_SEL_FILE="$STATE_DIR/eww-pm-sel"
PM_OFF_FILE="$STATE_DIR/eww-pm-off"
PM_THEMES_CACHE="$STATE_DIR/eww-pm-themes.json"
PM_WPS_CACHE="$STATE_DIR/eww-pm-wallpapers.json"
PM_THEMES_VIS="$STATE_DIR/eww-pm-themes-vis.json"
PM_WPS_VIS="$STATE_DIR/eww-pm-wallpapers-vis.json"
PM_LAUNCHING_FLAG="$STATE_DIR/eww-pm-launching"
PM_VIEW_SIZE=5

eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

annotate_and_save() {
  local cache_file="$1" json_in="$2" initial_sel="${3:-auto}" kind="${4:-wallpaper}"
  python3 - "$cache_file" "$PM_SEL_FILE" "$PM_OFF_FILE" "$PM_VIEW_SIZE" "$initial_sel" "$kind" <<'PY' "$json_in"
import json, sys
cache_file, sel_file, off_file, vsize_s, init_sel, kind, raw = sys.argv[1:8]
vsize = int(vsize_s)
try:
    items = json.loads(raw or "[]")
except Exception:
    items = []
n = len(items)
if n == 0:
    sel, off = 0, 0
    vis = []
    counter = ""
else:
    if init_sel == "auto":
        sel = next((i for i, it in enumerate(items) if it.get("active")), 0)
    else:
        sel = max(0, min(int(init_sel), n - 1))
    off = max(0, min(n - vsize, sel - vsize // 2))
    out = []
    for i, it in enumerate(items):
        d = dict(it)
        d["selected"] = (i == sel)
        d["kind"] = kind
        d["val"] = d.get("id") if kind == "theme" else d.get("path", "")
        d["thumb"] = d.get("preview") if kind == "theme" else d.get("thumb", "")
        out.append(d)
    items = out
    vis = items[off : off + vsize]
    counter = f"{sel + 1} / {n} · {items[sel].get('name', '')}"
with open(cache_file, "w", encoding="utf-8") as f:
    json.dump(items, f)
with open(sel_file, "w", encoding="utf-8") as f:
    f.write(str(sel))
with open(off_file, "w", encoding="utf-8") as f:
    f.write(str(off))
print(f"{sel}\t{counter}\t{json.dumps(vis)}")
PY
}

move_pm_sel() {
  local dir="$1"
  local tab sel delta=1
  tab=$([[ -r "$PM_TAB_FILE" ]] && tr -d '[:space:]' < "$PM_TAB_FILE" || echo "session")
  sel=$([[ -r "$PM_SEL_FILE" ]] && tr -d '[:space:]' < "$PM_SEL_FILE" || echo "0")
  [[ "$sel" =~ ^[0-9]+$ ]] || sel=0
  [[ "$dir" == "left" ]] && delta=-1

  if [[ "$tab" == "session" ]]; then
    sel=$(( (sel + delta + 4) % 4 ))
    echo "$sel" > "$PM_SEL_FILE"
    eww_cmd update pm_sel="$sel" pm_counter=""
    return
  fi

  local cache="$PM_THEMES_CACHE" var="pm_themes"
  if [[ "$tab" == "wallpapers" ]]; then
    cache="$PM_WPS_CACHE"
    var="pm_wallpapers"
  fi
  [[ -r "$cache" ]] || return
  local line new_sel new_cnt new_json rest
  line=$(python3 - "$cache" "$PM_SEL_FILE" "$PM_OFF_FILE" "$PM_VIEW_SIZE" "$delta" <<'PY'
import json, sys
cache, sel_file, off_file, vsize_s, delta_s = sys.argv[1:6]
vsize, delta = int(vsize_s), int(delta_s)
items = json.load(open(cache, encoding="utf-8"))
n = len(items)
if n == 0:
    sys.exit(1)
try:
    cur = int(open(sel_file, encoding="utf-8").read().strip())
except Exception:
    cur = 0
try:
    off = int(open(off_file, encoding="utf-8").read().strip())
except Exception:
    off = 0
sel = (cur + delta) % n
if sel < off:
    off = sel
elif sel >= off + vsize:
    off = sel - vsize + 1
off = max(0, min(max(0, n - vsize), off))
out = []
for i, it in enumerate(items):
    d = dict(it)
    d["selected"] = (i == sel)
    out.append(d)
vis = out[off : off + vsize]
counter = f"{sel + 1} / {n} · {out[sel].get('name', '')}"
with open(cache, "w", encoding="utf-8") as f:
    json.dump(out, f)
with open(sel_file, "w", encoding="utf-8") as f:
    f.write(str(sel))
with open(off_file, "w", encoding="utf-8") as f:
    f.write(str(off))
print(f"{sel}\t{counter}\t{json.dumps(vis)}")
PY
  ) || return
  local new_sel new_cnt new_json rest vis_file sig_dir
  new_sel="${line%%$'\t'*}"
  rest="${line#*$'\t'}"
  new_cnt="${rest%%$'\t'*}"
  new_json="${rest#*$'\t'}"
  if [[ "$tab" == "themes" ]]; then
    vis_file="$PM_THEMES_VIS"
    sig_dir="$THEMES_DIR"
  else
    vis_file="$PM_WPS_VIS"
    sig_dir="$THEMES_DIR/current/backgrounds"
  fi
  save_vis_snapshot "$vis_file" "$sig_dir" "$new_sel" "$new_cnt" "$new_json"
  eww_cmd update pm_sel="$new_sel" pm_counter="$new_cnt" pm_items="$new_json" "$var=$new_json"
}

dir_sig() {
  local target="$1"
  python3 - "$THEMES_DIR" "$target" <<'PY'
import os, sys
themes_dir, target = sys.argv[1], sys.argv[2]
cur = os.path.realpath(os.path.join(themes_dir, "current")) if os.path.exists(os.path.join(themes_dir, "current")) else ""
wp = os.path.realpath(os.path.join(themes_dir, "current", "default.png")) if os.path.exists(os.path.join(themes_dir, "current", "default.png")) else ""
try:
    mt = int(os.stat(target).st_mtime_ns)
except Exception:
    mt = 0
print(f"{cur}|{wp}|{mt}")
PY
}

save_vis_snapshot() {
  local vis_file="$1" sig_dir="$2" sel="$3" cnt="$4" vis="$5"
  local sig
  sig=$(dir_sig "$sig_dir")
  python3 - "$vis_file" "$sig" "$sel" "$cnt" "$vis" <<'PY'
import json, sys
vf, sig, sel, cnt, vis = sys.argv[1:6]
with open(vf, "w", encoding="utf-8") as f:
    json.dump({"sig": sig, "sel": int(sel), "cnt": cnt, "vis": json.loads(vis)}, f)
PY
}

prepare_tab_payload() {
  local tab="$1"
  if [[ "$tab" == "session" ]]; then
    printf '0\t0\t\t[]\n'
    return
  fi
  local vis_file="$PM_THEMES_VIS" sig_dir="$THEMES_DIR" cache="$PM_THEMES_CACHE" kind="theme"
  if [[ "$tab" == "wallpapers" ]]; then
    vis_file="$PM_WPS_VIS"
    sig_dir="$THEMES_DIR/current/backgrounds"
    cache="$PM_WPS_CACHE"
    kind="wallpaper"
  fi
  local cur_sig
  cur_sig=$(dir_sig "$sig_dir")
  if [[ -r "$vis_file" ]]; then
    local cached
    if cached=$(python3 - "$vis_file" "$cur_sig" <<'PY' 2>/dev/null
import json, os, sys
vf, sig = sys.argv[1], sys.argv[2]
d = json.load(open(vf, encoding="utf-8"))
if d.get("sig") != sig:
    sys.exit(1)
vis = d.get("vis", [])
for it in vis:
    tp = it.get("thumb", "")
    if tp and not os.path.isfile(tp):
        sys.exit(1)
print(f"0\t{d.get('sel', 0)}\t{d.get('cnt', '')}\t{json.dumps(vis)}")
PY
    ); then
      printf '%s\n' "$cached"
      return
    fi
  fi
  local res line sel_part rest cnt_part vis_part
  if [[ "$kind" == "theme" ]]; then
    res="$(list_themes 2>/dev/null || echo '[]')"
  else
    res="$(list_wallpapers 2>/dev/null || echo '[]')"
  fi
  [[ -z "$res" ]] && res="[]"
  line=$(annotate_and_save "$cache" "$res" auto "$kind")
  sel_part="${line%%$'\t'*}"; rest="${line#*$'\t'}"
  cnt_part="${rest%%$'\t'*}"; vis_part="${rest#*$'\t'}"
  save_vis_snapshot "$vis_file" "$sig_dir" "$sel_part" "$cnt_part" "$vis_part"
  printf '1\t%s\t%s\t%s\n' "$sel_part" "$cnt_part" "$vis_part"
}

list_themes() {
  python3 - "$THEMES_DIR" "$THUMB_DIR" <<'PY'
import concurrent.futures, hashlib, json, os, shutil, subprocess, sys

base, thumb_dir = sys.argv[1], sys.argv[2]
os.makedirs(thumb_dir, exist_ok=True)
vips = shutil.which("vipsthumbnail")
magick = shutil.which("magick") or shutil.which("convert")

def make_thumb(src):
    if not src or not os.path.isfile(src):
        return ""
    real = os.path.realpath(src)
    st = os.stat(real)
    key = f"{real}:{st.st_size}:{int(st.st_mtime)}"
    out_path = os.path.join(thumb_dir, hashlib.sha256(key.encode()).hexdigest()[:24] + ".jpg")
    if os.path.isfile(out_path) and os.path.getsize(out_path) > 0:
        return out_path
    try:
        if vips:
            subprocess.run(
                [vips, real, "-s", "320x180", "--crop=centre", "-o", out_path + "[Q=80,strip]"],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=5
            )
        elif magick:
            subprocess.run(
                [magick, real, "-thumbnail", "320x180^", "-gravity", "center", "-extent", "320x180", "-quality", "80", out_path],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=5
            )
        else:
            return real
    except Exception:
        return ""
    return out_path if os.path.isfile(out_path) else ""

cur_link = os.path.join(base, "current")
cur = os.path.basename(os.path.realpath(cur_link)) if os.path.exists(cur_link) else ""
items = []
if os.path.isdir(base):
    for entry in sorted(os.scandir(base), key=lambda e: e.name):
        if entry.name == "current" or not entry.is_dir():
            continue
        wp_dir = os.path.join(entry.path, "backgrounds")
        preview = ""
        if os.path.isdir(wp_dir):
            imgs = sorted(f.path for f in os.scandir(wp_dir) if f.is_file() and f.name.lower().endswith((".jpg", ".jpeg", ".png", ".webp")))
            if imgs:
                preview = imgs[0]
        def_link = os.path.join(entry.path, "default.png")
        if os.path.isfile(def_link):
            preview = os.path.realpath(def_link)
        items.append((entry.name, preview))

with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
    thumbs = list(ex.map(lambda it: make_thumb(it[1]), items))

out = [
    {
        "id": name,
        "name": name.replace("-", " ").title(),
        "active": (name == cur),
        "preview": thumb,
    }
    for (name, _), thumb in zip(items, thumbs)
]
print(json.dumps(out))
PY
}

list_wallpapers() {
  python3 - "$THEMES_DIR/current/backgrounds" "$THUMB_DIR" <<'PY'
import concurrent.futures, hashlib, json, os, shutil, subprocess, sys

wp_dir, thumb_dir = sys.argv[1], sys.argv[2]
os.makedirs(thumb_dir, exist_ok=True)
vips = shutil.which("vipsthumbnail")
magick = shutil.which("magick") or shutil.which("convert")

def make_thumb(real):
    st = os.stat(real)
    key = f"{real}:{st.st_size}:{int(st.st_mtime)}"
    out_path = os.path.join(thumb_dir, hashlib.sha256(key.encode()).hexdigest()[:24] + ".jpg")
    if os.path.isfile(out_path) and os.path.getsize(out_path) > 0:
        return out_path
    try:
        if vips:
            subprocess.run(
                [vips, real, "-s", "320x180", "--crop=centre", "-o", out_path + "[Q=80,strip]"],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=12
            )
        elif magick:
            subprocess.run(
                [magick, real, "-thumbnail", "320x180^", "-gravity", "center", "-extent", "320x180", "-quality", "80", out_path],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=12
            )
        else:
            from PIL import Image, ImageOps
            with Image.open(real) as im:
                im = ImageOps.fit(im.convert("RGB"), (320, 180))
                im.save(out_path, "JPEG", quality=80)
    except Exception:
        return ""
    return out_path if os.path.isfile(out_path) else ""

cur_link = os.path.join(os.path.dirname(wp_dir), "default.png")
active = os.path.realpath(cur_link) if os.path.exists(cur_link) else ""
entries = []
if os.path.isdir(wp_dir):
    for entry in sorted(os.scandir(wp_dir), key=lambda e: e.name):
        if not entry.is_file() or not entry.name.lower().endswith((".jpg", ".jpeg", ".png", ".webp")):
            continue
        entries.append((entry.name, os.path.realpath(entry.path)))

with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
    thumbs = list(ex.map(lambda it: make_thumb(it[1]), entries))

out = []
for (fname, real), thumb in zip(entries, thumbs):
    if not thumb:
        continue
    name = os.path.splitext(fname)[0].replace("-", " ").replace("_", " ").title()
    out.append({
        "name": name,
        "path": real,
        "thumb": thumb,
        "active": (real == active),
    })
print(json.dumps(out))
PY
}

cmd="${1:-themes}"
case "$cmd" in
  themes) list_themes ;;
  wallpapers) list_wallpapers ;;
  fast-prepare)
    prepare_tab_payload "${2:-session}"
    ;;
  warm)
    prepare_tab_payload themes >/dev/null 2>&1 || true
    prepare_tab_payload wallpapers >/dev/null 2>&1 || true
    ;;
  tab)
    tab="${2:-session}"
    case "$tab" in session|themes|wallpapers) ;; *) tab="session" ;; esac
    echo "$tab" > "$PM_TAB_FILE"
    if [[ "$tab" == "session" ]]; then
      echo 0 > "$PM_SEL_FILE"
      eww_cmd update pm_tab="session" pm_sel=0 pm_counter="" pm_items="[]"
    else
      payload=$(prepare_tab_payload "$tab")
      rest="${payload#*$'\t'}"
      sel_part="${rest%%$'\t'*}"; rest2="${rest#*$'\t'}"
      cnt_part="${rest2%%$'\t'*}"; vis_part="${rest2#*$'\t'}"
      var="pm_themes"
      [[ "$tab" == "wallpapers" ]] && var="pm_wallpapers"
      eww_cmd update pm_tab="$tab" pm_sel="$sel_part" pm_counter="$cnt_part" pm_items="$vis_part" "$var=$vis_part"
    fi
    ;;
  apply-item)
    kind="${2:-wallpaper}"
    val="${3:-}"
    if [[ "$kind" == "theme" ]]; then
      "$0" apply-theme "$val"
    else
      "$0" apply-wallpaper "$val"
    fi
    ;;
  cycle-tab|cycle-tab-prev)
    cur=$([[ -r "$PM_TAB_FILE" ]] && tr -d '[:space:]' < "$PM_TAB_FILE" || echo "session")
    order=(session themes wallpapers)
    idx=0
    for i in 0 1 2; do
      [[ "${order[$i]}" == "$cur" ]] && idx=$i
    done
    if [[ "$cmd" == "cycle-tab" ]]; then
      next="${order[$(( (idx + 1) % 3 ))]}"
    else
      next="${order[$(( (idx + 2) % 3 ))]}"
    fi
    "$0" tab "$next"
    ;;
  move)
    move_pm_sel "${2:-right}"
    ;;
  accept)
    tab=$([[ -r "$PM_TAB_FILE" ]] && tr -d '[:space:]' < "$PM_TAB_FILE" || echo "session")
    sel=$([[ -r "$PM_SEL_FILE" ]] && tr -d '[:space:]' < "$PM_SEL_FILE" || echo "0")
    [[ "$sel" =~ ^[0-9]+$ ]] || sel=0
    hyprctl dispatch 'hl.dsp.submap("reset")' >/dev/null 2>&1 || true
    if [[ "$tab" == "session" ]]; then
      case "$sel" in
        0) "$0" lock ;;
        1) "$0" logout ;;
        2) "$0" reboot ;;
        3) "$0" poweroff ;;
      esac
    elif [[ "$tab" == "themes" && -r "$PM_THEMES_CACHE" ]]; then
      tid=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); i=int(sys.argv[2]); print(d[i]["id"] if 0<=i<len(d) else "")' "$PM_THEMES_CACHE" "$sel" 2>/dev/null || echo "")
      [[ -n "$tid" ]] && "$0" apply-theme "$tid"
    elif [[ "$tab" == "wallpapers" && -r "$PM_WPS_CACHE" ]]; then
      wp=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); i=int(sys.argv[2]); print(d[i]["path"] if 0<=i<len(d) else "")' "$PM_WPS_CACHE" "$sel" 2>/dev/null || echo "")
      [[ -n "$wp" ]] && "$0" apply-wallpaper "$wp"
    fi
    ;;
  apply-theme)
    name="${2:-}"
    : > "$PM_LAUNCHING_FLAG"
    "$HOME/.config/eww/scripts/popup.sh" close-pm >/dev/null 2>&1 || true
    if [[ -n "$name" ]]; then
      rm -f "$PM_THEMES_VIS" "$PM_WPS_VIS"
      if command -v qdeck-theme-switch >/dev/null 2>&1; then
        setsid -f qdeck-theme-switch switch "$name" >/dev/null 2>&1 </dev/null
      elif command -v theme-switch >/dev/null 2>&1; then
        setsid -f theme-switch "$name" >/dev/null 2>&1 </dev/null
      fi
      ( sleep 0.6; "$0" warm >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
    fi
    ;;
  apply-wallpaper)
    path="${2:-}"
    : > "$PM_LAUNCHING_FLAG"
    "$HOME/.config/eww/scripts/popup.sh" close-pm >/dev/null 2>&1 || true
    if [[ -n "$path" && -f "$path" ]]; then
      rm -f "$PM_WPS_VIS"
      if command -v awww >/dev/null 2>&1; then
        if ! pgrep -x awww-daemon >/dev/null 2>&1 && command -v awww-daemon >/dev/null 2>&1; then
          setsid -f awww-daemon >/dev/null 2>&1 </dev/null
          sleep 0.2
        fi
        setsid -f awww img "$path" --transition-type fade --transition-duration 0.4 >/dev/null 2>&1 </dev/null
      elif command -v qdeck-wallpaper >/dev/null 2>&1; then
        setsid -f qdeck-wallpaper apply "$path" >/dev/null 2>&1 </dev/null
      elif command -v hyprctl >/dev/null 2>&1; then
        hyprctl hyprpaper wallpaper ",$path" >/dev/null 2>&1 || true
      fi
      ln -sfn "$path" "$THEMES_DIR/current/default.png" 2>/dev/null || true
      cur_theme=$(timeout 0.6 eww --config "$EWW_CFG" --no-daemonize get bar_theme 2>/dev/null || echo "")
      if [[ "$cur_theme" == "wall" ]]; then
        ( sleep 0.45; "$EWW_CFG/scripts/theme.sh" set wall ) </dev/null >/dev/null 2>&1 &
      fi
      ( sleep 0.35; "$0" warm >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
    fi
    ;;
  lock)
    : > "$PM_LAUNCHING_FLAG"
    "$HOME/.config/eww/scripts/popup.sh" close-pm >/dev/null 2>&1 || true
    (loginctl lock-session || hyprlock || swaylock) >/dev/null 2>&1 &
    ;;
  logout)
    : > "$PM_LAUNCHING_FLAG"
    "$HOME/.config/eww/scripts/popup.sh" close-pm >/dev/null 2>&1 || true
    (hyprctl dispatch 'hl.dsp.exit()' || hyprctl dispatch exit || loginctl terminate-user "$USER") >/dev/null 2>&1 &
    ;;
  reboot)
    : > "$PM_LAUNCHING_FLAG"
    "$HOME/.config/eww/scripts/popup.sh" close-pm >/dev/null 2>&1 || true
    systemctl reboot >/dev/null 2>&1 &
    ;;
  poweroff)
    : > "$PM_LAUNCHING_FLAG"
    "$HOME/.config/eww/scripts/popup.sh" close-pm >/dev/null 2>&1 || true
    systemctl poweroff >/dev/null 2>&1 &
    ;;
esac
