#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
THEMES_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/themes"
THUMB_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/eww/thumbs"

eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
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
  tab)
    tab="${2:-session}"
    eww_cmd update pm_tab="$tab"
    if [[ "$tab" == "themes" ]]; then
      res="$(list_themes 2>/dev/null || echo '[]')"
      [[ -z "$res" ]] && res="[]"
      eww_cmd update pm_themes="$res"
    elif [[ "$tab" == "wallpapers" ]]; then
      res="$(list_wallpapers 2>/dev/null || echo '[]')"
      [[ -z "$res" ]] && res="[]"
      eww_cmd update pm_wallpapers="$res"
    fi
    ;;
  apply-theme)
    name="${2:-}"
    if [[ -n "$name" ]]; then
      if command -v qdeck-theme-switch >/dev/null 2>&1; then
        setsid -f qdeck-theme-switch switch "$name" >/dev/null 2>&1 </dev/null
      elif command -v theme-switch >/dev/null 2>&1; then
        setsid -f theme-switch "$name" >/dev/null 2>&1 </dev/null
      fi
    fi
    "$HOME/.config/eww/scripts/popup.sh" close-all >/dev/null 2>&1 || true
    ;;
  apply-wallpaper)
    path="${2:-}"
    if [[ -n "$path" && -f "$path" ]]; then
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
    fi
    "$HOME/.config/eww/scripts/popup.sh" close-all >/dev/null 2>&1 || true
    ;;
  lock)
    "$HOME/.config/eww/scripts/popup.sh" close-all >/dev/null 2>&1 || true
    (loginctl lock-session || hyprlock || swaylock) >/dev/null 2>&1 &
    ;;
  logout)
    "$HOME/.config/eww/scripts/popup.sh" close-all >/dev/null 2>&1 || true
    (hyprctl dispatch 'hl.dsp.exit()' || hyprctl dispatch exit || loginctl terminate-user "$USER") >/dev/null 2>&1 &
    ;;
  reboot)
    "$HOME/.config/eww/scripts/popup.sh" close-all >/dev/null 2>&1 || true
    systemctl reboot >/dev/null 2>&1 &
    ;;
  poweroff)
    "$HOME/.config/eww/scripts/popup.sh" close-all >/dev/null 2>&1 || true
    systemctl poweroff >/dev/null 2>&1 &
    ;;
esac
