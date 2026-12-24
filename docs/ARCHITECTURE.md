# Architecture

Vast Monitor has three desktop apps (macOS, Windows and Linux), the Linux telemetry agent, and the Vast.ai API they read. There is no backend server — every desktop app talks directly to Vast.ai and to the hosts you connect.

```
        console.vast.ai (REST API) ── Vast API key ──┬── macOS app      (SwiftUI + WidgetKit)
                                                     ├── Windows app    (C# / .NET 8 + Avalonia)
                                                     └── Linux app      (Python + HTML/CSS/JS)

        desktop apps ── HTTPS, private network, port 9455 ── vast-monitor-agent (Rust) on each Linux host
```

## Components

| Component | Location | Technology | Notes |
| --- | --- | --- | --- |
| macOS app | `desktop/mac/` | SwiftUI (macOS 14+, universal) | Native window, menus, `UserNotifications`, widgets |
| macOS widgets | `desktop/widgets/` | WidgetKit extension | Reads JSON snapshots written by the app |
| Native Windows desktop app | `desktop/native/` | C# / .NET 8 + Avalonia 11 | Native window, self-contained single exe, same design as macOS |
| Linux desktop app | `desktop/windows/` + `desktop/linux/` | Python 3 standard library + HTML/CSS/JS | Local HTTP server + Chromium app window; no third-party packages |
| Linux agent | `agent/` | Rust | HTTPS server, systemd user service, tiny installer UI |
| CI / releases | `.github/workflows/build.yml` | GitHub Actions + Inno Setup | Tests, packages and publishes every `v*` tag |

## macOS app

- `Monitor.swift` — window chrome, page shell (Overview / Machines / Vitals / Earnings / Alerts), sign-in flow, earnings tables.
- `GlassWallpaper.swift` — keeps the sharp wallpaper and one full-resolution frosted raster for the selected theme. Glass surfaces share that raster and sample it at their window position; only a change to the theme or effective blur radius needs another render.
- `PanelShadow.swift` — shares a small stretchable shadow raster per appearance, keeping live charts out of the shadow-filter pass.
- `Dashboard.swift` — observable state: snapshot refreshes, host vitals stream, history archive, notification hooks.
- `Services.swift` — Vast.ai API client (`users/current`, `machines`, `machine-earnings`, `invoices`, machine contracts) and the `Snapshot` model.
- `MachineData.swift` + `MachinesPage.swift` — machine parsing and the filterable card grid.
- `Vitals.swift` / `VitalsCharts.swift` / `Telemetry.swift` — live telemetry, charts, per-GPU / per-container views and the Overview income plot.
- `DirectAgent.swift` — direct agent host connection over HTTPS.
- `SavedConnections.swift` — persistence for the Vast key and host credentials.
- `Notifications.swift` — local anomaly notifications (deduplicated per condition, 6 h cooldown).
- `WidgetPublishing.swift` — writes the widget JSON snapshots used by the WidgetKit extension.

The macOS bundle version lives in `desktop/Native.plist`; `desktop/build-native` compiles and signs the app and widget, and `desktop/release-mac.sh` wraps them in `dist/Vast-Monitor-macOS.dmg` / `.zip`.

The app is normally ad-hoc signed. For local development a stable signing identity can be supplied with `VAST_SIGN_IDENTITY` (and optionally `VAST_SIGN_KEYCHAIN`).

## Native Windows app

`desktop/native/` is a C# .NET 8 application (Avalonia UI) that renders natively on Windows — no browser, WebView or Python on the user's machine. `desktop/windows/build.py` publishes it (`dotnet publish -r win-x64 --self-contained` → a single self-contained `VastMonitor.exe`), smoke-tests the executable (`--smoke`) and wraps it with the Inno Setup installer script (`desktop/windows/installer.iss`) into `Vast-Monitor-Setup-Windows-x64.exe`.

- `Services.cs` — Vast.ai client and snapshot: account, machines, daily + per-machine earnings, payout history, next payout, contracts.
- `Host.cs` — host telemetry from the direct Linux agent (HTTPS, certificate fingerprint, latest/history).
- `Store.cs` — saved API key and hosts (DPAPI on Windows, owner-only file on other systems).
- `MainWindow.cs` — window chrome + Overview, Machines, Vitals (7 tiles, per-GPU table, containers and history charts from the host's samples plus live readings), Earnings, Alerts pages (machine cards include an expandable **Active contracts** panel), the connect dialogs, the light / dark switch and the 2 s vitals poll.
- `Alerts.cs` — anomaly rules shared by the Alerts page and desktop notifications (offline machine, GPU ≥ 85 °C, reliability < 98 %, host reports, CPU / RAM / disk ≥ 95 %) and the notifier (silent first pass, 6-hour cooldown per condition).
- `Tray.cs` — the Windows notification-area icon (its own hidden window and window procedure: left-click restores the window, right-click shows Open / Quit), the tray balloon used for notifications (`Shell_NotifyIcon`), and `osascript` / `notify-send` fallbacks when previewing on macOS and Linux.
- `Ui.cs` — dark / light palette (`ApplyTheme`), typography, cards, and the bar-chart + line-chart (`LineChart`) controls.

The same project also builds for Linux and macOS (`dotnet publish -r linux-x64`), which is useful for previewing the Windows UI without a Windows machine.

## Linux desktop app

- `window.py` starts a small local server on `127.0.0.1` (random port, desktop launch-token cookie) and opens a Chromium app window (`--app=...`) using Chromium, Chrome, Brave or Edge. Without a Chromium browser the app explains what to install.
- `monitor.py` implements the local `/api/*` endpoints and the Vast.ai client. The API key is saved through `credentials.py` as owner-only files under `$XDG_DATA_HOME/Vast Monitor` and is wiped by **Disconnect**.
- `app.js`, `vitals.js`, `motion.js`, `style.css`, `index.html` are the shared client. `app.js` renders Overview / Machines / Earnings / Alerts, `vitals.js` renders the Vitals page and its charts.
- `desktop/linux/build-linux.sh` packages the same client with a launcher, `.desktop` entry and `install.sh` into `Vast-Monitor-Linux-x64.tar.gz`.

### Local API surface (desktop client)

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/api/view` | Current snapshot for the selected period/session |
| POST | `/api/view` | Refresh the snapshot (`span` 7/14/30/90) |
| POST | `/api/connect` | Save and verify a Vast.ai API key |
| POST | `/api/disconnect` | Remove the saved API key |
| POST | `/api/contracts` | Active contracts for one machine |
| POST | `/api/payouts` | Payout history for the selected period |
| POST | `/api/hub/connect` · `/api/hub/view` · `/api/hub/select` · `/api/hub/disconnect` · `/api/hub/discover` | Direct agent connections, latest reading and host list |
| GET | `/api/hub/live` | Server-sent events stream with new readings |
| GET | `/api/rate` | USD → INR reference rate for the currency picker |
| POST | `/api/review` · `/api/confirm` | Two-step confirmed host actions (requires `machine_write`) |

All endpoints are bound to `127.0.0.1` and require the per-launch cookie set by the app window. Host credentials never leave the machine except to the host you connect.

### Vitals data

A reading contains CPU %, memory % plus `mem` used/total and `mc` cache/buffers bytes, per-GPU entries (`u` utilization, `mu`/`mt` VRAM used/total, `temp`, `p` power), disk % and `dio` I/O, swap, network bytes per second, load averages, sensor dictionaries (`t` temperatures, `f` fan RPM) and optional Docker container stats (CPU, memory, network, image, status, health). Readings arrive over `< 2 s` polling or the Agent's event stream; history keeps roughly one hour (240 samples at 15 s) in the app and in agent memory.

## Linux agent

`agent/` is a single Rust binary (`vast-monitor-agent`). It serves HTTPS (self-signed certificate created by the installer) on a private interface. `install-agent.sh` is the one-line entry point: it pins an `agent-vMAJOR.MINOR.PATCH` release independently of the desktop version, verifies the agent-channel manifest and the ECDSA P-256 signature of `Vast-Monitor-release-manifest.json`, verifies the exact size and SHA-256 of the x86_64 or aarch64 agent tarball against that signed manifest, extracts the packaged installer and binary (no source fallback and no release files fetched from a mutable branch), computes `VAST_AGENT_TRUSTED_SHA256` from the verified binary and exports it before running `install-user.sh`. `install-user.sh` / `setup-ui.py` configure the listen address, port (default 9455) and password, record the settings in `~/.config/vast-monitor-agent/agent.env`, print the **Host ID** (first 20 hex characters of the certificate SHA-256 fingerprint) and register a systemd user service (or start a background process); control setup stages a restricted root-owned helper copy and verifies it against `VAST_AGENT_TRUSTED_SHA256`. `install-user.sh --update` swaps the binary and restarts with the saved settings; `install-user.sh --uninstall` stops the agent and removes the service, binary and configuration. `agent/test-install.py` smoke-tests install → update → uninstall on Linux in CI. Metrics come from `/proc`, `/sys`, `nvidia-smi` and `docker stats`. See [Linux-Agent-Setup.md](../Linux-Agent-Setup.md).

## Vast.ai API calls

| Endpoint | Used for |
| --- | --- |
| `GET /api/v0/users/current` | Account id and balance |
| `GET /api/v0/machines?owner=me&user_id=…` | Machine specs, status, pricing, verification |
| `GET /api/v0/users/{id}/machine-earnings?owner=me&sday=…&eday=…` | Daily and per-machine earnings, period summary |
| `GET /api/v1/invoices` | Payout history and the next pending payout |
| `GET /api/v0/machines/{id}/contracts` | Active contracts per machine |

The key is sent as an `Authorization: Bearer` token. A read-only key is enough for monitoring; payouts require `billing_read` and host changes need `machine_write` in addition.

## Storage and security

| Data | macOS | Windows | Linux |
| --- | --- | --- | --- |
| Vast.ai API key and host credentials | Stored locally for the desktop account | Stored locally for the desktop account | Stored locally for the desktop account |
| Widget snapshots | `~/Library/Application Support/Vast Monitor Widgets/*.json` (0600) | n/a | n/a |

Treat credentials, local files and backups as sensitive; do not put secrets in logs, issues or the repository. The apps also contact external services for features such as updates and currency conversion. macOS notifications are local `UNUserNotificationCenter` notifications; the native Windows app uses tray balloons; the Linux client uses the browser `Notification` API from the local page.

## Release pipeline

`.github/workflows/build.yml` runs on every pull request and push:

1. `macos` — builds the universal app + widgets, verifies signatures and writes `SHA256-macOS.txt`.
2. `windows` — runs the unittest suite, publishes the native app (`dotnet publish`), smoke-tests it (`--smoke`), builds the Inno Setup installer and writes `SHA256-Windows.txt`.
3. `linux-desktop` — runs the tests, syntax-checks the shell scripts and builds `Vast-Monitor-Linux-x64.tar.gz` with `SHA256-Linux.txt`.
4. `agent` — builds x86_64 and aarch64 agent tarballs with checksums; on x86_64 it runs `agent/test-install.py`, which installs the tarball through a pseudo-terminal, checks HTTPS, updates and uninstalls it.
5. On `vX.Y.Z` tags only, `publish` downloads all artifacts, generates `Vast-Monitor-release-manifest.json` with every artifact's exact size and SHA-256, signs it as `Vast-Monitor-release-manifest.sig` using the ECDSA P-256 release key, verifies the signature with the embedded public key and creates a GitHub release whose notes are the version's `CHANGELOG.md` section, with the manifest, signature and checksums attached.
