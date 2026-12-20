# eww-config

Minimal monochrome `#000000` obsidian notch bar and event-driven desktop widgets built with [Eww](https://github.com/elkowar/eww) for Hyprland.

## Layout

- `eww.yuck` / `eww.scss` — Root config, event-driven `deflisten` streams, and module imports
- `yuck/` — Bar, backdrop, popups, media player, clipboard drawer, power menu, and OSD widgets
  - `backdrop.yuck` — Transparent click-outside dismiss layer beneath popups/overlays
  - `bar.yuck` — Flush top-center notch bar (`notch` / `island` / `compact` styles, expands on hover) with workspaces, active window / submap badge, Now Playing pill, clock, and status controls with battery state accents
  - `calendar.yuck` — Two-column calendar with year progress ring (month navigation via `<`, `>`, and `Today`)
  - `control_center.yuck` — Power profiles, real-time CPU/RAM/temp metrics & normalized peak process, quick toggles, bar style switcher, and theme palette switcher
  - `media.yuck` — Now Playing popup (`playerctl` MPRIS) with cached album art, scrubber, and playback controls
  - `audio.yuck`, `brightness.yuck`, `battery.yuck`, `network.yuck`, `bluetooth.yuck` — Status popups
  - `clipboard.yuck` — 3-stage pull-down drawer (`Screenshots`, `Text`, `Files`) with live search, `All`/`Pinned` filter, drag-and-drop, right-click paste, `Swappy` annotate, and `Nautilus` reveal
  - `powermenu.yuck` — Session / Themes / Wallpapers bottom overlay
  - `osd.yuck` — Bottom capsule OSD for volume, brightness, and copy feedback
- `scss/` — Generated theme palette (`_palette.scss`), design tokens (`_tokens.scss`), and component styles
- `scripts/` — Event-driven backends (`pactl`, `nmcli`, `dbus-monitor`, `udevadm`, `playerctl`, Hyprland socket2, persistent Python `sysinfo`), popup locking/auto-close, theme switcher, and vendored `qdeck-clipboard.py`
- `assets/` — Concave SVG ears (`ear-left.svg`, `ear-right.svg`, auto-recolored by `scripts/theme.sh`)

## Gestures & Controls

- **Hover top bar**: Expand workspaces, media / window title, day, and status controls
- **Click outside any popup / drawer / powermenu**: Dismiss immediately via `popup_backdrop`
- **Auto-close**: Popups also close after `2s` when idle or `2s` after cursor leaves (paused while hovered)
- **2-finger pull down on top bar** (`clip-scroll`, damped to 4 ticks + 750ms cooldown): Open `Screenshots` → `Text` → `Files`
- **2-finger push up on top bar**: Step back `Files` → `Text` → `Screenshots` → Close
- **Clipboard drawer**: Left-click copies, right-click pastes directly, drag items out or drop files/text in
- **Scroll on workspaces / audio / brightness**: Switch workspace or adjust volume / brightness
- **Bar styles**: `Notch` / `Island` / `Compact` (live, zero reload, persisted in `bar-style`)
- **Theme presets**: `Obsidian` / `Slate` / `Frost` / `Wall` (extracted from current `awww` wallpaper, persisted in `theme-preset`)
- **Battery cycles**: Uses real kernel `cycle_count` / `upower` `charge-cycles`, optional manual override file `~/.config/eww/battery-cycles`, or displays `N/A` if firmware hides it

## Starting

```bash
~/.config/eww/scripts/start.sh
```

> Note: `scripts/qdeck-clipboard.py` is vendored locally so the clipboard drawer runs standalone without QuickShell.
