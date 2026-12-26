#!/usr/bin/env python3
"""Minimal org.freedesktop.Notifications daemon for Eww centered notch bar.

Runs directly as an Eww `deflisten` stream:
- Replaces dunst cleanly on session DBus (with ALLOW_REPLACEMENT).
- Respects Control Center DND state (~/.local/state/quickshell/notifications.json).
- Emits JSON lines immediately on Notify / CloseNotification / 2.8s timeout.
- Supports urgent/critical icon accents and safe Pango/HTML stripping.
- Zero polling, zero extra child processes.
"""

import html
import json
import os
import re
import signal
import sys
import time

import gi
from gi.repository import GLib, Gio

DND_FILE = os.path.expanduser("~/.local/state/eww/notifications.json")
LEGACY_DND_FILE = os.path.expanduser("~/.local/state/quickshell/notifications.json")
HIST_FILE = os.path.expanduser("~/.local/state/eww/notif-history.json")
MAX_HISTORY = 20
DISMISS_MS = int(os.environ.get("EWW_NOTIF_MS", "2800"))
MAX_CHARS = 72
TAG_RE = re.compile(r"<[^>]+>")

INTROSPECTION_XML = """
<node>
  <interface name="org.freedesktop.Notifications">
    <method name="Notify">
      <arg type="s" name="app_name" direction="in"/>
      <arg type="u" name="replaces_id" direction="in"/>
      <arg type="s" name="app_icon" direction="in"/>
      <arg type="s" name="summary" direction="in"/>
      <arg type="s" name="body" direction="in"/>
      <arg type="as" name="actions" direction="in"/>
      <arg type="a{sv}" name="hints" direction="in"/>
      <arg type="i" name="expire_timeout" direction="in"/>
      <arg type="u" name="id" direction="out"/>
    </method>
    <method name="CloseNotification">
      <arg type="u" name="id" direction="in"/>
    </method>
    <method name="ClearHistory"/>
    <method name="DismissHistory">
      <arg type="s" name="hid" direction="in"/>
    </method>
    <method name="RefreshHistory"/>
    <method name="GetCapabilities">
      <arg type="as" name="capabilities" direction="out"/>
    </method>
    <method name="GetServerInformation">
      <arg type="s" name="name" direction="out"/>
      <arg type="s" name="vendor" direction="out"/>
      <arg type="s" name="version" direction="out"/>
      <arg type="s" name="spec_version" direction="out"/>
    </method>
    <signal name="NotificationClosed">
      <arg type="u" name="id"/>
      <arg type="u" name="reason"/>
    </signal>
    <signal name="ActionInvoked">
      <arg type="u" name="id"/>
      <arg type="s" name="action_key"/>
    </signal>
  </interface>
</node>
"""

APP_ICONS = (
    ("discord", "󰙯"),
    ("telegram", "󰔁"),
    ("whatsapp", "󰖣"),
    ("spotify", "󰓋"),
    ("lastwave", "󰎈"),
    ("brave", "󰖠"),
    ("firefox", "󰈹"),
    ("chrome", "󰊹"),
    ("network", "󰤨"),
    ("nm-applet", "󰤨"),
    ("bluetooth", "󰂯"),
    ("battery", "󰁹"),
    ("volume", "󰕾"),
    ("audio", "󰕾"),
    ("brightness", "󰃠"),
    ("screenshot", "󰄀"),
    ("grim", "󰄀"),
    ("qdeck", "󰄀"),
    ("code", "󰨞"),
    ("terminal", "󰆍"),
    ("kitty", "󰆍"),
)


def format_ago(ts):
    diff = max(0, int(time.time() - float(ts or 0)))
    if diff < 60:
        return "now"
    if diff < 3600:
        return f"{diff // 60}m"
    if diff < 86400:
        return f"{diff // 3600}h"
    return f"{diff // 86400}d"


def load_history():
    try:
        data = json.load(open(HIST_FILE, "r", encoding="utf-8"))
        if isinstance(data, list):
            return data[:MAX_HISTORY]
    except Exception:
        pass
    return []


def save_history(items):
    try:
        os.makedirs(os.path.dirname(HIST_FILE), exist_ok=True)
        tmp = HIST_FILE + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(items[:MAX_HISTORY], f, ensure_ascii=False)
        os.replace(tmp, HIST_FILE)
    except Exception:
        pass


def history_view(items):
    out = []
    for it in items[:MAX_HISTORY]:
        ts = float(it.get("ts", 0))
        hid = str(it.get("hid") or f'{it.get("id", 0)}-{int(ts * 1000)}')
        out.append({
            "hid": hid,
            "id": int(it.get("id", 0)),
            "app": str(it.get("app", "")),
            "summary": str(it.get("summary", "")).replace("\\", "\\\\"),
            "body": str(it.get("body", "")).replace("\\", "\\\\"),
            "icon": str(it.get("icon", "󰂚")),
            "urgency": int(it.get("urgency", 1)),
            "ts": ts,
            "ago": format_ago(ts),
        })
    return out


def empty_payload(history=None, clock_hidden=False):
    hv = history_view(history or [])
    return {
        "active": False,
        "clock_hidden": bool(clock_hidden),
        "id": 0,
        "app": "",
        "summary": "",
        "body": "",
        "text": "",
        "markup": "",
        "icon": "󰂚",
        "urgency": 1,
        "count": len(hv),
        "history": hv,
    }


def emit(payload):
    try:
        sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
        sys.stdout.flush()
    except BrokenPipeError:
        os._exit(0)


def is_dnd():
    if not os.path.exists(DND_FILE) and os.path.exists(LEGACY_DND_FILE):
        try:
            os.makedirs(os.path.dirname(DND_FILE), exist_ok=True)
            with open(LEGACY_DND_FILE, "r", encoding="utf-8") as src, open(DND_FILE, "w", encoding="utf-8") as dst:
                dst.write(src.read())
        except Exception:
            pass
    try:
        with open(DND_FILE, "r", encoding="utf-8") as f:
            return bool(json.load(f).get("dnd") is True)
    except Exception:
        return False


def clean_text(s):
    if not s:
        return ""
    s = html.unescape(TAG_RE.sub("", str(s)))
    return " ".join(s.replace("\r", " ").replace("\n", " ").split())


def pick_icon(app_name, summary, urgency):
    if urgency == 2:
        return "󰀦"
    hay = f"{app_name} {summary}".lower()
    if "discharging" in hay:
        return "󰁾"
    if "charging" in hay and "not charging" not in hay:
        return "󱐋"
    for key, glyph in APP_ICONS:
        if key in hay:
            return glyph
    return "󰂚"


def build_markup(summary, body, urgency):
    # Trim combined text cleanly so the centered notch stays sleek
    if summary and body and body.lower() != summary.lower():
        combined = f"{summary} · {body}"
        if len(combined) > MAX_CHARS:
            # Keep full summary where possible, trim body with ellipsis
            avail = max(8, MAX_CHARS - len(summary) - 4)
            if len(summary) >= MAX_CHARS - 10:
                summary = summary[: MAX_CHARS - 1] + "…"
                body = ""
            else:
                body = body[:avail].rstrip() + "…"
        if body:
            sc = "#f26d6d" if urgency == 2 else "#ffffff"
            return (
                f'<span foreground="{sc}" weight="semibold">{html.escape(summary)}</span>'
                f'<span foreground="#b4b4bc"> · {html.escape(body)}</span>'
            )
    text = summary or body or "Notification"
    if len(text) > MAX_CHARS:
        text = text[: MAX_CHARS - 1].rstrip() + "…"
    sc = "#f26d6d" if urgency == 2 else "#ffffff"
    return f'<span foreground="{sc}" weight="semibold">{html.escape(text)}</span>'


class NotchNotifyServer:
    def __init__(self, loop):
        self.loop = loop
        self.conn = None
        self.next_id = 1
        self.current_id = 0
        self.timer_id = 0
        self.stage_timer_id = 0
        self.clock_hidden = False
        self.reg_id = 0
        self.owner_id = 0
        self.active_payload = None
        self.pending_payload = None
        self.history = load_history()
        self.node_info = Gio.DBusNodeInfo.new_for_xml(INTROSPECTION_XML)

    def current_payload(self):
        hv = history_view(self.history)
        if self.active_payload:
            p = dict(self.active_payload)
            p["clock_hidden"] = True
            p["count"] = len(hv)
            p["history"] = hv
            return p
        return empty_payload(self.history, clock_hidden=self.clock_hidden)

    def start(self):
        self.owner_id = Gio.bus_own_name(
            Gio.BusType.SESSION,
            "org.freedesktop.Notifications",
            Gio.BusNameOwnerFlags.ALLOW_REPLACEMENT | Gio.BusNameOwnerFlags.REPLACE,
            self.on_bus_acquired,
            None,
            self.on_name_lost,
        )
        # Emit initial idle state immediately for Eww
        emit(empty_payload(self.history))

    def on_bus_acquired(self, conn, _name):
        self.conn = conn
        self.reg_id = conn.register_object(
            "/org/freedesktop/Notifications",
            self.node_info.interfaces[0],
            self.on_method_call,
            None,
            None,
        )

    def on_name_lost(self, _conn, _name):
        # Yield cleanly if another daemon replaces us
        self.cancel_timer()
        self.cancel_stage_timer()
        self.clock_hidden = False
        self.active_payload = None
        self.pending_payload = None
        emit(empty_payload(self.history, clock_hidden=False))

    def cancel_timer(self):
        if self.timer_id:
            try:
                GLib.source_remove(self.timer_id)
            except Exception:
                pass
            self.timer_id = 0

    def cancel_stage_timer(self):
        if self.stage_timer_id:
            try:
                GLib.source_remove(self.stage_timer_id)
            except Exception:
                pass
            self.stage_timer_id = 0

    def _show_staged(self):
        self.stage_timer_id = 0
        if self.pending_payload:
            self.active_payload = self.pending_payload
            self.pending_payload = None
            emit(self.current_payload())
            self.timer_id = GLib.timeout_add(DISMISS_MS, self.on_timeout)
        return False

    def _restore_clock(self):
        self.stage_timer_id = 0
        if not self.active_payload and not self.pending_payload:
            self.clock_hidden = False
            emit(empty_payload(self.history, clock_hidden=False))
        return False

    def emit_closed_signal(self, nid, reason):
        if self.conn and nid:
            try:
                self.conn.emit_signal(
                    None,
                    "/org/freedesktop/Notifications",
                    "org.freedesktop.Notifications",
                    "NotificationClosed",
                    GLib.Variant("(uu)", (int(nid), int(reason))),
                )
            except Exception:
                pass

    def dismiss(self, reason=1):
        self.cancel_timer()
        self.cancel_stage_timer()
        nid = self.current_id
        self.current_id = 0
        self.active_payload = None
        self.pending_payload = None
        # Step 1: smoothly retract notification pill while clock stays hidden
        self.clock_hidden = True
        emit(empty_payload(self.history, clock_hidden=True))
        # Step 2: once notification pill has collapsed, smoothly reveal clock back centered
        self.stage_timer_id = GLib.timeout_add(165, self._restore_clock)
        if nid:
            self.emit_closed_signal(nid, reason)
        return False

    def on_timeout(self):
        self.timer_id = 0
        return self.dismiss(reason=1)

    def on_method_call(self, _conn, _sender, _obj_path, _iface, method, params, invocation):
        if method == "GetCapabilities":
            invocation.return_value(
                GLib.Variant("(as)", (["body", "body-markup", "persistence", "actions"],))
            )
            return

        if method == "GetServerInformation":
            invocation.return_value(
                GLib.Variant("(ssss)", ("eww-notch-notify", "eww-config", "1.0", "1.2"))
            )
            return

        if method == "CloseNotification":
            nid = int(params.unpack()[0])
            if nid == 0 or nid == self.current_id:
                self.dismiss(reason=3)
            invocation.return_value(None)
            return

        if method == "ClearHistory":
            self.history = []
            save_history(self.history)
            emit(self.current_payload())
            invocation.return_value(None)
            return

        if method == "DismissHistory":
            target_hid = str(params.unpack()[0])
            self.history = [
                it for it in self.history
                if str(it.get("hid") or f'{it.get("id", 0)}-{int(float(it.get("ts", 0)) * 1000)}') != target_hid
            ]
            save_history(self.history)
            emit(self.current_payload())
            invocation.return_value(None)
            return

        if method == "RefreshHistory":
            emit(self.current_payload())
            invocation.return_value(None)
            return

        if method == "Notify":
            app_name, replaces_id, _app_icon, summary, body, _actions, hints, _timeout = params.unpack()
            urgency = 1
            if isinstance(hints, dict) and "urgency" in hints:
                try:
                    urgency = int(hints["urgency"])
                except Exception:
                    urgency = 1

            nid = int(replaces_id) if int(replaces_id) > 0 else self.next_id
            if int(replaces_id) <= 0:
                self.next_id += 1

            # Respect Control Center DND (critical alerts still pass through)
            if is_dnd() and urgency < 2:
                invocation.return_value(GLib.Variant("(u)", (nid,)))
                return

            c_app = clean_text(app_name)
            c_sum = clean_text(summary)
            c_body = clean_text(body)
            icon = pick_icon(c_app, c_sum, urgency)
            markup = build_markup(c_sum, c_body, urgency)
            plain = f"{c_sum} · {c_body}" if (c_sum and c_body) else (c_sum or c_body or "Notification")

            # Persist notification into rolling history
            now_ts = time.time()
            hid = f"{nid}-{int(now_ts * 1000)}"
            self.history.insert(0, {
                "hid": hid,
                "id": nid,
                "app": c_app,
                "summary": c_sum or c_app or "Notification",
                "body": c_body,
                "icon": icon,
                "urgency": urgency,
                "ts": now_ts,
            })
            self.history = self.history[:MAX_HISTORY]
            save_history(self.history)

            payload = {
                "active": True,
                "clock_hidden": True,
                "id": nid,
                "app": c_app,
                "summary": c_sum,
                "body": c_body,
                "text": plain,
                "markup": markup,
                "icon": icon,
                "urgency": urgency,
            }

            self.cancel_timer()
            self.cancel_stage_timer()
            self.current_id = nid
            if not self.clock_hidden and not self.active_payload:
                # Step 1: smoothly fade & collapse the clock out of center first
                self.clock_hidden = True
                self.pending_payload = payload
                emit(empty_payload(self.history, clock_hidden=True))
                # Step 2: once clock is gone, symmetrically expand notification from dead center
                self.stage_timer_id = GLib.timeout_add(115, self._show_staged)
            else:
                self.clock_hidden = True
                self.pending_payload = None
                self.active_payload = payload
                emit(self.current_payload())
                self.timer_id = GLib.timeout_add(DISMISS_MS, self.on_timeout)
            invocation.return_value(GLib.Variant("(u)", (nid,)))
            return

        invocation.return_dbus_error(
            "org.freedesktop.DBus.Error.UnknownMethod", f"Unknown method {method}"
        )


def main():
    loop = GLib.MainLoop()
    server = NotchNotifyServer(loop)

    def _quit(*_):
        server.cancel_timer()
        server.cancel_stage_timer()
        loop.quit()

    signal.signal(signal.SIGTERM, _quit)
    signal.signal(signal.SIGINT, _quit)
    server.start()
    loop.run()


if __name__ == "__main__":
    main()
