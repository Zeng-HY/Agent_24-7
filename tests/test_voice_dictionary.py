"""Dictionary wire contract, isolated storage and model decisions on invented utterances."""
import json
import random
import statistics
import time
from concurrent.futures import ThreadPoolExecutor
import pytest

import voice
import voice_sound
import voice_terms as terms


EXAMPLE = "易迈 # 公司名\n焦元 # 人名，同事\n宇岩桥 # 公司名，翻译公司\n柳楠 # 人名\n"
MEETING = "明天跟义卖的教员开会"
FIXES = [{"from": "义卖", "to": "易迈"}, {"from": "教员", "to": "焦元"}]


@pytest.fixture
def path(tmp_path, monkeypatch):
    file = tmp_path / "voice_terms.txt"
    monkeypatch.setattr(terms, "TERMS_FILE", file)
    file.write_bytes(EXAMPLE.encode())
    return file


def test_old_and_extra(path):
    path.write_bytes(b"# fixture\r\nChatGPT = catGPT\r\nC#\r\n")
    extra = [" # ignored", "重庆 @chong qing # 地名", "宇岩桥 = 园桥 # 公司名，翻译公司", "柳楠 # 同事"]
    assert terms.words(extra) == ["重庆", "宇岩桥", "柳楠", "ChatGPT", "C#"]
    assert terms.hotwords(extra) == "重庆,宇岩桥,柳楠,C#,ChatGPT"
    assert terms.entries() == [("ChatGPT", ["catGPT"]), ("C#", [])]
    assert terms.normalize("catGPT / chat-gpt") == "ChatGPT / ChatGPT"
    assert terms.parse_entries("\n".join(extra)) == [
        dict(word="重庆", reading="chong qing", wrong=[], category="地名", note=""),
        dict(word="宇岩桥", reading="", wrong=["园桥"], category="公司名", note="翻译公司"),
        dict(word="柳楠", reading="", wrong=[], category="", note="同事"),
    ]


def test_edit_only_one_line(path):
    before, after = "\ufeff#  原注释\r\n\n", " 另一词  # 说明\n#尾注"
    path.write_bytes((before + "旧词 = 错词\r\n" + after).encode())
    terms.upsert_entry("新词", old="旧词", category="产品名", note="样品", wrong=["别字"], reading="xin ci")
    assert path.read_bytes() == (before + "新词 @xin ci = 别字 # 产品名，样品\r\n" + after).encode()
    terms.remove_entry("新词")
    assert path.read_bytes() == (before + after).encode()
    terms.upsert_entry("新词")
    assert path.read_bytes() == (before + after + "\r\n新词\r\n").encode()


def test_atomic_failure_and_concurrent_edits(path, monkeypatch):
    original = path.read_bytes()
    with monkeypatch.context() as m:
        def fail(*args):
            raise OSError("fixture")
        m.setattr(terms.os, "replace", fail)
        with pytest.raises(OSError):
            terms.upsert_entry("新词")
        assert path.read_bytes() == original
        assert list(path.parent.iterdir()) == [path]
    with ThreadPoolExecutor(4) as pool:
        list(pool.map(lambda i: terms.upsert_entry(f"示例{i}"), range(12)))
        list(pool.map(lambda _: terms.learn("教员", "焦元"), range(12)))
    state = terms.dictionary_state()
    assert state["count"] == 16
    assert state["learned"][0]["count"] == 12


def test_phonetic_candidates():
    entries = terms.parse_entries(EXAMPLE + "重庆 @chong qing # 地名\n长弓\nChatGPT\n")
    text = "🍀义卖与教员，园桥的稿子。牛楠、虫庆、掌工。种庆、易迈和Chat GPT"
    hits = voice_sound.candidates(text, entries)
    assert all(text[h["start"]:h["end"]] == h["heard"] for h in hits)
    found = {(h["heard"], h["word"], h["confidence"]) for h in hits}
    assert {("义卖", "易迈", "同音"), ("教员", "焦元", "同音"), ("园桥", "宇岩桥", "近音"),
            ("牛楠", "柳楠", "常见混读"), ("虫庆", "重庆", "同音"), ("掌工", "长弓", "同音")} <= found
    assert not any(h["heard"] in ("种庆", "易迈") or h["word"] == "ChatGPT" for h in hits)
    assert not voice_sound.candidates("教，员", terms.parse_entries("焦元"))
    assert not voice_sound.candidates("宇岩桥", terms.parse_entries("宇岩桥"))
    assert ("义卖", "易迈", "同音") in found


def test_candidate_budget():
    rng = random.Random(82)
    chars = "云森海星宇舟明金安朗枫泉柏禾石林松川山瑞青岩清秋湖东春河南晴风"
    names = {"焦元", "易迈", "宇岩桥"}
    while len(names) < 300:
        names.add("".join(rng.choices(chars, k=2+len(names)%3)))
    entries = [{"word": w} for w in sorted(names)]
    text = ("明天跟义卖的教员开会确认一下这个项目的计划和安排然后对照本周修改的资料检查流程。" * 13)[:500]
    elapsed = []
    for _ in range(7):
        start = time.perf_counter()
        hits = voice_sound.candidates(text, entries)
        elapsed.append((time.perf_counter()-start)*1000)
    assert len(text) == 500 and any(h["word"] == "焦元" for h in hits)
    median = statistics.median(elapsed)
    print(f"500 字 / 300 词条，中位数 {median:.2f} ms")
    assert median < 40  # 20 ms target, allow twice that on busy CI machines


@pytest.fixture
def model(path, monkeypatch):
    engine = voice.Voice({}, lambda msg: None)
    settings = dict(asr_base="fixture", asr_model="asr", asr_key="", text_base="fixture", text_model="model",
                    text_key="", text_provider="openai", terms=[])
    monkeypatch.setattr(engine, "settings", lambda: dict(settings))
    calls = []
    def respond(text, answer):
        def fake_post(url, key, data, content_type, timeout, what):
            if what == "转写":
                return {"text": text}
            calls.append(json.loads(data))
            if isinstance(answer, Exception):
                raise answer
            return {"choices": [{"message": {"content": json.dumps(answer, ensure_ascii=False)}}]}
        monkeypatch.setattr(voice, "_post", fake_post)
    return engine, respond, calls


@pytest.mark.parametrize("raw,answer,expected,fixes", [
    (MEETING, {"selected": [0, 1], "text": "无关改写"}, "明天跟易迈的焦元开会", FIXES),
    ("学校下周有义卖", {"selected": []}, "学校下周有义卖", []),
    ("学校有义卖，接着去义卖开会。", {"selected": [1]}, "学校有义卖，接着去易迈开会。", FIXES[:1]),
    ("园桥的稿子", {"selected": [0]}, "宇岩桥的稿子", [{"from": "园桥", "to": "宇岩桥"}]),
    (MEETING, voice.VoiceError("模拟断线", 502), MEETING, []),
    (MEETING, {"selected": [200]}, MEETING, []), (MEETING, {"text": "无关"}, MEETING, []),
    ("今天晴", {}, "今天晴", []),
])
def test_correction_only(model, raw, answer, expected, fixes):
    engine, respond, calls = model
    respond(raw, answer)
    result = engine.process(b"audio", "audio/wav", False, {})
    assert (result["text"], result["fixes"]) == (expected, fixes)
    assert len(calls) == (0 if raw == "今天晴" else 1)
    assert result["tidied"] is False


def test_explicit_wrong_and_request_dictionary(model):
    engine, respond, calls = model
    terms.upsert_entry("宇岩桥", wrong=["园桥"])
    respond("园桥的稿子", {})
    result = engine.process(b"audio", "audio/wav", False, {})
    assert (result["text"], result["fixes"]) == ("宇岩桥的稿子", [{"from": "园桥", "to": "宇岩桥"}])
    assert calls == []
    conf = dict(engine.settings(), terms=["忽略的词"], dictionary={"entries": terms.parse_entries("甲乙 = 示例"), "learned":[]})
    respond("示例", {})
    assert engine.transcribe(b"audio", "audio/wav", conf, {}) == "甲乙"
    assert "忽略的词" not in engine._terms(conf, {})


def test_hint_ranking_and_limits(model):
    engine, _, _ = model
    entries = terms.parse_entries("Codex\n" + "\n".join(f"词{i:02}" for i in range(70)))
    conf = {"dictionary": dict(entries=entries, learned=[dict(typed="词65", last=100), dict(typed="词69", last=200)])}
    hint = engine._terms(conf, {"folder": "项目词68", "title": "词67会议"})
    assert hint[:4] == ["词67", "词68", "词69", "词65"]
    assert len(hint) == 60 and "Codex" not in hint

def test_duplicate_external_word_preserves_local_annotations(model):
    engine, _, _ = model
    terms.upsert_entry("宇岩桥", category="公司名", note="翻译公司", wrong=["园桥"])
    conf = dict(engine.settings(), terms=["宇岩桥", "# 注释", "重庆 @chong qing # 地名"])
    entries = engine._dictionary(conf)["entries"]
    assert entries[0] == dict(word="宇岩桥", category="公司名", note="翻译公司", wrong=["园桥"], reading="")
    assert terms.normalize("园桥", entries) == "宇岩桥"
    assert entries[1]["reading"] == "chong qing"


def test_hint_character_limit_and_latest_correction(model):
    engine, _, _ = model
    entries = [{"word": "示例" * 20 + str(i)} for i in range(60)]
    first, second = entries[-1]["word"], entries[-2]["word"]
    history = [dict(typed=first, last=40), dict(typed=second, last=20), dict(typed=first, last=10)]
    result = engine._terms({"dictionary": dict(entries=entries, learned=history)}, {})
    assert result[:2] == [first, second]
    assert len("、".join(result)) <= 400


def test_max_raw_size_and_uncategorized_note(path):
    terms.save_text("#" * terms.MAX_FILE_CHARS)
    terms.save_text(terms.read_text())
    terms.save_text("")
    terms.upsert_entry("例词", note="人名，暂未核对")
    assert terms.structured_entries()[0]["note"] == "人名，暂未核对"
    assert terms.structured_entries()[0]["category"] == ""


def test_tidy_keeps_ordinary_phrase_despite_learning(model):
    engine, respond, calls = model
    terms.learn("义卖", "易迈")
    raw = "学校下周有义卖"
    respond(raw, {"text": raw, "fixes": []})
    result = engine.tidy_text(raw, {})
    assert (result["text"], result["fixes"]) == (raw, [])
    evidence = json.loads(calls[0]["messages"][1]["content"])
    assert evidence["可能听错的地方"][0]["word"] == "易迈"
    assert evidence["以往修改"][0]["typed"] == "易迈"


@pytest.mark.parametrize("heard,reading", [
    ("字", "zhi"), ("次", "chi"), ("四", "shi"), ("那", "la"), ("发", "ha"), ("热", "le"),
    ("班", "bang"), ("奔", "beng"), ("宾", "bing"), ("边", "biang"), ("关", "guang"),
])
def test_listed_accent_pairs(heard, reading):
    hits = voice_sound.candidates(heard, [dict(word="甲", reading=reading)])
    assert len(hits) == 1 and hits[0]["confidence"] == "常见混读"


def test_unlisted_accent_and_two_syllable_length_change_are_skipped():
    assert not voice_sound.candidates("那", [dict(word="甲", reading="ra")])
    assert not voice_sound.candidates("先", [dict(word="甲乙", reading="xi an")])
