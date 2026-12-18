"""Cached Claude images and on-demand local previews of recorded tool images."""
import base64
import binascii
import hashlib
import io
import json
import re
import os
from pathlib import Path
import shutil
from tempfile import NamedTemporaryFile
import threading

from PIL import Image

import app_paths

ROOT = Path(app_paths.DATA) / "tool-images"
MAX_DECODED = 20 * 1024 * 1024
THUMB_EDGE = 480
CACHE_LIMIT = 500 * 1024 * 1024
CACHE_TARGET = 400 * 1024 * 1024
RELAY_LIMIT = 8 * 1024 * 1024
_LOCK = threading.RLock()


def _write(path, data):
    with NamedTemporaryFile(dir=path.parent, suffix=".tmp", delete=False) as stream:
        tmp = Path(stream.name)
    try:
        tmp.write_bytes(data)
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def store(data: bytes, mime: str) -> dict | None:
    if len(data) > MAX_DECODED:
        return None
    ident = hashlib.sha256(data).hexdigest()[:32]
    directory = ROOT / ident
    ext = {"image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp"}.get(mime, "bin")
    with _LOCK, Image.open(io.BytesIO(data)) as im:
        width, height = im.size
        path = directory / ("image." + ext)
        thumb = directory / "thumb.webp"
        if not (path.is_file() and thumb.is_file()):
            im.thumbnail((THUMB_EDGE, THUMB_EDGE))
            output = io.BytesIO()
            im.convert("RGBA").save(output, "WEBP", quality=80)
            directory.mkdir(parents=True, exist_ok=True)
            _write(path, data)
            _write(thumb, output.getvalue())
    return dict(id=ident, ext=ext, width=width, height=height, bytes=len(data))


def claude_result(content):
    if content is None:
        return "", []
    if isinstance(content, str):
        return content[:16000], []
    lines, images = [], []
    for block in content if isinstance(content, list) else []:
        if not isinstance(block, dict):
            continue
        kind = block.get("type")
        source = block.get("source") or {}
        if kind == "text":
            lines.append(str(block.get("text") or ""))
        elif kind == "image" and isinstance(source, dict) and source.get("type") == "base64":
            try:
                encoded = source.get("data") or ""
                info = None if len(encoded) > 4 * ((MAX_DECODED + 2) // 3) else store(
                    base64.b64decode(encoded, validate=True), source.get("media_type"))
            except (ValueError, TypeError, OSError, Image.DecompressionBombError, binascii.Error):
                lines.append("图片 · 无法读取")
                continue
            if info is None:
                lines.append("图片 · 太大，未保存")
                continue
            size = info["bytes"]
            label = f"{size/1024:.0f} KB" if size < 1 << 20 else f"{size/(1<<20):.1f} MB"
            lines.append(f"图片 · {info['width']}×{info['height']} · {label}")
            images.append({k: info[k] for k in ("id", "width", "height", "bytes")})
            images[-1]["name"] = f"image-{info['id'][:8]}.{info['ext']}"
        else:
            lines.append(f"[{kind}]")
    return "\n".join(lines)[:16000], images


def prune():
    with _LOCK:
        if not ROOT.is_dir():
            return 0
        entries = []
        for directory in ROOT.iterdir():
            if not directory.is_dir() or directory.resolve() != ROOT.resolve() / directory.name:
                continue
            size = sum(p.stat().st_size for p in directory.iterdir() if p.is_file())
            entries.append((directory.stat().st_mtime_ns, directory, size))
        total = sum(v[2] for v in entries)
        count = 0
        if total > CACHE_LIMIT:
            for _, directory, size in sorted(entries):
                if directory.resolve().parent == ROOT.resolve():
                    shutil.rmtree(directory)
                    total -= size
                    count += 1
                if total <= CACHE_TARGET:
                    break
        return count

# A display record carries only a count and a private span in the owning
# transcript. Never treat a filename or a tool argument as permission to read it.
_INLINE = re.compile(r"^data:image/(png|jpeg|webp|gif);base64,", re.ASCII | re.IGNORECASE)
_MAX_RECORD = 64 << 20


def returned_images(output):
    if not isinstance(output, list):
        return
    for part in output:
        if not isinstance(part, dict) or part.get("type") not in ("input_image", "output_image", "image"):
            continue
        url = part.get("image_url")
        if isinstance(url, str) and _INLINE.match(url):
            yield url


def _record_image(entry, message, index, thumb):
    with entry.lock:
        row = entry.by_id.get(message) or {}
        span = row.get("_picture_span")
        if (not span or row.get("role") != "tool" or row.get("id") != message or
                not 0 <= index < row.get("tool_image_count", 0)):
            raise ValueError
        start, size = span
        if size > _MAX_RECORD:
            raise OverflowError
        path = entry.path
    # The log may have been rotated while the request was in flight.
    with path.open("rb") as f:
        f.seek(start)
        record = json.loads(f.read(size))
    payload = record.get("payload") or {}
    if (record.get("type") != "response_item" or
            payload.get("type") not in ("custom_tool_call_output", "function_call_output") or
            message != "exec:" + str(payload.get("call_id") or "")):
        raise ValueError
    url = next(v for i, v in enumerate(returned_images(payload.get("output"))) if i == index)
    prefix = _INLINE.match(url)
    if len(url) - prefix.end() > 4 * ((MAX_DECODED + 2) // 3):
        raise OverflowError
    data = base64.b64decode(url[prefix.end():], validate=True)
    if len(data) > MAX_DECODED:
        raise OverflowError
    fmt = prefix[1].lower()
    with Image.open(io.BytesIO(data), formats=[fmt.upper()]) as im:
        if im.width * im.height > 36_000_000:
            raise OverflowError
        if thumb:
            im.thumbnail((THUMB_EDGE, THUMB_EDGE))
            buf = io.BytesIO()
            im.convert("RGBA").save(buf, "WEBP", quality=84)
            return buf.getvalue(), "image/webp"
        im.verify()
        return data, "image/" + fmt


def serve_record_image(handler, app, body):
    import chats
    from chat_history import HistoryError
    tid, mid = body.get("id"), body.get("message")
    index, thumb = body.get("index"), body.get("thumb", True)
    if (not isinstance(tid, str) or not tid or not isinstance(mid, str) or not mid or
            type(index) is not int or type(thumb) is not bool):
        return handler._json({"error": "无效的图片编号"}, 400)
    try:
        _, entry = handler.server.history.transcript(app, tid)
        data, mime = _record_image(entry, mid, index, thumb)
    except (OverflowError, Image.DecompressionBombError):
        return handler._json({"error": "图片太大，无法预览"}, 413)
    except (chats.ChatError, HistoryError, OSError, ValueError, TypeError, StopIteration, binascii.Error,
            SyntaxError, AttributeError):
        return handler._json({"error": "这张图片暂时无法查看"}, 404)
    handler._send(200, data, mime, {"X-Content-Type-Options": "nosniff", "Cache-Control": "no-store"})
