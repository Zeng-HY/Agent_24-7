"""12-14: static/console-ui.js lives on disk as ordered parts (static/console-ui/) so that several lanes can edit
it at once. The server joins the parts with nothing in between; the page still loads one /console-ui.js."""
from __future__ import annotations

from pathlib import Path

# logical file name -> (folder under static, its parts in order). The parts are pieces of one function body, not
# scripts of their own: edit them in place, and keep this order.
JOINED: dict[str, tuple[str, tuple[str, ...]]] = {
    "console-ui.js": ("console-ui", (
        "01-core.js", "02-sidebar.js", "03-core.js", "04-topbar.js", "05-core.js", "06-topbar.js", "07-core.js",
        "08-sidebar.js", "09-core.js", "10-rightpane.js", "11-core.js", "12-keys.js", "13-core.js",
    )),
}


def parts(static_dir: Path, name: str) -> list[Path]:
    """The part files of a joined file, in order; an empty list for any other name."""
    if name not in JOINED:
        return []
    folder, names = JOINED[name]
    return [static_dir / folder / part for part in names]


def exists(static_dir: Path, name: str) -> bool:
    """Whether the file can be served: every part is there for a joined file, the file itself for any other."""
    listed = parts(static_dir, name)
    return all(part.is_file() for part in listed) if listed else (static_dir / name).is_file()


def read(static_dir: Path, name: str) -> bytes:
    """The bytes to serve: the parts joined with nothing in between for a joined file, the file itself for any other."""
    listed = parts(static_dir, name)
    if not listed:
        return (static_dir / name).read_bytes()
    return b"".join(part.read_bytes() for part in listed)


def joined(static_dir: Path, name: str) -> bytes | None:
    """For test servers that serve static files straight from disk: the joined bytes for a joined file, None for any
    other name (they then serve the file as before)."""
    return read(static_dir, name) if name in JOINED else None
