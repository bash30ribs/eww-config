# eww-config

Minimal monochrome `#000000` obsidian notch bar and desktop widgets built with [Eww](https://github.com/elkowar/eww) for Hyprland.

## Layout

- `eww.yuck` / `eww.scss` — Root config, live state variables, and module imports
- `yuck/` — Bar, popups, clipboard drawer, power menu, and OSD widgets
  - `bar.yuck` — Flush top-center notch bar (clock at rest, expands on hover)
  - `calendar.yuck` — Two-column calendar with year progress ring
  - `control_center.yuck` — Power profiles, CPU/RAM/temp metrics, quick toggles
  - `audio.yuck`, `brightness.yuck`, `battery.yuck`, `network.yuck`, `bluetooth.yuck` — Status popups
  - `clipboard.yuck` — 3-stage pull-down drawer (`Screenshots`, `Text`, `Files`) with drag-and-drop
  - `powermenu.yuck` — Session / Themes / Wallpapers bottom overlay
  - `osd.yuck` — Bottom capsule OSD for volume, brightness, and copy feedback
- `scss/` — Design tokens (`_tokens.scss`) and component styles (`_bar.scss`, `_popups.scss`, `_powermenu.scss`, `_osd.scss`)
- `scripts/` — Shell/Python backends for live system data, popup locking/auto-close, and clipboard sync
- `assets/` — Concave SVG ears (`ear-left.svg`, `ear-right.svg`) for the flush notch bar

## Gestures & Shortcuts

- **Hover top bar**: Expand workspaces, day, and status controls
- **2-finger pull down on top bar** (`clip-scroll`, damped to 4 ticks + 750ms cooldown): Open `Screenshots` → `Text` → `Files`
- **2-finger push up on top bar**: Step back `Files` → `Text` → `Screenshots` → Close
- **Scroll on workspaces / audio / brightness**: Switch workspace or adjust volume / brightness
- **Auto-close**: Popups close after `2s` when idle or `2s` after cursor leaves (paused while hovered)
- **Clipboard drawer drag-and-drop**: Drag screenshots/files (`file://`) or text out of the drawer, or drop items into it

## Starting

```bash
~/.config/eww/scripts/start.sh
```
