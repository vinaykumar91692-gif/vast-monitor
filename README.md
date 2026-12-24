<div align="center">

<img src="desktop/windows/icon.svg" width="96" alt="Vast Monitor icon">

# Vast Monitor

**A desktop dashboard and telemetry agent for [Vast.ai](https://vast.ai) hosts — rentals, earnings, live GPU vitals and alerts on macOS, Windows and Linux.**

[![Build and release](https://github.com/vinaykumar91692-gif/vast-monitor/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/vinaykumar91692-gif/vast-monitor/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/vinaykumar91692-gif/vast-monitor?sort=semver)](https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest)
![Platforms](https://img.shields.io/badge/platforms-macOS%20%7C%20Windows%20%7C%20Linux-1a1a1a)
![Agent](https://img.shields.io/badge/agent-Linux%20x86__64%20%7C%20ARM64-2f8a5c)

</div>

---

## Install

### Desktop app

| Platform | Download | Notes |
| --- | --- | --- |
| **macOS** 14+ | [Vast-Monitor-macOS.dmg](https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-macOS.dmg) · [ZIP](https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-macOS.zip) | Universal (Apple silicon + Intel), includes widgets |
| **Windows** 10/11 x64 | [Vast-Monitor-Setup-Windows-x64.exe](https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-Setup-Windows-x64.exe) | Native app (C# / .NET 8, self-contained — no browser needed); installer with Start-menu shortcut and uninstaller |
| **Linux** x86_64 | [Vast-Monitor-Linux-x64.tar.gz](https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-Linux-x64.tar.gz) | Extract, then `./install.sh`; needs `python3` and Chromium / Chrome / Brave |

Linux desktop app in one go — installs to `~/.local/share/vast-monitor` and adds **Vast Monitor** to the app menu:

```sh
mkdir -p /tmp/vast-monitor
curl -fsSL https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-Linux-x64.tar.gz | tar -xz -C /tmp/vast-monitor
/tmp/vast-monitor/install.sh
```

### Telemetry agent — on each Linux host you want to monitor

```sh
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh
```

The wizard lists the host's private IPv4 addresses, asks for a port (default `9455`) and a password, asks whether to allow **GPU power and fan control**, starts the agent as a systemd user service (or a background process when there is no user systemd session) and prints a **Host ID** to compare in the app. It downloads the release for x86_64 or ARM64 and verifies the ECDSA P-256 signature of `Vast-Monitor-release-manifest.json` with the installer's embedded release key, then checks the exact size and SHA-256 of `Vast-Monitor-Agent-linux-<arch>.tar.gz` against that signed manifest. It runs the packaged `install-user.sh` and computes `VAST_AGENT_TRUSTED_SHA256` from the extracted agent binary. Unsupported architectures, unsigned or invalid manifests and digest mismatches fail closed; the one-line installer never falls back to building from source.

GPU power limits and fan speeds require privileged operations. Control setup is optional; review the installer and its privilege model before enabling it. See [Linux-Agent-Setup.md](Linux-Agent-Setup.md) for control setup and removal.

```sh
# from a checkout — pass the installed binary's verified SHA-256 (see Linux-Agent-Setup.md)
VAST_AGENT_TRUSTED_SHA256=<64-hex-digest> ./install-user.sh --enable-controls
./install-user.sh --disable-controls
```

```sh
# update to the latest release — keeps the address, certificate and Host ID
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --update
# stop the agent and remove its service, binary, configuration and control helper
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --uninstall
```

Agent releases use `agent-vX.Y.Z` tags and do not change the desktop app's latest release. Check the installed agent version with `~/.local/bin/vast-monitor-agent --version`. Full guide, options and diagnostics: [Linux-Agent-Setup.md](Linux-Agent-Setup.md).

The macOS app is ad-hoc signed and the Windows installer is unsigned — on first launch choose **Open** (macOS) or **More info → Run anyway** (Windows).

## Screenshots

| macOS Overview | macOS Earnings |
| --- | --- |
| ![Overview](docs/screenshots/mac-overview.png) | ![Earnings](docs/screenshots/mac-earnings.png) |

| macOS Vitals | macOS Machines |
| --- | --- |
| ![Vitals](docs/screenshots/mac-vitals.png) | ![Machines](docs/screenshots/mac-machines.png) |

| Windows Overview | Windows Earnings |
| --- | --- |
| ![Windows overview](docs/screenshots/windows-overview.png) | ![Windows earnings](docs/screenshots/windows-earnings.png) |

| Windows Vitals | Windows Light |
| --- | --- |
| ![Windows vitals](docs/screenshots/windows-vitals.png) | ![Windows light theme](docs/screenshots/windows-light.png) |

| Linux Overview | Linux Vitals |
| --- | --- |
| ![Linux overview](docs/screenshots/linux-overview.png) | ![Linux vitals](docs/screenshots/linux-vitals.png) |

| macOS Settings | Windows Settings |
| --- | --- |
| ![macOS settings](docs/screenshots/mac-settings.png) | ![Windows settings](docs/screenshots/windows-settings.png) |

The macOS app is native SwiftUI and the Windows app is a native .NET 8 desktop app (Avalonia) — both share the same design. The Linux desktop app uses the shared Python + HTML client and matches the same layout.

## Features

- **Overview** — today's and period earnings, account balance, rented GPUs, a daily earnings chart, the GPU rental panel with the next payout, and **System vitals** with seven live tiles (CPU, RAM, busiest GPU, GPU power, root disk, network, Docker) plus a per-GPU readings table.
- **Machines** — filterable machine cards with GPU / CPU / network / storage / motherboard specs, offer terms, average earnings and expandable active contracts.
- **Vitals** — CPU, RAM (used memory plus Cache / Buffers), GPU, storage, network, sensors and Docker charts with live streaming, range filters, per-GPU and per-container breakdowns. Charts cover root disk usage and I/O, swap usage, load average, host network, per-GPU utilization, VRAM, power and temperatures, one selectable line for system temperature and fan speeds (RPM), Docker CPU, RAM and network I/O, and the **All Containers** table (Name, CPU, Memory, Net, Health, Image, Status, Updated with a filter box). GPU readings include hotspot and memory temperatures and the hotspot-to-core delta when reported by the host.
- **Controls** — a dedicated **Controls** tab on macOS, Windows and Linux: **GPU power limits** (per-GPU slider with Apply / Reset) and **GPU fans** — one Auto / Manual + speed slider per GPU for that GPU's fans, and a **Show RPM** toggle to see fan % and RPM (GPU fan RPM comes from NVML when the driver reports it). Needs the Vast Monitor agent with its control helper enabled on the host.
- **Earnings** — period figures, a daily earnings chart with GPU / storage / bandwidth totals, the daily breakdown table (GPU rental, storage, upload, download) and **Payout history** with the next pending payout.
- **Alerts & notifications** — desktop notifications when a machine goes offline, a GPU reaches 85 °C, reliability drops below 98 %, or host CPU / RAM / disk usage reaches 95 %. Trigger levels, switches, repeat cooldown and refresh cadence live in the **Settings** page of every app.
- **macOS widgets** — Overview (Large / Extra Large), GPU fleet, Earnings and **Host vitals** (Small / Medium / Large, system vitals only — no money). Add them from *Edit Widgets* on the desktop.
- **Native Windows app** — a real desktop application (C# / .NET 8 + Avalonia, self-contained single executable): no browser or Python needed on Windows; light and dark themes, live vitals history charts, anomaly notifications, a tray icon, a Settings page and the same motion as the macOS build (sliding tab pill, fading/sliding page blocks, growing bars, counting figures).
- **Community themes** — nine selectable looks in **Settings → Themes** across macOS, Windows and Linux: Graphite plus eight community suggestions (Arc Reactor, Terminal Green, Solar Charge, River & Stone, Gold Rush, Campaign Red, Playroom and Sakura Pop), each with its own palette, accent, chart colours, sharp full-screen wallpaper and glass info panels.
- **Self-updating widgets** — macOS widgets fetch fresh data from Vast.ai and the selected host on their own timeline schedule, so they update while the app is closed.
- **Vast Monitor agent** (Linux host telemetry) — single release binary (x86_64 and ARM64) with direct agent connections; one-line install, update and uninstall, plus optional GPU power and fan control.

## Quick start

1. **Connect Vast.ai** — open the app and choose **Connect Vast.ai**. Paste a Vast.ai API key. Read access covers the fleet, earnings and alerts; `billing_read` is needed for payout history and `machine_write` for confirmed host changes (start/stop, price edits and listing changes).
2. **Install the agent on each host** — run the one-line installer from [Install](#telemetry-agent--on-each-linux-host-you-want-to-monitor) on the Linux host ([Linux-Agent-Setup.md](Linux-Agent-Setup.md) has the options).
3. **Connect the host** — open **Vitals → Connect host**, enter its private IPv4 address, port and password, and compare the **Host ID** with the one shown by the installer.
4. **Notifications** — macOS asks for notification permission on first launch; the native Windows app raises desktop notifications (a tray notification from Vast Monitor) — switch them with **Alerts on / Alerts off** in the header; the Linux client uses browser notifications (**Enable alerts** in the header).

Saved connection credentials are local to the desktop account; treat its files and backups as sensitive. **Disconnect** removes the saved API key; **Forget this host** removes the selected host's saved connection. See [SECURITY.md](SECURITY.md) for security guidance.

## Pages

| Page | What it shows |
| --- | --- |
| **Overview** | Summary bar (today, period earnings, balance, GPUs rented), daily earnings chart, GPU rental card, next payout, System vitals and latest GPU readings. |
| **Machines** | Search and filters (GPU model, status, verification, listing state, sort), machine cards with five spec groups, terms chips, average earnings and expandable active contracts. |
| **Vitals** | Live host telemetry: CPU, memory, GPU, disk, network, sensors and Docker charts, latest GPU and container tables, source details and host switcher. |
| **Controls** | GPU **power limits** (per-GPU slider, Apply / Reset, default and range) and **GPU fans**: one Auto / Manual + speed slider per GPU driving all of its fans, with a **Show RPM** toggle for fan % and RPM readouts. |
| **Earnings** | Period figures, daily earnings chart, daily breakdown table and payout history with the next pending payout. |
| **Alerts** | Machine and host issues found in the available readings — offline machines, hot GPUs, low reliability, host reports and resource thresholds. |
| **Settings** | Alert trigger levels (GPU temperature, reliability, CPU, memory, root disk), offline and host-report switches, repeat cooldown, notification toggle, refresh cadence, appearance (dark / light), currency, period, the **Themes** gallery (nine themes: default Graphite stays solid; the eight image themes have full-frame wallpapers and glass panels) and one **Glass transparency** slider (0–100 %, hidden on Graphite) on every app. Saved on each device. |
| **Settings → Updates** | Installed version, **Check for updates** against the latest GitHub release and a one-click **Download & install** / **Install & restart** flow: the app downloads the release asset, verifies GitHub's SHA-256 digest, replaces itself and reopens. macOS swaps the `.app` bundle via a detached helper; Windows runs the setup silently and relaunches; Linux swaps the installed app and reopens it. Includes a release-notes link and a **Check automatically** toggle (on by default). |

### System vitals in the Overview

The **System vitals** panel shows seven tiles — CPU (with load average), RAM (used / total), busiest GPU (count + temperature), GPU power (combined draw), root disk, network (↓ / ↑) and Docker containers — plus a **Latest GPU readings** table with each GPU's utilization, VRAM, temperature and power, and the combined power draw. When there are no readings yet, or the host is disconnected, the panel links straight to the Vitals page.

### Alerts

| Condition | Source | Default threshold |
| --- | --- | --- |
| Machine offline | Vast.ai machine list | `online = false` |
| GPU temperature | Machine list / live reading | ≥ 85 °C |
| GPU hotspot | Per-GPU live reading, when available | ≥ 100 °C |
| GPU memory temperature | Per-GPU live reading, when available | ≥ 100 °C |
| Low reliability | Machine list | < 98 % |
| Host reports | Machine list | > 0 reports |
| Host CPU / RAM / root disk | Live reading | ≥ 95 % |

Notifications are deduplicated per condition and repeat at most every 6 hours while the condition persists.

## Repository layout

```
agent/                    Rust telemetry agent (protocol, metrics, installer)
desktop/
  mac/                    macOS app (SwiftUI): Overview, Machines, Vitals, Earnings, Alerts, Settings, widgets publishing
  widgets/                macOS WidgetKit extension: Overview, GPU fleet, Earnings, Host vitals
  native/                 Native Windows desktop app (C# .NET 8 + Avalonia) — also builds for Linux/macOS
  windows/                Linux desktop client (Python backend + HTML/CSS/JS) and the Windows installer scripts
  linux/                  Linux desktop packaging (launcher, install.sh, .desktop, build-linux.sh)
  themes.json             Theme palettes
  theme-art/              Theme banners and wallpapers
  Native.plist            shared macOS bundle metadata and version
  build-native            compiles and signs the macOS app + widget
  release-mac.sh          builds the universal macOS DMG/ZIP
.github/workflows/        CI: tests, builds all apps and publishes versioned releases
docs/                     screenshots and architecture notes
AGENTS.md                 guide for AI coding agents (commands, structure, workflow, boundaries)
Linux-Agent-Setup.md      agent install, update, uninstall and diagnostics guide
install-agent.sh          one-line agent installer
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for components, data flow, API surface and the security model. Working with an AI coding agent? Point it at [AGENTS.md](AGENTS.md).

## Build from source

| Target | Requirements | Command |
| --- | --- | --- |
| macOS app + widgets | Xcode or current Apple Command Line Tools | `sh desktop/release-mac.sh` |
| Windows native app + installer | .NET 8 SDK, Python 3.12 (build script), [Inno Setup 6](https://jrsoftware.org/isinfo.php) | `python desktop/windows/build.py` |
| Linux desktop app | `python3` (packaging only) | `sh desktop/linux/build-linux.sh` |
| Linux agent | stable Rust and a C toolchain | `cargo build --release --manifest-path agent/Cargo.toml` |

Packages are written to `dist/`. `desktop/windows/build.py` publishes the native app with `dotnet publish`, smoke-tests the executable (`--smoke`), then compiles the Inno Setup installer.

### Tests

```sh
python -B -m unittest discover -s desktop/windows -v      # backend + Vitals data
cargo test --manifest-path agent/Cargo.toml                # agent
cat desktop/windows/motion.js desktop/windows/app.js desktop/windows/vitals.js | node --check   # shared-scope JS check
sh -n install-agent.sh && sh -n agent/install-user.sh      # installer scripts
python3 -B agent/test_bootstrap_security.py -v             # signed manifest bootstrap
```

CI also runs `python3 agent/test-install.py` on the Linux agent tarball: it installs the agent through a pseudo-terminal, checks it answers HTTPS, runs `--update` and `--uninstall`.

## Releasing

Releases use a small incremental `0.x.y` scheme, one step at a time (0.2.20 → 0.2.21).

1. Bump the version in `desktop/Native.plist` (`CFBundleShortVersionString` and `CFBundleVersion`), `desktop/windows/monitor.py` (`VERSION`) and `desktop/native/VastMonitor.csproj` (`<Version>`), and add the `CHANGELOG.md` entry.
2. Open a PR from a `feat/<topic>` branch and wait for CI to be green; squash-merge it.
3. Tag the merge commit and push the tag:

```sh
git tag v0.x.y
git push origin v0.x.y
```

Pushing a `vX.Y.Z` tag runs the [build workflow](.github/workflows/build.yml): it tests everything, builds the macOS DMG/ZIP, the Windows installer, the Linux desktop tarball and the Linux agent packages, writes checksums, generates and signs `Vast-Monitor-release-manifest.json` and publishes the desktop release as GitHub's latest release, with the version's `CHANGELOG.md` section as its notes.

For an agent-only change, bump `agent/Cargo.toml` and add a section to [the agent changelog](agent/CHANGELOG.md). After the PR passes CI and merges, push the matching `agent-vX.Y.Z` tag. The workflow publishes only signed Linux agent assets and leaves the latest desktop release unchanged. Verify the signed assets before activating the new tag in `install-agent.sh` in a separate PR so the public installer never points to an unpublished tag.

Docs, installer-script and CI-only changes are not app updates: keep them under `## [Unreleased]` in the changelog and merge without bumping the version or tagging a release.

See [CHANGELOG.md](CHANGELOG.md) for the release history.

## Troubleshooting

- **macOS asks for Keychain access after upgrading** — older builds stored connections in Keychain. The system may ask permission to access an existing item.
- **Linux window does not open** — install a Chromium-based browser (Chromium, Chrome or Brave); the Linux client opens in a dedicated app window powered by it.
- **No Vitals data** — the agent only listens on private networks. Check the IP, port and that the host's firewall allows the connection from this Mac/PC. `ss -ltn | grep 9455` on the host shows whether the agent is listening.
- **Agent install fails** — the installer needs `curl`, `tar`, `python3`, `openssl` and `timeout` on the host and an interactive terminal for the password prompt; enabling controls also needs `sha256sum` and `setfacl`. Run it as the account that will own the agent. The one-line installer has no source fallback; building from a checkout also needs stable Rust and a C compiler.
- **Update an existing agent** — `curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --update` replaces the binary and restarts the service; the connection and Host ID stay the same. From a checkout, set `VAST_AGENT_TRUSTED_SHA256` to the verified binary digest to refresh the control helper.
- **Payout history missing** — the Vast.ai key needs `billing_read`.
- **A machine shows `—` for specs** — the Vast.ai API omits fields for machines that never reported them; the app shows what is available.

## Contributing

Contributions are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) for the development setup, tests and pull request checklist, and [AGENTS.md](AGENTS.md) for the repository guide used by AI coding agents. Please report security issues privately as described in [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE) © Vast Monitor contributors
