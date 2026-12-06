"""Pro voice WebSocket endpoint and durable issuer reports."""
import argparse
import asyncio
import base64
from collections import Counter
import io
import json
import logging
import math
import os
from pathlib import Path
import re
import secrets
import sqlite3
import struct
import sys
import time
import traceback
import wave

from aiohttp import ClientSession, ClientTimeout, WSMsgType, web
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

VERSION = '0.3.0'
MAX_FRAME = 4 * 1024 * 1024


class Failure(Exception):
    pass


def verify(token, issuers):
    try:
        version, payload, signature = token.split('.')
        if version != 'v1' or len(token) > 4096:
            raise ValueError
        def decode(value):
            return base64.b64decode(value + '=' * (-len(value) % 4), altchars=b'-_', validate=True)
        claims = json.loads(decode(payload))
        issuer = issuers[claims['iss']]
        key = Ed25519PublicKey.from_public_bytes(base64.b64decode(issuer['public_key'], validate=True))
        key.verify(decode(signature), (version + '.' + payload).encode('ascii'))
        if (claims['v'] != 1 or not re.fullmatch('[0-9a-f]{16}', claims['acct']) or
                not re.fullmatch('[A-Za-z0-9_-]{1,128}', claims['pid']) or
                not all(type(claims[k]) is int for k in ('iat','exp','left_s','max_rec_s')) or
                claims['exp'] <= claims['iat'] or
                not claims['iat'] - 120 <= time.time() < claims['exp'] <= claims['iat'] + 900):
            raise ValueError
        return claims
    except (ValueError, KeyError, TypeError, InvalidSignature, RecursionError):
        raise Failure('pass_expired') from None


def boxes(data):
    offset = 0
    while offset < len(data):
        size, kind = struct.unpack_from('>I4s', data, offset)
        header = 8
        if size == 1:
            size, = struct.unpack_from('>Q', data, offset+8)
            header = 16
        elif size == 0:
            size = len(data)-offset
        if size < header or size > len(data)-offset:
            raise ValueError
        yield kind, data[offset+header:offset+size]
        offset += size


def layout(audio):
    """A segment's size, first bytes and top-level boxes (MPEG-4) or chunks (WAV) for the log: never the sound."""
    view = memoryview(audio)
    parts = []
    try:
        if bytes(view[:4]) == b'RIFF':
            offset = 12
            while offset + 8 <= len(view) and len(parts) < 12:
                size, = struct.unpack_from('<I', view, offset+4)
                parts.append(f"{bytes(view[offset:offset+4]).decode('latin1')}:{size}")
                offset += 8 + size + (size & 1)
        else:
            offset = 0
            while offset + 8 <= len(view) and len(parts) < 12:
                size, kind = struct.unpack_from('>I4s', view, offset)
                header = 8
                if size == 1 and offset + 16 <= len(view):
                    size, = struct.unpack_from('>Q', view, offset+8)
                    header = 16
                parts.append(f"{kind.decode('latin1')}:{size}")
                if kind == b'moov' and 16 <= size <= len(view) - offset:
                    inner, end = offset + header, offset + size
                    while inner + 8 <= end and len(parts) < 24:
                        child, name = struct.unpack_from('>I4s', view, inner)
                        parts.append(f"moov/{name.decode('latin1')}:{child}")
                        if child < 8:
                            break
                        inner += child
                if size < 8:
                    break
                offset += size
    except struct.error:
        pass
    return f"{len(view)} bytes, head {bytes(view[:16]).hex()}, boxes {' '.join(parts) or '-'}"


def repair_m4a(audio):
    """The iPhone's AudioFile writer (1.0 builds 43-44) leaves every AAC packet's duration at 0 in stts and the movie,
    track and media durations at 0, and OpenRouter then calls the file corrupted. An AAC packet holds 1024 frames, so
    the deltas and durations are written in place: no box changes size, so the chunk offsets stay right. Anything
    unexpected leaves the file as it came."""
    try:
        data = bytearray(audio)

        def walk(start, end):
            offset = start
            while offset + 8 <= end:
                size, kind = struct.unpack_from('>I4s', data, offset)
                header = 8
                if size == 1:
                    size, = struct.unpack_from('>Q', data, offset + 8)
                    header = 16
                elif size == 0:
                    size = end - offset
                if size < header or offset + size > end:
                    raise ValueError('box size')
                yield kind, offset + header, offset + size
                offset += size

        def find(span, name):
            return next((start, end) for kind, start, end in walk(*span) if kind == name)

        moov = find((0, len(data)), b'moov')
        mvhd = find(moov, b'mvhd')
        trak = find(moov, b'trak')
        tkhd = find(trak, b'tkhd')
        mdia = find(trak, b'mdia')
        mdhd = find(mdia, b'mdhd')
        stbl = find(find(mdia, b'minf'), b'stbl')
        stts = find(stbl, b'stts')
        stsd = find(stbl, b'stsd')
        count, = struct.unpack_from('>I', data, stts[0] + 4)
        entries = [stts[0] + 8 + 8 * index for index in range(count)]
        if not count or count > 100000 or entries[-1] + 8 > stts[1]:
            return audio
        if any(struct.unpack_from('>I', data, at + 4)[0] for at in entries):
            return audio  # a packet duration is set: a normal file
        if data[stsd[0] + 12:stsd[0] + 16] != b'mp4a':
            return audio

        def scale_of(start):
            version = data[start]
            return struct.unpack_from('>I', data, start + (12 if version == 0 else 20))[0]

        def set_duration(start, offset_v0, offset_v1, ticks):
            if data[start] == 0:
                struct.pack_into('>I', data, start + offset_v0, min(ticks, 0xFFFFFFFF))
            else:
                struct.pack_into('>Q', data, start + offset_v1, ticks)

        media_scale = scale_of(mdhd[0])
        movie_scale = scale_of(mvhd[0])
        rate = struct.unpack_from('>I', data, stsd[0] + 40)[0] >> 16 or media_scale
        if not media_scale or not movie_scale or not rate:
            return audio
        delta = round(1024 * media_scale / rate)
        total = 0
        for at in entries:
            samples, = struct.unpack_from('>I', data, at)
            struct.pack_into('>I', data, at + 4, delta)
            total += samples * delta
        movie_ticks = round(total * movie_scale / media_scale)
        set_duration(mdhd[0], 16, 24, total)
        set_duration(mvhd[0], 16, 24, movie_ticks)
        set_duration(tkhd[0], 20, 28, movie_ticks)
        logging.info('voice: m4a repaired (%d packets, %.2f s)', total // delta if delta else 0, total / media_scale)
        return bytes(data)
    except (ValueError, StopIteration, struct.error, IndexError):
        return audio


def box_time(body):
    """(timescale, duration) of an mvhd or mdhd box, version 0 or 1."""
    version = body[0]
    if version not in (0,1):
        raise ValueError(f'box version {version}')
    return struct.unpack_from('>II' if version == 0 else '>IQ', body, 12 if version == 0 else 20)


def child(body, name):
    return next(inner for kind,inner in boxes(body) if kind == name)


def movie_seconds(movie):
    """A movie's length. The iPhone's AudioFile writer leaves mvhd at 0, so the track's mdhd comes next and then
    its stts table (sample counts times sample lengths), both in the track's own timescale."""
    scale, ticks = box_time(child(movie, b'mvhd'))
    if scale and ticks:
        return ticks / scale
    for kind, trak in boxes(movie):
        if kind != b'trak':
            continue
        media = child(trak, b'mdia')
        scale, ticks = box_time(child(media, b'mdhd'))
        if scale and ticks:
            return ticks / scale
        table = child(child(media, b'minf'), b'stbl')
        stts = child(table, b'stts')
        count, = struct.unpack_from('>I', stts, 4)
        if count > 100000:
            raise ValueError(f'stts entries {count}')
        total = 0
        for index in range(count):
            samples, delta = struct.unpack_from('>II', stts, 8 + 8*index)
            total += samples * delta
        if scale and total:
            return total / scale
        # Every AAC packet holds 1024 frames, so stsz's packet count gives the length at the stream's rate (the rate
        # of the mp4a entry in stsd is 16.16 fixed point at byte 40 of the box).
        rate = struct.unpack_from('>I', child(table, b'stsd'), 40)[0] >> 16
        packets, = struct.unpack_from('>I', child(table, b'stsz'), 8)
        logging.info('voice: m4a without durations (mdhd %s/%s, stts %s/%s, rate %s, packets %s); moov %s',
                     scale, ticks, count, total, rate, packets, bytes(movie[:2048]).hex())
        rate = rate or scale or 16000
        if packets:
            return packets * 1024 / rate
    return 0.0


def duration(audio, fmt):
    try:
        if fmt == 'wav':
            with wave.open(io.BytesIO(audio)) as stream:
                frames = stream.getnframes()
                got = len(stream.readframes(frames))
                if got != frames * stream.getsampwidth() * stream.getnchannels():
                    raise ValueError(f'wav frames {frames}, data {got} bytes')
                seconds = frames / stream.getframerate()
        elif fmt == 'm4a':
            movie = next(body for kind,body in boxes(memoryview(audio)) if kind == b'moov')
            seconds = movie_seconds(movie)
        else:
            raise ValueError(f'format {fmt}')
        if seconds <= 0:
            raise ValueError(f'duration {seconds}')
        return seconds
    except (ValueError, IndexError, EOFError, wave.Error, ZeroDivisionError, StopIteration, struct.error) as error:
        logging.warning('voice: no duration for %s (%s: %s); %s', fmt, type(error).__name__, error, layout(audio))
        raise Failure('bad_audio') from None


def join_text(parts):
    result = ''
    for part in parts:
        if re.search('[A-Za-z0-9]$',result) and re.match('[A-Za-z0-9]',part):
            result += ' '
        result += part
    return result


def join_for_tidy(parts):
    if len(parts) == 1:
        return parts[0]
    parts = [part for part in parts if part.strip()]
    if not parts:
        return ''
    joined = []
    for part in parts[:-1]:
        stem = re.sub(r'[\s。？！；.?!;，,、]+$', '', part)
        if stem:
            joined.append(stem)
            joined.append(', ' if stem[-1].isascii() and stem[-1].isalnum() else '，')
    joined.append(parts[-1])
    return ''.join(joined)


def dictionary_text(value, limit):
    return (isinstance(value, str) and len(value) <= limit
            and len((value + '.').splitlines()) == 1
            and not re.search(r'[\ud800-\udfff]', value))


def session_dictionary(start):
    """Read just the dictionary supplied for this recording, including legacy raw lines."""
    import voice_terms

    if 'dictionary' not in start:
        lines = start.get('terms', [])
        if not isinstance(lines, list) or not all(isinstance(line, str) for line in lines):
            raise Failure('bad_audio')
        entries = voice_terms.parse_entries('\n'.join(lines))
        pairs = []
    else:
        supplied = start['dictionary']
        if not isinstance(supplied, dict):
            supplied = {}
        entries = supplied.get('entries')
        pairs = supplied.get('learned')

    dictionary = {'entries': [], 'learned': []}
    for entry in entries if isinstance(entries, list) else ():
        if not isinstance(entry, dict):
            continue
        word = entry.get('word')
        category = entry.get('category', '')
        note = entry.get('note', '')
        reading = entry.get('reading', '')
        wrong = entry.get('wrong', [])
        if (not dictionary_text(word, 60) or not word.strip() or re.search(r'[=@]|(?:^|\s)#', word)
                or category not in ('', *voice_terms.CATEGORIES) or not dictionary_text(note, 40)
                or not isinstance(reading, str) or not re.fullmatch('[a-zA-Z ]{0,60}', reading)
                or not isinstance(wrong, list) or len(wrong) > 10
                or not all(dictionary_text(w, 30) and w.strip() for w in wrong)):
            continue
        dictionary['entries'].append(dict(word=word.strip(), category=category, note=note.strip(),
                                          reading=reading.strip(), wrong=[w.strip() for w in wrong]))
        if len(dictionary['entries']) == 300:
            break
    for pair in pairs if isinstance(pairs, list) else ():
        if not isinstance(pair, dict):
            continue
        heard, typed = pair.get('heard'), pair.get('typed')
        count, last = pair.get('count'), pair.get('last')
        if (not all(dictionary_text(s, 12) and s.strip() for s in (heard, typed))
                or heard.strip() == typed.strip() or type(count) is not int or count <= 0
                or type(last) is not int or last < 0):
            continue
        dictionary['learned'].append(dict(heard=heard.strip(), typed=typed.strip(), count=count, last=last))
        if len(dictionary['learned']) == 100:
            break
    return dictionary


class VoiceService:
    def __init__(self, state, issuers, engine=None):
        os.environ.setdefault('AR_DATA_DIR',str(state))
        from voice import Voice
        self.engine = engine or Voice({}, lambda _: None)
        self.issuers = issuers
        state.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(state/'outbox.db')
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS outbox(rid TEXT PRIMARY KEY, issuer TEXT, body TEXT, due REAL, attempts INTEGER);
            CREATE TABLE IF NOT EXISTS passes(issuer TEXT,pid TEXT,used REAL,exp INTEGER,PRIMARY KEY(issuer,pid));
        """)
        self.counts = Counter()
        self.connections = set()
        self.handlers = set()
        self.wake = asyncio.Event()
        self.app = web.Application()
        self.app.router.add_get('/healthz',self.health)
        self.app.router.add_get('/v1/dictate',self.dictate)
        self.app.cleanup_ctx.append(self.background)
        self.app.on_shutdown.append(self.shutdown)

    async def shutdown(self, app):
        if self.handlers:
            _, pending = await asyncio.wait(tuple(self.handlers), timeout=10)
            for task in pending:
                task.cancel()
            await asyncio.gather(*pending, return_exceptions=True)

    async def health(self, request):
        return web.json_response(dict(ok=True,version=VERSION,connections=len(self.connections)))

    async def background(self, app):
        async with ClientSession(timeout=ClientTimeout(total=8)) as client:
            task = asyncio.create_task(self.deliver(client))
            try:
                yield
            finally:
                task.cancel()
                await asyncio.gather(task,return_exceptions=True)
                self.db.close()

    async def deliver(self, client):
        while True:
            self.wake.clear()
            row = self.db.execute('SELECT rid,issuer,body,due,attempts FROM outbox ORDER BY due LIMIT 1').fetchone()
            if not row or row[3] > time.time():
                try:
                    await asyncio.wait_for(self.wake.wait(),max(0,row[3]-time.time()) if row else None)
                except asyncio.TimeoutError:
                    pass
                continue
            rid, issuer, body, _, attempts = row
            try:
                target = self.issuers[issuer]
                async with client.post(target['report_url'], json=json.loads(body), allow_redirects=False,
                                       headers={'Authorization':'Bearer '+target['report_token']}) as response:
                    ok = response.status == 200 and (await response.json()).get('ok') is True
            except Exception:
                ok = False
            with self.db:
                if ok:
                    self.db.execute('DELETE FROM outbox WHERE rid=?',(rid,))
                else:
                    delay = (10,30,60,300)[min(attempts,3)]
                    self.db.execute('UPDATE outbox SET attempts=attempts+1,due=? WHERE rid=?',(time.time()+delay,rid))

    async def dictate(self, request):
        auth = request.headers.get('Authorization','')
        try:
            if not auth.startswith('Bearer '):
                raise Failure('pass_expired')
            claims = verify(auth[7:],self.issuers)
        except Failure as exc:
            return web.json_response(dict(error=str(exc),code=str(exc)),status=401)
        # A ping every 15 s (no pong within 7.5 s closes): a phone that lost its network stops holding one of its
        # account's two connections within about 20 s, so its reconnect is not refused as busy.
        ws = web.WebSocketResponse(max_msg_size=MAX_FRAME, heartbeat=15, timeout=0.1)
        await ws.prepare(request)
        account = claims['iss'], claims['acct']
        try:
            if claims['plan'] != 'pro':
                raise Failure('not_pro')
            if len(self.connections) >= 300 or self.counts[account] >= 2:
                raise Failure('busy')
            self.counts[account] += 1
            self.connections.add(ws)
            handler = asyncio.current_task()
            self.handlers.add(handler)
            try:
                await self.record(ws, claims)
            finally:
                self.connections.remove(ws)
                self.handlers.discard(handler)
                self.counts[account] -= 1
                if not self.counts[account]:
                    del self.counts[account]
        except Failure as exc:
            where = traceback.extract_tb(exc.__traceback__)[-1]
            logging.warning('voice: %s at line %d in %s', exc, where.lineno, where.name)
            if not ws.closed:
                await ws.send_json(dict(type='error',code=str(exc),message=str(exc)))
        except (ConnectionError, asyncio.TimeoutError):
            pass
        finally:
            await ws.close()
        return ws

    async def record(self, ws, claims):
        key = claims['iss'], claims['pid']
        with self.db:
            # A recording may outlive its pass (the pass was good when it began): its row stays an hour longer.
            self.db.execute('DELETE FROM passes WHERE exp<=?',(int(time.time())-3600,))
            self.db.execute('INSERT OR IGNORE INTO passes VALUES (?,?,0,?)',(*key,claims['exp']))
        def remaining():
            used = self.db.execute('SELECT used FROM passes WHERE issuer=? AND pid=?',key).fetchone()
            return max(0,claims['left_s'] - used[0]) if used else 0
        if remaining() <= 0:
            raise Failure('quota')
        # resume=1: after start the phone may send what earlier connections of this recording already transcribed.
        await ws.send_json(dict(type='ready',left_s=int(remaining()),max_rec_s=claims['max_rec_s'],resume=1))
        # The pass is checked once, when the connection opens; then the recording has its full length and time to finish.
        deadline = time.time() + claims['max_rec_s'] + 300
        context = None
        tasks = set()
        results = {}
        segment_fixes = {}
        elapsed = {}
        accepted = completed = 0.0
        prior = 0.0  # seconds this recording had on earlier connections (resume)
        carried = 0  # segments it had there
        count = 0
        expecting = False
        error = None
        ending = 'closed'
        final_chars = tidy_chars = None

        async def transcribe(seq, audio, length, mime):
            nonlocal completed
            started = time.monotonic()
            for attempt in range(2):
                try:
                    fixes = []
                    text = await asyncio.to_thread(self.engine.transcribe, audio, mime, conf, context, fixes)
                    break
                except Exception as error:
                    logging.warning('voice: transcription attempt %d failed (%s: %s)', attempt+1,
                                    type(error).__name__, str(error)[:300])
                    if attempt:
                        raise Failure('provider') from None
            results[seq] = text
            segment_fixes[seq] = fixes
            completed += length
            elapsed[seq] = time.monotonic()-started
            await ws.send_json(dict(type='segment',seq=seq,text=text))

        reader = None
        try:
            while True:
                if reader is None and len(tasks) < 3:
                    reader = asyncio.create_task(ws.receive())
                pending = tasks | ({reader} if reader else set())
                done, _ = await asyncio.wait(pending,timeout=max(0,deadline-time.time()),
                                             return_when=asyncio.FIRST_COMPLETED)
                if not done:
                    raise Failure('timeout')
                for task in done & tasks:
                    task.result()
                    tasks.remove(task)
                if reader not in done:
                    continue
                msg = reader.result()
                reader = None
                if msg.type in (WSMsgType.CLOSE,WSMsgType.CLOSED,WSMsgType.CLOSING,WSMsgType.ERROR):
                    return  # the phone went away (a dropped network ends here); it may come back with resume
                if msg.type == WSMsgType.BINARY and expecting:
                    expecting = False
                    if msg.data.startswith(b'RIFF') and msg.data[8:12] == b'WAVE':
                        fmt, mime = 'wav', 'audio/wav'
                    elif msg.data[4:8] == b'ftyp':
                        fmt, mime = 'm4a', 'audio/mp4'
                    else:
                        logging.warning('voice: segment format not recognised; %s', layout(msg.data))
                        raise Failure('bad_audio')
                    audio = repair_m4a(msg.data) if fmt == 'm4a' else msg.data
                    length = duration(audio, fmt)
                    reserve = math.ceil(accepted + length) - math.ceil(accepted)
                    if reserve > remaining():
                        error = 'quota'
                        break
                    if prior + accepted + length > claims['max_rec_s']:
                        error = 'too_long'
                        break
                    with self.db:
                        self.db.execute('UPDATE passes SET used=used+? WHERE issuer=? AND pid=?',(reserve,*key))
                    accepted += length
                    tasks.add(asyncio.create_task(transcribe(count,audio,length,mime)))
                    count += 1
                    continue
                size = len(msg.data.encode('utf-8')) if msg.type == WSMsgType.TEXT else (
                    len(msg.data) if isinstance(msg.data, bytes) else None)
                if msg.type != WSMsgType.TEXT or size > 32768:
                    logging.warning('voice: unexpected frame %s (%s bytes, expecting %s)', msg.type, size, expecting)
                    raise Failure('bad_audio')
                try:
                    data = json.loads(msg.data)
                except (ValueError,RecursionError):
                    raise Failure('bad_audio') from None
                kind = data.get('type') if isinstance(data,dict) else None
                if kind == 'cancel':
                    ending = 'cancel'
                    return
                if expecting:
                    raise Failure('bad_audio')
                if context is None and kind == 'start':
                    fmt = data.get('format','m4a')
                    if fmt not in ('m4a','wav'):
                        raise Failure('bad_audio')
                    context = {k:data.get(k,'') for k in ('app','title','folder','existing')}
                    if not all(isinstance(v,str) for v in context.values()):
                        raise Failure('bad_audio')
                    tidy = data.get('tidy') is True
                    conf = dict(self.engine.settings(), dictionary=session_dictionary(data))
                elif context is not None and kind == 'resume' and count == 0:
                    # The same recording on a new connection: its earlier segments' words, in order, and their seconds.
                    # Numbering carries on after them; they are not transcribed or counted against the pass again.
                    parts, seconds = data.get('parts'), data.get('seconds')
                    if (not isinstance(parts, list) or not 0 < len(parts) <= 120
                            or not all(isinstance(part, str) and len(part) <= 2000 for part in parts)
                            or type(seconds) not in (int, float) or not 0 <= seconds <= claims['max_rec_s']):
                        raise Failure('bad_audio')
                    for seq, part in enumerate(parts):
                        results[seq] = part
                        segment_fixes[seq] = []
                    count = carried = len(parts)
                    prior = float(seconds)
                elif context is not None and kind == 'segment' and type(data.get('seq')) is int and data['seq']==count:
                    expecting = True
                elif context is not None and kind == 'end':
                    ending = 'end'
                    stats = data.get('stats')
                    if isinstance(stats, dict):
                        numbers = {k: v for k, v in stats.items()
                                   if isinstance(k, str) and len(k) <= 20 and type(v) in (int, float)}
                        logging.info('voice: end stats %s', json.dumps(numbers, sort_keys=True)[:400])
                    break
                else:
                    logging.warning('voice: unexpected message %r (seq %s, expecting %s, started %s)', kind,
                                    type(data.get('seq')).__name__ if isinstance(data,dict) else '-', expecting,
                                    context is not None)
                    raise Failure('bad_audio')
            await asyncio.gather(*tasks)
            parts = [results[i] for i in range(count)]
            text = join_text(parts)
            fixes = [fix for i in range(count) for fix in segment_fixes[i]]
            if not text.strip():
                text = ''
            elif not tidy:
                try:
                    text, more = await asyncio.to_thread(self.engine.correct, text, conf, context)
                    fixes.extend(more)
                except Exception:
                    logging.warning('voice: correction failed, keeping transcript')
            final = dict(type='final',text=text,seconds=round(elapsed.get(count-1,0),2),left_s=int(remaining()))
            if not tidy:
                final['fixes'] = fixes
            final_chars = len(text)
            await ws.send_json(final)
            if error:
                raise Failure(error)
            if tidy and not text:
                await ws.send_json(dict(type='tidy', text='', seconds=0, fixes=[]))
            elif tidy:
                started = time.monotonic()
                try:
                    cleaned, more = await asyncio.to_thread(self.engine.tidy_result, join_for_tidy(parts), conf, context)
                except Exception as failure:
                    # Our own reasons (整理换了语言) and the service's status line; never the words.
                    logging.warning('voice: tidy failed (%s: %s)', type(failure).__name__, str(failure)[:80])
                    await ws.send_json(dict(type='tidy_failed',message='整理失败'))
                else:
                    tidy_chars = len(cleaned)
                    await ws.send_json(dict(type='tidy', text=cleaned, fixes=fixes + more,
                                            seconds=round(time.monotonic()-started, 2)))
        finally:
            problem = sys.exc_info()[1]
            if isinstance(problem, Failure):
                ending = str(problem)
            elif problem is not None:
                ending = type(problem).__name__
            if reader:
                tasks.add(reader)
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks,return_exceptions=True)
            with self.db:
                self.db.execute('UPDATE passes SET used=max(0,used-?) WHERE issuer=? AND pid=?',
                                (math.ceil(accepted)-math.ceil(completed),*key))
                if context is not None:
                    rid = secrets.token_hex(16)
                    report = dict(rid=rid,pid=claims['pid'],acct=claims['acct'],seconds=math.ceil(completed),
                                  segments=len(results)-carried,at=int(time.time()))
                    self.db.execute('INSERT INTO outbox VALUES (?,?,?,0,0)',(rid,key[0],json.dumps(report)))
                    self.wake.set()
                    # Numbers only: where words went missing shows here (an empty segment, a short tidy, a cut-off).
                    lengths = [len(results[i]) for i in sorted(results) if i >= carried][:40]
                    logging.info('语音 pid=%s %d 段 %d 秒%s，结束 %s，各段字数 %s，成稿 %s 字，整理 %s 字',
                                 key[1], len(results)-carried, report['seconds'],
                                 f'（接续前 {carried} 段 {prior:.0f} 秒）' if carried else '',
                                 ending, lengths, final_chars, tidy_chars)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--host',default='127.0.0.1')
    parser.add_argument('--port',type=int,default=8790)
    parser.add_argument('--state',type=Path,default=Path('/var/lib/teleply-voice'))
    parser.add_argument('--issuers',type=Path,default=Path('/etc/teleply-voice/issuers.json'))
    args = parser.parse_args()
    service = VoiceService(args.state,json.loads(args.issuers.read_text(encoding='utf-8')))
    logging.basicConfig(level=logging.INFO)
    web.run_app(service.app,host=args.host,port=args.port,access_log=None,shutdown_timeout=0.1)
    # All reports are committed and the application has closed its database. A blocking
    # provider request in a cancelled to_thread call cannot hold SIGTERM past the deadline.
    logging.shutdown()
    os._exit(0)


if __name__ == '__main__':
    main()
