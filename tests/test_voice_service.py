import asyncio
import base64
import http.client
import io
import json
import os
from pathlib import Path
import secrets
import struct
import tempfile
import time
import unittest
from unittest.mock import patch
import wave

from aiohttp import web, WSServerHandshakeError
from aiohttp.test_utils import TestClient, TestServer
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

import voice
from relay_voice import encoded
from voice_service import VoiceService, duration, join_for_tidy, repair_m4a, session_dictionary


class LanguageSwitchTests(unittest.TestCase):
    def test_switched_language(self):
        english = 'Please run the tests again and tell me what failed this time'
        chinese = '今天下午三点开会，记得把报告发给大家看一下'
        mixed = '把 Codex 和 Claude 的 settings 都改一下 then run the tests again please'
        for said, written, expected in [
            (english, chinese, True),
            (chinese, 'The meeting is at three this afternoon so send everyone the report', True),
            (english, english.lower() + '.', False),
            (chinese, chinese + '。', False),
            (chinese, '把 Codex 那边的配置改一下，就是 Tailscale 那个', False),
            (mixed, chinese, False),         # mixed speech never counts
            ('Run the tests', '跑一下测试', False),  # too short to tell
            (english, '', False),
        ]:
            with self.subTest(said=said[:12], written=written[:12]):
                self.assertIs(voice.switched_language(said, written), expected)


class JoinForTidyTests(unittest.TestCase):
    def test_segment_boundaries(self):
        for parts, expected in [
            (['灯亮了？', '风停了。', '出发吧！'], '灯亮了，风停了，出发吧！'),
            (['I think so.', "Let's go."], "I think so, Let's go."),
            (['', '第2； ', '？！ 、', ' ', '到了。 ', ''], '第2, 到了。 '),
            ([' 等一下？ '], ' 等一下？ '),
            (['等一等……', '看到了。'], '等一等……，看到了。'),
            ([], ''),
        ]:
            with self.subTest(parts=parts):
                self.assertEqual(join_for_tidy(parts), expected)


def wav(marker=1):
    data = io.BytesIO()
    with wave.open(data, 'wb') as out:
        out.setparams((1,1,8000,0,'NONE',''))
        out.writeframes(bytes([marker])*8000)
    return data.getvalue()


def box(kind, body):
    return struct.pack('>I4s', len(body)+8, kind)+body


def iphone_m4a(packets, delta=0, marker=1):
    """An m4a laid out the way the iPhone's AudioFile writer did in 1.0 builds 43-44: moov first, every duration 0."""
    entry = struct.pack('>I4s', 36, b'mp4a')+bytes(6)+struct.pack('>H', 1)+bytes(16)+struct.pack('>I', 16000 << 16)
    stbl = box(b'stbl', box(b'stsd', bytes(4)+struct.pack('>I', 1)+entry)
               + box(b'stts', bytes(4)+struct.pack('>III', 1, packets, delta))
               + box(b'stsz', bytes(4)+struct.pack('>II', 0, packets)+struct.pack('>I', 4)*packets))
    mdia = box(b'mdia', box(b'mdhd', bytes(12)+struct.pack('>II', 16000, packets*delta)+bytes(4))
               + box(b'minf', stbl))
    trak = box(b'trak', box(b'tkhd', bytes([0, 0, 0, 7])+bytes(16)+struct.pack('>I', packets*delta)+bytes(56)) + mdia)
    moov = box(b'moov', box(b'mvhd', bytes(12)+struct.pack('>II', 16000, packets*delta)+bytes(80)) + trak)
    return box(b'ftyp', b'M4A '+bytes(16)) + moov + box(b'free', bytes(32)) + box(b'mdat', bytes(4*packets-1)+bytes([marker]))


class ServiceTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.state = root
        self.enterContext(patch.dict(os.environ, AR_DATA_DIR=str(root)))
        self.key = Ed25519PrivateKey.generate()
        self.reports = []
        self.ack = True
        self.provider_ok = True
        self.calls = 0
        self.uploads = []
        self.prompts = []
        self.transcripts = {}
        self.text_requests = []
        self.text_reply = {'text': 'done', 'fixes': []}
        self.text_status = 200
        self.enterContext(patch.object(voice.voice_terms, 'dictionary_state',
                                      side_effect=AssertionError('服务读取了本地词典')))
        async def asr(request):
            self.calls += 1
            fields = await request.post()
            self.prompts.append(fields['prompt'])
            upload = fields['file'].file.read()
            self.uploads.append(upload)
            marker = upload[-1]
            if marker == 1:
                await asyncio.sleep(.04)
            return web.json_response({'text':self.transcripts.get(marker, 'word'+str(marker))},
                                     status=200 if self.provider_ok else 503)
        async def tidy(request):
            self.text_requests.append(await request.json())
            return web.json_response({'choices':[{'message':{'content':json.dumps(self.text_reply)}}]},
                                     status=self.text_status)
        async def report(request):
            self.reports.append(await request.json())
            return web.json_response({'ok':self.ack})
        provider = web.Application()
        provider.router.add_post('/audio/transcriptions',asr)
        provider.router.add_post('/chat/completions',tidy)
        provider.router.add_post('/voice/usage',report)
        fake = TestServer(provider)
        await fake.start_server()
        self.addAsyncCleanup(fake.close)
        base = str(fake.make_url('/')).rstrip('/')
        engine = voice.Voice({},None)
        conf = dict(asr_base=base,text_base=base,asr_key='test',text_key='test',terms=[],
                    asr_model='test',text_model='test',text_provider='openrouter')
        self.enterContext(patch.object(engine,'settings',return_value=conf))
        self.enterContext(patch.object(voice.urllib.request,'getproxies',return_value={}))
        pool = voice._Connections()
        def close_pool():
            for entries in pool.idle.values():
                for connection, _ in entries:
                    connection.close()
        self.addCleanup(close_pool)
        self.enterContext(patch.object(voice,'_CONNECTIONS',pool))
        self.enterContext(patch.object(pool,'_new',side_effect=lambda host,timeout: http.client.HTTPConnection(host,timeout=timeout)))
        issuers = {'cn': dict(public_key=base64.b64encode(self.key.public_key().public_bytes_raw()).decode(),
                              report_url=base+'/voice/usage',report_token='test')}
        self.service = VoiceService(root,issuers,engine)
        self.client = TestClient(TestServer(self.service.app))
        await self.client.start_server()
        self.addAsyncCleanup(self.client.close)

    def token(self, **overrides):
        now = int(time.time())
        claims = dict(v=1, iss='cn',acct='a'*16,plan='pro',iat=now,exp=now+900,pid=secrets.token_hex(8),
                      max_rec_s=300,left_s=36000)
        claims.update(overrides)
        prefix = 'v1.' + encoded(json.dumps(claims).encode())
        return prefix+'.'+encoded(self.key.sign(prefix.encode()))

    async def connect(self, token):
        return await self.client.ws_connect('/v1/dictate',headers={'Authorization':'Bearer '+token})

    async def start(self, *, tidy=True, fields=None, **claims):
        ws = await self.connect(self.token(**claims))
        self.assertEqual((await ws.receive_json())['type'],'ready')
        await ws.send_json(dict(type='start',format='wav',tidy=tidy, **(fields or {})))
        return ws

    async def send(self,ws,seq,audio):
        await ws.send_json(dict(type='segment',seq=seq))
        await ws.send_bytes(audio)

    async def test_pass(self):
        good = self.token()
        for token in (self.token(exp=1),self.token(iss='unknown'), self.token(v=2),
                      good.replace('v1.','v2.'),good.rsplit('.',1)[0]+'.'+encoded(bytes(64))):
            with self.assertRaises(WSServerHandshakeError) as caught:
                await self.connect(token)
            self.assertEqual(caught.exception.status,401)
        for claims,code in [({'plan':'free'},'not_pro'),({'left_s':0},'quota')]:
            ws = await self.connect(self.token(**claims))
            self.assertEqual((await ws.receive_json())['code'],code)
            await ws.close()

    async def test_clock_skew(self):
        now = int(time.time())
        with patch('voice_service.time.time', return_value=now):
            ws = await self.connect(self.token(iat=now+120))
            self.assertEqual((await ws.receive_json())['type'], 'ready')
            await ws.close()
            for claims in [dict(iat=now+121), dict(exp=now), dict(exp=now+901)]:
                with self.assertRaises(WSServerHandshakeError):
                    await self.connect(self.token(**claims))

    async def test_joined_transcript_for_tidy_and_correct(self):
        self.transcripts = {1: '画个圆？', 2: '画个椭圆。'}
        original = '画个圆？画个椭圆。'
        for tidy in (True, False):
            method = 'tidy_result' if tidy else 'correct'
            with self.subTest(tidy=tidy), patch.object(self.service.engine, method,
                                                       return_value=(original, [])) as model:
                ws = await self.start(tidy=tidy)
                for seq in range(2):
                    await self.send(ws, seq, wav(seq + 1))
                await ws.send_json({'type': 'end'})
                for _ in range(2):
                    self.assertEqual((await ws.receive_json())['type'], 'segment')
                final = await ws.receive_json()
                self.assertEqual((final['type'], final['text']), ('final', original))
                if tidy:
                    self.assertEqual((await ws.receive_json())['type'], 'tidy')
                model.assert_called_once()
                self.assertEqual(model.call_args.args[0], '画个圆，画个椭圆。' if tidy else original)
                await ws.close()

    async def test_empty_tidy(self):
        with patch.object(self.service.engine, 'transcribe', return_value=''):
            for count, tidy in ((0, True), (2, True), (0, False), (2, False)):
                ws = await self.start(tidy=tidy)
                for seq in range(count):
                    await self.send(ws, seq, wav())
                    await ws.receive_json()
                await ws.send_json({'type':'end'})
                final = await ws.receive_json()
                self.assertEqual((final['type'], final['text']), ('final', ''))
                if tidy:
                    self.assertEqual(await ws.receive_json(), dict(type='tidy', text='', seconds=0, fixes=[]))
                else:
                    self.assertEqual(final['fixes'], [])
                await ws.close()
            self.assertEqual(self.text_requests, [])

    async def test_dictionary_in_transcription_and_tidy(self):
        entries = [dict(word='宇岩桥', wrong=['园桥'], category='公司名'),
                   dict(word='柳楠', wrong=['小角']),
                   dict(word='焦元', reading='jiao yuan', category='人名', note='同事'),
                   dict(word='坏词', note=3)]
        pair = dict(heard='教员', typed='焦元', count=2, last=100)
        ws = await self.start(fields=dict(dictionary=dict(entries=entries, learned=[None, pair]),
                                          terms=['# 忽略注释', '旧词 = 旧错']))
        self.transcripts = {1: '去园桥', 2: '请小角找教员'}
        fix = {'from': '教员', 'to': '焦元'}
        self.text_reply = {'text': '去宇岩桥请柳楠找焦元', 'fixes': [fix]}
        for seq in range(2):
            await self.send(ws, seq, wav(seq + 1))
        await ws.send_json({'type':'end'})
        segments = sorted([await ws.receive_json(), await ws.receive_json()], key=lambda m: m['seq'])
        self.assertEqual([s['text'] for s in segments], ['去宇岩桥', '请柳楠找教员'])
        self.assertEqual((await ws.receive_json())['text'], '去宇岩桥请柳楠找教员')
        tidy = await ws.receive_json()
        self.assertEqual((tidy['type'], tidy['text'], tidy['fixes']),
                         ('tidy', self.text_reply['text'], [{'from': '园桥', 'to': '宇岩桥'},
                                                         {'from': '小角', 'to': '柳楠'}, fix]))
        await ws.close()
        self.assertEqual(len(self.text_requests), 1)
        evidence = json.loads(self.text_requests[0]['messages'][1]['content'])
        self.assertEqual(evidence['以往修改'], [pair])
        candidate, = evidence['可能听错的地方']
        self.assertEqual((candidate['word'], candidate['note']), ('焦元', '同事'))
        for hint in [*self.prompts, '、'.join(evidence['terms'])]:
            self.assertIn('焦元', hint)
            self.assertIn('宇岩桥', hint)
            for excluded in ('#', '=', '@', '园桥', 'jiao yuan', '旧词', '忽略注释', '坏词', '同事'):
                self.assertNotIn(excluded, hint)

    async def test_legacy_terms_and_correction_after_join(self):
        self.transcripts = {1: '园桥的教', 2: '员'}
        self.text_reply = {'selected': [0]}
        ws = await self.start(tidy=False, fields=dict(terms=['# 忽略注释', '宇岩桥 = 园桥 # 公司名',
                                                             '焦元 @jiao yuan # 人名，同事']))
        for seq in range(2):
            await self.send(ws, seq, wav(seq + 1))
        await ws.send_json({'type':'end'})
        for _ in range(2):
            await ws.receive_json()
        final = await ws.receive_json()
        self.assertEqual((final['type'], final['text'], final['fixes']),
                         ('final', '宇岩桥的焦元', [{'from': '园桥', 'to': '宇岩桥'}, {'from': '教员', 'to': '焦元'}]))
        await ws.close()
        for hint in self.prompts:
            self.assertTrue(hint.startswith('宇岩桥, 焦元, '))
            for excluded in ('忽略注释', '#', '@', '=', '园桥', '同事'):
                self.assertNotIn(excluded, hint)
        request, = self.text_requests
        self.assertEqual(request['response_format']['json_schema']['name'], 'voice_correction')
        evidence = json.loads(request['messages'][1]['content'])
        self.assertEqual(evidence['transcript'], '宇岩桥的教员')
        self.assertEqual(evidence['可能听错的地方'][0]['note'], '同事')

    async def test_failed_correction_and_next_session_without_candidates(self):
        self.transcripts = {1: '园桥和教员'}
        self.text_status = 503
        for fields, text, fixes in [
                ({'terms': ['宇岩桥 = 园桥', '焦元']}, '宇岩桥和教员', [{'from': '园桥', 'to': '宇岩桥'}]),
                ({'dictionary': {}, 'terms': ['焦元']}, '园桥和教员', [])]:
            ws = await self.start(tidy=False, fields=fields)
            await self.send(ws, 0, wav())
            await ws.send_json({'type':'end'})
            await ws.receive_json()
            final = await ws.receive_json()
            self.assertEqual((final['text'], final['fixes']), (text, fixes))
            await ws.close()
        self.assertEqual(len(self.text_requests), 1)

    def test_dictionary_validation_and_limits(self):
        entries = [None, {}, {'word': 3}, {'word': '长'*61}, {'word': '# 注释'}]
        entries += [dict(word='坏词', **bad) for bad in (
            {'category': []}, {'category': '机构'}, {'note': '长'*41}, {'note': '断\n行'},
            {'wrong': '错'}, {'wrong': ['错']*11}, {'wrong': [None]}, {'wrong': ['长'*31]},
            {'reading': 'chóng'}, {'reading': 'a'*61})]
        entries.extend(dict(word=f'例词{i}') for i in range(301))
        pair = dict(heard='听到', typed='写法', count=1, last=0)
        pairs = [False, {}, *[dict(pair, **bad) for bad in (
            {'heard': '长'*13}, {'typed': []}, {'typed': '听到'}, {'count': True}, {'count': 0}, {'last': '日期'})]]
        pairs.extend(dict(pair, typed=f'写法{i}') for i in range(101))
        result = session_dictionary(dict(dictionary=dict(entries=entries, learned=pairs), terms=False))
        self.assertEqual([e['word'] for e in result['entries']], [f'例词{i}' for i in range(300)])
        self.assertEqual([p['typed'] for p in result['learned']], [f'写法{i}' for i in range(100)])
        for malformed in (None, [], {'entries': '词', 'learned': False}):
            self.assertEqual(session_dictionary(dict(dictionary=malformed, terms=['旧词'])),
                             dict(entries=[], learned=[]))

    async def test_start_frame_byte_limit(self):
        for size in (32768, 32769):
            ws = await self.connect(self.token())
            await ws.receive_json()
            frame = json.dumps(dict(type='start', title='例'*1000), ensure_ascii=False)
            await ws.send_str(frame + ' '*(size - len(frame.encode())))
            if size == 32768:
                await ws.send_json({'type':'end'})
                self.assertEqual((await ws.receive_json())['type'], 'final')
            else:
                self.assertEqual((await ws.receive_json())['code'], 'bad_audio')
            await ws.close()

    async def test_mixed_segments(self):
        def box(kind, body):
            return struct.pack('>I', len(body)+8) + kind + body
        m4a = box(b'ftyp', b'M4A '+bytes(4)) + box(b'moov', box(b'mvhd', bytes(12)+struct.pack('>II', 1000, 1500)))
        with patch.object(self.service.engine, 'transcribe', return_value='ok') as transcribe:
            ws = await self.connect(self.token())
            await ws.receive_json()
            await ws.send_json(dict(type='start', format='m4a'))
            for seq, audio in enumerate([m4a, wav(), m4a]):
                await self.send(ws, seq, audio)
                self.assertEqual((await ws.receive_json())['text'], 'ok')
            await ws.send_json({'type':'end'})
            self.assertEqual((await ws.receive_json())['text'], 'ok ok ok')
            await ws.close()
            self.assertEqual([call.args[1] for call in transcribe.call_args_list],
                             ['audio/mp4', 'audio/wav', 'audio/mp4'])
            await self.wait_reports(1)
            self.assertEqual(self.reports[0]['seconds'], 4)

    async def test_three_segments(self):
        ws = await self.start()
        for i in range(3):
            await self.send(ws,i,wav(i+1))
        await ws.send_json({'type':'end'})
        messages = [await ws.receive_json() for _ in range(5)]
        self.assertEqual(sorted(m['seq'] for m in messages[:3]),[0,1,2])
        self.assertEqual(messages[3]['text'],'word1 word2 word3')
        self.assertEqual(messages[4],dict(type='tidy',text='done',fixes=[],seconds=messages[4]['seconds']))
        await ws.close()
        await self.wait_reports(1)
        self.assertEqual(self.reports[0]['seconds'],3)

    async def wait_reports(self,n):
        async with asyncio.timeout(3):
            while len(self.reports)<n:
                await asyncio.sleep(.01)

    async def test_retry_cancel(self):
        self.ack = False
        ws = await self.start()
        await self.send(ws,0,wav())
        await ws.receive_json()
        await ws.send_json({'type':'cancel'})
        await ws.receive()
        await self.wait_reports(1)
        await asyncio.sleep(.05)
        due,attempts = self.service.db.execute('SELECT due,attempts FROM outbox').fetchone()
        self.assertEqual(attempts,1)
        self.assertTrue(8 < due-time.time() <= 10)
        self.ack = True
        with self.service.db:
            self.service.db.execute('UPDATE outbox SET due=0')
        self.service.wake.set()
        await self.wait_reports(2)
        self.assertEqual(self.reports[0],self.reports[1])
        self.assertEqual(self.reports[0]['segments'],1)

    async def test_restart_resumes_outbox(self):
        self.ack = False
        ws = await self.start()
        await self.send(ws,0,wav())
        await ws.receive_json()
        await ws.send_json({'type':'cancel'})
        await ws.receive()
        await self.wait_reports(1)
        await self.client.close()
        restarted = VoiceService(self.state, self.service.issuers, self.service.engine)
        with restarted.db:
            restarted.db.execute('UPDATE outbox SET due=0')
        self.ack = True
        client = TestClient(TestServer(restarted.app))
        await client.start_server()
        self.addAsyncCleanup(client.close)
        await self.wait_reports(2)
        self.assertEqual(self.reports[0],self.reports[1])

    async def test_limits_and_errors(self):
        for claim,code in [('left_s','quota'),('max_rec_s','too_long')]:
            ws = await self.start(**{claim:1})
            await self.send(ws,0,wav())
            await self.send(ws,1,wav())
            self.assertEqual([(await ws.receive_json())['type'] for _ in range(2)],['segment','final'])
            self.assertEqual((await ws.receive_json())['code'],code)
            await ws.close()
        ws = await self.start()
        await self.send(ws,0,b'?')
        self.assertEqual((await ws.receive_json())['code'],'bad_audio')
        await ws.close()
        self.provider_ok = False
        ws = await self.start()
        before = self.calls
        await self.send(ws,0,wav())
        self.assertEqual((await ws.receive_json())['code'],'provider')
        self.assertEqual(self.calls-before,2)
        await ws.close()

    async def test_busy(self):
        sockets = [await self.start() for _ in range(2)]
        third = await self.connect(self.token())
        self.assertEqual((await third.receive_json())['code'],'busy')
        for ws in [third]+sockets:
            await ws.close()

    async def test_parallel_connections_share_pass_budget(self):
        token = self.token(left_s=1)
        first, second = await self.connect(token), await self.connect(token)
        for ws in (first, second):
            self.assertEqual((await ws.receive_json())['left_s'], 1)
            await ws.send_json(dict(type='start',format='wav'))
        await self.send(first,0,wav())
        await first.receive_json()
        await self.send(second,0,wav())
        self.assertEqual((await second.receive_json())['type'],'final')
        self.assertEqual((await second.receive_json())['code'],'quota')
        await first.close()
        await second.close()

    async def test_tidy_failure_keeps_final(self):
        with patch.object(self.service.engine,'tidy_result',side_effect=ValueError):
            ws = await self.start()
            await self.send(ws,0,wav())
            await ws.send_json({'type':'end'})
            self.assertEqual([(await ws.receive_json())['type'] for _ in range(3)],
                             ['segment','final','tidy_failed'])
            await ws.close()

    async def test_tidy_in_another_language_keeps_final(self):
        self.transcripts = {1: 'Please run the tests again and tell me what failed this time'}
        for reply, kinds in [({'text': '请再跑一遍测试，然后告诉我这次哪里失败了', 'fixes': []},
                              ['segment', 'final', 'tidy_failed']),
                             ({'text': 'Please run the tests again, and tell me what failed this time.',
                               'fixes': []}, ['segment', 'final', 'tidy'])]:
            with self.subTest(reply=reply['text'][:8]):
                self.text_reply = reply
                ws = await self.start()
                await self.send(ws, 0, wav())
                await ws.send_json({'type': 'end'})
                self.assertEqual([(await ws.receive_json())['type'] for _ in range(3)], kinds)
                await ws.close()

    async def test_hint_is_only_the_word_list(self):
        self.transcripts = {1: 'Open the settings page.', 2: 'Then the phone.'}
        ws = await self.start(tidy=False, fields=dict(title='语音转写排查', existing='已经写好的字'))
        for seq in range(2):
            await self.send(ws, seq, wav(seq + 1))
            await ws.receive_json()
        await ws.send_json({'type': 'end'})
        await ws.receive_json()
        await ws.close()
        self.assertEqual(len(self.prompts), 2)
        for hint in self.prompts:
            self.assertIn('Codex', hint)
            for sentence in ('可能出现的词', '对话标题', '前文', '语音转写排查', '已经写好的字', 'settings page', '：', '。'):
                self.assertNotIn(sentence, hint)

    async def test_dots_alone_are_no_words(self):
        self.transcripts = {1: '…', 2: 'word'}
        ws = await self.start(tidy=False)
        for seq in range(2):
            await self.send(ws, seq, wav(seq + 1))
        await ws.send_json({'type': 'end'})
        segments = sorted([await ws.receive_json(), await ws.receive_json()], key=lambda m: m['seq'])
        self.assertEqual([s['text'] for s in segments], ['', 'word'])
        self.assertEqual((await ws.receive_json())['text'], 'word')
        await ws.close()

    async def test_resume_carries_on_after_earlier_segments(self):
        ws = await self.connect(self.token(max_rec_s=60))
        self.assertEqual((await ws.receive_json())['resume'], 1)
        await ws.send_json(dict(type='start', format='wav'))
        await ws.send_json(dict(type='resume', parts=['Part one. ', 'Part two'], seconds=40.5))
        await self.send(ws, 2, wav(2))
        await ws.send_json({'type': 'end'})
        segment = await ws.receive_json()
        self.assertEqual((segment['seq'], segment['text']), (2, 'word2'))
        final = await ws.receive_json()
        self.assertEqual((final['type'], final['text']), ('final', 'Part one. Part two word2'))
        await ws.close()
        self.assertEqual(self.calls, 1)  # the earlier parts are not transcribed again
        await self.wait_reports(1)
        self.assertEqual((self.reports[0]['seconds'], self.reports[0]['segments']), (1, 1))
        # The earlier seconds count toward the recording's length.
        ws = await self.connect(self.token(max_rec_s=60))
        await ws.receive_json()
        await ws.send_json(dict(type='start', format='wav'))
        await ws.send_json(dict(type='resume', parts=['Part one.'], seconds=59.5))
        await self.send(ws, 1, wav())
        final = await ws.receive_json()
        self.assertEqual((final['type'], final['text']), ('final', 'Part one.'))
        self.assertEqual((await ws.receive_json())['code'], 'too_long')
        await ws.close()

    async def test_resume_only_once_and_well_formed(self):
        for frames in ([dict(type='resume', parts=['a'], seconds=1), dict(type='resume', parts=['b'], seconds=1)],
                       [dict(type='resume', parts=[], seconds=0)],
                       [dict(type='resume', parts='a', seconds=1)],
                       [dict(type='resume', parts=[3], seconds=1)],
                       [dict(type='resume', parts=['a'*2001], seconds=1)],
                       [dict(type='resume', parts=['a'], seconds=True)],
                       [dict(type='resume', parts=['a'], seconds=301)]):
            with self.subTest(frames=str(frames)[:60]):
                ws = await self.connect(self.token())
                await ws.receive_json()
                await ws.send_json(dict(type='start', format='wav'))
                for frame in frames:
                    await ws.send_json(frame)
                self.assertEqual((await ws.receive_json())['code'], 'bad_audio')
                await ws.close()
        ws = await self.start()
        await self.send(ws, 0, wav())
        await ws.receive_json()
        await ws.send_json(dict(type='resume', parts=['a'], seconds=1))
        self.assertEqual((await ws.receive_json())['code'], 'bad_audio')
        await ws.close()

    async def test_recording_outlives_its_pass(self):
        now = int(time.time())
        ws = await self.connect(self.token(iat=now, exp=now + 2))
        await ws.receive_json()
        await ws.send_json(dict(type='start', format='wav'))
        await asyncio.sleep(max(0, now + 2.3 - time.time()))
        # Another recording starting now does not clear this pass's budget.
        other = await self.start()
        await other.close()
        await self.send(ws, 0, wav())
        self.assertEqual((await ws.receive_json())['type'], 'segment')
        await ws.send_json({'type': 'end'})
        self.assertEqual((await ws.receive_json())['type'], 'final')
        await ws.close()

    def test_durations(self):
        def box(kind,body):
            return struct.pack('>I4s',len(body)+8,kind)+body
        m4a = box(b'ftyp',b'M4A '+bytes(4))+box(b'moov',box(b'mvhd',bytes(12)+struct.pack('>II',1000,1250)))
        self.assertEqual(duration(m4a,'m4a'),1.25)
        self.assertEqual(duration(wav(),'wav'),1)

    def test_iphone_m4a_durations(self):
        # The iPhone's AudioFile writer puts moov first and leaves mvhd at 0 (11-30, seen on Tokyo).
        def box(kind,body):
            return struct.pack('>I4s',len(body)+8,kind)+body
        def iphone(mdhd_ticks, packets, stored=0, rate=16000):
            mvhd = box(b'mvhd',bytes(12)+struct.pack('>II',16000,0)+bytes(80))
            mdhd = box(b'mdhd',bytes(12)+struct.pack('>II',16000,mdhd_ticks)+bytes(4))
            entry = struct.pack('>I4s',36,b'mp4a')+bytes(6)+struct.pack('>H',1)+bytes(16)+struct.pack('>I',rate<<16)
            stsd = box(b'stsd',bytes(4)+struct.pack('>I',1)+entry)
            stts = box(b'stts',bytes(4)+(struct.pack('>III',1,packets,1024) if packets else struct.pack('>I',0)))
            stsz = box(b'stsz',bytes(4)+struct.pack('>II',0,stored)+bytes(4*stored))
            trak = box(b'trak',box(b'mdia',mdhd+box(b'minf',box(b'stbl',stsd+stts+stsz))))
            return (box(b'ftyp',b'M4A '+bytes(16))+box(b'moov',mvhd+trak+box(b'udta',bytes(8)))
                    +box(b'free',bytes(32))+box(b'mdat',bytes(64)))
        self.assertEqual(duration(iphone(40000,0),'m4a'),2.5)
        self.assertEqual(duration(iphone(0,50),'m4a'),3.2)
        # Nothing but the packet count: 50 AAC packets of 1024 frames at the entry's 16 kHz.
        self.assertEqual(duration(iphone(0,0,stored=50),'m4a'),3.2)
        self.assertEqual(duration(iphone(0,0,stored=50,rate=0),'m4a'),3.2)
        with self.assertRaises(Exception):
            duration(iphone(0,0),'m4a')

    def test_repair_iphone_m4a(self):
        broken = iphone_m4a(56)
        fixed = repair_m4a(broken)
        self.assertEqual(len(fixed), len(broken))
        at = fixed.find(b'stts')
        self.assertEqual(struct.unpack_from('>III', fixed, at+8), (1, 56, 1024))
        for name, offset in ((b'mvhd', 16), (b'mdhd', 16), (b'tkhd', 20)):
            self.assertEqual(struct.unpack_from('>I', fixed, fixed.find(name)+4+offset)[0], 56*1024)
        self.assertEqual(duration(fixed,'m4a'), 56*1024/16000)
        normal = iphone_m4a(56, delta=1024)
        self.assertIs(repair_m4a(normal), normal)
        for junk in (b'', bytes(16), wav(), broken[:200]):
            self.assertEqual(repair_m4a(junk), junk)

    async def test_iphone_m4a_is_repaired_before_transcription(self):
        ws = await self.start()
        await self.send(ws, 0, iphone_m4a(56, marker=2))
        await ws.send_json({'type':'end'})
        messages = [await ws.receive_json() for _ in range(2)]
        self.assertEqual([m['type'] for m in messages], ['segment','final'])
        self.assertEqual(messages[0]['text'], 'word2')
        at = self.uploads[-1].find(b'stts')
        self.assertEqual(struct.unpack_from('>III', self.uploads[-1], at+8), (1, 56, 1024))
        await ws.close()
