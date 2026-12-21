import Foundation
import Network
import NetworkExtension

// System extension only. No payload logging, DNS rewriting, or persistent caps.
// A flow is claimed only when a live approved rule matches its signing ID.
final class TrafficProvider: NETransparentProxyProvider {
    private let lane = DispatchQueue(label: "networkpulse.traffic.provider")
    private var engine = TrafficPolicyEngine()
    private var relays: [UUID: TCPRelay] = [:]
    private var running = false
    override func startProxy(options: [String: Any]? = nil, completionHandler: @escaping (Error?) -> Void) {
        let settings = NETransparentProxyNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.includedNetworkRules = [NENetworkRule(remoteNetwork: nil, remotePrefix: 0, localNetwork: nil, localPrefix: 0, protocol: .TCP, direction: .outbound)]
        // Do not touch loopback connections or conventional DNS traffic.
        settings.excludedNetworkRules = [
            NENetworkRule(remoteNetwork: NetworkExtension.NWHostEndpoint(hostname: "127.0.0.0", port: "0"), remotePrefix: 8, localNetwork: nil, localPrefix: 0, protocol: .TCP, direction: .outbound),
            NENetworkRule(remoteNetwork: NetworkExtension.NWHostEndpoint(hostname: "::1", port: "0"), remotePrefix: 128, localNetwork: nil, localPrefix: 0, protocol: .TCP, direction: .outbound),
            NENetworkRule(remoteNetwork: NetworkExtension.NWHostEndpoint(hostname: "0.0.0.0", port: "53"), remotePrefix: 0, localNetwork: nil, localPrefix: 0, protocol: .TCP, direction: .outbound),
            NENetworkRule(remoteNetwork: NetworkExtension.NWHostEndpoint(hostname: "::", port: "53"), remotePrefix: 0, localNetwork: nil, localPrefix: 0, protocol: .TCP, direction: .outbound)
        ]
        setTunnelNetworkSettings(settings) { error in
            self.lane.async { self.running = error == nil; completionHandler(error) }
        }
    }
    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        lane.async {
            self.running = false; self.engine.clear()
            let active = Array(self.relays.values); active.forEach { $0.finish() }; self.relays.removeAll()
            completionHandler()
        }
    }
    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        lane.async {
            let decoded = messageData.count <= 32_768 ? try? JSONDecoder().decode(TrafficPolicyMessage.self, from: messageData) : nil
            let accepted = self.running && (decoded.map { self.engine.replace($0, now: Date(), uptime: ProcessInfo.processInfo.systemUptime) } ?? false)
            completionHandler?(try? JSONEncoder().encode(TrafficPolicyReply(accepted: accepted, active: accepted ? decoded?.rules.count ?? 0 : 0)))
        }
    }
    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        guard let tcp = flow as? NEAppProxyTCPFlow, !flow.isBound,
              let endpoint = tcp.remoteEndpoint as? NetworkExtension.NWHostEndpoint,
              let port = Network.NWEndpoint.Port(endpoint.port), port.rawValue != 0 && port.rawValue != 53 else { return false }
        let app = flow.metaData.sourceAppSigningIdentifier
        return lane.sync {
            guard self.running, self.relays.count < 128, self.engine.active(app: app, now: Date(), uptime: ProcessInfo.processInfo.systemUptime) else { return false }
            let key = UUID()
            let parameters = NWParameters.tcp
            let connection = NWConnection(host: Network.NWEndpoint.Host(endpoint.hostname), port: port, using: parameters)
            let relay = TCPRelay(flow: tcp, connection: connection, lane: self.lane, grant: { [weak self] direction, size in
                guard let self = self else { return 0 }
                return self.engine.delay(app: app, direction: direction, bytes: size, now: Date(), uptime: ProcessInfo.processInfo.systemUptime)
            }, finished: { [weak self] in self?.relays.removeValue(forKey: key) })
            self.relays[key] = relay; relay.start(); return true
        }
    }
}

// All mutable relay state stays on one queue. Each direction keeps at most one
// outstanding read/write. Delay only writes, retaining TCP backpressure.
private final class TCPRelay {
    let flow: NEAppProxyTCPFlow
    let connection: NWConnection
    let lane: DispatchQueue
    let grant: (TrafficDirection, Int) -> TimeInterval
    let finished: () -> Void
    var closed = false, opened = false, uploadEOF = false, downloadEOF = false
    init(flow: NEAppProxyTCPFlow, connection: NWConnection, lane: DispatchQueue,
         grant: @escaping (TrafficDirection, Int) -> TimeInterval, finished: @escaping () -> Void) {
        self.flow = flow; self.connection = connection; self.lane = lane; self.grant = grant; self.finished = finished
    }
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self, !self.closed else { return }
            switch state {
            case .ready where !self.opened:
                self.opened = true
                self.flow.open(withLocalEndpoint: nil) { error in
                    self.lane.async { if error != nil { self.finish(error) } else if !self.closed { self.readUpload(); self.readDownload() } }
                }
            case .failed(let error): self.finish(error)
            case .cancelled: self.finish()
            default: break
            }
        }
        connection.start(queue: lane)
        lane.asyncAfter(deadline: .now() + 15) { [weak self] in if let self = self, !self.opened { self.finish() } }
    }
    func readUpload() {
        guard !closed else { return }
        flow.readData { data, error in
            self.lane.async {
                guard !self.closed else { return }
                if let error = error { self.finish(error); return }
                guard let data = data, !data.isEmpty else {
                    self.uploadEOF = true; self.flow.closeReadWithError(nil)
                    self.connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
                        if let error = error { self.finish(error) } else { self.finishIfEOF() }
                    }); return
                }
                self.forward(data, offset: 0, direction: .upload) { self.readUpload() }
            }
        }
    }
    func readDownload() {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: TrafficPolicyEngine.chunk) { data, _, complete, error in
            guard !self.closed else { return }
            if let error = error { self.finish(error); return }
            let continuation = {
                if complete { self.downloadEOF = true; self.flow.closeWriteWithError(nil); self.finishIfEOF() }
                else { self.readDownload() }
            }
            if let data = data, !data.isEmpty { self.forward(data, offset: 0, direction: .download, then: continuation) }
            else { continuation() }
        }
    }
    func forward(_ data: Data, offset: Int, direction: TrafficDirection, then: @escaping () -> Void) {
        guard !closed else { return }
        guard offset < data.count else { then(); return }
        let length = min(TrafficPolicyEngine.chunk, data.count - offset)
        let delay = grant(direction, length)
        if delay > 0 {
            lane.asyncAfter(deadline: .now() + max(0.0005, min(0.05, delay))) { [weak self] in self?.forward(data, offset: offset, direction: direction, then: then) }
            return
        }
        let start = data.index(data.startIndex, offsetBy: offset)
        let bytes = data.subdata(in: start..<data.index(start, offsetBy: length))
        let done: (Error?) -> Void = { error in
            self.lane.async {
                if let error = error { self.finish(error) }
                else { self.forward(data, offset: offset + length, direction: direction, then: then) }
            }
        }
        if direction == .upload { connection.send(content: bytes, completion: .contentProcessed { done($0) }) }
        else { flow.write(bytes, withCompletionHandler: done) }
    }
    func finishIfEOF() { if uploadEOF && downloadEOF { finish() } }
    func finish(_ error: Error? = nil) {
        guard !closed else { return }; closed = true
        connection.stateUpdateHandler = nil; connection.cancel()
        flow.closeReadWithError(error); flow.closeWriteWithError(error); finished()
    }
}
