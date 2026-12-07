"""海外站 (global) on the relay: --site, /account/config, mail in two languages, the ICP line on cn only, bad_login,
and the scripts that set up and update a relay on a server of its own (install-027.sh, update-027.sh, stage-027.sh)."""
from contextlib import redirect_stderr
from email.message import EmailMessage
from email.utils import formataddr
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest.mock import patch

from aiohttp.test_utils import TestClient, TestServer

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import relay_service  # noqa: E402
from relay_accounts import LoginError  # noqa: E402
from relay_identity import Identity  # noqa: E402
from relay_mail import Mailer  # noqa: E402
from relay_service import Service, site_page  # noqa: E402

RELAY_DIR = ROOT / 'deploy' / 'relay'
URL = 'https://relay.test'
CODE = 'c' * 43
ENGLISH_END = '\n\nValid for 30 minutes. If you did not request this, you can ignore this email.'
CHINESE_END = '\n\n30 分钟内有效。不是你本人操作，忽略即可。'
CHECKS_END = '# 以上只检查，什么都没改；下面开始装'
SITE_HOST = ('check_host=8.166.15.235\n'
             'if [[ -f /etc/agent-relay/site.env ]]; then\n'
             "    check_host=$(sed -n 's/^AR_CHECK_HOST=//p' /etc/agent-relay/site.env | tail -n 1)\n")


class NoMail:
    ready = False


def todays_mail(address, kind, code, pin=''):
    """The message relay_mail.Mailer.send built before 海外站 (23676fc), copied line for line."""
    message=EmailMessage()
    message['From']=formataddr(('遥应','sender@example.test'));message['To']=address
    reset=kind=='reset'
    message['Subject']=(f'验证码 {pin} · ' if pin else '')+('重置密码' if reset else '验证邮箱')+' · 遥应'
    url=URL+'/account#'+('reset=' if reset else 'verify=')+code
    message.set_content((f'验证码：{pin}\n\n' if pin else '')+('或打开链接：' if pin else '打开链接：')+url+'\n\n30 分钟内有效。不是你本人操作，忽略即可。')
    return message


def script(name):
    return (RELAY_DIR / name).read_text(encoding='utf-8')


def load(name):
    spec = importlib.util.spec_from_file_location(name[:-3].replace('-', '_'), RELAY_DIR / name)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class ArgumentTests(unittest.TestCase):
    def test_site_is_cn_unless_told_global(self):
        base = ['--state', 'accounts.sqlite3', '--origin', URL]
        self.assertEqual(relay_service.arguments(base).site, 'cn')
        self.assertEqual(relay_service.arguments(base + ['--site', 'global']).site, 'global')
        self.assertEqual(relay_service.arguments(base + ['--site', 'cn']).site, 'cn')
        for wrong in (['--site', 'eu'], ['--site', 'Global'], ['--site']):
            with self.subTest(wrong=wrong), redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                relay_service.arguments(base + wrong)

    def test_main_hands_the_site_to_the_service(self):
        seen = {}

        class FakeService:
            def __init__(self, origin, store, **options):
                seen.update(options, origin=origin)
                self.app = None

        argv = ['relay_service.py', '--state', 'accounts.sqlite3', '--origin', URL, '--site', 'global']
        with patch.object(sys, 'argv', argv), patch.object(relay_service, 'Service', FakeService), \
                patch.object(relay_service, 'Identity', lambda *args: None), \
                patch.object(relay_service.web, 'run_app', lambda *args, **kwargs: None), \
                patch.object(relay_service.os, 'umask', lambda mask: 0), \
                patch.object(relay_service, 'setup_logging', lambda: None):
            relay_service.main()
        self.assertEqual((seen['origin'], seen['site']), (URL, 'global'))


class MailTests(unittest.TestCase):
    def mailer(self, *site):
        with patch.dict(os.environ, {'AR_SMTP_FROM': 'sender@example.test'}):
            return Mailer(URL, *site)

    def test_cn_mail_is_byte_for_byte_what_it_was(self):
        for site in ((), ('cn',)):
            for kind in ('signup', 'link', 'reset'):
                for pin in ('', '123456'):
                    with self.subTest(site=site, kind=kind, pin=pin):
                        made = self.mailer(*site).compose('someone@example.test', kind, CODE, pin)
                        self.assertEqual(made.as_bytes(), todays_mail('someone@example.test', kind, CODE, pin).as_bytes())

    def test_global_mail_says_it_in_english_first_then_the_same_chinese(self):
        mailer = self.mailer('global')
        verify = mailer.compose('someone@example.test', 'signup', CODE, '123456')
        self.assertEqual(verify['Subject'], 'Verification code 123456 · Verify your email · Teleply / 验证码 123456 · 验证邮箱 · 遥应')
        link = URL + '/account#verify=' + CODE
        self.assertEqual(verify.get_content().rstrip('\n'),
                         'Verification code: 123456\n\nOr open this link: ' + link + ENGLISH_END + '\n\n----\n\n'
                         + '验证码：123456\n\n或打开链接：' + link + CHINESE_END)
        reset = mailer.compose('someone@example.test', 'reset', CODE)
        self.assertEqual(reset['Subject'], 'Reset your password · Teleply / 重置密码 · 遥应')
        link = URL + '/account#reset=' + CODE
        self.assertEqual(reset.get_content().rstrip('\n'),
                         'Open this link: ' + link + ENGLISH_END + '\n\n----\n\n' + '打开链接：' + link + CHINESE_END)
        self.assertEqual(str(verify['From']), 'Teleply <sender@example.test>')  # cn keeps 遥应: the byte-for-byte test

    def test_the_service_mails_from_its_own_site(self):
        with tempfile.TemporaryDirectory() as directory:
            store = Identity(Path(directory) / 'db')
            self.assertEqual(Service(URL, store).mailer.site, 'cn')
            self.assertEqual(Service(URL, store, site='global').mailer.site, 'global')
            fake = NoMail()
            self.assertIs(Service(URL, store, fake, site='global').mailer, fake)


class SiteTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        self.store = Identity(Path(directory) / 'db')
        self.store.register('alice', 'initial-password', self.store.grant('invite'))
        self.clients = {}
        for site in ('cn', 'global'):
            client = TestClient(TestServer(Service(URL, self.store, NoMail(), site=site).app))
            await client.start_server()
            self.addAsyncCleanup(client.close)
            self.clients[site] = client
        self.headers = {'Host': 'relay.test', 'Origin': URL}

    async def get(self, site, path):
        return await self.clients[site].get(path, headers={'Host': 'relay.test'})

    async def test_config_names_the_site(self):
        for site in ('cn', 'global'):
            data = await (await self.get(site, '/account/config')).json()
            self.assertEqual(data['site'], site)
            self.assertEqual(set(data), {'build', 'email_enabled', 'site', 'version'})
        with self.assertRaises(ValueError):
            Service(URL, self.store, NoMail(), site='eu')

    async def test_the_icp_line_shows_on_cn_only(self):
        source = (ROOT / 'relay_account.html').read_bytes()
        self.assertEqual((source.count(b'<!--cn-only-->'), source.count(b'<!--/cn-only-->')), (1, 1))
        version = json.loads((ROOT / 'windows-version.json').read_text())['version'].encode('ascii')
        cn = await (await self.get('cn', '/account')).read()
        self.assertEqual(cn, source.replace(b'<!--cn-only-->', b'').replace(b'<!--/cn-only-->', b'').replace(b'__TELEPLY_VERSION__', version))
        self.assertIn('<a href="https://beian.miit.gov.cn/" target="_blank" rel="noopener">粤ICP备2026170106号</a>'.encode(), cn)
        world = (await (await self.get('global', '/account')).read()).decode()
        for gone in ('beian.miit.gov.cn', 'ICP', 'cn-only'):
            self.assertNotIn(gone, world)
        self.assertIn('rel="noopener">隐私政策</a></footer>', world)
        for path in ('/account/ui.js', '/account/ui.css'):
            self.assertEqual(await (await self.get('cn', path)).read(), await (await self.get('global', path)).read())
        self.assertEqual(site_page(b'a<!--cn-only-->b<!--/cn-only-->c', 'cn'), b'abc')
        self.assertEqual(site_page(b'a<!--cn-only-->b<!--/cn-only-->c', 'global'), b'ac')
        self.assertEqual(site_page(b'no marks', 'global'), b'no marks')

    async def test_only_a_wrong_name_or_password_says_bad_login(self):
        client = self.clients['cn']
        for name, password in (('alice', 'not-the-password'), ('nobody', 'not-the-password'), ('alice', 'short')):
            with self.subTest(name=name, password=password):
                response = await client.post('/account/login', headers=self.headers, json={'name': name, 'password': password})
                self.assertEqual((response.status, await response.json()), (400, {'error': '账号或密码错误', 'code': 'bad_login'}))
        response = await client.post('/account/login', headers={**self.headers, 'Content-Type': 'application/json'}, data=b'not json')
        self.assertEqual((response.status, await response.json()), (400, {'error': '请求格式错误'}))
        response = await client.post('/account/register', headers=self.headers, json={'email': 'someone@example.test', 'password': 'long-enough-password'})
        self.assertEqual((response.status, await response.json()), (400, {'error': '邮箱服务暂未启用'}))
        response = await client.post('/account/login', headers=self.headers, json={'name': 'alice', 'password': 'initial-password'})
        self.assertEqual((response.status, await response.json()), (200, {'ok': True}))
        with self.assertRaises(LoginError) as caught:
            self.store.login('alice', 'not-the-password')
        self.assertIsInstance(caught.exception, ValueError)
        self.assertEqual((str(caught.exception), caught.exception.code), ('账号或密码错误', 'bad_login'))


def test_install_refuses_before_it_changes_anything():
    checks, found, _ = script('install-027.sh').partition('\n' + CHECKS_END + '\n')
    assert found, 'install-027.sh: the line that ends the checks is missing'
    for guard in ("[[ $(id -u) -eq 0 ]] || { echo '用 sudo 运行'; exit 1; }",
                  '[[ $site == cn || $site == global ]] || {',
                  '[[ $origin =~ ^https://[a-z0-9][a-z0-9.-]*$ ]] || {',
                  'for taken in /opt/agent-relay-027 /var/lib/agent-relay/accounts.sqlite3 ',
                  "if [[ -n $(ss -Hlnt 'sport = :18771') ]]; then"):
        assert guard in checks, guard
    changing = re.findall(r'(?m)^[ \t]*(useradd|install|systemctl|apt-get|python3|rm|mkdir|chmod|chown|cp|mv|cat|printf|tee|caddy|curl)\b', checks)
    assert not changing, f'install-027.sh changes the server before its checks end: {changing}'


def test_install_puts_in_the_same_files_as_update():
    pattern = r'(?m)^files=\(([^)]*)\)'
    assert re.search(pattern, script('install-027.sh'))[1].split() == re.search(pattern, script('update-027.sh'))[1].split()


def test_install_starts_the_relay_like_the_mainland_unit_plus_its_site():
    unit = re.search(r'(?m)^ExecStart=(.+)$', script('agent-relay-027.service'))[1]
    text = script('install-027.sh')
    assert re.search(r'(?m)^ExecStart=$', text)
    assert re.findall(r'(?m)^ExecStart=(.+)$', text) == [unit.replace('--origin https://8.166.15.235', '--origin $origin --site $site')]
    assert 'cat > /etc/systemd/system/agent-relay-027.service.d/site.conf <<EOF' in text
    assert "printf 'AR_CHECK_HOST=%s\\n' \"$host\" > /etc/agent-relay/site.env" in text
    assert '-H "Host: $host" http://127.0.0.1:18771/account' in text


def test_install_proxies_like_the_mainland_app_domain():
    def block(text, name):
        start = text.index(name + ' {\n')
        return [line.strip() for line in text[start:text.index('\n}', start)].splitlines()][1:]
    domain = load('switch-domain.py')
    assert 'reverse_proxy 127.0.0.1:18771 {' in block(domain.SITES, domain.APP)
    assert block(script('install-027.sh'), '$host') == block(domain.SITES, domain.APP)


def test_update_and_stage_ask_for_the_host_named_in_site_env():
    for name, first_change in (('update-027.sh', 'files=('), ('stage-027.sh', 'install -d')):
        text = script(name)
        assert SITE_HOST in text, name
        assert text.index(SITE_HOST) < text.index(first_change), name
        assert '-H "Host: $check_host" http://127.0.0.1:18771/account' in text, name
        assert "'Host: 8.166.15.235'" not in text, name


def test_the_package_carries_install_and_its_steps():
    assert 'install-027.sh' in load('pack-027.py').DEPLOY
    readme = script('README-027.md')
    assert 'install-027.sh --site global --origin https://global.pocketagentdesk.com' in readme
    assert readme.index('## 海外站（东京）安装') < readme.index('## 电脑与手机')


if __name__ == '__main__':
    unittest.main()
