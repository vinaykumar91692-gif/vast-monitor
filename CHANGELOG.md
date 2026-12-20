# Changelog

All notable changes to Vast Monitor are documented here. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project follows a small incremental `0.x.y` versioning scheme starting from `v0.1.0`.

## [Unreleased]

## [0.2.22] - 2026-12-20

### Added
- **GPU power control** on the **Vitals → Graphics** section of macOS, Windows and Linux: a **GPU power limits** card with one row per GPU — live limit, default and range, a compact theme-accent slider, **Apply** and **Reset** (back to the default limit). Limits are applied on the host with `nvidia-smi`.
- **Full system fan control** on the **Vitals** page of macOS, Windows and Linux: a new **Fans** section listing GPU fans (each fan of each GPU through NVML), motherboard CPU / system fans (hwmon PWM channels with their tachometers) and any read-only fan sensors. Every controllable fan has an **Auto / Manual** toggle and a speed slider; read-only fans show **Read only**. Fan speeds are read live and refreshed with the vitals.
- **Vast Monitor agent** (host side): new authorized endpoints `GET/POST /v1/power` and `GET/POST /v1/fans`. Changes go through a small root helper — `/usr/local/libexec/vast-monitor-agent-helper` plus a sudoers rule limited to `vast-monitor-agent-helper --control …` — so the agent service keeps running as your user instead of root. The interactive installer asks whether to enable GPU power and fan control (or run `sudo ./install-user.sh --enable-controls`); `--disable-controls` revokes it and `--uninstall` removes it. The update command keeps the helper in step with the binary.
- When the connected agent is older, the host is a Beszel Hub, or the control helper is not enabled, the two cards stay visible with the reason instead of disappearing.

### Changed
- The Vitals page now requires re-installing (or updating) the Vast Monitor agent on the host to show the two new cards.
- **One-line agent install** on the host, shown right in the README, `agent/README.md` and [Linux-Agent-Setup.md](Linux-Agent-Setup.md): `curl -fsSL https://raw.githubusercontent.com/vinaykumar91692-gif/vast-monitor/main/install-agent.sh | sh`.
- **Agent update and uninstall commands**: the installer now accepts `--update` (downloads the latest release binary, verifies its checksum, replaces `~/.local/bin/vast-monitor-agent` and restarts the systemd user service or background process with the saved address, port and Docker setting — certificate, password and Host ID stay the same) and `--uninstall` (stops the agent and removes the service, binary and `~/.config/vast-monitor-agent`). Use `… | sh -s -- --update` / `… | sh -s -- --uninstall`, or `./install-user.sh --update` / `--uninstall` from a checkout.
- **`AGENTS.md`** — a repository guide for AI coding agents: commands, testing, project structure, the one-UI rule, code pitfalls, git workflow and boundaries.
- **Linux desktop app** gets a copy-paste install command and **Linux Overview / Vitals screenshots** in the README.

### Fixed
- **Agent installer**: when the systemd user service cannot be enabled or restarted, the installer now falls back to a background process instead of aborting (the unit file is removed and the agent keeps running with the saved settings).
- **Linux client**: the Vitals charts (CPU, RAM, GPU utilization, VRAM, power, temperature, storage, network, Docker) no longer overflow their cards — the plot SVG now keeps the 138 px plot height instead of growing to its 1:1 aspect ratio, so traces, time labels and legends sit inside each card as on macOS and Windows.
- README and docs corrected: the Settings page row now lists the single **Glass transparency** slider (0–100 % on every app), the Windows build check is `--smoke` (not `--self-test`), the release steps include `desktop/native/VastMonitor.csproj`, and `docs/ARCHITECTURE.md` / `CONTRIBUTING.md` describe the native Windows app, the Linux client and the agent lifecycle accurately.
- Release notes now show the `CHANGELOG.md` section of the released version instead of a bare compare link.
- Release workflow: the publish job now checks out `CHANGELOG.md` before building the release notes (it previously ran in an empty workspace and failed before creating the release).

## [0.2.21] - 2026-12-19

### Removed
- **Bottom footer bar removed from every page** on all three apps: the exchange-rate line (`₹… per USD`) and the `Vast.ai console` link that sat at the bottom of the macOS, Windows and Linux apps are gone. Windows and Linux also stop showing the version label there — the version stays in Settings → Updates. On the Linux Vitals page, the host source and address remain in the host header (no longer repeated in the footer).
- Native Windows: exporting a CSV now reports the saved file path in the notice line under the page title instead of the removed footer.

## [0.2.20] - 2026-12-19

### Changed
- **One Glass slider.** Glass blur and Glass transparency are now a single **Glass transparency** slider (0–100 %) on macOS, Windows and Linux. Blur follows the slider: 0 % is the default frosted glass (16 pt / 16 px), 100 % is nearly clear with no blur behind panels. The separate Glass blur control is gone from macOS and Linux settings; the native Windows app already had the single slider.
- The slider now visibly changes the glass as it moves in both appearances: tint strength drops toward 12 % and the blur eases out, while the reader scrim keeps text readable.


## [0.2.19] - 2026-12-19

### Added
- **Native Windows Vitals page now mirrors the macOS page**: host header panel (name, source · address · last reading time, time-range picker Live/15 minutes/1 hour/6 hours/12 hours/24 hours, Live/Stale chip, connection menu with Add or update host / Forget this host), System charts (CPU usage, RAM usage with used/total), Graphics section (All GPUs filter, Latest GPU readings table with Combined draw, GPU utilization, VRAM usage, GPU power, GPU temperature), Storage and network (Root disk usage, Host network, Load average) and Docker (Docker CPU usage, Docker RAM usage, Containers reporting card) with per-series legends.
- **Chart hover readouts** in the native Windows app: hovering a Daily earnings bar highlights it, draws a dashed rule and swaps the card's header label for the day and amount; hovering any Vitals chart draws a dashed rule, dots and a tooltip (time + per-series values) and updates the big value / legend accordingly.
- **Sharp header restyle** for the native Windows app to match macOS: brand capsule with the V logo, tab icons (grid, monitor, pulse, bars, bell, gear), right capsule with sun/moon and bell icon buttons plus the account pill, page title in a glass capsule, round refresh icon button.
- **Glass transparency on macOS and Linux**: Settings → Appearance now has a Glass transparency slider (0–100 %) next to Glass blur, applied to panels and capsules; `theme.glassStrength(dark:transparency:)`; web `settings.glassTransparency` + `--glass-mix`.

### Changed
- Native Windows Glass transparency slider now goes to 100 % and the panels reach 12 % fill at the top end (was capped at 90 % / 20 %); the slider itself is a compact theme-accent control (custom track and thumb, value readout right) instead of the OS-default full-width slider. macOS and web use the same 12 % floor.
- **Text stays readable at high transparency**: a reader scrim (black in dark appearance, white in light) is blended under every glass panel and header capsule as Glass transparency rises, so panels can go down to 12 % tint and still show the wallpaper while labels, values and chrome text remain legible on bright wallpapers (e.g. Sakura Pop dark).
- Native Windows: page changes reset the scroll position to the top.


## [0.2.18] - 2026-12-19

### Changed
- **Sharp, crystal-clear theme wallpapers at 2880×1800** (retina-ready, one file per theme `bg/<id>.jpg` shared by dark and light):
  - the six generated wallpapers (Sakura Pop, Solar Charge, River & Stone, Gold Rush, Campaign Red, Playroom) were 1344×832 upscales; they are now super-resolved 4× with Real-ESRGAN (`realesrgan-x4plus-anime`, ncnn-vulkan) and downsampled to 2880×1800 — crisp line art instead of soft edges;
  - Terminal Green is rebuilt from the clean 5120×2880 Matrix code-rain original (bottom watermark strip cropped); Arc Reactor from the 5120×2880 Iron Man Mark VII artwork with the corner signature patched out;
  - the 1440×900 per-appearance duplicates were removed, so the apps only ship one sharp wallpaper per theme.
- Theme `glass` strengths recomputed against the new wallpapers (unchanged except +0.01 for Solar Charge, Gold Rush, Campaign Red).


## [0.2.17] - 2026-12-19

### Fixed
- **Theme glass readability (macOS, native Windows, Linux).** Panel and capsule fill strength is now per theme and per appearance (`glass.dark` / `glass.light` in `desktop/themes.json`), derived from the wallpaper's brightest and darkest regions so text keeps a readable contrast over every wallpaper. Previously a flat fill (0.14 dark / 0.56 light) left light text nearly invisible on bright themes in dark mode (Sakura Pop, Playroom, Solar Charge, Gold Rush, Campaign Red, River & Stone) and made light mode look milky. Now e.g. Sakura Pop dark 0.82, Playroom dark 0.91, Solar Charge dark 0.87, Arc Reactor 0.72; light 0.60–0.68 except the bright pastel themes (0.34) which need no tint.
- Lead (inverted) figure cards use the solid accent colour so their text always passes contrast.
- **macOS wallpaper alignment.** The glass backdrop is drawn from the window wallpaper's own canvas geometry in window-global coordinates instead of the safe-area content size, so the picture behind every panel, capsule and headline lines up exactly with the crisp wallpaper around it (it was ~3% larger and vertically offset before).
- Default Glass blur is now 16 pt (was 24) on macOS and the web client.
- Native Windows app: panel opacity = the theme's glass strength reduced by the Glass transparency slider (default 0; the old default 62 migrates to 0).
- Linux client: `--glass-mix` follows the selected theme's glass strength; the Glass blur default is 16 px.


## [0.2.16] - 2026-12-19

### Added
- **Native Windows: Glass transparency slider** in Settings → Appearance & format (0–90%, default 62%) for every non-default theme. It updates panel and control opacity live while dragging and is saved in the native settings store. Hidden for the classic Graphite theme.
- The transparency/blur adjuster now has **no tick marks / middle lines** in any app: macOS uses a continuous SwiftUI slider (no step ticks), native Windows sets `TickPlacement=None` and `TickFrequency=0`, and the web range input stays tick-free.

## [0.2.15] - 2026-12-19

### Fixed
- **Physical mouse clicks now reach buttons.** Glass background layers now have hit-testing disabled (and the blurred wallpaper copy explicitly ignores hit testing), so the full-window blurred image inside panel/header backdrops no longer intercepts pointer clicks. Earlier only accessibility actions worked; real clicks now match them.
- **Default Graphite/Vast theme restored to classic:** solid background colour, opaque panels, no wallpaper image and no backdrop blur. Image backgrounds and the Glass blur slider remain only for the eight other themes. The macOS, native Windows and web clients all skip wallpapers/glass for Graphite; the blur slider is hidden there.

## [0.2.14] - 2026-12-19

### Added
- **Glass blur slider** in Settings → Appearance on macOS (0–48 pt) and in Settings on the web client. Panels now draw a live blurred copy of the current theme wallpaper clipped to their shape, so changing the slider immediately changes the backdrop blur; setting it to 0 pt leaves crystal-clear tinted glass with the specular highlight and border intact.

### Changed
- **Full clear wallpapers with no overlays.** Every `bg/<id>-{dark,light}.jpg` is now a full-frame 1440×900 clear image — no colour wash, fade or band edge. The seven non-online themes gained new full-frame 1344×832 wallpapers generated with Z-Image-Turbo (recorded in `prompts.json`), Arc Reactor uses the cleaned 5K Iron Man artwork, and Terminal Green uses a clean 5K Matrix code-rain wallpaper (watermark strip cropped, no person).
- Light mode keeps the full-colour wallpaper and now places the brand, page title, navigation tabs, title actions and footer on glass capsules; light glass tint is raised so dark text stays readable over any wallpaper.
- Panel content now anchors to the top-left of stretched cards (fixes the Refresh card sitting low when the Appearance card is taller).
- Removed the remaining “Community-inspired …” wording from the Themes hint in every app.

## [0.2.13] - 2026-12-19

### Added
- **In-app updates** in Settings → Updates across macOS, Windows and Linux.
  - Checks the latest GitHub release, shows the new version and offers **Download & install…** (macOS/Windows) or **Install & restart** (Linux) alongside the manual download and release-notes links.
  - Downloads the platform asset from GitHub and verifies its published `sha256:` digest before touching the installed files.
  - macOS verifies the extracted bundle identifier and version, swaps the `.app` through a detached helper after exit, clears quarantine and relaunches. Windows checks the `Setup.exe` digest, starts the Inno Setup installer silently (`/SILENT /CLOSEAPPLICATIONS`), waits for it and relaunches Vast Monitor; Linux extracts the tarball, verifies its digest, swaps the installed `app/` directory and relaunches.
  - Install actions are disabled while an update is downloading/installing and show clear progress or failure messages.
- macOS in-app update was verified end-to-end against the published v0.2.12 zip: a 0.2.11 build downloaded it, passed digest and bundle validation, replaced itself and relaunched as 0.2.12.

## [0.2.12] - 2026-12-19

### Fixed
- Theme gallery overflow on macOS: image sizing no longer widens adaptive grid cells; cards stay inside the panel at narrow and wide window sizes.
- Switching themes (or dark/light) no longer scrolls Settings back to the top in the native Windows and web clients; macOS already preserves position.
- Removed the “Inspired by …” subtitle from theme cards in every app.
- Arc Reactor art now uses movie-accurate Iron Man Mark VII artwork; Terminal Green no longer contains a person, using a clean Matrix code-rain wallpaper.

### Changed
- Theme wallpapers are now sharp clear artwork in the background (no blur), with all dashboard panels rendered as glass surfaces (macOS `.ultraThinMaterial`, Avalonia translucent panels, CSS `backdrop-filter`) and readable text maintained by tinted glass layers.
- Reworked theme palettes for distinct hues: Arc Reactor steel-blue/cyan, Terminal Green black/neon green, Solar Charge deep violet/tangerine, River & Stone forest/clay, Gold Rush navy/coin-gold, Campaign Red wine/ivory, Playroom deep teal/sun-yellow, Sakura Pop plum/cyan; light variants are separately tinted (ice blue, mint, peach, parchment, butter, ivory, pink, blush).
- Added high-resolution 1440×900 theme wallpapers under `desktop/theme-art/bg/`; all three apps and the Linux tarball include them.
- Header filter/actions cluster on macOS now sits in a glass capsule for readability over artwork.

## [0.2.11] - 2026-12-19

### Added
- **Community themes in every app** (`Settings → Themes` on macOS, native Windows and Linux): a responsive gallery of preview cards with original header art.
  - Eight community-picked themes beyond Graphite: **Arc Reactor** (Avengers, by sw2), **Terminal Green** (The Matrix, by sw2), **Solar Charge** (Dragon Ball Z, by sw2), **River & Stone** (Pocahontas, by Unrented), **Gold Rush** (DuckTales, by SHSWMSataDenter), **Campaign Red** (MAGA, by shang), **Playroom** (Teletubbies, by shang) and **Sakura Pop** (waifu, by shang — referenced against CrystalDiskMark's mascot-edition layouts).
  - Each theme carries its own dark and light palette (`desktop/themes.json`): tinted background, panel, accent and chart colours, plus a wide header illustration (`desktop/theme-art/art/<id>.png`, 1080×300). Art was generated locally with Z-Image-Turbo via `mflux`; prompts and seeds are recorded in `desktop/theme-art/prompts.json`. No stock or third-party artwork is bundled.
  - macOS: `desktop/mac/Theme.swift`, `ThemeGallery` in `Settings.swift`; theme applied through the `monitorTheme` environment value (root tint, tab pill, cards, chart accent, background and panels). `colorTheme` is stored in `UserDefaults` and the art/themes JSON are copied into the app bundle by `desktop/build-native`.
  - Native Windows: `desktop/native/Theme.cs`, embedded `themes.json` and Avalonia resources; `Store.Data.ColorTheme` persisted as `colorTheme`; `Ui.ApplyTheme(light, theme)` derives control and line colours from the panel and applies the accent; Settings gallery cards show the art.
  - Linux/web client: `GET /themes.json` and `/theme-art/<id>.png`; `app.js` loads the catalogue, applies palette variables (`--bg`, `--panel`, `--accent`, etc.) and renders the theme cards in Settings; `settings.colorTheme` persisted in `localStorage`. The Linux tarball now includes the themes and art.
- README: community themes listed under features and Settings.

## [0.2.10] - 2026-12-18

### Added
- **Motion in the native Windows app**, matching the macOS build:
  - the selected tab pill now slides between tabs (matched-geometry style, 380 ms ease-out) instead of jumping; it re-aligns on window resize and follows the theme;
  - page blocks fade and slide in with a short stagger when you change tabs or when the first data arrives;
  - the daily-earnings bars grow from the baseline (550 ms ease-out) and figures count from their previous value to the new one (summary cards, earnings figures, vitals tiles).
- `desktop/native/Anim.cs` — page-enter transitions and numeric text tweening; `BarChart.Grow()` in `Ui.cs` animates bar growth.


## [0.2.9] - 2026-12-18

### Added
- **Settings → Updates in all three apps** (macOS, native Windows, Linux client): shows the installed version, a **Check for updates** button that compares it with the latest release published on GitHub, **Download** / **Release notes** links when a newer version exists, and a **Check automatically** toggle (on by default) that runs the check at launch.
  - Linux client: new `GET /api/updates` endpoint (anonymous server-side GitHub lookup, cached 30 minutes).
  - macOS: `UpdateChecker` (`desktop/mac/UpdateChecker.swift`), auto-checked on launch, panel on the Settings page.
  - Native Windows app: `UpdateChecker` (`desktop/native/Updates.cs`), `autoUpdate` stored in `native.json`, buttons open the download in the default browser.

### Changed
- macOS widgets now ask WidgetKit to refresh every **5 minutes** instead of 15 while the app is closed (`.after(now + 300)`), so “Updated …” stays closer to the clock.


## [0.2.8] - 2026-12-18

### Fixed
- **macOS widgets stuck on the placeholder after an update.** Replacing `Vast Monitor.app` leaves the previous widget extension process running; WidgetKit's timeline reloads for it then fail (`CHSErrorDomain 1050 timelineReloadFailed`) and the widget shows the skeleton placeholder until that process exits. The app now restarts the widget extension once per build on launch and refreshes all timelines.


## [0.2.7] - 2026-12-18

### Added
- **Demo mode** — macOS (`VastMonitor --demo`) and the native Windows app (`VastMonitor.exe --demo`) start with a generic sample account (`sample-host`, 2 × RTX 4090 and sample-rig-2, 4 × RTX 3090; sample earnings, payouts and host vitals) so the UI can be previewed without connecting a real account. No network requests are made for account data and nothing is written to the widgets.

### Changed
- Sample data in the Linux client’s preview mode is now generic (sample-host / sample-rig-2, documentation IPs, neutral hardware) instead of a real machine.
- README screenshots (macOS and Windows) are captured from the demo account — no real account number, host name, IP or earnings appear.


## [0.2.6] - 2026-12-18

### Added
- **Settings page in every app** (macOS, native Windows, Linux client): alert trigger levels (GPU temperature, reliability, CPU, memory, root disk), machine-offline and host-report switches, alert repeat cooldown, notification toggle and refresh cadence. Values are saved locally (UserDefaults on macOS, `native.json` on Windows, `localStorage` in the Linux client) and apply immediately to the alert engine. macOS also exposes appearance (dark), currency and period; the native Windows app exposes the light / dark theme.
- Native Windows app: automatic dashboard refresh timer (default 1 minute) alongside the vitals poll.

### Changed
- macOS and the native Windows app read their dashboard refresh and direct-agent vitals poll intervals from Settings (defaults unchanged: 1 minute / 2 seconds).
- **Widgets self-update**: the widget extension now fetches fresh data from Vast.ai and from the selected host (direct agent or Beszel) on its own timeline schedule, so widgets update while the app is closed. The app leaves the credentials it needs in `account.json` next to the widget files (0600); the sandboxed widget has the network-client entitlement and reads that file through its existing Widgets-folder read exception.


## [0.2.5] - 2026-12-18

### Added
- Native Windows app: **light theme** — the header switches between the graphite dark theme and the light house style; the choice is saved (`theme` in `native.json`).
- Native Windows app: **vitals history charts** — the Vitals page shows four live-updating charts (CPU, GPU, GPU temperature, GPU power) built from the host's history plus live readings (direct agent `/v1/history`, Beszel one-minute samples, up to 30 minutes of live readings).
- Native Windows app: **tray icon interaction** — left-click the notification-area icon (or a notification) to bring the window back; right-click for **Open Vast Monitor** / **Quit Vast Monitor**.

### Changed
- Native Windows app: Beszel history samples use the Hub's `created` timestamps.
- README/architecture: native app notes for the theme switch, history charts and tray icon; refreshed Windows Vitals screenshot.


## [0.2.4] - 2026-12-18

### Added
- Native Windows app: **Active contracts** — each machine card has an expandable panel that loads contracts from Vast.ai (contract ID, type and state, GPU count, disk, end date, price per GPU-hour, daily earnings) and notes when Vast.ai returns partial details.
- Native Windows app: **anomaly alerts** — the Alerts page lists live anomalies and new ones raise a desktop notification (Windows tray balloon; `osascript` / `notify-send` on macOS and Linux), one per condition with a 6-hour cooldown. **Alerts on / Alerts off** in the header toggles notifications and is remembered.
- Native Windows app: Beszel Hub connections verified end-to-end — container stats and per-GPU readings come through the same vitals panel as the direct agent.

### Fixed
- Native Windows app: Beszel Hub requests now send the PocketBase token as-is (no `Bearer` prefix), which the Hub rejected.
- Native Windows app: GPU temperatures reported by name (e.g. `"GPU": 72` without a per-index key) are matched to the GPU when the name is unique.
- Native Windows app: footer version is read from the assembly instead of a hardcoded string.


## [0.2.3] - 2026-12-18

### Added
- **Native Windows app** — Vast Monitor for Windows is now a real desktop application written in C# / .NET 8 with Avalonia (no browser, WebView or Python needed on Windows). Native window with the same design as the macOS app: Overview (summary, bar chart, GPU rental sidebar, 7-tile System vitals + per-GPU table), Machines (cards with five spec groups, search/sort/status filters), Earnings (figures, chart, daily breakdown, payout history), Alerts and Vitals pages; Connect Vast.ai and Connect host dialogs; DPAPI-protected saved credentials.
- The Windows installer now ships the self-contained `VastMonitor.exe` (single file, .NET 8 bundled) and the build pipeline publishes and smoke-tests it on every release.

### Changed
- Windows screenshots in the README show the native app.
- Docs: architecture notes describe the native app and the Linux client separately.


## [0.2.2] - 2026-12-18

### Added
- **Host vitals** macOS widget now supports Small, Medium and Large sizes with CPU, RAM, GPU, GPU temperature, GPU power, disk and network tiles, per-GPU rows on the large size and the host name in the header — vitals only, no earnings or balances.
- Project documentation: README with screenshots and platform guides, architecture notes, contributing guide, security policy, changelog, issue templates and a pull request template.

### Changed
- Widget vitals data (`vitals.json`) now includes host name, disk, combined GPU power, network rate and per-GPU readings.

## [0.2.1] - 2026-12-18

### Fixed
- **macOS Keychain prompt** on every launch. Saved connections now live in a private container file (`~/Library/Application Support/Vast Monitor/connections.json`, 0600); the Keychain items from older builds are imported once and never read again.
- CI publish job tried to upload the unpacked Windows app folder as a release asset. The publisher now uploads files only and the Windows artifact contains only the installer and checksum.

## [0.2.0] - 2026-12-18

### Added
- **Windows installer** — Inno Setup setup exe with Start-menu shortcut, optional desktop shortcut, uninstall entry and launch-after-install (replaces the portable exe).
- **Linux desktop app** — `Vast-Monitor-Linux-x64.tar.gz` with launcher, `.desktop` entry and `install.sh`.
- **macOS** — System vitals with seven tiles and a per-GPU readings table on the Overview; redesigned Earnings page with figures, chart legend, daily breakdown (upload/download) and Payout history with next payout; local anomaly notifications (offline machine, GPU ≥ 85 °C, reliability < 98 %, host CPU/RAM/disk ≥ 95 %); stable local code-signing identity support.
- **Windows / Linux client** — shared with the macOS design: summary bar, chart + GPU rental sidebar, figures, ledger, payout history, machine filters and cards, active contracts, web notifications.
- **Backend** — payout history, earnings upload/download split, machine contracts endpoint, richer machine payload (`hw`, `listing`, averages).
- MIT license.

### Fixed
- Chart bars use fat rounded bars, stacked legend totals, no empty gap in the Next payout strip.
- Machine cards show `Threads` when core count is not reported, `N / M GPUs rented` chips, and average hourly/daily earnings.
- Demo mode includes two machines and payout history.

## [0.1.0] - 2026-12-18

### Added
- Initial public release: Linux telemetry agent (`x86_64` and `aarch64`) with HTTPS API, Host ID verification and an interactive installer.
