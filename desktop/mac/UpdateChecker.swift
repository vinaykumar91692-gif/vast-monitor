import Foundation
import SwiftUI

struct UpdateAvailable: Equatable {
    let version: String
    let url: URL
    let page: URL
}

/// Settings → Updates: compares the installed version with the latest release published on GitHub.
@MainActor final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    static let autoKey = "updates.auto"
    static let repo = "vinaykumar91692-gif/vast-monitor"

    @Published private(set) var checking = false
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
        if checking { return }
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
                struct Asset: Decodable { let name: String; let browser_download_url: URL }
                let tag_name: String
                let html_url: URL
                let assets: [Asset]
            }
            let release = try JSONDecoder().decode(Release.self, from: data)
            let version = release.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            if Self.isNewer(version, than: Self.currentVersion) {
                let asset = release.assets.first { $0.name == "Vast-Monitor-macOS.dmg" }?.browser_download_url ?? release.html_url
                update = UpdateAvailable(version: version, url: asset, page: release.html_url)
                message = "Version \(version) is available — you have \(Self.currentVersion)."
            } else {
                update = nil
                message = "You’re on the latest version (\(Self.currentVersion))."
            }
        } catch {
            message = "Couldn’t check for updates. Check your connection and try again."
        }
    }
}
