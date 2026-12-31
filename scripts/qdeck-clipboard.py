#!/usr/bin/env python3
"""
QDeck Clipboard & Screenshot History Engine
Monitors Wayland clipboard (wl-paste --watch) and screenshot captures,
maintains deduplicated in-place JSON history for QuickShell FileView watchers,
generates cached Lanczos thumbnails, and handles copy/paste/pin/delete operations.
"""

import os
import re
import sys
import time
import json
import fcntl
import signal
import hashlib
import subprocess
from contextlib import contextmanager
from PIL import Image, ImageFile, ImageOps
ImageFile.LOAD_TRUNCATED_IMAGES = True

HOME = os.path.expanduser("~")
STATE_DIR = os.path.join(
    os.environ.get("XDG_STATE_HOME", os.path.join(HOME, ".local", "state")),
    "qdeck",
    "clipboard",
)
IMAGES_DIR = os.path.join(STATE_DIR, "images")
HISTORY_FILE = os.path.join(STATE_DIR, "history.json")
LOCK_FILE = os.path.join(STATE_DIR, "history.lock")
PID_FILE = os.path.join(STATE_DIR, "daemon.pid")
DISMISSED_FILE = os.path.join(STATE_DIR, "dismissed.json")
SELF_COPY_FILE = os.path.join(STATE_DIR, "self_copy.json")

THUMB_DIR = os.path.join(
    os.environ.get("XDG_CACHE_HOME", os.path.join(HOME, ".cache")),
    "qdeck",
    "clipboard-thumbs",
)
THUMB_SIZE = (320, 200)
MAX_UNPINNED = 60
MAX_TEXT_BYTES = 512 * 1024

TERMINAL_CLASSES = {
    "kitty",
    "foot",
    "footclient",
    "alacritty",
    "org.wezfurlong.wezterm",
    "wezterm",
    "com.mitchellh.ghostty",
    "ghostty",
    "konsole",
    "org.kde.konsole",
    "gnome-terminal",
    "gnome-terminal-server",
    "tilix",
    "terminator",
    "st",
    "st-256color",
    "xterm",
}

HEX_COLOR_RE = re.compile(r"^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$")
URL_RE = re.compile(r"^https?://\S+$")


def ensure_dirs():
    os.makedirs(STATE_DIR, exist_ok=True)
    os.makedirs(IMAGES_DIR, exist_ok=True)
    os.makedirs(THUMB_DIR, exist_ok=True)


def resolve_screenshot_dirs():
    dirs = []
    for cand in (
        os.environ.get("XDG_SCREENSHOTS_DIR", ""),
        os.path.join(HOME, "Pictures", "Screenshot"),
        os.path.join(HOME, "Pictures", "Screenshots"),
    ):
        if cand and os.path.isdir(cand) and cand not in dirs:
            dirs.append(cand)
    return dirs


@contextmanager
def history_lock():
    ensure_dirs()
    lock_fd = open(LOCK_FILE, "a+", encoding="utf-8")
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        finally:
            lock_fd.close()


def read_history_unlocked():
    if not os.path.isfile(HISTORY_FILE):
        return []
    try:
        with open(HISTORY_FILE, "r", encoding="utf-8") as f:
            data = json.load(f)
        raw_items = []
        if isinstance(data, dict) and isinstance(data.get("items"), list):
            raw_items = data["items"]
        elif isinstance(data, list):
            raw_items = data
        valid_items = []
        seen_ids = {}
        for it in raw_items:
            if not isinstance(it, dict):
                continue
            itype = it.get("type")
            if itype in ("image", "screenshot"):
                p = it.get("path")
                tp = it.get("thumbPath")
                if not ((p and os.path.exists(p)) or (tp and os.path.exists(tp))):
                    continue
            elif itype == "file":
                p = it.get("path")
                if not (p and os.path.exists(p)):
                    continue
            iid = str(it.get("id") or "")
            if iid and iid in seen_ids:
                prev_idx = seen_ids[iid]
                prev = valid_items[prev_idx]
                prev_thumb_ok = bool(prev.get("thumbPath", "").startswith(THUMB_DIR + os.sep) and os.path.isfile(prev.get("thumbPath", "")))
                cur_thumb_ok = bool(it.get("thumbPath", "").startswith(THUMB_DIR + os.sep) and os.path.isfile(it.get("thumbPath", "")))
                prev_score = (bool(prev.get("pinned")), prev_thumb_ok, float(prev.get("timestamp", 0) or 0))
                cur_score = (bool(it.get("pinned")), cur_thumb_ok, float(it.get("timestamp", 0) or 0))
                if cur_score > prev_score:
                    valid_items[prev_idx] = it
                continue
            if iid:
                seen_ids[iid] = len(valid_items)
            valid_items.append(it)
        return valid_items
    except Exception:
        pass
    return []


def read_dismissed_unlocked():
    if not os.path.isfile(DISMISSED_FILE):
        return set()
    try:
        with open(DISMISSED_FILE, "r", encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, list):
            return {str(x) for x in data if x}
    except Exception:
        pass
    return set()


def write_dismissed_unlocked(ids_iterable):
    ensure_dirs()
    keep = list(dict.fromkeys(str(x) for x in ids_iterable if x))[-200:]
    with open(DISMISSED_FILE, "w", encoding="utf-8") as f:
        json.dump(keep, f)


def mark_self_copy_unlocked(item_id):
    ensure_dirs()
    payload = {"id": item_id, "until": time.time() + 2.5}
    with open(SELF_COPY_FILE, "w", encoding="utf-8") as f:
        json.dump(payload, f)


def is_recent_self_copy_unlocked(item_id):
    if not os.path.isfile(SELF_COPY_FILE):
        return False
    try:
        with open(SELF_COPY_FILE, "r", encoding="utf-8") as f:
            data = json.load(f)
        return (
            isinstance(data, dict)
            and data.get("id") == item_id
            and float(data.get("until", 0)) >= time.time()
        )
    except Exception:
        return False


def write_history_unlocked(items):
    """
    Write in-place (truncate + flush) so Quickshell FileView's Linux inotify
    watch never loses track of the inode across updates.
    """
    ensure_dirs()
    dedup = {}
    for it in items:
        if not isinstance(it, dict):
            continue
        iid = str(it.get("id") or "")
        if not iid:
            dedup[f"_anon_{len(dedup)}"] = it
            continue
        prev = dedup.get(iid)
        if prev is None:
            dedup[iid] = it
        else:
            prev_t = bool(prev.get("thumbPath", "").startswith(THUMB_DIR + os.sep) and os.path.isfile(prev.get("thumbPath", "")))
            cur_t = bool(it.get("thumbPath", "").startswith(THUMB_DIR + os.sep) and os.path.isfile(it.get("thumbPath", "")))
            if (bool(it.get("pinned")), cur_t, float(it.get("timestamp", 0) or 0)) > (bool(prev.get("pinned")), prev_t, float(prev.get("timestamp", 0) or 0)):
                dedup[iid] = it
    items = list(dedup.values())

    pinned = [it for it in items if it.get("pinned")]
    unpinned = [it for it in items if not it.get("pinned")]
    unpinned.sort(key=lambda x: x.get("timestamp", 0), reverse=True)
    unpinned = unpinned[:MAX_UNPINNED]

    merged = pinned + unpinned
    merged.sort(key=lambda x: (1 if x.get("pinned") else 0, x.get("timestamp", 0)), reverse=True)

    # Clean up unreferenced cached blobs inside IMAGES_DIR & THUMB_DIR
    keep_paths = {it.get("path") for it in merged if it.get("path")}
    keep_thumbs = {it.get("thumbPath") for it in merged if it.get("thumbPath")}

    for fname in os.listdir(IMAGES_DIR):
        fpath = os.path.join(IMAGES_DIR, fname)
        if fpath not in keep_paths:
            try:
                os.remove(fpath)
            except OSError:
                pass

    for fname in os.listdir(THUMB_DIR):
        tpath = os.path.join(THUMB_DIR, fname)
        if tpath not in keep_thumbs:
            try:
                os.remove(tpath)
            except OSError:
                pass

    payload = {"items": merged, "updatedAt": int(time.time())}
    if os.path.exists(HISTORY_FILE):
        with open(HISTORY_FILE, "r+", encoding="utf-8") as f:
            f.seek(0)
            json.dump(payload, f, ensure_ascii=False, indent=2)
            f.truncate()
            f.flush()
    else:
        with open(HISTORY_FILE, "w", encoding="utf-8") as f:
            json.dump(payload, f, ensure_ascii=False, indent=2)
            f.flush()
    return merged


def generate_thumbnail(img_path, key_id):
    thumb_path = os.path.join(THUMB_DIR, f"{key_id}.jpg")
    if os.path.isfile(thumb_path):
        try:
            with Image.open(img_path) as im:
                return thumb_path, im.width, im.height
        except Exception:
            pass
    try:
        with Image.open(img_path) as im:
            w, h = im.width, im.height
            rgb = im.convert("RGB") if im.mode != "RGB" else im
            fitted = ImageOps.fit(rgb, THUMB_SIZE, method=Image.Resampling.LANCZOS)
            tmp = thumb_path + ".tmp"
            fitted.save(tmp, format="JPEG", quality=88, optimize=True)
            os.replace(tmp, thumb_path)
            return thumb_path, w, h
    except Exception:
        return img_path, 0, 0


def find_matching_screenshot(sha_hex):
    for sdir in resolve_screenshot_dirs():
        try:
            entries = sorted(os.scandir(sdir), key=lambda e: e.stat().st_mtime, reverse=True)[:30]
        except OSError:
            continue
        for entry in entries:
            if not entry.is_file():
                continue
            if os.path.splitext(entry.name)[1].lower() not in (".png", ".jpg", ".jpeg", ".webp"):
                continue
            try:
                h = hashlib.sha256()
                with open(entry.path, "rb") as f:
                    while chunk := f.read(65536):
                        h.update(chunk)
                if h.hexdigest() == sha_hex:
                    return entry.path
            except OSError:
                pass
    return None


def upsert_image(raw_bytes, preferred_path=None, ts=None, source="clipboard", pinned=False, return_id=False):
    if not raw_bytes or len(raw_bytes) < 32:
        return "" if return_id else False
    sha_hex = hashlib.sha256(raw_bytes).hexdigest()
    item_id = f"img-{sha_hex[:16]}"
    now = ts if ts is not None else time.time()

    with history_lock():
        dismissed = read_dismissed_unlocked()
        if source == "screenshot" and item_id in dismissed:
            return "" if return_id else False
        if source == "clipboard" and ts is None and is_recent_self_copy_unlocked(item_id):
            return item_id if return_id else True
        if source in ("clipboard", "drop") and item_id in dismissed:
            dismissed.discard(item_id)
            write_dismissed_unlocked(dismissed)

        items = read_history_unlocked()
        for it in items:
            if it.get("id") == item_id:
                existing_path = it.get("path", "")
                if existing_path and os.path.isfile(existing_path):
                    changed = False
                    # Preserve explicit timestamp unless clipboard capture is newer
                    if ts is None or now > it.get("timestamp", 0):
                        it["timestamp"] = now
                        changed = True
                    if pinned and not it.get("pinned"):
                        it["pinned"] = True
                        changed = True
                    if preferred_path and os.path.isfile(preferred_path) and it.get("path") != preferred_path:
                        it["path"] = preferred_path
                        it["title"] = os.path.basename(preferred_path)
                        changed = True
                    cur_tp = it.get("thumbPath") or ""
                    if not (cur_tp.startswith(THUMB_DIR + os.sep) and os.path.isfile(cur_tp)):
                        tp, tw, th = generate_thumbnail(it["path"], sha_hex[:16])
                        it["thumbPath"] = tp
                        if tw and th:
                            it["width"], it["height"] = tw, th
                        changed = True
                    try:
                        st_e = os.stat(it["path"])
                        if it.get("srcSize") != st_e.st_size or it.get("srcMtime") != int(st_e.st_mtime):
                            it["srcSize"] = st_e.st_size
                            it["srcMtime"] = int(st_e.st_mtime)
                            changed = True
                    except OSError:
                        pass
                    if changed:
                        write_history_unlocked(items)
                    return item_id if return_id else True

        img_path = preferred_path
        if not img_path or not os.path.isfile(img_path):
            matched = find_matching_screenshot(sha_hex)
            if matched:
                img_path = matched
            else:
                img_path = os.path.join(IMAGES_DIR, f"{sha_hex[:16]}.png")
                with open(img_path, "wb") as f:
                    f.write(raw_bytes)

        thumb_path, w, h = generate_thumbnail(img_path, sha_hex[:16])
        src_size, src_mtime = len(raw_bytes), int(now)
        try:
            st_i = os.stat(img_path)
            src_size, src_mtime = st_i.st_size, int(st_i.st_mtime)
        except OSError:
            pass
        entry = {
            "id": item_id,
            "type": "image",
            "mime": "image/png",
            "path": img_path,
            "thumbPath": thumb_path,
            "width": w,
            "height": h,
            "sizeBytes": len(raw_bytes),
            "srcSize": src_size,
            "srcMtime": src_mtime,
            "title": os.path.basename(img_path),
            "timestamp": now,
            "pinned": bool(pinned),
            "source": source,
        }
        items.insert(0, entry)
        write_history_unlocked(items)
        return item_id if return_id else True


def upsert_text(text, ts=None, pinned=False, return_id=False):
    if not text or not text.strip():
        return "" if return_id else False
    raw = text.encode("utf-8", errors="replace")
    if len(raw) > MAX_TEXT_BYTES:
        return "" if return_id else False

    sha_hex = hashlib.sha256(b"text:" + raw).hexdigest()
    item_id = f"txt-{sha_hex[:16]}"
    now = ts if ts is not None else time.time()

    stripped = text.strip()
    lines = text.splitlines()
    collapsed = " ".join(stripped.split())
    preview = collapsed[:220] + ("…" if len(collapsed) > 220 else "")
    is_color = bool(HEX_COLOR_RE.match(stripped))
    is_url = bool(URL_RE.match(stripped))
    is_code = (
        not is_url
        and not is_color
        and (
            len(lines) > 1
            or any(tok in text for tok in ("{", "}", "=>", "function ", "def ", "import ", "const ", "return "))
        )
    )

    with history_lock():
        if ts is None and is_recent_self_copy_unlocked(item_id):
            return item_id if return_id else True
        items = read_history_unlocked()
        for it in items:
            if it.get("id") == item_id:
                it["timestamp"] = now
                if pinned:
                    it["pinned"] = True
                write_history_unlocked(items)
                return item_id if return_id else True

        entry = {
            "id": item_id,
            "type": "text",
            "mime": "text/plain",
            "text": text,
            "preview": preview,
            "isColor": is_color,
            "colorHex": stripped if is_color else "",
            "isUrl": is_url,
            "isCode": is_code,
            "lineCount": max(1, len(lines)),
            "charCount": len(text),
            "timestamp": now,
            "pinned": bool(pinned),
        }
        items.insert(0, entry)
        write_history_unlocked(items)
        return item_id if return_id else True


def upsert_file(path, pinned=False, return_id=False):
    if not path:
        return "" if return_id else False
    path = os.path.expanduser(str(path).strip())
    if not os.path.exists(path):
        return "" if return_id else False

    canon = os.path.realpath(path)
    filename = os.path.basename(canon)
    ext = os.path.splitext(filename)[1].lower().lstrip(".")
    try:
        st = os.stat(canon)
    except OSError:
        return "" if return_id else False

    sha_hex = hashlib.sha256(f"file:{canon}:{st.st_size}".encode("utf-8")).hexdigest()
    item_id = f"file-{sha_hex[:16]}"
    now = time.time()

    with history_lock():
        items = read_history_unlocked()
        for it in items:
            if it.get("id") == item_id:
                it["timestamp"] = now
                if pinned:
                    it["pinned"] = True
                write_history_unlocked(items)
                return item_id if return_id else True

        entry = {
            "id": item_id,
            "type": "file",
            "path": canon,
            "filename": filename,
            "extension": ext,
            "sizeBytes": st.st_size,
            "timestamp": now,
            "pinned": pinned,
        }
        items.insert(0, entry)
        write_history_unlocked(items)
        return item_id if return_id else True


def capture_clipboard():
    try:
        res = subprocess.run(
            ["wl-paste", "--list-types"],
            capture_output=True,
            text=True,
            timeout=1.5,
        )
        if res.returncode != 0:
            return
        mime_types = [m.strip() for m in res.stdout.splitlines() if m.strip()]
    except Exception:
        return

    if not mime_types:
        return

    # Respect KDE/Wayland secret password manager hint
    if "x-kde-passwordManagerHint" in mime_types:
        try:
            sec = subprocess.run(
                ["wl-paste", "--type", "x-kde-passwordManagerHint"],
                capture_output=True,
                text=True,
                timeout=1.0,
            )
            if "secret" in sec.stdout.lower():
                return
        except Exception:
            return

    # Check if image payload should be captured
    image_mime = None
    for cand in ("image/png", "image/jpeg", "image/webp"):
        if cand in mime_types:
            image_mime = cand
            break

    plain_mime = None
    for cand in ("text/plain;charset=utf-8", "UTF8_STRING", "text/plain"):
        if cand in mime_types:
            plain_mime = cand
            break

    plain_text = ""
    if plain_mime:
        try:
            txt_res = subprocess.run(
                ["wl-paste", "--no-newline", "--type", plain_mime],
                capture_output=True,
                timeout=1.5,
            )
            if txt_res.returncode == 0:
                plain_text = txt_res.stdout.decode("utf-8", errors="replace")
        except Exception:
            pass

    if image_mime and (not plain_text.strip() or plain_text.startswith("file://")):
        try:
            img_res = subprocess.run(
                ["wl-paste", "--type", image_mime],
                capture_output=True,
                timeout=3.0,
            )
            if img_res.returncode == 0 and img_res.stdout:
                upsert_image(img_res.stdout, source="clipboard")
                return
        except Exception:
            pass

    if plain_text.strip():
        upsert_text(plain_text)


def sync_screenshots(limit=12):
    """Index existing/new screenshots quickly without re-hashing unchanged files."""
    candidates = []
    for sdir in resolve_screenshot_dirs():
        try:
            entries = sorted(
                (e for e in os.scandir(sdir) if e.is_file()),
                key=lambda e: e.stat().st_mtime,
                reverse=True,
            )[:limit]
        except OSError:
            continue
        for entry in entries:
            ext = os.path.splitext(entry.name)[1].lower()
            if ext not in (".png", ".jpg", ".jpeg", ".webp"):
                continue
            try:
                st = entry.stat()
                if st.st_size > 25 * 1024 * 1024 or st.st_size < 64:
                    continue
                candidates.append((os.path.realpath(entry.path), st.st_size, st.st_mtime))
            except OSError:
                continue

    # Sort across all screenshot dirs together and keep only the newest `limit`
    candidates.sort(key=lambda c: c[2], reverse=True)
    candidates = candidates[:limit]
    candidates.reverse()

    with history_lock():
        items = read_history_unlocked()
        dismissed = read_dismissed_unlocked()
        dirty = False
        unpinned_ts = sorted(float(it.get("timestamp", 0) or 0) for it in items if not it.get("pinned"))
        evict_cutoff = unpinned_ts[len(unpinned_ts) - MAX_UNPINNED] if len(unpinned_ts) >= MAX_UNPINNED else 0.0
        # Repair any legacy full-res PNG thumbPath entries and detect duplicate IDs already cleaned by read_history_unlocked
        by_path = {}
        by_id = {}
        for it in items:
            if it.get("type") not in ("image", "screenshot"):
                continue
            iid = str(it.get("id") or "")
            p = it.get("path") or ""
            tp = it.get("thumbPath") or ""
            if p and os.path.isfile(p) and not it.get("thumbFailed") and not (tp.startswith(THUMB_DIR + os.sep) and os.path.isfile(tp)):
                key = iid.removeprefix("img-") or hashlib.sha256(p.encode()).hexdigest()[:16]
                new_tp, tw, th = generate_thumbnail(p, key)
                if new_tp != tp and new_tp.startswith(THUMB_DIR + os.sep):
                    it["thumbPath"] = new_tp
                    if tw and th:
                        it["width"], it["height"] = tw, th
                else:
                    it["thumbFailed"] = True
                dirty = True
            if p:
                rp = os.path.realpath(p)
                prev_p = by_path.get(rp)
                # Prefer entries whose srcSize/srcMtime match the current file on disk
                if prev_p is None or (it.get("srcSize") is not None and prev_p.get("srcSize") is None):
                    by_path[rp] = it
            if iid:
                by_id[iid] = it

        # Also clean up on disk if raw history.json had duplicate IDs
        try:
            raw_data = json.load(open(HISTORY_FILE, "r", encoding="utf-8")) if os.path.isfile(HISTORY_FILE) else {}
            raw_len = len(raw_data.get("items") or []) if isinstance(raw_data, dict) else 0
            if raw_len > len(items):
                dirty = True
        except Exception:
            pass

        for real_path, fsize, fmtime in candidates:
            if evict_cutoff and fmtime <= evict_cutoff:
                continue
            existing = by_path.get(real_path)
            if existing is not None:
                if existing.get("srcSize") == fsize and existing.get("srcMtime") == int(fmtime):
                    continue
                tp = existing.get("thumbPath") or ""
                thumb_ok = tp.startswith(THUMB_DIR + os.sep) and os.path.isfile(tp)
                if existing.get("sizeBytes") == fsize and abs(float(existing.get("timestamp", 0) or 0) - fmtime) < 5 and thumb_ok:
                    existing["srcSize"] = fsize
                    existing["srcMtime"] = int(fmtime)
                    dirty = True
                    continue

            try:
                with open(real_path, "rb") as f:
                    raw = f.read()
            except OSError:
                continue
            if len(raw) < 32:
                continue
            sha_hex = hashlib.sha256(raw).hexdigest()
            item_id = f"img-{sha_hex[:16]}"
            if item_id in dismissed:
                continue
            cur = by_id.get(item_id)
            if cur is not None:
                cur_tp = cur.get("thumbPath") or ""
                if fmtime > float(cur.get("timestamp", 0) or 0):
                    cur["timestamp"] = fmtime
                    dirty = True
                if not (cur_tp.startswith(THUMB_DIR + os.sep) and os.path.isfile(cur_tp)):
                    new_tp, tw, th = generate_thumbnail(real_path, sha_hex[:16])
                    cur["thumbPath"] = new_tp
                    if tw and th:
                        cur["width"], cur["height"] = tw, th
                    dirty = True
                if cur.get("srcSize") != fsize or cur.get("srcMtime") != int(fmtime):
                    cur["srcSize"] = fsize
                    cur["srcMtime"] = int(fmtime)
                    dirty = True
                continue

            thumb_path, w, h = generate_thumbnail(real_path, sha_hex[:16])
            entry = {
                "id": item_id,
                "type": "image",
                "mime": "image/png",
                "path": real_path,
                "thumbPath": thumb_path,
                "width": w,
                "height": h,
                "sizeBytes": len(raw),
                "srcSize": fsize,
                "srcMtime": int(fmtime),
                "title": os.path.basename(real_path),
                "timestamp": fmtime,
                "pinned": False,
                "source": "screenshot",
            }
            items.insert(0, entry)
            by_path[real_path] = entry
            by_id[item_id] = entry
            dirty = True

        if dirty:
            write_history_unlocked(items)


def copy_item(item_id, promote=False):
    with history_lock():
        items = read_history_unlocked()
        target = next((it for it in items if it.get("id") == item_id), None)
        if not target:
            return False

        mark_self_copy_unlocked(item_id)
        if promote:
            target["timestamp"] = time.time()
            write_history_unlocked(items)

    # IMPORTANT: wl-copy forks into background and inherits pipes unless detached to DEVNULL
    if target.get("type") == "image":
        path = target.get("path", "")
        if not path or not os.path.isfile(path):
            return False
        with open(path, "rb") as f:
            data = f.read()
        mime = "image/png"
        ext = os.path.splitext(path)[1].lower()
        if ext in (".jpg", ".jpeg"):
            mime = "image/jpeg"
        elif ext == ".webp":
            mime = "image/webp"
        proc = subprocess.Popen(
            ["wl-copy", "--type", mime],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        proc.stdin.write(data)
        proc.stdin.close()
        proc.wait(timeout=2.0)
        return True
    elif target.get("type") == "file":
        path = target.get("path", "")
        if not path or not os.path.exists(path):
            return False
        import urllib.parse
        uri = f"file://{urllib.parse.quote(path)}\r\n"
        proc = subprocess.Popen(
            ["wl-copy", "--type", "text/uri-list"],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        proc.stdin.write(uri.encode("utf-8"))
        proc.stdin.close()
        proc.wait(timeout=2.0)
        subprocess.run(["wl-copy", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return True
    else:
        text = target.get("text", "")
        proc = subprocess.Popen(
            ["wl-copy"],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        proc.stdin.write(text.encode("utf-8"))
        proc.stdin.close()
        proc.wait(timeout=2.0)
        return True


def paste_item(item_id):
    if not copy_item(item_id):
        return False

    time.sleep(0.08)
    mods = "CTRL"
    active_addr = ""
    try:
        aw = subprocess.run(["hyprctl", "activewindow", "-j"], capture_output=True, text=True, timeout=1.0)
        if aw.returncode == 0 and aw.stdout.strip():
            info = json.loads(aw.stdout)
            active_addr = str(info.get("address") or "").strip()
            win_class = str(info.get("class") or info.get("initialClass") or "").lower()
            if win_class in TERMINAL_CLASSES or "term" in win_class:
                mods = "CTRL SHIFT"
    except Exception:
        pass

    # Support Hyprland Lua mode (v0.57+) cleanly
    try:
        win_arg = f', window = "address:{active_addr}"' if active_addr else ""
        res = subprocess.run(
            ["hyprctl", "dispatch", f'hl.dsp.send_shortcut({{ mods = "{mods}", key = "V"{win_arg} }})'],
            capture_output=True,
            text=True,
            timeout=1.0,
        )
        if res.returncode != 0 or "error:" in (res.stdout + res.stderr).lower():
            subprocess.run(
                ["hyprctl", "dispatch", "sendshortcut", f"{mods}, V,{(' address:' + active_addr) if active_addr else ''}"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=1.0,
            )
    except Exception:
        pass
    return True


def toggle_pin(item_id):
    with history_lock():
        items = read_history_unlocked()
        for it in items:
            if it.get("id") == item_id:
                it["pinned"] = not bool(it.get("pinned"))
                write_history_unlocked(items)
                return True
    return False


def delete_item(item_id):
    with history_lock():
        dismissed = read_dismissed_unlocked()
        dismissed.add(item_id)
        write_dismissed_unlocked(dismissed)

        items = read_history_unlocked()
        new_items = [it for it in items if it.get("id") != item_id]
        if len(new_items) != len(items):
            write_history_unlocked(new_items)
            return True
    return False


def clear_unpinned():
    with history_lock():
        items = read_history_unlocked()
        pinned = [it for it in items if it.get("pinned")]
        write_history_unlocked(pinned)


def run_daemon():
    ensure_dirs()
    # Replace stale daemon cleanly
    if os.path.isfile(PID_FILE):
        try:
            old_pid = int(open(PID_FILE, "r").read().strip())
            if old_pid != os.getpid():
                os.kill(old_pid, 0)
                # Alive; keep existing single daemon
                return
        except Exception:
            pass

    with open(PID_FILE, "w", encoding="utf-8") as f:
        f.write(str(os.getpid()))

    running = True
    watch_proc = None

    def handle_stop(signum, frame):
        nonlocal running
        running = False
        if watch_proc and watch_proc.poll() is None:
            watch_proc.terminate()

    signal.signal(signal.SIGTERM, handle_stop)
    signal.signal(signal.SIGINT, handle_stop)

    # Initial sync of existing screenshots & active clipboard
    sync_screenshots(limit=14)
    capture_clipboard()

    script_self = os.path.realpath(__file__)
    last_mtimes = {}

    try:
        while running:
            if watch_proc is None or watch_proc.poll() is not None:
                try:
                    watch_proc = subprocess.Popen(
                        ["wl-paste", "--watch", sys.executable, script_self, "capture"],
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                    )
                except Exception:
                    watch_proc = None

            # Lightweight directory mtime check for save-only screenshots (0.0% CPU)
            changed = False
            for sdir in resolve_screenshot_dirs():
                try:
                    mt = os.stat(sdir).st_mtime
                    if last_mtimes.get(sdir) != mt:
                        last_mtimes[sdir] = mt
                        changed = True
                except OSError:
                    pass
            if changed:
                sync_screenshots(limit=6)

            time.sleep(1.5)
    finally:
        if watch_proc and watch_proc.poll() is None:
            watch_proc.terminate()
        try:
            if os.path.isfile(PID_FILE) and open(PID_FILE).read().strip() == str(os.getpid()):
                os.remove(PID_FILE)
        except OSError:
            pass


def ensure_daemon_running():
    ensure_dirs()
    if os.path.isfile(PID_FILE):
        try:
            old_pid = int(open(PID_FILE, "r", encoding="utf-8").read().strip())
            os.kill(old_pid, 0)
            return
        except Exception:
            pass
    try:
        subprocess.Popen(
            [sys.executable, os.path.realpath(__file__), "daemon"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except Exception:
        pass


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "list"
    if cmd == "daemon":
        run_daemon()
    elif cmd == "capture":
        capture_clipboard()
    elif cmd == "sync":
        ensure_daemon_running()
        sync_screenshots(limit=14)
        capture_clipboard()
    elif cmd == "list":
        with history_lock():
            items = read_history_unlocked()
        print(json.dumps({"items": items}, ensure_ascii=False))
    elif cmd == "copy" and len(sys.argv) > 2:
        copy_item(sys.argv[2])
    elif cmd == "paste" and len(sys.argv) > 2:
        paste_item(sys.argv[2])
    elif cmd == "pin" and len(sys.argv) > 2:
        toggle_pin(sys.argv[2])
    elif cmd == "delete" and len(sys.argv) > 2:
        delete_item(sys.argv[2])
    elif cmd == "add-image" and len(sys.argv) > 2:
        img_p = os.path.expanduser(sys.argv[2])
        if os.path.isfile(img_p):
            with open(img_p, "rb") as f:
                raw_img = f.read()
            iid = upsert_image(raw_img, preferred_path=os.path.realpath(img_p), source="drop", pinned=True, return_id=True)
            if iid:
                print(iid)
    elif cmd == "add-file" and len(sys.argv) > 2:
        iid = upsert_file(sys.argv[2], pinned=True, return_id=True)
        if iid:
            print(iid)
    elif cmd == "add-text" and len(sys.argv) > 2:
        raw_txt = sys.stdin.read() if sys.argv[2] == "-" else " ".join(sys.argv[2:])
        iid = upsert_text(raw_txt, pinned=True, return_id=True)
        if iid:
            print(iid)
    elif cmd == "clear":
        clear_unpinned()
    else:
        print(f"Usage: {sys.argv[0]} {{daemon|capture|sync|list|copy|paste|pin|delete|clear}}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
