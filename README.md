# eww-config

Minimal monochrome `#000000` obsidian Dynamic-Island notch bar and event-driven desktop shell built with [Eww](https://github.com/elkowar/eww) for Hyprland.

## Layout

- [`eww.yuck`](./eww.yuck) / [`eww.scss`](./eww.scss) — Root variables, lightweight clock polls, 10 event-driven `deflisten` streams, and module imports
- [`ANIMATION-NOTES.md`](./ANIMATION-NOTES.md) — Motion design & timing coordination note for the waterfall launcher sequence and token calibration
- `yuck/` — Modular Eww widgets & overlay windows
  - `backdrop.yuck` — Click-outside dismiss overlay (`y: 36px` so the top notch bar remains clickable above open popups)
  - `bar.yuck` — Top-center notch bar (`notch` / `island` / `compact` styles, hover-expand with smooth `.bar-wing` opacity/day transitions and active-popup pill highlights) with workspace dots, active window / submap badge, borderless song-name Now Playing slot (progressive Pango text glow, `0.3s` periodic time peek swap, hover preview crossfade), centered Dynamic-Island notifications, Keep Awake / DND / live-mic capture indicators, clickable `● REC` pill while recording, and battery warning accents
  - **Unified Bar-Anchored Popups** — All 12 bar-launched popups (`audio`, `battery`, `bluetooth`, `brightness`, `calendar`, `clipboard`, `control_center`, `keybinds`, `media`, `network`, `notifs`, `snipping`) sprout from an animated `.popup-origin-tip` aligned under the clicked bar pill (`popup_origin_x`), unroll top-to-bottom (`slideup` rolling-carpet folds + fade-in), and smoothly retract back up into the bar on close or 2s auto-hide timer (`retract_and_close_async`)
  - `calendar.yuck` — Two-column calendar with year progress ring and `<`, `>`, `Today` navigation
  - `control_center.yuck` — Power profile switcher (`Saver` / `Balanced` / `Turbo`), live CPU/RAM/temp strips, CPU peak sparkline, Acer `hwmon` GPU temp & fan RPM telemetry (zero dGPU wake), 2×3 quick toggles (`Alerts/DND`, compositor `Blur`, `Keep Awake`, GLSL `Night Light`, `Mic` mute, `Snip`), live Bar Style & instant Theme switchers (`Obsidian` / `Slate` / `Frost` / `Wall`), and quick links to Notifications, Keybinds HUD, and `btop`
  - `audio.yuck` — Output & Microphone sliders (`0–100%`), mute toggles, active mic capture badge (`In use: <app>`), **Anti-AGC Mic Lock** (`mic-lock` persisted in `~/.local/state/eww/mic-lock.json` to block browser WebRTC gain auto-drops), output sink selector, and input microphone source switcher
  - `brightness.yuck` — Focused-monitor brightness slider and verified DRM refresh-rate switcher (`60 Hz` / `165 Hz` via `hl.monitor` with commit polling and OSD feedback)
  - `battery.yuck` — Charge percentage, AC/battery rate & ETA, health %, cycle count estimate, and Acer Predator Sense `Battery Care` toggle (`80% Limit` / `100% Full`)
  - `network.yuck` — Saved/nearby/offline Wi-Fi manager with scan progress pill, scannable Wi-Fi QR share card (`qrencode`), DNS switcher (`DHCP` / `Cloudflare` / `Google`), security lock icons, credential prompt/update card, and `Forget`
  - `bluetooth.yuck` — Paired Bluetooth devices with live battery %, connect/disconnect OSD toasts, `Forget`, and animated scan pill
  - `media.yuck` — Multi-player MPRIS popup (`playerctl`) with cached album art, song & artist metadata, pinned player switcher, album-accent scrubber (resistant to programmatic seek echoes), and borderless playback controls
  - `clipboard.yuck` — 3-stage pull-down drawer (`Screenshots`, `Text`, `Files`) with active-tab lazy widget rendering, unrolling header search, `All`/`Pinned` filter, 2-step draining `Clear?` confirm, drag-and-drop animations (`:drop(active)` glow perimeter, card/row grab lift, drop landing toast + `.just-dropped` highlight pulse, and direct top-bar drop catch pill), right-click paste, `Swappy` annotate, and `Nautilus` reveal
  - `launcher.yuck` — 4-mode Spotlight App Drawer (`Apps`, `Windows @`, `Calc =`, `Commands >`) with waterfall notch drop → spring bloom → exit-fall → re-land physics (interruptible mid-fall via `Alt+Space`), frame-0 focused typing with submap `type-key` bindings, auto-revealing search row, cached GTK icons, frequency/recency scoring, and safe AST math
  - `snipping.yuck` — Snipping, Screen Recording & Color Picker HUD (`Region` / `Window` / `Full`, `0s`/`3s`/`5s` delay, cursor toggle, `Swappy` annotate toggle, universal H.264 `yuv420p` MKV → faststart MP4 `wf-recorder` recording, `hyprpicker` color picker, and automatic Night Light shader suspend/restore during capture)
  - `notifs.yuck` — Notification History Center backed by `notifyd.py` (last 20 alerts, DND toggle, per-item dismiss, clear history)
  - `keybinds.yuck` — Searchable Hyprland Keybinds & Touchpad Gestures HUD (`Super + /`) parsed dynamically from `~/.config/hypr/keybinds/*.lua` via `scripts/keybinds.py`
  - `powermenu.yuck` — Through-the-bar bottom dock (`Session` `Lock`/`Log Out`/`Restart`/`Power Off`, `Themes`, and `Wallpapers`) that detaches from the clock pill, drops down to the bottom-center slot (`28px` above bottom edge), springs open with `hscroll`-isolated bloom and pre-cached thumbnails (zero mid-animation lag), navigates via arrows / `Tab` / `Enter`, and squeezes & rises straight UP back into the top notch on both selection and dismiss (hover-only close button)
  - `osd.yuck` — Bottom capsule OSD for volume, mic mute, brightness, refresh rate, profiles, bar style, DNS, and Bluetooth events with smooth progress fill transitions
- `scss/` — Motion tokens (`_tokens.scss`), palette (`_palette.scss`), bar styles (`_bar.scss`), popups & launcher waterfall (`_popups.scss`), powermenu notch waterfall (`_powermenu.scss`), OSD (`_osd.scss`), and instant theme overrides (`_themes.scss`)
- `scripts/` — Event-driven backends (`workspaces.sh` native Python `socket.AF_UNIX` `.socket2.sock` listener, `pactl subscribe`, `nmcli monitor`, `dbus-monitor`, `udevadm`, `playerctl`, `Gio.DBus` notifications in `notifyd.py`, persistent Python `sysinfo.sh`), serialized `flock`/token popup state machine (`popup.sh`), orphan listener reaper (`start.sh`), zero-reload `theme.sh`, `keybinds.py`, `snipping.sh`, `launcher.py`, and vendored `qdeck-clipboard.py`
- `assets/` — Concave SVG corner ears (`ear-left.svg`, `ear-right.svg`, recolored dynamically by `scripts/theme.sh`)

## Gestures, Controls & Shortcuts

### Top Bar & Touchpad Gestures
- **Hover top bar**: Expand workspaces, media / active window title, weekday, and status controls
- **2-finger pull down on top bar** (`clip-scroll`, damped 4 ticks + `750ms` cooldown): Step forward through `Screenshots` → `Text` → `Files`
- **2-finger push up on top bar**: Step back `Files` → `Text` → `Screenshots` → Close
- **3-finger swipe left / right**: Switch Hyprland workspaces
- **3-finger swipe down / up**: Open & cycle Clipboard Drawer tabs / close all popups (`clip-step` / `close-all`)
- **4-finger vertical / horizontal**: Smoothly adjust output volume / display brightness
- **Bar quick controls**:
  - Scroll workspaces: switch workspace
  - Click clock: toggle Calendar popup; right-click Audio: toggle output mute; right-click CPU/CC: toggle `Turbo` profile
  - Media slot: left-click = open/pin Media popup (hover `0.22s` = quick preview, `0.45s` close grace), middle-click = play/pause, right-click = next track, scroll = prev/next track
  - Recording pill (`● REC`): click anywhere on pill to stop active `wf-recorder` session cleanly and save faststart MP4

### Keyboard Shortcuts
- **Launcher & Overlays**:
  - `Alt + Space` / `Super + D` / `Super + R`: Waterfall App Drawer (interrupts exit fall if pressed mid-close; `Tab`/`Shift+Tab` cycle modes, typing searches immediately)
  - `Super + /`: Hyprland Keybinds & Gestures HUD
  - `Super + V`: Clipboard Drawer (`Screenshots` / `Text` / `Files`)
  - `Super + C`: System / Control Center
  - `Super + Escape` / `Super + Space` / `Super + Alt + Space`: Power Menu (`Session` / `Wallpapers` / `Themes` tabs, arrow keys + `Enter` + `Esc`)
- **Display, Capture & Appearance**:
  - `Super + Shift + S`: Snipping & Recording HUD
  - `Print` / `Shift + Print`: Instant Full / Region Screenshot (automatically suspends Night Light shader during capture)
  - `Super + Shift + P`: Screen Color Picker (`hyprpicker -a`)
  - `Super + N`: Toggle Night Light filter shader
  - `Super + B`: Toggle top notch bar visibility
  - `Super + Shift + W` / `Ctrl + Shift + W` / `Super + Alt + W`: Cycle Bar Style (`Notch` / `Island` / `Compact`)
  - `Super + Shift + R`: Toggle display refresh rate (`60 Hz` / `165 Hz`)
  - `Super + Alt + B`: Toggle Hyprland blur
- **Audio & Brightness Keys**: `XF86AudioRaiseVolume` / `LowerVolume` / `Mute` / `MicMute`, `XF86MonBrightnessUp` / `Down`

## Customization & Notifications

- **Notifications**: Rendered strictly inline inside the centered top notch (`notifyd.py` via `Gio.DBus`, `2.8s` auto-retract, DND aware, clickable to dismiss, archived into the last-20 Notification Center history).
- **Themes**: `Obsidian` / `Slate` / `Frost` / `Wall` — instant zero-reload class/`style` switch (persisted in `theme-preset`, `.gitignore`d locally).
- **Bar styles**: `Notch` / `Island` / `Compact` — live switch (persisted in `bar-style`, `.gitignore`d locally).

## Dependencies

Core runtime tools used across widgets and backends:
- `eww`, `hyprland`, `hypridle`, `hyprlock`
- `pipewire`, `wireplumber` (`wpctl`), `pulseaudio-utils` (`pactl`), `playerctl`, `bluez-utils` (`bluetoothctl`), `networkmanager` (`nmcli`), `brightnessctl`, `power-profiles-daemon`
- `grim`, `slurp`, `wf-recorder`, `ffmpeg`, `swappy`, `hyprpicker`, `wl-clipboard`, `qrencode`, `awww`
- `jq`, `python3` with `PyGObject` (`gi.repository.Gio` / `GLib` / `Gtk`), and `JetBrainsMono Nerd Font Propo` / `Inter`

## Starting

```bash
~/.config/eww/scripts/start.sh
```
