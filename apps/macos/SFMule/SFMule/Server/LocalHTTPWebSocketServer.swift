import Foundation
import Network

nonisolated struct ParsedHTTPRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data
}

actor LocalHTTPWebSocketServer {
    private let db: ChatDatabase
    private let mcp: MCPBridgeHandler
    private let appLog: AppLogStore
    private let queue = DispatchQueue(label: "sfmule.local.server", qos: .userInitiated)
    private var listener: NWListener?
    private(set) var port: UInt16 = 0

    init(db: ChatDatabase, mcp: MCPBridgeHandler, appLog: AppLogStore) {
        self.db = db
        self.mcp = mcp
        self.appLog = appLog
    }

    func start(preferredPort: UInt16 = 4175) async throws -> UInt16 {
        if listener != nil, port != 0 { return port }
        let bound: (listener: NWListener, port: UInt16)
        do {
            bound = try await bindListener(port: preferredPort)
        } catch {
            // R-161 / D-069: async EADDRINUSE fallback to OS-assigned loopback port so dual instances never crash bootstrap.
            await appLog.log("warn", scope: "server", "首选端口 \(preferredPort) 不可用（\(error.localizedDescription)），回退至系统随机本机端口")
            bound = try await bindListener(port: nil)
        }
        self.listener = bound.listener
        self.port = bound.port
        await appLog.log("info", scope: "server", "本机 HTTP MCP 服务已启动：http://127.0.0.1:\(bound.port)/mcp")
        return bound.port
    }

    private func bindListener(port targetPort: UInt16?) async throws -> (listener: NWListener, port: UInt16) {
        let params = NWParameters.tcp
        let endpointPort: NWEndpoint.Port = targetPort.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: endpointPort)
        let nwListener = try NWListener(using: params)
        let resolvedPort: UInt16 = try await withCheckedThrowingContinuation { cont in
            let resumed = LockedFlag()
            nwListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.claim() { cont.resume(returning: nwListener.port?.rawValue ?? targetPort ?? 0) }
                case .failed(let err):
                    nwListener.cancel()
                    if resumed.claim() { cont.resume(throwing: err) }
                default: break
                }
            }
            nwListener.newConnectionHandler = { [weak self] conn in
                Task { await self?.accept(conn) }
            }
            nwListener.start(queue: queue)
        }
        return (nwListener, resolvedPort)
    }

    func stop() {
        listener?.cancel(); listener = nil
        port = 0
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        readHTTPRequest(conn: conn, accumulated: Data())
    }

    private func readHTTPRequest(conn: NWConnection, accumulated: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = accumulated
            if let chunk { buf.append(chunk) }
            if let req = Self.parseHTTP(buf) {
                Task { await self.handleHTTP(req, conn: conn) }
                return
            }
            if isComplete || error != nil || buf.count > 4_000_000 { conn.cancel(); return }
            Task { await self.readHTTPRequest(conn: conn, accumulated: buf) }
        }
    }

    private func handleHTTP(_ req: ParsedHTTPRequest, conn: NWConnection) async {
        if req.path == "/health" {
            sendHTTP(conn, status: 200, body: Data("{\"ok\":true,\"app\":\"SFMule\",\"protocol\":\"mcp-http\",\"port\":\(port)}".utf8))
            return
        }
        if req.path == "/mcp" && req.method == "POST" {
            let res = await mcp.handleRequest(body: req.body, query: req.query, headers: req.headers)
            await appLog.log("debug", scope: "server", "POST /mcp -> HTTP \(res.status)")
            sendHTTP(conn, status: res.status, body: res.data)
            return
        }
        if req.path == "/api/workspaces" && req.method == "GET" {
            let list = (try? await db.listWorkspaces()) ?? []
            sendHTTP(conn, status: 200, body: Data(SQLValue.encodeJSON(list).utf8))
            return
        }
        sendHTTP(conn, status: 404, body: Data("{\"error\":\"Not Found\"}".utf8))
    }

    private func sendHTTP(_ conn: NWConnection, status: Int, body: Data) {
        let reason = status == 200 ? "OK" : (status == 202 ? "Accepted" : (status == 400 ? "Bad Request" : "Not Found"))
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8); out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    private static func parseHTTP(_ data: Data) -> ParsedHTTPRequest? {
        let sep = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: sep) else { return nil }
        guard let headStr = String(data: data[..<range.lowerBound], encoding: .utf8) else { return nil }
        let lines = headStr.components(separatedBy: "\r\n")
        guard let first = lines.first?.split(separator: " "), first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        let bodyStart = range.upperBound
        let contentLen = Int(headers["content-length"] ?? "0") ?? 0
        guard data.count >= bodyStart + contentLen else { return nil }
        let target = String(first[1])
        let comps = URLComponents(string: "http://127.0.0.1\(target)")
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return ParsedHTTPRequest(method: String(first[0]), path: comps?.path ?? target, query: query, headers: headers, body: data[bodyStart..<(bodyStart + contentLen)])
    }
}

private nonisolated final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
