#!/usr/bin/env python3
r"""Fail when a Chinese string in the iPhone app or the island widget has no English.

Every Swift string literal that contains a Han character must have an entry in the
String Catalog of its target (``Teleply/Resources/Localizable.xcstrings`` for the app,
``TeleplyIslandWidget/Localizable.xcstrings`` for the extension).  SwiftUI turns the
interpolations of a literal into format specifiers, so ``"还有 \(n) 个"`` is looked up
as ``"还有 %lld 个"``; a literal written with ``String(format:)`` is already a key.

A literal with its English beside it, ``Labels.pick("…", english: "…")``, needs no entry.

Strings that are deliberately not translated (debug-only sections, the diagnostics
export, demo content) go one per line in ``strings-allowlist.txt``, with the reason
after `` # ``.  The file lives next to this script.

``--packages`` is the same check for the Swift package's words, which the app does not
read from a String Catalog: a literal is handled when its line says ``english`` (the
package switches language in code), when the literal is already a catalog key, or when
it is allowlisted.  That mode only prints; it never fails the build.

Exit status: 0 when every literal is covered or allowlisted, 1 otherwise.
"""

from __future__ import annotations

import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
IOS = os.path.dirname(HERE)
TARGETS = [
    ("Teleply", os.path.join(IOS, "Teleply", "Resources", "Localizable.xcstrings")),
    ("Shared/Controls", os.path.join(IOS, "Shared", "Controls", "Controls.xcstrings")),
    ("TeleplyIslandWidget", os.path.join(IOS, "TeleplyIslandWidget", "Localizable.xcstrings")),
    # The page in the share sheet carries the app's catalog.
    ("TeleplyShare", os.path.join(IOS, "Teleply", "Resources", "Localizable.xcstrings")),
]
PACKAGE_ROOTS = [
    os.path.join(IOS, "TeleplyCore", "Sources", name)
    for name in ("TeleplyModel", "TeleplyState", "TeleplyIsland")
]
ALLOWLIST = os.path.join(HERE, "strings-allowlist.txt")
HAN = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]")
# SwiftUI's String Catalog key for one interpolation: an Int is %lld, a String %@.
INTERPOLATION = r"%(?:@|lld|lf|ld|d|f|u|lu|llu)"


def read_multiline(src: str, start: int, hashes: str) -> tuple[int, str]:
    """``src[start:]`` begins with three quotes; return (end, body)."""
    i = start + 3 + len(hashes)
    n = len(src)
    while i < n:
        if src.startswith('"""' + hashes, i):
            return i + 3 + len(hashes), src[start + 3 + len(hashes):i]
        i += 1
    return n, src[start + 3 + len(hashes):]


def skip_interpolation(src: str, start: int) -> int:
    """``src[start] == '('``; return the index after the matching ')'."""
    depth = 0
    i = start
    n = len(src)
    while i < n:
        c = src[i]
        if c == '"':
            i, _ = read_single(src, i, "")
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    return n


def read_single(src: str, start: int, hashes: str) -> tuple[int, str]:
    """``src[start] == '"'``; return (end, raw body without the quotes)."""
    i = start + 1
    body_start = i
    n = len(src)
    while i < n:
        if hashes:
            if src.startswith('"' + hashes, i):
                return i + 1 + len(hashes), src[body_start:i]
        elif src[i] == '"':
            return i + 1, src[body_start:i]
        if not hashes and src[i] == "\\":
            if i + 1 < n and src[i + 1] == "(":
                i = skip_interpolation(src, i + 1)
                continue
            i += 2
            continue
        if hashes and src.startswith("\\" + hashes, i):
            i += 1 + len(hashes)
            continue
        i += 1
    return n, src[body_start:]


def literals(path: str):
    """Yield (line, raw literal body) for each Swift string containing a Han character."""
    src = open(path, encoding="utf-8").read()
    i = 0
    line = 1
    n = len(src)
    while i < n:
        c = src[i]
        if c == "\n":
            line += 1
            i += 1
        elif src.startswith("//", i):
            end = src.find("\n", i)
            i = n if end < 0 else end
        elif src.startswith("/*", i):
            depth = 1
            i += 2
            while i < n and depth:
                if src.startswith("/*", i):
                    depth += 1
                    i += 2
                elif src.startswith("*/", i):
                    depth -= 1
                    i += 2
                elif src[i] == "\n":
                    line += 1
                    i += 1
                else:
                    i += 1
        elif c == "#":
            hashes = re.match(r"#+", src[i:]).group(0)
            if src.startswith('"""', i + len(hashes)):
                start_line = line
                i, body = read_multiline(src, i + len(hashes), hashes)
                line = start_line + body.count("\n")
                if HAN.search(body):
                    yield start_line, body
            elif src.startswith('"', i + len(hashes)):
                start_line = line
                i, body = read_single(src, i + len(hashes), hashes)
                if HAN.search(body):
                    yield start_line, body
            else:
                i += len(hashes)
        elif src.startswith('"""', i):
            start_line = line
            i, body = read_multiline(src, i, "")
            line = start_line + body.count("\n")
            if HAN.search(body):
                yield start_line, body
        elif c == '"':
            start_line = line
            i, body = read_single(src, i, "")
            if HAN.search(body):
                yield start_line, body
        else:
            i += 1


def unescape(body: str) -> str:
    """The value a literal stands for, for plain escapes (interpolations stay as written)."""
    out = []
    i = 0
    n = len(body)
    while i < n:
        if body.startswith("\\(", i):
            end = skip_interpolation(body, i + 1)
            out.append(body[i:end])
            i = end
        elif body.startswith("\\", i) and i + 1 < n:
            out.append({
                "n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\", "0": "\0",
            }.get(body[i + 1], body[i:i + 2]))
            i += 2
        else:
            out.append(body[i])
            i += 1
    return "".join(out)


def key_pattern(body: str):
    """A regex matching the String Catalog key a literal with interpolations gets.

    SwiftUI writes a literal percent as ``%%`` in the key, because the key is also a format string.
    """
    parts = []
    text = ""
    i = 0
    n = len(body)
    while i < n:
        if body.startswith("\\(", i):
            end = skip_interpolation(body, i + 1)
            parts.append(re.escape(text.replace("%", "%%")) + INTERPOLATION)
            text = ""
            i = end
        elif body.startswith("\\", i) and i + 1 < n:
            text += unescape(body[i:i + 2])
            i += 2
        else:
            text += body[i]
            i += 1
    parts.append(re.escape(text.replace("%", "%%")))
    return re.compile("^" + "".join(parts) + "$", re.S)


def allowlisted():
    entries = set()
    if not os.path.exists(ALLOWLIST):
        return entries
    for raw in open(ALLOWLIST, encoding="utf-8"):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        literal = line.split(" # ", 1)[0].strip()
        entries.add(literal.replace("\\n", "\n").replace("\\\\", "\\"))
    return entries


def packages() -> int:
    """Print the package's Chinese literals that are not in English; never fail (design §2.5)."""
    allowed = allowlisted()
    keys = set()
    for _, catalog_path in TARGETS:
        if os.path.exists(catalog_path):
            keys.update(json.load(open(catalog_path, encoding="utf-8"))["strings"].keys())
    missing = []
    scanned = covered = allowed_hits = 0
    for root in PACKAGE_ROOTS:
        for dirpath, _, names in os.walk(root):
            for name in sorted(names):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(dirpath, name)
                source = open(path, encoding="utf-8").read().splitlines()
                for line, body in literals(path):
                    scanned += 1
                    actual = unescape(body)
                    if actual in keys:
                        covered += 1
                        continue
                    if "\\(" in body and any(key_pattern(body).match(key) for key in keys):
                        covered += 1
                        continue
                    line_text = source[line - 1] if 0 < line <= len(source) else ""
                    if "english" in line_text:
                        covered += 1
                        continue
                    if actual in allowed:
                        allowed_hits += 1
                        continue
                    missing.append((os.path.relpath(path, IOS), line, actual))
    for path, line, body in missing:
        print(f"{path}:{line}: {body}")
    print(f"check-strings --packages: {scanned} Chinese string literal(s) in "
          f"TeleplyModel, TeleplyState and TeleplyIsland, {len(missing)} without English, "
          f"{covered} already handled, {allowed_hits} allowlisted.")
    return 0


def main() -> int:
    if "--packages" in sys.argv[1:]:
        return packages()
    allowed = allowlisted()
    missing = []
    allowed_hits = 0
    scanned = 0
    # Named tables belong to the controls and shortcut metadata only.
    def translated(relative):
        with open(os.path.join(IOS, relative), encoding="utf-8") as file:
            table = json.load(file)["strings"]
        english = {k: entry.get("localizations", {}).get("en", {}) for k, entry in table.items()}
        # What Siri understands comes as a set of phrases, everything else as one text.
        return {k for k, en in english.items()
                if en.get("stringUnit", {}).get("value") or all(en.get("stringSet", {}).get("values") or [""])}

    controls = translated("Shared/Controls/Controls.xcstrings")
    shortcuts = translated("Teleply/Shortcuts/AppShortcuts.xcstrings")
    for target, catalog_path in TARGETS:
        if not os.path.exists(catalog_path):
            print("missing String Catalog: " + catalog_path, file=sys.stderr)
            return 1
        catalog = json.load(open(catalog_path, encoding="utf-8"))["strings"]
        root = os.path.join(IOS, target)
        for dirpath, _, names in os.walk(root):
            for name in sorted(names):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(dirpath, name)
                source = open(path, encoding="utf-8").read().splitlines()
                for line, body in literals(path):
                    scanned += 1
                    actual = unescape(body)
                    if '", english: "' in source[line - 1]:
                        continue
                    if name in ("SystemKeys.swift", "TeleplyControls.swift", "TeleplyShortcuts.swift"):
                        if actual in controls:
                            continue
                        if name == "TeleplyShortcuts.swift" and actual.replace(r"\(.applicationName)", "${applicationName}") in shortcuts:
                            continue
                        missing.append((os.path.relpath(path, IOS), line, actual))
                        continue
                    if actual in catalog:
                        continue
                    if "\\(" in body and any(key_pattern(body).match(key) for key in catalog):
                        continue
                    if actual in allowed:
                        allowed_hits += 1
                        continue
                    missing.append((os.path.relpath(path, IOS), line, actual))
    for path, line, body in missing:
        print(f"{path}:{line}: {body}")
    if missing:
        print(f"{len(missing)} Chinese string(s) have no English entry; see {os.path.relpath(ALLOWLIST, IOS)} "
              f"for the ones that should stay Chinese.", file=sys.stderr)
        return 1
    print(f"check-strings: {scanned} Chinese string literal(s), all covered "
          f"({allowed_hits} allowlisted).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
