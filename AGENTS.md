# AGENTS.md

Guide for AI coding agents working on Vast Monitor. For humans see [README.md](README.md), [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Project overview

Vast Monitor is a desktop dashboard and telemetry agent for [Vast.ai](https://vast.ai) hosts — rentals, earnings, live GPU vitals and alerts. There is no backend server: each desktop app talks directly to `console.vast.ai` and to the hosts you connect.

| Part | Path | Stack |
| --- | --- | --- |
| macOS app + widgets | `desktop/mac/`, `desktop/widgets/` | SwiftUI, Swift 5, macOS 14+, WidgetKit |
| Native Windows app | `desktop/native/` | C# / .NET 8, Avalonia 11.1.3 |
| Linux desktop client (+ Windows installer scripts) | `desktop/windows/`, `desktop/linux/` | Python 3 stdlib HTTP server + vanilla JS/CSS in a Chromium `--app` window |
| Linux telemetry agent | `agent/` | Rust (axum, rustls), versioned separately at `0.1.0` |
| Themes and wallpapers | `desktop/themes.json`, `desktop/theme-art/` | 9 palettes, 2880×1800 JPEG wallpapers |
| Build and release | `desktop/build-native`, `desktop/release-mac.sh`, `desktop/windows/build.py` + `installer.iss`, `.github/workflows/build.yml` | GitHub Actions |

## Commands

Run from the repository root. These are the exact commands CI runs (or their local equivalents).

### Tests and checks — run before every commit

```sh
cd desktop/windows && python3 -B -m unittest discover -s . && cd ../..
cat desktop/windows/motion.js desktop/windows/app.js desktop/windows/vitals.js | node --check   # the three scripts share one global scope
cargo test --manifest-path agent/Cargo.toml
sh -n install-agent.sh && sh -n agent/install-user.sh
# macOS only — fast Swift typecheck (no bundle build):
xcrun --sdk macosx swiftc -typecheck -swift-version 5 -parse-as-library -module-name VastMonitor \
  -sdk "$(xcrun --sdk macosx --show-sdk-path)" -target arm64-apple-macosx14.0 \
  -module-cache-path /tmp/vm-modcache desktop/mac/*.swift desktop/widgets/WidgetData.swift
```

### Build and run

```sh
# macOS app + widgets → dist/Vast-Monitor-macOS.dmg / .zip (then install /Applications/Vast Monitor.app)
sh desktop/release-mac.sh
open -na "/Applications/Vast Monitor.app" --args --demo     # sample data — never real account data

# Native Windows app (also builds and runs on macOS with the .NET 8 SDK)
cd desktop/native && dotnet build -c Release -v q
dotnet bin/Release/net8.0/VastMonitor.dll --demo

# Native Windows installer (Windows CI; needs .NET 8 SDK, Python 3.12 and Inno Setup 6)
python desktop/windows/build.py        # dotnet publish → VastMonitor.exe --smoke → Inno Setup → dist/Vast-Monitor-Setup-Windows-x64.exe

# Linux desktop tarball → dist/Vast-Monitor-Linux-x64.tar.gz
sh desktop/linux/build-linux.sh

# Linux client preview server (sample data when no API key is saved)
cd desktop/windows && python3 - <<'PY'
import threading, monitor, window
server = monitor.Server(("127.0.0.1", 8765), window.WindowHandler)
window.configure(server, "/tmp/vast-preview")
threading.Thread(target=server.serve_forever, daemon=True).start()
print(f"http://127.0.0.1:8765/launch/{server.launch_token}")   # single-use link
input()
PY

# Linux agent
cargo build --release --manifest-path agent/Cargo.toml
python3 agent/test-install.py dist/Vast-Monitor-Agent-linux-x86_64.tar.gz   # Linux only: install → update → uninstall
```

On Windows use the same `build.py` (the CI runs `python -B -m unittest discover -s desktop/windows -v` and `python desktop/windows/build.py` from the repo root).

## Testing instructions

- **CI is the source of truth** (`.github/workflows/build.yml`, every PR): `macos` builds the universal app + widgets and verifies the signature; `windows` runs the unittest suite, the shared-scope `node --check`, `dotnet publish`, `--smoke` and Inno Setup; `linux-desktop` runs the unittests, `sh -n` on the installer scripts and builds the tarball; `agent` runs `cargo test`, `cargo build --release`, packages both architectures and smoke-tests the installer on x86_64. A PR is done only when every job is green.
- **Python backend tests**: `cd desktop/windows && python3 -B -m unittest discover -s .` — they mock `read_api` of `monitor.py`; a new API path needs a fake branch in the test and the canonical-URL test needs a matching response. `app.js` / `vitals.js` are covered by syntax checks only.
- **Rust agent tests**: `cargo test --manifest-path agent/Cargo.toml`; `agent/test-install.py` exercises the real installer from the release tarball.
- **UI changes must be verified on the running apps, not just compiled**: build and screenshot macOS (`cua-driver`), native Windows (`--demo`), and the Linux client (preview server) — compare them side by side against the [HARD RULE](#hard-rule--all-three-desktop-apps-share-one-ui) and fix any difference before claiming done. Check dark and light, narrow and wide.
- **Demo data only**: `--demo` on macOS and native Windows; the Linux preview server returns sample data when no API key is saved. Expected demo fixtures: Account `#100001`, hosts `sample-host` / `sample-rig-2`, documentation IPs `203.0.113.x` / `198.51.100.x`. Never put real account data, host names or IPs in screenshots, docs, tests or issues.

## Project structure

- `desktop/mac/*.swift` — SwiftUI app: `Monitor.swift` (entry, chrome, pages, footer), `Dashboard.swift` (state + refresh), `Services.swift` (Vast API + `Snapshot`), `MachineData.swift` + `MachinesPage.swift`, `Vitals.swift` / `VitalsCharts.swift` / `Telemetry.swift`, `Settings.swift` (`AlertRules` + Settings page), `Theme.swift`, `Notifications.swift`, `SavedConnections.swift`, `WidgetPublishing.swift`, `UpdateChecker.swift`, `SignIn.swift`, `Beszel.swift`, `DirectAgent.swift`, `DemoData.swift`.
- `desktop/widgets/` — WidgetKit extension (`VastWidgets.swift`, `OverviewWidgetView.swift`, `WidgetData.swift`, `WidgetRefresh.swift`); it fetches fresh data itself on a ~5-minute timeline.
- `desktop/native/*.cs` — Avalonia app: `MainWindow.cs` (chrome + pages), `VitalsPage.cs`, `Services.cs`, `Host.cs`, `Store.cs`, `Ui.cs` (theme, charts, `PointerHost`, `ValueSlider`), `Alerts.cs`, `Tray.cs`, `Theme.cs`, `Updates.cs`, `Anim.cs`, `Demo.cs`, `Program.cs`. Embedded resources: `themes.json`, `ThemeArt/<id>.png`, `ThemeBg/<id>.jpg` (copied from `desktop/theme-art/` by the csproj).
- `desktop/windows/` — Linux client: `monitor.py` (stdlib HTTP server + Vast API client), `window.py` (browser launcher + `/launch/<token>`), `credentials.py`, `host_actions.py`, `beszel.py`, `direct_agent.py`, `app.js`, `vitals.js`, `motion.js`, `style.css`, `index.html`, `test_*.py` — **plus** the Windows build scripts `build.py`, `installer.iss`, `VastMonitor.ico`.
- `desktop/linux/` — Linux packaging: `vast-monitor` launcher, `install.sh`, `vast-monitor.desktop`, `build-linux.sh`.
- `agent/` — Rust agent (`src/main.rs`: HTTPS server + auth, `src/metrics.rs`: `/proc`, `/sys`, `nvidia-smi`, `docker stats`) and its installer (`install-user.sh`, `setup-ui.py`, `test-install.py`, `README.md`). `install-agent.sh` at the repo root is the one-line entry point (downloads the release tarball or source, then runs `install-user.sh`).
- `desktop/themes.json` — single source of truth for the 9 palettes (`dark`/`light` = `[background, panel, accent]`, `glass` strengths); `desktop/theme-art/art/<id>.png` banners, `desktop/theme-art/bg/<id>.jpg` wallpapers (no file for `graphite`).
- `docs/ARCHITECTURE.md` (data flow, local API surface, storage/security, release pipeline), `docs/screenshots/` (README images), `Linux-Agent-Setup.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CHANGELOG.md`.

## HARD RULE — all three desktop apps share one UI

`desktop/mac/` (design reference), `desktop/native/` and the Linux client in `desktop/windows/` must look and behave identically: same tabs in the same order, same cards and section order on every page, same chart hover (dashed vertical rule + highlighted bar/point + tooltip with time and per-series values), same labels, units, `—` for missing values, same controls, states and motion. **A UI change implemented on one platform is unfinished** — land it on all three in the same PR, then build and screenshot all three before reporting done. Widgets are a macOS-only surface; the Rust agent has no UI.

House style (match the existing code):
- visionOS-like glass: radius-20 panels, capsule chrome (brand capsule with the V logo, icon + text nav tabs with a sliding pill, theme sun/moon + bell + account pill, title capsule, round refresh button).
- Exactly one glass control: **Glass transparency** 0–100 % (blur = 16 × (1 − t/100) pt/px, 12 % fill floor, reader scrim keeps text readable). Hidden on Graphite — Graphite is solid, no wallpaper, no blur.
- Every tunable lives in the Settings page of every app. No word “inspired” in the UI; no raw API codes.
- Formatting: one currency per page (₹/$ picker converts everywhere), `Updated h:mm tt` timestamps, real plurals.

## Code style and pitfalls

```js
// app.js / vitals.js / motion.js share ONE global lexical scope (classic scripts).
// TOP-LEVEL let/const must be unique across all three files — a duplicate throws:
//   SyntaxError: Identifier 'x' has already been declared  (kills the later script)
// Check: cat motion.js app.js vitals.js | node --check
```

- **Browser scripts**: keep the `render()` branch order (`… : page === 'settings' ? settingsPage() : alertsPage()`), re-bind controls after re-render, and save/restore `window.scrollY` across theme re-renders. Select nav items by `nav a[href="#…"]`, not `:last-child`.
- **Avalonia 11**: `Panel.Render` is sealed — custom-drawn controls derive from `Control` inside `Ui.PointerHost` (transparent `Border`) for hover/pointer events; `ValueSlider` is the compact theme-accent slider. Theme/transparency changes call `Ui.ApplyTheme(...)` then `RebuildKeepingScroll()` — never `BuildChrome(); Render()` directly. Set `AutomationProperties.SetName` on icon buttons. Hover needs a real pointer event (not a synthetic mouse-move).
- **SwiftUI**: decorative glass layers need `.allowsHitTesting(false)` (otherwise they swallow real mouse clicks); `Surface` uses `.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)`; the glass wallpaper aligns via the canvas geometry (`VMCanvasGeometry`), not named-coordinate frames; continuous `Slider` — never pass `step:` for the Glass transparency slider.
- **Python backend**: `monitor.py` `snapshot()` returns sample data without an API key; payout history reads `/api/v1/invoices`; tests mock `read_api`.
- **Web vitals charts**: `.vital-plot` is a fixed 138 px grid (`svg` with `viewBox="0 0 100 100" preserveAspectRatio="none"`). Keep `grid-template-rows: minmax(0, 1fr)` on `.vital-plot` and `min-height: 0` on `.vital-plot-body` — without them the SVG falls back to its 1:1 intrinsic aspect ratio (height = width) and the traces draw outside the card, over the GPU table.
- **Agent scripts**: POSIX `sh` (`set -eu`, `umask 077`), must pass `sh -n`; the agent listens only on private IPv4 addresses; the Host ID is the first 20 hex chars of the certificate SHA-256 fingerprint; the installer keeps settings in `~/.config/vast-monitor-agent/agent.env`.
- No new dependencies unless required: JS/CSS/Python are dependency-free, Swift/Avalonia use platform frameworks, Rust crates are already in `agent/Cargo.toml`.
- Keep docs true: when you change a setting, control, command, path or asset name, update `README.md`, `CONTRIBUTING.md`, `docs/ARCHITECTURE.md`, `Linux-Agent-Setup.md` and `CHANGELOG.md` in the same PR.

## Git workflow

- Work on a `feat/<topic>` branch. Never commit feature work straight to `main`. Push, open a PR, wait for every CI job to pass, squash-merge.
- **Versioning**: `0.x.y`, one step at a time (0.2.20 → 0.2.21 → …). Bump together in release PRs: `desktop/Native.plist` (`CFBundleShortVersionString`, `CFBundleVersion` +1), `desktop/windows/monitor.py` (`VERSION`), `desktop/native/VastMonitor.csproj` (`<Version>`), plus the `CHANGELOG.md` section. `desktop/widgets/Info.plist` is injected at build. The agent (`agent/Cargo.toml` `0.1.0`) is versioned separately — do not bump it with app releases.
- **Docs / installer / CI-only changes are not an app update**: put them under `CHANGELOG.md` → `## [Unreleased]`, do not bump the app version, do not tag a release. Merging to `main` is enough.
- **Releases**: pushing a `vX.Y.Z` tag runs the workflow's `publish` job, which creates the GitHub release with that version's `CHANGELOG.md` section as notes and attaches `Vast-Monitor-macOS.dmg|.zip`, `Vast-Monitor-Setup-Windows-x64.exe`, `Vast-Monitor-Linux-x64.tar.gz`, `Vast-Monitor-Agent-linux-{x86_64,aarch64}.tar.gz` (+ `.sha256`) and `SHA256-{macOS,Windows,Linux}.txt`. Keep these asset names and the README links in lockstep.
- Commit subjects: conventional style (`feat(themes): …`, `fix(ui): …`, `docs: …`).

## Boundaries

✅ **Always do**
- Run the checks above before committing and make CI green before merging.
- Use demo/sample data only in screenshots, docs and tests.
- Update README / docs / CHANGELOG in the same PR when behavior, paths or commands change.
- Match the existing design and code style; reuse the existing components.

⚠️ **Ask first**
- Before adding dependencies, renaming or moving directories, or renaming release assets (README links and the workflow must change together).
- Before deleting or rewriting published releases or `CHANGELOG.md` history.

🚫 **Never do**
- Commit secrets — API keys, agent passwords, Host IDs, tokens — or print them in logs, issues or screenshots.
- Put real account data, host names or IP addresses in screenshots, docs or test fixtures.
- Commit build output or local files: `dist/`, `agent/target/`, `desktop/native/bin/`, `desktop/native/obj/`, `__pycache__/`, `.DS_Store`.
- Add a wallpaper or blur to Graphite (`desktop/theme-art/bg/graphite.*` must not exist) or put the word “inspired” in the UI.
- Bump the app version or tag a release for docs/installer/CI-only changes.
- Change one app's UI without the other two.
