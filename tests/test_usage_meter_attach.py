from playwright.sync_api import expect

from test_usage_meter_browser import browser, page, select, window


def attach(page):
    select(page, 'codex', dict(context_state='available', percent=15), [window('weekly', '本周', 53)])
    expect(page.locator('#usageMeter .usage-quota')).to_have_text('本周 53%')
    page.evaluate("""() => {
      document.body.insertAdjacentHTML('beforeend',
        '<div class="cside-composer" style="width:600px"><div class="cside-actions"></div></div>');
      reply = {available:true,windows:[{kind:'weekly',name:'本周',used_percent:19}]};
      window.side = usageMeter.attach({app:()=>'claude', runtime:()=>({context_state:'available', percent:12})});
      document.querySelector('.cside-actions').append(side.button);
    }""")
    page.clock.run_for(1100)
    return page.locator('.cside-usage')


def test_attach_shows_its_own_app(page):
    side = attach(page)
    expect(side.locator('.usage-ctx')).to_have_text('12%')
    expect(side.locator('.usage-quota')).to_have_text('本周 19%')
    expect(page.locator('#usageMeter .usage-quota')).to_have_text('本周 53%')
    assert '/api/agents/claude/usage' in page.evaluate('calls')


def test_side_panel_has_no_status_button(page):
    side = attach(page)
    side.click()
    popup = page.locator('.usage-pop')
    expect(popup).to_contain_text('Claude 额度')
    expect(popup.locator('button')).to_have_text(['刷新'])
    expect(page.locator('#usageMeterPop')).to_have_count(0)
    page.keyboard.press('Escape')
    expect(popup).to_have_count(0)
    side.click()
    page.mouse.click(895, 360)
    expect(popup).to_have_count(0)


def test_destroy_removes(page):
    side = attach(page)
    side.click()
    page.evaluate('side.destroy()')
    expect(side).to_have_count(0)
    expect(page.locator('.usage-pop')).to_have_count(0)
    page.evaluate("lastRuntime = {context_state:'available', percent:24}")
    page.clock.run_for(1100)
    expect(page.locator('#usageMeter .usage-ctx')).to_have_text('24%')
