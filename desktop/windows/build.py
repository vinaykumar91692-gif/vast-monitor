"""Build and smoke-test the portable Windows x64 app."""
import io
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
from zipfile import ZipFile, ZIP_DEFLATED

HERE = Path(__file__).resolve().parent
DIST = HERE.parent.parent / "dist"
FILES = (
    "app.js", "index.html", "icon.svg", "style.css", "motion.js", "vitals.js",
    "monitor.py", "host_actions.py", "beszel.py", "direct_agent.py", "credentials.py", "window.py",
)


def windows():
    if os.name != "nt" or sys.version_info[:2] != (3, 12) or struct.calcsize("P") != 8:
        raise RuntimeError("Build using x64 CPython 3.12 on Windows.")
    base = Path(sys.base_prefix)
    compiler = Path(os.environ["WINDIR"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    DIST.mkdir(exist_ok=True)
    exe = DIST / "Vast-Monitor-Windows-x64.exe"
    library = io.BytesIO()
    with ZipFile(library,"w",ZIP_DEFLATED) as lib:
        exclude = {"site-packages","idlelib","tkinter","turtledemo","test","tests","ensurepip","venv","lib2to3"}
        for path in (base/"Lib").rglob("*.py"):
            relative = path.relative_to(base/"Lib")
            if not exclude.intersection(relative.parts):
                lib.write(path,relative.as_posix())
    with tempfile.TemporaryDirectory(dir=DIST) as tmp:
        payload = Path(tmp) / "window.zip"
        with ZipFile(payload,"w",ZIP_DEFLATED) as out:
            for name in FILES:
                out.write(HERE / name, "app/" + name)
            for name in ("pythonw.exe","python312.dll","python3.dll","vcruntime140.dll","vcruntime140_1.dll","LICENSE.txt"):
                out.write(base/name,name)
            for file in (base/"DLLs").iterdir():
                if file.suffix.lower() in (".dll",".pyd") and not file.name.startswith(("tk86","tcl86","_tkinter","_test")):
                    out.write(file,"DLLs/"+file.name)
            out.writestr("python312.zip",library.getvalue())
            out.writestr("python312._pth","python312.zip\nDLLs\napp\n")
        subprocess.run([compiler,"/nologo","/target:winexe","/platform:x64","/optimize+",
            "/r:System.Windows.Forms.dll","/r:System.IO.Compression.dll","/r:System.IO.Compression.FileSystem.dll",
            "/win32icon:"+str(HERE/"VastMonitor.ico"),"/out:"+str(exe),
            "/resource:"+str(payload)+",window.zip",HERE/"Launcher.cs"],check=True)
    subprocess.run([exe,"--self-test"],check=True,timeout=35)
    print("Verified",exe)


if __name__ == "__main__":
    windows()
