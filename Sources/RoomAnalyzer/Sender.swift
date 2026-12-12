import Foundation
import Network
import AnalyzerEngine

/// Sends hello and frame messages to Backstage over a WebSocket (Network framework), and
/// reconnects by itself with a growing wait: 1, 2, 4, 8, 16, then every 30 seconds.
final class Sender {
    enum State: Equatable {
        case off                 // no address set
        case connecting(String)  // host
        case connected(String)
        /// Waiting to try again: why, and when.
        case retrying(String, Date)
        case badAddress
    }

    /// Called on the main queue.
    var onState: ((State) -> Void)?

    private let q = DispatchQueue(label: "room-analyzer.sender")
    private var conn: NWConnection?
    private var url: URL?
    private var key = ""
    private var backoff = 1.0
    private var retry: DispatchWorkItem?
    private var helloTimer: DispatchSourceTimer?
    private var hello: HelloMessage?
    private var needCenters = true
    private var lastCenters: [Double]?
    private var inFlight = 0
    private var generation = 0
    private var state: State = .off { didSet { let s = state; DispatchQueue.main.async { self.onState?(s) } } }

    /// Point the sender at a Backstage and key. Reconnects only if something changed.
    func configure(address: String, key: String) {
        q.async {
            let url = AnalyzerProtocol.url(from: address)
            let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard url != self.url || key != self.key || self.conn == nil else { return }
            self.url = url
            self.key = key
            self.backoff = 1
            self.disconnect()
            if address.trimmingCharacters(in: .whitespaces).isEmpty { self.state = .off; return }
            guard url != nil else { self.state = .badAddress; return }
            self.connect()
        }
    }

    /// The hello to send now and every 5 seconds.
    func setHello(_ h: HelloMessage) {
        q.async {
            let changed = h != self.hello
            self.hello = h
            if changed, case .connected = self.state { self.sendHello() }
        }
    }

    /// Sends a frame if connected. Centres go out only after a hello or when they change.
    func send(_ frame: FrameMessage) {
        q.async {
            guard case .connected = self.state, let conn = self.conn else { return }
            // Never queue up a backlog on a slow network: drop frames instead.
            guard self.inFlight < 4 else { return }
            var f = frame
            if let c = f.centers {
                if !self.needCenters && c == self.lastCenters { f.centers = nil }
                else { self.lastCenters = c; self.needCenters = false }
            }
            self.write(f.json(), on: conn)
        }
    }

    // MARK: Private (on q)

    private func connect() {
        guard let url else { return }
        generation += 1
        let gen = generation
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.setAdditionalHeaders([(AnalyzerProtocol.keyHeader, key)])
        let params: NWParameters = url.scheme == "wss" ? .tls : .tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        let c = NWConnection(to: .url(url), using: params)
        conn = c
        let host = url.host ?? ""
        state = .connecting(host)
        c.stateUpdateHandler = { [weak self] st in
            guard let self, gen == self.generation else { return }
            switch st {
            case .ready:
                self.backoff = 1
                self.needCenters = true
                self.inFlight = 0
                self.state = .connected(host)
                self.sendHello()
                self.startHelloTimer()
                self.receive(on: c, gen: gen)
            case .preparing:
                break
            case .waiting(let e), .failed(let e):
                self.fail(Self.explain(e))
            case .cancelled, .setup:
                break
            @unknown default:
                break
            }
        }
        c.start(queue: q)
    }

    static func explain(_ e: NWError) -> String {
        switch e {
        // How the Network framework reports Backstage answering the WebSocket upgrade with
        // an error (401 for a wrong key, 404 for a Backstage without the analyzer).
        case .posix(let code) where code == .ECONNABORTED:
            return "Backstage turned the connection down. Check the key, and that Room Analyzer is turned on in Backstage."
        case .posix(let code) where code == .ECONNREFUSED:
            return "Backstage isn't answering at that address."
        case .posix(let code) where code == .ETIMEDOUT || code == .EHOSTUNREACH || code == .ENETUNREACH || code == .EHOSTDOWN:
            return "Can't reach Backstage. Is this Mac on the same network?"
        case .dns:
            return "Can't find that Backstage address."
        case .posix(let code) where code == .ECONNRESET || code == .EPIPE || code == .ENOTCONN || code == .ENODATA:
            return "Lost the connection to Backstage."
        default:
            return e.localizedDescription
        }
    }

    private func receive(on c: NWConnection, gen: Int) {
        c.receiveMessage { [weak self] _, ctx, _, err in
            guard let self, gen == self.generation else { return }
            if let err { self.fail(Self.explain(err)); return }
            if let m = ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata, m.opcode == .close {
                self.fail("Backstage closed the connection.")
                return
            }
            self.receive(on: c, gen: gen)
        }
    }

    private func sendHello() {
        guard let hello, let conn else { return }
        needCenters = true
        write(hello.json(), on: conn)
    }

    private func write(_ data: Data, on c: NWConnection) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "msg", metadata: [meta])
        inFlight += 1
        c.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.q.async { self?.inFlight = max(0, (self?.inFlight ?? 1) - 1) }
        })
    }

    private func startHelloTimer() {
        helloTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + AnalyzerProtocol.helloInterval, repeating: AnalyzerProtocol.helloInterval)
        t.setEventHandler { [weak self] in self?.sendHello() }
        t.resume()
        helloTimer = t
    }

    private func fail(_ why: String) {
        disconnect()
        let wait = backoff
        backoff = min(30, backoff * 2)
        state = .retrying(why, Date().addingTimeInterval(wait))
        let item = DispatchWorkItem { [weak self] in self?.connect() }
        retry = item
        q.asyncAfter(deadline: .now() + wait, execute: item)
    }

    private func disconnect() {
        generation += 1
        retry?.cancel(); retry = nil
        helloTimer?.cancel(); helloTimer = nil
        conn?.cancel(); conn = nil
        inFlight = 0
    }
}
