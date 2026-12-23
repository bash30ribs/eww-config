# eww-config

Minimal monochrome `#000000` obsidian notch bar and event-driven desktop widgets built with [Eww](https://github.com/elkowar/eww) for Hyprland.

## Layout

- `eww.yuck` / `eww.scss` — Root config, event-driven `deflisten` streams, and module imports
- `yuck/` — Bar, backdrop, popups, media player, clipboard drawer, power menu, and OSD widgets
  - `backdrop.yuck` — Transparent click-outside dismiss layer beneath popups/overlays
  - `bar.yuck` — Flush top-center notch bar (`notch` / `island` / `compact` styles, expands on hover) with workspaces, active window / submap badge, borderless Now Playing slot (art + glowing song title), centered Dynamic-Island notifications, clock, status controls, Keep Awake / DND indicators, and battery accents
  - `calendar.yuck` — Two-column calendar with year progress ring (month navigation via `<`, `>`, and `Today`)
  - `control_center.yuck` — Power profiles, real-time CPU/RAM/temp metrics, CPU sparkline, normalized peak process, quick toggles with OSD feedback, bar style switcher, and instant zero-reload theme switcher
  - `media.yuck` — Song-only Now Playing popup (`playerctl` MPRIS) with cached album art, album-accent scrubber, and borderless playback controls
  - `audio.yuck` — Output & Microphone volume sliders, mute toggles, and sink picker
  - `brightness.yuck` — Display brightness slider and segmented refresh rate selector (`60 Hz` / `165 Hz`)
  - `battery.yuck` — Battery health, rate, ETA, and honest cycle count (`N/A` if firmware hides it)
  - `network.yuck` — Wi-Fi scanner with progress pill, DNS switcher (`DHCP` / `Cloudflare` / `Google`), security lock icons, Forget, and password entry
  - `bluetooth.yuck` — Paired devices with battery %, connect/disconnect OSD toasts, Forget, and scan progress pill
  - `clipboard.yuck` — 3-stage pull-down drawer (`Screenshots`, `Text`, `Files`) with expanding header search, `All`/`Pinned` filter, arm-and-drain `Clear?`, drag-and-drop, right-click paste, `Swappy` annotate, and `Nautilus` reveal
  - `launcher.yuck` — 4-mode Spotlight App Drawer (`Apps`, `Windows @`, `Calc =`, `Commands >`) with cached GTK icons, recency scoring, and safe AST math
  - `snipping.yuck` — Snipping HUD (`Region` / `Window` / `Full`, delay `0s|3s|5s`, cursor toggle, `Swappy` annotate toggle)
  - `notifs.yuck` — Notification History Center backed by `notifyd.py` (last 20 alerts, DND toggle, Clear history)
  - `powermenu.yuck` — Session / Themes / Wallpapers bottom overlay
  - `osd.yuck` — Bottom capsule OSD for volume, brightness, profile, bar style, refresh rate, DNS, and Bluetooth events
- `scss/` — Base tokens (`_palette.scss`, `_tokens.scss`), instant zero-reload theme overrides (`_themes.scss`), and component styles
- `scripts/` — Event-driven backends (`pactl`, `nmcli`, `dbus-monitor`, `udevadm`, `playerctl`, `Gio.DBus` notifications, Hyprland socket2, persistent Python `sysinfo`), popup locking/auto-close, zero-reload theme switcher, and vendored `qdeck-clipboard.py`
- `assets/` — Concave SVG ears (`ear-left.svg`, `ear-right.svg`, auto-recolored by `scripts/theme.sh`)

## Gestures & Shortcuts

- **Hover top bar**: Expand workspaces, media / window title, day, and status controls
- **2-finger pull down on top bar** (`clip-scroll`, damped 4 ticks + 750ms cooldown): Open `Screenshots` → `Text` → `Files`
- **2-finger push up on top bar**: Step back `Files` → `Text` → `Screenshots` → Close
- **3-finger vertical DOWN** (Hyprland gesture): Open / advance clipboard drawer (`clip-step`)
- **3-finger vertical UP** (Hyprland gesture): Close all popups / clipboard drawer immediately
- **4-finger vertical / horizontal**: Output volume / Display brightness
- **Bar quick controls**:
  - Scroll workspaces: switch workspace
  - Scroll audio / brightness: adjust volume / brightness (right-click audio = mute)
  - Right-click CPU/CC: toggle Turbo; scroll CPU/CC: cycle power profiles
  - Media slot: left-click art = play/pause, left-click title = popup, hover = `1.3s` preview, middle-click = play/pause, right-click = next, scroll = next/prev
- **Shortcuts**: `Alt + Space` / `Super + D` / `Super + R` App Drawer, `Super + Shift + S` Snipping HUD, `Super + B` toggle bar, `Super + C` Control Center, `Super + V` clipboard drawer, `Super + Shift + W` / `Ctrl + Shift + W` / `Super + Alt + W` cycle bar style, `Super + Escape` / `Super + Space` / `Super + Alt + Space` power menu / wallpapers / themes
- **Notifications**: Centered Dynamic-Island notch expansion (`notifyd.py` via `Gio.DBus`, `2.8s` auto-retract, click to dismiss, DND aware)
- **Themes**: `Obsidian` / `Slate` / `Frost` / `Wall` — instant zero-reload class/`style` switch (persisted in `theme-preset`)
- **Bar styles**: `Notch` / `Island` / `Compact` — live switch (persisted in `bar-style`)

## Starting

```bash
~/.config/eww/scripts/start.sh
```
