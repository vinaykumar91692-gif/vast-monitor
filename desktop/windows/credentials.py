"""Save connections with DPAPI on Windows and Secret Service on Linux."""
import hashlib
import json
import os
import subprocess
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

    def _secret_tool(self, operation, name, data=None):
        if not isinstance(name, str) or not name or name in ('.', '..') or '/' in name or '\\' in name or '\x00' in name:
            raise CredentialError("Invalid saved connection name.")
        # The canonical root keeps profiles separate without exposing paths as attributes.
        root = os.fsencode(str(self.root.resolve()))
        profile = hashlib.sha256(root).hexdigest()
        args = ['secret-tool', operation]
        if operation == 'store':
            args.append('--label=Vast Monitor connection')
        args += ['application', 'vast-monitor', 'profile', profile, 'name', name]
        try:
            result = subprocess.run(args, input=data, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, timeout=30, check=False)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise CredentialError("Secret Service is unavailable. Install secret-tool and unlock your keyring to save or restore connections.") from error
        if result.returncode == 0:
            return result.stdout
        # secret-tool returns 1 with no diagnostic when a lookup/clear has no match.
        if operation in ('lookup', 'clear') and result.returncode == 1 and not result.stderr:
            return None
        raise CredentialError("Secret Service could not access the keyring. Unlock it and try again.")

    @staticmethod
    def _decode(data):
        try:
            record = json.loads(data)
            if not isinstance(record, dict):
                raise ValueError('Expected a connection record')
            return record
        except (ValueError, UnicodeDecodeError) as error:
            raise CredentialError("The saved connection is invalid; it was not deleted.") from error

    def _vault_read(self, name):
        data = self._secret_tool('lookup', name)
        # secret-tool prints exactly one trailing newline after the stored value.
        return None if data is None else self._decode(data[:-1] if data.endswith(b'\n') else data)

    def _vault_write(self, name, record):
        if not isinstance(record, dict):
            raise CredentialError("The saved connection must be a record.")
        data = json.dumps(record, ensure_ascii=True).encode('utf-8')
        self._secret_tool('store', name, data)
        if self._vault_read(name) != record:
            raise CredentialError("Secret Service could not verify the saved connection; existing files were retained.")

    def _legacy_path(self, name):
        # Validate names before touching a legacy file.
        if not isinstance(name, str) or not name or name in ('.', '..') or '/' in name or '\\' in name or '\x00' in name:
            raise CredentialError("Invalid saved connection name.")
        return self.root / (name + '.dat')

    def _linux_read(self, name):
        path = self._legacy_path(name)
        saved = self._vault_read(name)
        try:
            legacy_data = path.read_bytes()
        except FileNotFoundError:
            return saved
        except OSError as error:
            raise CredentialError("The desktop app couldn’t read the legacy saved connection.") from error
        legacy = self._decode(legacy_data)
        if saved is not None and saved != legacy:
            raise CredentialError("The keyring and legacy saved connection differ; the legacy file was retained.")
        if saved is None:
            self._vault_write(name, legacy)
        try:
            path.unlink()
        except OSError as error:
            raise CredentialError("The connection was saved in Secret Service, but the legacy plaintext file could not be removed.") from error
        return legacy

    def read(self, name):
        if sys.platform.startswith('linux'):
            return self._linux_read(name)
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
        if sys.platform.startswith('linux'):
            path = self._legacy_path(name)
            self._vault_write(name, record)
            try:
                path.unlink(missing_ok=True)
            except OSError as error:
                raise CredentialError("The connection was saved in Secret Service, but the legacy plaintext file could not be removed.") from error
            return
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
        if sys.platform.startswith('linux'):
            path = self._legacy_path(name)
            # Check vault access first; remove the legacy file before the item so
            # a partial failure cannot later resurrect the old connection.
            self._vault_read(name)
            try:
                path.unlink(missing_ok=True)
            except OSError as error:
                raise CredentialError("The desktop app couldn’t remove the legacy saved connection.") from error
            self._secret_tool('clear', name)
            if self._vault_read(name) is not None:
                raise CredentialError("Secret Service could not verify removal of the saved connection.")
            return
        try:
            (self.root / (name + ".dat")).unlink(missing_ok=True)
        except OSError as error:
            raise CredentialError("The desktop app couldn’t remove the saved connection.") from error
