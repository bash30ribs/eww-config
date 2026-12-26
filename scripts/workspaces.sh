#!/usr/bin/env bash
set -euo pipefail

cmd="${1:-listen}"

emit() {
  local ws active
  ws=$(hyprctl workspaces -j 2>/dev/null || echo "[]")
  active=$(hyprctl activeworkspace -j 2>/dev/null || echo '{"id":1}')
  jq -cn --argjson ws "$ws" --argjson active "$active" '
    ($active.id // 1) as $aid
    | ([1,2,3,4] + ($ws | map(.id))) | unique | sort
    | map(. as $id | {
        id: $id,
        active: ($id == $aid),
        occupied: (($ws | map(select(.id == $id and .windows > 0)) | length) > 0)
      })
  '
}

emit_win() {
  local submap="${1:-}"
  local aw title cls
  aw=$(hyprctl activewindow -j 2>/dev/null || echo '{}')
  title=$(jq -r '.title // ""' <<< "$aw" 2>/dev/null || echo "")
  cls=$(jq -r '.class // ""' <<< "$aw" 2>/dev/null || echo "")
  if [[ -z "$title" ]]; then
    title="$cls"
  fi
  if (( ${#title} > 18 )); then
    title="${title:0:17}…"
  fi
  jq -cn --arg title "$title" --arg cls "$cls" --arg submap "$submap" \
    '{title: $title, class: $cls, submap: $submap, has_title: ($title != "")}'
}

listen_sock() {
  local mode="$1"
  exec python3 - "$mode" <<'PY'
import json, os, socket, subprocess, sys, time

mode = sys.argv[1]
runtime = os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")
sig = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE", "")
sock_path = os.path.join(runtime, "hypr", sig, ".socket2.sock")

cur_submap = ""
last_out = None

def hypr_json(args):
    try:
        out = subprocess.check_output(["hyprctl", *args, "-j"], stderr=subprocess.DEVNULL, timeout=1.0)
        return json.loads(out or b"null")
    except Exception:
        return None

def emit_ws():
    ws = hypr_json(["workspaces"]) or []
    act = hypr_json(["activeworkspace"]) or {"id": 1}
    aid = int(act.get("id", 1) or 1)
    occ = {int(w["id"]): int(w.get("windows", 0) or 0) > 0 for w in ws if isinstance(w, dict) and "id" in w}
    ids = sorted({1, 2, 3, 4} | set(occ.keys()))
    return json.dumps([
        {"id": i, "active": (i == aid), "occupied": bool(occ.get(i, False))}
        for i in ids
    ], separators=(",", ":"))

def emit_win():
    aw = hypr_json(["activewindow"]) or {}
    title = str(aw.get("title") or "").strip()
    cls = str(aw.get("class") or "").strip()
    if not title:
        title = cls
    if len(title) > 18:
        title = title[:17] + "…"
    return json.dumps({
        "title": title,
        "class": cls,
        "submap": cur_submap,
        "has_title": bool(title),
    }, ensure_ascii=False, separators=(",", ":"))

def push():
    global last_out
    out = emit_ws() if mode == "ws" else emit_win()
    if out != last_out:
        last_out = out
        sys.stdout.write(out + "\n")
        sys.stdout.flush()

push()

WS_EVENTS = ("workspace", "createworkspace", "destroyworkspace", "movewindow", "openwindow", "closewindow", "focusedmon")
WIN_EVENTS = ("activewindow", "focusedmon", "closewindow", "workspace")

while True:
    if os.path.exists(sock_path):
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
                s.connect(sock_path)
                buf = b""
                while True:
                    chunk = s.recv(4096)
                    if not chunk:
                        break
                    buf += chunk
                    need_push = False
                    while b"\n" in buf:
                        line_b, buf = buf.split(b"\n", 1)
                        line = line_b.decode("utf-8", errors="replace")
                        if mode == "ws":
                            if line.startswith(WS_EVENTS):
                                need_push = True
                        else:
                            if line.startswith("submap>>"):
                                sm = line[8:].strip()
                                if sm in ("default", "eww-launcher", "eww-powermenu"):
                                    sm = ""
                                if sm != cur_submap:
                                    cur_submap = sm
                                    need_push = True
                            elif line.startswith(WIN_EVENTS):
                                need_push = True
                    if need_push:
                        push()
        except Exception:
            time.sleep(0.5)
    else:
        time.sleep(1.0)
        push()
PY
}

case "$cmd" in
  switch)
    target="${2:-1}"
    case "$target" in
      next) hyprctl dispatch 'hl.dsp.focus({ workspace = "e+1" })' >/dev/null 2>&1 || hyprctl dispatch workspace e+1 >/dev/null 2>&1 || true ;;
      prev) hyprctl dispatch 'hl.dsp.focus({ workspace = "e-1" })' >/dev/null 2>&1 || hyprctl dispatch workspace e-1 >/dev/null 2>&1 || true ;;
      *)    hyprctl dispatch "hl.dsp.focus({ workspace = ${target} })" >/dev/null 2>&1 || hyprctl dispatch workspace "$target" >/dev/null 2>&1 || true ;;
    esac
    ;;
  once)
    emit
    ;;
  win-once)
    emit_win ""
    ;;
  listen)
    listen_sock ws
    ;;
  win-listen)
    listen_sock win
    ;;
esac
