from pathlib import Path

import static_parts


STATIC = Path(__file__).resolve().parents[1] / "static"
NAME = "console-ui.js"


def test_console_ui_parts_are_exactly_the_listed_ones():
    folder, names = static_parts.JOINED[NAME]
    assert {p.name for p in (STATIC / folder).iterdir() if p.is_file()} == set(names)


def test_each_part_is_whole_lines():
    for part in static_parts.parts(STATIC, NAME):
        data = part.read_bytes()
        assert data.endswith(b"\n")
        assert not data.startswith(b"\xef\xbb\xbf")
        assert b"\r" not in data


def test_joined_file_is_one_function():
    script = static_parts.read(STATIC, NAME).decode("utf-8")
    assert script.startswith("/* Teleply PC Unified Central Console controller")
    assert script.count("function initializeConsoleUI() {") == 1
    assert script.endswith("else initializeConsoleUI();\n")
    assert len(script.splitlines()) == 3401


def test_missing_part_is_not_served(tmp_path):
    folder, names = static_parts.JOINED[NAME]
    (tmp_path / folder).mkdir()
    for name in names:
        (tmp_path / folder / name).write_bytes(name.encode())
    assert static_parts.exists(tmp_path, NAME)
    assert static_parts.read(tmp_path, NAME) == "".join(names).encode()
    (tmp_path / folder / "07-core.js").unlink()
    assert not static_parts.exists(tmp_path, NAME)
    (tmp_path / "theme.js").write_bytes(b"theme")
    assert static_parts.read(tmp_path, "theme.js") == b"theme"
    assert static_parts.joined(tmp_path, "theme.js") is None


def test_part_numbers_follow_the_order():
    names = static_parts.JOINED[NAME][1]
    assert names == tuple(sorted(names))
