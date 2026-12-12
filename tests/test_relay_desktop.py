from pathlib import Path
from contextlib import closing
import json
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch,Mock
from types import SimpleNamespace
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import relay_desktop


class DesktopTests(unittest.TestCase):
    def test_failed_manual_migration_restores_existing_destination(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp).resolve();old=root/'old';data=root/'data'
            (old/'attachments').mkdir(parents=True);(data/'attachments').mkdir(parents=True)
            cfg={'port':8765,'token':'disposable-token'}
            (old/'remote_config.json').write_text(json.dumps(cfg))
            (data/'remote_config.json').write_text(json.dumps(cfg))
            (data/'pending-migration.json').write_text(json.dumps({'source':str(old)}))
            (old/'attachments/a.txt').write_text('new');(old/'attachments/b.txt').write_text('fail')
            (data/'attachments/a.txt').write_text('original')
            real=relay_desktop.copy_user_file
            def copy(source,target):
                if source==old/'attachments/b.txt':raise OSError('disposable failure')
                return real(source,target)
            with patch.object(relay_desktop,'DATA',data),patch.object(relay_desktop,'copy_user_file',side_effect=copy),patch.object(relay_desktop,'stop_legacy_backend',return_value=False):
                with self.assertRaises(OSError):relay_desktop.complete_migration(cfg)
            self.assertEqual((data/'attachments/a.txt').read_text(),'original')
            self.assertTrue((old/'attachments/a.txt').exists())
            self.assertTrue((data/'pending-migration.json').exists())

    def test_unknown_listener_is_never_stopped(self):
        with patch('autostart.occupied',return_value=True),patch.object(relay_desktop,'healthy',return_value=False),patch('subprocess.run') as run:
            with self.assertRaises(ValueError):relay_desktop.stop_legacy_backend(Path('C:/test'),{'port':8765,'token':'test'})
            run.assert_not_called()

    def test_only_authenticated_matching_backend_pid_is_stopped(self):
        legacy=Path('C:/test').resolve()
        wmi=Mock();wmi.ExecQuery.return_value=[SimpleNamespace(CommandLine='python "'+str(legacy/'remote.py')+'"')]
        with patch('autostart.occupied',side_effect=[True,False]),patch.object(relay_desktop,'healthy',return_value=True),patch('setup_machine.listener',return_value=42),patch('win32com.client.GetObject',return_value=wmi),patch('subprocess.run') as run:
            self.assertTrue(relay_desktop.stop_legacy_backend(legacy,{'port':8765,'token':'test'}))
            self.assertEqual(run.call_args.args[0],['taskkill','/F','/PID','42'])

    def test_startup_shortcut_roundtrip_is_idempotent_in_disposable_folder(self):
        import win32com.client
        real=win32com.client.Dispatch('WScript.Shell')
        with tempfile.TemporaryDirectory() as temp:
            folder=Path(temp);data=folder/'data';data.mkdir()
            startup=folder/'startup';startup.mkdir()
            legacy=real.CreateShortcut(str(startup/'Agent Remote.lnk'))
            legacy.TargetPath=sys.executable;legacy.Arguments='"C:\\test\\autostart.py"';legacy.Save()
            old_link=startup/'Agent Remote 027.lnk'
            old_link.touch()
            self.assertTrue(relay_desktop.startup_enabled(startup))
            facade=SimpleNamespace(SpecialFolders=lambda name:str(startup),CreateShortcut=real.CreateShortcut)
            with patch.object(relay_desktop,'DATA',data),patch.object(relay_desktop,'command',return_value=[sys.executable,'--tray']):
                relay_desktop.startup(True,shell=facade);relay_desktop.startup(True,shell=facade)
                self.assertEqual(len(list(startup.glob('*.lnk'))),1)
                import pythoncom
                from win32com.shell import shell as win_shell
                link = startup / '遥应.lnk'
                self.assertTrue(link.is_file())
                shortcut = pythoncom.CoCreateInstance(win_shell.CLSID_ShellLink, None,
                                                      pythoncom.CLSCTX_INPROC_SERVER, win_shell.IID_IShellLinkW)
                shortcut.QueryInterface(pythoncom.IID_IPersistFile).Load(str(link))
                self.assertEqual(shortcut.GetArguments(), '--tray')
                self.assertEqual(shortcut.GetShowCmd(), 7)
                self.assertEqual(Path(shortcut.GetWorkingDirectory()).resolve(), data.resolve())
                self.assertTrue((data/'migration-backup/Agent Remote.lnk').exists())
                self.assertFalse(old_link.exists())
                self.assertTrue(relay_desktop.startup_enabled(startup))
                old_link.touch()
                relay_desktop.startup(False,shell=facade)
                self.assertFalse(relay_desktop.startup_enabled(startup))

    def test_legacy_data_migration_preserves_original_and_copies_consistent_database(self):
        with tempfile.TemporaryDirectory() as temp:
            base=Path(temp);old=base/'old';old.mkdir();new=base/'new'
            cfg={'port':8765,'token':'disposable-token'}
            (old/'remote_config.json').write_text(json.dumps(cfg),encoding='utf-8-sig')
            (old/'attachments').mkdir()
            db=sqlite3.connect(old/'attachments/ledger.sqlite')
            db.execute('PRAGMA journal_mode=WAL');db.execute('CREATE TABLE sample(value TEXT)')
            db.execute('INSERT INTO sample VALUES (?)',('kept',));db.commit()
            try:
                with patch.object(relay_desktop,'DATA',new),patch.object(relay_desktop,'detect_legacy',return_value=old),patch.object(relay_desktop,'stop_legacy_backend',return_value=False):
                    self.assertEqual(relay_desktop.initialize(),cfg)
                    self.assertFalse((new/'attachments/ledger.sqlite').exists())
                    self.assertEqual(relay_desktop.complete_migration(cfg),cfg)
                with closing(sqlite3.connect(new/'attachments/ledger.sqlite')) as copied:
                    self.assertEqual(copied.execute('SELECT value FROM sample').fetchone()[0],'kept')
                self.assertTrue((old/'remote_config.json').exists())
                self.assertTrue((new/'migration-backup/remote_config.json').exists())
                self.assertFalse((new/'attachments/ledger.sqlite-wal').exists())
            finally:db.close()


    def test_self_test_finds_every_listed_agent(self):
        with patch.object(sys,'argv',['AgentRemote','--self-test']):
            self.assertEqual(relay_desktop.main(),0)

    def test_the_two_sites_and_the_old_address(self):
        self.assertEqual(relay_desktop.SITES,{'cn':'https://app.pocketagentdesk.com','global':'https://global.pocketagentdesk.com'})
        self.assertEqual(relay_desktop.SITE_NAMES,{'cn':'中国大陆','global':'海外'})
        self.assertEqual(relay_desktop.ORIGIN,relay_desktop.SITES['cn'])
        for origin,site in (('https://app.pocketagentdesk.com','cn'),('https://app.pocketagentdesk.com/','cn'),
                            ('https://global.pocketagentdesk.com','global'),('https://8.166.15.235','cn')):
            with self.subTest(origin=origin):self.assertEqual(relay_desktop.site_of(origin),site)
        for origin in ('http://app.pocketagentdesk.com','https://app.pocketagentdesk.com:8443','https://global.pocketagentdesk.com.evil.test',
                       'https://relay.example','http://127.0.0.1:9','',None):
            with self.subTest(origin=origin):self.assertIsNone(relay_desktop.site_of(origin))

    def test_a_new_install_follows_the_windows_display_language(self):
        def windows(answer):
            def language():
                if isinstance(answer,Exception):raise answer
                return answer
            return SimpleNamespace(windll=SimpleNamespace(kernel32=SimpleNamespace(GetUserDefaultUILanguage=language)))
        for answer,site in ((0x0804,'cn'),(0x0404,'cn'),(0x0C04,'cn'),(0x0409,'global'),(0x0411,'global'),(0x0007,'global'),
                            (OSError('fixture'),'cn')):
            with self.subTest(answer=answer),patch.object(relay_desktop,'ctypes',windows(answer)):
                self.assertEqual(relay_desktop.default_site(),site)
        with patch.object(relay_desktop,'ctypes',SimpleNamespace()):  # no windll at all
            self.assertEqual(relay_desktop.default_site(),'cn')


if __name__=='__main__':unittest.main()
