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

import gi
from gi.repository import GLib, Gio

DND_FILE = os.path.expanduser("~/.local/state/quickshell/notifications.json")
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


def empty_payload():
    return {
        "active": False,
        "id": 0,
        "app": "",
        "summary": "",
        "body": "",
        "text": "",
        "markup": "",
        "icon": "󰂚",
        "urgency": 1,
    }


def emit(payload):
    try:
        sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
        sys.stdout.flush()
    except BrokenPipeError:
        os._exit(0)


def is_dnd():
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
        self.reg_id = 0
        self.owner_id = 0
        self.node_info = Gio.DBusNodeInfo.new_for_xml(INTROSPECTION_XML)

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
        emit(empty_payload())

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
        emit(empty_payload())

    def cancel_timer(self):
        if self.timer_id:
            try:
                GLib.source_remove(self.timer_id)
            except Exception:
                pass
            self.timer_id = 0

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
        nid = self.current_id
        self.current_id = 0
        emit(empty_payload())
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

            self.cancel_timer()
            self.current_id = nid
            emit({
                "active": True,
                "id": nid,
                "app": c_app,
                "summary": c_sum,
                "body": c_body,
                "text": plain,
                "markup": markup,
                "icon": icon,
                "urgency": urgency,
            })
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
        loop.quit()

    signal.signal(signal.SIGTERM, _quit)
    signal.signal(signal.SIGINT, _quit)
    server.start()
    loop.run()


if __name__ == "__main__":
    main()
