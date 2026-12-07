"""The account page's site line (shared contract item 6) and, after 账号或密码错误, the line and button that lead to the
other site (item 7). A real relay of each site on a loopback port behind a browser route, as in test_relay_v2_ui.py;
the switch links are only read, never followed (they lead to a real site, or to the desktop's agentremote-action://)."""
import asyncio
import contextlib
import http.client
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from urllib.parse import urlsplit
from aiohttp import web
from playwright.sync_api import sync_playwright

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from relay_identity import Identity
from relay_service import Service


class Mail:
    ready=True
    def __init__(self):self.sent=[]
    def send(self,*args):self.sent.append(args)


@contextlib.contextmanager
def relay(site):
    """A relay of this site with the account alice (password-for-alice); yields its loopback port."""
    with tempfile.TemporaryDirectory() as temp:
        store=Identity(Path(temp)/'state.db')
        store.register('alice','password-for-alice',store.grant('invite'))
        service=Service('https://relay.test',store,Mail(),site=site)
        loop=asyncio.new_event_loop();runner=web.AppRunner(service.app,access_log=None)
        async def start():
            await runner.setup();tcp=web.TCPSite(runner,'127.0.0.1',0);await tcp.start()
            return tcp._server.sockets[0].getsockname()[1]
        thread=threading.Thread(target=loop.run_forever,daemon=True);thread.start()
        try:
            yield asyncio.run_coroutine_threadsafe(start(),loop).result()
        finally:
            asyncio.run_coroutine_threadsafe(runner.cleanup(),loop).result()
            loop.call_soon_threadsafe(loop.stop);thread.join();loop.close()


class OtherSite(unittest.TestCase):
    def open(self,browser,port,query='',routes=()):
        page=browser.new_context(viewport={'width':390,'height':844}).new_page();errors=[]
        page.on('pageerror',lambda e:errors.append(str(e)))
        def forward(route):
            request=route.request;p=urlsplit(request.url)
            headers=request.all_headers();headers['Host']='relay.test'
            conn=http.client.HTTPConnection('127.0.0.1',port,timeout=10)
            conn.request(request.method,p.path+('?'+p.query if p.query else ''),body=request.post_data_buffer,headers=headers)
            response=conn.getresponse()
            route.fulfill(status=response.status,headers={k:v for k,v in response.getheaders() if k.lower() not in ('connection','content-length')},body=response.read())
            conn.close()
        page.route('https://relay.test/**',forward)
        for url,handler in routes:page.route(url,handler)
        page.goto('https://relay.test/account'+query);page.locator('#name').wait_for(state='visible')
        return page,errors

    def sign_in(self,page,password):
        page.locator('#name').fill('alice');page.locator('#password').fill(password);page.locator('#submit').click()

    def hint(self,page):
        button=page.locator('#otherSiteButton')
        return page.locator('#otherSiteText').inner_text(),button.inner_text(),button.get_attribute('href')

    def site_line(self,page):
        return page.locator('#siteLine').inner_text(),page.locator('#siteSwitch').get_attribute('href')

    def test_cn_points_to_global_in_a_browser_and_the_hint_goes_away_again(self):
        with relay('cn') as port,sync_playwright() as pw:
            browser=pw.chromium.launch(channel='chrome',headless=True)
            page,errors=self.open(browser,port)
            self.assertEqual(self.site_line(page),('当前：中国大陆站 · 换到海外站','https://global.pocketagentdesk.com/account'))
            self.assertTrue(page.locator('#otherSite').is_hidden())
            self.sign_in(page,'not-the-password');page.locator('#otherSite').wait_for(state='visible')
            self.assertEqual(page.locator('#message').inner_text(),'账号或密码错误')
            self.assertEqual(self.hint(page),('这个邮箱可能是在海外站注册的。','换到海外站登录','https://global.pocketagentdesk.com/account'))
            self.assertEqual([page.locator(s).get_attribute('target') for s in ('#siteSwitch','#otherSiteButton')],[None,None])  # same window
            page.set_viewport_size({'width':320,'height':568})
            self.assertLessEqual(page.evaluate('document.documentElement.scrollWidth'),320)
            page.locator('#mode').click()  # 创建账号: the hint goes, the site line stays
            self.assertTrue(page.locator('#otherSite').is_hidden());self.assertTrue(page.locator('#siteLine').is_visible())
            page.locator('#mode').click();page.locator('#forgot').click()  # 忘记密码: no site line
            self.assertTrue(page.locator('#siteLine').is_hidden())
            page.locator('#mode').click();self.assertTrue(page.locator('#siteLine').is_visible())  # 返回登录
            self.sign_in(page,'not-the-password');page.locator('#otherSite').wait_for(state='visible')
            self.sign_in(page,'password-for-alice');page.locator('#signed').wait_for(state='visible')
            self.assertTrue(page.locator('#otherSite').is_hidden());self.assertTrue(page.locator('#siteLine').is_hidden())
            self.assertEqual(errors,[])
            browser.close()

    def test_global_points_to_cn_and_in_the_desktop_binding_window_asks_it_to_switch(self):
        with relay('global') as port,sync_playwright() as pw:
            browser=pw.chromium.launch(channel='chrome',headless=True)
            page,errors=self.open(browser,port,'?authorize='+'c'*32)
            self.assertEqual(self.site_line(page),('当前：海外站 · 换到中国大陆站','agentremote-action://site-cn'))
            self.sign_in(page,'not-the-password');page.locator('#otherSite').wait_for(state='visible')
            self.assertEqual(self.hint(page),('这个邮箱可能是在中国大陆站注册的。','换到中国大陆站登录','agentremote-action://site-cn'))
            page.goto('https://relay.test/account');page.locator('#name').wait_for(state='visible')  # same window, no authorize
            self.assertEqual(self.site_line(page)[1],'agentremote-action://site-cn')
            page,more=self.open(browser,port,'?choose=1')  # a new browser window; ?choose=1 is a browser's too
            self.assertEqual(self.site_line(page)[1],'https://app.pocketagentdesk.com/account')
            self.sign_in(page,'not-the-password');page.locator('#otherSite').wait_for(state='visible')
            self.assertEqual(self.hint(page)[2],'https://app.pocketagentdesk.com/account')
            self.assertEqual(errors+more,[])
            browser.close()

    def test_only_that_failure_shows_it_and_a_relay_without_site_counts_as_cn(self):
        answer={}
        def old_config(route):route.fulfill(json={'email_enabled':True})  # a relay from before 海外站: no site
        def login(route):route.fulfill(status=answer['status'],json=answer['json'])
        with relay('global') as port,sync_playwright() as pw:
            browser=pw.chromium.launch(channel='chrome',headless=True)
            page,errors=self.open(browser,port,routes=[('https://relay.test/account/config',old_config),('https://relay.test/account/login',login)])
            self.assertEqual(self.site_line(page),('当前：中国大陆站 · 换到海外站','https://global.pocketagentdesk.com/account'))
            for status,body,shown in ((400,{'error':'账号或密码错误'},True),
                                      (429,{'error':'请在 5 秒后重试','code':'rate_limited','retry_after':5},False),
                                      (400,{'error':'请求格式错误'},False),
                                      (400,{'error':'账号或密码错误','code':'bad_login'},True)):
                with self.subTest(status=status,body=body):
                    answer.update(status=status,json=body)
                    self.sign_in(page,'any-password-at-all')
                    page.wait_for_function('text=>document.getElementById("message").textContent===text',arg=body['error'])
                    self.assertEqual(page.locator('#otherSite').is_visible(),shown)
                    if shown:self.assertEqual(self.hint(page)[0],'这个邮箱可能是在海外站注册的。')
            self.assertEqual(errors,[])
            browser.close()


if __name__=='__main__':unittest.main()
