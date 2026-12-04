"""Request targets passed between the relay and a computer, shared by both sides.

Kept apart from relay_service (the relay server) so the desktop app's link (relay_agent) can use it without loading
the server and its dependencies: the Windows build leaves the server's crypto library out, and on 12-04 importing
relay_service from the desktop made dev.67 stop at startup (「启动未完成，请检查运行环境。」).
"""
from urllib.parse import urlsplit, parse_qsl, urlencode


def clean_target(value):
    p=urlsplit(value)
    if not value.startswith('/') or value.startswith('//') or p.netloc or p.scheme or '\\' in value or '\r' in value or '\n' in value:
        raise ValueError('无效请求地址')
    query=urlencode([(k,v) for k,v in parse_qsl(p.query,keep_blank_values=True) if k!='t'])
    return p.path+('?' +query if query else '')
