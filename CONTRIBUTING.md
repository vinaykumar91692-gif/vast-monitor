# Contributing to Vast Monitor

Thanks for taking the time to contribute! Bug reports, fixes, documentation and new ideas are all welcome.

## Getting started

1. Fork and clone the repository.
2. Check that your toolchain matches the area you want to work on:
   - **macOS app**: Xcode 16 or current Apple Command Line Tools on macOS 14+.
   - **Windows / Linux desktop app**: Python 3.10+ (the Windows build needs x64 CPython 3.12 and Inno Setup 6).
   - **Linux agent**: current stable Rust with a C compiler.
3. Run the relevant tests before making changes:

```sh
python -B -m unittest discover -s desktop/windows -v
cargo test --manifest-path agent/Cargo.toml
```

## Repository map

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full component overview.

| Area | Path |
| --- | --- |
| macOS app | `desktop/mac/` |
| macOS widgets | `desktop/widgets/` |
| Native Windows app | `desktop/native/` |
| Linux desktop client + Windows installer scripts | `desktop/windows/` |
| Linux packaging | `desktop/linux/` |
| Themes and wallpapers | `desktop/themes.json`, `desktop/theme-art/` |
| Linux agent | `agent/` |
| CI & releases | `.github/workflows/build.yml` |

## Pull requests

- Work on a `feat/<topic>` branch and open a pull request; keep each PR focused on one change and describe the user-visible effect.
- Match the existing visual style: the three desktop apps (`desktop/mac/`, `desktop/native/` and the Linux client in `desktop/windows/`) share one design — dark/light palette, rounded panels, tabular numerals, same pages, labels, controls and formatting. If you change shared UI, change all three in the same PR.
- Bump the version only in release PRs, in `desktop/Native.plist` (`CFBundleShortVersionString` / `CFBundleVersion`), `desktop/windows/monitor.py` (`VERSION`) and `desktop/native/VastMonitor.csproj` (`<Version>`), and add the matching `CHANGELOG.md` entry. Docs, installer-script and CI-only changes are not app updates — keep them under `Unreleased` and do not bump the version.
- Add a `CHANGELOG.md` entry for user-visible changes — under **Unreleased** while developing; the release PR moves it into the version section together with the version bump.
- Make sure tests pass (`python -B -m unittest discover -s desktop/windows -v`, `cargo test --manifest-path agent/Cargo.toml`), the browser scripts pass the shared-scope `node --check` check from the workflow, and the installer scripts pass `sh -n`.
- CI must be green. The workflow builds every platform and the agent on every PR.
- Working with an AI coding agent? Point it at [AGENTS.md](AGENTS.md) — it has the exact commands, structure, workflow and boundaries.

## Reporting bugs / requesting features

Use the issue templates. For bugs please include the app version (Settings → Updates in the desktop app, or the release tag), platform and exact steps to reproduce. Do **not** include API keys, passwords or Host IDs in issues.

## Security

Please do not open public issues for security problems — see [SECURITY.md](SECURITY.md).

## Code of conduct

Be kind and constructive. Harassment or personal attacks are not welcome.
