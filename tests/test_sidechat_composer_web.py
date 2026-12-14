from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from motion_check import fake_chat
from test_composer_picker_web import item
from test_page_load import Scene
from test_pending_cards_web import approval
from test_reading_tools import edge


@pytest.fixture
def panel(edge):
    page = edge.new_page()
    scene = Scene(page)
    posts = []

    def start(main=False, side=False, wall=False, accepted=True):
        def state(route):
            cid = parse_qs(urlsplit(route.request.url).query)['id'][0]
            cards = [dict(approval(), id='approval-' + cid)] if (main if cid == 'c6' else side) else []
            route.fulfill(json=dict(available=True, pending=cards))

        def post(route):
            posts.append(route.request.post_data_json)
            route.fulfill(json=dict(accepted=accepted))

        page.route('**/api/chat?app=codex&id=side1&**', lambda r: r.fulfill(
            json=dict(fake_chat('codex', 'side1'), title='示例侧问')))
        page.route('**/api/codex/state?**', state)
        page.route('**/api/agents/codex/answer', post)
        page.route('**/api/agents/codex/send', post)
        page.route('**/api/composer/references?**', lambda r: r.fulfill(json=dict(items=[item(0)])))
        page.route('**/api/composer/commands?**', lambda r: r.fulfill(json=dict(
            items=[dict(name='review', text='/review', title='检查改动')])))
        scene.open(console=True)
        scene.enter_chat()
        target = dict(app='codex', id='side1', title='示例侧问')
        if wall:
            page.evaluate('c => consoleWall.add(c)', target)
        else:
            page.evaluate('c => consoleAuxUI.openSideChat({parentConv:{...cur}, sideConv:c})', target)
        return page.locator('.cside-composer textarea')

    yield page, start, posts
    page.close()
    assert scene.errors == []


def picker(page, field, text='@'):
    endpoint = 'commands' if text == '/' else 'references'
    with page.expect_request(f'**/api/composer/{endpoint}?**') as req:
        field.fill(text)
    assert parse_qs(urlsplit(req.value.url).query)['id'] == ['side1']
    expect(page.locator('#referenceSuggestions')).to_be_visible()
    page.locator('.reference-row').first.wait_for()


def test_side_at_opens_picker(panel):
    page, start, _ = panel
    field = start()
    picker(page, field)
    field.press('Enter')
    expect(page.locator('.cside-refs .reference-chip')).to_have_count(1)
    expect(page.locator('#referenceChips .reference-chip')).to_have_count(0)


@pytest.mark.parametrize('accepted', [True, False])
def test_side_send_carries_refs(panel, accepted):
    page, start, posts = panel
    field = start(accepted=accepted)
    picker(page, field)
    field.press('Enter')
    chips = page.locator('.cside-refs .reference-chip')
    expect(chips).to_have_count(1)
    field.fill('示例一')
    with page.expect_response('**/api/agents/codex/send'):
        field.press('Enter')
    assert posts[0]['id'] == 'side1'
    assert any(r['kind'] == 'chat' and r['carry'] == 'smart' for r in posts[0]['references'])
    expect(field).to_have_value('' if accepted else '示例一')
    expect(chips).to_have_count(0 if accepted else 1)


def test_side_slash_uses_side_agent(panel):
    page, start, _ = panel
    picker(page, start(), '/')
    popup = page.locator('#referenceSuggestions')
    expect(popup).to_contain_text('/review')
    expect(popup).not_to_contain_text('遥应')
    expect(popup).not_to_contain_text('/side')
    expect(page.locator('.cside-menu')).to_have_count(0)


def test_side_card_digit(panel):
    page, start, posts = panel
    field = start(side=True)
    expect(page.locator('.cside-cards .pc-card')).to_be_visible()
    expect(page.locator('#pendingCards')).to_have_count(0)
    with page.expect_response('**/api/agents/codex/answer'):
        field.press('1')
    assert (posts[0]['id'], posts[0]['option_key']) == ('side1', '1')


def test_main_and_side_cards_separate(panel):
    page, start, posts = panel
    field = start(main=True, side=True)
    side = page.locator('.cside-cards .pc-card')
    expect(side).to_be_visible()
    main = page.locator('#cvText')
    main.press('2')
    with page.expect_response('**/api/agents/codex/answer'):
        main.press('Enter')
    assert [p['pending_id'] for p in posts] == ['approval-c6']
    expect(side).to_be_visible()
    with page.expect_response('**/api/agents/codex/answer'):
        field.press('1')
    assert [p['id'] for p in posts] == ['c6', 'side1']


def test_side_picker_wins_over_card(panel):
    page, start, posts = panel
    field = start(side=True)
    expect(page.locator('.cside-cards .pc-card')).to_be_visible()
    picker(page, field)
    field.press('1')
    expect(field).to_have_value('@1')
    assert not posts


def test_side_enter_sends_when_no_rows(panel):
    page, start, posts = panel
    field = start()
    field.fill('示例二')
    with page.expect_response('**/api/agents/codex/send'):
        field.press('Enter')
    assert [p['text'] for p in posts] == ['示例二']


def test_wall_tile_has_picker_and_cards(panel):
    page, start, _ = panel
    start(side=True, wall=True)
    tile = page.locator('.cw-tile[data-chat="codex:side1"]')
    expect(tile.locator('.pc-card')).to_be_visible()
    picker(page, tile.locator('textarea'))


def test_main_unchanged(panel):
    page, start, _ = panel
    start(main=True)
    expect(page.locator('#pendingCards .pc-card')).to_be_visible()
    page.locator('#cvText').fill('/')
    popup = page.locator('#referenceSuggestions')
    expect(popup).to_contain_text('遥应')
    expect(popup).to_contain_text('/side')
