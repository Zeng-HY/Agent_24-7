"""Current-user-only single-instance notification. Carries no commands or secrets."""
import sys
import getpass


class MacInstance:
    def __init__(self, suffix=''):
        import fcntl
        import hashlib
        import os
        import socket
        import stat
        from pathlib import Path
        from app_paths import DATA

        # Keep the socket path below Darwin's sockaddr_un limit even for long home paths.
        directory = Path('/tmp') / f'teleply-{os.getuid()}'
        directory.mkdir(mode=0o700, exist_ok=True)
        info = directory.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise PermissionError('实例目录权限不正确')
        name = hashlib.sha256((str(DATA.resolve()) + suffix).encode()).hexdigest()[:20]
        self.path = directory / (name + '.sock')
        self.lock = (directory / (name + '.lock')).open('ab')
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        self.legacy = self.primary = False
        try:
            try:
                fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                import time
                for _ in range(20):
                    try:
                        self.sock.settimeout(.1)
                        self.sock.sendto(b'show', str(self.path))
                        break
                    except (FileNotFoundError, ConnectionRefusedError):
                        time.sleep(.025)
                return
            self.primary = True
            self.path.unlink(missing_ok=True)
            self.sock.bind(str(self.path))
            self.sock.settimeout(.5)
        except BaseException:
            self.close()
            raise

    def listen(self, stop, callback):
        while not stop.is_set():
            try:
                if self.sock.recv(16) == b'show':
                    callback()
            except TimeoutError:
                continue

    def close(self):
        self.sock.close()
        try:
            if self.primary and not self.lock.closed:
                self.path.unlink(missing_ok=True)
        finally:
            self.lock.close()


class Instance:
    def __new__(cls, suffix=''):
        if sys.platform == 'darwin':
            return MacInstance(suffix)
        return super().__new__(cls)

    def __init__(self,suffix=''):
        import win32api,win32con,win32event,win32security,pywintypes,winerror
        self.event_api=win32event
        token=win32security.OpenProcessToken(win32api.GetCurrentProcess(),win32con.TOKEN_QUERY)
        try:sid=win32security.ConvertSidToStringSid(win32security.GetTokenInformation(token,win32security.TokenUser)[0])
        finally:token.Close()
        sa=pywintypes.SECURITY_ATTRIBUTES()
        sa.SECURITY_DESCRIPTOR=win32security.ConvertStringSecurityDescriptorToSecurityDescriptor('D:P(A;;GA;;;'+sid+')',win32security.SDDL_REVISION_1)
        name='Local\\AgentRemote027-'+getpass.getuser()+suffix
        self.mutex=win32event.CreateMutex(sa,False,name)
        self.primary=win32api.GetLastError()!=winerror.ERROR_ALREADY_EXISTS
        self.show=None
        self.legacy=False
        if self.primary:self.show=win32event.CreateEvent(sa,False,False,name+'-show')
        else:
            try:
                self.show=win32event.OpenEvent(win32con.EVENT_MODIFY_STATE,False,name+'-show')
                win32event.SetEvent(self.show)
            except pywintypes.error:self.legacy=True

    def listen(self,stop,callback):
        while not stop.is_set():
            if self.event_api.WaitForSingleObject(self.show,500)==0:callback()

    def close(self):
        if self.show:self.show.Close()
        self.mutex.Close()
