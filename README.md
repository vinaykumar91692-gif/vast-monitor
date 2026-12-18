# Vast Monitor

Vast Monitor is a desktop dashboard for Vast.ai hosts. Review your fleet, earnings and alerts, then open **Vitals** for live hardware telemetry from your Linux machines. The macOS, Windows and Linux desktop apps share one design and feature set.

| App | Download | Requirements |
| --- | --- | --- |
| macOS | [Disk image][mac-dmg] · [ZIP][mac-zip] | macOS 14 or later, Apple silicon or Intel |
| Windows | [Installer][win] | Windows 10 or 11 x64 with Microsoft Edge, Chrome or Brave |
| Linux | [Desktop app][linux] | x86_64 with `python3` and Chromium, Chrome or Brave |
| Linux agent | [Release assets][releases] · [Host setup](Linux-Agent-Setup.md) | Linux x86_64 or ARM64, private network access from the desktop |

Current assets and their SHA-256 checksums are published together on [GitHub Releases][releases]. The Mac app is ad hoc signed, the Windows EXE and installer are unsigned, and the Linux build is a signed-free tarball with an install script.

## What's inside

- **Overview** — today's and period earnings, account balance and rented GPUs, a daily earnings chart, the GPU rental panel with next payout, and **System vitals** with seven live tiles (CPU, RAM, busiest GPU, GPU power, root disk, network, Docker) plus the latest per-GPU readings table.
- **Machines** — filterable machine cards with GPU / CPU / network / storage / motherboard details, offer terms, average earnings and expandable active contracts.
- **Vitals** — CPU, RAM, GPU, storage, network, sensor and Docker charts with live streaming, range filters and per-GPU / per-container views.
- **Earnings** — period figures with GPU rental / storage / bandwidth legends, daily earnings chart, daily breakdown table (GPU, storage, upload, download) and **Payout history** with the next pending payout.
- **Alerts & notifications** — desktop notifications when a machine goes offline, a GPU reaches 85 °C, reliability drops below 98%, or host CPU / RAM / disk usage reaches 95%. On macOS these are system notifications; on Windows and Linux they use desktop notifications from the app window (**Enable alerts** in the header, or allow when your browser asks).
- **Windows widgets** — on macOS, add **Vast Monitor** widgets from the desktop's Edit Widgets gallery: Overview (Large / Extra Large), GPU fleet, Earnings and Host vitals.

## Connect

1. Open the desktop app and choose **Connect Vast.ai** to use an API key for the fleet, earnings and alerts. Read-only keys work for monitoring. Confirmed host changes require `machine_write` and payouts require `billing_read`.
2. Install the [Linux agent](Linux-Agent-Setup.md) on each host, or use an existing Beszel Hub.
3. Open **Vitals → Connect host**. For a direct agent enter its private IPv4 address, port and password, then compare the **Host ID** displayed by the app with the one on the host. For Beszel, enter the Hub address, port, system name and user credentials.
4. Choose **Add or update host** to save another machine. Use **Switch host** to change the dashboard. The app restores the last selected host and your Vast.ai account when reopened.

macOS stores credentials in Keychain and Windows encrypts them with DPAPI for your Windows account. On Linux, saved credentials live in `~/.local/share/Vast Monitor` with owner-only permissions. **Forget this host** removes the selected machine's saved connection. **Disconnect** in the Vast.ai account dialog removes the saved API key.

### Install on Linux

```sh
tar -xzf Vast-Monitor-Linux-x64.tar.gz
./install.sh          # installs to ~/.local/share/vast-monitor + app menu entry
vast-monitor          # or launch "Vast Monitor" from your app menu
```

The Linux app opens in a Chromium-based browser window (Chromium, Chrome or Brave). Install one with your distribution's package manager if it is missing.

## Read Vitals

The latest GPU table shows utilization, VRAM, temperature and power for each reporting device. Combined GPU power sums readings from the same sample, with partial totals labeled when a card has no power reading. Charts show live activity or the last hour, with filters for individual GPUs and containers. System metrics cover CPU, RAM, root disk, network and available sensors. Hardware support, permissions and the selected source determine which readings a host can report.

## Build from source

| Target | Command |
| --- | --- |
| macOS, with Xcode or current Apple Command Line Tools | `sh desktop/release-mac.sh` |
| Windows, with x64 CPython 3.12, .NET Framework 4.x and [Inno Setup 6](https://jrsoftware.org/isinfo.php) | `python desktop/windows/build.py` |
| Linux desktop, with `python3` | `sh desktop/linux/build-linux.sh` |
| Linux agent, with stable Rust and a C toolchain | `cargo build --release --manifest-path agent/Cargo.toml` |

Desktop packages appear in `dist/`. The [build workflow](.github/workflows/build.yml) tests the clients and Linux agent, packages all apps, and publishes versioned releases when a `v*` tag is pushed.

## Versioning

Releases follow a small incremental `0.x.y` scheme starting at `v0.1.0` — features bump the minor version, fixes bump the patch version. Every release is built and published by the workflow above.

## License

[MIT](LICENSE) © Vast Monitor contributors.

[releases]: https://github.com/vinaykumar91692-gif/vast-monitor/releases
[mac-dmg]: https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-macOS.dmg
[mac-zip]: https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-macOS.zip
[win]: https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-Setup-Windows-x64.exe
[linux]: https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-Linux-x64.tar.gz
