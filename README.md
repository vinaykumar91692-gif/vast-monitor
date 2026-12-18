# Vast Monitor

Vast Monitor is a SwiftUI dashboard for Vast.ai and Linux host telemetry. The macOS app runs on Apple silicon and Intel Macs with macOS 14 or later. The Rust agent runs on the Linux host and sends CPU, memory, storage, network, NVIDIA GPU, sensor and optional Docker readings directly to the app over HTTPS.

## Install the Linux agent

On the Linux host, run:

```sh
curl -fsSLo install-vast-agent.sh https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh
sh install-vast-agent.sh
```

Choose the host IP and port, then set a password. The installer prints a certificate fingerprint for first connection. See [agent setup](Linux-Agent-Setup.md) for prerequisites and manual startup.

## Install the macOS app

Download [Vast-Monitor.dmg](Vast-Monitor.dmg), open it, and drag **Vast Monitor** into Applications. The app is ad hoc signed.

Open **Vitals → Connect host → Direct agent**. Enter the host IP, port, and password. On the first connection, compare the certificate fingerprint with the one displayed by the host installer before trusting it.

## Build from source

Download the [macOS source](Vast-Monitor-macOS-source.tar.gz) or [Linux agent source](Vast-Monitor-Agent-source.tar.gz).

On a Mac with current Apple Command Line Tools, run `sh desktop/release-mac.sh` to compile both architectures and write the DMG and ZIP to `dist`.

On Linux with stable Rust, Cargo and a C toolchain, run `cargo test --manifest-path agent/Cargo.toml` and `cargo build --release --manifest-path agent/Cargo.toml`.
