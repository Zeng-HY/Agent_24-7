"""One background Codex App Server owner for a native operation.

The desktop app-tools transport cannot express /compact, collaborationMode,
or persistent effort. A local server resumes the SAME idle thread by id and
keeps the writer until the terminal notification, not merely the RPC ack.
No command text is interpreted as a shell command. No permission overrides.
"""

from __future__ import annotations

import json
import threading
import time
import uuid

from archives import WRITER, ArchiveError, CodexRefused, CodexServer
import codex_control
import codex_mobile


def available():
    from new_conversations import codex_cli

    try:
        return bool(codex_cli())
    except OSError:
        return False


def command(text):
    import composer_commands

    parsed = composer_commands.parse(text)
    return parsed if parsed and parsed[0] in ("/compact", "/plan", "/persistent", "/goal") else None


def options(model):
    return next((m for m in codex_control.catalog()["models"] if m["id"] == model), {})


def plan_input(parsed, settings):
    """Return operation, input, settings. No dispatch until all constraints are checked."""
    desired = dict(settings)
    name, text = parsed or ("", "")
    persistent = bool(
        name in ("/goal", "/persistent") and "persistent" in options(desired.get("model")).get("efforts", ())
    )
    if name == "/compact":
        if text:
            raise CodexRefused("Codex 的 /compact 不接受参数，请单独发送。")
        return "compact", "", desired
    if name == "/goal" and text in ("pause", "resume", "clear", "status"):
        return "goal_" + text, "", desired
    if name == "/plan":
        desired["mode"] = "plan"
    if desired.get("mode") == "plan" and desired.get("effort") == "persistent":
        model = options(desired.get("model"))
        levels = [e for e in model.get("efforts", ()) if e != "persistent"]
        if not levels:
            raise CodexRefused("当前模型没有可用于计划模式的推理档位。")
        preferred = model.get("default_effort")
        desired["effort"] = preferred if preferred in levels else levels[0]
    if name == "/persistent" or (name == "/goal" and persistent):
        if not persistent:
            raise CodexRefused("当前模型不支持 Persistent，请选择支持的模型。")
        desired.update(effort="persistent", mode="default")
    elif name == "/goal":
        if not text:
            return "goal_status", "", desired
        desired["mode"] = "default"
        return "goal", text, desired
    if name and not text:
        raise CodexRefused("在命令后输入任务，或在输入框下方先选模式。")
    return "turn", text, desired


class Session(CodexServer):
    def __init__(self, tid, operation, settings, invalidate):
        self.tid, self.operation, self.settings = tid, operation, settings
        self.invalidate = invalidate
        self.io = threading.RLock()
        self.rpc = threading.Lock()
        self.guard = threading.RLock()
        self.pending = {}
        self.started = time.time()
        self.turn = ""
        self.terminal = threading.Event()
        self.released = threading.Event()
        self.error = ""
        self.completed = ""
        self.history_id = ""
        self.user_message = threading.Event()
        self.plan = None
        self.goal_active = False
        self.notice_id = uuid.uuid4().hex
        self.settling = None
        self.stop_requested = False
        self.dispatched = False
        self.closing = False
        super().__init__()

    def _write(self, message):
        with self.io:
            super()._write(message)

    def call(self, method, params, timeout=30):
        with self.rpc:
            return super().call(method, params, timeout)

    def _read(self):
        try:
            for line in self.p.stdout:
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(msg, dict):
                    continue
                if "method" not in msg:
                    self.replies.put(msg)
                elif "id" in msg:
                    self._request(msg)
                else:
                    self._notify(msg["method"], msg.get("params") or {})
        except (OSError, ValueError, TypeError, ArchiveError):
            self.error = "Codex 后台通信中断，请核对这轮结果。"
        finally:
            if not self.terminal.is_set() and self.dispatched and not self.closing:
                self.error = "Codex 后台连接已断开，请核对结果。"
            self.replies.put(None)
            self.terminal.set()
            self.invalidate()

    def _notify(self, method, p):
        if p.get("threadId") != self.tid or self.closing or self.terminal.is_set():
            return
        if method in ("thread/goal/updated", "thread/goal/cleared"):
            with self.guard:
                self.goal_active = (p.get("goal") or {}).get("status") == "active"
            self.invalidate()
            return
        if not self.dispatched:
            return
        turn = p.get("turn") or {}
        if method == "turn/started":
            with self.guard:
                if self.turn and self.turn != turn.get("id") and not self.settling:
                    return
                if self.settling:
                    self.settling.cancel()
                    self.settling = None
                self.completed = ""
                self.plan = None
                self.turn = turn.get("id") or self.turn
            self.invalidate()
        if method == "item/completed" and p.get("turnId") == self.turn:
            item = p.get("item") or {}
            if item.get("type") == "plan" and item.get("id") and item.get("text"):
                self.plan = dict(turn_id=self.turn, id=item["id"], text=item["text"])
        if method == "item/started" and (p.get("item") or {}).get("type") == "userMessage":
            self.history_id = str(p["item"].get("id") or "")
            self.user_message.set()
        if method == "turn/completed":
            if self.turn and turn.get("id") and turn["id"] != self.turn:
                return
            self.completed = turn.get("status") or "unknown"
            if self.completed == "failed":
                self.error = "Codex 执行失败，请查看这轮记录。"
            with self.guard:
                self.pending.clear()
                if (
                    self.goal_active
                    and self.completed == "completed"
                    and not self.stop_requested
                    and self.operation != "compact"
                ):
                    # Codex emits turn/completed before automatically starting a goal continuation.
                    self._wait_for_continuation()
                else:
                    self.terminal.set()
            self.invalidate()

    def _wait_for_continuation(self):
        if self.settling:
            self.settling.cancel()

        def settle():
            with self.guard:
                if self.settling is timer:
                    self.settling = None
                    self.terminal.set()
            self.invalidate()

        timer = threading.Timer(3.0, settle)
        timer.daemon = True
        self.settling = timer
        timer.start()

    def _request(self, msg):
        import hashlib

        if not isinstance(msg, dict) or msg.get("id") is None:
            return
        rpc_id = msg["id"]
        p = msg.get("params") if isinstance(msg.get("params"), dict) else {}
        method = str(msg.get("method") or "")
        turn_id = str(p.get("turnId") or "").strip()
        with self.guard:
            invalid_target = (
                p.get("threadId") != self.tid
                or not self.dispatched
                or self.closing
                or self.terminal.is_set()
                or (self.turn and turn_id and self.turn != turn_id)
            )
            effective_turn = turn_id or self.turn
        if invalid_target:
            self._write(
                {"id": rpc_id, "error": {"code": -32601, "message": "No matching active operation"}}
            )
            return
        qid = "server:" + uuid.uuid4().hex
        card = dict(
            id=qid,
            request_id=qid,
            turn_id=effective_turn,
            status="pending",
            answerable=True,
            editable=False,
            answer_revision=qid,
        )
        approval_id = str(p.get("approvalId") or "").strip()
        if method == "item/tool/requestUserInput":
            card.update(kind="native", questions=p.get("questions") or [])
        elif method in ("item/commandExecution/requestApproval", "item/fileChange/requestApproval"):
            is_command = method == "item/commandExecution/requestApproval"
            raw_cmd = p.get("command")
            if isinstance(raw_cmd, (list, tuple)):
                command = " ".join(str(v) for v in raw_cmd if isinstance(v, (str, int, float))).strip()
            else:
                command = str(raw_cmd or "").strip()
            if is_command and not command and isinstance(p.get("commandActions"), list):
                parts = []
                for act in p["commandActions"]:
                    if not isinstance(act, dict):
                        continue
                    piece = str(act.get("command") or act.get("path") or act.get("type") or "").strip()
                    if piece and piece not in parts:
                        parts.append(piece)
                command = " ; ".join(parts)
            command = command[:8000]

            files = []
            if not is_command:
                def _add_file(val):
                    if isinstance(val, str):
                        text = val.strip()
                        if text and text not in files:
                            files.append(text[:600])

                for key_name in ("path", "filePath", "file_path"):
                    _add_file(p.get(key_name))
                for key_name in ("files", "paths"):
                    items = p.get(key_name)
                    if isinstance(items, list):
                        for entry in items:
                            if isinstance(entry, str):
                                _add_file(entry)
                            elif isinstance(entry, dict):
                                _add_file(entry.get("path") or entry.get("filePath") or entry.get("file_path"))
                changes = p.get("changes")
                if isinstance(changes, dict):
                    for path_key in changes.keys():
                        _add_file(path_key)
                elif isinstance(changes, list):
                    for entry in changes:
                        if isinstance(entry, dict):
                            _add_file(entry.get("path") or entry.get("filePath") or entry.get("file_path"))
                        elif isinstance(entry, str):
                            _add_file(entry)

            grant_root = str(p.get("grantRoot") or "").strip()[:600]
            cwd = str(p.get("cwd") or (grant_root if not is_command else "") or "").strip()[:600]
            reason = str(p.get("reason") or "").strip()[:2000]
            if is_command and isinstance(p.get("networkApprovalContext"), dict):
                net = p["networkApprovalContext"]
                host = str(net.get("host") or "").strip()
                proto = str(net.get("protocol") or "").strip()
                if host:
                    target_net = f"{proto}://{host}" if proto else host
                    net_note = f"联网目标：{target_net}"
                    if target_net not in reason:
                        reason = f"{reason}\n{net_note}".strip() if reason else net_note
            if not is_command and grant_root and grant_root not in reason:
                root_note = f"授权写入目录：{grant_root}"
                reason = f"{reason}\n{root_note}".strip() if reason else root_note

            raw_avail = p.get("availableDecisions")
            if raw_avail is None:
                choices = [{"id": "accept", "label": "允许一次"}, {"id": "decline", "label": "拒绝"}]
            elif isinstance(raw_avail, list):
                str_avail = [d for d in raw_avail if isinstance(d, str)]
                choices = []
                if "accept" in str_avail:
                    choices.append({"id": "accept", "label": "允许一次"})
                if "decline" in str_avail:
                    choices.append({"id": "decline", "label": "拒绝"})
                elif "cancel" in str_avail:
                    choices.append({"id": "cancel", "label": "取消本轮"})
            else:
                choices = []

            answerable = bool(choices)
            header = "Codex 想运行命令" if is_command else "Codex 想改文件"
            if is_command:
                summary = "\n\n".join(v for v in (reason, command) if v) or "允许这次命令吗？"
            else:
                summary = "\n\n".join(v for v in (reason, "\n".join(files)) if v) or "允许修改文件吗？"
            if answerable:
                prompt = summary
                questions = [
                    dict(
                        id="decision",
                        header=header,
                        question=prompt,
                        options=[{"label": c["label"]} for c in choices],
                        isOther=False,
                    )
                ]
            else:
                prompt = "这种审批选项暂不支持在遥应里直接处理，请在电脑上的 Codex 里确认。\n\n" + summary
                questions = []

            rev_payload = {
                "id": qid,
                "turn_id": effective_turn,
                "method": method,
                "item_id": str(p.get("itemId") or ""),
                "approval_id": approval_id,
                "command": command,
                "files": files,
                "cwd": cwd,
                "grant_root": grant_root,
                "reason": reason,
                "choices": choices,
            }
            revision = hashlib.sha256(
                json.dumps(rev_payload, sort_keys=True, ensure_ascii=False).encode("utf-8")
            ).hexdigest()[:16]
            card.update(
                kind="approval",
                approval_type="command" if is_command else "file",
                command=command,
                cwd=cwd,
                question=prompt,
                reason=reason,
                files=files,
                answerable=answerable,
                questions=questions,
                choices=choices,
                answer_revision=revision,
            )
            if grant_root:
                card["grant_root"] = grant_root
            if p.get("itemId"):
                card["item_id"] = str(p["itemId"])
            if approval_id:
                card["approval_id"] = approval_id
        elif method == "item/permissions/requestApproval":
            self._write({"id": rpc_id, "result": {"permissions": {}, "scope": "turn"}})
            return
        else:
            self._write({"id": rpc_id, "error": {"code": -32601, "message": "Unsupported client request"}})
            return
        with self.guard:
            if self.closing or self.terminal.is_set() or (self.turn and turn_id and self.turn != turn_id):
                self._write(
                    {"id": rpc_id, "error": {"code": -32601, "message": "No matching active operation"}}
                )
                return
            for existing_rpc, existing_card in self.pending.values():
                if existing_rpc == rpc_id:
                    return
                if (
                    approval_id
                    and existing_card.get("kind") == "approval"
                    and existing_card.get("approval_id") == approval_id
                    and existing_card.get("turn_id") == effective_turn
                ):
                    return
            self.pending[qid] = (rpc_id, card)
        self.invalidate()

    def answer(self, body):
        import hashlib

        if not isinstance(body, dict):
            raise CodexRefused("请刷新问题并重新回答。")
        body_tid = str(body.get("id") or "").strip()
        if body_tid and body_tid != self.tid:
            raise CodexRefused("对话编号不匹配，请刷新后再回答。")
        key = body.get("question_id")
        rid = str(body.get("request_id") or "").strip()
        fingerprint = hashlib.sha256(
            json.dumps(
                {
                    "question_id": key,
                    "answers": body.get("answers"),
                    "decision": body.get("decision"),
                    "answer_revision": body.get("answer_revision"),
                    "turn_id": body.get("turn_id"),
                    "expected_turn": body.get("expected_turn"),
                },
                sort_keys=True,
                ensure_ascii=False,
            ).encode("utf-8")
        ).hexdigest()
        with self.guard:
            answered = getattr(self, "_answered", None)
            if rid and isinstance(answered, dict) and rid in answered:
                prev_tid, prev_fp, prev_res = answered[rid]
                if prev_tid != self.tid or prev_fp != fingerprint:
                    raise CodexRefused("请求编号已用于其他内容。")
                return dict(prev_res)
            if self.closing or self.terminal.is_set() or key not in self.pending:
                raise CodexRefused("问题已变化，请刷新后再回答。")
            request, card = self.pending[key]
            card_turn = str(card.get("turn_id") or "")
            if self.turn and card_turn and card_turn != self.turn:
                raise CodexRefused("当前轮次已变化，请刷新后再回答。")
            expected_turn = str(body.get("turn_id") or body.get("expected_turn") or "").strip()
            if expected_turn and (
                (self.turn and expected_turn != self.turn) or (card_turn and expected_turn != card_turn)
            ):
                raise CodexRefused("当前轮次已变化，请刷新后再回答。")
            expected_rev = card.get("answer_revision") or key
            if "answer_revision" in body and body.get("answer_revision") != expected_rev:
                raise CodexRefused("问题已变化，请刷新后再回答。")
            raw_answers = body.get("answers")
            if raw_answers is not None and not isinstance(raw_answers, dict):
                raise CodexRefused("请刷新问题并重新回答。")
            answers = raw_answers or {}
            if card["kind"] == "approval":
                if card.get("answerable") is False:
                    raise CodexRefused("这项审批选项暂不支持在遥应里处理，请在电脑上的 Codex 里确认。")
                raw_choice = None
                if answers:
                    if set(answers.keys()) != {"decision"}:
                        raise CodexRefused("请选择当前卡片提供的审批选项。")
                    vals = answers.get("decision")
                    if isinstance(vals, list) and len(vals) == 1 and isinstance(vals[0], str):
                        raw_choice = vals[0].strip()
                elif isinstance(body.get("decision"), str):
                    raw_choice = body["decision"].strip()
                offered = {
                    c.get("id") for c in (card.get("choices") or []) if isinstance(c, dict) and c.get("id")
                }
                allowed = {}
                if "accept" in offered:
                    allowed.update({"允许一次": "accept", "allow": "accept", "accept": "accept"})
                if "decline" in offered:
                    allowed.update({"拒绝": "decline", "deny": "decline", "decline": "decline"})
                if "cancel" in offered:
                    allowed.update({"取消本轮": "cancel", "cancel": "cancel"})
                if raw_choice not in allowed:
                    raise CodexRefused("请选择当前卡片提供的审批选项。")
                chosen = allowed[raw_choice]
                result = {"decision": chosen}
                reply_text = {
                    "accept": "已允许本次操作",
                    "decline": "已拒绝本次操作",
                    "cancel": "已取消本轮操作",
                }[chosen]
                evidence = {"source": "codex_app_server_approval"}
            else:
                if not card["questions"] or set(answers) != {q["id"] for q in card["questions"]}:
                    raise CodexRefused("请回答所有问题。")
                if any(
                    not isinstance(v, list)
                    or not v
                    or any(not isinstance(s, str) or not s.strip() or len(s) > 8000 for s in v)
                    for v in answers.values()
                ):
                    raise CodexRefused("请检查输入的答案。")
                result = {"answers": {k: {"answers": v} for k, v in answers.items()}}
                reply_text = "已提交回答"
                evidence = {"source": "codex_app_server_answer"}
            try:
                self._write({"id": request, "result": result})
            except (ArchiveError, OSError):
                self.pending.pop(key, None)
                self.invalidate()
                raise ArchiveError("Codex 后台连接已断开，审批结果未确认，请刷新核对。", 409) from None
            del self.pending[key]
            response = dict(
                ok=True,
                accepted=True,
                delivery_state="accepted",
                request_id=body.get("request_id"),
                text=reply_text,
                evidence=evidence,
            )
            if rid:
                if answered is None:
                    answered = {}
                    self._answered = answered
                answered[rid] = (self.tid, fingerprint, dict(response))
                if len(answered) > 128:
                    answered.pop(next(iter(answered)))
        self.invalidate()
        return response

    def fork_plan(self, context, turn_id):
        """Pin the fork to the exact approved turn, without auto-continuing a previous goal."""
        import os

        if context.get("turn_id") != turn_id or not context.get("cwd"):
            raise CodexRefused("无法核对原计划的工作目录，未创建分叉。")
        result = self.call("thread/fork", {
            "threadId": self.tid, "lastTurnId": turn_id, "excludeTurns": True, "deferGoalContinuation": True,
        })
        child = result.get("thread") or {}
        if (not child.get("id") or child["id"] == self.tid or child.get("forkedFromId") != self.tid
                or (child.get("status") or {}).get("type") != "idle"
                or os.path.normcase(child.get("cwd") or "") != os.path.normcase(context["cwd"])):
            raise CodexRefused("无法核对分叉来源或工作目录，未启动任务。")
        # Never silently widen access when the parent used per-thread overrides.
        policy = context.get("sandbox") or {}
        target = result.get("sandbox") or {}
        def key(name):
            return str(name or "").replace("-", "").replace("_", "").lower()
        if (not policy.get("type") or key(policy["type"]) != key(target.get("type"))
                or key(context.get("policy")) != key(result.get("approvalPolicy"))
                or key(context.get("reviewer")) != key(result.get("approvalsReviewer"))
                or (target.get("networkAccess") and not policy.get("network_access"))
                or set(target.get("writableRoots") or ()) - set(policy.get("writable_roots") or ())):
            raise CodexRefused("分叉权限与原对话不一致，未启动任务。请在 Codex 核对。")
        self.tid = child["id"]
        return result

    def begin(self, text, *, fork=None):
        res = fork or self.call("thread/resume", {"threadId": self.tid, "excludeTurns": True})
        thread = res.get("thread") or {}
        if thread.get("id") != self.tid or (thread.get("status") or {}).get("type") == "active":
            raise CodexRefused("此对话已在运行或归属已变化，请稍后重试。")
        target = {"threadId": self.tid}
        op = self.operation
        if op.startswith("goal_"):
            action = op[5:]
            goal = self.call("thread/goal/get", target)
            info = (goal or {}).get("goal") or {}
            if action != "status" and not info.get("objective"):
                raise CodexRefused("当前没有可管理的目标。")
            if action == "clear":
                self.call("thread/goal/clear", target)
            if action in ("clear", "status"):
                return (
                    "已清除目标"
                    if action == "clear"
                    else (
                        "当前目标：" + str(info["objective"])[:280]
                        if info.get("objective")
                        else "当前没有目标"
                    )
                )
            if action == "resume":
                with self.guard:
                    self.dispatched = True
                    self._wait_for_continuation()
            self.call(
                "thread/goal/set",
                {**target, "status": "paused" if action == "pause" else "active", "origin": "user"},
            )
            return "已暂停目标" if action == "pause" else "已恢复目标"
        if op == "goal":
            self.call("thread/goal/set", {**target, "status": "active", "objective": text, "origin": "user"})
        self.dispatched = True
        if op == "compact":
            self.call("thread/compact/start", target)
            return "已请求原生压缩，等待完成。"
        params = {**target, "input": [{"type": "text", "text": text, "text_elements": []}]}
        model = self.settings.get("model") or res.get("model")
        effort = self.settings.get("effort")
        if model:
            params["model"] = model
        if effort:
            params["effort"] = effort
        if self.settings.get("service_tier"):
            params["serviceTier"] = self.settings["service_tier"]
        if model:
            params["collaborationMode"] = {
                "mode": self.settings.get("mode") or "default",
                "settings": {"model": model, "reasoning_effort": effort, "developer_instructions": None},
            }
        result = self.call("turn/start", params)
        self.turn = result["turn"]["id"]
        return "已交给 Codex"

    def steer(self, text, expected):
        if not expected or expected != self.turn or self.terminal.is_set() or self.operation == "compact":
            raise CodexRefused("原轮次已变化或正在压缩，请稍后发送。")
        self.call(
            "turn/steer",
            {
                "threadId": self.tid,
                "expectedTurnId": expected,
                "input": [{"type": "text", "text": text, "text_elements": []}],
            },
        )
        return "已补充给当前轮次"

    def interrupt(self, expected):
        if not expected or expected != self.turn:
            raise CodexRefused("轮次已经变化，没有停止其他任务。")
        if not self.terminal.is_set():
            self.stop_requested = True
            if self.goal_active:
                self.call(
                    "thread/goal/set", {"threadId": self.tid, "status": "paused", "origin": "user"}, timeout=6
                )
            if self.turn != expected:
                raise CodexRefused("原轮次已经变化，请核对后再停止。")
            if self.settling and self.completed:
                self.terminal.set()
            elif not self.terminal.is_set():
                self.call("turn/interrupt", {"threadId": self.tid, "turnId": expected}, timeout=6)
        ended = self.terminal.wait(0.15)
        return dict(
            ok=True,
            accepted=True,
            ended=ended,
            turn_id=expected,
            text="本轮已结束" if ended else "已发出中断，等待确认。",
        )

    def close(self):
        self.closing = True
        if self.settling:
            self.settling.cancel()
        super().close()
        self.released.set()


class NativeTurns:
    """At most one owner per thread. Stop does not wait behind an unrelated send."""

    def __init__(self, bridge):
        self.bridge = bridge
        self.live = {}
        self.notes = {}
        self.plans = {}
        self.lock = threading.Lock()

    def current(self, tid):
        with self.lock:
            return self.live.get(tid)

    def confirmable_plan(self, tid, state):
        with self.lock:
            cached = self.plans.get(tid)
        if not state.get("native_plan") and cached and cached["turn_id"] == state.get("turn_id"):
            state = {**state, "native_plan": cached}
        return codex_mobile.plan_card(tid, state)

    @staticmethod
    def notice(session):
        if session.error or (session.operation == "compact" and session.completed):
            ok = session.completed == "completed" and not session.error
            return dict(
                native_notice_id=session.notice_id,
                native_failed=not ok,
                native_notice=session.error or ("上下文压缩完成" if ok else "压缩已结束，未确认成功"),
            )
        return {}

    def notice_for(self, tid):
        with self.lock:
            session = self.live.get(tid)
            if session and session.terminal.is_set():
                return self.notice(session)
            return self.notes.get(tid, {})

    def _retire(self, tid, session):
        if session.dispatched:
            if not session.turn and not session.terminal.wait(15) and not session.turn:
                session.error = "尚未收到 Codex 的启动确认，请核对对话后再操作。"
            else:
                session.terminal.wait()
        try:
            session.close()
        finally:
            with self.lock:
                if self.live.get(tid) is session:
                    del self.live[tid]
                    if session.completed == "completed" and session.plan:
                        self.plans[tid] = session.plan
                        if len(self.plans) > 64:
                            self.plans.pop(next(iter(self.plans)))
                    notice = self.notice(session)
                    if notice:
                        self.notes[tid] = notice
                    if len(self.notes) > 100:
                        self.notes.pop(next(iter(self.notes)))
            self.bridge._status_cache.pop(tid, None)

    def close(self):
        with self.lock:
            owners = list(self.live.values())
        for session in owners:
            if not session.terminal.is_set() and session.turn:
                try:
                    session.interrupt(session.turn)
                except ArchiveError:
                    pass
            if not session.terminal.is_set():
                session.close()

    def state(self, tid):
        session = self.current(tid)
        if not session or session.terminal.is_set():
            return None
        with session.guard:
            pending = [v[1] for v in session.pending.values()]
        questions = pending + self.bridge._build_questions(tid, session.turn, [])
        compact = session.operation == "compact"
        catalog = codex_control.catalog()
        return dict(
            mobile_actions=codex_mobile.actions(tid, catalog),
            available=True,
            route="apptools",
            managed=True,
            settings=dict(session.settings),
            running=True,
            status="waiting" if questions else "running",
            active_turn_id=session.turn,
            turn_started=int(session.started),
            turn_ended=0,
            step="compact" if compact else "",
            compacting=compact,
            compact_started=int(session.started) if compact else 0,
            questions=questions,
            plan=None,
            catalog=catalog,
            recent_turns=[],
            queued=[],
            queue_available=False,
            images=[],
            observed_at=int(time.time() * 1000),
        )

    def _relay_plan(self, body, path, plan, settings, words):
        """After an explicit writer refusal, use the same idle desktop thread, never a fork."""
        from codex_apptools import AppToolsError, latest_turn_state

        bridge = self.bridge
        tid = body["id"]
        turn_id = plan["turn_id"]
        try:
            snap = bridge.client.read_thread(tid, include_turns=False, turn_id=turn_id)
        except AppToolsError as exc:
            # This was a read. Nothing has been handed to either server yet.
            raise AppToolsError(str(exc), 409, code=exc.code, not_submitted=True) from exc
        thread = snap.get("thread") or {}
        if thread.get("id") != tid or thread.get("hostId", "local") != "local":
            raise CodexRefused("Codex 返回的对话已变化，未提交计划。")
        mode = (thread.get("collaborationMode") or thread.get("collaboration_mode")
                or thread.get("latestCollaborationMode") or thread.get("mode"))
        if isinstance(mode, dict):
            mode = mode.get("mode")
        signature = bridge._file_signature(path)
        state = latest_turn_state(path)
        busy, flags, kind = bridge._parse_pipe_status(snap, state)
        if (busy or kind != "idle" or flags or self.current(tid) or bridge.queues.has_any(tid)
                or any(q.get("status") == "pending" for q in bridge._build_questions(tid, turn_id, flags))):
            raise AppToolsError("原对话有任务、待处理问题或排队消息，未提交计划。",
                                409, code="thread_busy", not_submitted=True)
        current = self.confirmable_plan(tid, state)
        if (not current or current["id"] != plan["id"] or current["text"] != plan["text"]
                or not signature or signature != bridge._file_signature(path)):
            raise AppToolsError("计划已变化，请刷新后核对最新计划。",
                                409, code="plan_changed", not_submitted=True)
        context = state.get("plan_context") or {}
        if not mode and context.get("turn_id") == turn_id:
            mode = context.get("mode")
        if ((mode and mode != "default") or settings.get("effort") == "persistent"
                or (body.get("settings") or {}).get("managed")):
            raise AppToolsError("原客户端持有此对话，无法切换执行模式。可在同目录分叉执行。",
                                409, code="plan_needs_branch", not_submitted=True)
        try:
            response = bridge.client.send_message_to_thread(
                tid, words, turn_id=turn_id, model=settings.get("model"), thinking=settings.get("effort")
            )
        except AppToolsError:
            raise
        except (OSError, ArchiveError, ValueError, TypeError, KeyError) as exc:
            raise AppToolsError("Codex 未确认收件，请先核对原对话。", 409, code="native_unconfirmed") from exc
        if (not isinstance(response, dict) or response.get("success") is False
                or response.get("threadId", tid) != tid):
            raise AppToolsError("Codex 回执不完整，请先核对原对话。", 409, code="native_unconfirmed")
        if bridge.hooks is not None:
            try:
                bridge.hooks.note_phone_turn(tid)
            except Exception:
                pass
        return signature

    def submit(self, body, parsed):
        import chats
        from codex_apptools import AppToolsError, latest_turn_state

        bridge = self.bridge
        tid = str(body.get("id", ""))
        rid = str(body.get("request_id", ""))
        owner = self.current(tid)

        def reject(text, code="native_unavailable"):
            raise AppToolsError(text, 409, code=code, not_submitted=True)

        if not tid or not codex_control.recordable(rid):
            reject("对话或请求编号无效。")
        if bridge.receipt(tid, rid)["state"] != "unknown":
            return bridge.legacy._begin(rid, tid, body)
        plan_id = body.get("plan_id")
        branch = body.get("plan_branch") is True
        if "plan_branch" in body and (not branch or not plan_id):
            reject("请先确认要分叉的计划。", "plan_changed")
        if plan_id and (owner or parsed or body.get("attachments") or body.get("references")):
            reject("执行计划不能附带命令、图片或引用，请核对计划。", "plan_changed")
        if body.get("intent") in ("queue", "after_turn") and owner:
            reject("此轮由后台服务执行，暂不能排队。请直接插话或等待完成。")
        if parsed and parsed[0] == "/compact" and (body.get("references") or body.get("attachments")):
            reject("请移除附件和引用后单独发送 /compact，草稿已保留。")
        if not owner and (
            body.get("intent") in ("steer", "queue", "after_turn") or body.get("expected_turn")
        ):
            reject("原轮次已变化或已结束，草稿已保留。", "turn_changed")
        if not owner and not available():
            reject("本机未找到 Codex App Server，无法执行" + (parsed[0] if parsed else "该模式") + "。")
        path = bridge._thread_file(tid)
        if path is None:
            reject("找不到本机对话记录，未提交。")
        try:
            settings = bridge._validate_settings(body.get("settings"), bridge._read_settings(path))
            if settings.get("mode") not in ("plan", "default", None):
                reject("当前模式无效。")
            op, words, settings = plan_input(parsed, settings)
            if op.startswith("goal_") and "persistent" in options(settings.get("model")).get("efforts", ()):
                known, existing = codex_mobile.read_goal(tid)
                if not existing:
                    reject("当前模型使用持续模式，没有单独的目标可管理。")
            if not parsed:
                words = str(body.get("text") or "").strip()
            if plan_id:
                settings["mode"] = "default"
                words = "执行计划"  # Replaced below using the verified plan, never taken from the client.
            if (
                op in ("turn", "goal")
                and settings.get("effort") == "persistent"
                and "persistent" not in options(settings.get("model")).get("efforts", ())
            ):
                reject("所选模型不支持 Persistent。")
            if op in ("turn", "goal") and (
                not words
                and not body.get("attachments")
                and not body.get("references")
                or len(words) > chats.MAX_TEXT
            ):
                reject("请输入有效的任务说明。")
            if op.startswith("goal_") and (body.get("attachments") or body.get("references")):
                reject("管理目标不能附带图片或引用。")
            images = [bridge.legacy.attachment(ident, tid) for ident in body.get("attachments") or []]
            if sum(v["original_size"] for v in images) > 50 << 20:
                reject("图片合计不能超过 50 MB。")
            if not owner:
                before = latest_turn_state(path)
                snap = bridge.client.read_thread(tid, include_turns=False, turn_id=before.get("turn_id"))
                busy, flags, kind = bridge._parse_pipe_status(snap, before)
                if (snap.get("thread") or {}).get("id") != tid:
                    reject("对话编号与 Codex 返回的记录不符，没有启动任务。")
                if (busy or kind != "idle" or flags or bridge.queues.has_any(tid)
                        or (plan_id and any(q.get("status") == "pending" for q in
                                            bridge._build_questions(tid, before.get("turn_id"), flags)))):
                    reject("请等当前轮次及排队消息结束后再操作，草稿已保留。", "thread_busy")
            elif parsed or (body.get("settings") and settings != owner.settings) or owner.terminal.is_set():
                reject("请等本轮完成后再切换模式或执行命令。", "thread_busy")
            if owner and (
                owner.pending or not body.get("expected_turn") or body.get("expected_turn") != owner.turn
            ):
                reject("请确认当前轮次并先处理待回答的问题。", "turn_changed")
            if plan_id:
                plan = self.confirmable_plan(tid, before)
                if not plan or plan["id"] != plan_id:
                    reject("这份计划已更新或已执行，请刷新后核对最新计划。", "plan_changed")
                words = "请按下面这份已确认计划开始实施：\n\n" + plan["text"]
                if len(words) > chats.MAX_TEXT:
                    reject("计划过长，请先精简后再确认执行。")
            if op in ("turn", "goal"):
                words = bridge._build_prompt(tid, words, images, body.get("references") or [])
            with self.lock:
                if self.live.get(tid) is not owner:
                    reject("对话状态已变化，未执行。", "turn_changed")
                try:
                    prior = bridge.legacy._begin(rid, tid, body, plan_prompt=words if plan_id else None)
                except codex_control.ControlError as exc:
                    if exc.code == "plan_submitted":
                        reject(str(exc), exc.code)
                    raise
                if prior:
                    return prior
        except CodexRefused as exc:
            reject(str(exc))
        started = False
        target = tid
        relayed = None
        session = None
        try:
            if owner:
                started = True
                message = owner.steer(words, body.get("expected_turn"))
            else:
                session = Session(tid, op, settings, lambda: bridge._status_cache.pop(target, None))
                # Ownership can change during process startup, so check once more before resume.
                now = latest_turn_state(path)
                if now.get("turn_id") != before.get("turn_id") or (
                    now.get("running") and not now.get("stale")
                ):
                    raise CodexRefused("对话已经开始新一轮，未接管。")
                if plan_id:
                    current = self.confirmable_plan(tid, now)
                    if not current or current["id"] != plan_id:
                        raise CodexRefused("计划已经更新，未执行。")
                if branch:
                    fork = session.fork_plan(now.get("plan_context") or {}, plan["turn_id"])
                    target = session.tid
                    current = self.confirmable_plan(tid, latest_turn_state(path))
                    if not current or current["id"] != plan_id or bridge.queues.has_any(tid):
                        raise CodexRefused("分叉时原计划已变化，未启动任务。")
                with self.lock:
                    if target in self.live or tid in self.live:
                        raise CodexRefused("已有后台任务在运行。")
                    self.live[target] = session
                    self.notes.pop(target, None)
                try:
                    message = session.begin(words, fork=fork) if branch else session.begin(words)
                except CodexRefused as exc:
                    if not (plan_id and not branch and not session.dispatched and any(s in str(exc).lower() for s in WRITER)):
                        raise
                    # Release only our failed background connection. The original client
                    # keeps its writer, its permissions and its own approval channel.
                    session.terminal.set()
                    with self.lock:
                        if self.live.get(tid) is not session:
                            raise CodexRefused("对话状态已变化，未提交计划。") from None
                        del self.live[tid]
                    failed, session = session, None
                    failed.close()
                    bridge._status_cache.pop(tid, None)
                    relayed = self._relay_plan(body, path, plan, settings, words)
                    started = True
                    message = "计划原文已交给当前 Codex 客户端"
                if op in ("turn", "goal", "compact"):
                    with self.lock:
                        self.plans.pop(target, None)
            for v in images:
                v["used"] = True
                bridge.legacy._write_meta(v)
            result = dict(
                ok=True,
                accepted=True,
                delivery_state="accepted",
                request_id=rid,
                draft_id=body.get("draft_id", ""),
                intent="command" if op not in ("goal", "turn") else "start",
                delivered_as="steer" if owner else "send",
                text=message,
                settings=settings,
                evidence={"source": "app_tools_ack" if relayed else "codex_app_server"},
            )
            if plan_id:
                result["plan_id"] = plan_id
            if branch:
                result.update(branch_id=target, text="计划已在分叉对话启动")
            if parsed:
                result["command"] = parsed[0]
            if op in ("turn", "goal"):
                result["compiled_prompt"] = words
                if session and session.user_message.wait(0.25) and session.history_id:
                    result["evidence"]["message_id"] = session.history_id
                    bridge._link_delivery(target, rid, result["evidence"])
            bridge.legacy._finish(rid, result)
            bridge._status_cache.pop(tid, None)
            if relayed:
                bridge._watch_delivery(tid, relayed)
            return result
        except AppToolsError as exc:
            if exc.not_submitted:
                codex_control.reject_delivery(bridge.legacy, rid, exc)
            raise
        except (ArchiveError, OSError, ValueError, TypeError, KeyError) as exc:
            uncertain = (started or bool(session and session.dispatched)) and not isinstance(
                exc, CodexRefused
            )
            reason = str(exc)[:230] if isinstance(exc, ArchiveError) else "未能启动或读取 Codex 后台服务。"
            if "no rollout" in reason.lower():
                reason = "找不到本机的 Codex 对话记录，请打开原对话后重试。"
            if "writer" in reason.lower():
                reason = "原客户端仍持有此对话，暂不能启用该后台模式。请稍后重试。"
            err = AppToolsError(
                reason,
                409,
                code="native_unconfirmed" if uncertain else "native_refused",
                not_submitted=not uncertain,
            )
            if not uncertain:
                codex_control.reject_delivery(bridge.legacy, rid, err)
                if session:
                    session.dispatched = False
            raise err from None
        finally:
            if session:
                if not session.dispatched:
                    # A status query, pause, clear or rejected operation owns no live turn.
                    session.terminal.set()
                    with self.lock:
                        if self.live.get(target) is session:
                            del self.live[target]
                    bridge._status_cache.pop(target, None)
                threading.Thread(
                    target=self._retire, args=(target, session), daemon=True, name="codex-native-watch"
                ).start()
