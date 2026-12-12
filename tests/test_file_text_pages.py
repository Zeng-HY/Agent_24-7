from urllib.parse import urlencode
import json

import pytest

import file_text
from test_file_api import row_for
from test_static_cache import http_server


def pages(path):
    offset = 0
    while True:
        page = file_text.read(path, offset=offset)
        assert page["offset"] == offset
        assert page["total_size"] == path.stat().st_size
        yield page
        if page["next_offset"] is None:
            assert not page["truncated"]
            break
        assert page["truncated"] and page["next_offset"] > offset
        offset = page["next_offset"]


@pytest.mark.parametrize("encoding,mib", [("utf-8", 5), ("gb18030", 5), ("utf-8-sig", 3)])
def test_numbered_lines(tmp_path, encoding, mib):
    prefix = "a" * 16384 + "\n" if encoding == "gb18030" else ""
    width = len("行 000001\n".encode("utf-8" if encoding == "utf-8-sig" else encoding))
    content = prefix + "".join(f"行 {i:06}\n" for i in range((mib << 20) // width))
    path = tmp_path / "text"
    path.write_bytes(content.encode(encoding))
    parts = list(pages(path))
    assert len(parts) == (mib + 1) // 2
    assert all(p["text"].endswith("\n") and p["encoding"] == encoding for p in parts)
    assert "".join(p["text"] for p in parts) == content
    assert sum(p["lines"] for p in parts) == len(content.splitlines())


def test_short_first_page(tmp_path):
    raw = "中文\r\nline".encode()
    path = tmp_path / "short"
    path.write_bytes(raw)
    old_text = file_text._decode(raw, "utf-8", False)
    assert file_text.read(path) == {"text": old_text, "encoding": "utf-8", "truncated": False,
                                    "total_size": len(raw), "lines": len(old_text.splitlines()),
                                    "offset": 0, "next_offset": None}


def test_invalid_offsets_and_utf16(tmp_path):
    path = tmp_path / "utf16"
    path.write_bytes(("中" * (2 << 20)).encode("utf-16"))
    for offset in (-1, 10, path.stat().st_size):
        with pytest.raises(ValueError, match="^offset$"):
            file_text.read(path, offset=offset)
    first = file_text.read(path)
    assert first["truncated"] and first["next_offset"] is None


def test_single_long_line(tmp_path):
    content = "中" * (1 << 20)
    path = tmp_path / "long"
    path.write_bytes(content.encode())
    assert "".join(p["text"] for p in pages(path)) == content


def test_offset_http(tmp_path, http_server):
    path = tmp_path / "short.txt"
    path.write_bytes(b"text")
    server, get = http_server
    server.history, row = row_for(tmp_path, path)
    server.files = None
    url = "/api/file/text?" + urlencode({"file": row["id"], "id": "c", "app": "codex"})
    for offset in ("abc", "8", ""):
        status, _, body = get(url + "&offset=" + offset)
        assert status == 400
        assert json.loads(body)["error"] == "这个位置读不了，请从头重新打开文件"
    status, _, body = get(url)
    assert status == 200
    made = json.loads(body)
    assert made["offset"] == 0 and made["next_offset"] is None
