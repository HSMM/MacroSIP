import Darwin
import Foundation
import os
import Testing
@testable import MacroSIPCore

// MARK: - TLS ClientHello parser & capture

/// Parsed extensions from a TLS ClientHello handshake record.
private struct ParsedClientHello: Sendable {
    var supportedVersions: [UInt16] = []
    var supportedGroups: [UInt16] = []
    var keyShareGroups: [UInt16] = []

    /// Parses a single TLS record carrying a ClientHello (RFC 8446 section 4.1.2).
    static func parse(_ data: [UInt8]) -> ParsedClientHello? {
        // TLSPlaintext: type(1) = 0x16 (handshake), legacy_record_version(2), length(2)
        guard data.count >= 5, data[0] == 0x16 else { return nil }
        let recordLen = Int(u16(data, 3))
        guard data.count >= 5 + recordLen else { return nil }

        // Handshake: msg_type(1) = 0x01 (ClientHello), length(3)
        var i = 5
        let recordEnd = 5 + recordLen
        guard i + 4 <= recordEnd, data[i] == 0x01 else { return nil }
        let helloLen = (Int(data[i + 1]) << 16) | (Int(data[i + 2]) << 8) | Int(data[i + 3])
        i += 4
        let helloEnd = i + helloLen
        guard helloEnd <= recordEnd else { return nil }

        // legacy_version(2) + random(32)
        i += 2 + 32
        guard i < helloEnd else { return nil }

        // legacy_session_id: length(1) + bytes
        let sidLen = Int(data[i])
        i += 1 + sidLen
        guard i + 2 <= helloEnd else { return nil }

        // cipher_suites: length(2) + bytes
        let csLen = Int(u16(data, i))
        i += 2 + csLen
        guard i < helloEnd else { return nil }

        // legacy_compression_methods: length(1) + bytes
        let compLen = Int(data[i])
        i += 1 + compLen
        guard i + 2 <= helloEnd else { return nil }

        // extensions: length(2) + list
        let extTotal = Int(u16(data, i))
        i += 2
        let extEnd = i + extTotal
        guard extEnd <= helloEnd else { return nil }

        var parsed = ParsedClientHello()
        while i + 4 <= extEnd {
            let extType = u16(data, i)
            let extLen = Int(u16(data, i + 2))
            i += 4
            guard i + extLen <= extEnd else { return nil }
            let bodyStart = i
            let bodyEnd = i + extLen
            i = bodyEnd

            switch extType {
            case 0x002b: // supported_versions: list_len(1) + uint16[]
                guard bodyStart < bodyEnd else { break }
                let listLen = Int(data[bodyStart])
                var p = bodyStart + 1
                let listEnd = min(bodyEnd, p + listLen)
                while p + 2 <= listEnd {
                    parsed.supportedVersions.append(u16(data, p))
                    p += 2
                }
            case 0x000a: // supported_groups: list_len(2) + uint16[]
                guard bodyStart + 2 <= bodyEnd else { break }
                let listLen = Int(u16(data, bodyStart))
                var p = bodyStart + 2
                let listEnd = min(bodyEnd, p + listLen)
                while p + 2 <= listEnd {
                    parsed.supportedGroups.append(u16(data, p))
                    p += 2
                }
            case 0x0033: // key_share: client_shares_len(2) + (group(2) + key_len(2) + key)[]
                guard bodyStart + 2 <= bodyEnd else { break }
                let listLen = Int(u16(data, bodyStart))
                var p = bodyStart + 2
                let listEnd = min(bodyEnd, p + listLen)
                while p + 4 <= listEnd {
                    let group = u16(data, p)
                    let keyLen = Int(u16(data, p + 2))
                    p += 4 + keyLen
                    if p <= listEnd {
                        parsed.keyShareGroups.append(group)
                    }
                }
            default:
                break
            }
        }
        return parsed
    }

    private static func u16(_ data: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }
}

/// Loopback TCP listener that accepts one connection, reads the initial TLS ClientHello
/// record, and closes the socket.
private final class ClientHelloCapture: Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let captured = OSAllocatedUnfairLock(initialState: [UInt8]?.none)

    var record: [UInt8]? { captured.withLock { $0 } }

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw EngineError.unsupported("socket") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard bound == 0, named == 0, listen(fd, 4) == 0 else {
            close(fd)
            throw EngineError.unsupported("listen")
        }
        var tv = timeval(tv_sec: 0, tv_usec: 100_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        listenFD = fd
        port = UInt16(bigEndian: addr.sin_port)
        Thread.detachNewThread { [self] in self.serve() }
    }

    func stop() {
        stopped.withLock { $0 = true }
    }

    private func serve() {
        defer { close(listenFD) }
        while !stopped.withLock({ $0 }) {
            let client = accept(listenFD, nil, nil)
            if client < 0 { continue }
            defer { close(client) }
            var tv = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var data = [UInt8]()
            var buf = [UInt8](repeating: 0, count: 8192)
            while data.count < 5 || data.count < 5 + Int((UInt16(data[3]) << 8) | UInt16(data[4])) {
                let n = recv(client, &buf, buf.count, 0)
                if n <= 0 { break }
                data.append(contentsOf: buf.prefix(n))
            }
            if !data.isEmpty {
                let snapshot = data
                captured.withLock { $0 = snapshot }
                return
            }
        }
    }
}

/// Allocates an unused ephemeral TCP port on 127.0.0.1 for spawning a local TLS server.
private func freeLoopbackPort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw EngineError.unsupported("socket") }
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    addr.sin_port = 0
    let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let named = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    guard bound == 0, named == 0 else { throw EngineError.unsupported("bind") }
    return UInt16(bigEndian: addr.sin_port)
}

/// Runs `/usr/bin/openssl s_server` pinned to a single TLS protocol flag (e.g. `-tls1_3`)
/// and collects its stdout/stderr so tests can inspect the negotiated handshake and SIP traffic.
private final class OpenSSLServer: Sendable {
    let port: UInt16
    private let process: Process
    private let outputLock = OSAllocatedUnfairLock(initialState: "")

    var output: String { outputLock.withLock { $0 } }

    init(cert: URL, key: URL, protocolFlag: String) throws {
        let port = try freeLoopbackPort()
        self.port = port
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        proc.arguments = [
            "s_server",
            "-accept", "\(port)",
            "-cert", cert.path,
            "-key", key.path,
            protocolFlag,
        ]
        let outPipe = Pipe()
        let inPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe
        proc.standardInput = inPipe
        self.process = proc

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            // At EOF availableData is empty on every call; unregister, or the handler spins.
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            guard let text = String(data: chunk, encoding: .utf8) else { return }
            self?.outputLock.withLock { $0.append(text) }
        }
        try proc.run()
    }

    func stop() {
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        if let pipe = process.standardOutput as? Pipe {
            pipe.fileHandleForReading.readabilityHandler = nil
        }
    }
}

private func generateSelfSignedCert(in dir: URL) throws -> (cert: URL, key: URL) {
    let cert = dir.appendingPathComponent("cert.pem")
    let key = dir.appendingPathComponent("key.pem")
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
    proc.arguments = [
        "req", "-x509",
        "-newkey", "rsa:2048",
        "-nodes",
        "-keyout", key.path,
        "-out", cert.path,
        "-days", "1",
        "-subj", "/CN=127.0.0.1",
    ]
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    try proc.run()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else {
        throw EngineError.unsupported("openssl req failed with \(proc.terminationStatus)")
    }
    return (cert, key)
}

// MARK: - TLS 1.3 & post-quantum key exchange tests

extension EngineTests {
    @Test func tlsClientHelloOffersTLS13AndX25519MLKEM768() async throws {
        let capture = try ClientHelloCapture()
        defer { capture.stop() }

        let engine = await makeEngine()
        try await engine.start(network: Self.network, codecPriorities: Engine.defaultCodecOrder)
        defer { Task { await engine.stop() } }

        let account = AccountConfig(
            displayName: "TLS",
            username: "1001",
            domain: "127.0.0.1",
            registrar: "127.0.0.1:\(capture.port)",
            transport: .tls,
            srtp: .disabled,
            verifyTLSCertificate: false
        )
        try await engine.addAccount(account, password: "secret")

        let gotHello = await waitUntil(timeout: 5) { capture.record != nil }
        #expect(gotHello, "expected PJSIP to send a TLS ClientHello")
        let record = try #require(capture.record)
        let hello = try #require(ParsedClientHello.parse(record))

        // TLS 1.3 (0x0304) and TLS 1.2 (0x0303) offered; TLS 1.1 (0x0302) and 1.0 (0x0301) disabled.
        #expect(hello.supportedVersions.contains(0x0304), "TLS 1.3 must be offered: \(hello.supportedVersions)")
        #expect(hello.supportedVersions.contains(0x0303), "TLS 1.2 must be offered: \(hello.supportedVersions)")
        #expect(!hello.supportedVersions.contains(0x0302), "TLS 1.1 must be disabled: \(hello.supportedVersions)")
        #expect(!hello.supportedVersions.contains(0x0301), "TLS 1.0 must be disabled: \(hello.supportedVersions)")

        // OpenSSL 3.5 post-quantum hybrid group X25519MLKEM768 (IANA codepoint 0x11ec).
        #expect(hello.supportedGroups.contains(0x11ec), "X25519MLKEM768 must be in supported_groups: \(hello.supportedGroups)")
        #expect(hello.keyShareGroups.contains(0x11ec), "X25519MLKEM768 must be in key_share: \(hello.keyShareGroups)")

        await engine.stop()
    }

    @Test func tlsNegotiatesTLS13AndTLS12AndRejectsTLS11() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cert, key) = try generateSelfSignedCert(in: dir)

        // 1. TLS 1.3 server: handshake succeeds and SIP REGISTER arrives over TLS 1.3.
        do {
            let server = try OpenSSLServer(cert: cert, key: key, protocolFlag: "-tls1_3")
            defer { server.stop() }
            #expect(await waitUntil(timeout: 5) { server.output.contains("ACCEPT") })

            let engine = await makeEngine()
            try await engine.start(network: Self.network, codecPriorities: Engine.defaultCodecOrder)
            let account = AccountConfig(
                displayName: "TLS13",
                username: "1001",
                domain: "127.0.0.1",
                registrar: "127.0.0.1:\(server.port)",
                transport: .tls,
                srtp: .disabled,
                verifyTLSCertificate: false
            )
            try await engine.addAccount(account, password: "secret")
            let received = await waitUntil(timeout: 5) { server.output.contains("REGISTER sip:127.0.0.1") }
            await engine.stop()
            #expect(received, "TLS 1.3 handshake should succeed and deliver REGISTER; output:\n\(server.output)")
        }

        // 2. TLS 1.2 server: backward compatibility preserved.
        do {
            let server = try OpenSSLServer(cert: cert, key: key, protocolFlag: "-tls1_2")
            defer { server.stop() }
            #expect(await waitUntil(timeout: 5) { server.output.contains("ACCEPT") })

            let engine = await makeEngine()
            try await engine.start(network: Self.network, codecPriorities: Engine.defaultCodecOrder)
            let account = AccountConfig(
                displayName: "TLS12",
                username: "1001",
                domain: "127.0.0.1",
                registrar: "127.0.0.1:\(server.port)",
                transport: .tls,
                srtp: .disabled,
                verifyTLSCertificate: false
            )
            try await engine.addAccount(account, password: "secret")
            let received = await waitUntil(timeout: 5) { server.output.contains("REGISTER sip:127.0.0.1") }
            await engine.stop()
            #expect(received, "TLS 1.2 handshake should succeed and deliver REGISTER; output:\n\(server.output)")
        }

        // 3. TLS 1.1 server: deprecated protocol must be rejected.
        do {
            let server = try OpenSSLServer(cert: cert, key: key, protocolFlag: "-tls1_1")
            defer { server.stop() }
            #expect(await waitUntil(timeout: 5) { server.output.contains("ACCEPT") })

            let engine = await makeEngine()
            try await engine.start(network: Self.network, codecPriorities: Engine.defaultCodecOrder)
            let account = AccountConfig(
                displayName: "TLS11",
                username: "1001",
                domain: "127.0.0.1",
                registrar: "127.0.0.1:\(server.port)",
                transport: .tls,
                srtp: .disabled,
                verifyTLSCertificate: false
            )
            try await engine.addAccount(account, password: "secret")
            let failed = await waitUntil(timeout: 5) {
                server.output.contains("ERROR") || server.output.contains("unsupported protocol")
            }
            await engine.stop()
            #expect(failed, "TLS 1.1 handshake should fail; output:\n\(server.output)")
            #expect(!server.output.contains("REGISTER sip:127.0.0.1"), "TLS 1.1 must not deliver REGISTER")
        }
    }
}
