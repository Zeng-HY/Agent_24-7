"""Sidebar undo and device-specific preferences."""
import json
import os
import re
import threading
import time

import app_paths
from console_layout import KEY_RE


def post_undo(h, q, body):
    token = body.get('undo_token')
    if not matches(r'und_[0-9a-f]{16}', token):
        raise ValueError('撤销编号无效')
    store = getattr(h.server, 'console_layout', None)
    if store is None:
        return h._json({'error': '侧栏布局服务还没准备好'}, 503)
    try:
        saved = store.undo(token)
    except OSError:
        return h._json({'error': '保存侧栏布局失败'}, 500)
    h._json(saved)


def matches(pattern, value):
    return isinstance(value, str) and re.fullmatch(pattern, value) is not None


def valid_list(value, limit, valid_item):
    return isinstance(value, list) and len(value) <= limit and all(map(valid_item, value))


TAB_MAX = 600  # a tab is 'side:<app>:<id>' or 'file:<path>', so 32 was too short (12-14 D2 glue)


def valid_tabs(value):
    return isinstance(value, dict) and len(value) <= 200 and all(
        matches(KEY_RE, key) and valid_list(tabs, 10, lambda t: isinstance(t, str) and 1 <= len(t) <= TAB_MAX)
        for key, tabs in value.items())


CHECKS = {
    'left_width': lambda v: type(v) is int and 120 <= v <= 1600,
    'right_width': lambda v: type(v) is int and 120 <= v <= 1600,
    'row_height': lambda v: type(v) is int and 20 <= v <= 80,
    'theme': lambda v: v in ('light', 'dark', 'system'),
    'view': lambda v: matches('[a-z_-]{1,32}', v),
    'collapsed_groups': lambda v: valid_list(v, 100, lambda g: matches('__pinned__|grp_[0-9a-f]{8}', g)),
    'split': lambda v: valid_list(v, 8, lambda k: k is None or matches(KEY_RE, k)),
    'right_tabs': valid_tabs,
}
_lock = threading.Lock()


def device_path(device):
    if not matches('[A-Za-z0-9_-]{1,64}', device):
        raise ValueError('设备编号无效')
    path = app_paths.DATA / 'console-device' / (device + '.json')
    if path.is_reserved():
        raise ValueError('设备编号无效')
    return path


def read_device(path, device):
    try:
        saved = json.loads(path.read_text(encoding='utf8'))
    except (FileNotFoundError, ValueError):  # a damaged file must not block the next write
        saved = None
    if not isinstance(saved, dict) or not isinstance(saved.get('layout'), dict):
        saved = {'layout': {}, 'updated_at': 0}
    return {**saved, 'device': device}


def get_device(h, q, body):
    device = q.get('device')
    h._json(read_device(device_path(device), device))


def post_device(h, q, body):
    device = body.get('device')
    path = device_path(device)
    if device.lower() == 'desktop' and not h._console_local_only():
        return
    changes = body.get('layout')
    if not isinstance(changes, dict):
        raise ValueError('设备布局无效')
    with _lock:
        layout = read_device(path, device)['layout']
        for key, value in changes.items():
            if key not in CHECKS:
                continue
            if value is None:
                layout.pop(key, None)
            elif CHECKS[key](value):
                layout[key] = value
            else:
                raise ValueError(f'布局字段 {key} 无效')
        if len(json.dumps(layout, ensure_ascii=False).encode('utf8')) > 65536:
            raise ValueError('布局太大（最多 64 KB）')
        saved = {'device': device, 'layout': layout, 'updated_at': int(time.time() * 1000)}
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix('.tmp')
        tmp.write_text(json.dumps(saved, ensure_ascii=False), encoding='utf8')
        os.replace(tmp, path)
    h._json(saved)


ROUTES = {
    ('POST', '/api/console/layout/undo'): post_undo,
    ('GET', '/api/console/layout/device'): get_device,
    ('POST', '/api/console/layout/device'): post_device,
}
