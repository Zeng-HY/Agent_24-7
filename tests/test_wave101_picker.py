"""Wave 101 picker tests: @ provisional first paint, / immediate local list, skillRef & Chinese/hyphen lookup."""
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import pytest
from playwright.sync_api import expect

from composer_references import References
from motion_check import fake_chat
from test_page_load import Scene
from test_reading_tools import edge


HOLD_FETCH_INIT = """(() => {
  const realFetch = window.fetch.bind(window);
  window.__held = [];
  window.__holdRules = [];
  window.__fetchTimes = [];
  window.fetch = function(input, init) {
    const url = typeof input === 'string' ? input : (input && input.url) || '';
    window.__fetchTimes.push({url, t: performance.now()});
    const rule = window.__holdRules.find(r => url.includes(r.match));
    if (rule) {
      let release;
      const promise = new Promise((resolve, reject) => {
        release = (override) => {
          if (override && override.reject) {
            reject(new Error(override.reject));
          } else if (override && 'json' in override) {
            resolve(new Response(JSON.stringify(override.json), {
              status: override.status || 200,
              headers: {'Content-Type': 'application/json'}
            }));
          } else {
            realFetch(input, init).then(resolve, reject);
          }
        };
      });
      window.__held.push({url, t: performance.now(), release});
      return promise;
    }
    return realFetch(input, init);
  };
})();"""


def chat_item(cid, title, *, app='codex', tier=4, relation='other', rel_kind=None, updated=1700000000000):
    return dict(
        kind='chat', app=app, id=cid, title=title, folder='D:/demo',
        description='D:/demo', updated=updated, last_activity=updated,
        tier=tier, relation=relation, rel_kind=rel_kind, digest_chars=600,
    )


def skill_ref(sid, name, *, app='codex', description='示例技能', scope='个人技能', version='100:200'):
    return dict(
        kind='skill', id=sid, app=app, name=name,
        description=description, scope=scope, version=version,
    )


@pytest.fixture
def desk(edge):
    page = edge.new_page()
    page.add_init_script(HOLD_FETCH_INIT)
    scene = Scene(page)
    page.route('**/api/console/digest?**', lambda r: r.fulfill(json=dict(
        text='目标：离线测试摘要', chars=32000 if 'mode=full' in r.request.url else 600)))
    page.route('**/api/composer/references?**', lambda r: r.fulfill(json=dict(items=[])))
    page.route('**/api/composer/commands?**', lambda r: r.fulfill(json=dict(items=[])))
    try:
        scene.open(console=True)
        scene.enter_chat()
        yield page, scene
        assert scene.errors == []
    finally:
        page.close()


def test_at_provisional_immediate_and_empty_query_no_180ms_wait(desk):
    page, _ = desk
    page.evaluate("""() => {
      const now = Date.now();
      window.__holdRules.push({match: '/api/composer/references'});
      deskMemory.visit({app: 'codex', id: 'recent-99', title: '最近访问对话', folder: 'D:/recent'});
      convItems.unshift(
        {app: 'codex', id: 'unreadable-1', title: '不可读对话', readable: false, updated: now + 9000},
        {app: 'codex', id: 'group-1', title: '分组节点', group: true, updated: now + 9000},
        {app: 'codex', id: 'archived-1', title: '已归档对话', archived: true, updated: now + 9000},
        {app: 'codex', id: 'new:preview-1', title: '预览草稿', updated: now + 9000},
        {app: 'codex', id: 'parent-1', title: '父对话', folder: 'D:/demo', updated: now + 5000,
          children: [{id: 'child-1', title: '嵌套子对话', folder: 'D:/demo', updated: now + 8000}]}
      );
    }""")

    page.evaluate("""() => {
      window.__inputAt = null;
      document.getElementById('cvText').addEventListener('input', () => {
        window.__inputAt = performance.now();
      }, true);
    }""")
    field = page.locator('#cvText')
    field.fill('@')

    # Provisional rows appear immediately while /api/composer/references is still held.
    expect(page.locator('#referenceSuggestions')).to_be_visible()
    rows_text = page.locator('.reference-row').all_text_contents()
    assert rows_text[0].startswith('最近访问对话')
    joined = '\n'.join(rows_text)
    assert '嵌套子对话' in joined
    assert '测试对话 6' not in joined  # current conversation cur (codex:c6) excluded
    assert '不可读对话' not in joined
    assert '分组节点' not in joined
    assert '已归档对话' not in joined
    assert '预览草稿' not in joined
    # Provisional view must not fabricate relation tiers.
    expect(page.locator('.reference-tier')).to_have_count(0)

    # Empty query must fire /api/composer/references immediately without the old 180ms wait.
    assert page.evaluate("window.__held.length") == 1
    delta = page.evaluate("window.__held[0].t - window.__inputAt")
    assert delta < 50, f"empty @ query waited {delta:.1f}ms after input"

    # Non-empty query stays debounced (no immediate extra request) while provisional filters right away.
    field.fill('@最近')
    expect(page.locator('.reference-row')).to_have_count(1)
    expect(page.locator('.reference-row').first).to_contain_text('最近访问对话')
    assert page.evaluate("window.__held.length") == 1
    page.wait_for_function("window.__held.length === 2")


def test_at_real_results_replace_preserve_selection_carry_and_tiers(desk):
    page, _ = desk
    page.evaluate("window.__holdRules.push({match: '/api/composer/references'})")
    field = page.locator('#cvText')
    field.fill('@')
    expect(page.locator('.reference-row').first).to_be_visible()

    # Move selection to the second provisional row and toggle carry mode to full before real results arrive.
    field.press('ArrowDown')
    target_title = page.locator('.reference-row[aria-selected="true"] .reference-row-title').text_content()
    field.press('Tab')
    expect(page.locator('.reference-row[aria-selected="true"] .reference-row-carry')).to_have_text('全文 ⇥')

    # Resolve real server response where target_title (from convItems) lands in tier 4 after a new tier 1 item.
    target_meta = page.evaluate("""title => {
      const hit = convItems.find(c => c.title === title);
      return {app: hit.app, id: hit.id, title: hit.title};
    }""", target_title)
    real_payload = dict(
        items=[
            chat_item('tier1-side', '挂靠侧问', tier=1, relation='child', rel_kind='side_chat'),
            chat_item('tier4-other', '其他较新对话', tier=4, relation='other'),
            chat_item(target_meta['id'], target_meta['title'], app=target_meta['app'], tier=4, relation='other'),
        ],
        tiers=[dict(tier=1, count=1), dict(tier=2, count=0), dict(tier=3, count=0), dict(tier=4, count=2)],
    )
    page.evaluate("payload => window.__held[0].release({json: payload})", real_payload)

    expect(page.locator('.reference-tier')).to_have_text(['挂靠在这条对话下', '其他对话'])
    selected = page.locator('.reference-row[aria-selected="true"]')
    expect(selected.locator('.reference-row-title')).to_have_text(target_meta['title'])
    expect(selected.locator('.reference-row-carry')).to_have_text('全文 ⇥')

    with page.expect_request('**/api/console/digest?**mode=full'):
        field.press('Enter')
    snap = page.evaluate('referencesUI.snapshot()')
    assert len(snap) == 1
    assert (snap[0]['kind'], snap[0]['app'], snap[0]['id'], snap[0]['carry']) == (
        'chat', target_meta['app'], target_meta['id'], 'full',
    )

    # When user has NOT moved selection, real tiered results highlight tier 1 row 0 instead of sticking to tier 4.
    page.evaluate("window.__held.length = 0")
    field.fill('@')
    page.wait_for_function("window.__held.length === 1")
    page.evaluate("payload => window.__held[0].release({json: payload})", real_payload)
    expect(page.locator('.reference-tier')).to_have_text(['挂靠在这条对话下', '其他对话'])
    expect(page.locator('.reference-row').first).to_have_attribute('aria-selected', 'true')
    expect(page.locator('.reference-row').first.locator('.reference-row-title')).to_have_text('挂靠侧问')


def test_at_provisional_selection_satisfies_real_reference_format_and_backend_resolve(desk, tmp_path):
    page, _ = desk
    page.evaluate("""() => {
      window.__holdRules.push({match: '/api/composer/references'});
      deskMemory.visit({app: 'codex', id: 'recent-valid', title: '可验证最近对话', folder: 'D:/proj'});
      deskMemory.visit({app: 'INVALID!', id: 'bad-app', title: '非法助手', folder: 'D:/proj'});
    }""")
    field = page.locator('#cvText')
    field.fill('@可验证')
    expect(page.locator('.reference-row')).to_have_count(1)
    field.press('Enter')

    snap = page.evaluate('referencesUI.snapshot()')
    assert len(snap) == 1
    ref = snap[0]
    assert ref['kind'] == 'chat'
    assert ref['app'] == 'codex'
    assert ref['id'] == 'recent-valid'
    assert ref['carry'] == 'smart'
    for forbidden in ('openedAt', '_opened', '_provisional', 'cwd', 'path', 'children', 'match_ranges'):
        assert forbidden not in ref

    # Verify the exact frontend snapshot passes backend References.resolve() without bypassing validation.
    record = tmp_path / 'rollout.jsonl'
    record.write_text('', encoding='utf-8')
    target = {'app': 'codex', 'id': 'c6', 'title': '当前对话', 'cwd': str(tmp_path)}
    source = {'app': 'codex', 'id': 'recent-valid', 'title': '可验证最近对话', 'folder': 'D:/proj', 'path': str(record), 'updated': 1000}
    history = SimpleNamespace(
        catalog=lambda: [target, source],
        conversation=lambda *a: {'messages': [{'role': 'user', 'text': 'hi'}, {'role': 'assistant', 'text': 'hello'}]},
    )
    refs = References(history, tmp_path)
    with patch('composer_references.chats.find', side_effect=lambda app, tid: target if tid == 'c6' else source):
        resolved = refs.resolve('codex', 'c6', snap)
    assert '可验证最近对话' in resolved['prefix']


def test_at_search_no_wrong_ref_ime_cross_session_and_phone_permissions(edge):
    # Desktop checks: stale response race, empty server override, IME, sidechat isolation, newText kinds restriction.
    page = edge.new_page()
    page.add_init_script(HOLD_FETCH_INIT)
    scene = Scene(page)
    page.route('**/api/console/digest?**', lambda r: r.fulfill(json=dict(text='摘要', chars=400)))
    page.route('**/api/chat?app=codex&id=side1&**', lambda r: r.fulfill(
        json=dict(fake_chat('codex', 'side1'), title='示例侧问')))
    page.route('**/api/codex/state?**', lambda r: r.fulfill(json=dict(available=True, pending=[])))
    page.route('**/api/composer/references?**', lambda r: r.fulfill(json=dict(items=[])))
    page.route('**/api/composer/commands?**', lambda r: r.fulfill(json=dict(items=[])))
    try:
        scene.open(console=True)
        scene.enter_chat()
        page.evaluate("window.__holdRules.push({match: '/api/composer/references'})")
        field = page.locator('#cvText')

        # 1. Stale @ response must never overwrite a newer unmatched search @zzz.
        field.fill('@')
        page.wait_for_function("window.__held.length === 1")
        field.fill('@zzz不存在')
        expect(page.locator('#referenceSuggestions')).to_be_hidden()
        page.evaluate("payload => window.__held[0].release({json: payload})", dict(
            items=[chat_item('stale-1', '过期候选', tier=4)], tiers=[dict(tier=4, count=1)],
        ))
        page.wait_for_timeout(50)
        expect(page.locator('#referenceSuggestions')).to_be_hidden()

        # 2. Server empty result clears provisional matches so deleted/unmatched chats cannot be referenced.
        page.evaluate("window.__held.length = 0")
        field.fill('@测试对话2')
        expect(page.locator('.reference-row').first).to_contain_text('测试对话 2')
        page.wait_for_function("window.__held.length === 1")
        page.evaluate("window.__held[0].release({json: {items: [], tiers: []}})")
        expect(page.locator('#referenceSuggestions')).to_be_hidden()

        # 3. IME composition must keep popup closed and block Enter selection until compositionend.
        page.evaluate("window.__held.length = 0")
        field.fill('')
        page.evaluate("""() => {
          const el = document.getElementById('cvText');
          el.focus();
          el.dispatchEvent(new CompositionEvent('compositionstart', {bubbles: true}));
          el.value = '@测试';
          el.setSelectionRange(3, 3);
          el.dispatchEvent(new InputEvent('input', {bubbles: true, isComposing: true}));
          el.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', isComposing: true, bubbles: true, cancelable: true}));
        }""")
        expect(page.locator('#referenceSuggestions')).to_be_hidden()
        assert page.evaluate('referencesUI.snapshot()') == []
        page.evaluate("""() => {
          const el = document.getElementById('cvText');
          el.dispatchEvent(new CompositionEvent('compositionend', {bubbles: true, data: '测试'}));
        }""")
        expect(page.locator('#referenceSuggestions')).to_be_visible()
        field.press('Escape')

        # 4. Cross-session isolation: sidechat excludes itself, includes main chat, and writes only to sidechat draft.
        page.evaluate("window.__held.length = 0")
        page.evaluate("consoleAuxUI.openSideChat({parentConv:{...cur}, sideConv:{app:'codex', id:'side1', title:'示例侧问'}})")
        side_input = page.locator('.cside-composer textarea')
        side_input.wait_for()
        page.evaluate("convItems.unshift({app:'codex', id:'side1', title:'示例侧问', folder:'D:/demo', updated:Date.now() + 9000})")
        side_input.fill('@测试对话6')
        expect(page.locator('.reference-row')).to_have_count(1)
        expect(page.locator('.reference-row').first).to_contain_text('测试对话 6')
        side_input.press('Enter')
        expect(page.locator('.cside-refs .reference-chip')).to_have_count(1)
        expect(page.locator('#referenceChips .reference-chip')).to_have_count(0)
        assert page.evaluate("referencesUI.snapshot(cur)") == []

        # Self-reference exclusion in sidechat.
        side_input.fill('@示例侧问')
        expect(page.locator('#referenceSuggestions')).to_be_hidden()

        # 5. #newText only allows slash (kinds=['slash']); @ must NOT open #referenceSuggestions.
        page.evaluate("window.newChatUI.open()")
        new_input = page.locator('#newText')
        new_input.wait_for()
        new_input.fill('@测试')
        expect(page.locator('#referenceSuggestions')).to_be_hidden()
        assert scene.errors == []
    finally:
        page.close()

    # Phone mode: flat list (no tiers), no rank=relation param.
    phone = edge.new_page()
    phone.add_init_script(HOLD_FETCH_INIT)
    phone_scene = Scene(phone)
    phone.route('**/api/composer/references?**', lambda r: r.fulfill(json=dict(
        items=[chat_item('phone-1', '手机真实结果', tier=1, relation='child', rel_kind='side_chat')],
    )))
    try:
        phone_scene.open(console=False)
        phone.evaluate("openConv({app:'claude',id:'c1',title:'示例对话'})")
        phone.evaluate("window.__holdRules.push({match: '/api/composer/references'})")
        phone.locator('#cvText').fill('@')
        expect(phone.locator('.reference-row').first).to_be_visible()
        expect(phone.locator('.reference-tier')).to_have_count(0)
        phone.wait_for_function("window.__held.length === 1")
        assert 'rank=' not in phone.evaluate("window.__held[0].url")
        phone.evaluate("window.__held[0].release()")
        expect(phone.locator('.reference-row').first).to_contain_text('手机真实结果')
        expect(phone.locator('.reference-tier')).to_have_count(0)
        assert phone_scene.errors == []
    finally:
        phone.close()


def test_slash_registered_commands_immediate_and_merge_preserves_selection(desk):
    page, _ = desk
    page.evaluate("window.__holdRules.push({match: '/api/composer/commands'})")
    field = page.locator('#cvText')
    field.fill('/')

    # Already-registered Teleply commands appear immediately without waiting for backend.
    expect(page.locator('#referenceSuggestions')).to_be_visible()
    expect(page.locator('.reference-tier')).to_have_text(['遥应'])
    for name in ('/switch', '/linked', '/side', '/quote', '/split', '/new'):
        expect(page.locator('.reference-list')).to_contain_text(name)

    # User navigates to /quote while backend commands are still pending.
    for _ in range(10):
        if '/quote' in (page.locator('.reference-row[aria-selected="true"]').first.text_content() or ''):
            break
        field.press('ArrowDown')
    expect(page.locator('.reference-row[aria-selected="true"]')).to_contain_text('/quote')

    # Backend returns agent commands: both sections merge and /quote stays selected.
    page.wait_for_function("window.__held.length === 1")
    page.evaluate("""() => window.__held[0].release({json: {items: [
      {name: 'compact', text: '/compact', title: '压缩上下文', detail: '压成摘要', scope: '内置命令'},
      {name: 'security-review', text: '/security-review', title: '安全审查', detail: '检查安全问题', scope: '内置命令'}
    ]}})""")
    expect(page.locator('.reference-tier')).to_have_text(['遥应', 'Codex 的命令和技能'])
    expect(page.locator('.reference-list')).to_contain_text('/compact')
    expect(page.locator('.reference-row[aria-selected="true"]')).to_contain_text('/quote')

    # Backend failure still keeps local registered commands visible.
    field.fill('')
    page.evaluate("window.__held.length = 0")
    page.evaluate("window.referencesUI.setSlashSource(() => Promise.reject(new Error('offline')))")
    field.fill('/')
    expect(page.locator('.reference-tier')).to_have_text(['遥应'])
    expect(page.locator('.reference-list')).to_contain_text('/quote')


def test_slash_skill_ref_existing_chat_vs_new_chat_and_chinese_hyphen_lookup(desk, tmp_path):
    page, _ = desk
    catalog = [
        dict(name='compact', text='/compact', title='压缩上下文', detail='把较早对话压成摘要', scope='内置命令'),
        dict(name='security-review', text='/security-review', title='安全审查', detail='检查当前改动里的安全问题', scope='内置命令'),
        dict(
            name='write-clear-chinese', text='$write-clear-chinese',
            title='清晰中文写作', detail='把中文改清楚', scope='个人技能',
            skillRef=skill_ref('sk-clear', 'write-clear-chinese', app='codex', description='把中文改清楚', version='111:222'),
        ),
        dict(
            name='中文-审校', text='/中文-审校',
            title='译文审校', detail='检查中文术语与连字符', scope='个人技能',
            skillRef=skill_ref('sk-zh', '中文-审校', app='codex', description='检查中文术语与连字符', version='333:444'),
        ),
        # Cross-app skillRef and malformed skillRef (missing version) must be rejected in existing codex chat.
        dict(
            name='claude-only-skill', text='/claude-only-skill',
            title='Claude 专属', detail='跨助手技能', scope='个人技能',
            skillRef=skill_ref('sk-other', 'claude-only-skill', app='claude', version='555:666'),
        ),
        dict(
            name='broken-skill', text='/broken-skill',
            title='缺版本技能', detail='没有 version', scope='个人技能',
            skillRef=dict(kind='skill', id='sk-bad', app='codex', name='broken-skill'),
        ),
    ]
    page.evaluate("items => referencesUI.setSlashSource(() => Promise.resolve(items))", catalog)

    field = page.locator('#cvText')

    # 1. Existing chat filters out cross-app and malformed skillRef items.
    field.fill('/')
    expect(page.locator('.reference-list')).to_contain_text('write-clear-chinese')
    expect(page.locator('.reference-list')).not_to_contain_text('claude-only-skill')
    expect(page.locator('.reference-list')).not_to_contain_text('broken-skill')

    # 2. Chinese lookup matches both local registered commands and remote skills/commands.
    field.fill('/引用')
    expect(page.locator('.reference-row')).to_have_count(1)
    expect(page.locator('.reference-row').first).to_contain_text('/quote')

    # 3. Hyphen and hyphen-less lookup work for both English and Chinese names.
    field.fill('/securityreview')
    expect(page.locator('.reference-row')).to_have_count(1)
    expect(page.locator('.reference-row').first).to_contain_text('/security-review')

    field.fill('/中文审校')
    expect(page.locator('.reference-row')).to_have_count(1)
    expect(page.locator('.reference-row').first).to_contain_text('/中文-审校')

    # Path-like text must NOT open slash menu.
    field.fill('/usr/bin')
    expect(page.locator('#referenceSuggestions')).to_be_hidden()

    # 4. Selecting a skillRef item in an existing chat attaches a real skill chip instead of plain text!
    field.fill('/clear-chinese')
    expect(page.locator('.reference-row')).to_have_count(1)
    field.press('Enter')
    expect(field).to_have_value('')
    expect(page.locator('#referenceChips .reference-chip')).to_have_count(1)
    expect(page.locator('#referenceChips .reference-chip')).to_contain_text('$write-clear-chinese')
    snap = page.evaluate('referencesUI.snapshot()')
    assert len(snap) == 1
    assert snap[0] == skill_ref('sk-clear', 'write-clear-chinese', app='codex', description='把中文改清楚', version='111:222')

    # 5. Selecting Chinese/hyphen skillRef preserves trailing user text without leaving plain /中文-审校 text.
    page.evaluate("""() => {
      const el = document.getElementById('cvText');
      el.focus();
      el.value = '/中文-审校 请检查这段';
      el.setSelectionRange(6, 6);
      el.dispatchEvent(new Event('input', {bubbles: true}));
    }""")
    expect(page.locator('.reference-row')).to_have_count(1)
    field.press('Enter')
    expect(field).to_have_value('请检查这段')
    expect(page.locator('#referenceChips .reference-chip')).to_have_count(2)
    snap = page.evaluate('referencesUI.snapshot()')
    assert [v['id'] for v in snap] == ['sk-clear', 'sk-zh']

    # Duplicate skillRef pick via / does not add a second copy.
    field.fill('/clear-chinese')
    expect(page.locator('.reference-row')).to_have_count(1)
    field.press('Enter')
    assert len(page.evaluate('referencesUI.snapshot()')) == 2

    # 6. Normal command without skillRef still inserts its text syntax.
    field.fill('/security-review')
    expect(page.locator('.reference-row')).to_have_count(1)
    field.press('Enter')
    expect(field).to_have_value('/security-review ')

    # 7. New conversation (#newText, owner=null) keeps text syntax even when catalog item carries skillRef.
    page.evaluate("window.newChatUI.open()")
    new_input = page.locator('#newText')
    new_input.wait_for()
    new_input.fill('/clear-chinese')
    expect(page.locator('.reference-row')).to_have_count(1)
    new_input.press('Enter')
    expect(new_input).to_have_value('$write-clear-chinese ')
    # Existing chat draft was not touched by new-chat selection.
    assert len(page.evaluate('referencesUI.snapshot(cur)')) == 2

    # 8. Backend References.resolve() accepts a real skillRef captured through the slash path.
    skill_dir = tmp_path / '.codex' / 'skills' / 'clear'
    skill_dir.mkdir(parents=True)
    skill_file = skill_dir / 'SKILL.md'
    skill_file.write_text('---\nname: write-clear-chinese\ndescription: 把中文改清楚\n---\nBody', encoding='utf-8')
    target = {'app': 'codex', 'id': 'c6', 'title': '当前对话', 'cwd': str(tmp_path)}
    refs = References(SimpleNamespace(catalog=lambda: [target]), tmp_path)
    with patch('composer_references.chats.find', return_value=target):
        scanned = refs.search('codex', 'c6', 'skill', 'clear')['items'][0]
        resolved = refs.resolve('codex', 'c6', [scanned])
    assert resolved['native'][0]['name'] == 'write-clear-chinese'
