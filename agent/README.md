# Vast Monitor Agent

The Vast Monitor agent monitors CPU, memory, swap, load, disk, network, NVIDIA GPUs, readable sensors and optional Docker containers on a Linux host, and can control GPU power limits and fan speeds. It serves live readings and up to an hour of minute samples over HTTPS.

## GPU temperatures

For NVIDIA cards, `stats.g["<index>"]` contains `hotspot_temp` and `memory_temp` in degrees Celsius, with `null` for an unavailable or ambiguous sensor. The existing `nvidia-smi` query supplies the PCI address used to associate the card with read-only Linux hwmon files; only explicitly labelled hotspot/junction and memory/VRAM sensors are used. Access depends on driver support and ordinary read permissions; no privilege changes are made. This path may return null on NVIDIA drivers that do not expose those sensors through hwmon.

The agent also reads AMD GPU temperatures (including `junction` as hotspot and `mem` as memory temperature) through `amdgpu` hwmon files, matched to each GPU by PCI address. For NVIDIA, it uses read-only NVAPI thermal channels and, where the GPU architecture and VRAM type are positively identified, undocumented register reads for Blackwell hotspot and GDDR6X/GDDR7 memory temperatures. These NVIDIA paths are adapted from MIT-licensed [LACT](https://github.com/ilya-zlobintsev/LACT) (Copyright 2023 Ilya Zlobintsev), implemented directly in Rust; no third-party daemon is needed. The driver may deny these reads; the agent never requests privileges or changes security settings, and reports `null` when a reading cannot be trusted. Some GPUs/drivers do not expose these sensors. These paths have fixture tests but have not been validated on physical NVIDIA or AMD hardware.

## GPU power and fan control

The Vitals page of the desktop apps adds two cards through the agent:

- **GPU power limits** — `GET/POST /v1/power`, per-GPU limit/default/min/max through `nvidia-smi -pl`.
- **GPU fans** — `GET/POST /v1/fans`, one Auto/Manual speed control per GPU through NVML. Motherboard / system fan control is not part of the agent or the apps.

Changing limits or fan speeds needs root on the host. The installer can enable a small helper instead of running the whole agent as root: a root-owned setuid copy of the agent binary at `/usr/local/libexec/vast-monitor-agent-helper`, with a named-user ACL granting execute-only access to the installing account (`root:root`, setuid, exact ACL) and no sudoers rule. Elevated invocations accept only `--control …`; the helper validates every argument, clears its environment, checks its own root-owned restricted permissions and changes only GPU power limits or GPU fans.

Controls are enabled against an expected SHA-256 digest supplied in `VAST_AGENT_TRUSTED_SHA256`. The one-line installer computes this variable from the agent binary inside the signed-manifest-verified release archive before running the packaged installer, so answering **yes** at the prompt or using `--enable-controls` works without extra setup. For a manual enable from a checkout, set `VAST_AGENT_TRUSTED_SHA256` to the SHA-256 of the installed `~/.local/bin/vast-monitor-agent` binary obtained from an independently trusted source: verify `Vast-Monitor-Agent-linux-<arch>.tar.gz` against the signed `Vast-Monitor-release-manifest.json`, extract `agent/vast-monitor-agent`, and hash that file with `sha256sum`. Do not treat the adjacent `.sha256` asset as independent proof. If the digest does not match the staged helper, the existing helper is left untouched.

```sh
# via the installer (the verified digest is supplied automatically)
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --enable-controls
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --disable-controls

# from a checkout, as the agent account; the script invokes sudo itself
VAST_AGENT_TRUSTED_SHA256=<64-hex-digest> ./install-user.sh --enable-controls
./install-user.sh --disable-controls
```

`--update` refreshes the helper copy along with the agent binary when the one-line installer supplies the verified digest. From a checkout without `VAST_AGENT_TRUSTED_SHA256`, an existing restricted helper is kept unrefreshed; legacy group-writable or world-accessible helpers are revoked and controls are disabled. `--update`, `--disable-controls` and `--uninstall` remove the obsolete `/etc/sudoers.d/vast-monitor-agent` rule whenever no helper remains or controls are disabled. `--uninstall` removes the helper and any stale sudoers rule. When the helper is missing the cards stay visible in read-only mode with the reason.

## Install on the host

```sh
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh
```

The installer asks for the host’s private IPv4 address, port (default 9455) and a password, installs the release binary to `~/.local/bin/vast-monitor-agent`, creates `~/.config/vast-monitor-agent/` (password, certificate, settings) and starts a systemd user service — or a background process when there is no user systemd session. It prints the Host ID to compare in the app: **Vitals → Connect host → Direct agent**. The installer also asks whether to allow GPU power and fan control; if yes it enables the restricted helper using the verified digest. The agent controls GPU power limits and GPU fans only; motherboard / system fan control is not supported.

```sh
# update the binary and restart, keeping the address, certificate and Host ID
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --update
# allow or revoke GPU power and fan control (installs/removes the restricted root helper; no sudoers rule)
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --enable-controls
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --disable-controls
# stop the agent and remove its service, binary and configuration
curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh -s -- --uninstall
```

From a checkout of this repository run `./install-user.sh` to install, `./install-user.sh --update` to upgrade or `./install-user.sh --uninstall` to remove the agent. Install options: `PRIVATE_IPV4 [PORT] [--docker|--no-docker] [--no-service] [--controls|--no-controls]`.

Full guide, options and diagnostics: [Linux agent setup](https://github.com/vinaykumar91692-gif/vast-monitor/blob/main/Linux-Agent-Setup.md).

## Build and test

```sh
cargo test --manifest-path agent/Cargo.toml
cargo build --release --manifest-path agent/Cargo.toml
```
