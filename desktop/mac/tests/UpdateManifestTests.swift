import Foundation
import CryptoKit

@main struct UpdateManifestTests {
    static func main() throws {
        let key = P256.Signing.PrivateKey()
        let pinned = try SignedUpdateManifest.releaseKey()
        let der = Data(base64Encoded: SignedUpdateManifest.spkiBase64)!
        precondition(pinned.x963Representation == der.suffix(65))
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("fixture.zip")
        let archive = Data("fixture archive".utf8)
        let hash = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        let manifest = Data("{\"version\":\"0.2.31\",\"assets\":{\"Vast-Monitor-macOS.zip\":{\"sha256\":\"\(hash)\",\"size\":\(archive.count)}}}".utf8)
        let sig = try key.signature(for: manifest).derRepresentation
        // Exercise the CI's OpenSSL DER signature format with an ephemeral key.
        let manifestFile = dir.appendingPathComponent("manifest.json")
        let keyFile = dir.appendingPathComponent("fixture-key.pem")
        let signatureFile = dir.appendingPathComponent("manifest.sig")
        try manifest.write(to: manifestFile)
        try key.pemRepresentation.write(to: keyFile, atomically: true, encoding: .utf8)
        let openssl = Process()
        openssl.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        openssl.arguments = ["dgst", "-sha256", "-sign", keyFile.path, "-out", signatureFile.path, manifestFile.path]
        try openssl.run()
        openssl.waitUntilExit()
        precondition(openssl.terminationStatus == 0)
        let opensslSignature = try Data(contentsOf: signatureFile)
        _ = try SignedUpdateManifest.verify(manifest, signature: opensslSignature, version: "0.2.31", publicKey: key.publicKey)
        let asset = try SignedUpdateManifest.verify(manifest, signature: sig, version: "0.2.31", publicKey: key.publicKey)
        try archive.write(to: file)
        try asset.verify(file: file)
        func rejects(_ block: () throws -> Void) {
            do { try block(); fatalError("expected rejection") } catch { }
        }
        rejects { _ = try SignedUpdateManifest.verify(manifest, signature: Data(), version: "0.2.31", publicKey: key.publicKey) }
        let otherSig = try P256.Signing.PrivateKey().signature(for: manifest).derRepresentation
        rejects { _ = try SignedUpdateManifest.verify(manifest, signature: otherSig, version: "0.2.31", publicKey: key.publicKey) }
        rejects { _ = try SignedUpdateManifest.verify(manifest, signature: sig, version: "0.2.31", publicKey: pinned) }
        rejects { _ = try SignedUpdateManifest.verify(manifest, signature: sig, version: "0.2.32", publicKey: key.publicKey) }
        let wrongName = Data(String(decoding: manifest, as: UTF8.self).replacingOccurrences(of: "Vast-Monitor-macOS.zip", with: "other.zip").utf8)
        let wrongNameSig = try key.signature(for: wrongName).derRepresentation
        rejects { _ = try SignedUpdateManifest.verify(wrongName, signature: wrongNameSig, version: "0.2.31", publicKey: key.publicKey) }
        try Data("tampered".utf8).write(to: file)
        rejects { try asset.verify(file: file) }
        try Data(repeating: 0, count: archive.count).write(to: file)
        rejects { try asset.verify(file: file) }
        precondition(ReleaseDownloadPolicy.allowedRedirect(URL(string: "https://release-assets.githubusercontent.com/path")!))
        precondition(!ReleaseDownloadPolicy.allowedRedirect(URL(string: "https://github.com.evil.example/path")!))
        precondition(!ReleaseDownloadPolicy.allowedRedirect(URL(string: "http://github.com/path")!))
        print("Update manifest tests passed")
    }
}
