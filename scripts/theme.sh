#!/usr/bin/env bash
set -euo pipefail

CFG="$HOME/.config/eww"
THEME_FILE="$CFG/theme-preset"
STYLE_FILE="$CFG/bar-style"
ASSETS="$CFG/assets"

update_ear_fill() {
  local hex="$1"
  cat > "$ASSETS/ear-left.svg" <<EOF
<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 14 14">
  <path d="M0,0 L14,0 L14,14 A14,14 0 0,0 0,0 Z" fill="${hex}"/>
</svg>
EOF
  cat > "$ASSETS/ear-right.svg" <<EOF
<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 14 14">
  <path d="M14,0 L0,0 L0,14 A14,14 0 0,1 14,0 Z" fill="${hex}"/>
</svg>
EOF
}

extract_wall_colors() {
  python3 - <<'PY'
import colorsys, json, os, re, subprocess
wall = ""
try:
    q = subprocess.run(["awww", "query"], capture_output=True, text=True, timeout=1.5).stdout
    m = re.search(r"image:\s*(.+)$", q, re.M)
    if m:
        wall = m.group(1).strip()
except Exception:
    pass
h, s = 0.60, 0.22
if wall and os.path.isfile(wall):
    try:
        from PIL import Image
        im = Image.open(wall).convert("RGB").resize((48, 48))
        pixels = list(im.get_flattened_data() if hasattr(im, "get_flattened_data") else im.getdata())
        best_score = -1.0
        for r, g, b in pixels:
            hh, ss, vv = colorsys.rgb_to_hsv(r / 255.0, g / 255.0, b / 255.0)
            score = ss * (1.0 - abs(vv - 0.55))
            if score > best_score:
                best_score = score
                h, s = hh, min(0.38, max(0.14, ss * 0.65))
    except Exception:
        pass
r1, g1, b1 = colorsys.hsv_to_rgb(h, min(0.28, s), 0.08)
r2, g2, b2 = colorsys.hsv_to_rgb(h, min(0.26, s), 0.11)
notch = f"#{int(r1*255):02x}{int(g1*255):02x}{int(b1*255):02x}"
popup = f"rgba({int(r2*255)}, {int(g2*255)}, {int(b2*255)}, 0.99)"
print(f"{notch}|{popup}")
PY
}

cmd="${1:-get}"
case "$cmd" in
  get)
    [[ -r "$THEME_FILE" ]] && tr -d '[:space:]' < "$THEME_FILE" || echo "obsidian"
    ;;
  set)
    preset="${2:-obsidian}"
    case "$preset" in
      obsidian|slate|frost|wall) ;;
      *) preset="obsidian" ;;
    esac
    printf '%s\n' "$preset" > "$THEME_FILE"
    # Zero-reload instant switch (never writes SCSS or calls eww reload, avoiding eww 0.5.0 freezes!)
    case "$preset" in
      obsidian)
        update_ear_fill "#000000"
        eww update bar_theme="obsidian" >/dev/null 2>&1 || true
        ;;
      slate)
        update_ear_fill "#0c1118"
        eww update bar_theme="slate" >/dev/null 2>&1 || true
        ;;
      frost)
        update_ear_fill "#17191f"
        eww update bar_theme="frost" >/dev/null 2>&1 || true
        ;;
      wall)
        pair=$(extract_wall_colors)
        wn="${pair%%|*}"
        wp="${pair#*|}"
        update_ear_fill "${wn:-#000000}"
        eww update wall_notch="${wn:-#000000}" wall_popup="${wp:-rgba(12, 13, 17, 0.99)}" bar_theme="wall" >/dev/null 2>&1 || true
        ;;
    esac
    ;;
  bar-style)
    style="${2:-notch}"
    case "$style" in
      notch|island|compact) ;;
      *) style="notch" ;;
    esac
    printf '%s\n' "$style" > "$STYLE_FILE"
    eww update bar_style="$style" >/dev/null 2>&1 || true
    ;;
  next-style)
    cur="notch"
    [[ -r "$STYLE_FILE" ]] && cur=$(tr -d '[:space:]' < "$STYLE_FILE")
    case "$cur" in
      notch)   next="island";  label="Island Bar" ;;
      island)  next="compact"; label="Compact Bar" ;;
      *)       next="notch";   label="Notch Bar" ;;
    esac
    printf '%s\n' "$next" > "$STYLE_FILE"
    eww update bar_style="$next" >/dev/null 2>&1 || true
    "$CFG/scripts/osd.sh" show "󰕮" "$label" -1 >/dev/null 2>&1 &
    ;;
esac
