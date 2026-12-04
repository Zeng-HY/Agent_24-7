"""Passive inventory. Output uses known metadata, never arbitrary argument or JSON values."""
import argparse
from contextlib import closing
import json
import os
from pathlib import Path
import platform
import re
import shutil
import sqlite3
import subprocess
import sys


def command(*args):
    try:
        return subprocess.run(args, capture_output=True, timeout=12, check=True,
                              text=True, errors="replace").stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None


def safe_name(name):
    # Dynamic project, session and conversation names can themselves contain text.
    known = r"(?i:cache|config|logs?|daemon|data|sessions?|storage|local storage|leveldb|user data|databases?|preferences|settings|indexeddb|network|cookies|sharedstorage|state|projects|history|conversations?|sockets?|ipc|codex|deepseek|dsh-desktop|claude|antigravity|globalstorage|user|resources|app|bin|out|contents|macos|extensions|dist|node_modules|@deepseek-ai)"
    if re.fullmatch(known + r"(?:\.(?:db|sqlite3?|jsonl?|sock))?", name):
        return name
    if re.fullmatch(r"hub_\d{1,5}\.json|language_server(?:_macos)?(?:_(?:x64|arm64|x86_64))?", name):
        return name
    ext = Path(name).suffix.lower()
    return "[name]" + (ext if ext in {".db", ".sqlite", ".sqlite3", ".json", ".sock", ".log", ".jsonl"} else "")


def walk(root, depth, limit=1500):
    if not root.is_dir() or root.is_symlink():
        return
    stack = [(root, 1)]
    visited = 0
    while stack and visited < limit:
        folder, level = stack.pop()
        try:
            with os.scandir(folder) as entries:
                for item in entries:
                    visited += 1
                    path = Path(item.path)
                    if not item.is_symlink():
                        yield path
                        if level < depth and item.is_dir(follow_symlinks=False):
                            stack.append((path, level + 1))
                    if visited >= limit:
                        return
        except OSError:
            continue


def label(path, root):
    return "/".join(map(safe_name, path.relative_to(root).parts))


def schema(path):
    def identifier(value):
        return value if re.fullmatch(r"[a-zA-Z_][a-zA-Z0-9_]{0,63}", value) else "[field]"
    try:
        with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro&immutable=1",
                                     uri=True)) as db:
            db.execute("PRAGMA trusted_schema=OFF")
            tables = db.execute("SELECT name FROM pragma_table_list WHERE type='table' LIMIT 128")
            return [{"table": identifier(name), "columns": [identifier(r[0]) for r in
                     db.execute("SELECT name FROM pragma_table_info(?) LIMIT 128", (name,))]}
                    for name, in tables if not name.startswith("sqlite_")]
    except sqlite3.Error:
        return "unavailable"


def hub_fields(path):
    try:
        with path.open("rb") as stream:
            data = json.loads(stream.read(65537))
        if isinstance(data, dict):
            return sorted(k if k in {"pid", "port", "httpPort", "httpsPort", "grpcPort",
                                     "csrfToken", "token", "host", "version", "address",
                                     "socketPath", "timestamp"} else "[field]" for k in data)
    except (OSError, ValueError, RecursionError):
        pass
    return "unavailable"


def files(root, agent):
    entries, hubs, databases, sockets = set(), {}, [], set()
    for path in walk(root, 4):
        rel = label(path, root)
        entries.add(rel)
        if agent == "Antigravity" and path.parent == root / "daemon" and re.fullmatch(r"hub_\d+\.json", path.name) and path.is_file():
            hubs[rel] = hub_fields(path)
        if agent == "Antigravity" and path.suffix in {".db", ".sqlite", ".sqlite3"} and path.is_file():
            databases.append({"path": rel, "schema": schema(path)})
        if path.is_socket() or path.suffix == ".sock":
            sockets.add(rel)
    return {"directory_present": root.is_dir(), "layout": sorted(entries), "hubs": hubs,
            "databases": databases, "ipc_candidates": sorted(sockets)}


def processes(agent, bundles, ps, run):
    found = []
    for row in (ps or "").splitlines():
        cols = row.strip().split(None, 1)
        if len(cols) != 2 or not cols[0].isdigit():
            continue
        pid, executable = cols
        bundle = next((b for b in bundles if executable.startswith(str(b) + "/")), None)
        if not bundle and not (agent == "Codex" and Path(executable).name == "codex"):
            continue
        args = run("/bin/ps", "-ww", "-p", pid, "-o", "args=") or ""
        flags = [f for f in ("--type=renderer", "--type=gpu-process", "--type=utility",
                             "dsh-desktop-host", "app-server") if f in args]
        listeners = run("/usr/sbin/lsof", "-nP", "-a", "-p", pid, "-iTCP", "-sTCP:LISTEN", "-Fn")
        ports = sorted({int(s) for s in re.findall(r"^n[^\n]*:(\d+)$", listeners or "", re.M)})
        unix = run("/usr/sbin/lsof", "-nP", "-a", "-p", pid, "-U", "-Fn")
        unix_names = sorted({safe_name(Path(line[1:]).name) for line in (unix or "").splitlines()
                             if line.startswith("n/")})
        found.append({"pid": int(pid), "bundle": bundle.name if bundle else "codex CLI",
                      "features": flags, "tcp_listen_ports": ports, "unix_socket_names": unix_names})
    return found


def collect(home, apps, tmp, run=command):
    support = Path("Library/Application Support")
    locations = {"Antigravity": [Path(".gemini/antigravity")],
                 "DeepSeek": [support / "@deepseek-ai/dsh-desktop"],
                 "Codex": [Path(".codex"), support / "Codex"],
                 "Claude": [Path(".claude"), support / "Claude"]}
    ps = run("/bin/ps", "-ww", "-U", str(os.getuid() if hasattr(os, "getuid") else 0),
             "-o", "pid=,comm=")
    agents = {}
    for agent, roots in locations.items():
        bundles = [apps / (agent + ".app")]
        if agent == "DeepSeek":
            bundles = [p for p in apps.glob("*.app") if
                       re.fullmatch(r"(?:deepseek(?:[ -]harness)?|dsh(?:-desktop)?)\.app", p.name, re.I)]
        bundles = [p for p in bundles if p.is_dir()]
        a = agents[agent] = {"bundles": [str(b) for b in bundles],
                             "files": {"~/" + r.as_posix(): files(home / r, agent) for r in roots},
                             "processes": processes(agent, bundles, ps, run)}
        if agent == "Antigravity":
            a["language_servers"] = [str(p) for b in bundles for p in b.rglob("language_server*")
                                     if re.fullmatch(r"language_server(?:_[a-z0-9]+)*", p.name) and p.is_file()]
        if agent == "Codex":
            a["tmp_ipc_candidates"] = sorted({label(p, tmp) for p in walk(tmp, 3, 5000)
                                              if "codex" in p.relative_to(tmp).as_posix().lower()
                                              and (p.is_socket() or p.suffix == ".sock")})
    return agents


def tools_report():
    result = {}
    developer_dir = command("/usr/bin/xcode-select", "-p")
    for tool, flag in (("xcodebuild", "-version"), ("swift", "--version"), ("python3", "--version"),
                       ("tailscale", "version"), ("codex", None)):
        path = shutil.which(tool)
        if tool in {"swift", "xcodebuild"}:
            path = command("/usr/bin/xcrun", "--find", tool) if developer_dir else None
        if tool == "tailscale" and not path:
            candidate = Path("/Applications/Tailscale.app/Contents/MacOS/Tailscale")
            path = str(candidate) if candidate.is_file() else None
        out = command(path, flag) if path and flag else ""
        version = re.search(r"\b\d+\.\d+(?:\.\d+)?\b", out or "")
        result[tool] = {"path": path.replace(str(Path.home()) + "/", "~/", 1) if path else None,
                        "version": version[0] if version else None}
    return result


def save(report, dest):
    dest.mkdir(parents=True, exist_ok=True)
    rows = ["| 应用 | 安装包 | 可见进程数 | TCP 监听端口 |",
            "| --- | --- | ---: | --- |"]
    for name, agent in report["agents"].items():
        ports = sorted({port for proc in agent["processes"] for port in proc["tcp_listen_ports"]})
        rows.append(f"| {name} | {', '.join(agent['bundles']) or '未发现'} | "
                    f"{len(agent['processes'])} | {', '.join(map(str, ports)) or '未观察到'} |")
    payloads = {"json": json.dumps(report, indent=2, ensure_ascii=False),
                "md": "# macOS 真机探针\n\n" + "\n".join(rows) + "\n\n" + "\n\n".join(
                    f"## {name}\n\n\x60\x60\x60json\n{json.dumps(value, ensure_ascii=False, indent=2)}\n\x60\x60\x60"
                    for name, value in {**report["system"], **report["agents"]}.items())}
    paths = [dest / f"mac-probe-report.{ext}" for ext in payloads]
    if any(os.path.lexists(p) for p in paths):
        raise SystemExit("报告已存在，请指定新的输出目录。")
    for path, content in zip(paths, payloads.values()):
        with path.open("x", encoding="utf-8") as out:
            out.write(content + "\n")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, default=Path.cwd())
    args = parser.parse_args()
    if sys.platform != "darwin" or sys.version_info < (3, 11):
        parser.error("需要 macOS 和 Python 3.11 或更新版本")
    agents = collect(Path.home(), Path("/Applications"), Path("/tmp").resolve())
    ax_output = command(sys.executable, "-B", str(Path(__file__).with_name("claude_ax.py")))
    agents["Claude"]["accessibility"] = (json.loads(ax_output) if ax_output else
                                          {"status": "AX query failed or timed out"})
    architecture = "arm64" if command("/usr/sbin/sysctl", "-n", "hw.optional.arm64") == "1" else platform.machine()
    save({"system": {"macOS": platform.mac_ver()[0], "architecture": architecture,
                     "tools": tools_report()}, "agents": agents}, args.output)
    print(args.output.resolve())


if __name__ == "__main__":
    main()
