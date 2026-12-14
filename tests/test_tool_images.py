import base64
import io
import threading
from types import SimpleNamespace

import pytest
from PIL import Image

import app_paths
import tool_images
from agents.claude import ClaudeAgent


@pytest.fixture(autouse=True)
def isolated(tmp_path, monkeypatch):
    monkeypatch.setattr(app_paths, "DATA", tmp_path)
    monkeypatch.setattr(tool_images, "ROOT", tmp_path / "tool-images")


def sample():
    buf = io.BytesIO()
    Image.new("RGB", (1600, 1000)).save(buf, "PNG")
    return [{"type": "text", "text": "结果"}, {"type": "image", "source": {
        "type": "base64", "media_type": "image/png", "data": base64.b64encode(buf.getvalue()).decode()}}]


def test_result_and_reuse():
    blocks = sample()
    text, images = tool_images.claude_result(blocks)
    assert text.startswith("结果\n图片 · 1600×1000 · ")
    assert "base64" not in text and "iVBOR" not in text
    img, = images
    assert (img["width"], img["height"]) == (1600, 1000)
    path = tool_images.ROOT / img["id"] / "image.png"
    before = path.stat().st_mtime_ns
    assert tool_images.claude_result(blocks) == (text, images)
    assert path.stat().st_mtime_ns == before


def test_plain_and_limit(monkeypatch):
    assert tool_images.claude_result(None) == ("", [])
    assert tool_images.claude_result("abc") == ("abc", [])
    monkeypatch.setattr(tool_images, "MAX_DECODED", 8)
    assert tool_images.claude_result(sample())[0].endswith("图片 · 太大，未保存")
    assert not tool_images.ROOT.exists()


def test_prune(monkeypatch):
    import os
    for i in range(3):
        directory = tool_images.ROOT / str(i)
        directory.mkdir(parents=True)
        (directory / "image.png").write_bytes(b"1234")
        os.utime(directory, (100+i,100+i))
    monkeypatch.setattr(tool_images, "CACHE_LIMIT", 10)
    monkeypatch.setattr(tool_images, "CACHE_TARGET", 8)
    assert tool_images.prune() == 1
    assert {p.name for p in tool_images.ROOT.iterdir()} == {"1", "2"}


def test_image_access(monkeypatch):
    import console_layout
    _, images = tool_images.claude_result(sample())
    q = {"id": "thread", "image": images[0]["id"]}
    entry = SimpleNamespace(lock=threading.Lock(), messages=[{"images":images}])
    history = SimpleNamespace(transcript=lambda app, tid: (None, entry))
    replies = []
    h = SimpleNamespace(_query=lambda:q, server=SimpleNamespace(history=history), headers={},
                        _json=lambda data, status: replies.append((status,data)),
                        _send=lambda status, raw, mime, headers: replies.append((status,mime)))
    def read():
        ClaudeAgent().http_get(h,"tool-image")
        return replies.pop()
    assert read() == (200, "image/png")
    h.headers[console_layout.PROXY_HEADERS[0]] = "1"
    monkeypatch.setattr(tool_images,"RELAY_LIMIT",1)
    assert read() == (413, {"reason_code":"too_large_for_relay"})
    q["thumb"] = "1"
    assert read() == (200, "image/webp")
    entry.messages.clear()
    assert read()[0] == 403
