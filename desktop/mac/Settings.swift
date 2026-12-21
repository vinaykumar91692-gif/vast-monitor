import SwiftUI

enum SettingKey {
    static let gpuTemperature = "alert.gpuTemperature"
    static let gpuHotspot = "alert.gpuHotspot"
    static let gpuMemoryTemperature = "alert.gpuMemoryTemperature"
    static let reliability = "alert.reliability"
    static let cpu = "alert.cpu"
    static let memory = "alert.memory"
    static let disk = "alert.disk"
    static let offline = "alert.offline"
    static let reports = "alert.reports"
    static let cooldown = "alert.cooldownHours"
    static let enabled = "alert.enabled"
    static let refresh = "refresh.minutes"
    static let poll = "vitals.pollSeconds"
}

/// Alert thresholds and switches, stored in UserDefaults and shared by the notifier and the Settings page.
struct AlertRules {
    var gpuTemperature: Double
    var gpuHotspot: Double
    var gpuMemoryTemperature: Double
    var reliability: Double
    var cpu: Double
    var memory: Double
    var disk: Double
    var offline: Bool
    var reports: Bool
    var cooldown: TimeInterval
    var enabled: Bool

    static func current(_ defaults: UserDefaults = .standard) -> AlertRules {
        func value(_ key: String, _ fallback: Double) -> Double {
            (defaults.object(forKey: key) as? Double) ?? fallback
        }
        return AlertRules(
            gpuTemperature: value(SettingKey.gpuTemperature, 85),
            gpuHotspot: value(SettingKey.gpuHotspot, 100),
            gpuMemoryTemperature: value(SettingKey.gpuMemoryTemperature, 100),
            reliability: value(SettingKey.reliability, 98),
            cpu: value(SettingKey.cpu, 95),
            memory: value(SettingKey.memory, 95),
            disk: value(SettingKey.disk, 95),
            offline: (defaults.object(forKey: SettingKey.offline) as? Bool) ?? true,
            reports: (defaults.object(forKey: SettingKey.reports) as? Bool) ?? true,
            cooldown: max(1, value(SettingKey.cooldown, 6)) * 3600,
            enabled: (defaults.object(forKey: SettingKey.enabled) as? Bool) ?? true
        )
    }

    static var refreshInterval: TimeInterval {
        max(1, min(60, (UserDefaults.standard.object(forKey: SettingKey.refresh) as? Double) ?? 1)) * 60
    }

    static var pollInterval: Double {
        max(1, min(30, (UserDefaults.standard.object(forKey: SettingKey.poll) as? Double) ?? 2))
    }
}

/// Settings page: alert trigger levels, repeat cooldown, refresh cadence and appearance.
@MainActor struct SettingsPage: View {
    @ObservedObject var store: Dashboard
    @Binding var dark: Bool

    @AppStorage(SettingKey.enabled) private var alertsEnabled = true
    @AppStorage(SettingKey.gpuTemperature) private var gpuTemperature = 85.0
    @AppStorage(SettingKey.gpuHotspot) private var gpuHotspot = 100.0
    @AppStorage(SettingKey.gpuMemoryTemperature) private var gpuMemoryTemperature = 100.0
    @AppStorage(SettingKey.reliability) private var reliability = 98.0
    @AppStorage(SettingKey.cpu) private var cpu = 95.0
    @AppStorage(SettingKey.memory) private var memory = 95.0
    @AppStorage(SettingKey.disk) private var disk = 95.0
    @AppStorage(SettingKey.offline) private var offline = true
    @AppStorage(SettingKey.reports) private var reports = true
    @AppStorage(SettingKey.cooldown) private var cooldown = 6.0
    @AppStorage(SettingKey.refresh) private var refreshMinutes = 1.0
    @AppStorage(SettingKey.poll) private var pollSeconds = 2.0
    @AppStorage(UpdateChecker.autoKey) private var autoUpdate = true
    @AppStorage(MonitorTheme.storageKey) private var themeID = "graphite"
    @AppStorage("glassTransparency") private var glassTransparency = 0.0
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var confirmInstall = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Alerts").font(.title3.bold())
                toggle("Desktop notifications", "Send a notification when a machine or host crosses a threshold.", isOn: $alertsEnabled)
                Divider()
                threshold("GPU temperature", "Alert when a GPU reaches this temperature.", value: $gpuTemperature,
                          range: 50...110, step: 1, unit: "°C")
                threshold("GPU hotspot", "Alert when a reported GPU hotspot reaches this temperature.", value: $gpuHotspot,
                          range: 50...150, step: 1, unit: "°C")
                threshold("GPU memory temperature", "Alert when a reported GPU memory sensor reaches this temperature.", value: $gpuMemoryTemperature,
                          range: 50...150, step: 1, unit: "°C")
                threshold("Reliability", "Alert when machine reliability drops below this value.", value: $reliability,
                          range: 80...100, step: 0.5, unit: "%")
                threshold("CPU usage", "Alert when host CPU usage reaches this level.", value: $cpu,
                          range: 50...100, step: 1, unit: "%")
                threshold("Memory usage", "Alert when host memory usage reaches this level.", value: $memory,
                          range: 50...100, step: 1, unit: "%")
                threshold("Root disk usage", "Alert when host root disk usage reaches this level.", value: $disk,
                          range: 50...100, step: 1, unit: "%")
                Divider()
                toggle("Machine offline", "Alert when a machine goes offline.", isOn: $offline)
                toggle("Host reports", "Alert when Vast.ai reports a problem on a machine.", isOn: $reports)
                threshold("Repeat alerts after", "Do not repeat the same alert more often than this.", value: $cooldown,
                          range: 1...24, step: 1, unit: "h")
                HStack {
                    Spacer()
                    Button("Reset alert defaults") { resetAlerts() }
                }
            }.panel()

            VStack(alignment: .leading, spacing: 10) {
                Text("Themes").font(.title3.bold())
                Text("Nine palettes with clear header art that becomes the dashboard wallpaper. Glass panels, tabs and charts pick up the theme colour.")
                    .font(.caption).foregroundStyle(.secondary)
                ThemeGallery(themeID: $themeID)
            }.panel()

            HStack(alignment: .top, spacing: 15) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Refresh").font(.title3.bold())
                    threshold("Dashboard refresh", "How often account, machines and earnings reload.", value: $refreshMinutes,
                              range: 1...60, step: 1, unit: "m")
                    threshold("Vitals poll", "Seconds between host readings (direct agent).", value: $pollSeconds,
                              range: 1...30, step: 1, unit: "s")
                }.panel()

                VStack(alignment: .leading, spacing: 12) {
                    Text("Appearance & format").font(.title3.bold())
                    toggle("Dark appearance", "Switch between light and dark versions of your theme.", isOn: $dark)
                    if themeID != "graphite" {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Glass transparency")
                                Spacer()
                                Text("\(Int(glassTransparency)) %").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Slider(value: $glassTransparency, in: 0...100).frame(maxWidth: 280)
                            Text("One slider for the glass: 0 % is the default frosted glass, 100 % is nearly clear with no blur.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("Theme and header art are chosen below.").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Currency")
                            Text("Used for every amount on screen.").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("Currency", selection: $store.moneyUnit) {
                            Text("₹ INR").tag("INR")
                            Text("$ USD").tag("USD")
                        }.labelsHidden().frame(width: 150)
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Period")
                            Text("Default earnings window.").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("Period", selection: $store.span) {
                            ForEach([7, 14, 30, 90], id: \.self) { n in Text("Last \(n) days").tag(n) }
                        }.labelsHidden().frame(width: 150)
                        .onChange(of: store.span) { _, _ in Task { await store.refresh() } }
                    }
                }.panel()
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Updates").font(.title3.bold())
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Vast Monitor \(UpdateChecker.currentVersion)")
                        Text(updates.message ?? "Check whether a newer release is published on GitHub.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    if updates.checking || updates.installing { ProgressView().controlSize(.small) }
                    Button(updates.checking ? "Checking…" : "Check for updates") {
                        Task { await updates.check() }
                    }.disabled(updates.checking || updates.installing)
                }
                if let update = updates.update {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle")
                        Text("Version \(update.version) is available.").font(.callout.weight(.medium))
                        Spacer()
                        if update.canInstall {
                            Button(updates.installing ? "Installing…" : "Download & install…") {
                                confirmInstall = true
                            }.buttonStyle(.borderedProminent).disabled(updates.installing || updates.checking)
                        } else {
                            Link("Download", destination: update.url).buttonStyle(.borderedProminent)
                        }
                        Link("Release notes", destination: update.page).foregroundStyle(.secondary)
                    }
                }
                Divider()
                toggle("Check automatically", "Look for a newer release when Vast Monitor starts.", isOn: $autoUpdate)
            }.panel()
            .confirmationDialog("Install the update and restart Vast Monitor?", isPresented: $confirmInstall) {
                Button("Download, install & restart") { Task { await updates.install() } }
            }
        }
    }

    private func resetAlerts() {
        alertsEnabled = true
        gpuTemperature = 85
        gpuHotspot = 100
        gpuMemoryTemperature = 100
        reliability = 98
        cpu = 95
        memory = 95
        disk = 95
        offline = true
        reports = true
        cooldown = 6
    }

    private func toggle(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
    }

    private func threshold(_ title: String, _ detail: String, value: Binding<Double>,
                           range: ClosedRange<Double>, step: Double, unit: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            TextField("", value: value, format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 54)
            Text(unit).foregroundStyle(.secondary).frame(width: 20, alignment: .leading)
            Stepper("", value: value, in: range, step: step).labelsHidden()
        }
    }
}

/// Horizontal-looking responsive grid of theme preview cards for Settings → Themes.
@MainActor struct ThemeGallery: View {
    @Binding var themeID: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    private let columns = [GridItem(.adaptive(minimum: 190, maximum: 340), spacing: 12)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(MonitorTheme.all) { theme in
                let selected = theme.id == themeID
                let accent = theme.colors(dark: scheme == .dark).accent
                Button {
                    withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) { themeID = theme.id }
                } label: {
                    ZStack(alignment: .bottomLeading) {
                        Color.clear
                            .frame(maxWidth: .infinity)
                            .frame(height: 94)
                            .overlay {
                                if let art = theme.artImage {
                                    Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    let c = theme.colors(dark: scheme == .dark)
                                    LinearGradient(colors: [c.background, c.panel, c.accent], startPoint: .leading, endPoint: .trailing)
                                }
                            }
                            .clipped()
                        LinearGradient(colors: [.clear, .black.opacity(0.74)], startPoint: .center, endPoint: .bottom)
                            .frame(height: 94).allowsHitTesting(false)
                        Text(theme.name).font(.callout.weight(.semibold)).foregroundStyle(.white)
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        if selected {
                            Image(systemName: "checkmark.circle.fill").font(.title3)
                                .foregroundStyle(.white, accent)
                                .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        }
                    }
                    .frame(height: 94)
                    .background(theme.colors(dark: scheme == .dark).panel)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(selected ? accent : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 1))
                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.06), radius: 5, y: 2)
                }
                .buttonStyle(.plain)
                .help(theme.tagline ?? theme.name)
                .accessibilityLabel(theme.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}
