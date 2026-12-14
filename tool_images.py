"""Cache images returned by Claude tools."""
import base64
import binascii
import hashlib
import io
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
