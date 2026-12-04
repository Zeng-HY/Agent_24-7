"""Read a bounded AX tree for the main Claude process, without prompting for trust."""
import ctypes as c
import re
import json
import os
import subprocess


def window_tree():
    ax = c.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
    cf = c.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    ptr = c.c_void_p

    def bind(lib, name, result, *args):
        fn = getattr(lib, name)
        fn.restype, fn.argtypes = result, args
        return fn

    trusted = bind(ax, "AXIsProcessTrusted", c.c_bool)
    if not trusted():
        return {"status": "accessibility permission unavailable"}
    ps = subprocess.run(["/bin/ps", "-ww", "-U", str(os.getuid()), "-o", "pid=,comm="], capture_output=True,
                        text=True, errors="replace", timeout=10)
    main = re.search(r"^\s*(\d+)\s+/Applications/Claude\.app/Contents/MacOS/Claude$",
                     ps.stdout, re.M)
    if not main:
        return {"status": "Claude main process unavailable"}
    create = bind(ax, "AXUIElementCreateApplication", ptr, c.c_int)
    copy = bind(ax, "AXUIElementCopyAttributeValue", c.c_int, ptr, ptr, c.POINTER(ptr))
    attr_names = bind(ax, "AXUIElementCopyAttributeNames", c.c_int, ptr, c.POINTER(ptr))
    ax_value = bind(ax, "AXValueGetValue", c.c_bool, ptr, c.c_int, ptr)
    string = bind(cf, "CFStringCreateWithCString", ptr, ptr, c.c_char_p, c.c_uint32)
    decode = bind(cf, "CFStringGetCString", c.c_bool, ptr, ptr, c.c_long, c.c_uint32)
    count = bind(cf, "CFArrayGetCount", c.c_long, ptr)
    at = bind(cf, "CFArrayGetValueAtIndex", ptr, ptr, c.c_long)
    release = bind(cf, "CFRelease", None, ptr)
    utf8 = 0x08000100
    keys = {key: string(None, key.encode(), utf8) for key in
            ("AXWindows", "AXChildren", "AXRole", "AXSubrole", "AXPosition", "AXSize")}

    def get(el, key):
        value = ptr()
        return value if copy(el, keys[key], c.byref(value)) == 0 else None

    def short_string(value):
        buf = c.create_string_buffer(128)
        if decode(value, buf, len(buf), utf8):
            return buf.value.decode("utf-8", "replace")
        return ""

    remaining = 300

    def tree(el, depth):
        nonlocal remaining
        remaining -= 1
        node = {}
        for key in ("AXRole", "AXSubrole"):
            value = get(el, key)
            if value:
                role = short_string(value)
                node[key] = role if re.fullmatch(r"AX[A-Za-z]{1,50}", role) else "[custom]"
                release(value)
        names = ptr()
        if attr_names(el, c.byref(names)) == 0:
            for i in range(count(names)):
                key = short_string(at(names, i))
                if key in {"AXIdentifier", "AXDescription"}:
                    node[key] = "[present]"
            release(names)
        frame = []
        for key, kind in (("AXPosition", 1), ("AXSize", 2)):
            value = get(el, key)
            if value:
                pair = (c.c_double * 2)()
                if ax_value(value, kind, pair):
                    frame.extend(pair)
                release(value)
        if len(frame) == 4:
            node["frame"] = frame
        if depth < 12 and remaining:
            node["children"] = children(el, "AXChildren", depth + 1)
        return node

    def children(el, key, depth):
        values = get(el, key)
        if not values:
            return []
        try:
            nodes = []
            for idx in range(count(values)):
                if remaining <= 0:
                    break
                nodes.append(tree(at(values, idx), depth))
            return nodes
        finally:
            release(values)

    app = create(int(main[1]))
    try:
        bind(ax, "AXUIElementSetMessagingTimeout", c.c_int, ptr, c.c_float)(app, 0.3)
        return {"status": "authorized", "windows": children(app, "AXWindows", 0)}
    finally:
        release(app)
        for value in keys.values():
            release(value)


if __name__ == "__main__":
    print(json.dumps(window_tree()))
