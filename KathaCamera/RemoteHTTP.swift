import Foundation
import Network

struct RemoteCommand: Decodable, Sendable {
    let action: String
    let value: String?
    let number: Double?
    let enabled: Bool?
    let x: Double?
    let y: Double?
}

private struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    enum Parse {
        case incomplete, invalid, complete(HTTPRequest)
    }

    static func parse(_ data: Data) -> Parse {
        let separator = Data([13, 10, 13, 10])
        guard let end = data.range(of: separator) else { return data.count < 4096 ? .incomplete : .invalid }
        guard end.lowerBound <= 4096,
              let header = String(data: data.prefix(upTo: end.lowerBound), encoding: .utf8) else {
            return .invalid
        }
        var lines = header.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[2] == "HTTP/1.1" else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines {
            let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return .invalid }
            let key = pair[0].lowercased()
            guard headers[key] == nil else { return .invalid }
            headers[key] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil,
              let count = Int(headers["content-length"] ?? "0"), (0...1024).contains(count) else {
            return .invalid
        }
        let body = data.suffix(from: end.upperBound)
        if body.count < count { return .incomplete }
        guard body.count == count else { return .invalid }
        return .complete(.init(method: String(first[0]), path: String(first[1]), headers: headers,
                               body: Data(body)))
    }
}

final class RemoteHTTP: @unchecked Sendable {
    typealias CommandHandler = @MainActor (RemoteCommand?) async -> (Int, Data)

    private final class Client {
        let connection: NWConnection
        var data = Data()
        var deadline: DispatchWorkItem?

        init(_ connection: NWConnection) { self.connection = connection }
    }

    private let queue = DispatchQueue(label: "in.kathacamera.remote", qos: .utility)
    private let pin: String
    private let page: Data
    private let command: CommandHandler
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var attempts = 0
    private var windowStarted = ContinuousClock.now
    private var lockedUntil: ContinuousClock.Instant?

    init(pin: String, page: Data, command: @escaping CommandHandler) {
        self.pin = pin
        self.page = page
        self.command = command
    }

    func start(report: @escaping @Sendable (UInt16?, String?) -> Void) {
        queue.async {
            do {
                let listener = try NWListener(using: .tcp, on: .any)
                listener.newConnectionHandler = { [weak self] in self?.accept($0) }
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    switch state {
                    case .ready: report(listener?.port?.rawValue, nil)
                    case .failed:
                        report(nil, "Could not open the remote server. Check Local Network access.")
                        self?.shutdown()
                    default: break
                    }
                }
                self.listener = listener
                listener.start(queue: self.queue)
            } catch {
                report(nil, "Could not start the local remote server.")
            }
        }
    }

    func stop() { queue.async { self.shutdown() } }

    private func shutdown() {
        listener?.cancel()
        listener = nil
        for client in Array(clients.values) { finish(client) }
    }

    private func accept(_ connection: NWConnection) {
        guard clients.count < 8, let peer = Self.peerIP(connection.endpoint),
              LocalIPv4.current().contains(where: { $0.contains(peer) }) else {
            connection.cancel()
            return
        }
        let client = Client(connection)
        clients[ObjectIdentifier(client)] = client
        let deadline = DispatchWorkItem { [weak self, weak client] in
            if let client { self?.finish(client) }
        }
        client.deadline = deadline
        queue.asyncAfter(deadline: .now() + .seconds(5), execute: deadline)
        connection.start(queue: queue)
        receive(client)
    }

    private func receive(_ client: Client) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) {
            [weak self, weak client] bytes, _, complete, error in
            guard let self, let client else { return }
            if let bytes { client.data.append(bytes) }
            switch HTTPRequest.parse(client.data) {
            case .complete(let request): self.route(request, client: client)
            case .incomplete where !complete && error == nil: self.receive(client)
            default: self.reply(client, status: 400)
            }
        }
    }

    private func route(_ request: HTTPRequest, client: Client) {
        guard let port = listener?.port?.rawValue, let host = request.headers["host"],
              let peer = Self.peerIP(client.connection.endpoint),
              LocalIPv4.current().contains(where: { $0.contains(peer) && host == "\($0.ip):\(port)" }) else {
            reply(client, status: 403)
            return
        }
        if request.method == "GET", request.path == "/" {
            reply(client, status: 200, body: page, type: "text/html; charset=utf-8")
            return
        }
        if let origin = request.headers["origin"], origin != "http://\(host)" {
            reply(client, status: 403)
            return
        }
        let now = ContinuousClock.now
        if let lockedUntil, lockedUntil > now {
            reply(client, status: 429)
            return
        }
        if windowStarted.duration(to: now) > .seconds(60) {
            attempts = 0
            windowStarted = now
        }
        guard request.headers["x-katha-pin"] == pin else {
            attempts += 1
            if attempts >= 6 {
                lockedUntil = now.advanced(by: .seconds(30))
                attempts = 0
            }
            reply(client, status: 401)
            return
        }
        let action: RemoteCommand?
        switch (request.method, request.path) {
        case ("GET", "/api/state"): action = nil
        case ("POST", "/api/action"):
            guard request.headers["origin"] == "http://\(host)",
                  request.headers["content-type"] == "application/json",
                  let decoded = try? JSONDecoder().decode(RemoteCommand.self, from: request.body) else {
                reply(client, status: 400)
                return
            }
            action = decoded
        default:
            reply(client, status: 404)
            return
        }
        Task { @MainActor [weak self, weak client] in
            guard let self, let client, !Task.isCancelled else { return }
            let (status, data) = await self.command(action)
            self.queue.async {
                guard self.clients[ObjectIdentifier(client)] === client else { return }
                self.reply(client, status: status, body: data)
            }
        }
    }

    private func reply(_ client: Client, status: Int, body: Data = Data(),
                       type: String = "application/json") {
        let headers = [
            "HTTP/1.1 \(status) Response",
            "Content-Type: \(type)", "Content-Length: \(body.count)",
            "Connection: close", "Cache-Control: no-store",
            "Referrer-Policy: no-referrer", "X-Content-Type-Options: nosniff",
            "Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; form-action 'none'; frame-ancestors 'none'",
            "", ""
        ].joined(separator: "\r\n")
        var response = Data(headers.utf8)
        response.append(body)
        client.connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                               completion: .contentProcessed { [weak self, weak client] _ in
            if let client { self?.finish(client) }
        })
    }

    private func finish(_ client: Client) {
        clients.removeValue(forKey: ObjectIdentifier(client))
        client.deadline?.cancel()
        client.connection.cancel()
    }

    private static func peerIP(_ endpoint: NWEndpoint) -> UInt32? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let address): return address.rawValue.reduce(0) { ($0 << 8) | UInt32($1) }
        case .ipv6(let address):
            let bytes = Array(address.rawValue)
            guard bytes.count == 16, bytes.prefix(10).allSatisfy({ $0 == 0 }),
                  bytes[10] == 255, bytes[11] == 255 else { return nil }
            return bytes.suffix(4).reduce(0) { ($0 << 8) | UInt32($1) }
        default: return nil
        }
    }
}
