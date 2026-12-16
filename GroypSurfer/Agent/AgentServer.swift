import Foundation
import Network

/// Localhost HTTP endpoint the Groyp Surfer MCP process forwards tool calls to.
/// Binds 127.0.0.1 only. The bearer token is written next to the port in the app's
/// Application Support folder; the MCP script reads it, callers never see it.
@MainActor
final class AgentServer {
    static let shared = AgentServer()

    private var listener: NWListener?
    private weak var store: TabStore?
    private weak var app: AppModel?
    private var port: Int?
    private var token: String

    private var directory: URL { Self.statusFile.deletingLastPathComponent() }

    private init() {
        token = AgentCredential.loadOrCreate(in: Self.statusFile.deletingLastPathComponent())
    }

    static var statusFile: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Parallax/agent.json")
    }

    func start(store: TabStore) {
        self.store = store
        self.app = store.app
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 0)
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] connection in
                connection.start(queue: .main)
                MainActor.assumeIsolated { self?.receive(connection, buffer: Data()) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    if case .ready = state, let port = listener.port?.rawValue {
                        self?.port = Int(port)
                        self?.writeStatus(port: Int(port))
                    }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            store.post(Notice(text: "Local assistant connection failed to start", symbol: .unplug, kind: .error))
        }
    }

    private func writeStatus(port: Int) {
        let file = Self.statusFile
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let body: [String: Any] = ["port": port, "token": token]
        if let data = try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted]) {
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                var buffer = buffer
                if let data { buffer.append(data) }
                if let request = HTTPRequest(buffer) {
                    Task { await self.respond(connection, request: request) }
                } else if complete || buffer.count > 2_000_000 {
                    connection.cancel()
                } else {
                    self.receive(connection, buffer: buffer)
                }
            }
        }
    }

    /// Replaces the loopback bearer token. Terminal MCP clients read it from agent.json.
    func rotateToken() {
        token = AgentCredential.rotate(in: directory)
        if let port { writeStatus(port: port) }
    }

    /// Constant-time comparison, so response timing says nothing about how much of a guess was right.
    nonisolated static func tokenMatches(_ sent: String?, _ expected: String) -> Bool {
        guard let sent, !expected.isEmpty else { return false }
        let a = Array(sent.utf8), b = Array(expected.utf8)
        var diff = UInt8(a.count == b.count ? 0 : 1)
        for i in 0..<b.count { diff |= b[i] ^ (i < a.count ? a[i] : 0) }
        return diff == 0
    }

    private func respond(_ connection: NWConnection, request: HTTPRequest) async {
        let result: [String: Any]
        if !Self.tokenMatches(request.token, token) {
            result = ["ok": false, "error": "Unauthorized"]
        } else if request.path != "/v1/call" {
            result = ["ok": false, "error": "Not found"]
        } else if (app?.keyStore ?? store)?.isTor == true {
            // Terminal clients send what they read to models outside Tor.
            result = ["ok": false, "error": "The window in front is a Tor window. Its pages aren’t shared with tools outside Tor."]
        } else if let store = app?.keyStore ?? store {
            // Everything on this listener is a terminal client. No header can claim to be the column.
            let caller = AgentCaller.local
            let name = request.json["tool"] as? String ?? ""
            let args = request.json["arguments"] as? [String: Any] ?? [:]
            result = await AgentActions.perform(name, args, store: store, caller: caller)
        } else {
            result = ["ok": false, "error": "Browser window is gone"]
        }
        let body = (try? JSONSerialization.data(withJSONObject: result)) ?? Data("{}".utf8)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var bytes = Data(header.utf8)
        bytes.append(body)
        connection.send(content: bytes, completion: .contentProcessed { _ in connection.cancel() })
    }
}

private struct HTTPRequest {
    var path: String
    var token: String?
    var json: [String: Any]

    init?(_ data: Data) {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(data: data[..<headerEnd.lowerBound], encoding: .utf8) ?? ""
        let lines = head.components(separatedBy: "\r\n")
        guard let start = lines.first?.split(separator: " ") , start.count >= 2 else { return nil }
        path = String(start[1])
        var length = 0
        var token: String?
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            if parts[0].caseInsensitiveCompare("Content-Length") == .orderedSame {
                // A negative or absurd length must not build an invalid range below.
                guard let value = Int(parts[1]), value >= 0, value <= 2_000_000 else { return nil }
                length = value
            }
            if parts[0].caseInsensitiveCompare("Authorization") == .orderedSame {
                let value = parts[1]
                token = value.hasPrefix("Bearer ") ? String(value.dropFirst("Bearer ".count)) : value
            }
        }
        let bodyStart = headerEnd.upperBound
        guard data.count >= bodyStart + length else { return nil }
        let body = data[bodyStart..<(bodyStart + length)]
        self.token = token
        json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
    }
}
