# Vast Monitor agent changelog

## [0.1.1] - 2026-12-24

- Fixed an issue where repeated NVIDIA hotspot and VRAM temperature probes could exhaust the agent's open-file limit and make live GPU, disk, and sensor readings disappear. A stuck optional probe no longer stops base telemetry.
