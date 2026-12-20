#!/usr/bin/env bash
set -euo pipefail

BACKEND="$HOME/.config/quickshell/src/qdeck-clipboard.py"
HISTORY="${XDG_STATE_HOME:-$HOME/.local/state}/qdeck/clipboard/history.json"
SCRIPTS="$HOME/.config/eww/scripts"

ensure_daemon() {
  if [[ -x "$BACKEND" ]] && ! pgrep -f "qdeck-clipboard\.py daemon" >/dev/null 2>&1; then
    setsid -f python3 "$BACKEND" daemon >/tmp/qdeck-clipboard.log 2>&1 </dev/null
  fi
}

render_json() {
  python3 - "$HISTORY" <<'PY'
import json, os, pathlib, sys, time

path = sys.argv[1]
items = []
if os.path.isfile(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict):
            items = data.get("items") or []
        elif isinstance(data, list):
            items = data
    except Exception:
        items = []

now = time.time()

def ago(ts):
    if not ts:
        return ""
    try:
        diff = max(0, int(now - float(ts)))
    except Exception:
        return ""
    if diff < 15:
        return "now"
    if diff < 60:
        return f"{diff}s"
    m = diff // 60
    if m < 60:
        return f"{m}m"
    h = m // 60
    if h < 24:
        return f"{h}h"
    return f"{h // 24}d"

def fmt_size(b):
    try:
        b = int(b or 0)
    except Exception:
        return ""
    if b <= 0:
        return ""
    if b < 1024:
        return f"{b} B"
    kb = b / 1024.0
    if kb < 1024:
        return f"{round(kb)} KB"
    return f"{kb / 1024.0:.1f} MB"

def file_uri(p):
    if not p:
        return ""
    try:
        return pathlib.Path(p).resolve().as_uri()
    except Exception:
        return f"file://{p}"

# Pinned items first, preserving relative recency
ordered = [x for x in items if isinstance(x, dict) and x.get("pinned")] + [
    x for x in items if isinstance(x, dict) and not x.get("pinned")
]

images = []
texts = []
files = []
img_count = 0
txt_count = 0
file_count = 0

for it in ordered:
    t = it.get("type", "text")
    iid = str(it.get("id") or "")
    pinned = bool(it.get("pinned", False))
    when = ago(it.get("timestamp"))
    if t == "image":
        img_count += 1
        if len(images) < 14:
            thumb = it.get("thumbPath") or it.get("path") or ""
            img_path = it.get("path") or ""
            if thumb and not os.path.isfile(thumb):
                thumb = img_path if os.path.isfile(img_path) else ""
            w = it.get("width") or 0
            h = it.get("height") or 0
            dims = f"{w}×{h}" if w and h else fmt_size(it.get("sizeBytes"))
            title = (it.get("title") or os.path.basename(img_path) or "Screenshot").strip()
            images.append({
                "id": iid,
                "title": title,
                "thumb": thumb,
                "path": img_path,
                "uri": file_uri(img_path),
                "dims": dims,
                "pinned": pinned,
                "ago": when,
            })
    elif t == "file":
        file_count += 1
        if len(files) < 20:
            fpath = str(it.get("path") or "")
            fname = str(it.get("filename") or os.path.basename(fpath) or "File")
            ext = str(it.get("extension") or os.path.splitext(fname)[1].lstrip(".") or "FILE").upper()[:5]
            files.append({
                "id": iid,
                "filename": fname,
                "ext": ext,
                "size": fmt_size(it.get("sizeBytes")),
                "path": fpath,
                "uri": file_uri(fpath),
                "pinned": pinned,
                "ago": when,
            })
    else:
        txt_count += 1
        if len(texts) < 20:
            raw = str(it.get("preview") or it.get("text") or "")
            preview = " ".join(raw.replace("\r", " ").replace("\n", " ").split())
            if len(preview) > 90:
                preview = preview[:87] + "…"
            # Escape backslashes so Eww's label unescaper never fails on '\ ' etc.
            preview = preview.replace("\\", "\\\\")
            if it.get("isUrl"):
                tag = "URL"
            elif it.get("isColor"):
                tag = str(it.get("colorHex") or "COLOR")
            elif it.get("isCode"):
                tag = "CODE"
            else:
                lines = int(it.get("lineCount") or 1)
                tag = f"{lines}L" if lines > 1 else "TEXT"
            raw_full = str(it.get("text") or it.get("preview") or "")
            texts.append({
                "id": iid,
                "preview": preview or "(empty)",
                "drag": raw_full[:4000],
                "tag": tag,
                "pinned": pinned,
                "ago": when,
            })

print(json.dumps({
    "images": images,
    "texts": texts,
    "files": files,
    "image_count": img_count,
    "text_count": txt_count,
    "file_count": file_count,
}))
PY
}

push_data() {
  eww update clip_data="$(render_json)" >/dev/null 2>&1 || true
}

cmd="${1:-get}"
case "$cmd" in
  ensure-daemon)
    ensure_daemon
    ;;
  get)
    render_json
    ;;
  sync)
    ensure_daemon
    if [[ -x "$BACKEND" ]]; then
      python3 "$BACKEND" sync >/dev/null 2>&1 || true
    fi
    push_data
    ;;
  tab)
    t="${2:-image}"
    case "$t" in
      image|text|file) eww update clip_tab="$t" >/dev/null 2>&1 || true ;;
    esac
    ;;
  copy)
    id="${2:-}"
    if [[ -n "$id" && -x "$BACKEND" ]]; then
      python3 "$BACKEND" copy "$id" >/dev/null 2>&1 || true
    fi
    "$SCRIPTS/osd.sh" show "󰅍" "Copied" -1 >/dev/null 2>&1 &
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    ;;
  paste)
    id="${2:-}"
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    if [[ -n "$id" && -x "$BACKEND" ]]; then
      python3 "$BACKEND" paste "$id" >/dev/null 2>&1 &
    fi
    ;;
  pin)
    id="${2:-}"
    if [[ -n "$id" && -x "$BACKEND" ]]; then
      python3 "$BACKEND" pin "$id" >/dev/null 2>&1 || true
      push_data
    fi
    ;;
  delete)
    id="${2:-}"
    if [[ -n "$id" && -x "$BACKEND" ]]; then
      python3 "$BACKEND" delete "$id" >/dev/null 2>&1 || true
      push_data
    fi
    ;;
  clear)
    if [[ -x "$BACKEND" ]]; then
      python3 "$BACKEND" clear >/dev/null 2>&1 || true
      push_data
    fi
    ;;
  open-file)
    id="${2:-}"
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    fpath=$(python3 - "$HISTORY" "$id" <<'PY'
import json, os, sys
hist, target = sys.argv[1], sys.argv[2]
if os.path.isfile(hist):
    try:
        items = (json.load(open(hist, encoding="utf-8")) or {}).get("items") or []
        for it in items:
            if str(it.get("id")) == target:
                print(it.get("path") or "")
                break
    except Exception:
        pass
PY
)
    if [[ -n "$fpath" && -e "$fpath" ]]; then
      setsid -f xdg-open "$fpath" >/dev/null 2>&1 </dev/null
    fi
    ;;
  drop)
    shift || true
    payload="$*"
    if [[ -n "$payload" && -x "$BACKEND" ]]; then
      python3 - "$BACKEND" "$payload" <<'PY'
import os, subprocess, sys, urllib.parse

backend, raw = sys.argv[1], sys.argv[2].strip()
lines = [ln.strip() for ln in raw.splitlines() if ln.strip()]
handled = False
for ln in lines:
    if ln.startswith("file://"):
        path = urllib.parse.unquote(urllib.parse.urlparse(ln).path)
        if os.path.exists(path):
            subprocess.run(["python3", backend, "add-file", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            handled = True
if not handled and raw:
    subprocess.run(["python3", backend, "add-text", raw], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
PY
      push_data
    fi
    ;;
  snap)
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    (
      sleep 0.25
      qdeck screenshot clipboard region >/dev/null 2>&1 || grim -g "$(slurp)" - | wl-copy
      sleep 0.4
      if [[ -x "$BACKEND" ]]; then
        python3 "$BACKEND" sync >/dev/null 2>&1 || true
      fi
      push_data
    ) </dev/null >/dev/null 2>&1 &
    ;;
esac
