# Vast Monitor Agent

The Rust agent monitors CPU, memory, swap, load, disk, network, NVIDIA GPUs, readable sensors and optional Docker containers on a Linux host. It serves live readings and up to an hour of minute samples over HTTPS.

See the [Linux agent setup guide](../Linux-Agent-Setup.md) for installation, the Host ID and service management.

```sh
cargo test --manifest-path agent/Cargo.toml
cargo build --release --manifest-path agent/Cargo.toml
```
