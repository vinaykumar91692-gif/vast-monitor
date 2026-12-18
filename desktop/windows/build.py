"""Build the Windows x64 app folder and its Inno Setup installer."""
import io
import os
import re
import shutil
import struct
import subprocess
import sys
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED

HERE = Path(__file__).resolve().parent
DIST = HERE.parent.parent / "dist"
APP = DIST / "Vast-Monitor-Windows-x64"
FILES = (
    "app.js", "index.html", "icon.svg", "style.css", "motion.js", "vitals.js",
    "monitor.py", "host_actions.py", "beszel.py", "direct_agent.py", "credentials.py", "window.py",
)


def version():
    plist = (HERE.parent / "Native.plist").read_text()
    match = re.search(r"<key>CFBundleShortVersionString</key>\s*<string>([^<]+)</string>", plist)
    if not match:
        raise RuntimeError("Could not read the version from desktop/Native.plist")
    return match.group(1).strip()


def iscc():
    candidates = [os.environ.get("ISCC"), shutil.which("ISCC"), shutil.which("iscc")]
    for root in (os.environ.get("ProgramFiles(x86)"), os.environ.get("ProgramFiles"), os.environ.get("LOCALAPPDATA")):
        if root:
            candidates.append(str(Path(root) / "Inno Setup 6" / "ISCC.exe"))
            candidates.append(str(Path(root) / "Programs" / "Inno Setup 6" / "ISCC.exe"))
    for candidate in candidates:
        if candidate and Path(candidate).is_file():
            return str(candidate)
    raise SystemExit("Inno Setup 6 (ISCC.exe) is required to build the installer. Install it with: choco install innosetup -y")


def windows():
    if os.name != "nt" or sys.version_info[:2] != (3, 12) or struct.calcsize("P") != 8:
        raise RuntimeError("Build using x64 CPython 3.12 on Windows.")
    base = Path(sys.base_prefix)
    compiler = Path(os.environ["WINDIR"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    ver = version()
    DIST.mkdir(exist_ok=True)
    if APP.exists():
        shutil.rmtree(APP)
    (APP / "app").mkdir(parents=True)
    (APP / "DLLs").mkdir()

    for name in ("pythonw.exe", "python312.dll", "python3.dll", "vcruntime140.dll", "vcruntime140_1.dll", "LICENSE.txt"):
        shutil.copy2(base / name, APP / name)

    library = io.BytesIO()
    with ZipFile(library, "w", ZIP_DEFLATED) as lib:
        exclude = {"site-packages", "idlelib", "tkinter", "turtledemo", "test", "tests", "ensurepip", "venv", "lib2to3"}
        for path in (base / "Lib").rglob("*.py"):
            relative = path.relative_to(base / "Lib")
            if not exclude.intersection(relative.parts):
                lib.write(path, relative.as_posix())
    (APP / "python312.zip").write_bytes(library.getvalue())
    (APP / "python312._pth").write_text("python312.zip\nDLLs\napp\n", encoding="ascii")
    for file in (base / "DLLs").iterdir():
        if file.suffix.lower() in (".dll", ".pyd") and not file.name.startswith(("tk86", "tcl86", "_tkinter", "_test")):
            shutil.copy2(file, APP / "DLLs" / file.name)
    for name in FILES:
        shutil.copy2(HERE / name, APP / "app" / name)
    shutil.copy2(HERE / "VastMonitor.ico", APP / "VastMonitor.ico")

    exe = APP / "Vast Monitor.exe"
    with __import__("tempfile").TemporaryDirectory(dir=DIST) as tmp:
        info = Path(tmp) / "VersionInfo.cs"
        info.write_text('[assembly: System.Reflection.AssemblyVersion("%s.0")]\n'
                        '[assembly: System.Reflection.AssemblyFileVersion("%s.0")]\n' % (ver, ver))
        subprocess.run([str(compiler), "/nologo", "/target:winexe", "/platform:x64", "/optimize+",
                        "/r:System.Windows.Forms.dll", "/win32icon:" + str(HERE / "VastMonitor.ico"),
                        "/out:" + str(exe), str(HERE / "Launcher.cs"), str(info)], check=True)

    subprocess.run([str(exe), "--self-test"], check=True, timeout=40)
    print("Verified", exe)

    subprocess.run([iscc(), "/Q", "/DVersion=" + ver, "/DAppDir=" + str(APP), "/DOutputDir=" + str(DIST),
                    str(HERE / "installer.iss")], check=True)
    setup = DIST / "Vast-Monitor-Setup-Windows-x64.exe"
    if not setup.is_file():
        raise SystemExit("Inno Setup did not produce " + setup.name)
    print("Created", setup)


if __name__ == "__main__":
    windows()
