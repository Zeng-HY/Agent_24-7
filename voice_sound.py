"""Find possible dictionary spellings. Offsets are Python character offsets, end exclusive."""
from bisect import bisect_left, bisect_right
from collections import defaultdict
from functools import lru_cache
import re

from pypinyin import Style, lazy_pinyin, pinyin

_HAN = re.compile(r"[\u3400-\u9fff\uf900-\ufaff\U00020000-\U0002fa1f]+")
_INITIAL = {"zh": ("z",), "z": ("zh",), "ch": ("c",), "c": ("ch",),
            "sh": ("s",), "s": ("sh",), "n": ("l",), "l": ("n", "r"),
            "r": ("l",), "f": ("h",), "h": ("f",)}


@lru_cache(maxsize=4096)
def _similar(sound):
    initial = re.match(r"zh|ch|sh|[bpmfdtnlgkhjqxrzcsyw]", sound)
    head = initial[0] if initial else ""
    tail = sound[len(head):]
    tails = {tail}
    for short in ("an", "en", "in", "ian", "uan"):
        if tail == short:
            tails.add(short + "g")
        elif tail == short + "g":
            tails.add(short)
    return {h + t for h in (head, *_INITIAL.get(head, ())) for t in tails}


@lru_cache(maxsize=8192)
def _readings(char):
    return tuple(pinyin(char, style=Style.NORMAL, heteronym=True)[0])


def _within(options, heard):
    """Match concatenated syllables with at most two letter edits, without expanding heteronym products."""
    @lru_cache(None)
    def syllable(i, pos, budget):
        if i == len(options):
            return len(heard) - pos <= budget
        return any(letters(i, sound, pos, budget) for sound in options[i])

    def letters(i, rest, pos, budget):
        while rest and pos < len(heard) and rest[0] == heard[pos]:
            rest = rest[1:]
            pos += 1
        if not rest:
            return syllable(i + 1, pos, budget)
        if budget == 0:
            return False
        return (letters(i, rest[1:], pos, budget - 1)
                or (pos < len(heard) and (letters(i, rest, pos + 1, budget - 1)
                                         or letters(i, rest[1:], pos + 1, budget - 1))))
    return syllable(0, 0, 2)


def _possible_ends(options, masks, boundaries):
    # Bit i represents a match ending at letter offset i. Each row advances
    # one dictionary letter, tracking paths with at most 0, 1 and 2 edits.
    # Starting at every syllable boundary lets one integer scan the whole text.
    zero = boundaries
    one = zero | (zero << 1)
    two = one | (one << 1)
    for choices in options:
        next0 = next1 = next2 = 0
        for sound in choices:
            a, b, c = zero, one, two
            for ch in sound:
                mask = masks.get(ch, 0)
                d = (a << 1) & mask
                e = ((b << 1) & mask) | a | ((a | d) << 1)
                c = ((c << 1) & mask) | b | ((b | e) << 1)
                a, b = d, e
            next0 |= a
            next1 |= b
            next2 |= c
        zero, one, two = next0, next1, next2
    return two & boundaries


def candidates(text, entries):
    terms = [entry for entry in entries if _HAN.fullmatch(entry["word"])]
    if not terms or not text:
        return []
    sounds, original = [], []
    for run in _HAN.finditer(text):
        reading = lazy_pinyin(run[0])
        if len(reading) != len(run[0]):
            continue
        if sounds:
            sounds.append("|||")  # two letter edits cannot cross punctuation
            original.append(run.start()-1)
        sounds.extend(reading)
        original.extend(range(run.start(), run.end()))
    if not sounds:
        return []
    positions = defaultdict(list)
    offsets = [0]
    for i, sound in enumerate(sounds):
        positions[sound].append(i)
        offsets.append(offsets[-1] + len(sound))
    joined = "".join(sounds)
    masks = defaultdict(int)
    for i, ch in enumerate(joined, 1):
        masks[ch] |= 1 << i
    boundaries = sum(1 << i for i in offsets)
    end_index = {offset: i for i, offset in enumerate(offsets)}

    found = []
    # Protect every character of an already correct spelling, including against
    # longer approximate windows which might otherwise swallow the next word.
    protected = bytearray(len(text))
    for entry in terms:
        word = entry["word"]
        start = text.find(word)
        while start >= 0:
            protected[start:start+len(word)] = bytes([1]) * len(word)
            start = text.find(word, start+1)
    for entry in terms:
        word = entry["word"]
        reading = entry.get("reading", "").lower().split()
        options = tuple((s,) for s in reading) if reading else tuple(_readings(c) for c in word)
        similar = [set().union(*(_similar(s) for s in opt)) for opt in options]
        matches = []
        n = len(options)
        for first in similar[0]:
            for start in positions.get(first, ()):
                end = start + n
                if end <= len(sounds) and all(sounds[start+i] in similar[i] for i in range(1, n)):
                    exact = all(sounds[start+i] in options[i] for i in range(n))
                    matches.append((start, end, "同音" if exact else "常见混读"))
        if n >= 3:
            ends = _possible_ends(options, masks, boundaries)
            if ends:
                low = sum(min(map(len, opt)) for opt in options) - 2
                high = sum(max(map(len, opt)) for opt in options) + 2
            while ends:
                bit = ends & -ends
                ends ^= bit
                pos = bit.bit_length()-1
                end = end_index[pos]
                for start in range(bisect_left(offsets, pos-high), bisect_right(offsets, pos-low, hi=end)):
                    chunk = joined[offsets[start]:pos]
                    if end-start != n and "|" not in chunk and _within(options, chunk):
                        matches.append((start, end, "近音"))
        for start, end, confidence in matches:
            a, b = original[start], original[end-1]+1
            heard = text[a:b]
            if any(protected[a:b]):
                continue
            found.append(dict(start=a, end=b, heard=heard, word=word, category=entry.get("category", ""),
                              note=entry.get("note", ""), confidence=confidence))
    return sorted(found, key=lambda c: (c["start"], c["end"], c["word"]))
