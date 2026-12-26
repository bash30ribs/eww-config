#!/usr/bin/env python3
"""Parse active Hyprland Lua keybinds and touchpad gestures cleanly for Eww cheatsheet."""

import glob
import json
import os
import re
import sys

HYPR_DIR = os.path.expanduser("~/.config/hypr")

BIND_RE = re.compile(r'hl\.bind\(\s*"([^"]+)"\s*,\s*([^,\n]+)')

LABELS = [
    ("ALT + SPACE", "App Launcher (Apps / Win / Calc / Cmd)"),
    ("SUPER + D", "App Launcher"),
    ("SUPER + R", "App Launcher"),
    ("SUPER + RETURN", "Open Terminal (Kitty)"),
    ("SUPER + E", "File Manager (Nautilus)"),
    ("SUPER + SHIFT + B", "Default Web Browser"),
    ("SUPER + SHIFT + T", "System Activity (btop)"),
    ("SUPER + C", "Control Center"),
    ("SUPER + V", "Clipboard Drawer"),
    ("SUPER + B", "Toggle Top Notch Bar"),
    ("SUPER + ESCAPE", "Power Menu (Session / Themes / Wallpapers)"),
    ("SUPER + SPACE", "Wallpaper Picker"),
    ("SUPER + ALT + SPACE", "Theme Picker"),
    ("SUPER + SHIFT + W", "Cycle Bar Style (Notch / Island / Compact)"),
    ("SUPER + N", "Toggle Night Light Filter"),
    ("SUPER + SLASH", "Keyboard & Gesture Cheatsheet"),
    ("SUPER + SHIFT + R", "Toggle Display Hz (60 / 165 Hz)"),
    ("SUPER + ALT + B", "Toggle Compositor Blur"),
    ("SUPER + SHIFT + C", "Create Web App (Shortcut)"),
    ("SUPER + L", "Lock Screen (Hyprlock)"),
    ("SUPER + Q", "Close Active Window"),
    ("SUPER + M", "Exit Hyprland Session"),
    ("SUPER + T", "Toggle Floating Window"),
    ("SUPER + P", "Toggle Pseudo-Tiling"),
    ("SUPER + F", "Fullscreen Window"),
    ("SUPER + ALT + F", "Maximize Window"),
    ("SUPER + J", "Toggle Split Orientation"),
    ("SUPER + G", "Toggle Tabbed Window Group"),
    ("SUPER + GRAVE", "Toggle Scratchpad Workspace"),
    ("SUPER + ALT + GRAVE", "Send Window to Scratchpad"),
    ("SUPER + SHIFT + GRAVE", "Send Silently to Scratchpad"),
    ("SUPER + TAB", "Previous Workspace"),
    ("ALT + TAB", "Cycle Active Windows"),
    ("ALT + SHIFT + TAB", "Cycle Windows Reverse"),
    ("PRINT", "Instant Full Screenshot"),
    ("SHIFT + PRINT", "Instant Region Screenshot"),
    ("SUPER + SHIFT + S", "Snipping & Screen Recorder HUD"),
    ("SUPER + SHIFT + P", "Screen Color Picker (Hex -> Clipboard)"),
    ("XF86AUDIORAISEVOLUME", "Volume Up (+1% with Shift)"),
    ("XF86AUDIOLOWERVOLUME", "Volume Down (+1% with Shift)"),
    ("XF86AUDIOMUTE", "Mute Output"),
    ("XF86AUDIOMICMUTE", "Mute Microphone"),
    ("XF86MONBRIGHTNESSUP", "Brightness Up (+1% with Shift)"),
    ("XF86MONBRIGHTNESSDOWN", "Brightness Down (+1% with Shift)"),
]
DESC_MAP = dict(LABELS)

NICE_MODS = {
    "SUPER": "Super",
    "ALT": "Alt",
    "SHIFT": "Shift",
    "CTRL": "Ctrl",
    "RETURN": "Enter",
    "ESCAPE": "Esc",
    "SLASH": "/",
    "GRAVE": "`",
    "PRINT": "PrtSc",
    "TAB": "Tab",
    "XF86AUDIORAISEVOLUME": "Vol +",
    "XF86AUDIOLOWERVOLUME": "Vol -",
    "XF86AUDIOMUTE": "Mute",
    "XF86AUDIOMICMUTE": "Mic Mute",
    "XF86MONBRIGHTNESSUP": "Bright +",
    "XF86MONBRIGHTNESSDOWN": "Bright -",
    "XF86AUDIONEXT": "Next Track",
    "XF86AUDIOPREV": "Prev Track",
    "XF86AUDIOPLAY": "Play / Pause",
}

def fmt_combo(raw):
    parts = [p.strip() for p in raw.split("+")]
    return " + ".join(NICE_MODS.get(p.upper(), p.title()) for p in parts)

def categorize(filename, combo):
    fn = os.path.basename(filename)
    c = combo.upper()
    if fn == "multimedia.lua" or "XF86" in c or "REFRESH" in c or c.endswith("SHIFT + R"):
        return "Media & Hardware"
    if any(k in c for k in ("PRINT", "SHIFT + S", "SHIFT + P", "SYS_REQ")):
        return "Capture & Color"
    if fn == "tiling.lua":
        return "Windows & Workspaces"
    return "Shell & Launchers"

def parse_binds():
    groups = {
        "Shell & Launchers": [],
        "Capture & Color": [],
        "Windows & Workspaces": [],
        "Media & Hardware": [],
    }
    seen = set()
    for path in sorted(glob.glob(os.path.join(HYPR_DIR, "keybinds", "*.lua"))):
        if os.path.basename(path) == "qdeck.lua":
            continue
        try:
            text = open(path, encoding="utf-8").read()
        except Exception:
            continue
        # Only top-level bindings (exclude inside define_submap blocks)
        top = text.split("hl.define_submap")[0]
        for m in BIND_RE.finditer(top):
            raw_combo, action = m.group(1).strip(), m.group(2).strip()
            norm = " + ".join(p.strip().upper() for p in raw_combo.split("+"))
            if norm in seen or norm.startswith(("CTRL + SHIFT + W", "SUPER + ALT + W", "ALT + PRINT", "SYS_REQ")):
                continue
            if norm not in DESC_MAP and "XF86" in norm:
                continue
            desc = DESC_MAP.get(norm)
            if not desc:
                if "resize" in action or "swap" in action or "focus" in action or "group" in action or "MOUSE" in norm:
                    continue
                desc = action.replace('"', "").replace("'", "")[:36]
            seen.add(norm)
            cat = categorize(path, norm)
            groups[cat].append({"keys": fmt_combo(norm), "desc": desc})

    # Add curated key summaries for grouped navigation & gestures
    groups["Windows & Workspaces"].extend([
        {"keys": "Super + 1..0", "desc": "Switch Workspace (Shift moves window)"},
        {"keys": "Super + Arrows", "desc": "Move Focus Between Windows"},
        {"keys": "Super + Drag L/R", "desc": "Move / Resize Floating Window"},
    ])
    groups["Touchpad Gestures"] = [
        {"keys": "3-Finger Left / Right", "desc": "Switch Workspace"},
        {"keys": "3-Finger Down / Up", "desc": "Cycle Clipboard Drawer / Close All"},
        {"keys": "4-Finger Up / Down", "desc": "Adjust Volume Smoothly"},
        {"keys": "4-Finger Left / Right", "desc": "Adjust Display Brightness"},
    ]
    return [
        {"title": k, "items": v}
        for k, v in groups.items()
        if v
    ]

if __name__ == "__main__":
    q = " ".join(sys.argv[1:]).strip().lower()
    sections = parse_binds()
    if q:
        filtered = []
        for s in sections:
            hits = [it for it in s["items"] if q in it["keys"].lower() or q in it["desc"].lower() or q in s["title"].lower()]
            if hits:
                filtered.append({"title": s["title"], "items": hits})
        sections = filtered
    print(json.dumps({"sections": sections, "count": sum(len(s["items"]) for s in sections)}))
