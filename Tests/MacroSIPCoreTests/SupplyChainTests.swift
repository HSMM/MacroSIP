import Foundation
import Testing

@Suite("Supply-chain release artifacts")
struct SupplyChainTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func runProcess(_ executable: String, _ args: [String], cwd: URL? = nil) throws -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func checkAndGenerateReleaseArtifacts() throws {
        let script = repoRoot.appendingPathComponent("scripts/make-supply-chain.py").path
        let check = try runProcess("/usr/bin/python3", [script, "--check"], cwd: repoRoot)
        #expect(check.status == 0, "make-supply-chain.py --check failed: \(check.out)")
        #expect(check.out.contains("supply-chain ok:"))

        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrosip-supply-chain-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let dmg = scratch.appendingPathComponent("MacroSIP-26.5.0.dmg")
        let appcast = scratch.appendingPathComponent("appcast.xml")
        try Data("fake-dmg-payload".utf8).write(to: dmg)
        try Data("<rss version=\"2.0\"></rss>".utf8).write(to: appcast)

        let rel = try runProcess("/usr/bin/python3",
                                 [script, "--release", "26.5.0", scratch.path, dmg.path, appcast.path],
                                 cwd: repoRoot)
        #expect(rel.status == 0, "make-supply-chain.py --release failed: \(rel.out)")

        let sbomURL = scratch.appendingPathComponent("MacroSIP-26.5.0.cdx.json")
        let noticesURL = scratch.appendingPathComponent("THIRD_PARTY_NOTICES.txt")
        let sumsURL = scratch.appendingPathComponent("SHA256SUMS")

        let sbom = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: sbomURL)) as? [String: Any]
        )
        #expect(sbom["bomFormat"] as? String == "CycloneDX")
        #expect(sbom["specVersion"] as? String == "1.6")
        let metadata = try #require(sbom["metadata"] as? [String: Any])
        let rootComp = try #require(metadata["component"] as? [String: Any])
        #expect(rootComp["name"] as? String == "MacroSIP")
        #expect(rootComp["version"] as? String == "26.5.0")
        #expect((rootComp["hashes"] as? [[String: Any]])?.first?["alg"] as? String == "SHA-256")

        let components = try #require(sbom["components"] as? [[String: Any]])
        let names = Set(components.compactMap { $0["name"] as? String })
        for expected in ["pjproject", "openssl", "opus", "Sparkle", "libsrtp", "webrtc-audio-processing", "speex", "gsm", "ilbc", "g7221", "libresample"] {
            #expect(names.contains(expected), "missing component \(expected) in SBOM")
        }

        let rootNotices = try String(contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.txt"), encoding: .utf8)
        let releaseNotices = try String(contentsOf: noticesURL, encoding: .utf8)
        #expect(rootNotices == releaseNotices)

        let verifySums = try runProcess("/usr/bin/shasum", ["-a", "256", "-c", sumsURL.lastPathComponent], cwd: scratch)
        #expect(verifySums.status == 0, "shasum -c failed: \(verifySums.out)")
    }
}
