import re

import chat_history
import console_layout
import delegations

TREE_KIND = {'side_chat': 'side_chat', 'fork': 'fork', 'manual': 'manual'}
CHILDREN_MAX = 100
SIBLINGS_MAX = 30
NATIVE_PAGE = 100
NOTICE = '关系数据升级失败，已保留旧数据'


def _catalog(h):
    try:
        rows = h.server.history.catalog()
    except chat_history.HistoryError:
        rows = []
    index = {(row['app'], row['id']): row for row in rows}
    for row in rows:
        for child in row.get('children') or ():
            app = child.get('app', row['app'])
            index.setdefault((app, child['id']), {'app': app} | child)
    return index


def _key(pair):
    return ':'.join(pair)


def _display(h, keys, index, apps):
    return console_layout.layout_rows({'pinned': list(map(_key, keys))}, list(index.values()), apps,
                                      getattr(getattr(h.server, 'tasks', None), 'apply_status', None))


def _stored(edge, direction):
    source = edge['source']
    return dict(app=edge[direction + '_app'], id=edge[direction + '_id'],
                source=source, rid=edge['rid'], kind=TREE_KIND.get(source, 'delegated'))


def _parent(server, conv, apps):
    edge = server.delegations.parent_edge(*conv)
    if edge:
        parent = _stored(edge, 'from')
    else:
        meta = server.history._lineage_meta(*conv)
        if not meta.get('parent'):
            return None
        parent = dict(app=conv[0], id=meta['parent'], source='native', rid=None,
                      kind=meta.get('kind') or 'subagent')
    return parent if parent['app'] in apps else None


def _children_of(server, pair, apps, native):
    items = {}
    for edge in server.delegations.child_edges(*pair):
        child = _stored(edge, 'to')
        if child['app'] in apps:
            items[child['app'], child['id']] = child | {'created_at': edge['created_at']}
    try:
        page = server.history.children(*pair, 0, NATIVE_PAGE)
    except chat_history.HistoryError:
        page = {'items': [], 'total': 0}
    for row in page['items']:
        app = row.get('app', pair[0])
        if app in apps:
            key = app, row['id']
            native[key] = row
            items.setdefault(key, dict(app=app, id=row['id'], source='native', rid=None,
                                       kind=row.get('kind') or 'subagent', created_at=row.get('created') or 0))
    return items, len(items) + max(0, page['total'] - len(page['items']))


def _group(server, keys):
    layout = getattr(server, 'console_layout', None)
    if layout is not None:
        groups = layout.get().get('groups', [])
        for key in keys:
            for group in groups:
                if _key(key) in group['items']:
                    return {'id': group['id'], 'name': group['name']}


def get_relations(h, q, body):
    conv = delegations.endpoint(q)
    if h._app_visible(conv[0]) is False:
        return h._json({'error': '没有这个来源'}, 404)
    server = h.server
    apps = set(h._visible_apps())
    index = _catalog(h)
    parent = _parent(server, conv, apps)
    native = {}
    children, total = _children_of(server, conv, apps, native)
    group_keys = [conv]
    siblings, sibling_total = {}, 0
    if parent:
        pair = parent['app'], parent['id']
        group_keys.append(pair)
        siblings, sibling_total = _children_of(server, pair, apps, native)
        if siblings.pop(conv, None) is not None:
            sibling_total -= 1
    keys = dict.fromkeys([*group_keys, *children, *siblings])
    display = _display(h, keys, index, apps)

    def row(key):
        return display.get(_key(key), native.get(key, {}))

    def summary(key):
        return dict(app=key[0], id=key[1], title=row(key).get('title') or '',
                    state='live' if key in index or key in native else 'missing')

    def listing(items, limit):
        result = []
        for key, child in items.items():
            shown = row(key)
            result.append(child | summary(key) | dict(status=shown.get('status') or 'unknown',
                          last_activity=shown.get('updated') or 0, anchor=None, digest=None,
                          has_new_since_parent_send=None))
        result.sort(key=lambda item: (-item['last_activity'], item['app'], item['id']))
        return result[:limit]

    result = dict(conv=summary(conv), parent=parent and parent | summary(pair),
                  children=listing(children, CHILDREN_MAX), children_total=total,
                  siblings=listing(siblings, SIBLINGS_MAX), siblings_total=sibling_total,
                  group=_group(server, group_keys), folder=row(conv).get('cwd') or '',
                  chain_id=None, revision=server.delegations.revision())
    if server.delegations.migration_error:
        result['notice'] = NOTICE
    h._json(result)


def post_link(h, q, body):
    if body.get('kind', 'child') != 'child':
        raise ValueError('暂时只支持挂靠关系')
    if body.get('source', 'manual') != 'manual':
        raise ValueError('关系来源无效')
    parent = delegations.endpoint(body.get('parent'))
    child = delegations.endpoint(body.get('child'))
    if any(h._app_visible(app) is False for app, tid in (parent, child)):
        return h._json({'error': '没有这个来源'}, 404)
    apps = set(h._visible_apps())
    index = _catalog(h)
    for app, tid in (parent, child):
        if (app, tid) not in index:
            return h._json({'error': '找不到这个对话', 'missing': dict(app=app, id=tid)}, 404)
    store = h.server.delegations
    res = store.link(parent, child, 'manual', replace=body.get('replace') is True)
    if res['conflict']:
        current = _stored(res['conflict'], 'from')
        key = current['app'], current['id']
        current['title'] = _display(h, [key], index, apps).get(_key(key), {}).get('title') or ''
        return h._json({'error': '这个对话已经挂在别处', 'code': 'has_parent', 'parent': current}, 409)
    h._json(dict(ok=True, rid=res['rid'], changed=res['changed'], revision=store.revision()))


def post_unlink(h, q, body):
    rid = body.get('rid')
    if not isinstance(rid, str) or not re.fullmatch(r'rel_[0-9a-f]{12}', rid):
        raise ValueError('关系编号无效')
    store = h.server.delegations
    if store.unlink_rid(rid) is None:
        return h._json({'error': '这条关系已经不在了'}, 404)
    h._json(dict(ok=True, revision=store.revision()))


ROUTES = {('GET', '/api/console/relations'): get_relations,
          ('POST', '/api/console/relations/link'): post_link,
          ('POST', '/api/console/relations/unlink'): post_unlink}
