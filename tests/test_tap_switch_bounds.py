"""12-08: the see-through tap switch laid over a button (navigation-ui.js tapTick, for the iPhone tick) covers that
button and nothing more. The 新建对话 and 分叉提问 mic buttons were static, so their switches spread over the whole
composer and a tap on the text box started voice input."""
from pathlib import Path
import sys
import unittest
from playwright.sync_api import sync_playwright
sys.path.insert(0,str(Path(__file__).resolve().parent))
from motion_check import handle,ORIGIN

# switches that are live (shown, taking taps) and reach outside their own button
OUTSIDE="""() => [...document.querySelectorAll('input.tap-tick')].map(sw => {
  const b=sw.parentElement,rb=b.getBoundingClientRect(),rs=sw.getBoundingClientRect(),st=getComputedStyle(sw);
  if(!rb.width||st.visibility==='hidden'||st.pointerEvents==='none')return null;
  const inside=rs.left>=rb.left-.5&&rs.top>=rb.top-.5&&rs.right<=rb.right+.5&&rs.bottom<=rb.bottom+.5;
  return inside?null:(b.id||b.getAttribute('aria-label')||b.className)+' '+[rs.width,rs.height].map(Math.round).join('x')+' over '+[rb.width,rb.height].map(Math.round).join('x');
}).filter(Boolean)"""
SHOWN="sel => getComputedStyle(document.querySelector(sel)).visibility"


class TapSwitchBounds(unittest.TestCase):
    def open(self,pw,engine):
        browser=getattr(pw,engine).launch(**({'channel':'chrome'} if engine=='chromium' else {}))
        page=browser.new_context(viewport={'width':390,'height':844},has_touch=True).new_page()
        page.route(ORIGIN+'/**',handle);page.goto(ORIGIN);page.wait_for_load_state('load')
        page.wait_for_function("window.voiceUI && document.querySelector('#newSheet .mic-btn > input.tap-tick') && document.querySelectorAll('.conv').length>=1")
        page.wait_for_timeout(300)
        return browser,page

    def test_a_tap_on_the_new_chat_text_box_goes_to_the_text_box(self):
        for engine in ['chromium','webkit']:
            with self.subTest(engine=engine),sync_playwright() as pw:
                browser,page=self.open(pw,engine)
                page.locator('button[aria-label="新建对话"]').first.click();page.wait_for_timeout(900)
                page.evaluate("window.micDown=0;document.querySelector('#newSheet .mic-btn').addEventListener('pointerdown',()=>window.micDown++,true)")
                box=page.locator('#newText').bounding_box()
                for x,y in [(.5,.5),(.1,.9),(.9,.9)]:  # the middle, and the bottom corners nearest the bar
                    page.touchscreen.tap(box['x']+box['width']*x,box['y']+box['height']*y);page.wait_for_timeout(300)
                self.assertEqual(page.evaluate('window.micDown'),0)
                self.assertEqual(page.evaluate('document.activeElement.id'),'newText')
                self.assertFalse(page.evaluate("document.querySelector('#newSheet .new-composer').classList.contains('is-recording')"))
                # the mic itself still takes its taps, through its own switch (the iPhone tick)
                self.assertEqual(page.evaluate(SHOWN,'#newSheet .mic-btn > .tap-tick'),'visible')
                mic=page.locator('#newSheet .mic-btn').bounding_box()
                page.touchscreen.tap(mic['x']+mic['width']/2,mic['y']+mic['height']/2);page.wait_for_timeout(300)
                self.assertEqual(page.evaluate('window.micDown'),1)
                browser.close()

    def test_every_live_switch_stays_inside_its_button(self):
        for engine in ['chromium','webkit']:
            with self.subTest(engine=engine),sync_playwright() as pw:
                browser,page=self.open(pw,engine)
                self.assertEqual(page.evaluate(OUTSIDE),[],'start page')
                page.locator('button[aria-label="新建对话"]').first.click();page.wait_for_timeout(900)
                self.assertEqual(page.evaluate(OUTSIDE),[],'新建对话')
                page.evaluate("closeSheet('newSheet')");page.wait_for_timeout(600)
                page.locator('.conv').first.click();page.wait_for_timeout(1500)
                self.assertEqual(page.evaluate(OUTSIDE),[],'conversation')
                page.evaluate("openSheet('forkSheet')");page.wait_for_timeout(900)
                self.assertEqual(page.evaluate(OUTSIDE),[],'分叉提问')
                self.assertEqual(page.evaluate(SHOWN,'#forkSheet .mic-btn > .tap-tick'),'visible')
                browser.close()

    def test_a_button_a_stronger_rule_keeps_static_gets_no_live_switch(self):
        for engine in ['chromium','webkit']:
            with self.subTest(engine=engine),sync_playwright() as pw:
                browser,page=self.open(pw,engine)
                page.locator('button[aria-label="新建对话"]').first.click();page.wait_for_timeout(900)
                page.evaluate("""() => {
                  const s=document.createElement('style');s.textContent='#newSheet .menu-row.test-static{position:static}';document.head.append(s);
                  const b=document.createElement('button');b.className='menu-row test-static';b.textContent='test';
                  document.querySelector('#newSheet .sh-body').append(b);
                }""")
                page.wait_for_function("document.querySelector('#newSheet .test-static > input.tap-tick')")
                page.wait_for_timeout(300)
                self.assertEqual(page.evaluate("getComputedStyle(document.querySelector('#newSheet .test-static')).position"),'static')
                self.assertEqual(page.evaluate(SHOWN,'#newSheet .test-static > .tap-tick'),'hidden')
                self.assertEqual(page.evaluate(OUTSIDE),[])
                browser.close()


if __name__=='__main__':
    unittest.main()
