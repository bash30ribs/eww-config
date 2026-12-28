#!/usr/bin/env python3
"""Fast 4-mode Spotlight App Drawer backend for Eww (Apps / Windows / Calc / Cmd).

Features:
- Resolves real desktop icons via GTK IconTheme (with fast mtime-keyed cache).
- Supports acronym + prefix + substring + recency scoring.
- Safe AST math evaluator for Calc mode (or `=` prefix anywhere).
- Live Hyprland window switcher for Windows mode (or `@` prefix).
- Built-in shell actions + custom command execution for Cmd mode (or `>` prefix).
"""

import ast
import configparser
import hashlib
import json
import math
import operator
import os
import re
import shlex
import shutil
import subprocess
import sys
import time

CACHE_DIR = os.path.expanduser("~/.cache/eww")
ICONS_CACHE_DIR = os.path.join(CACHE_DIR, "launcher-icons")
APPS_CACHE = os.path.join(CACHE_DIR, "launcher-apps.json")
APPS_CACHE_VER = 3
LAUNCHER_LOG = "/tmp/eww-launcher.log"
HIST_FILE = os.path.expanduser("~/.local/state/eww/launcher-recent.json")
STATE_DIR = os.environ.get("XDG_RUNTIME_DIR", "/tmp")
MODE_FILE = os.path.join(STATE_DIR, "eww-launcher-mode")
QUERY_FILE = os.path.join(STATE_DIR, "eww-launcher-query")
SEL_FILE = os.path.join(STATE_DIR, "eww-launcher-sel")
ITEMS_CACHE = os.path.join(STATE_DIR, "eww-launcher-items.json")
READY_FILE = os.path.join(STATE_DIR, "eww-launcher-ready")
OPEN_FLAG = os.path.join(STATE_DIR, "eww-launcher-open")
MODE_ORDER = ["apps", "windows", "calc", "cmd"]
VIEW_SIZE = 6

APP_DIRS = [
    os.path.expanduser("~/.local/share/applications"),
    "/usr/local/share/applications",
    "/usr/share/applications",
    os.path.expanduser("~/.local/share/flatpak/exports/share/applications"),
    "/var/lib/flatpak/exports/share/applications",
]

SAFE_OPS = {
    ast.Add: operator.add,
    ast.Sub: operator.sub,
    ast.Mult: operator.mul,
    ast.Div: operator.truediv,
    ast.FloorDiv: operator.floordiv,
    ast.Mod: operator.mod,
    ast.Pow: operator.pow,
    ast.USub: operator.neg,
    ast.UAdd: operator.pos,
}

SAFE_FUNCS = {
    "sqrt": math.sqrt,
    "abs": abs,
    "round": round,
    "sin": math.sin,
    "cos": math.cos,
    "tan": math.tan,
    "log": math.log10,
    "ln": math.log,
    "pow": pow,
    "pi": math.pi,
    "e": math.e,
}

QUICK_CMDS = [
    {"id": "cmd:files", "name": "Files", "sub": "Open Nautilus", "icon": "󰉋", "cmd": "nautilus --new-window"},
    {"id": "cmd:term", "name": "Terminal", "sub": "Open Kitty", "icon": "󰆍", "cmd": "kitty"},
    {"id": "cmd:btop", "name": "Activity Monitor", "sub": "Open btop in Kitty", "icon": "󰓅", "cmd": "kitty -e btop"},
    {"id": "cmd:snip", "name": "Snip Screen", "sub": "Open Snipping HUD", "icon": "󰄀", "cmd": os.path.expanduser("~/.config/eww/scripts/popup.sh toggle snip")},
    {"id": "cmd:clip", "name": "Clipboard Drawer", "sub": "Screenshots / Text / Files", "icon": "󰅍", "cmd": os.path.expanduser("~/.config/eww/scripts/popup.sh toggle clipboard")},
    {"id": "cmd:cc", "name": "Control Center", "sub": "System & toggles", "icon": "󰒓", "cmd": os.path.expanduser("~/.config/eww/scripts/popup.sh toggle cc")},
    {"id": "cmd:notifs", "name": "Notifications", "sub": "Open notification history", "icon": "󰂚", "cmd": os.path.expanduser("~/.config/eww/scripts/popup.sh toggle notifs")},
    {"id": "cmd:wall", "name": "Wallpapers", "sub": "Switch wallpaper", "icon": "󰋩", "cmd": os.path.expanduser("~/.config/eww/scripts/popup.sh powermenu wallpapers")},
    {"id": "cmd:theme", "name": "Themes", "sub": "Switch theme preset", "icon": "󰏘", "cmd": os.path.expanduser("~/.config/eww/scripts/popup.sh powermenu themes")},
    {"id": "cmd:lock", "name": "Lock Screen", "sub": "Lock current session", "icon": "󰌾", "cmd": os.path.expanduser("~/.config/eww/scripts/powermenu.sh lock")},
    {"id": "cmd:reboot", "name": "Restart", "sub": "Reboot system", "icon": "󰑓", "cmd": os.path.expanduser("~/.config/eww/scripts/powermenu.sh reboot")},
    {"id": "cmd:poweroff", "name": "Power Off", "sub": "Shut down system", "icon": "󰐥", "cmd": os.path.expanduser("~/.config/eww/scripts/powermenu.sh poweroff")},
]


def safe_eval(expr):
    expr = expr.strip().lstrip("=").strip().replace("×", "*").replace("÷", "/").replace("^", "**")
    if not expr or len(expr) > 120:
        return None
    if not re.match(r"^[0-9a-zA-Z_+\-*/%.(),\s]+$", expr):
        return None
    try:
        tree = ast.parse(expr, mode="eval")
    except Exception:
        return None

    def _ev(node):
        if isinstance(node, ast.Expression):
            return _ev(node.body)
        if isinstance(node, ast.Constant) and isinstance(node.value, (int, float)):
            return node.value
        if isinstance(node, ast.Name) and node.id in SAFE_FUNCS and isinstance(SAFE_FUNCS[node.id], (int, float)):
            return SAFE_FUNCS[node.id]
        if isinstance(node, ast.BinOp) and type(node.op) in SAFE_OPS:
            if isinstance(node.op, ast.Pow):
                right = _ev(node.right)
                if abs(right) > 1000:
                    raise ValueError("exp too large")
                return SAFE_OPS[ast.Pow](_ev(node.left), right)
            return SAFE_OPS[type(node.op)](_ev(node.left), _ev(node.right))
        if isinstance(node, ast.UnaryOp) and type(node.op) in SAFE_OPS:
            return SAFE_OPS[type(node.op)](_ev(node.operand))
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Name):
            fn = SAFE_FUNCS.get(node.func.id)
            if callable(fn):
                return fn(*[_ev(a) for a in node.args])
        raise ValueError("unsafe")

    try:
        val = _ev(tree)
        if isinstance(val, float):
            if math.isinf(val) or math.isnan(val):
                return None
            return str(int(val)) if val.is_integer() else f"{val:.6g}"
        return str(val)
    except Exception:
        return None


def looks_like_math(q):
    s = q.strip()
    if s.startswith("="):
        return True
    return bool(re.search(r"\d", s) and re.search(r"[+\-*/%^×÷()]", s) and re.match(r"^[0-9a-zA-Z_+\-*/%.(),\s×÷^]+$", s))


def resolve_icon_path(icon_name):
    if not icon_name:
        return ""
    s = icon_name.strip()
    if s.startswith("file://"):
        s = s[7:]
    if os.path.isfile(s):
        return s
    try:
        import gi
        gi.require_version("Gtk", "3.0")
        from gi.repository import Gtk
        theme = Gtk.IconTheme.get_default()
        if theme:
            base = re.sub(r"\.(png|svg|xpm|ico)$", "", s, flags=re.I)
            for cand in (s, base, base.lower()):
                info = theme.lookup_icon(cand, 48, 0)
                if info:
                    fn = info.get_filename()
                    if fn and os.path.isfile(fn):
                        return fn
    except Exception:
        pass
    for root in ("/usr/share/pixmaps",):
        for ext in ("", ".png", ".svg"):
            p = os.path.join(root, s + ext)
            if os.path.isfile(p):
                return p
    return ""


def cache_icon_png(src_path, size=48):
    if not src_path or not os.path.isfile(src_path):
        return src_path
    try:
        st = os.stat(src_path)
        if src_path.lower().endswith(".png") and st.st_size <= 8192:
            return src_path
        os.makedirs(ICONS_CACHE_DIR, exist_ok=True)
        key = f"{src_path}:{int(st.st_mtime)}:{st.st_size}:{size}".encode("utf-8")
        dst = os.path.join(ICONS_CACHE_DIR, f"{hashlib.sha1(key).hexdigest()}.png")
        if os.path.isfile(dst):
            return dst
        import gi
        gi.require_version("GdkPixbuf", "2.0")
        from gi.repository import GdkPixbuf
        pb = GdkPixbuf.Pixbuf.new_from_file_at_scale(src_path, size, size, True)
        pb.savev(dst, "png", [], [])
        if os.path.isfile(dst):
            return dst
    except Exception:
        pass
    return src_path


def load_apps(force=False):
    os.makedirs(CACHE_DIR, exist_ok=True)
    # Compute directory mtimes to skip rescanning when unchanged
    sig = []
    for d in APP_DIRS:
        try:
            sig.append(f"{d}:{int(os.stat(d).st_mtime)}")
        except Exception:
            pass
    sig_str = "|".join(sig)

    if not force and os.path.isfile(APPS_CACHE):
        try:
            cached = json.load(open(APPS_CACHE, encoding="utf-8"))
            if (
                cached.get("ver") == APPS_CACHE_VER
                and cached.get("sig") == sig_str
                and isinstance(cached.get("apps"), list)
            ):
                return cached["apps"]
        except Exception:
            pass

    def _exe_exists(bin_name):
        if not bin_name:
            return False
        if "/" in bin_name:
            p = os.path.expanduser(bin_name)
            return os.path.isfile(p) and os.access(p, os.X_OK)
        return shutil.which(bin_name) is not None

    def _split_desktop_exec(raw_exec):
        # Strip Flatpak file-forwarding placeholders (@@u @@, @@ %f @@, etc.) and desktop field codes
        s = re.sub(r"@@[a-zA-Z]?\s+(?:%[a-zA-Z]\s+)?@@", "", raw_exec)
        s = re.sub(r"(?<!%)(?:%[fFuUdDnNickvm])", "", s).replace("%%", "%").strip()
        try:
            toks = shlex.split(s, posix=True)
        except Exception:
            return s, []
        # Drop any leftover bare @@ tokens after splitting
        toks = [t for t in toks if t not in ("@@", "@@u", "@@U")]
        return s, toks

    seen_ids = set()
    apps = []
    for d in APP_DIRS:
        if not os.path.isdir(d):
            continue
        try:
            entries = sorted(os.scandir(d), key=lambda e: e.name)
        except Exception:
            continue
        for entry in entries:
            if not entry.is_file() or not entry.name.endswith(".desktop"):
                continue
            app_id = entry.name[:-8]
            if app_id in seen_ids:
                continue
            cp = configparser.ConfigParser(interpolation=None, strict=False)
            try:
                cp.read(entry.path, encoding="utf-8")
            except Exception:
                continue
            if not cp.has_section("Desktop Entry"):
                continue
            sec = cp["Desktop Entry"]
            if sec.get("Type", "Application") != "Application":
                continue
            if sec.get("NoDisplay", "false").lower() == "true" or sec.get("Hidden", "false").lower() == "true":
                continue
            name = sec.get("Name", "").strip()
            exec_cmd = sec.get("Exec", "").strip()
            if not name or not exec_cmd:
                continue
            try_exec = sec.get("TryExec", "").strip()
            if try_exec and not _exe_exists(try_exec):
                continue
            clean_exec, toks = _split_desktop_exec(exec_cmd)
            if not toks:
                continue
            # Validate primary executable (skipping leading KEY=VAL env assignments or `env`)
            i = 0
            while i < len(toks) and "=" in toks[i] and not toks[i].startswith("/"):
                i += 1
            if i < len(toks) and toks[i] == "env":
                i += 1
                while i < len(toks) and (toks[i].startswith("-") or "=" in toks[i]):
                    i += 1
            bin0 = toks[i] if i < len(toks) else ""
            if bin0 and not _exe_exists(bin0):
                # Do not let a broken local override shadow a working system .desktop entry
                continue
            generic = sec.get("GenericName", "").strip()
            comment = sec.get("Comment", "").strip()
            keywords = sec.get("Keywords", "").replace(";", " ").strip()
            term = sec.get("Terminal", "false").lower() == "true"
            work_dir = sec.get("Path", "").strip()
            if work_dir and not os.path.isdir(os.path.expanduser(work_dir)):
                work_dir = ""
            icon_raw = sec.get("Icon", "").strip()
            icon_path = cache_icon_png(resolve_icon_path(icon_raw))
            seen_ids.add(app_id)
            apps.append({
                "id": f"app:{app_id}",
                "desktop_id": app_id,
                "name": name,
                "sub": generic or comment or app_id,
                "keywords": keywords,
                "exec": clean_exec,
                "exec_args": toks,
                "path": os.path.expanduser(work_dir) if work_dir else "",
                "terminal": term,
                "icon": icon_path,
                "glyph": "󰀻",
            })

    apps.sort(key=lambda a: a["name"].lower())
    try:
        with open(APPS_CACHE, "w", encoding="utf-8") as f:
            json.dump({"ver": APPS_CACHE_VER, "sig": sig_str, "apps": apps}, f)
    except Exception:
        pass
    return apps


def load_recent():
    try:
        return json.load(open(HIST_FILE, encoding="utf-8"))
    except Exception:
        return {}


def bump_recent(item_id):
    os.makedirs(os.path.dirname(HIST_FILE), exist_ok=True)
    rec = load_recent()
    rec[item_id] = int(rec.get(item_id, 0)) + 1
    try:
        with open(HIST_FILE, "w", encoding="utf-8") as f:
            json.dump(rec, f)
    except Exception:
        pass


def load_windows():
    try:
        out = subprocess.run(["hyprctl", "clients", "-j"], capture_output=True, text=True, timeout=1.5).stdout
        clients = json.loads(out or "[]")
    except Exception:
        return []
    wins = []
    for c in clients:
        addr = str(c.get("address") or "")
        title = str(c.get("title") or "").strip()
        cls = str(c.get("class") or "").strip()
        ws = (c.get("workspace") or {}).get("name", "")
        if not addr or not (title or cls):
            continue
        wins.append({
            "id": f"win:{addr}",
            "address": addr,
            "name": (title or cls),
            "sub": f"{cls} · WS {ws}".strip(" ·"),
            "icon": resolve_icon_path(cls),
            "glyph": "󰖯",
            "cls": cls,
        })
    return wins


def score_item(q, name, sub="", extra=""):
    if not q:
        return 1
    nl = name.lower()
    sl = sub.lower()
    el = extra.lower()
    if nl == q:
        return 1000
    if nl.startswith(q):
        return 500
    if q in nl:
        return 220
    if q in sl:
        return 100
    if q in el:
        return 60
    words = re.split(r"[\s\-_]+", nl)
    acro = "".join(w[0] for w in words if w)
    if q in acro:
        return 45
    return 0


def read_file_str(path, default=""):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except Exception:
        return default


def safe_label(s, limit=48):
    s = " ".join(str(s or "").replace("\r", " ").replace("\n", " ").split())
    if len(s) > limit:
        s = s[: limit - 1] + "…"
    return s.replace("\\", "\\\\")


def build_results(mode, query):
    q_raw = query.strip()
    eff_mode = mode
    eff_q = q_raw

    # Smart prefix shortcuts regardless of active tab
    if q_raw.startswith("="):
        eff_mode = "calc"
        eff_q = q_raw[1:].strip()
    elif q_raw.startswith("@"):
        eff_mode = "windows"
        eff_q = q_raw[1:].strip()
    elif q_raw.startswith(">"):
        eff_mode = "cmd"
        eff_q = q_raw[1:].strip()
    elif mode == "apps" and looks_like_math(q_raw):
        eff_mode = "calc"
        eff_q = q_raw

    ql = eff_q.lower()
    recent = load_recent()
    results = []

    if eff_mode == "calc":
        val = safe_eval(eff_q)
        if val is not None:
            results.append({
                "id": f"calc:{val}",
                "kind": "calc",
                "name": val,
                "sub": safe_label(f"{eff_q} = {val}  (click to copy)", 60),
                "icon": "",
                "glyph": "󰃬",
                "action": val,
            })
        return eff_mode, results

    if eff_mode == "windows":
        for w in load_windows():
            sc = score_item(ql, w["name"], w["sub"], w["cls"])
            if sc > 0:
                results.append((sc, {
                    "id": w["id"],
                    "kind": "win",
                    "name": safe_label(w["name"], 46),
                    "sub": safe_label(w["sub"], 46),
                    "icon": w["icon"],
                    "glyph": "󰖯",
                    "action": w["address"],
                }))
        results.sort(key=lambda t: (-t[0], t[1]["name"].lower()))
        return eff_mode, [r for _, r in results[:12]]

    if eff_mode == "cmd":
        for c in QUICK_CMDS:
            sc = score_item(ql, c["name"], c["sub"], c["cmd"])
            if sc > 0:
                results.append((sc, {
                    "id": c["id"],
                    "kind": "cmd",
                    "name": safe_label(c["name"], 42),
                    "sub": safe_label(c["sub"], 48),
                    "icon": "",
                    "glyph": c["icon"],
                    "action": c["cmd"],
                }))
        results.sort(key=lambda t: (-t[0], t[1]["name"].lower()))
        # No query: show every command alphabetically, not a truncated set.
        items = [r for _, r in (results if not eff_q else results[:11])]
        if eff_q:
            items.append({
                "id": f"run:{eff_q}",
                "kind": "run",
                "name": safe_label(f"Run: {eff_q}", 46),
                "sub": "Execute shell command",
                "icon": "",
                "glyph": "󰆍",
                "action": eff_q,
            })
        return eff_mode, items

    # Apps mode. With no query, the drawer is a browsable app list:
    # most-launched apps first (ties alphabetical), then every remaining
    # app in alphabetical order. Nothing is hidden behind typing.
    def app_item(a):
        return {
            "id": a["id"],
            "kind": "app",
            "name": safe_label(a["name"], 42),
            "sub": safe_label(a["sub"], 48),
            "icon": a["icon"],
            "glyph": a["glyph"],
            "action": a["desktop_id"],
        }

    apps = load_apps()
    if not ql:
        def launch_count(a):
            try:
                return int(recent.get(a["id"], 0))
            except (TypeError, ValueError):
                return 0

        frequent = sorted(
            (a for a in apps if launch_count(a) > 0),
            key=lambda a: (-launch_count(a), a["name"].lower()),
        )
        frequent_ids = {a["id"] for a in frequent}
        rest = sorted(
            (a for a in apps if a["id"] not in frequent_ids),
            key=lambda a: a["name"].lower(),
        )
        return eff_mode, [app_item(a) for a in frequent + rest]

    # Searching keeps relevance first, with launch frequency as a boost.
    for a in apps:
        sc = score_item(ql, a["name"], a["sub"], f"{a['desktop_id']} {a['keywords']}")
        if sc > 0:
            boost = min(300, int(recent.get(a["id"], 0)) * 20)
            results.append((sc + boost, app_item(a)))
    results.sort(key=lambda t: (-t[0], t[1]["name"].lower()))
    return eff_mode, [r for _, r in results[:12]]


def annotate_selection(items, sel, offset=0):
    if not items:
        return 0, 0, []
    n = len(items)
    sel = max(0, min(int(sel), n - 1))
    offset = max(0, min(int(offset), max(0, n - VIEW_SIZE)))
    if sel < offset:
        offset = sel
    elif sel >= offset + VIEW_SIZE:
        offset = sel - VIEW_SIZE + 1
    out = []
    for i, it in enumerate(items):
        d = dict(it)
        d["idx"] = i
        d["selected"] = (i == sel)
        out.append(d)
    return sel, offset, out


def save_items_cache(mode, eff_mode, query, sel, offset, items):
    try:
        with open(SEL_FILE, "w", encoding="utf-8") as f:
            f.write(str(sel))
        with open(ITEMS_CACHE, "w", encoding="utf-8") as f:
            json.dump({
                "mode": mode,
                "eff_mode": eff_mode,
                "query": query,
                "sel": sel,
                "offset": offset,
                "items": items,
            }, f)
    except Exception:
        pass


def push(mode=None, query=None, update_query=False, sel=0, abort_if_open=False):
    if mode is None:
        mode = read_file_str(MODE_FILE, "apps").strip() or "apps"
    if query is None:
        query = read_file_str(QUERY_FILE, "")
    eff_mode, raw_items = build_results(mode, query)
    sel, offset, all_items = annotate_selection(raw_items, sel, 0)
    if abort_if_open and os.path.exists(OPEN_FLAG):
        return False
    save_items_cache(mode, eff_mode, query, sel, offset, all_items)
    vis_items = all_items[offset : offset + VIEW_SIZE]
    pos_label = f"{sel + 1}/{len(all_items)}" if len(all_items) > VIEW_SIZE else ""
    payload = json.dumps({
        "mode": eff_mode,
        "count": len(all_items),
        "sel": sel,
        "pos_label": pos_label,
        "items": vis_items,
    })
    eww_cfg = os.path.expanduser("~/.config/eww")
    args = ["eww", "--config", eww_cfg, "--no-daemonize", "update", f"launcher_mode={mode}", f"launcher_data={payload}"]
    if update_query:
        args.append(f"launcher_query={query}")
    if abort_if_open and os.path.exists(OPEN_FLAG):
        return False
    try:
        subprocess.run(
            args,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1.5,
        )
    except Exception:
        return False
    return True


def move_sel(delta):
    try:
        cached = json.load(open(ITEMS_CACHE, encoding="utf-8"))
        items = cached.get("items") or []
        if not items:
            return
        cur = int(cached.get("sel", 0))
        offset = int(cached.get("offset", 0))
        sel = (cur + delta) % len(items)
        mode = cached.get("mode", "apps")
        eff_mode = cached.get("eff_mode", mode)
        query = cached.get("query", "")
        sel, offset, new_items = annotate_selection(items, sel, offset)
        save_items_cache(mode, eff_mode, query, sel, offset, new_items)
        vis_items = new_items[offset : offset + VIEW_SIZE]
        pos_label = f"{sel + 1}/{len(new_items)}" if len(new_items) > VIEW_SIZE else ""
        payload = json.dumps({
            "mode": eff_mode,
            "count": len(new_items),
            "sel": sel,
            "pos_label": pos_label,
            "items": vis_items,
        })
        eww_cfg = os.path.expanduser("~/.config/eww")
        subprocess.run(
            ["eww", "--config", eww_cfg, "--no-daemonize", "update", f"launcher_data={payload}"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1.5,
        )
    except Exception:
        pass


def _log_launch_error(msg):
    try:
        with open(LAUNCHER_LOG, "a", encoding="utf-8") as f:
            f.write(f"[{time.strftime('%Y-%m-%d %H:%M:%S')}] {msg}\n")
    except Exception:
        pass


def _launch_env():
    env = os.environ.copy()
    local_bin = os.path.expanduser("~/.local/bin")
    cur_path = env.get("PATH", "/usr/local/bin:/usr/bin:/bin")
    if local_bin not in cur_path.split(":"):
        env["PATH"] = f"{local_bin}:{cur_path}"
    return env


def exec_item(item_id):
    # Free keyboard submap immediately before launching anything
    subprocess.run(["hyprctl", "dispatch", 'hl.dsp.submap("reset")'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    popup_sh = os.path.expanduser("~/.config/eww/scripts/popup.sh")
    osd_sh = os.path.expanduser("~/.config/eww/scripts/osd.sh")
    # Single clean fade-out (~150ms); launch once the drawer has cleared.
    try:
        open("/run/user/1000/eww-launching", "w").close()
    except Exception:
        pass
    subprocess.Popen([popup_sh, "close-launcher"], start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(0.18)
    env = _launch_env()

    if item_id.startswith("calc:"):
        val = item_id[5:]
        subprocess.run(["wl-copy", "--", val], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.Popen([osd_sh, "show", "󰃬", val, "-1"], start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return

    if item_id.startswith("win:"):
        addr = item_id[4:]
        res = subprocess.run(
            ["hyprctl", "dispatch", f'hl.dsp.focus({{ window = "address:{addr}" }})'],
            capture_output=True, text=True,
        )
        if res.returncode != 0:
            subprocess.run(["hyprctl", "dispatch", "focuswindow", f"address:{addr}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return

    if item_id.startswith("cmd:"):
        for c in QUICK_CMDS:
            if c["id"] == item_id:
                try:
                    subprocess.Popen(c["cmd"], shell=True, env=env, start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                except Exception as e:
                    _log_launch_error(f"cmd {item_id} failed: {e}")
                return
        return

    if item_id.startswith("run:"):
        cmdline = item_id[4:]
        try:
            subprocess.Popen(cmdline, shell=True, env=env, start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except Exception as e:
            _log_launch_error(f"run {cmdline!r} failed: {e}")
        return

    if item_id.startswith("app:"):
        target_id = item_id[4:]
        bump_recent(item_id)
        for a in load_apps():
            if a["desktop_id"] == target_id:
                args = list(a.get("exec_args") or [])
                cwd = a.get("path") or None
                try:
                    err_fh = open(LAUNCHER_LOG, "a", encoding="utf-8")
                except Exception:
                    err_fh = subprocess.DEVNULL
                try:
                    if args:
                        # Handle leading KEY=VAL env assignments without invoking a shell
                        idx = 0
                        proc_env = env.copy()
                        while idx < len(args) and "=" in args[idx] and not args[idx].startswith("/"):
                            k, v = args[idx].split("=", 1)
                            if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", k):
                                proc_env[k] = v
                                idx += 1
                            else:
                                break
                        cmd_args = args[idx:]
                        if a.get("terminal"):
                            cmd_args = ["kitty", "-e"] + cmd_args
                        subprocess.Popen(
                            cmd_args,
                            cwd=cwd,
                            env=proc_env,
                            start_new_session=True,
                            stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL,
                            stderr=err_fh,
                        )
                    else:
                        cmd = a["exec"]
                        if a.get("terminal"):
                            cmd = f"kitty -e {cmd}"
                        subprocess.Popen(
                            cmd,
                            shell=True,
                            cwd=cwd,
                            env=env,
                            start_new_session=True,
                            stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL,
                            stderr=err_fh,
                        )
                except Exception as e:
                    _log_launch_error(f"app {target_id} ({args or a.get('exec')}) failed: {e}")
                    subprocess.Popen([osd_sh, "show", "󰀨", f"Failed: {a['name']}", "-1"], start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                finally:
                    if hasattr(err_fh, "close"):
                        err_fh.close()
                return
        _log_launch_error(f"app {target_id} not found in cache")


def _touch_ready():
    try:
        with open(READY_FILE, "w", encoding="utf-8") as f:
            f.write("1")
    except Exception:
        pass


def _clear_ready():
    try:
        os.unlink(READY_FILE)
    except OSError:
        pass


KEY_MAP = {
    "space": " ",
    "minus": "-",
    "underscore": "_",
    "equal": "=",
    "plus": "+",
    "bracketleft": "[",
    "bracketright": "]",
    "braceleft": "{",
    "braceright": "}",
    "backslash": "\\",
    "bar": "|",
    "semicolon": ";",
    "colon": ":",
    "apostrophe": "'",
    "quotedbl": '"',
    "comma": ",",
    "less": "<",
    "period": ".",
    "greater": ">",
    "slash": "/",
    "question": "?",
    "grave": "`",
    "asciitilde": "~",
    "exclam": "!",
    "at": "@",
    "numbersign": "#",
    "dollar": "$",
    "percent": "%",
    "asciicircum": "^",
    "ampersand": "&",
    "asterisk": "*",
    "parenleft": "(",
    "parenright": ")",
}


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "open"
    if cmd == "open":
        with open(MODE_FILE, "w", encoding="utf-8") as f:
            f.write("apps")
        with open(QUERY_FILE, "w", encoding="utf-8") as f:
            f.write("")
        push("apps", "", update_query=True, sel=0)
        _touch_ready()
    elif cmd == "open-bg":
        if read_file_str(QUERY_FILE, "") != "" or read_file_str(MODE_FILE, "apps").strip() != "apps":
            return
        if push("apps", "", update_query=False, sel=0):
            _touch_ready()
    elif cmd == "warm":
        if os.path.exists(OPEN_FLAG):
            return
        with open(MODE_FILE, "w", encoding="utf-8") as f:
            f.write("apps")
        with open(QUERY_FILE, "w", encoding="utf-8") as f:
            f.write("")
        if push("apps", "", update_query=True, sel=0, abort_if_open=True) and not os.path.exists(OPEN_FLAG):
            _touch_ready()
    elif cmd == "mode":
        _clear_ready()
        m = sys.argv[2] if len(sys.argv) > 2 else "apps"
        if m not in MODE_ORDER:
            m = "apps"
        with open(MODE_FILE, "w", encoding="utf-8") as f:
            f.write(m)
        push(m, None, sel=0)
    elif cmd in ("cycle-mode", "cycle-mode-prev"):
        _clear_ready()
        cur = read_file_str(MODE_FILE, "apps").strip() or "apps"
        idx = MODE_ORDER.index(cur) if cur in MODE_ORDER else 0
        delta = 1 if cmd == "cycle-mode" else -1
        m = MODE_ORDER[(idx + delta) % len(MODE_ORDER)]
        with open(MODE_FILE, "w", encoding="utf-8") as f:
            f.write(m)
        push(m, None, sel=0)
    elif cmd == "move":
        _clear_ready()
        direction = sys.argv[2] if len(sys.argv) > 2 else "down"
        move_sel(1 if direction == "down" else -1)
    elif cmd == "type":
        _clear_ready()
        ch = sys.argv[2] if len(sys.argv) > 2 else ""
        q = read_file_str(QUERY_FILE, "") + ch
        with open(QUERY_FILE, "w", encoding="utf-8") as f:
            f.write(q)
        push(None, q, update_query=True, sel=0)
    elif cmd == "type-key":
        _clear_ready()
        key = sys.argv[2] if len(sys.argv) > 2 else ""
        ch = KEY_MAP.get(key, key if len(key) == 1 else "")
        if not ch:
            return
        q = read_file_str(QUERY_FILE, "") + ch
        with open(QUERY_FILE, "w", encoding="utf-8") as f:
            f.write(q)
        push(None, q, update_query=True, sel=0)
    elif cmd == "backspace":
        _clear_ready()
        q = read_file_str(QUERY_FILE, "")[:-1]
        with open(QUERY_FILE, "w", encoding="utf-8") as f:
            f.write(q)
        push(None, q, update_query=True, sel=0)
    elif cmd == "search":
        _clear_ready()
        q = " ".join(sys.argv[2:])
        with open(QUERY_FILE, "w", encoding="utf-8") as f:
            f.write(q)
        push(None, q, sel=0)
    elif cmd == "accept":
        _clear_ready()
        q = " ".join(sys.argv[2:]) if len(sys.argv) > 2 else read_file_str(QUERY_FILE, "")
        mode = read_file_str(MODE_FILE, "apps").strip() or "apps"
        # Use cached selection if query matches; otherwise launch top match immediately
        try:
            cached = json.load(open(ITEMS_CACHE, encoding="utf-8"))
            if cached.get("query") == q and cached.get("mode") == mode and cached.get("items"):
                sel = max(0, min(int(cached.get("sel", 0)), len(cached["items"]) - 1))
                exec_item(cached["items"][sel]["id"])
                return
        except Exception:
            pass
        _, items = build_results(mode, q)
        if items:
            exec_item(items[0]["id"])
    elif cmd == "launch":
        _clear_ready()
        if len(sys.argv) > 2:
            exec_item(" ".join(sys.argv[2:]))
    elif cmd == "launch-idx":
        _clear_ready()
        if len(sys.argv) > 2:
            try:
                idx = int(sys.argv[2])
                cached = json.load(open(ITEMS_CACHE, encoding="utf-8"))
                items = cached.get("items") or []
                if 0 <= idx < len(items):
                    exec_item(items[idx]["id"])
            except Exception as e:
                _log_launch_error(f"launch-idx {sys.argv[2]} failed: {e}")
    elif cmd == "rebuild":
        load_apps(force=True)
        push()
    elif cmd == "get":
        mode = read_file_str(MODE_FILE, "apps").strip() or "apps"
        query = read_file_str(QUERY_FILE, "")
        eff_mode, items = build_results(mode, query)
        print(json.dumps({"mode": eff_mode, "count": len(items), "items": items}))


if __name__ == "__main__":
    main()
