# Vast Monitor

Vast Monitor is a desktop dashboard for Vast.ai hosts. Review your fleet, earnings and alerts, then open **Vitals** for live hardware telemetry from your Linux machines.

| App | Download | Requirements |
| --- | --- | --- |
| macOS | [Disk image][mac-dmg] · [ZIP][mac-zip] | macOS 14 or later, Apple silicon or Intel |
| Windows | [Portable EXE][win] | Windows 10 or 11 x64 with Microsoft Edge, Chrome or Brave |
| Linux agent | [Release assets][releases] · [Host setup](Linux-Agent-Setup.md) | Linux x86_64 or ARM64, private network access from the desktop |

The current assets and their SHA-256 checksums are published together on [GitHub Releases][releases]. The Mac app is ad hoc signed and the Windows EXE is unsigned.

## Connect

1. Open the desktop app and choose **Connect Vast.ai** to use an API key for the fleet, earnings and alerts. Read-only keys work for monitoring. Confirmed host changes require `machine_write` and payouts require `billing_read`.
2. Install the [Linux agent](Linux-Agent-Setup.md) on each host, or use an existing Beszel Hub.
3. Open **Vitals → Connect host**. For a direct agent enter its private IPv4 address, port and password, then compare the **Host ID** displayed by the app with the one on the host. For Beszel, enter the Hub address, port, system name and user credentials.
4. Choose **Add or update host** to save another machine. Use **Switch host** to change the dashboard. The app restores the last selected host and your Vast.ai account when reopened.

macOS stores credentials in Keychain. Windows encrypts them for your Windows account. **Forget this host** removes the selected machine's saved connection. **Disconnect** in the Vast.ai account dialog removes the saved API key.

## Read Vitals

The latest GPU table shows utilization, VRAM, temperature and power for each reporting device. Combined GPU power sums readings from the same sample, with partial totals labeled when a card has no power reading. Charts show live activity or the last hour, with filters for individual GPUs and containers. System metrics cover CPU, RAM, root disk, network and available sensors. Hardware support, permissions and the selected source determine which readings a host can report.

## Build from source

| Target | Command |
| --- | --- |
| macOS, with Xcode or current Apple Command Line Tools | `sh desktop/release-mac.sh` |
| Windows, with x64 CPython 3.12 and .NET Framework 4.x | `python desktop/windows/build.py` |
| Linux, with stable Rust and a C toolchain | `cargo build --release --manifest-path agent/Cargo.toml` |

Desktop packages appear in `dist/`. The [build workflow](.github/workflows/build.yml) tests the Windows client and Linux agent, packages both desktop apps, and publishes versioned releases.

[releases]: https://github.com/vinaykumar91692-gif/vast-monitor/releases
[mac-dmg]: https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-macOS.dmg
[mac-zip]: https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-macOS.zip
[win]: https://github.com/vinaykumar91692-gif/vast-monitor/releases/latest/download/Vast-Monitor-Windows-x64.exe
