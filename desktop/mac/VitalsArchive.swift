import CryptoKit
import Foundation

struct ArchivedVital: Codable, Sendable {
    enum Kind: String, Codable, Sendable { case system, containers }

    let date: Date
    let kind: Kind
    let data: Data

    var minute: Int { Int(floor(date.timeIntervalSince1970 / 60)) }
}

actor VitalsArchive {
    static let retention: TimeInterval = 24 * 60 * 60
    static let storageLimit = 64 * 1024 * 1024
    private static let entryLimit = 64 * 1024

    private let root: URL
    private let limit: Int
    private let files = FileManager.default

    init(root: URL? = nil, storageLimit: Int = VitalsArchive.storageLimit) {
        self.root = root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.vastmonitor.desktop/VitalsHistory", isDirectory: true)
        limit = storageLimit
    }

    func update(_ entries: [ArchivedVital], host: String, now: Date = Date()) throws -> [ArchivedVital] {
        let directory = hostDirectory(host)
        let cutoff = now.addingTimeInterval(-Self.retention)
        let valid = entries.filter { cutoff...now.addingTimeInterval(60) ~= $0.date && $0.data.count <= Self.entryLimit }
        if !valid.isEmpty {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            for (hour, incoming) in Dictionary(grouping: valid, by: { bucket($0.date) }) {
                let path = directory.appendingPathComponent("\(hour).json")
                let existing = read(path)
                let merged = newestPerMinute(existing + incoming)
                if merged != existing {
                    try write(merged, to: path)
                }
            }
        }
        try prune(now: now)
        return try load(host: host, now: now)
    }

    func load(host: String, now: Date = Date()) throws -> [ArchivedVital] {
        let directory = hostDirectory(host)
        guard files.fileExists(atPath: directory.path) else { return [] }
        let cutoff = now.addingTimeInterval(-Self.retention)
        let firstBucket = bucket(cutoff)
        return try contents(directory)
            .filter { (bucketNumber($0) ?? Int.min) >= firstBucket }
            .flatMap { read($0) }
            .filter { cutoff...now.addingTimeInterval(60) ~= $0.date }
            .sorted { $0.date < $1.date }
    }

    func prune(now: Date = Date()) throws {
        guard files.fileExists(atPath: root.path) else { return }
        let cutoff = now.addingTimeInterval(-Self.retention)
        let firstBucket = bucket(cutoff)
        var remaining: [(url: URL, hour: Int, size: Int)] = []
        for directory in try contents(root) {
            let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { continue }
            for path in try contents(directory) {
                guard let hour = bucketNumber(path) else { continue }
                if hour < firstBucket {
                    try files.removeItem(at: path)
                    continue
                }
                if hour == firstBucket {
                    let records = read(path)
                    let unexpired = records.filter { $0.date >= cutoff }
                    if unexpired.isEmpty {
                        try files.removeItem(at: path)
                        continue
                    }
                    if unexpired.count != records.count { try write(unexpired, to: path) }
                }
                let size = try path.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                remaining.append((path, hour, size))
            }
            if try contents(directory).isEmpty { try files.removeItem(at: directory) }
        }
        var total = remaining.reduce(0) { $0 + $1.size }
        for file in remaining.sorted(by: { ($0.hour, $0.url.path) < ($1.hour, $1.url.path) }) {
            if total <= limit { break }
            try files.removeItem(at: file.url)
            total -= file.size
        }
    }

    func remove(host: String) throws {
        let directory = hostDirectory(host)
        if files.fileExists(atPath: directory.path) { try files.removeItem(at: directory) }
    }

    private func hostDirectory(_ host: String) -> URL {
        let digest = SHA256.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(digest, isDirectory: true)
    }

    private func contents(_ directory: URL) throws -> [URL] {
        try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    }

    private func bucket(_ date: Date) -> Int { Int(floor(date.timeIntervalSince1970 / 3600)) }

    private func bucketNumber(_ path: URL) -> Int? {
        guard path.pathExtension == "json" else { return nil }
        return Int(path.deletingPathExtension().lastPathComponent)
    }

    private func read(_ url: URL) -> [ArchivedVital] {
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([ArchivedVital].self, from: data) else { return [] }
        return records
    }

    private func write(_ entries: [ArchivedVital], to url: URL) throws {
        try JSONEncoder().encode(entries).write(to: url, options: [.atomic])
    }

    private func newestPerMinute(_ entries: [ArchivedVital]) -> [ArchivedVital] {
        var minutes: [ArchivedVital.Kind: [Int: ArchivedVital]] = [:]
        for record in entries {
            if let previous = minutes[record.kind]?[record.minute], previous.date >= record.date { continue }
            minutes[record.kind, default: [:]][record.minute] = record
        }
        return minutes.values.flatMap(\.values).sorted {
            ($0.date, $0.kind.rawValue) < ($1.date, $1.kind.rawValue)
        }
    }
}

extension ArchivedVital: Equatable {}
