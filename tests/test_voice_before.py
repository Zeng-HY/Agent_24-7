import unittest
from unittest.mock import patch
import voice


class PromptTests(unittest.TestCase):
    def request(self, context, terms, reply='ok'):
        conf = dict(asr_base='https://unused', asr_key='', asr_model='model', terms=[])
        api = voice.Voice({}, None)
        with patch.object(api, '_terms', return_value=list(terms)), patch.object(
                voice.secrets, 'token_hex', return_value='boundary'), patch.object(
                voice, '_post', return_value={'text': reply}) as post:
            text = api.transcribe(b'audio', 'audio/wav', conf, context)
            return post.call_args.args, text

    def test_wire_request_is_the_word_list(self):
        args, _ = self.request({'title': '标题'}, ['甲', '乙'])
        with patch.object(voice.secrets, 'token_hex', return_value='boundary'):
            body, content = voice._multipart(dict(model='model', prompt='甲, 乙'), 'voice.wav', b'audio', 'audio/wav')
        self.assertEqual(args, ('https://unused/audio/transcriptions', '', body, content, 90, '转写'))

    def test_no_title_or_earlier_words_in_the_hint(self):
        # A hint written in one language turns speech in another into it (12-06): whole words from the list only.
        args, _ = self.request({'title': '标题', 'before': '初' + '末'*150}, ['甲'*40]*60)
        prompt = args[2].decode().split('name="prompt"\r\n\r\n')[1].split('\r\n')[0]
        self.assertLessEqual(len(prompt), 400)
        self.assertEqual(prompt, ', '.join(['甲'*40]*9))

    def test_dots_alone_are_no_words(self):
        for reply, text in ((' … ', ''), ('...', ''), ('。', ''), ('好…', '好…'), ('ok.', 'ok.')):
            with self.subTest(reply=reply):
                self.assertEqual(self.request({}, ['甲'], reply)[1], text)
