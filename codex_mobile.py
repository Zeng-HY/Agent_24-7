"""Project native Codex capabilities, goals and confirmed plans into the existing state protocol."""

from __future__ import annotations

import hashlib
import json
import re
import sqlite3
from contextlib import closing

import chats


def available_commands(models, runtime):
    if not runtime:
        return []
    commands = ["compact", "plan", "goal"]
    if any("persistent" in (m.get("efforts") or ()) for m in models):
        commands.append("persistent")
    return commands


def read_goal(tid):
    """No server startup on poll. Only project the requested thread, using read-only access.

    An unreadable or incompatible cache is unknown, not evidence the goal was cleared.
    Goal changes always go through App Server, never SQLite.
    """
    if not tid:
        return False, None
    try:
        versions = [
            (int(p.stem.split("_")[1]), p)
            for p in chats.CODEX_HOME.glob("goals_*.sqlite")
            if re.fullmatch(r"goals_[0-9]+\.sqlite", p.name)
        ]
        if not versions:
            return False, None
        db = max(versions)[1]
        with closing(sqlite3.connect(db.resolve().as_uri() + "?mode=ro", uri=True, timeout=0.08)) as con:
            row = con.execute(
                "SELECT goal_id,objective,status,updated_at_ms FROM thread_goals WHERE thread_id=?", (tid,)
            ).fetchone()
        if not row:
            return True, None
        ident, words, status, updated = row
        if not ident or not isinstance(words, str) or not words.strip() or not isinstance(status, str):
            return False, None
        canonical = {"usage_limited": "usageLimited", "budget_limited": "budgetLimited"}.get(status, status)
        return True, dict(id=str(ident), objective=words[:20000], status=canonical, updated_at_ms=updated)
    except (OSError, ValueError, sqlite3.Error, OverflowError):
        return False, None


def actions(tid, catalog):
    import codex_session

    enabled = codex_session.available()
    known, goal = read_goal(tid) if enabled else (False, None)
    return dict(
        commands=available_commands(catalog.get("models", ()), enabled),
        managed=enabled,
        goal_known=known,
        goal=goal,
    )


def plan_card(tid, state):
    """Bind a real plan item to its exact thread, turn and contents, not to a phone's placeholder."""
    plan = state.get("native_plan")
    if not plan or state.get("running") is not False or state.get("stale"):
        return None
    turn = state.get("turn_id")
    if (
        not turn
        or turn != plan.get("turn_id")
        or not any(
            t.get("id") == turn and t.get("status") == "completed" for t in state.get("recent_turns", ())
        )
    ):
        return None
    words = plan.get("text")
    if not isinstance(words, str) or not words.strip() or not plan.get("id"):
        return None
    key = json.dumps([tid, turn, plan["id"], words], ensure_ascii=False, separators=(",", ":"))
    return dict(
        id="plan-" + hashlib.sha256(key.encode()).hexdigest(),
        turn_id=turn,
        source_id=plan["id"],
        text=words,
        ready=True,
        created_at=state.get("turn_ended") or 0,
    )
