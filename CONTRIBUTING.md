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
| Windows / Linux client | `desktop/windows/` |
| Linux packaging | `desktop/linux/` |
| Linux agent | `agent/` |
| CI & releases | `.github/workflows/build.yml` |

## Pull requests

- Keep each PR focused on one change and describe the user-visible effect.
- Match the existing visual style: the three desktop apps share one design — dark/light palette, rounded panels, tabular numerals. If you change shared UI, update both `desktop/mac/` and `desktop/windows/`.
- Bump the version only in release PRs, in both `desktop/Native.plist` (`CFBundleShortVersionString` / `CFBundleVersion`) and `desktop/windows/monitor.py` (`VERSION`).
- Add a `CHANGELOG.md` entry under **Unreleased** for user-visible changes.
- Make sure tests pass (`python -B -m unittest discover -s desktop/windows -v` and `cargo test --manifest-path agent/Cargo.toml`) and that `node --check desktop/windows/*.js` is clean.
- CI must be green. The workflow builds all four platforms on every PR.

## Reporting bugs / requesting features

Use the issue templates. For bugs please include the app version (footer in the desktop app or the release tag), platform and exact steps to reproduce. Do **not** include API keys, passwords or Host IDs in issues.

## Security

Please do not open public issues for security problems — see [SECURITY.md](SECURITY.md).

## Code of conduct

Be kind and constructive. Harassment or personal attacks are not welcome.
