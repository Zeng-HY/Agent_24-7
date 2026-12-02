import unittest
from unittest.mock import patch
import voice


class PromptTests(unittest.TestCase):
    def request(self, context, terms):
        conf = dict(asr_base='https://unused', asr_key='', asr_model='model', terms=[])
        api = voice.Voice({}, None)
        with patch.object(api, '_terms', return_value=list(terms)), patch.object(
                voice.secrets, 'token_hex', return_value='boundary'), patch.object(
                voice, '_post', return_value={'text': 'ok'}) as post:
            api.transcribe(b'audio', 'audio/wav', conf, context)
            return post.call_args.args

    def test_legacy_wire_request(self):
        args = self.request({'title': '标题'}, ['甲', '乙'])
        with patch.object(voice.secrets, 'token_hex', return_value='boundary'):
            body, content = voice._multipart(dict(model='model', prompt='可能出现的词：甲、乙。对话标题：标题'),
                                             'voice.wav', b'audio', 'audio/wav')
        self.assertEqual(args, ('https://unused/audio/transcriptions', '', body, content, 90, '转写'))

    def test_recent_context_has_priority(self):
        body = self.request({'title':'标题', 'before':'初' + '末'*150}, ['甲'*40]*60)[2].decode()
        prompt = body.split('name="prompt"\r\n\r\n')[1].split('\r\n')[0]
        self.assertLessEqual(len(prompt), 400)
        self.assertTrue(prompt.endswith('。对话标题：标题。前文：' + '末'*150))
        self.assertEqual(prompt.count('甲') % 40, 0)
