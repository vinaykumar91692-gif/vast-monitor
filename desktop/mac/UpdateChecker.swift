import Foundation
import SwiftUI
import AppKit
import CryptoKit

struct UpdateAvailable: Equatable {
    let version: String
    let url: URL
    let page: URL
    let archive: URL?
    let digest: String?

    var canInstall: Bool {
        archive != nil && (digest?.hasPrefix("sha256:") ?? false)
    }
}

struct UpdateInstallError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Settings → Updates: compares the installed version with the latest release published on GitHub
/// and can download, verify and install the macOS zip in place, then restart the app.
@MainActor final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    static let autoKey = "updates.auto"
    static let repo = "vinaykumar91692-gif/vast-monitor"

    @Published private(set) var checking = false
    @Published private(set) var installing = false
    @Published private(set) var message: String?
    @Published private(set) var update: UpdateAvailable?

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var autoCheck: Bool {
        (UserDefaults.standard.object(forKey: autoKey) as? Bool) ?? true
    }

    static func isNewer(_ remote: String, than current: String) -> Bool {
        let a = remote.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").compactMap { Int($0) }
        let b = current.split(separator: ".").compactMap { Int($0) }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    func check() async {
        if checking || installing { return }
        checking = true
        defer { checking = false }
        message = "Checking…"
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("VastMonitor/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 12
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
            struct Release: Decodable {
                struct Asset: Decodable { let name: String; let browser_download_url: URL; let digest: String? }
                let tag_name: String
                let html_url: URL
                let assets: [Asset]
            }
            let release = try JSONDecoder().decode(Release.self, from: data)
            let version = release.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            if Self.isNewer(version, than: Self.currentVersion) {
                let manual = release.assets.first { $0.name == "Vast-Monitor-macOS.dmg" }?.browser_download_url ?? release.html_url
                let archive = release.assets.first { $0.name == "Vast-Monitor-macOS.zip" }
                update = UpdateAvailable(version: version, url: manual, page: release.html_url,
                                         archive: archive?.browser_download_url, digest: archive?.digest)
                message = "Version \(version) is available — you have \(Self.currentVersion)."
            } else {
                update = nil
                message = "You’re on the latest version (\(Self.currentVersion))."
            }
        } catch {
            message = "Couldn’t check for updates. Check your connection and try again."
        }
    }

    /// Downloads the release zip, checks GitHub's SHA-256 digest, validates the bundle and hands off to a
    /// detached shell script that replaces the app after this process exits and relaunches it.
    func install() async {
        guard !installing, !checking, let update, update.canInstall,
              let archive = update.archive, let digest = update.digest else { return }
        installing = true
        var handedOff = false
        defer { if !handedOff { installing = false } }
        do {
            message = "Downloading Vast Monitor \(update.version)…"
            var request = URLRequest(url: archive)
            request.setValue("VastMonitor/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 180
            let (temp, response) = try await URLSession.shared.download(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw UpdateInstallError("The download failed. Check your connection and try again.")
            }
            let fm = FileManager.default
            let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let updates = support.appendingPathComponent("Vast Monitor", isDirectory: true).appendingPathComponent("Updates", isDirectory: true)
            try fm.createDirectory(at: updates, withIntermediateDirectories: true)
            let work = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let zipURL = work.appendingPathComponent("update.zip")
            try fm.moveItem(at: temp, to: zipURL)

            message = "Verifying download…"
            let actual = try Self.sha256(of: zipURL)
            let expected = digest.replacingOccurrences(of: "sha256:", with: "").lowercased()
            guard actual == expected else {
                throw UpdateInstallError("The downloaded update didn’t pass its integrity check.")
            }

            let stage = work.appendingPathComponent("stage", isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            try Self.run("/usr/bin/ditto", ["-x", "-k", zipURL.path, stage.path])
            guard let staged = try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }) else {
                throw UpdateInstallError("The update package didn’t contain Vast Monitor.")
            }
            guard let info = Bundle(url: staged)?.infoDictionary,
                  (info["CFBundleIdentifier"] as? String) == Bundle.main.bundleIdentifier,
                  (info["CFBundleShortVersionString"] as? String) == update.version else {
                throw UpdateInstallError("The update package didn’t match this app.")
            }
            let destination = Bundle.main.bundleURL
            guard fm.isWritableFile(atPath: destination.deletingLastPathComponent().path) else {
                throw UpdateInstallError("Can’t install over this copy of Vast Monitor. Move it to Applications, or download the DMG.")
            }

            message = "Installing \(update.version)…"
            let log = work.appendingPathComponent("install.log")
            fm.createFile(atPath: log.path, contents: nil)
            let script = work.appendingPathComponent("install.sh")
            try Self.installScript.write(to: script, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), staged.path, destination.path, log.path]
            try proc.run()

            message = "Installing \(update.version) — Vast Monitor will restart."
            handedOff = true
            try await Task.sleep(for: .milliseconds(650))
            NSApplication.shared.terminate(nil)
        } catch {
            message = (error as? UpdateInstallError)?.message ?? "Couldn’t install the update. Try again or download the DMG."
        }
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func run(_ path: String, _ args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardError = pipe
        proc.standardOutput = pipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw UpdateInstallError("Couldn’t unpack the update.") }
    }

    static let installScript = #"""
#!/bin/sh
set -u
pid="$1"
staged="$2"
dest="$3"
log="$4"
trap 'rm -f "$0"' EXIT
i=0
while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 120 ]; do
    sleep 0.5
    i=$((i + 1))
done
backup="${dest}.updating"
rm -rf "$backup"
if /bin/mv "$dest" "$backup" 2>>"$log"; then
    if /usr/bin/ditto "$staged" "$dest" 2>>"$log"; then
        /usr/bin/xattr -dr com.apple.quarantine "$dest" 2>/dev/null || true
        /bin/rm -rf "$backup" 2>/dev/null || true
        /usr/bin/open -n "$dest" 2>>"$log"
        exit 0
    fi
    /bin/rm -rf "$dest" 2>/dev/null || true
    if /bin/mv "$backup" "$dest" 2>>"$log"; then
        /usr/bin/open -n "$dest" 2>>"$log" || true
    fi
fi
/usr/bin/osascript -e 'display notification "Could not install the update. Download it from GitHub Releases." with title "Vast Monitor"' 2>/dev/null || true
exit 1
"""#
}
