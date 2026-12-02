import asyncio
import json
import secrets
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock, patch

from aiohttp.test_utils import make_mocked_request
import segno

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from relay_controller import DesktopController, DOWNLOAD_URL
from relay_desktop import ApiError
from relay_identity import Identity
from relay_service import Service


def test_device_onboarding_routes(tmp_path):
    store = Identity(tmp_path / 'fixture.db')
    store.register('fixture', 'fixture-password', store.grant('invite'))
    session = store.login('fixture', 'fixture-password')
    owner = store.owner(session)
    key = secrets.token_urlsafe(32)
    device = store.approve(session, store.start_authorization(key, 'Fixture'))
    service = Service.__new__(Service)
    service.origin = 'https://relay.example'
    service.authority = 'relay.example'
    service.store = store
    service.push = SimpleNamespace(available=False, test=AsyncMock(return_value={'ok':True}))

    def request(method, path, credential=key):
        headers = {'Host':service.authority, 'Origin':service.origin,
                   'Authorization':'Bearer '+credential}
        req = make_mocked_request(method, '/device-auth/'+path, headers=headers)
        return asyncio.run(service.guard(req, service.route))

    assert request('GET','onboarding-status','invalid').status == 401
    assert request('POST','test-push','invalid').status == 401
    with store.connect() as db:
        for n, user in enumerate([owner, owner, 'other']):
            db.execute('INSERT INTO push_phones(id,owner,platform,environment,token,label,version,created,refreshed) '
                       'VALUES (?,?,?, ?,?,?,?,?,?)',(str(n),user,'ios','production',str(n),'fixture','1',0,0))
    from relay_push import Push
    delivery = Push.__new__(Push)
    delivery.store = store
    delivery.clock = lambda:0
    delivery.send = AsyncMock(return_value=(200,''))
    with store.connect() as db:
        db.execute("UPDATE push_phones SET refreshed=10 WHERE id='1'")
        db.execute("UPDATE push_phones SET refreshed=20 WHERE id='2'")
    assert asyncio.run(delivery.test(owner,''))['ok']
    phone = delivery.send.await_args.args[0]
    assert (phone['id'],phone['owner']) == ('1',owner)
    status = request('GET','onboarding-status')
    assert json.loads(status.text) == {'phones':2, 'push_available':False}
    assert status.headers['Cache-Control'] == 'no-store'
    disabled = request('POST','test-push')
    assert disabled.status == 409 and json.loads(disabled.text)['code']=='push_unavailable'
    service.push.available = True
    for _ in range(2):
        sent = request('POST','test-push')
        assert json.loads(sent.text) == {'ok':True}
        assert sent.headers['Cache-Control'] == 'no-store'
    service.push.test.assert_awaited_with(owner,'')
    assert request('POST','test-push').status == 429
    with store.connect() as db:
        db.execute('UPDATE devices SET revoked=1 WHERE id=?',(device,))
    assert request('GET','onboarding-status').status == 401


def test_qr_matches_standard_encoder():
    from io import BytesIO
    output = BytesIO()
    segno.make_qr(DOWNLOAD_URL,error='M',mask=0).save(output,kind='svg',scale=8,light='white')
    svg = Path(__file__).resolve().parents[1] / 'desktop_ui/qr-download.svg'
    assert svg.read_bytes().splitlines() == output.getvalue().splitlines()


def test_decode_rendered_svg():
    # The desktop venv is deliberately small. Use an existing imaging Python if available.
    import shutil
    import subprocess
    import pytest
    script = """
import sys
try:
    import fitz, cv2, numpy as np
except ImportError:
    sys.exit(77)
with fitz.open(sys.argv[1]) as doc:
    pix = doc[0].get_pixmap()
    image = np.frombuffer(pix.samples, np.uint8).reshape(pix.height, pix.width, pix.n)
    print(cv2.QRCodeDetector().detectAndDecode(image)[0])
"""
    svg = Path(__file__).resolve().parents[1] / 'desktop_ui/qr-download.svg'
    for executable in dict.fromkeys((sys.executable, shutil.which('python'))):
        if not executable: continue
        result = subprocess.run([executable,'-c',script,str(svg)],capture_output=True,text=True,timeout=30)
        if result.returncode == 77: continue
        assert result.returncode == 0, result.stderr
        assert result.stdout.strip() == 'https://pocketagentdesk.com/download'
        return
    pytest.skip('PyMuPDF and OpenCV are required for independent QR decoding')


def test_guide_replay_skip_clipboard_and_old_relay(tmp_path):
    binding = {'device':'fixture','origin':'https://relay.example','key':'fixture'}
    prefs = {}
    def save(value):
        prefs.update(value)
    with patch('relay_controller.load',return_value=binding), patch('relay_controller.save'), \
         patch('relay_controller.DATA',tmp_path), patch('relay_controller.desktop.initialize',return_value={}), \
         patch('relay_controller.desktop.preferences',return_value=prefs), patch('relay_controller.desktop.save_preferences',side_effect=save):
        with patch('relay_controller.load',return_value=None):
            first = DesktopController(None)
            first.shell = Mock()
            assert first.step == 1
            first.dispatch('skip')
            assert first.step == 0 and prefs['onboarding_completed']
            assert DesktopController(None).step == 0
        prefs.clear()
        c = DesktopController(None)
        c.shell = Mock()
        assert c.step == 0 and prefs['onboarding_completed']
        c.dispatch('onboarding')
        assert c.step == 1
        c.dispatch('next')
        assert c.step == 2
        c.dispatch('next')
        assert c.step == 3
        c.dispatch('back')
        assert c.step == 2
        c.dispatch('next')
        c.dispatch('next')
        assert c.step == 4
        with patch('relay_controller.desktop.api',side_effect=ApiError('404')) as api:
            c.next_scan=float('inf')
            c.refresh_guide()
            import time
            deadline=time.monotonic()+2
            while c.polling and time.monotonic()<deadline:time.sleep(.01)
            api.assert_called_once_with(binding['origin'],'/device-auth/onboarding-status',None,binding['key'])
            assert not c.phones and not c.feedback
        clipboard = Mock()
        c.shell.invoke.side_effect = lambda fn: fn()
        with patch.dict(sys.modules,{'System.Windows.Forms': SimpleNamespace(Clipboard=clipboard)}):
            c.dispatch('copy-link')
        clipboard.SetText.assert_called_once_with(DOWNLOAD_URL)
        c.dispatch('next')
        with patch('relay_controller.desktop.api',side_effect=ApiError('404')):
            c.dispatch('test-push')
            import time
            deadline = time.monotonic()+2
            while not c.feedback and time.monotonic()<deadline: time.sleep(.01)
        assert '我的电脑' in c.feedback
        c.dispatch('skip')
        assert c.step == 0


def test_authorization_advances_only_after_approval(tmp_path):
    import threading
    approved = threading.Event()
    def api(origin,path,data,key):
        if path.endswith('/start'):
            return {'id':'a'*32}
        return {'approved':True,'device':'b'*32}
    with patch('relay_controller.load', return_value=None), patch('relay_controller.save'), \
         patch('relay_controller.DATA',tmp_path), patch('relay_controller.desktop.initialize',return_value={}), \
         patch('relay_controller.desktop.preferences',return_value={}), patch('relay_controller.desktop.api',side_effect=api):
        controller = DesktopController(None)
        controller.shell = Mock()
        controller.start_agent = approved.set
        controller.dispatch('next')
        assert controller.step == 2
        assert approved.wait(5)
        assert controller.step == 3 and controller.binding['device'] == 'b'*32
        controller.shell.load_account.assert_called_once_with(controller.binding['origin']+'/account?authorize='+'a'*32)
