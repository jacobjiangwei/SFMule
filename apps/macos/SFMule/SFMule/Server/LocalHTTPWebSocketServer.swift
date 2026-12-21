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
    private var wsClients: [UUID: (conn: NWConnection, workspaceID: String?)] = [:]
    private var fanoutTask: Task<Void, Never>?
    private(set) var port: UInt16 = 0

    init(db: ChatDatabase, mcp: MCPBridgeHandler, appLog: AppLogStore) {
        self.db = db
        self.mcp = mcp
        self.appLog = appLog
    }

    func start(preferredPort: UInt16 = 4175) async throws -> UInt16 {
        if listener != nil, port != 0 { return port }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: preferredPort) ?? .any)
        let nwListener: NWListener
        do { nwListener = try NWListener(using: params) }
        catch {
            let fallback = NWParameters.tcp
            fallback.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
            nwListener = try NWListener(using: fallback)
        }
        self.listener = nwListener
        let boundPort: UInt16 = try await withCheckedThrowingContinuation { cont in
            let resumed = LockedFlag()
            nwListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.claim() { cont.resume(returning: nwListener.port?.rawValue ?? preferredPort) }
                case .failed(let err):
                    if resumed.claim() { cont.resume(throwing: err) }
                default: break
                }
            }
            nwListener.newConnectionHandler = { [weak self] conn in
                Task { await self?.accept(conn) }
            }
            nwListener.start(queue: queue)
        }
        self.port = boundPort
        await appLog.log("info", scope: "server", "本机 HTTP/WS/MCP 服务已启动：http://127.0.0.1:\(boundPort)")
        startEventFanout()
        return boundPort
    }

    func stop() {
        fanoutTask?.cancel(); fanoutTask = nil
        for (_, client) in wsClients { client.conn.cancel() }
        wsClients.removeAll()
        listener?.cancel(); listener = nil
        port = 0
    }

    func broadcastCustomJSON(_ json: String, workspaceID: String? = nil) {
        let frame = WebSocketCodec.encodeText(json)
        for (_, client) in wsClients where workspaceID == nil || client.workspaceID == nil || client.workspaceID == workspaceID {
            client.conn.send(content: frame, completion: .idempotent)
        }
    }

    private func startEventFanout() {
        fanoutTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.db.subscribeEvents()
            for await event in stream {
                if Task.isCancelled { break }
                let envelope = "{\"seq\":\(event.seq),\"type\":\"\(event.type)\",\"workspaceId\":\(event.workspaceID.map { "\"\($0)\"" } ?? "null"),\"payload\":\(event.payloadJSON)}"
                await self.broadcastCustomJSON(envelope, workspaceID: event.workspaceID)
            }
        }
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
        if (req.path == "/ws" || req.path == "/ws/agent"),
           req.headers["upgrade"]?.lowercased() == "websocket",
           let key = req.headers["sec-websocket-key"] {
            await upgradeWebSocket(req: req, key: key, conn: conn)
            return
        }
        if req.path == "/health" {
            sendHTTP(conn, status: 200, body: Data("{\"ok\":true,\"app\":\"SFMule\",\"port\":\(port)}".utf8))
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

    private func upgradeWebSocket(req: ParsedHTTPRequest, key: String, conn: NWConnection) async {
        let accept = WebSocketCodec.acceptKey(for: key)
        let header = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in })
        let clientID = UUID()
        let wsFilter = req.query["workspaceId"]
        wsClients[clientID] = (conn, wsFilter)
        await appLog.log("info", scope: "server", "WebSocket 客户端连接 \(req.path)（当前在线 \(wsClients.count)）")
        let after = Int64(req.query["after"] ?? "0") ?? 0
        if let missed = try? await db.eventsAfter(seq: after, workspaceID: wsFilter) {
            for ev in missed {
                let msg = "{\"seq\":\(ev.seq),\"type\":\"\(ev.type)\",\"workspaceId\":\(ev.workspaceID.map { "\"\($0)\"" } ?? "null"),\"payload\":\(ev.payloadJSON)}"
                conn.send(content: WebSocketCodec.encodeText(msg), completion: .idempotent)
            }
        }
        let cursor = (try? await db.latestCursor()) ?? after
        conn.send(content: WebSocketCodec.encodeText("{\"type\":\"ready\",\"cursor\":\(cursor)}"), completion: .idempotent)
        pumpWebSocketRead(clientID: clientID, conn: conn, buffer: Data())
    }

    private func pumpWebSocketRead(clientID: UUID, conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] chunk, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if error != nil || (isComplete && (chunk == nil || chunk!.isEmpty)) {
                Task { await self.dropClient(clientID) }
                return
            }
            var buf = buffer
            if let chunk { buf.append(chunk) }
            while let frame = WebSocketCodec.decodeNextFrame(from: &buf) {
                if frame.opcode == WebSocketOpcode.ping.rawValue {
                    conn.send(content: WebSocketCodec.encodeFrame(opcode: .pong, payload: frame.payload), completion: .idempotent)
                } else if frame.opcode == WebSocketOpcode.close.rawValue {
                    conn.send(content: WebSocketCodec.encodeFrame(opcode: .close, payload: Data()), completion: .contentProcessed { _ in conn.cancel() })
                    Task { await self.dropClient(clientID) }
                    return
                }
            }
            Task { await self.pumpWebSocketRead(clientID: clientID, conn: conn, buffer: buf) }
        }
    }

    private func dropClient(_ id: UUID) { wsClients.removeValue(forKey: id)?.conn.cancel() }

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
