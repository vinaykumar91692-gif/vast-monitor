## [0.1.4] - 2026-12-24

- The installer and updater now enable systemd user lingering (`loginctl enable-linger`) so the agent keeps running after you log out of the host instead of disconnecting Vitals.

## [0.1.3] - 2026-12-24

- The agent now reports `docker_status` (disabled/failed/starting/ok) and `docker_metadata_status` (ok/failed) so desktop apps can explain an empty Docker section instead of showing a silent blank.

# Vast Monitor agent changelog

## [0.1.2] - 2026-12-24

- Vitals now reports memory cache and buffers (same breakdown as `free`) so macOS, Windows and Linux can show it alongside used memory.

## [0.1.1] - 2026-12-24

- Fixed an issue where repeated NVIDIA hotspot and VRAM temperature probes could exhaust the agent's open-file limit and make live GPU, disk, and sensor readings disappear. A stuck optional probe no longer stops base telemetry.
