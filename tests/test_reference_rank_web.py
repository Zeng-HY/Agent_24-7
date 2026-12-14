import pytest
from playwright.sync_api import expect

from test_page_load import Scene
from test_reading_tools import edge


@pytest.mark.parametrize('console', [True, False])
def test_reference_request(edge, console):
    page = edge.new_page()
    try:
        scene = Scene(page)
        item = dict(kind='chat', app='codex', id='sample', title='示例', updated=0)
        if console:
            item.update(relation='child', rel_kind='side_chat')
        page.route('**/api/composer/references?**', lambda r: r.fulfill(json=dict(items=[item])))
        scene.open(console=console)
        page.evaluate("openConv({app:'claude',id:'c1',title:'示例对话'})")
        with page.expect_request('**/api/composer/references?**') as request:
            page.locator('#cvText').fill('@')
        if console:
            assert 'rank=relation' in request.value.url
            expect(page.locator('.reference-result small').first).to_contain_text('侧问 · ')
            assert page.locator('.reference-result small').first.inner_text().startswith('侧问 · ')
        else:
            assert 'rank=' not in request.value.url
    finally:
        page.close()
