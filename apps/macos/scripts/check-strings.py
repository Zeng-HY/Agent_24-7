"""Check native menu and state labels in both macOS localizations."""
import re
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "TeleplyMac"
tables = []
for language in ("zh-Hans", "en"):
    rows = (app / f"{language}.lproj/Localizable.strings").read_text("utf8").splitlines()
    table = {}
    for row in rows:
        match = re.fullmatch(r'"([\w.-]+)" = "([^"]+)";', row)
        if not match or match[1] in table:
            raise SystemExit(f"{language}: invalid or duplicate entry: {row}")
        table[match[1]] = match[2]
    tables.append(table)
expected = set("open report access login rebind quit online starting offline granted missing bindFailed retry".split())
for source in app.glob("*.swift"):
    text = source.read_text("utf8")
    expected.update(re.findall(r'label\("([a-zA-Z.-]+)"\)', text))
    for literal in re.findall(r'"([^"\n]*)"', text):
        if re.search(r"[\u3400-\u9fff]", literal):
            raise SystemExit(f"{source.name}: move user-facing text to Localizable.strings: {literal}")
for table in tables:
    if table.keys() != expected:
        raise SystemExit(f"Localization mismatch: {table.keys() ^ expected}")
print(f"{len(expected)} labels in both languages")
