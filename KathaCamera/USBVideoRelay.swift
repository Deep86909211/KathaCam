import Darwin
import Foundation
import libsrt
import Network

// usbmuxd connects to the phone's loopback port. It does not expose this port to Wi-Fi.
final class USBVideoServer: @unchecked Sendable {
    static let phonePort: UInt16 = 8766
    struct Status {
        var ready = false
        var hasClient = false
        var bytesSent: UInt64 = 0
        var error: String?
    }

    private let queue = DispatchQueue(label: "in.kathacamera.usb", qos: .userInitiated)
    private var listener: NWListener?
    private var client: NWConnection?
    private var status = Status()
    private var sending = false
    private var pending = Data()
    private var flushScheduled = false

    func start() {
        queue.async {
            guard self.listener == nil, let port = NWEndpoint.Port(rawValue: Self.phonePort) else { return }
            self.status = Status()
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let parameters = NWParameters(tls: nil, tcp: tcp)
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
            do {
                let listener = try NWListener(using: parameters)
                self.listener = listener
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self, self.listener === listener else { return }
                    switch state {
                    case .ready: self.status.ready = true
                    case .failed:
                        self.status.ready = false
                        self.status.error = "Could not open the phone’s USB relay port."
                        self.listener?.cancel()
                        self.listener = nil
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.start(queue: self.queue)
            } catch {
                self.status.error = "Could not start the phone’s USB relay."
            }
        }
    }

    func snapshot() -> Status { queue.sync { status } }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.disconnect()
            self.status = Status()
        }
    }

    private func accept(_ connection: NWConnection) {
        guard client == nil, case .hostPort(let host, _) = connection.endpoint,
              Self.isLoopback(host) else {
            connection.cancel()
            return
        }
        client = connection
        status.bytesSent = 0
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.client === connection else { return }
            switch state {
            case .ready:
                self.status.hasClient = true
                // The companion never sends application data. An EOF detects unplug while idle.
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) {
                    [weak self, weak connection] _, _, _, _ in
                    guard let self, self.client === connection else { return }
                    self.disconnect()
                }
            case .failed, .cancelled: self.disconnect()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private static func isLoopback(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let address): return address.rawValue.first == 127
        case .ipv6(let address):
            let bytes = Array(address.rawValue)
            guard bytes.count == 16 else { return false }
            return (bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1)
                || (bytes.prefix(10).allSatisfy { $0 == 0 }
                    && bytes[10] == 255 && bytes[11] == 255 && bytes[12] == 127)
        default: return false
        }
    }

    private func disconnect() {
        let previous = client
        client = nil
        status.hasClient = false
        sending = false
        pending.removeAll(keepingCapacity: true)
        flushScheduled = false
        previous?.cancel()
    }

    func offer(_ packet: Data) {
        queue.sync {
            guard status.hasClient else { return }
            // Bound the TCP enqueue. A stalled relay reconnects at clean TS packet boundaries.
            guard pending.count + packet.count <= 128 * 1024 else { disconnect(); return }
            pending.append(packet)
            guard !sending, !flushScheduled else { return }
            flushScheduled = true
            let current = client
            queue.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self, weak current] in
                guard let self, self.client === current else { return }
                self.flushScheduled = false
                self.flush()
            }
        }
    }

    private func flush() {
        guard !sending, !pending.isEmpty, let client, status.hasClient else { return }
        let bytes = pending
        pending = Data()
        sending = true
        client.send(content: bytes, completion: .contentProcessed { [weak self, weak client] error in
            guard let self, self.client === client else { return }
            self.sending = false
            if error != nil { self.disconnect(); return }
            self.status.bytesSent &+= UInt64(bytes.count)
            self.flush()
        })
    }
}

// The normal HaishinKit encoder and muxer publish to this short, private loopback hop.
// The relay forwards the emitted TS bytes unchanged to the USB listener.
final class LoopbackTSReceiver: @unchecked Sendable {
    enum Failure: LocalizedError {
        case bind
        var errorDescription: String? { "Could not start the MPEG-TS relay inside the phone." }
    }

    let address: URL
    private let worker = DispatchQueue(label: "in.kathacamera.usb.ts", qos: .userInitiated)
    private let lock = NSLock()
    private var listening: SRTSOCKET
    private var accepted = SRT_INVALID_SOCK
    private var stopped = false
    private let done = DispatchGroup()

    init(server: USBVideoServer) throws {
        _ = srt_startup()
        let socket = srt_create_socket()
        var keepSocket = false
        defer {
            if !keepSocket {
                if socket != SRT_INVALID_SOCK { _ = srt_close(socket) }
                _ = srt_cleanup()
            }
        }
        guard socket != SRT_INVALID_SOCK else { throw Failure.bind }
        var latency: Int32 = 20
        guard srt_setsockflag(socket, SRTO_LATENCY, &latency, 4) == 0 else { throw Failure.bind }
        var local = sockaddr_in()
        let length = Int32(MemoryLayout<sockaddr_in>.size)
        local.sin_len = UInt8(length)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { srt_bind(socket, $0, length) }
        }
        guard bound == 0, srt_listen(socket, 1) == 0 else { throw Failure.bind }
        var addressLength = length
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { srt_getsockname(socket, $0, &addressLength) }
        }
        guard named == 0, let address = URL(string:
            "srt://127.0.0.1:\(UInt16(bigEndian: local.sin_port))?mode=caller&latency=20"
        ) else { throw Failure.bind }
        self.address = address
        listening = socket
        keepSocket = true
        done.enter()
        worker.async {
            self.receive(socket, server: server)
            self.closeSockets()
            _ = srt_cleanup()
            self.done.leave()
        }
    }

    private func receive(_ socket: SRTSOCKET, server: USBVideoServer) {
        let peer = srt_accept(socket, nil, nil)
        guard peer != SRT_INVALID_SOCK else { return }
        lock.lock()
        if stopped {
            lock.unlock()
            _ = srt_close(peer)
            return
        }
        accepted = peer
        lock.unlock()
        var bytes = [UInt8](repeating: 0, count: 1316)
        while true {
            let count = bytes.withUnsafeMutableBytes { buffer -> Int32 in
                guard let pointer = buffer.baseAddress?.assumingMemoryBound(to: CChar.self) else { return -1 }
                return srt_recvmsg(peer, pointer, Int32(buffer.count))
            }
            guard count > 0 else { return }
            server.offer(Data(bytes.prefix(Int(count))))
        }
    }

    private func closeSockets() {
        lock.lock()
        stopped = true
        let peer = accepted
        let socket = listening
        accepted = SRT_INVALID_SOCK
        listening = SRT_INVALID_SOCK
        lock.unlock()
        if peer != SRT_INVALID_SOCK { _ = srt_close(peer) }
        if socket != SRT_INVALID_SOCK { _ = srt_close(socket) }
    }

    func stop() async {
        closeSockets()
        await withCheckedContinuation { continuation in
            done.notify(queue: worker) { continuation.resume() }
        }
    }
}
