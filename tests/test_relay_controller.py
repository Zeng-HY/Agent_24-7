import json
from pathlib import Path
import secrets
import sys
import tempfile
import threading
import time
import types
import unittest
from unittest.mock import patch,Mock
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from relay_identity import Identity,BindingError
from relay_controller import local_action
import relay_desktop as d


class Controller(unittest.TestCase):
    def test_failed_startup_change_keeps_previous_value(self):
        from relay_controller import DesktopController
        c=DesktopController.__new__(DesktopController)
        c.stop=threading.Event();c.action_lock=threading.Lock();c.startup=True;c.shell=Mock()
        with patch.object(d,'set_startup',side_effect=OSError('fixture')):
            c.dispatch('startup')
        self.assertTrue(c.startup)
        c.shell.sync.assert_called()

    def test_a_binding_made_on_the_ip_moves_to_the_domain_and_keeps_its_key(self):
        self.assertEqual(d.current_binding({'origin':'https://8.166.15.235','key':'k','device':'x'}),
                         {'origin':'https://app.pocketagentdesk.com','key':'k','device':'x'})
        self.assertEqual(d.current_binding({'origin':'http://127.0.0.1:9','key':'k'})['origin'],'http://127.0.0.1:9')
        self.assertIsNone(d.current_binding(None))

    def test_local_commands_accept_no_payload_or_remote_navigation(self):
        self.assertEqual(local_action('agentremote-action://check-update'),'check-update')
        for uri in ['https://example.test','agentremote-action://install?url=https://evil.test','agentremote-action://bind/extra','agentremote-action://exit','javascript:alert(1)']:
            self.assertIsNone(local_action(uri))

    def test_expiration_refresh_and_approved_result_survive_retry(self):
        with tempfile.TemporaryDirectory() as temp:
            store=Identity(Path(temp)/'state.db');key=secrets.token_urlsafe(32)
            request=store.start_authorization(key,'test')
            with store.connect() as db:db.execute('UPDATE device_authorizations SET expires=? WHERE id=?',(time.time()-1,request))
            with self.assertRaises(BindingError) as error:store.authorization(request,key)
            self.assertEqual(error.exception.code,'binding_expired')
            fresh=store.start_authorization(key,'test');self.assertNotEqual(fresh,request)
            store.register('test','test-password-long',store.grant('invite'))
            session=store.login('test','test-password-long');device=store.approve(session,fresh)
            with store.connect() as db:db.execute('UPDATE device_authorizations SET expires=? WHERE id=?',(time.time()-1,fresh))
            self.assertEqual(store.start_authorization(key,'test'),fresh)
            self.assertEqual(store.authorization(fresh,key)['device'],device)
            self.assertEqual(store.approve(session,fresh),device)
            with store.connect() as db:self.assertEqual(db.execute('SELECT count(*) FROM devices').fetchone()[0],1)
            with self.assertRaises(BindingError) as error:store.authorization('missing',key)
            self.assertEqual(error.exception.code,'binding_not_found')

    def test_current_user_instance_signals_existing_process(self):
        from relay_instance import Instance
        suffix='-test-'+secrets.token_hex(8);first=Instance(suffix)
        try:
            self.assertTrue(first.primary)
            second=Instance(suffix)
            try:
                self.assertFalse(second.primary);self.assertFalse(second.legacy)
                self.assertEqual(first.event_api.WaitForSingleObject(first.show,1000),0)
            finally:second.close()
        finally:first.close()

    def test_disabled_startup_preference_is_persisted(self):
        with tempfile.TemporaryDirectory() as temp,patch.object(d,'DATA',Path(temp)),patch.object(d,'startup') as startup:
            d.set_startup(False)
            self.assertIs(d.preferences()['startup'],False)
            startup.assert_called_once_with(False)

    def test_manual_selection_requires_real_legacy_folder(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp);old=root/'old';old.mkdir();data=root/'data';data.mkdir()
            with patch.object(d,'DATA',data):
                with self.assertRaises(ValueError):d.select_legacy(old)
                (old/'remote.py').write_text('# placeholder');(old/'remote_config.json').write_text(json.dumps({'token':'test','port':8765}))
                self.assertEqual(d.select_legacy(old)['port'],8765)
                self.assertTrue((data/'pending-migration.json').exists())
                self.assertFalse((data/'remote_config.json').exists())

    def test_tray_status_dot_is_green_only_while_connected(self):
        from relay_controller import DesktopController
        seen=[];views=[(False,'连接中'),(True,'已连接'),(True,'已连接'),(False,'断线重连')]
        dot=lambda image:image.getpixel((42,214))[:3]  # centre of the lower-left status dot
        class Hook(list):
            def __iadd__(self,handler):self.append(handler);return self
        class Icon:
            def __init__(self,name,image,title,menu=None):seen.append(('start',dot(image),title))
            icon=property(None,lambda self,image:seen.append(('dot',dot(image))))
            title=property(None,lambda self,text:seen.append(('title',text)))
            def run(self):pass
            def stop(self):pass
        def start(loop,**options):
            worker=threading.Thread(target=loop,daemon=True);worker.start();worker.join(30)
        window=types.SimpleNamespace(events=types.SimpleNamespace(before_show=Hook(),loaded=Hook(),closing=Hook()),evaluate_js=lambda script:None)
        webview=types.SimpleNamespace(settings={},create_window=lambda *args,**kw:window,start=start)
        pystray=types.SimpleNamespace(Icon=Icon,Menu=lambda *items:items,MenuItem=lambda *args,**kw:args)
        c=DesktopController.__new__(DesktopController)
        for name in ('stop','ui_ready','ui_actions','agent_stop','auth_stop','cancel_download'):setattr(c,name,threading.Event())
        c.ui_ready.set();c.hidden=False;c.binding={};c.instance=types.SimpleNamespace(listen=lambda stop,show:None)
        c.harden_local=c.close_window=c.begin_auth=c.start_agent=lambda *args:None;c.shell=None
        def view():
            online,state=views.pop(0)
            if not views:c.stop.set()
            return {'online':online,'state':state}
        c.view=view
        with patch.dict(sys.modules,{'webview':webview,'pystray':pystray}):c.run()
        lit,dim=(22,136,75),(196,131,0)
        self.assertEqual(seen,[('start',dim,'遥应'),('dot',dim),('title','遥应 · 连接中'),('dot',lit),
            ('title','遥应 · 已连接'),('dot',dim),('title','遥应 · 断线重连')])

    def switching(self,binding,lines):
        from relay_controller import DesktopController
        from relay_agent import LinkLog
        c=DesktopController.__new__(DesktopController)
        c.stop=threading.Event();c.action_lock=threading.Lock()
        c.auth_stop=threading.Event();c.agent_stop=threading.Event()
        c.auth_active=True;c.worker=None;c.detail='';c.step=0;c.page='settings'
        c.shell=Mock();c.begin_auth=Mock();c.binding=dict(binding)
        c.link=LinkLog(lines.append)
        return c

    def test_the_two_site_actions_are_local_commands(self):
        from relay_controller import ACTIONS,SITE_ACTIONS
        self.assertEqual(SITE_ACTIONS,{'site-cn':'cn','site-global':'global'})
        self.assertLessEqual(set(SITE_ACTIONS),ACTIONS)
        self.assertEqual(local_action('agentremote-action://site-cn'),'site-cn')
        self.assertEqual(local_action('agentremote-action://site-global'),'site-global')
        for uri in ('agentremote-action://site-mars','agentremote-action://site-global?origin=https://evil.test','agentremote-action://site-cn/x'):
            self.assertIsNone(local_action(uri))

    def test_switching_site_rebinds_on_the_other_address(self):
        lines=[]
        c=self.switching({'origin':'https://app.pocketagentdesk.com','key':'old-key','device':'d'*32,'pending':'p'*32},lines)
        auth,agent=c.auth_stop,c.agent_stop
        with patch('relay_controller.save') as save:
            c.dispatch('site-global')
        self.assertEqual(sorted(c.binding),['key','origin'])
        self.assertEqual(c.binding['origin'],'https://global.pocketagentdesk.com')
        self.assertNotEqual(c.binding['key'],'old-key');self.assertEqual(len(c.binding['key']),43)
        save.assert_called_once_with(c.binding)
        self.assertTrue(auth.is_set());self.assertTrue(agent.is_set());self.assertFalse(c.auth_active)
        c.shell.clear_account.assert_called_once_with()
        c.begin_auth.assert_called_once_with()
        self.assertEqual(lines,['站点：换到海外（https://global.pocketagentdesk.com）'])
        with patch('relay_controller.save'):
            c.dispatch('site-cn')
        self.assertEqual(c.binding['origin'],'https://app.pocketagentdesk.com')
        self.assertEqual(lines[-1],'站点：换到中国大陆（https://app.pocketagentdesk.com）')
        custom=self.switching({'origin':'http://127.0.0.1:9','key':'old-key'},lines)
        with patch('relay_controller.save'):
            custom.dispatch('site-cn')
        self.assertEqual(custom.binding['origin'],'https://app.pocketagentdesk.com')

    def test_the_site_it_is_already_on_changes_nothing(self):
        lines=[];before={'origin':'https://global.pocketagentdesk.com','key':'old-key','device':'d'*32}
        c=self.switching(before,lines)
        with patch('relay_controller.save') as save:
            c.dispatch('site-global')
        self.assertEqual(c.binding,before)
        save.assert_not_called();c.begin_auth.assert_not_called();c.shell.clear_account.assert_not_called()
        self.assertFalse(c.auth_stop.is_set());self.assertFalse(c.agent_stop.is_set())
        self.assertEqual(lines,[])

    def test_a_connection_that_will_not_stop_keeps_the_old_site(self):
        lines=[];before={'origin':'https://app.pocketagentdesk.com','key':'old-key','device':'d'*32}
        c=self.switching(before,lines)
        c.worker=Mock();c.worker.is_alive.return_value=True
        with patch('relay_controller.save') as save:
            c.dispatch('site-global')
        c.worker.join.assert_called_once_with(timeout=25)
        self.assertEqual(c.binding,before)
        save.assert_not_called();c.begin_auth.assert_not_called()
        self.assertEqual(c.detail,'正在停止连接，请稍后重试。')

    def test_the_status_page_learns_the_site(self):
        from relay_controller import DesktopController
        for origin,site,name in (('https://app.pocketagentdesk.com','cn','中国大陆'),
                                 ('https://global.pocketagentdesk.com','global','海外'),
                                 ('http://127.0.0.1:9',None,'自定义（127.0.0.1:9）')):
            with self.subTest(origin=origin),tempfile.TemporaryDirectory() as temp, \
                 patch('relay_controller.load',return_value={'origin':origin,'key':'k'}),patch('relay_controller.save'), \
                 patch('relay_controller.DATA',Path(temp)),patch('relay_controller.desktop.initialize',return_value={}), \
                 patch('relay_controller.desktop.preferences',return_value={'onboarding_completed':True}):
                view=DesktopController(None).view()
                self.assertEqual((view['site'],view['site_name']),(site,name))

    def test_a_link_from_the_account_page_asks_first_only_when_this_computer_is_bound(self):
        from relay_controller import DesktopController
        c=DesktopController.__new__(DesktopController)
        c.window=Mock();c.dispatch=Mock()
        c.binding={'origin':'https://app.pocketagentdesk.com','key':'k','device':'d'*32}
        c.window.create_confirmation_dialog.return_value=False
        c.account_site('site-global')
        c.window.create_confirmation_dialog.assert_called_once_with('换站','换站后要在新站重新登录，手机也要登录同一个站。确定换到海外吗？')
        c.dispatch.assert_not_called()
        c.window.create_confirmation_dialog.return_value=True
        c.account_site('site-global')
        c.dispatch.assert_called_once_with('site-global')
        c.window.reset_mock();c.dispatch.reset_mock()
        c.binding={'origin':'https://global.pocketagentdesk.com','key':'k'}
        c.account_site('site-cn')
        c.window.create_confirmation_dialog.assert_not_called()
        c.dispatch.assert_called_once_with('site-cn')


class AccountPageSiteLinks(unittest.TestCase):
    """The relay account page may hand back exactly two links: site-cn and site-global (shared contract item 7)."""
    def shell(self,source='https://app.pocketagentdesk.com/account?authorize='+'a'*32):
        import relay_shell
        s=relay_shell.Shell.__new__(relay_shell.Shell)
        s.c=types.SimpleNamespace(binding={'origin':'https://app.pocketagentdesk.com','key':'k'})
        s.remote=types.SimpleNamespace(CoreWebView2=types.SimpleNamespace(Source=source))
        s.ran=[]
        s.begin_invoke=lambda fn:fn()
        s._handle_account_action=s.ran.append
        return s

    def go(self,s,uri):
        args=types.SimpleNamespace(Uri=uri,Cancel=False)
        s._remote_nav(None,args)
        return args.Cancel

    def test_the_two_site_links_run_the_switch_and_everything_else_stays_blocked(self):
        s=self.shell()
        self.assertTrue(self.go(s,'agentremote-action://site-global'))
        self.assertTrue(self.go(s,'agentremote-action://site-cn'))
        self.assertEqual(s.ran,['site-global','site-cn'])
        for uri in ('agentremote-action://rebind','agentremote-action://install','agentremote-action://quit','agentremote-action://next',
                    'agentremote-action://site-global/','agentremote-action://site-global?origin=https://evil.test',
                    'agentremote-action://site-global#x','agentremote-action://SITE-GLOBAL','agentremote-action://site-mars',
                    'http://app.pocketagentdesk.com/account','https://evil.test/',
                    'javascript:alert(1)','file:///C:/fixture.txt'):
            with self.subTest(uri=uri):self.assertTrue(self.go(s,uri))
        for uri in ('https://app.pocketagentdesk.com/account?authorize='+'b'*32,'about:blank'):
            with self.subTest(uri=uri):self.assertFalse(self.go(s,uri))
        self.assertEqual(s.ran,['site-global','site-cn'])

    def test_a_site_link_counts_only_from_a_page_on_the_bound_site(self):
        for source in ('about:blank','https://evil.test/','https://global.pocketagentdesk.com/account'):
            with self.subTest(source=source):
                s=self.shell(source)
                self.assertTrue(self.go(s,'agentremote-action://site-global'))
                self.assertEqual(s.ran,[])

    def test_a_plain_link_to_the_other_sites_account_page_also_switches(self):
        s=self.shell()
        for uri in ('https://global.pocketagentdesk.com/account','https://global.pocketagentdesk.com/account/',
                    'https://global.pocketagentdesk.com/account?from=cn'):
            with self.subTest(uri=uri):self.assertTrue(self.go(s,uri))
        self.assertEqual(s.ran,['site-global']*3)
        for uri in ('https://global.pocketagentdesk.com/','https://global.pocketagentdesk.com/account/login',
                    'http://global.pocketagentdesk.com/account','https://global.pocketagentdesk.com:8443/account',
                    'https://evil.test/account'):
            with self.subTest(uri=uri):self.assertTrue(self.go(s,uri))
        self.assertEqual(s.ran,['site-global']*3)
        g=self.shell('https://global.pocketagentdesk.com/account')
        g.c.binding['origin']='https://global.pocketagentdesk.com'
        self.assertTrue(self.go(g,'https://app.pocketagentdesk.com/account'))
        self.assertEqual(g.ran,['site-cn'])
        e=self.shell('https://evil.test/')
        self.assertTrue(self.go(e,'https://global.pocketagentdesk.com/account'))
        self.assertEqual(e.ran,[])

    def test_the_link_runs_the_controller_off_the_window_thread(self):
        import relay_shell
        s=relay_shell.Shell.__new__(relay_shell.Shell)
        seen=[];done=threading.Event()
        def account_site(action):
            seen.append((action,threading.current_thread() is threading.main_thread()));done.set()
        s.c=types.SimpleNamespace(account_site=account_site)
        s._handle_account_action('site-cn')
        self.assertTrue(done.wait(5))
        self.assertEqual(seen,[('site-cn',False)])

    def test_after_a_switch_the_login_page_fit_follows_the_new_site(self):
        import relay_shell
        s=relay_shell.Shell.__new__(relay_shell.Shell)
        s.c=types.SimpleNamespace(binding={'origin':'https://global.pocketagentdesk.com','key':'k'})
        core=Mock();s.remote=types.SimpleNamespace(CoreWebView2=core)
        core.Source='https://app.pocketagentdesk.com/account?authorize='+'a'*32
        s.fit_login(None,None)
        core.ExecuteScriptAsync.assert_not_called()
        core.Source='https://global.pocketagentdesk.com/account?authorize='+'a'*32
        s.fit_login(None,None)
        core.ExecuteScriptAsync.assert_called_once()
