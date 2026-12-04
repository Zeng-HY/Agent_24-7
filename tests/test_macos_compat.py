"""Host-independent coverage of the macOS backend contract."""
import asyncio
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import AsyncMock, Mock, patch


class MacBackendTests(unittest.TestCase):
    def test_clean_imports_and_default_paths(self):
        # A fresh interpreter catches transitive imports hidden by another test's module cache.
        script = """
import asyncio, ctypes, os, platform, ssl, sys, sysconfig, urllib.request
from pathlib import Path
class BlockWindows:
    def find_spec(self, name, *args):
        if name.startswith(('win32','pywintypes','comtypes','uiautomation','winctl','webview','clr')):
            raise AssertionError(name)
sys.meta_path.insert(0, BlockWindows())
sys.platform = 'darwin'
os.environ.pop('AR_DATA_DIR', None)
import app_paths, remote, machines, archives, codex_apptools, relay_updates, deepseek_control
from agents import registry
assert remote.chats and len(registry.load()) == 4
support = Path.home() / 'Library/Application Support'
assert app_paths.DATA == support / 'Teleply'
assert machines.APPDATA == support
assert deepseek_control.desktop_profile() == support / '@deepseek-ai/dsh-desktop'
assert relay_updates.ALIYUN.endswith('/macos/')
assert registry.get('claude').build_manifest()['capabilities']['send_modes'] == []
import tempfile, json
if hasattr(os, 'startfile'):
    delattr(os, 'startfile')
tmp = tempfile.mkdtemp()
os.environ['AR_DATA_DIR'] = tmp
Path(tmp, 'remote_config.json').write_text(json.dumps({'bind':'127.0.0.1','port':0,'token':'tok','name':'test-mac','voice':False,'roots':[tmp]}))
remote.DATA = Path(tmp); remote.CONFIG_FILE = Path(tmp)/'remote_config.json'; remote.LOG_DIR = Path(tmp)/'logs'
import relay_device
relay_device.private_directory = lambda p: p.mkdir(parents=True, exist_ok=True)
remote.Server.serve_forever = lambda self: None
assert remote.main([]) == 0
"""
        subprocess.run([sys.executable, '-c', script], cwd=Path(__file__).resolve().parents[1],
                       check=True, timeout=30)

    def test_launch_agent_round_trip(self):
        import autostart
        with tempfile.TemporaryDirectory() as temp, patch.object(Path, 'home', return_value=Path(temp)), patch.object(sys, 'platform', 'darwin'):
            autostart.set_launch_agent(True)
            self.assertTrue(autostart.launch_agent_enabled())
            spec = plistlib.loads(autostart.launch_agent_path().read_bytes())
            self.assertEqual(spec['Label'], 'com.pocketagentdesk.teleply')
            self.assertEqual(spec['ProgramArguments'][-1], '--backend-only')
            autostart.set_launch_agent(False)
            self.assertFalse(autostart.launch_agent_enabled())

    def test_agent_detection(self):
        import machines
        from agents import registry
        with tempfile.TemporaryDirectory() as temp, patch.object(sys, 'platform', 'darwin'):
            support = Path(temp) / 'Library/Application Support'
            for name in ('Claude', '@deepseek-ai/dsh-desktop', 'Antigravity'):
                (support / name).mkdir(parents=True)
            with patch.object(machines, 'APPDATA', support), patch('new_conversations.codex_cli', return_value=Path('codex')):
                self.assertTrue(all(a.detect() for a in registry.load()))

    def test_headless_dispatch_closes_instance(self):
        import relay_desktop
        instance = Mock(primary=True)
        with patch.object(sys, 'argv', ['desktop', '--backend-only']), patch('relay_instance.Instance', return_value=instance), patch.object(relay_desktop, 'headless_service', new_callable=AsyncMock, return_value=0) as service:
            self.assertEqual(relay_desktop.main(), 0)
            service.assert_awaited_once()
            instance.close.assert_called_once()

    def test_der_signature_rejects_modified_manifest(self):
        from test_relay_updates import MESSAGE, SIGNATURES, TEST_KEY
        import relay_updates
        with patch.object(sys, 'platform', 'darwin'):
            relay_updates.verify_signature(MESSAGE, SIGNATURES[0], TEST_KEY)
            with self.assertRaises(ValueError):
                relay_updates.verify_signature(MESSAGE + b' ', SIGNATURES[0], TEST_KEY)

    def test_configured_socket_selects_legacy_protocol(self):
        import codex_apptools
        with patch.dict(os.environ, AR_CODEX_DESKTOP_SOCKET='/tmp/test.sock'), patch.object(sys, 'platform', 'darwin'):
            self.assertEqual(codex_apptools.desktop_socket_path(), '/tmp/test.sock')
            self.assertEqual(codex_apptools._list_pipes(), [codex_apptools.LEGACY_PIPE])

    def test_headless_starts_relay_and_reaps_owned_child(self):
        import json
        import relay_desktop
        from unittest.mock import MagicMock

        cfg = dict(port=8765, token='test-token')
        child = Mock()
        child.poll.side_effect = [None, 1, None]
        async def tick(*args):
            args[0].close()
            await asyncio.sleep(0)
            raise TimeoutError
        relay = MagicMock()
        relay.run = AsyncMock()
        with tempfile.TemporaryDirectory() as temp, patch.object(relay_desktop, 'DATA', Path(temp)):
            with patch.object(relay_desktop, 'initialize', return_value=cfg), patch.object(relay_desktop, 'backend', return_value=child), patch('relay_vault.load', return_value=dict(device='test',origin='https://example.test',key='key')), patch('relay_agent.Agent', return_value=relay), patch('asyncio.wait_for', side_effect=tick):
                with self.assertRaisesRegex(RuntimeError, '本机服务已退出'):
                    asyncio.run(relay_desktop.headless_service())
            relay.run.assert_awaited_once()
            child.terminate.assert_called_once()
            self.assertEqual(json.loads((Path(temp)/'backend-status.json').read_text())['state'], 'stopped')

    def test_darwin_commands_require_one_owned_listener(self):
        import deepseek_control
        with patch.object(sys, 'platform', 'darwin'), patch.object(os, 'getuid', return_value=501, create=True), patch.object(subprocess, 'check_output', side_effect=['42', 'p42\nn127.0.0.1:8123\n']) as read:
            self.assertEqual(deepseek_control.discover(), 8123)
            self.assertIn('-u', read.call_args_list[0].args[0])
            self.assertIn('42', read.call_args_list[1].args[0])

    def test_darwin_process_snapshot_and_signal(self):
        import claude_hooks
        row = ' 42  20 alice Wed Dec  2 12:34:56 2026 /bin/zsh'
        with patch.object(sys, 'platform', 'darwin'), patch.object(subprocess, 'check_output', return_value=row), patch.object(os, 'kill') as kill:
            process, = claude_hooks._default_list_processes()
            self.assertEqual((process['pid'], process['ppid'], process['owner'], process['name']), (42, 20, 'alice', 'zsh'))
            self.assertFalse(claude_hooks._default_kill_process(-1))
            self.assertTrue(claude_hooks._default_kill_process(42))
            kill.assert_called_once_with(42, claude_hooks.signal.SIGTERM)

    @unittest.skipUnless(os.name == 'posix', 'requires POSIX flock and Unix sockets')
    def test_secondary_wakes_primary_and_lock_is_reusable(self):
        from relay_instance import MacInstance
        import threading
        import uuid
        suffix = uuid.uuid4().hex
        primary = MacInstance(suffix)
        try:
            self.assertTrue(primary.primary)
            secondary = MacInstance(suffix)
            try:
                self.assertFalse(secondary.primary)
                wake = threading.Event()
                worker = threading.Thread(target=primary.listen, args=(wake, wake.set))
                worker.start()
                try:
                    self.assertTrue(wake.wait(2))
                finally:
                    wake.set()
                    worker.join(2)
            finally:
                secondary.close()
        finally:
            primary.close()
        reopened = MacInstance(suffix)
        try:
            self.assertTrue(reopened.primary)
        finally:
            reopened.close()

    def test_socket_initialize_accepts_fragmented_response(self):
        import json
        import socket
        import struct
        from concurrent.futures import ThreadPoolExecutor
        import codex_control

        client, peer = socket.socketpair()
        def desktop():
            with peer, peer.makefile('rb') as stream:
                peer.settimeout(3)
                size, = struct.unpack('<I', stream.read(4))
                request = json.loads(stream.read(size))
                self.assertEqual(request['method'], 'initialize')
                reply = json.dumps(dict(type='response', requestId=request['requestId'],
                                        resultType='success', result=dict(clientId='test-client'))).encode()
                header = struct.pack('<I', len(reply))
                peer.sendall(header[:2])
                peer.sendall(header[2:] + reply)
        with ThreadPoolExecutor(1) as executor, patch.object(codex_control.DesktopSocket, '_open', return_value=client):
            task = executor.submit(desktop)
            connection = codex_control.DesktopSocket()
            try:
                self.assertEqual(connection.client, 'test-client')
                task.result(timeout=5)
            finally:
                connection.close()
