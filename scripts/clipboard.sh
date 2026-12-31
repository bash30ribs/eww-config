#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}
eww_query() {
  timeout 1.0 eww --config "$EWW_CFG" --no-daemonize "$@" 2>/dev/null || true
}

SCRIPTS="$HOME/.config/eww/scripts"
BACKEND="$SCRIPTS/qdeck-clipboard.py"
if [[ ! -f "$BACKEND" ]]; then
  BACKEND="$HOME/.config/quickshell/src/qdeck-clipboard.py"
fi
HISTORY="${XDG_STATE_HOME:-$HOME/.local/state}/qdeck/clipboard/history.json"
STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
QUERY_FILE="$STATE_DIR/eww-clip-query"
FILTER_FILE="$STATE_DIR/eww-clip-filter"
DATA_CACHE="$STATE_DIR/eww-clip-data.json"
CLEAR_ARM_TOKEN="$STATE_DIR/eww-clip-clear-arm"
CLIP_DROP_TOKEN="$STATE_DIR/eww-clip-drop-tok"
BAR_DROP_TOKEN="$STATE_DIR/eww-clip-bar-drop-tok"

ensure_daemon() {
  if [[ -f "$BACKEND" ]] && ! pgrep -f "qdeck-clipboard\.py daemon" >/dev/null 2>&1; then
    setsid -f python3 "$BACKEND" daemon >/tmp/qdeck-clipboard.log 2>&1 </dev/null
  fi
}

read_query() { [[ -r "$QUERY_FILE" ]] && cat "$QUERY_FILE" || echo ""; }
read_filter() {
  local f="all"
  [[ -r "$FILTER_FILE" ]] && f=$(tr -d '[:space:]' < "$FILTER_FILE")
  [[ "$f" == "pinned" ]] && echo "pinned" || echo "all"
}

lookup_path() {
  local target="$1"
  python3 - "$HISTORY" "$target" <<'PY'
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
}

render_json() {
  local query filter
  query=$(read_query)
  filter=$(read_filter)
  python3 - "$HISTORY" "$query" "$filter" <<'PY'
import json, os, pathlib, sys, time

path, query, filt = sys.argv[1], sys.argv[2].strip().lower(), sys.argv[3]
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
seen_ids = set()
img_count = 0
txt_count = 0
file_count = 0

for it in ordered:
    t = it.get("type", "text")
    iid = str(it.get("id") or "")
    if iid and iid in seen_ids:
        continue
    if iid:
        seen_ids.add(iid)
    pinned = bool(it.get("pinned", False))
    if filt == "pinned" and not pinned:
        continue
    when = ago(it.get("timestamp"))
    if t == "image":
        thumb = it.get("thumbPath") or it.get("path") or ""
        img_path = it.get("path") or ""
        w = it.get("width") or 0
        h = it.get("height") or 0
        dims = f"{w}×{h}" if w and h else fmt_size(it.get("sizeBytes"))
        title = (it.get("title") or os.path.basename(img_path) or "Screenshot").strip()
        if query and query not in f"{title} {img_path} {dims}".lower():
            continue
        img_count += 1
        if len(images) < 14:
            if thumb and not os.path.isfile(thumb):
                thumb = img_path if os.path.isfile(img_path) else ""
            images.append({
                "id": iid,
                "title": title.replace("\\", "\\\\"),
                "thumb": thumb,
                "path": img_path,
                "uri": file_uri(img_path),
                "dims": dims,
                "pinned": pinned,
                "ago": when,
            })
    elif t == "file":
        fpath = str(it.get("path") or "")
        fname = str(it.get("filename") or os.path.basename(fpath) or "File")
        ext = str(it.get("extension") or os.path.splitext(fname)[1].lstrip(".") or "FILE").upper()[:5]
        if query and query not in f"{fname} {fpath} {ext}".lower():
            continue
        file_count += 1
        if len(files) < 20:
            files.append({
                "id": iid,
                "filename": fname.replace("\\", "\\\\"),
                "ext": ext,
                "size": fmt_size(it.get("sizeBytes")),
                "path": fpath,
                "uri": file_uri(fpath),
                "pinned": pinned,
                "ago": when,
            })
    else:
        raw_full = str(it.get("text") or it.get("preview") or "")
        raw = str(it.get("preview") or raw_full)
        if query and query not in raw_full.lower():
            continue
        txt_count += 1
        if len(texts) < 20:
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
  local payload eww_pid reload_mark
  payload="$(render_json)"
  printf '%s' "$payload" > "${DATA_CACHE}.tmp" && mv -f "${DATA_CACHE}.tmp" "$DATA_CACHE" || true
  eww_cmd update clip_data="$payload"
  eww_pid=$(pgrep -x eww 2>/dev/null | head -n1 || echo "")
  reload_mark=$(grep -c "Reloading windows" /tmp/eww-daemon.log 2>/dev/null || echo "0")
  printf '%s:%s:%s' "$eww_pid" "$reload_mark" "$(stat -c '%Y:%s' "$DATA_CACHE" 2>/dev/null || echo "")" > "$STATE_DIR/eww-clip-pushed-sig" || true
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
    if [[ -f "$BACKEND" ]]; then
      python3 "$BACKEND" sync >/dev/null 2>&1 || true
    fi
    push_data
    ;;
  tab)
    t="${2:-image}"
    case "$t" in
      image|text|file) eww_cmd update clip_tab="$t" ;;
    esac
    ;;
  search)
    shift || true
    q="$*"
    printf '%s' "$q" > "$QUERY_FILE"
    eww_cmd update clip_query="$q"
    push_data
    ;;
  toggle-search)
    cur=$(eww_query get clip_search_open)
    [[ -z "$cur" ]] && cur=false
    if [[ "$cur" == "true" ]]; then
      rm -f "$QUERY_FILE"
      eww_cmd update clip_search_open=false clip_query=""
      push_data
    else
      eww_cmd update clip_search_open=true
    fi
    ;;
  clear-search)
    rm -f "$QUERY_FILE"
    eww_cmd update clip_query="" clip_search_open=false
    push_data
    ;;
  filter)
    f="${2:-all}"
    [[ "$f" == "pinned" ]] || f="all"
    printf '%s' "$f" > "$FILTER_FILE"
    eww_cmd update clip_filter="$f"
    push_data
    ;;
  toggle-filter)
    cur=$(read_filter)
    next="pinned"
    [[ "$cur" == "pinned" ]] && next="all"
    printf '%s' "$next" > "$FILTER_FILE"
    eww_cmd update clip_filter="$next"
    push_data
    ;;
  copy)
    id="${2:-}"
    if [[ -n "$id" && -f "$BACKEND" ]]; then
      python3 "$BACKEND" copy "$id" >/dev/null 2>&1 || true
    fi
    "$SCRIPTS/osd.sh" show "󰅍" "Copied" -1 >/dev/null 2>&1 &
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    ;;
  paste)
    id="${2:-}"
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    if [[ -n "$id" && -f "$BACKEND" ]]; then
      ( sleep 0.08; python3 "$BACKEND" paste "$id" >/dev/null 2>&1 ) &
    fi
    ;;
  pin)
    id="${2:-}"
    if [[ -n "$id" && -f "$BACKEND" ]]; then
      python3 "$BACKEND" pin "$id" >/dev/null 2>&1 || true
      push_data
    fi
    ;;
  delete)
    id="${2:-}"
    if [[ -n "$id" && -f "$BACKEND" ]]; then
      python3 "$BACKEND" delete "$id" >/dev/null 2>&1 || true
      push_data
    fi
    ;;
  clear-arm)
    # Safer two-stage delete: click once to arm (drains back in 2.5s), click again to clear
    if [[ -r "$CLEAR_ARM_TOKEN" ]]; then
      rm -f "$CLEAR_ARM_TOKEN"
      eww_cmd update clip_clear_armed=false
      if [[ -f "$BACKEND" ]]; then
        python3 "$BACKEND" clear >/dev/null 2>&1 || true
        push_data
      fi
    else
      tok="$$:$(date +%s%N)"
      echo "$tok" > "$CLEAR_ARM_TOKEN"
      eww_cmd update clip_clear_armed=true
      (
        sleep 2.5
        if [[ -r "$CLEAR_ARM_TOKEN" && "$(< "$CLEAR_ARM_TOKEN")" == "$tok" ]]; then
          rm -f "$CLEAR_ARM_TOKEN"
          eww_cmd update clip_clear_armed=false
        fi
      ) </dev/null >/dev/null 2>&1 &
    fi
    ;;
  clear)
    rm -f "$CLEAR_ARM_TOKEN"
    eww_cmd update clip_clear_armed=false
    if [[ -f "$BACKEND" ]]; then
      python3 "$BACKEND" clear >/dev/null 2>&1 || true
      push_data
    fi
    ;;
  open-file)
    id="${2:-}"
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    fpath=$(lookup_path "$id")
    if [[ -n "$fpath" && -e "$fpath" ]]; then
      setsid -f xdg-open "$fpath" >/dev/null 2>&1 </dev/null
    fi
    ;;
  reveal)
    id="${2:-}"
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    fpath=$(lookup_path "$id")
    if [[ -n "$fpath" && -e "$fpath" ]]; then
      if command -v nautilus >/dev/null 2>&1; then
        setsid -f nautilus --select "$fpath" >/dev/null 2>&1 </dev/null
      else
        setsid -f xdg-open "$(dirname "$fpath")" >/dev/null 2>&1 </dev/null
      fi
    fi
    ;;
  annotate)
    id="${2:-}"
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    fpath=$(lookup_path "$id")
    if [[ -n "$fpath" && -f "$fpath" && "$(command -v swappy || true)" != "" ]]; then
      setsid -f swappy -f "$fpath" >/dev/null 2>&1 </dev/null
    fi
    ;;
  drop|bar-drop)
    mode="$cmd"
    shift || true
    payload="$*"
    if [[ -n "$payload" && -f "$BACKEND" ]]; then
      ensure_daemon
      res=$(
        python3 - "$BACKEND" "$payload" <<'PY'
import os, subprocess, sys, urllib.parse

backend, raw = sys.argv[1], sys.argv[2].strip()
IMG_EXTS = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".bmp", ".tiff"}
lines = [ln.strip() for ln in raw.splitlines() if ln.strip()]
tab = ""
last_id = ""
img_n = 0
file_n = 0
last_name = ""

for ln in lines:
    candidate = ""
    if ln.startswith("file://"):
        candidate = urllib.parse.unquote(urllib.parse.urlparse(ln).path)
    elif (ln.startswith("/") or ln.startswith("~/")) and os.path.exists(os.path.expanduser(ln)):
        candidate = os.path.expanduser(ln)
    if candidate and os.path.exists(candidate):
        ext = os.path.splitext(candidate)[1].lower()
        if os.path.isfile(candidate) and ext in IMG_EXTS:
            out = subprocess.check_output(["python3", backend, "add-image", candidate], text=True, stderr=subprocess.DEVNULL).strip()
            if out:
                last_id = out
                img_n += 1
                last_name = os.path.basename(candidate)
                tab = "image"
        else:
            out = subprocess.check_output(["python3", backend, "add-file", candidate], text=True, stderr=subprocess.DEVNULL).strip()
            if out:
                last_id = out
                file_n += 1
                last_name = os.path.basename(candidate)
                if tab != "image":
                    tab = "file"

if not last_id and raw:
    out = subprocess.check_output(["python3", backend, "add-text", "-"], input=raw, text=True, stderr=subprocess.DEVNULL).strip()
    if out:
        last_id = out
        tab = "text"
        collapsed = " ".join(raw.split())
        if len(collapsed) > 22:
            collapsed = collapsed[:19] + "…"
        label = f"Dropped text · {collapsed}" if collapsed else "Dropped into Text"
        print(f"{tab}\t{last_id}\t{label}")
        sys.exit(0)

if last_id:
    total = img_n + file_n
    if total > 1:
        noun = "screenshots" if tab == "image" and file_n == 0 else "items"
        label = f"Dropped {total} {noun}"
    else:
        short = last_name if len(last_name) <= 24 else (last_name[:21] + "…")
        where = "Screenshots" if tab == "image" else "Files"
        label = f"Pinned to {where} · {short}"
    print(f"{tab}\t{last_id}\t{label}")
PY
      )
      if [[ -n "$res" ]]; then
        IFS=$'\t' read -r drop_tab drop_id drop_label <<< "$res"
        [[ -n "$drop_tab" ]] || drop_tab="file"
        [[ -n "$drop_label" ]] || drop_label="Pinned to Clipboard"
        tok="$$:$(date +%s%N)"
        echo "$tok" > "$CLIP_DROP_TOKEN"
        clip_json=$(render_json)
        printf '%s' "$clip_json" > "${DATA_CACHE}.tmp" && mv -f "${DATA_CACHE}.tmp" "$DATA_CACHE" || true
        if [[ "$mode" == "bar-drop" ]]; then
          btok="$$:$(date +%s%N)"
          echo "$btok" > "$BAR_DROP_TOKEN"
          eww_cmd update \
            clip_bar_drop=true \
            clip_tab="$drop_tab" \
            clip_dropped_id="$drop_id" \
            clip_drop_label="$drop_label" \
            clip_drop_active=true \
            clip_data="$clip_json"
          (
            sleep 0.16
            if [[ -r "$BAR_DROP_TOKEN" && "$(< "$BAR_DROP_TOKEN")" == "$btok" ]]; then
              "$SCRIPTS/popup.sh" open-clip "$drop_tab" >/dev/null 2>&1 || true
            fi
            sleep 0.36
            if [[ -r "$BAR_DROP_TOKEN" && "$(< "$BAR_DROP_TOKEN")" == "$btok" ]]; then
              rm -f "$BAR_DROP_TOKEN"
              eww_cmd update clip_bar_drop=false
            fi
          ) </dev/null >/dev/null 2>&1 &
        else
          eww_cmd update \
            clip_tab="$drop_tab" \
            clip_dropped_id="$drop_id" \
            clip_drop_label="$drop_label" \
            clip_drop_active=true \
            clip_data="$clip_json"
        fi
        (
          sleep 1.45
          if [[ -r "$CLIP_DROP_TOKEN" && "$(< "$CLIP_DROP_TOKEN")" == "$tok" ]]; then
            rm -f "$CLIP_DROP_TOKEN"
            eww_cmd update clip_drop_active=false clip_dropped_id=""
          fi
        ) </dev/null >/dev/null 2>&1 &
      fi
    fi
    ;;
  snap)
    "$SCRIPTS/popup.sh" close-all >/dev/null 2>&1 || true
    (
      sleep 0.22
      "$SCRIPTS/snipping.sh" instant-region >/dev/null 2>&1 || true
      push_data
    ) </dev/null >/dev/null 2>&1 &
    ;;
esac
