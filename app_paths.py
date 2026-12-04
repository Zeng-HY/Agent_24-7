"""Program assets are immutable; frozen builds write only to per-user data."""
import os
from pathlib import Path
import subprocess
import sys

ASSETS=Path(getattr(sys,'_MEIPASS',Path(__file__).resolve().parent))
if os.environ.get('AR_DATA_DIR'):
    DATA = Path(os.environ['AR_DATA_DIR']).resolve()
elif sys.platform == 'darwin':
    DATA = Path.home() / 'Library/Application Support/Teleply'
elif getattr(sys, 'frozen', False):
    DATA = Path(os.environ['LOCALAPPDATA']) / 'AgentRemote/Data'
else:
    DATA = ASSETS


def command(mode):
    if getattr(sys,'frozen',False): return [sys.executable,mode]
    if sys.platform == 'darwin': return [sys.executable,str(ASSETS/'relay_desktop.py'),mode]
    return [str(ASSETS/'.venv/Scripts/pythonw.exe'),str(ASSETS/'relay_desktop.py'),mode]


def open_uri(target, opener=None):
    fn = opener or getattr(os, 'startfile', None)
    if fn is not None:
        return fn(target)
    if sys.platform == 'darwin':
        subprocess.Popen(['/usr/bin/open', str(target)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return None
    raise OSError('当前系统不支持打开该链接')
