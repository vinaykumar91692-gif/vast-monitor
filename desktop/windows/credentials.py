"""Save desktop connections: Windows DPAPI for the current user, private files on Linux."""
import json
import os
import sys
import tempfile
from pathlib import Path

if sys.platform == "win32":
    import ctypes
    from ctypes import wintypes

    class Blob(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("data", ctypes.POINTER(ctypes.c_ubyte))]

    def transform(data, *, encrypt):
        crypt = ctypes.WinDLL("crypt32", use_last_error=True)
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.LocalFree.argtypes = [ctypes.c_void_p]
        kernel.LocalFree.restype = ctypes.c_void_p
        call = crypt.CryptProtectData if encrypt else crypt.CryptUnprotectData
        call.argtypes = [ctypes.POINTER(Blob), ctypes.c_void_p, ctypes.c_void_p,
                         ctypes.c_void_p, ctypes.c_void_p, wintypes.DWORD, ctypes.POINTER(Blob)]
        call.restype = wintypes.BOOL
        buffer = (ctypes.c_ubyte * len(data)).from_buffer_copy(data)
        output = Blob()
        if not call(ctypes.byref(Blob(len(data), buffer)), None, None, None, None, 1, ctypes.byref(output)):
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            return ctypes.string_at(output.data, output.size)
        finally:
            kernel.LocalFree(output.data)
else:
    def transform(data, *, encrypt):
        return data


class CredentialError(Exception):
    pass


class Credentials:
    def __init__(self, root):
        self.root = Path(root)

    def read(self, name):
        try:
            data = (self.root / (name + ".dat")).read_bytes()
        except FileNotFoundError:
            return None
        except OSError as error:
            raise CredentialError("The desktop app couldn’t read the saved connection.") from error
        try:
            record = json.loads(transform(data, encrypt=False))
            if not isinstance(record, dict):
                raise ValueError("Expected a connection record")
            return record
        except (OSError, ValueError) as error:
            raise CredentialError("The desktop app couldn’t unlock the saved connection. Forget it and reconnect.") from error

    def write(self, name, record):
        temp = None
        try:
            self.root.mkdir(parents=True, exist_ok=True)
            if os.name != "nt":
                os.chmod(self.root, 0o700)
            data = transform(json.dumps(record).encode(), encrypt=True)
            with tempfile.NamedTemporaryFile(dir=self.root, delete=False) as file:
                temp = Path(file.name)
                file.write(data)
            if os.name != "nt":
                os.chmod(temp, 0o600)
            temp.replace(self.root / (name + ".dat"))
        except OSError as error:
            raise CredentialError("The desktop app couldn’t save this connection.") from error
        finally:
            if temp:
                temp.unlink(missing_ok=True)

    def remove(self, name):
        try:
            (self.root / (name + ".dat")).unlink(missing_ok=True)
        except OSError as error:
            raise CredentialError("The desktop app couldn’t remove the saved connection.") from error
