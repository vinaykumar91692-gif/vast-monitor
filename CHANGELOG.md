# Changelog

All notable changes to Vast Monitor are documented here. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project follows a small incremental `0.x.y` versioning scheme starting from `v0.1.0`.

## [0.2.38] - 2026-12-25

### Security
- All apps now read responses from Vast.ai, the host agent, the update service and the exchange-rate service with a byte limit instead of buffering the whole body first, and the Windows native host view caps the GPU, sensor, container and history rows it accepts.
- The macOS update download is written to disk only up to the signed archive size, and the Windows updater caps the manifest, signature and installer downloads the same way.
- The Linux client escapes machine spec values and agent-supplied power-control fields before rendering, and validates agent control responses.
- The macOS widgets redact their full content on the lock screen, render at most 16 GPU rows, and a removed Vast.ai key is cleared from the widget credentials file.
- The README Linux desktop install one-liner extracts into a private temporary directory, and the Windows release build pins Inno Setup 6.7.1.

### Fixed
- The macOS daily earnings chart no longer crashes on subnormal income values.

## [0.2.37] - 2026-12-24

### Fixed
- Windows native now includes the **Disconnect** / **Forget connection** button in the **Vast.ai account** dialog (matching macOS and Linux) so you can sign out or clear a saved API key directly from the app.

## [0.2.36] - 2026-12-24

### Fixed
- **Vitals** and **Controls** now use a compact glass host-picker pill with a searchable vertical popover across macOS, Windows native and Linux web (showing status dots, IP addresses, and GPU/CPU summaries per host) so switching scales cleanly to many machines in both live and `--demo` / sample modes.

## [0.2.35] - 2026-12-24

### Added
- **Multi-host monitoring** across macOS, Windows and Linux: when more than one host is saved, the app polls every host in the background and adds a **Hosts** panel at the bottom of Overview showing each host's status (Live, Stale, Unreachable, Connecting), CPU, RAM, busiest GPU, hottest GPU temperature, combined GPU power, root disk and last reading time. Clicking a row opens that host's Vitals page.
- Alerts, the header alert badge and desktop notifications now cover all live saved hosts using the same threshold settings, not only the currently selected host.
- Windows native adds the **Switch host** selector in the Vitals and Controls headers (matching macOS and Linux) and automatically moves to the next saved host when forgetting one.

## [0.2.34] - 2026-12-24

### Fixed
- RAM usage and Cache / Buffers are shown together in the RAM chart again, and the used/total readout stays visible while cache is present; Graphics and everything after it are back in their original positions.
- Reopening the app no longer depends on the agent already being reachable while the app is in the background; the app retries the saved host by itself, and a history request problem no longer blocks the live feed.
- The Docker section now explains why it is empty (collection disabled, failed, still starting, no running containers) and warns when container image/status/health metadata could not be collected. The agent reports this with a new status key.
- Older agents keep working; their Docker section shows the previous generic message.

## [0.2.33] - 2026-12-24

### Added
- Vitals now includes the missing Beszel-style metrics without changing the charts that were already there: a separate **Cache / Buffers** chart next to RAM usage on macOS, Windows and Linux; **Root disk I/O**, **Swap usage**, **Temperature** and **Fan speeds** charts and **Docker network I/O** on Windows native (matching macOS); and an **All Containers** table on every app with Name, CPU, Memory, Net, Health, Image, Status and Updated columns, a filter box, and a click that shows that container in the Docker charts.
- The Vast Monitor agent reports memory cache/buffers and container image, status and health. Update the agent on the host (`install-agent.sh --update`) to see the Cache / Buffers chart and the new container columns; older agents keep working.

### Fixed
- Windows native container memory sizes now match macOS and Linux, and the Vitals page no longer stops at Docker network I/O.
- The Linux client no longer fails to render a Vitals section that has no readings (missing empty-state helper).

## [0.2.32] - 2026-12-23

### Changed
- The macOS app shares its frosted wallpaper and reuses card shadows rather than recompositing shadows when live charts refresh. Wallpaper resolution, glass controls, chart motion, and live refresh are unchanged.

### Fixed
- macOS demo previews no longer overwrite live widget data or connection settings.

## [0.2.31] - 2026-12-22

### Removed
- Beszel host support is removed from macOS, Windows native and the Linux client. Existing saved direct-agent hosts are preserved; obsolete Beszel profiles are discarded on migration.

### Changed
- Direct-agent connections now ask for the password once, verify the host certificate before sending credentials, and authenticate every request using a saved password-derived credential. The agent rejects unauthenticated reads and writes.
- Agent installation and in-app desktop updates now verify signed Vast Monitor release manifests before using an artifact. In-app updates require a valid publisher signature; Linux desktop credential storage uses the system keyring and requires `secret-tool`.

### Fixed
- Hardened the agent’s privileged GPU-control setup, validation, rate limits, configuration enforcement and upgrade/disable flow.
- Corrected saved-credential cleanup when forgetting hosts, removed legacy migration leftovers, and made store corruption/migration errors visible without silently clearing saved data.

## [0.2.30] - 2026-12-21

### Added
- **GPU hotspot and memory temperatures** on macOS, Windows and Linux for NVIDIA and AMD hosts. Vitals and Overview show core, hotspot and memory temperatures, the hotspot-to-core delta and separate history charts when the host reports them.
- Independent per-GPU hotspot and memory-temperature alerts, with configurable thresholds (default 100 °C) in Settings on every app. Missing sensors do not trigger alerts.
- Read-only Rust telemetry integrations in the Vast Monitor agent: AMD hwmon discovery matched by PCI address, and NVIDIA thermal channels, register fallback and VRAM-type detection directly in the agent (no third-party daemon required). Unsupported, ambiguous or unavailable readings show as “—”.

### Fixed
- The macOS Graphics and Overview GPU tables now fill the available width and space readings into clearly separated, right-aligned columns, with horizontal scrolling when narrow.
- The Windows native GPU tables match that layout and spacing, include the Overview readings heading and timestamp, and show temperatures to one decimal place.
- The Linux GPU tables have matching column spacing and the Delta explanation; no text wrapping or overlap at narrow widths.

## [0.2.29] - 2026-12-20

### Changed
- Widget and chart sample data now use a generic host name and GPU model, and the Linux agent guide describes the GPU-only Controls page.


## [0.2.28] - 2026-12-20

### Removed
- Motherboard fan controls are removed from the Controls page on every app and from the Vast Monitor agent. The page now shows only GPU power limits and GPU fans (one Auto / Manual + speed slider per GPU with a Show RPM toggle).


## [0.2.27] - 2026-12-20

### Fixed
- Motherboard fans now show their controller channel (for example “Nuvoton NCT6798 · PWM 1”) on every app, the fan type menu shows the detected type next to Automatic, and the Fans card explains how naming works.
- Every control is disabled while a change is being applied, so a click on another row can no longer be silently dropped.
- The Linux client keeps the Controls page in place during background refreshes (slider drags are no longer dropped), and its power slider rounds to the same 5 W steps as macOS and Windows.
- A failed Controls refresh no longer shifts the macOS page while a slider is being dragged.
- The Vast Monitor agent confirms PWM fan changes from the hwmon read-back and omits GPUs that do not report a complete power limit range.
- The agent update script now refreshes the setuid control helper when it runs as the desktop user instead of leaving the previous version installed.


## [0.2.26] - 2026-12-20

### Fixed
- Switching a motherboard fan back to Auto no longer restores full speed (mode 0) or manual mode. Auto uses the last valid automatic mode, or the automatic mode the rest of the same fan controller uses, so case fans return to the motherboard's curve instead of running at 100 %.


## [0.2.25] - 2026-12-20

### Fixed
- Older refreshes no longer replace a newer fan or power setting. Controls keeps its last readings and drafts during a refresh failure and reports the problem without resetting the page.
- Fan rows keep their alignment when RPM is missing, and a background refresh no longer interrupts a slider drag.
- The Vast Monitor agent verifies GPU power and fan changes against what the driver reports and never shows an unconfirmed value. The Linux client also checks that a change is sent to the host shown on screen.

## [0.2.24] - 2026-12-20

### Changed
- Each motherboard fan type can be assigned to only one controller per host. In-use types are disabled in the other fan pickers, including **Automatic** if it would restore an occupied type. Each GPU keeps its own fan controls.

### Fixed
- The Linux client now saves and resets fan type selections on a connected Vast Monitor agent, not just in preview.
- Automatic fan names use labels rather than guessing from the driver or an assumed sensor address. Fans without a label keep their channel number until you identify them.

## [0.2.23] - 2026-12-20

### Added
- **Fan names on the Controls page** — motherboard fans now show what they are: **CPU fan**, **CPU optional fan**, **Chassis fan** / **Chassis fan 1–4**, **AIO pump**, **Water pump**, **GPU fan**, **Chipset fan**, **M.2 fan**, **VRM fan**, **PSU fan**, with the chip underneath (e.g. `Nuvoton NCT6798`). The agent works it out from the standard sources on any Linux host: hwmon labels (`pwmN_label` / `fanN_label`), labels in the lm-sensors configuration (`/etc/sensors3.conf` and `/etc/sensors.d/*.conf`, e.g. `chip "nct6798-*"` with `label fan1 "CPU Fan"`), and hwmon driver defaults; a fan with no label keeps its number (`Fan 3`).
- **Pick a fan's type yourself** — click a fan name on the Controls page to choose Automatic, CPU fan, chassis fan 1–4, AIO / water pump, GPU, chipset, M.2, VRM or PSU fan. The choice is saved on the host (`controls.json`, `fanRoles`) and overrides detection on every app.

### Changed
- Changing a fan speed or power limit no longer redraws the whole Controls page or greys out the other cards: only the row being changed shows as busy, and the 15-second refresh updates values in place (macOS, Windows and Linux).

## [0.2.22] - 2026-12-20

### Added
- **Controls tab** on macOS, Windows and Linux (between Vitals and Earnings) for the connected host: the same **GPU power limits** card and **Fans** card on every app, with a host header (name, source · address · reading time, Live/Stale chip, connection menu).
- **GPU power limits** — one row per GPU with the live limit, default and range, a compact theme-accent slider, **Apply** and **Reset** (back to the default limit). Limits are applied on the host with `nvidia-smi`.
- **Full system fan control** — each GPU gets **one row with its own fan slider** that drives all fans of that GPU together (GPU · model, Auto / Manual, speed, %); motherboard CPU / system fans (hwmon PWM channels) each have their own Auto / Manual toggle and speed slider; read-only fan sensors show their RPM.
- **Show RPM** toggle in the Fans card shows each fan's RPM next to its % readout (remembered on the device; on by default), including **GPU fan RPM** from NVML `nvmlDeviceGetFanSpeedRPM` (driver permits it; older drivers show % only).
- **Vast Monitor agent** (host side): new authorized endpoints `GET/POST /v1/power` and `GET/POST /v1/fans` (including `{"gpu":0,…}` to set every fan of one GPU at once). Changes go through a small root helper — `/usr/local/libexec/vast-monitor-agent-helper` plus a sudoers rule limited to `vast-monitor-agent-helper --control …` — so the agent service keeps running as your user instead of root. The interactive installer asks whether to enable GPU power and fan control (and asks for the administrator password once); `sudo ./install-user.sh --enable-controls` / `--disable-controls` change it later and `--uninstall` removes the helper. `--update` keeps the helper in step with the binary.
- When the connected agent is older, the host is a Beszel Hub, or the control helper is not enabled, the Controls page keeps the cards visible with the reason instead of hiding them.

### Changed
- The Vitals page is unchanged (charts and tables only); GPU power limits and fans moved to the new Controls tab. The host needs the re-installed (or updated) Vast Monitor agent to show live controls.

### Documentation & tooling
- **One-line agent install** (`curl -fsSL …/install-agent.sh | sh`), plus `--update` (keeps address, certificate and Host ID) and `--uninstall`, documented in the README, `agent/README.md` and `Linux-Agent-Setup.md`. The installer falls back to a background process when the systemd user service cannot be enabled or restarted.
- **`AGENTS.md`** repository guide for AI coding agents; Linux desktop install command and Linux Overview / Vitals screenshots in the README.
- Release notes use the released version's `CHANGELOG.md` section (publish job checks it out first).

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
