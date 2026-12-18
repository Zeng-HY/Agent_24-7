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

from archives import ArchiveError, CodexRefused, CodexServer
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
        p = msg.get("params") or {}
        method = msg["method"]
        if (
            p.get("threadId") != self.tid
            or not self.dispatched
            or self.terminal.is_set()
            or (self.turn and p.get("turnId") and self.turn != p.get("turnId"))
        ):
            self._write(
                {"id": msg["id"], "error": {"code": -32601, "message": "No matching active operation"}}
            )
            return
        qid = "server:" + uuid.uuid4().hex
        card = dict(
            id=qid,
            request_id=qid,
            turn_id=p.get("turnId") or self.turn,
            status="pending",
            answerable=True,
            editable=False,
            answer_revision=qid,
        )
        if method == "item/tool/requestUserInput":
            card.update(kind="native", questions=p.get("questions") or [])
        elif method in ("item/commandExecution/requestApproval", "item/fileChange/requestApproval"):
            is_command = method.startswith("item/command")
            prompt = p.get("reason") or ("允许这次命令吗？" if is_command else "允许修改文件吗？")
            command = str(p.get("command") or "")
            if command:
                prompt += "\n" + command[:8000]
            if p.get("cwd"):
                prompt += "\n工作目录 " + str(p["cwd"])[:600]
            if p.get("grantRoot"):
                prompt += "\n目录 " + str(p["grantRoot"])[:600]
            card.update(
                kind="approval",
                approval_type="command" if is_command else "file",
                command=str(p.get("command") or "")[:8000],
                cwd=p.get("cwd", ""),
                question=prompt,
                reason=p.get("reason") or "",
                files=[],
                questions=[
                    dict(
                        id="decision",
                        header="确认操作",
                        question=prompt,
                        options=[{"label": "允许一次"}, {"label": "拒绝"}],
                        isOther=False,
                    )
                ],
                choices=[{"id": "accept", "label": "允许一次"}, {"id": "decline", "label": "拒绝"}],
            )
        elif method == "item/permissions/requestApproval":
            self._write({"id": msg["id"], "result": {"permissions": {}, "scope": "turn"}})
            return
        else:
            self._write({"id": msg["id"], "error": {"code": -32601, "message": "Unsupported client request"}})
            return
        with self.guard:
            self.pending[qid] = (msg["id"], card)
        self.invalidate()

    def answer(self, body):
        key = body.get("question_id")
        with self.guard:
            if self.terminal.is_set() or key not in self.pending or body.get("answer_revision", key) != key:
                raise CodexRefused("问题已变化，请刷新后再回答。")
            request, card = self.pending[key]
            answers = body.get("answers") or {}
            if not isinstance(answers, dict):
                raise CodexRefused("请刷新问题并重新回答。")
            if card["kind"] == "approval":
                vals = answers.get("decision") or [body.get("decision")]
                allowed = {
                    "允许一次": "accept",
                    "allow": "accept",
                    "accept": "accept",
                    "拒绝": "decline",
                    "deny": "decline",
                    "decline": "decline",
                }
                if (
                    not isinstance(vals, list)
                    or len(vals) != 1
                    or not isinstance(vals[0], str)
                    or vals[0] not in allowed
                ):
                    raise CodexRefused("请选择允许一次或拒绝。")
                result = {"decision": allowed[vals[0]]}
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
            self._write({"id": request, "result": result})
            del self.pending[key]
        self.invalidate()
        return dict(ok=True, accepted=True, request_id=body.get("request_id"), text="已提交回答")

    def begin(self, text):
        res = self.call("thread/resume", {"threadId": self.tid, "excludeTurns": True})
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
                if busy or kind != "idle" or flags or bridge.queues.has_any(tid):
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
                    prior = bridge.legacy._begin(rid, tid, body)
                except codex_control.ControlError as exc:
                    if exc.code == "plan_submitted":
                        reject(str(exc), exc.code)
                    raise
                if prior:
                    return prior
        except CodexRefused as exc:
            reject(str(exc))
        started = False
        session = None
        try:
            if owner:
                started = True
                message = owner.steer(words, body.get("expected_turn"))
            else:
                session = Session(tid, op, settings, lambda: bridge._status_cache.pop(tid, None))
                with self.lock:
                    if tid in self.live:
                        raise CodexRefused("已有后台任务在运行。")
                    self.live[tid] = session
                    self.notes.pop(tid, None)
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
                message = session.begin(words)
                if op in ("turn", "goal", "compact"):
                    with self.lock:
                        self.plans.pop(tid, None)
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
                evidence={"source": "codex_app_server"},
            )
            if parsed:
                result["command"] = parsed[0]
            if op in ("turn", "goal"):
                result["compiled_prompt"] = words
                if session and session.user_message.wait(0.25) and session.history_id:
                    result["evidence"]["message_id"] = session.history_id
                    bridge._link_delivery(tid, rid, result["evidence"])
            bridge.legacy._finish(rid, result)
            bridge._status_cache.pop(tid, None)
            return result
        except (ArchiveError, OSError, ValueError, TypeError, KeyError) as exc:
            uncertain = (started or bool(session and session.dispatched)) and not isinstance(
                exc, CodexRefused
            )
            reason = str(exc)[:230] if isinstance(exc, ArchiveError) else "未能启动或读取 Codex 后台服务。"
            if "no rollout" in reason.lower():
                reason = "找不到本机的 Codex 对话记录，请打开原对话后重试。"
            if "writer" in reason.lower():
                reason = "该会话仍由 Codex 客户端占用。请在原客户端切走，释放后再试。"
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
                        if self.live.get(tid) is session:
                            del self.live[tid]
                    bridge._status_cache.pop(tid, None)
                threading.Thread(
                    target=self._retire, args=(tid, session), daemon=True, name="codex-native-watch"
                ).start()
