"""The voice dictionary: words the microphone should know, kept in voice_terms.txt next to this file.

One word per line. Recognition leans towards these words (the Qwen3-ASR model on this PC takes them as
hotwords, the cloud service gets them as a hint), the 整理 step gets them as the spellings to use, and
every result has them written the same way: "Chat GPT", "chatgpt" and "Chat-GPT" all become "ChatGPT".
A word that keeps coming out wrong can list its usual wrong forms after "=", separated by commas:
    ChatGPT = catGPT, 个CPT
An optional @reading precedes the wrong forms; " # category，note" describes the entry.
Lines starting with # are notes. The file is read again whenever it changes; nothing needs a restart.
"""

from __future__ import annotations

import json
import os
import re
import tempfile
import threading
import time
from pathlib import Path
from app_paths import DATA

TERMS_FILE = DATA / "voice_terms.txt"
MAX_HOTWORDS = 60
MAX_FILE_CHARS = 20000

DEFAULT_TEXT = """\
# 每行一个词：说话时优先认这些词，写法也按这里统一。
# 老被认错的词，在后面写上错成的样子，用 = 和逗号隔开，例如 ChatGPT = catGPT, 个CPT
Claude = cloud
ChatGPT = catGPT, 个CPT, 猫GPT
Codex = codeex
OpenAI
GPT
Gemini
DeepSeek
Typeless
Playwright
Tailscale = talescale
OpenRouter
Obsidian
Safari
iPhone
搜狗
"""

CATEGORIES = ("人名", "公司名", "产品名", "专业术语", "地名", "其他")
_lock = threading.RLock()
_cache: dict = {"key": None, "entries": [], "rules": []}

_ASCII = re.compile(r"[A-Za-z0-9]")
_CJK = re.compile(r"[㐀-鿿豈-﫿]")


def _key() -> tuple:
    try:
        st = TERMS_FILE.stat()
        return (TERMS_FILE, st.st_mtime_ns, st.st_size)
    except OSError:
        return (0, 0)


def _read_source() -> str:
    try:
        return TERMS_FILE.read_bytes().decode("utf-8")
    except FileNotFoundError:
        return DEFAULT_TEXT


def read_text() -> str:
    return _read_source().removeprefix("\ufeff")


def _replace(path, data):
    tmp = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    try:
        with tmp:
            tmp.write(data.encode("utf-8"))
        os.replace(tmp.name, path)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


def ensure_file() -> None:
    with _lock:
        if not TERMS_FILE.exists():
            try:
                _replace(TERMS_FILE, DEFAULT_TEXT)
            except OSError:
                pass


def _save(text):
    if len(text.removeprefix("\ufeff")) > MAX_FILE_CHARS:
        raise ValueError(f"词典太长了（最多 {MAX_FILE_CHARS} 个字符）")
    _replace(TERMS_FILE, text)
    _cache["key"] = None


def save_text(text: str) -> int:
    if not isinstance(text, str) or len(text) > MAX_FILE_CHARS:
        raise ValueError(f"请填写词典原文，最多 {MAX_FILE_CHARS} 个字符")
    with _lock:
        text = text.replace("\r\n", "\n").replace("\r", "\n")
        _save(text + ("\n" if text and len(text) < MAX_FILE_CHARS and not text.endswith("\n") else ""))
        return len(entries())


def _line(line):
    line = line.strip()
    if not line or line.startswith("#"):
        return None
    parts = re.split(r"\s+#(?:\s+|$)", line, maxsplit=1)
    head, _, wrong = parts[0].partition("=")
    word, _, reading = head.partition("@")
    word = " ".join(word.split())
    if not word or len(word) > 60:
        return None
    annotation = parts[1].strip() if len(parts) > 1 else ""
    category, _, note = annotation.partition("，")
    if annotation.startswith("，"):
        category, note = "", annotation[1:]
    elif category.strip() not in CATEGORIES:
        category, note = "", annotation
    forms = [" ".join(w.split()) for w in re.split(r"[,，、]", wrong)]
    return dict(word=word, reading=reading.strip(), wrong=[w for w in forms if w and w.casefold() != word.casefold()],
                category=category.strip(), note=note.strip())


def parse_entries(text):
    parsed, seen = [], set()
    for line in text.removeprefix("\ufeff").splitlines():
        entry = _line(line)
        if entry and entry["word"].casefold() not in seen:
            parsed.append(entry)
            seen.add(entry["word"].casefold())
    return parsed


def _field(value, label, limit, forbidden="", required=False):
    if (not isinstance(value, str) or len(value) > limit or len((value + ".").splitlines()) != 1
            or any(c in value for c in forbidden)):
        raise ValueError(f"{label}格式有误，最多 {limit} 字，不能含换行或格式符号")
    value = value.strip()
    if required and not value:
        raise ValueError(f"请填写{label}")
    return value


def _edit(word, replacement, old):
    with _lock:
        source = _read_source()
        bom = "\ufeff" if source.startswith("\ufeff") else ""
        lines = source.removeprefix(bom).splitlines(keepends=True)
        index = None
        for i, line in enumerate(lines):
            entry = _line(line)
            if entry:
                key = entry["word"].casefold()
                if key == (old or word).casefold() and index is None:
                    index = i
                elif key == word.casefold() and old and old.casefold() != word.casefold():
                    raise ValueError("这个写法已经在词典里")
        if index is None:
            if replacement is None:
                return
            ending = "\r\n" if "\r\n" in source else "\n"
            if lines and not lines[-1].endswith(("\r", "\n")):
                lines.append(ending)
            lines.append(replacement + ending)
        elif replacement is None:
            del lines[index]
        else:
            line = lines[index]
            lines[index] = replacement + line[len(line.rstrip("\r\n")):]
        _save(bom + "".join(lines))


def upsert_entry(word, category="", note="", wrong=None, reading="", old=""):
    word = " ".join(_field(word, "写法", 60, "=#@", True).split())
    old = _field(old, "原写法", 60)
    if category not in ("", *CATEGORIES):
        raise ValueError("请选择词典中的类别")
    note = _field(note, "补充说明", 40)
    if not isinstance(reading, str) or not re.fullmatch(r"[a-zA-Z ]{0,60}", reading):
        raise ValueError("读音只能填字母和空格，最多 60 字")
    wrong = [] if wrong is None else wrong
    if not isinstance(wrong, list) or len(wrong) > 10:
        raise ValueError("常错写法最多填 10 个")
    forms = [_field(w, "常错写法", 30, ",，、", True) for w in wrong]
    if any(re.search(r"(?:^|\s)#(?:\s|$)", w) for w in forms):
        raise ValueError("常错写法不能含类别分隔符")
    line = word
    if reading.strip():
        line += " @" + reading.strip()
    if forms:
        line += " = " + ", ".join(forms)
    if category or note:
        annotation = "，".join(filter(None, (category, note)))
        if not category and (note.startswith("，") or note.partition("，")[0].strip() in CATEGORIES):
            annotation = "，" + note  # explicit empty category when the note itself would be read as a category
        line += " # " + annotation
    _edit(word, line, old)


def remove_entry(word):
    _edit(_field(word, "写法", 60, required=True), None, "")


def _spelling_pattern(word: str) -> str | None:
    """'ChatGPT' also matches 'Chat GPT', 'chat-gpt', 'chatgpt'. Only for words with Latin letters."""
    if not _ASCII.search(word) or _CJK.search(word):
        return None
    chars = [c for c in word if not c.isspace() and c != "-"]
    if not chars:
        return None
    loose = len(chars) >= 5  # long words: a space may fall anywhere ("Tail Scale", "Type less")
    out = []
    for i, c in enumerate(chars):
        if i:
            a = chars[i - 1]
            boundary = (a.islower() and c.isupper()) or (a.isalpha() != c.isalpha())
            out.append(r"[ \-]?" if loose or boundary else "")
        out.append(re.escape(c))
    return r"(?<![A-Za-z0-9])" + "".join(out) + r"(?![A-Za-z0-9])"


def _wrong_pattern(form: str) -> str:
    """A listed wrong form, ignoring case and spaces between Chinese and Latin letters."""
    out = []
    for i, c in enumerate(form):
        if c.isspace():
            out.append(r"\s*")
            continue
        if i and not form[i - 1].isspace() and (bool(_CJK.match(form[i - 1])) != bool(_CJK.match(c))):
            out.append(r"\s?")
        out.append(re.escape(c))
    pattern = "".join(out)
    if _ASCII.match(form[0]):
        pattern = r"(?<![A-Za-z0-9])" + pattern
    if _ASCII.match(form[-1]):
        pattern += r"(?![A-Za-z0-9])"
    return pattern


def _rules(parsed):
    wrong_rules, spell_rules = [], []
    for entry in parsed:
        word = entry["word"]
        for form in entry.get("wrong", []):
            wrong_rules.append((len(form), re.compile(_wrong_pattern(form), re.IGNORECASE), word))
        pattern = _spelling_pattern(word)
        if pattern:
            spell_rules.append((len(word), re.compile(pattern, re.IGNORECASE), word))
    wrong_rules.sort(key=lambda r: -r[0])
    spell_rules.sort(key=lambda r: -r[0])
    return [(p, w) for _, p, w in wrong_rules + spell_rules]


def _refresh():
    key = _key()
    if _cache["key"] != key:
        parsed = parse_entries(read_text())
        _cache.update(key=key, entries=parsed, rules=_rules(parsed))


def structured_entries():
    with _lock:
        _refresh()
        return [dict(e, wrong=list(e["wrong"])) for e in _cache["entries"]]


def entries() -> list[tuple[str, list[str]]]:
    return [(e["word"], e["wrong"]) for e in structured_entries()]


def signature() -> tuple:
    return _key()


def merge_entries(*groups):
    seen, result = set(), []
    for group in groups:
        for entry in group:
            key = entry["word"].casefold()
            if key not in seen:
                seen.add(key)
                result.append(entry)
    return result


def words(extra=()) -> list[str]:
    incoming = parse_entries("\n".join(extra or ()))
    return [e["word"] for e in merge_entries(incoming, structured_entries())]


def ranked_words(dictionary, context):
    scope = (context.get("title", "") + "\n" + context.get("folder", "")).casefold()
    recent = {}
    for pair in dictionary.get("learned", []):
        key = pair["typed"].casefold()
        recent[key] = max(recent.get(key, 0), pair.get("last", 0))
    defaults = {e["word"].casefold() for e in parse_entries(DEFAULT_TEXT)}
    def priority(entry):
        key = entry["word"].casefold()
        return key in defaults, key not in scope, key not in recent, -recent.get(key, 0)
    result, used = [], 0
    for entry in sorted(dictionary["entries"], key=priority):
        word = entry["word"]
        used += len(word) + bool(result)
        if used > 400 or len(result) == MAX_HOTWORDS:
            break
        result.append(word)
    return result


def hotwords(extra=()) -> str:
    state = dictionary_state()
    incoming = parse_entries("\n".join(extra or ()))
    state["entries"] = merge_entries(incoming, state["entries"])
    return ",".join(w.replace(",", " ") for w in ranked_words(state, {}))


_RUN_GAP = re.compile(r"[\s,，、;；.。:：·/|\-]*")


def copied_run(text: str, heard: str = "", order=None) -> list[str]:
    """Dictionary words that a text has one right after another in the dictionary's own order, most of which the fast
    recogniser did not hear (heard: its text for the same stretch); [] when there are none.
    Qwen3-ASR gets the dictionary as hotwords, and when the start of a stretch is unclear it sometimes writes out the
    list instead of what was said: on 10-12 "Codex 提问的提示条" came out as "Claude ChatGPT Codex 提问的提示条" (the
    first three words of the list), and a laugh as the whole dictionary. Replayed with small changes to the same audio,
    that stretch came out right 58 times in 150 with the dictionary and 120 times without it."""
    order = words() if order is None else order
    if len(order) < 2 or not text:
        return []
    index = {w.casefold(): i for i, w in enumerate(order)}
    spans = []  # (start, end, place in the list), longest words first so 'ChatGPT' is not also taken for 'GPT'
    for word in sorted(order, key=len, reverse=True):
        pattern = re.escape(word)
        if _ASCII.match(word[0]):
            pattern = r"(?<![A-Za-z0-9])" + pattern
        if _ASCII.match(word[-1]):
            pattern += r"(?![A-Za-z0-9])"
        for m in re.finditer(pattern, text, re.IGNORECASE):
            if not any(a < m.end() and m.start() < b for a, b, _ in spans):
                spans.append((m.start(), m.end(), index[word.casefold()]))
    spans.sort()
    best, run = [], []
    for span in spans:
        if run and span[2] == run[-1][2] + 1 and _RUN_GAP.fullmatch(text[run[-1][1]:span[0]]):
            run.append(span)
        else:
            run = [span]
        if len(run) > len(best):
            best = list(run)
    if len(best) < 2:
        return []
    found = [order[i] for _, _, i in best]
    heard = (heard or "").casefold()
    unheard = [w for w in found if w.casefold() not in heard]
    return found if 2 * len(unheard) > len(found) else []


def normalize(text: str, dictionary=None, fixes=None) -> str:
    """Write every dictionary word the way the dictionary spells it."""
    if not text:
        return text
    if dictionary is None:
        with _lock:
            _refresh()
            rules = _cache["rules"]
    else:
        rules = _rules(dictionary)
    for pattern, word in rules:
        def replace(match):
            if fixes is not None and match[0] != word:
                fixes.append({"from": match[0], "to": word})
            return word
        text = pattern.sub(replace, text)
    return text


def _learned_path():
    return TERMS_FILE.with_name("voice_terms_learned.json")


def _history():
    """The learned pairs. A missing or damaged file (a cut-off write, a hand edit) counts as empty, so the
    dictionary page and the voice routes keep working; the next learned pair writes a fresh file."""
    try:
        data = json.loads(_learned_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {"pairs": [], "dismissed": []}
    if not isinstance(data, dict):
        return {"pairs": [], "dismissed": []}
    pairs = [p for p in data.get("pairs") or [] if isinstance(p, dict) and isinstance(p.get("heard"), str)
             and isinstance(p.get("typed"), str) and type(p.get("count")) is int]
    dismissed = [d for d in data.get("dismissed") or [] if isinstance(d, str)]
    return {"pairs": pairs[:200], "dismissed": dismissed[-500:]}


def _suggest(history, entries):
    excluded = set(history["dismissed"]) | {e["word"].casefold() for e in entries}
    counts = {}
    for pair in history["pairs"]:
        word = pair["typed"]
        if word.casefold() not in excluded:
            counts[word] = counts.get(word, 0) + pair["count"]
    return [{"word": word, "count": n} for word, n in counts.items() if n >= 2]


def dictionary_state():
    with _lock:
        text = read_text()
        parsed = parse_entries(text)
        history = _history()
        return dict(version=2, text=text, count=len(parsed), categories=list(CATEGORIES),
                    entries=parsed, learned=history["pairs"], suggest=_suggest(history, parsed))


def learn(heard, typed, dismiss=False):
    heard = _field(heard, "听到的片段", 12, required=True)
    typed = _field(typed, "改成的片段", 12, required=True)
    if not isinstance(dismiss, bool):
        raise ValueError("忽略标记必须为布尔值")
    with _lock:
        history = _history()
        pairs = history["pairs"]
        if dismiss:
            if typed.casefold() not in history["dismissed"]:
                history["dismissed"].append(typed.casefold())
        elif heard != typed:
            count = 1
            for i, pair in enumerate(pairs):
                if (heard, typed) == (pair["heard"], pair["typed"]):
                    count += pairs.pop(i)["count"]
                    break
            pairs.insert(0, dict(heard=heard, typed=typed, count=count, last=int(time.time())))
            del pairs[200:]
        _replace(_learned_path(), json.dumps(history, ensure_ascii=False))
        return {"ok": True, "suggest": any(e["word"] == typed for e in _suggest(history, structured_entries()))}
