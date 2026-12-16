import Foundation
#if os(macOS)
import Darwin

private struct NetworkCollectionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private enum NetworkCommand {
    // Use anonymous temporary files rather than pipes: commands writing more
    // than a pipe buffer cannot deadlock waiting for a reader. No shell is used.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 3,
                    emptyExitOne: Bool = false) throws -> String {
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent("networkpulse-\(UUID().uuidString)")
        try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: url) }
        let stdout = url.appendingPathComponent("stdout"), stderr = url.appendingPathComponent("stderr")
        guard fm.createFile(atPath: stdout.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              fm.createFile(atPath: stderr.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw NetworkCollectionError(message: "Unable to create command output files")
        }
        let out = try FileHandle(forWritingTo: stdout), err = try FileHandle(forWritingTo: stderr)
        defer { try? out.close(); try? err.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        process.environment = environment
        let completed = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in completed.signal() }
        try process.run()
        if completed.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            if completed.wait(timeout: .now() + 0.25) == .timedOut, process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
            throw NetworkCollectionError(message: "\(executable.split(separator: "/").last ?? "Collector") timed out")
        }
        let size = (try fm.attributesOfItem(atPath: stdout.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size <= 8 * 1024 * 1024 else { throw NetworkCollectionError(message: "Collector output exceeds 8 MB") }
        let data = try String(contentsOf: stdout, encoding: .utf8)
        let allowedEmpty = emptyExitOne && process.terminationStatus == 1 && data.isEmpty &&
            (try? String(contentsOf: stderr, encoding: .utf8))?.isEmpty == true
        guard process.terminationStatus == 0 || allowedEmpty else {
            throw NetworkCollectionError(message: "\(executable.split(separator: "/").last ?? "Collector") failed (exit \(process.terminationStatus))")
        }
        return data
    }
}

private enum NativeInterfaceCollector {
    static func sample() throws -> [NetworkInterface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let head = first else {
            throw NetworkCollectionError(message: "Interface counters unavailable")
        }
        defer { freeifaddrs(head) }
        var current: UnsafeMutablePointer<ifaddrs>? = head
        var result: [NetworkInterface] = []
        while let node = current {
            let item = node.pointee
            current = item.ifa_next
            guard let addr = item.ifa_addr, Int32(addr.pointee.sa_family) == AF_LINK,
                  item.ifa_flags & UInt32(IFF_UP) != 0,
                  let namePointer = item.ifa_name, let data = item.ifa_data else { continue }
            let name = String(cString: namePointer)
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            result.append(.init(name: name, kind: .classify(name),
                                bytes: .init(received: UInt64(stats.ifi_ibytes), sent: UInt64(stats.ifi_obytes)), wraps32: true))
        }
        // getifaddrs supplies names/flags but its if_data ABI has 32-bit
        // counters. NET_RT_IFLIST2 exposes the matching 64-bit statistics.
        // If the route query is unavailable, retain the conservative fallback.
        let wide = wideCounters()
        return result.map { item in
            guard let bytes = wide[item.name] else { return item }
            return .init(name: item.name, kind: item.kind, bytes: bytes)
        }
    }

    private static func wideCounters() -> [String: NetworkBytes] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        let mibLength = UInt32(mib.count)
        guard sysctl(&mib, mibLength, nil, &length, nil, 0) == 0,
              length > 0, length <= 8 * 1024 * 1024 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: length)
        let rc = buffer.withUnsafeMutableBytes { raw in
            sysctl(&mib, mibLength, raw.baseAddress, &length, nil, 0)
        }
        guard rc == 0, length <= buffer.count else { return [:] }
        return buffer.withUnsafeBytes { raw in
            var offset = 0
            var result: [String: NetworkBytes] = [:]
            // Every routing message starts with UInt16 length, UInt8 version,
            // UInt8 type. Only IFINFO2 carries if_msghdr2; skip other messages.
            while offset + 4 <= length {
                let size = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard size >= 4, size <= length - offset else { break }
                if raw[offset + 3] == UInt8(RTM_IFINFO2), size >= MemoryLayout<if_msghdr2>.size {
                    let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
                    let valid = name.withUnsafeMutableBufferPointer {
                        if_indextoname(UInt32(header.ifm_index), $0.baseAddress) != nil
                    }
                    if valid {
                        result[String(cString: name)] = .init(received: header.ifm_data.ifi_ibytes,
                                                             sent: header.ifm_data.ifi_obytes)
                    }
                }
                offset += size
            }
            return result
        }
    }
}

private enum NativeProcessCollector {
    struct Result { let processes: [NetworkProcess]; let status: String? }

    static func sample() throws -> Result {
        let output = try NetworkCommand.run("/usr/bin/nettop", ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"])
        guard let rows = NetworkParse.nettop(output) else {
            throw NetworkCollectionError(message: "Unsupported nettop output schema")
        }
        var processes: [NetworkProcess] = []
        var omitted = 0
        for row in rows {
            // Validate process lifetime from libproc start timestamp. If the
            // process exited or permissions hide identity, omit rather than
            // accidentally attribute another process's counter to reused PID.
            var info = proc_bsdinfo()
            let expected = MemoryLayout<proc_bsdinfo>.size
            let count = withUnsafeMutablePointer(to: &info) {
                proc_pidinfo(row.pid, PROC_PIDTBSDINFO, 0, UnsafeMutableRawPointer($0), Int32(expected))
            }
            guard count == Int32(expected) else { omitted += 1; continue }
            let lifetime = "\(row.pid):\(info.pbi_start_tvsec):\(info.pbi_start_tvusec)"
            var path = [CChar](repeating: 0, count: 4096)
            let length = path.withUnsafeMutableBufferPointer {
                proc_pidpath(row.pid, $0.baseAddress, UInt32($0.count))
            }
            let bundleName: String? = length > 0 ? applicationName(path: String(cString: path)) : nil
            processes.append(.init(id: lifetime, name: bundleName ?? row.name, pid: row.pid, bytes: row.bytes))
        }
        return Result(processes: processes, status: omitted == 0 ? nil : "\(omitted) process identities unavailable")
    }

    // Group helpers in the outer .app (e.g. Chromium framework helper). CLI
    // commands without app bundles retain the process name from nettop.
    private static func applicationName(path: String) -> String? {
        guard let component = path.split(separator: "/").first(where: { $0.hasSuffix(".app") }) else { return nil }
        return String(component.dropLast(4))
    }
}
#endif

// Instances are deliberately not Sendable; use a separate serial queue for
// each collector lane to isolate command latency from interface updates.
final class NetworkMonitor {
    private var interfaceDeltas = InterfaceDeltas()
    private var processDeltas = ProcessDeltas()

    func reset() { interfaceDeltas.reset(); processDeltas.reset() }

    func sample(includeProcesses: Bool = true, includeConnections: Bool = false,
                includeInterfaces: Bool = true) -> NetworkSnapshot {
        var total: NetworkTraffic?, interfaces: [NetworkTraffic] = [], processes: [NetworkTraffic] = []
        var connections: [NetworkConnection]?
        var interfaceStatus: String?, processStatus: String?, connectionStatus: String?
        #if os(macOS)
        if includeInterfaces {
            do {
                let counters = try NativeInterfaceCollector.sample()
                let result = interfaceDeltas.sample(counters, uptime: ProcessInfo.processInfo.systemUptime)
                total = result.total; interfaces = result.interfaces
                if total == nil { interfaceStatus = "Waiting for physical interface baseline" }
            } catch { interfaceDeltas.reset(); interfaceStatus = error.localizedDescription }
        }
        if includeProcesses {
            do {
                let sample = try NativeProcessCollector.sample()
                processes = processDeltas.sample(sample.processes, uptime: ProcessInfo.processInfo.systemUptime)
                processStatus = sample.status
            } catch { processDeltas.reset(); processStatus = error.localizedDescription }
        }
        if includeConnections {
            do {
                // Numeric addresses and ports only; no DNS resolution. lsof's
                // view is limited to the sockets available to this user.
                let output = try NetworkCommand.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-iUDP", "-FpcfPnT"], emptyExitOne: true)
                connections = NetworkParse.lsof(output)
            } catch { connectionStatus = error.localizedDescription }
        }
        #else
        if includeInterfaces { interfaceStatus = "Interface collector requires macOS" }
        if includeProcesses { processStatus = "Process collector requires macOS" }
        if includeConnections { connectionStatus = "Connection collector requires macOS" }
        #endif
        return .init(time: Date(), total: total, interfaces: interfaces, processes: processes, connections: connections,
                     interfaceStatus: interfaceStatus, processStatus: processStatus, connectionStatus: connectionStatus)
    }
}
