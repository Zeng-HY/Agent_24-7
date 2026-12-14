"""Translate pending prompts between the shared HTTP contract and native adapters."""
import hashlib
import json


class AnswerError(Exception):
    def __init__(self, reason_code: str, message: str):
        super().__init__(message)
        self.reason_code = reason_code


def _rows(value):
    return [row for row in value if isinstance(row, dict)] if isinstance(value, list) else []


def _clip(value, limit):
    value = str(value or "")
    return value if len(value) <= limit else value[:limit - 1] + "…"


def _original_labels(questions):
    return {str(q["id"]): [o.get("label") or o.get("name") or "" for o in _rows(q.get("options"))]
            for q in questions}


def _question(q, deepseek=False, claude=False):
    options = []
    for i, opt in enumerate(_rows(q.get("options")), 1):
        label = opt.get("label") or opt.get("name") or ""
        if claude:
            label = str(label).removeprefix("✓ ")
        options.append(dict(key=str(i), label=_clip(label, 200),
                            description=_clip(opt.get("description"), 1000), danger=False,
                            remembers=opt.get("name") == "Always allow" if claude else label == "本对话里这条都允许",
                            selected=bool(claude and opt.get("pressed"))))
    return dict(id=str(q["id"]), header=q.get("header") or "", text=q.get("question") or "",
                options=options, multi=bool(q.get("multiSelect" if deepseek else "isMultiple")),
                allow_free_text=deepseek or bool(q.get("isOther")), secret=bool(q.get("isSecret")))


def _card(kind, title, questions, body="", detail="", cwd="", nav=None, progress="", other=False, answerable=True):
    where = "here" if any(q["allow_free_text"] for q in questions) else "vendor_app" if other else "none"
    return dict(kind=kind, title=_clip(title, 120), body=_clip(body, 2000), detail=_clip(detail, 4000),
                cwd=cwd, questions=questions, nav=nav or [], progress=progress, free_text_where=where,
                answerable=answerable)


def _generic_cards(state):
    titles = {"command": "运行命令", "file": "修改文件", "tool": "使用工具"}
    for row in _rows(state.get("questions")):
        if not row.get("id") or row.get("answers") or row.get("status") not in (None, "", "pending"):
            continue
        qs = _rows(row.get("questions"))
        if any("id" not in q for q in qs):
            continue
        first = qs[0] if qs else {}
        approval = row.get("kind") == "approval"
        title = first.get("header") or (row.get("title") or titles.get(str(row.get("approval_type")), "等你批准")
                                        if approval else "有问题要问你")
        body = row.get("question") or (first.get("question") if len(qs) == 1 else "") or row.get("reason")
        files = row.get("files")
        detail = row.get("detail") or row.get("command") or (
            "\n".join(str(f.get("path", "") if isinstance(f, dict) else f) for f in files)
            if isinstance(files, list) else "")
        ready = bool(qs) and row.get("answerable") is not False and row.get("request_id") not in (
            "desktop-question", "desktop-approval")
        card = _card("approval" if approval else "question", title, [_question(q) for q in qs] if ready else [],
                     body, detail, row.get("cwd") or "", answerable=ready)
        yield row["id"], card, dict(question_id=row["id"], labels=_original_labels(qs),
                                    answer_revision=row.get("answer_revision") or "")


def _deepseek_cards(state):
    events = {}
    for row in _rows(state.get("interactions")):
        req = row.get("request")
        if not isinstance(req, dict) or not row.get("eventId"):
            continue
        if row.get("event") == "user-questions/request":
            wait = req.get("wait")
            if isinstance(wait, dict) and isinstance(wait.get("callId"), str):
                events[wait["callId"]] = row["eventId"]
        if row.get("event") != "approval/request":
            continue
        reason = req.get("reason")
        detail = reason if isinstance(reason, str) and reason else req.get("displayReason")
        if not detail and isinstance(reason, (dict, list)):
            detail = json.dumps(reason, ensure_ascii=False)
        title = "请求批准" + ("：" + str(req["toolName"]) if req.get("toolName") else "")
        question = _question(dict(id="decision", question="允许这一步吗？", options=[{"label":"允许一次"}, {"label":"拒绝"}]))
        yield row["eventId"], _card("approval", title, [question], detail=detail), dict(
            event_id=row["eventId"], labels={"decision": ["允许一次", "拒绝"]})
    for row in _rows(state.get("questions")):
        call = row.get("callId")
        qs = _rows(row.get("questions"))
        if not isinstance(call, str) or not call or not qs or any("id" not in q for q in qs):
            continue
        single = qs[0] if len(qs) == 1 else {}
        card = _card("question", "有问题要问你", [_question(q, deepseek=True) for q in qs],
                     single.get("question"), single.get("detail"))
        yield call, card, dict(call_id=call, event_id=events.get(call, ""), labels=_original_labels(qs))


def _claude_cards(state):
    p = state.get("prompt")
    p = p if isinstance(p, dict) else {}
    choices, nav = _rows(p.get("choices")), _rows(p.get("nav"))
    sdk = bool(p.get("tool_name"))
    source = "prompt"
    if not sdk and not choices and not nav:
        choices = _rows(state.get("actions"))
        if not choices:
            return
        p, source = {}, "actions"
    settings = state.get("settings")
    if sdk:
        kind = "question" if p["tool_name"] == "AskUserQuestion" else "approval"
    elif isinstance(settings, dict) and settings.get("mode") == "plan":
        kind = "plan_choice"
    else:
        kind = "question" if nav or p.get("other") or p.get("progress") else "approval"
    prompt = str(p.get("title") or "")
    title, _, detail = prompt.partition("\n")
    fallback = "有问题要问你" if kind == "question" else "Claude 等你选" if source == "actions" else "Claude 等你批准"
    title = title.strip() or fallback
    body = ""
    if not sdk and kind != "approval":
        title = "计划与执行选项" if kind == "plan_choice" else "有问题要问你"
        body, detail = prompt, ""
    question = _question(dict(id="choice", options=choices), claude=True)
    navigation = [dict(key="nav:" + str(n["name"]), label=_clip(n.get("label"), 200)) for n in nav if n.get("name")]
    card = _card(kind, title, [question], body, detail, nav=navigation, progress=p.get("progress") or "",
                 other=p.get("other"))
    native = dict(token=p.get("token"), sdk=True) if sdk else dict(
        tokens={str(i): opt.get("token") for i, opt in enumerate(choices, 1)},
        nav_tokens={"nav:" + str(n["name"]): n.get("token") for n in nav if n.get("name")})
    native["labels"] = _original_labels([dict(id="choice", options=choices)])
    yield source, card, native


def _pairs(app, conv_id, state):
    if not isinstance(state, dict):
        return
    convert = {"claude": _claude_cards, "deepseek": _deepseek_cards}.get(app, _generic_cards)
    for source, card, native in convert(state):
        card["app"] = app
        key = json.dumps([app, conv_id, source, card, native.get("answer_revision", "")],
                         ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        card["id"] = "p_" + hashlib.sha256(key.encode("utf-8")).hexdigest()[:16]
        yield card, native


def cards_for(app: str, conv_id: str, state: dict) -> list[dict]:
    return [card for card, native in _pairs(app, conv_id, state)]


def find(app, conv_id, state, pending_id):
    return next((pair for pair in _pairs(app, conv_id, state) if pair[0]["id"] == pending_id), None)


def normalize_answers(card: dict, body: dict) -> dict:
    qs = card["questions"]
    bad = AnswerError("bad_option", "这个选项不存在，请看最新的卡片")
    missing = AnswerError("answer_missing", "还有问题没回答")
    if "answers" in body:
        given = body["answers"]
    else:
        if len(qs) != 1:
            raise AnswerError("answers_needed", "这张卡片有几个问题，要一起回答")
        key = body.get("option_key")
        if isinstance(key, str) and key.startswith("nav:"):
            if key not in [n["key"] for n in card["nav"]]:
                raise bad
            return {"__nav__": key}
        given = {qs[0]["id"]: dict(keys=[key] if "option_key" in body else body.get("option_keys", []),
                                    text=body.get("text", ""))}
    if not isinstance(given, dict) or set(given) != {q["id"] for q in qs}:
        raise missing
    out = {}
    for q in qs:
        value = given[q["id"]]
        if not isinstance(value, dict):
            raise missing
        keys, text = value.get("keys", []), value.get("text", "")
        valid = [o["key"] for o in q["options"]]
        if not isinstance(keys, list) or any(k not in valid for k in keys) or len(keys) != len(set(keys)):
            raise bad
        if len(keys) > 1 and not q["multi"]:
            raise AnswerError("one_option", "这题只能选一个")
        if not isinstance(text, str):
            raise missing
        if text.strip() and not q["allow_free_text"]:
            raise AnswerError("no_free_text", "这题不能自己填，只能选")
        if not keys and not text.strip():
            raise missing
        out[q["id"]] = dict(keys=keys, text=text if text.strip() else "")
    return out


def _labels(native, q, answer):
    return [native["labels"][q["id"]][int(key) - 1] for key in answer["keys"]]


def _generic_answer(conv_id, card, native, answers, request_id):
    result = dict(id=conv_id, request_id=request_id, question_id=native["question_id"], answers={})
    for q in card["questions"]:
        a = answers[q["id"]]
        result["answers"][q["id"]] = _labels(native, q, a) + ([a["text"]] if a["text"] else [])
    if native["answer_revision"]:
        result["answer_revision"] = native["answer_revision"]
    return result


def _deepseek_answer(conv_id, card, native, answers, request_id):
    result = {"id": conv_id}
    if native["event_id"]:
        result["event_id"] = native["event_id"]
    if card["kind"] == "approval":
        result["choice"] = "allowed-once" if answers["decision"]["keys"] == ["1"] else "rejected"
    else:
        result.update(call_id=native["call_id"], answers=[])
        for q in card["questions"]:
            a = answers[q["id"]]
            result["answers"].append(dict(id=q["id"], selected=_labels(native, q, a), custom=a["text"]))
    return result


def _claude_answer(conv_id, card, native, answers, request_id):
    if "__nav__" in answers:
        token = native["nav_tokens"][answers["__nav__"]]
    else:
        key = answers["choice"]["keys"][0]
        token = native.get("token") if native.get("sdk") else native["tokens"][key]
        if token and native.get("sdk"):
            return dict(id=conv_id, token=token, choice_index=int(key)-1)
    if not token:
        raise AnswerError("not_ready", "这一步还没准备好，稍等再点")
    return dict(id=conv_id, token=token)


def native_answer(app, conv_id, card, native, answers, request_id):
    convert = {"claude": _claude_answer, "deepseek": _deepseek_answer}.get(app, _generic_answer)
    return convert(conv_id, card, native, answers, request_id)


def latest_checklist(messages):
    from chat_history import latest_checklist as read_checklist
    return read_checklist(messages)
