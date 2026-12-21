import Foundation

enum TunnelState: String {
    case disconnected = "Disconnesso"
    case starting = "Connessione in corso"
    case connected = "Connesso"
    case degraded = "Connessione da verificare"
    case stopping = "Disconnessione in corso"
    case failed = "Errore"
}

enum TunnelHealth {
    // The health URL is generated only for this invocation of tunnel-client.
    static func localBase(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 128,
              let parts = URLComponents(string: trimmed),
              parts.scheme == "http", parts.host == "127.0.0.1",
              let port = parts.port, (1...65535).contains(port),
              parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil, parts.path.isEmpty || parts.path == "/" else { return nil }
        return URL(string: "http://127.0.0.1:\(port)")
    }

    private struct Snapshot: Decodable {
        let schema_version: Int
        let live: Bool
        let ready: Bool
        let components: Components?
        struct Components: Decodable {
            let controlPlane: Plane?
            enum CodingKeys: String, CodingKey { case controlPlane = "control-plane" }
        }
        struct Plane: Decodable {
            let status: String
            let state: String
            let details: Details?
        }
        struct Details: Decodable {
            let last_success: String?
            let consecutive_failures: Int?
        }
    }

    static func assess(_ data: Data, now: Date = Date()) -> TunnelState {
        guard data.count <= 65_536,
              let s = try? JSONDecoder().decode(Snapshot.self, from: data),
              s.schema_version == 1, s.live else { return .degraded }
        guard s.ready, let plane = s.components?.controlPlane,
              plane.status == "ok", ["polling", "idle", "backpressured"].contains(plane.state),
              let d = plane.details, d.consecutive_failures == 0,
              let stamp = d.last_success else { return .degraded }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let success = iso.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp)
        guard let success, (-5...120).contains(now.timeIntervalSince(success)) else { return .degraded }
        return .connected
    }
}

// One bounded loopback probe at a time; no redirects, cookies or proxy.
final class HealthProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var bytes = Data()
    private var accepted = false
    private var completion: ((Data?) -> Void)?
    private var session: URLSession?
    func get(_ base: URL, completion: @escaping (Data?) -> Void) {
        self.completion = completion
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2
        cfg.timeoutIntervalForResource = 3
        cfg.connectionProxyDictionary = [:]
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        self.session = session
        session.dataTask(with: URL(string: base.absoluteString + "/health?details=true")!).resume()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        accepted = (response as? HTTPURLResponse)?.statusCode == 200 && response.expectedContentLength <= 65_536
        completionHandler(accepted ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard bytes.count + data.count <= 65_536 else { accepted = false; dataTask.cancel(); return }
        bytes.append(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        completion?(accepted && error == nil ? bytes : nil)
        completion = nil
        session.finishTasksAndInvalidate()
        self.session = nil
    }
}
