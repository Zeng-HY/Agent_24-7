"""Resolve the context capacity reported by Claude Code's model catalog."""
from functools import lru_cache
import json
from pathlib import Path
import re

WINDOW_1M = 1_000_000
WINDOW_DEFAULT = 200_000
CATALOG_DIR = Path.home() / ".claude" / "cache" / "model-catalog"
LARGE_MODEL = re.compile(r"^claude-(?:opus-(?:4-[7-9]|5)|sonnet-5|haiku-5-5|fable-5|mythos-5)(?:-|$)")
DATE_SUFFIX = re.compile(r"-[0-9]{8}$")


def _signature(directory):
    files = []
    for pattern in ("*-cc.json", "*-ccd.json"):
        group = []
        for path in directory.glob(pattern):
            try:
                stat = path.stat()
            except OSError:
                continue
            group.append((path, stat.st_mtime_ns, stat.st_size))
        files.extend(sorted(group, key=lambda row: (-row[1], row[0])))
    return tuple(files)


@lru_cache(maxsize=4)
def _catalogs(signature):
    catalogs = []
    for path, _, _ in signature:
        try:
            config = json.loads(path.read_text(encoding="utf-8"))["catalog"]["config"]
            models = config["models"]
        except (OSError, ValueError, KeyError, TypeError):
            continue
        if not isinstance(models, list):
            continue
        capacities = {}
        for row in models:
            if not isinstance(row, dict) or not isinstance(row.get("runtime"), dict):
                continue
            capacity = row["runtime"].get("max_input_tokens")
            if isinstance(row.get("id"), str) and type(capacity) is int and capacity > 0:
                capacities[row["id"]] = capacity
        aliases = config.get("provider_alias_targets")
        catalogs.append((capacities, aliases if isinstance(aliases, dict) else {}))
    return catalogs


def window_for(model_id: str, catalog_dir: Path | None = None) -> tuple[int, str]:
    model_id = model_id.strip()
    if model_id.lower().endswith("[1m]"):
        return WINDOW_1M, "suffix"
    for capacities, aliases in _catalogs(_signature(catalog_dir or CATALOG_DIR)):
        alias = aliases.get(model_id)
        target = alias.get("default") if isinstance(alias, dict) else model_id
        if not isinstance(target, str):
            continue
        if target in capacities:
            return capacities[target], "catalog"
        short = DATE_SUFFIX.sub("", target)
        for name, capacity in capacities.items():
            if short == DATE_SUFFIX.sub("", name):
                return capacity, "catalog"
    if LARGE_MODEL.match(model_id):
        return WINDOW_1M, "table"
    return WINDOW_DEFAULT, "default"


def context_of(model_id: str, used_tokens: int, catalog_dir=None) -> dict:
    window, source = window_for(model_id, catalog_dir)
    used = max(0, min(used_tokens, window))
    return dict(context_window=window, percent=(200 * used + window) // (2 * window), window_source=source)


def apply(out: dict, catalog_dir=None) -> dict:
    model, used = out.get("model"), out.get("used_tokens")
    if (out.get("context_state") == "partial" and isinstance(model, str) and model.strip()
            and type(used) is int and used >= 0):
        out.update(context_of(model, used, catalog_dir), context_state="available")
    return out
