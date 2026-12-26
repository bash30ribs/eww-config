#!/usr/bin/env bash
set -euo pipefail

EWW_CFG="${EWW_CFG:-$HOME/.config/eww}"
eww_cmd() {
  timeout 1.5 eww --config "$EWW_CFG" --no-daemonize "$@" >/dev/null 2>&1 || true
}

STATE_DIR="${XDG_RUNTIME_DIR:-/tmp}"
ART_FILE="$STATE_DIR/eww-media-art"
ART_URL_FILE="$STATE_DIR/eww-media-art.url"
ART_ACCENT_FILE="$STATE_DIR/eww-media-art.accent"
MEDIA_OPEN_FLAG="$STATE_DIR/eww-media-open"
LAST_PCT_FILE="$STATE_DIR/eww-media-last-pct"
ACTIVE_PLAYER_FILE="$STATE_DIR/eww-media-player"
PINNED_PLAYER_FILE="$STATE_DIR/eww-media-pinned"
SEEK_LATEST_FILE="$STATE_DIR/eww-media-seek-latest"
SEEK_ACTIVE_FILE="$STATE_DIR/eww-media-seeking"
SEEK_LOCK_FILE="$STATE_DIR/eww-media-seek.lock"
PAUSE_GRACE_SEC=6

run_py() {
  local mode="$1"
  exec python3 - "$mode" "$ART_FILE" "$ART_URL_FILE" "$ART_ACCENT_FILE" "$MEDIA_OPEN_FLAG" "$PAUSE_GRACE_SEC" "$LAST_PCT_FILE" "$SEEK_ACTIVE_FILE" "$ACTIVE_PLAYER_FILE" "$PINNED_PLAYER_FILE" <<'PY'
import colorsys, html, json, os, select, signal, subprocess, sys, threading, time, urllib.parse, urllib.request

mode, art_file, art_url_file, accent_file, open_flag, grace_s, last_pct_file, seek_active_file, active_player_file, pinned_player_file = sys.argv[1:11]
grace_sec = float(grace_s)

EMPTY = {
    "active": False,
    "pill_active": False,
    "playing": False,
    "notch_show_song": False,
    "status": "Stopped",
    "player": "",
    "app_glyph": "󰝚",
    "title": "",
    "artist": "",
    "album": "",
    "short_title": "",
    "title_markup": "",
    "art": "",
    "accent": "#f7f7fa",
    "pos": 0,
    "len": 0,
    "pct": 0,
    "pos_str": "0:00",
    "len_str": "0:00",
    "players": [],
    "multi_player": False,
}

APP_GLYPHS = (
    ("spotify", "󰓋"),
    ("brave", "󰖠"),
    ("firefox", "󰈹"),
    ("chrome", "󰊹"),
    ("chromium", "󰊹"),
    ("youtube", "󰗃"),
    ("vlc", "󰖀"),
    ("mpv", "󰕼"),
    ("lastwave", "󰎈"),
)

def app_glyph_for(player):
    s = (player or "").lower()
    for key, glyph in APP_GLYPHS:
        if key in s:
            return glyph
    return "󰝚"

def fmt_sec(s):
    s = max(0, int(s))
    m, sec = divmod(s, 60)
    h, m = divmod(m, 60)
    return f"{h}:{m:02d}:{sec:02d}" if h else f"{m}:{sec:02d}"

def extract_accent(path):
    try:
        from PIL import Image
        im = Image.open(path).convert("RGB").resize((32, 32))
        pixels = list(im.get_flattened_data() if hasattr(im, "get_flattened_data") else im.getdata())
        best_score, best_h, best_s = -1.0, 0.0, 0.0
        for r, g, b in pixels:
            h, s, v = colorsys.rgb_to_hsv(r / 255.0, g / 255.0, b / 255.0)
            score = s * (1.0 - abs(v - 0.58))
            if v > 0.20 and score > best_score:
                best_score, best_h, best_s = score, h, s
        if best_score < 0.08:
            return "#f7f7fa"
        rr, gg, bb = colorsys.hsv_to_rgb(best_h, min(0.72, max(0.32, best_s)), 0.94)
        return f"#{int(rr*255):02x}{int(gg*255):02x}{int(bb*255):02x}"
    except Exception:
        return "#f7f7fa"

art_lock = threading.Lock()
art_fetching_url = ""
art_requested_url = ""
wake_r, wake_w = (None, None)
if mode == "listen":
    wake_r, wake_w = os.pipe()
    os.set_blocking(wake_r, False)
    os.set_blocking(wake_w, False)

def _notify_wake():
    if wake_w is not None:
        try:
            os.write(wake_w, b"1")
        except Exception:
            pass

def _bg_fetch_art(url):
    global art_fetching_url
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "eww-media/1.0"})
        with urllib.request.urlopen(req, timeout=2.5) as r:
            data = r.read(2 * 1024 * 1024)
        if data:
            with art_lock:
                if art_requested_url != url:
                    return
            tmp = art_file + ".tmp"
            with open(tmp, "wb") as f:
                f.write(data)
            os.replace(tmp, art_file)
            acc = extract_accent(art_file)
            with open(art_url_file, "w", encoding="utf-8") as f:
                f.write(url)
            with open(accent_file, "w", encoding="utf-8") as f:
                f.write(acc)
            _notify_wake()
    except Exception:
        pass
    finally:
        with art_lock:
            if art_fetching_url == url:
                art_fetching_url = ""

def fetch_art_and_accent(art_url):
    global art_fetching_url, art_requested_url
    if not art_url:
        return "", "#f7f7fa"
    if art_url.startswith("file://"):
        p = urllib.parse.unquote(urllib.parse.urlparse(art_url).path)
        if os.path.isfile(p):
            return p, extract_accent(p)
        return "", "#f7f7fa"
    if art_url.startswith(("http://", "https://")):
        prev = ""
        if os.path.isfile(art_url_file):
            try:
                prev = open(art_url_file, encoding="utf-8").read().strip()
            except Exception:
                pass
        if prev == art_url and os.path.isfile(art_file):
            acc = "#f7f7fa"
            if os.path.isfile(accent_file):
                try:
                    acc = open(accent_file, encoding="utf-8").read().strip() or "#f7f7fa"
                except Exception:
                    pass
            return art_file, acc
        # Synchronous in one-shot `get`; strictly non-blocking in `listen` so 0.7s flips never stall
        if mode != "listen":
            try:
                req = urllib.request.Request(art_url, headers={"User-Agent": "eww-media/1.0"})
                with urllib.request.urlopen(req, timeout=2.5) as r:
                    data = r.read(2 * 1024 * 1024)
                if data:
                    tmp = art_file + ".tmp"
                    with open(tmp, "wb") as f:
                        f.write(data)
                    os.replace(tmp, art_file)
                    acc = extract_accent(art_file)
                    with open(art_url_file, "w", encoding="utf-8") as f:
                        f.write(art_url)
                    with open(accent_file, "w", encoding="utf-8") as f:
                        f.write(acc)
                    return art_file, acc
            except Exception:
                return "", "#f7f7fa"
        else:
            with art_lock:
                art_requested_url = art_url
                if art_fetching_url != art_url:
                    art_fetching_url = art_url
                    threading.Thread(target=_bg_fetch_art, args=(art_url,), daemon=True).start()
            return "", "#f7f7fa"
    return "", "#f7f7fa"

grace_until = 0.0
was_playing = False
# Alternating collapsed-notch cadence while playing:
# show Song for 10s (with progressive accent sweep), then Time peek for 0.3s max.
NOTCH_SONG_SEC = 10.0
NOTCH_TIME_SEC = 0.30
notch_show_song_state = False
notch_next_flip_at = 0.0
last_track_key = ""

def compute_notch_show_song(playing, track_key, now):
    global notch_show_song_state, notch_next_flip_at, last_track_key
    if not playing:
        last_track_key = ""
        notch_show_song_state = False
        notch_next_flip_at = 0.0
        return False
    if track_key != last_track_key or notch_next_flip_at <= 0.0:
        last_track_key = track_key
        notch_show_song_state = True
        notch_next_flip_at = now + NOTCH_SONG_SEC
        return True
    if now >= notch_next_flip_at:
        notch_show_song_state = not notch_show_song_state
        dur = NOTCH_SONG_SEC if notch_show_song_state else NOTCH_TIME_SEC
        notch_next_flip_at = now + dur
    return notch_show_song_state

def next_notch_flip_delay(now):
    if notch_next_flip_at <= 0.0:
        return 1.0
    return max(0.004, notch_next_flip_at - now)

def save_active_player(player_inst):
    try:
        tmp = active_player_file + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(player_inst or "")
        os.replace(tmp, active_player_file)
    except Exception:
        pass

def query_state():
    global grace_until, was_playing
    now = time.monotonic()
    try:
        # Query ALL MPRIS players in one call and prefer any actively Playing player
        # (so e.g. LastWave Playing always beats a Paused Brave tab).
        sep = "\x1f"
        fmt = sep.join([
            "{{playerInstance}}", "{{playerName}}", "{{status}}",
            "{{title}}", "{{artist}}", "{{album}}",
            "{{mpris:artUrl}}", "{{mpris:length}}", "{{position}}",
        ])
        out = subprocess.run(
            ["playerctl", "-a", "metadata", "--format", fmt],
            capture_output=True, text=True, timeout=1.0,
        ).stdout
        candidates = []
        for line in out.splitlines():
            if not line.strip():
                continue
            parts = line.split(sep)
            while len(parts) < 9:
                parts.append("")
            inst, name, st, ti, ar, al, au, lu, pu = parts[:9]
            if st in ("Playing", "Paused"):
                candidates.append((inst.strip(), name.strip(), st.strip(), ti, ar, al, au, lu, pu))
        if not candidates:
            save_active_player("")
            was_playing = False
            grace_until = 0.0
            return EMPTY
        pinned_inst = ""
        try:
            pinned_inst = open(pinned_player_file, encoding="utf-8").read().strip()
        except Exception:
            pass
        chosen = next((c for c in candidates if pinned_inst and c[0] == pinned_inst), None)
        if chosen is None:
            chosen = next((c for c in candidates if c[2] == "Playing"), candidates[0])
        player_inst, player, status, title, artist, album, art_url, length_us, pos_us = chosen
        save_active_player(player_inst)

        players_list = []
        seen_labels = {}
        for inst, pname, pst, ptitle, *_ in candidates:
            base = pname.replace("_", " ").title()
            seen_labels[base] = seen_labels.get(base, 0) + 1
            lbl = base if seen_labels[base] == 1 else f"{base} {seen_labels[base]}"
            players_list.append({
                "inst": inst,
                "label": lbl,
                "glyph": app_glyph_for(pname),
                "playing": (pst == "Playing"),
                "active": (inst == player_inst),
            })

        # Match NowBarPill.qml clean title/artist fallback rules
        clean_title = title.strip()
        clean_artist = artist.strip()
        if clean_artist == "Unknown Artist":
            clean_artist = ""
        display_title = clean_title if (clean_title and clean_title != "Unknown Title") else (clean_artist or "Music")
        if not clean_title and not clean_artist:
            was_playing = False
            grace_until = 0.0
            return EMPTY

        def to_sec(v):
            try:
                return float(v) / 1_000_000.0
            except Exception:
                return 0.0

        playing = (status == "Playing")
        if playing:
            grace_until = 0.0
            was_playing = True
        elif was_playing:
            # Transitioned Playing -> Paused: arm 6s pause grace timer (matches NowBarPill.qml)
            grace_until = now + grace_sec
            was_playing = False

        track_key = f"{player}|{display_title}|{clean_artist}"
        notch_show_song = compute_notch_show_song(playing, track_key, now)

        popup_open = os.path.exists(open_flag)
        pill_active = playing or popup_open or (now < grace_until)

        dur = to_sec(length_us)
        pos = to_sec(pos_us)
        pct = max(0, min(100, round(pos * 100 / dur))) if dur > 0 else 0
        try:
            tmp_pct = last_pct_file + ".tmp"
            with open(tmp_pct, "w", encoding="utf-8") as f:
                f.write(str(pct))
            os.replace(tmp_pct, last_pct_file)
        except Exception:
            pass
        art_path, accent = fetch_art_and_accent(art_url)

        safe_title = display_title.replace("\\", "\\\\")
        safe_artist = clean_artist.replace("\\", "\\\\")
        safe_album = album.strip().replace("\\", "\\\\")
        short = safe_title if len(safe_title) <= 22 else safe_title[:20] + "…"
        # Progressive album-accent glow sweep across the song title via Pango markup
        raw_short = display_title if len(display_title) <= 22 else display_title[:20] + "…"
        if playing and dur > 0:
            split_idx = max(0, min(len(raw_short), round(len(raw_short) * pct / 100.0)))
            played_txt = html.escape(raw_short[:split_idx])
            rest_txt = html.escape(raw_short[split_idx:])
            markup = ""
            if played_txt:
                markup += f'<span foreground="{accent}" weight="bold">{played_txt}</span>'
            if rest_txt:
                markup += f'<span foreground="#8e8e98" weight="medium">{rest_txt}</span>'
        else:
            dim = "#f7f7fa" if playing else "#c7c7cc"
            markup = f'<span foreground="{dim}" weight="medium">{html.escape(raw_short)}</span>'

        return {
            "active": True,
            "pill_active": pill_active,
            "playing": playing,
            "notch_show_song": notch_show_song,
            "status": status,
            "player": player,
            "app_glyph": app_glyph_for(player),
            "title": safe_title,
            "artist": safe_artist,
            "album": safe_album,
            "short_title": short,
            "title_markup": markup,
            "art": art_path,
            "accent": accent,
            "pos": int(pos),
            "len": int(dur),
            "pct": pct,
            "pos_str": fmt_sec(pos),
            "len_str": fmt_sec(dur),
            "players": players_list,
            "multi_player": (len(players_list) > 1),
        }
    except Exception:
        return EMPTY

if mode == "get":
    print(json.dumps(query_state()), flush=True)
    sys.exit(0)

stop = False
proc = None

def _stop(*_):
    global stop, proc
    stop = True
    if proc and proc.poll() is None:
        try:
            proc.terminate()
        except Exception:
            pass

signal.signal(signal.SIGTERM, _stop)
signal.signal(signal.SIGINT, _stop)

def seek_in_progress():
    try:
        return (time.time() - os.path.getmtime(seek_active_file)) < 0.8
    except Exception:
        return False

prev_emit_show_song = None

def emit():
    st = query_state()
    global notch_next_flip_at, prev_emit_show_song
    cur_show_song = bool(st.get("notch_show_song"))
    # Anchor the 0.70s Time window strictly on the True->False transition right as JSON flushes
    if st.get("playing") and prev_emit_show_song is True and not cur_show_song:
        notch_next_flip_at = time.monotonic() + (NOTCH_TIME_SEC - 0.015)
    prev_emit_show_song = cur_show_song if st.get("playing") else None
    print(json.dumps(st), flush=True)
    return st

last = emit()

try:
    proc = subprocess.Popen(
        ["playerctl", "-a", "-F", "metadata", "--format", "{{playerInstance}}|{{status}}|{{title}}|{{artist}}"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    fd = proc.stdout.fileno()
    watch_fds = [fd, wake_r] if wake_r is not None else [fd]
    while not stop and proc.poll() is None:
        now = time.monotonic()
        popup_open = os.path.exists(open_flag)
        # Tick every 1s while Playing (waking right on Song<->Time flip, or when 6s pause grace expires)
        if last.get("playing"):
            # Refresh ~1s for smooth progressive lyric-color sweep and wake right on Song<->Time flip
            timeout = min(1.0, next_notch_flip_delay(now))
        elif grace_until > now:
            timeout = max(0.1, grace_until - now + 0.05)
        else:
            timeout = 15.0
        r, _, _ = select.select(watch_fds, [], [], timeout)
        if r:
            if wake_r is not None and wake_r in r:
                try:
                    os.read(wake_r, 64)
                except Exception:
                    pass
            if fd in r:
                line = proc.stdout.readline()
                if not line:
                    break
            if not seek_in_progress():
                last = emit()
        else:
            if not seek_in_progress():
                now_cb = time.monotonic()
                # Exact zero-lag boundary flip back from 0.7s Time peek -> Song
                if last.get("playing") and not notch_show_song_state and notch_next_flip_at > 0.0 and now_cb >= notch_next_flip_at:
                    notch_show_song_state = True
                    notch_next_flip_at = now_cb + NOTCH_SONG_SEC
                    fast = dict(last)
                    fast["notch_show_song"] = True
                    print(json.dumps(fast), flush=True)
                    last = fast
                    continue
                last = emit()
finally:
    if proc and proc.poll() is None:
        try:
            proc.terminate()
            proc.wait(timeout=1.0)
        except Exception:
            try:
                proc.kill()
            except Exception:
                pass
PY
}

active_player_args() {
  local inst=""
  if [[ -r "$ACTIVE_PLAYER_FILE" ]]; then
    inst=$(tr -d '[:space:]' < "$ACTIVE_PLAYER_FILE" 2>/dev/null || echo "")
  fi
  if [[ -z "$inst" ]]; then
    inst=$(playerctl -a metadata --format '{{playerInstance}} {{status}}' 2>/dev/null | awk '$2=="Playing"{print $1; exit}')
  fi
  if [[ -n "$inst" ]]; then
    printf '%s\n' "-p" "$inst"
  fi
}

cmd="${1:-get}"
case "$cmd" in
  get) run_py get ;;
  listen) run_py listen ;;
  toggle)
    mapfile -t pargs < <(active_player_args)
    playerctl "${pargs[@]}" play-pause >/dev/null 2>&1 || true
    eww_cmd update media="$(bash "$0" get)"
    ;;
  next)
    mapfile -t pargs < <(active_player_args)
    playerctl "${pargs[@]}" next >/dev/null 2>&1 || true
    sleep 0.15
    eww_cmd update media="$(bash "$0" get)"
    ;;
  prev)
    mapfile -t pargs < <(active_player_args)
    playerctl "${pargs[@]}" previous >/dev/null 2>&1 || true
    sleep 0.15
    eww_cmd update media="$(bash "$0" get)"
    ;;
  switch-player)
    inst="${2:-}"
    if [[ -n "$inst" ]]; then
      printf '%s\n' "$inst" > "$PINNED_PLAYER_FILE"
    else
      rm -f "$PINNED_PLAYER_FILE"
    fi
    eww_cmd update media="$(bash "$0" get)"
    ;;
  seek)
    pct="${2:-}"
    # Layer 1: never hijack playback when popup_media isn't open (blocks programmatic Eww scale echoes)
    [[ -e "$MEDIA_OPEN_FLAG" ]] || exit 0
    [[ "$pct" =~ ^[0-9]+(\.[0-9]+)?$ ]] || exit 0
    mapfile -t pargs < <(active_player_args)

    # Layer 2: ignore echoes of the exact pct media.sh just pushed to Eww
    if [[ -r "$LAST_PCT_FILE" ]]; then
      last_pct=$(< "$LAST_PCT_FILE" || echo "")
      if [[ "$last_pct" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
        if awk -v a="$pct" -v b="$last_pct" 'BEGIN { d = a - b; if (d < 0) d = -d; exit (d < 0.9) ? 0 : 1 }'; then
          exit 0
        fi
      fi
    fi

    # Layer 3: ignore echoes matching the player's actual live position
    len_us=$(playerctl "${pargs[@]}" metadata mpris:length 2>/dev/null || echo 0)
    cur_pos_s=$(playerctl "${pargs[@]}" position 2>/dev/null || echo "")
    if [[ ! "$len_us" =~ ^[0-9]+$ || "$len_us" -le 0 ]]; then
      exit 0
    fi
    if [[ "$cur_pos_s" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
      if awk -v p="$pct" -v cp="$cur_pos_s" -v l="$len_us" 'BEGIN { cur = (cp * 1e6 / l) * 100.0; d = p - cur; if (d < 0) d = -d; exit (d < 1.5) ? 0 : 1 }'; then
        exit 0
      fi
    fi

    # Layer 4: coalesce rapid drag ticks (latest-value-wins) and pause listen ticks while seeking
    printf '%s\n' "$pct" > "${SEEK_LATEST_FILE}.$$"
    mv -f "${SEEK_LATEST_FILE}.$$" "$SEEK_LATEST_FILE"
    : > "$SEEK_ACTIVE_FILE"

    exec 7>"$SEEK_LOCK_FILE"
    if ! flock -n 7; then
      exit 0
    fi

    sleep 0.04
    final_pct=""
    if [[ -r "$SEEK_LATEST_FILE" ]]; then
      IFS= read -r final_pct < "$SEEK_LATEST_FILE" || final_pct=""
    fi
    if [[ "$final_pct" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
      len_us=$(playerctl "${pargs[@]}" metadata mpris:length 2>/dev/null || echo 0)
      if [[ "$len_us" =~ ^[0-9]+$ && "$len_us" -gt 0 ]]; then
        target=$(awk -v p="$final_pct" -v l="$len_us" 'BEGIN { if (p<0) p=0; if (p>100) p=100; printf "%.1f", (l / 1e6) * (p / 100.0) }')
        playerctl "${pargs[@]}" position "$target" >/dev/null 2>&1 || true
        sleep 0.05
      fi
    fi
    rm -f "$SEEK_ACTIVE_FILE"
    eww_cmd update media="$(bash "$0" get)"
    ;;
esac
