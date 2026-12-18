"""Publish the native Windows app and compile its Inno Setup installer."""
import os
import re
import shutil
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent
DIST = HERE.parent.parent / "dist"
APP = DIST / "Vast-Monitor-Windows-x64"
PROJECT = HERE.parent / "native" / "VastMonitor.csproj"


def version():
    match = re.search(r"<Version>([^<]+)</Version>", PROJECT.read_text())
    if not match:
        raise RuntimeError("Could not read the version from desktop/native/VastMonitor.csproj")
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
    if os.name != "nt":
        raise SystemExit("Run this build on Windows.")
    ver = version()
    dotnet = shutil.which("dotnet") or "dotnet"
    DIST.mkdir(exist_ok=True)
    if APP.exists():
        shutil.rmtree(APP)
    subprocess.run([dotnet, "publish", str(PROJECT), "-c", "Release", "-r", "win-x64", "--self-contained", "true",
                    "-p:PublishSingleFile=true", "-p:IncludeNativeLibrariesForSelfExtract=true",
                    "-p:DebugType=none", "-p:DebugSymbols=false", "-p:Version=" + ver, "-o", str(APP)], check=True)
    exe = APP / "VastMonitor.exe"
    if not exe.is_file():
        raise SystemExit("dotnet publish did not produce VastMonitor.exe")
    shutil.copy2(HERE / "VastMonitor.ico", APP / "VastMonitor.ico")

    # Launches the window, renders for a moment and exits — makes sure the published build starts.
    subprocess.run([str(exe), "--smoke"], check=True, timeout=90)
    print("Verified", exe)

    subprocess.run([iscc(), "/Q", "/DVersion=" + ver, "/DAppDir=" + str(APP), "/DOutputDir=" + str(DIST),
                    str(HERE / "installer.iss")], check=True)
    setup = DIST / "Vast-Monitor-Setup-Windows-x64.exe"
    if not setup.is_file():
        raise SystemExit("Inno Setup did not produce " + setup.name)
    print("Created", setup)


if __name__ == "__main__":
    windows()
