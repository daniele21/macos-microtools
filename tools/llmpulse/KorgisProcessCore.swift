import Foundation

struct KorgisProcessRow {
    let pid: Int
    let parent: Int
    let cpu: Double
    let rssKiB: Double
    let command: String
}
struct KorgisProcessSnapshot {
    let time: Date
    let roots: Int
    let count: Int
    let cpu: Double?
    let rssBytes: Double?
    let available: Bool
    var state: String {
        if !available { return "unavailable" }
        if roots == 0 { return "offline" }
        return "running" // Process presence, not proof of inference.
    }
}
enum KorgisProcessCore {
    static func parse(_ output: String) -> [KorgisProcessRow] {
        output.split(separator: "\n").compactMap { line in
            let parts = line.split(maxSplits: 4, whereSeparator: { $0.isWhitespace })
            guard parts.count == 5, let pid = Int(parts[0]), let parent = Int(parts[1]),
                  let cpu = Double(parts[2]), let rss = Double(parts[3]),
                  cpu.isFinite, rss.isFinite, cpu >= 0, rss >= 0 else { return nil }
            return KorgisProcessRow(pid: pid, parent: parent, cpu: cpu, rssKiB: rss, command: String(parts[4]))
        }
    }
    static func isRoot(_ row: KorgisProcessRow) -> Bool {
        // Korgis' documented entrypoint is "local-llm serve"; accept a direct
        // executable or the Python interpreter launching its console script.
        // Do not match unrelated commands merely mentioning a model or repo.
        let args = row.command.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let first = args.first else { return false }
        let executable = URL(fileURLWithPath: first).lastPathComponent
        func isServe(_ offset: Int) -> Bool {
            guard args.indices.contains(offset + 1) else { return false }
            let name = URL(fileURLWithPath: args[offset]).lastPathComponent
            return (name == "local-llm" || name == "korgis") && args[offset + 1] == "serve"
        }
        if isServe(0) { return true }
        if executable.hasPrefix("python"), isServe(1) { return true }
        // uv wrapper is deliberately excluded: it may be a shell/launcher,
        // and the actual server is detected independently.
        return false
    }
    static func summarize(_ rows: [KorgisProcessRow], at: Date = Date()) -> KorgisProcessSnapshot {
        let roots = rows.filter(isRoot)
        var selected = Set(roots.map { $0.pid })
        let children = Dictionary(grouping: rows, by: { $0.parent })
        var pending = Array(selected)
        while let pid = pending.popLast() {
            for child in children[pid] ?? [] where selected.insert(child.pid).inserted { pending.append(child.pid) }
        }
        let members = rows.filter { selected.contains($0.pid) }
        // Nested recognized roots are counted only once as instances.
        let rootCount = roots.filter { !selected.contains($0.parent) }.count
        return KorgisProcessSnapshot(time: at, roots: rootCount, count: members.count,
            cpu: members.isEmpty ? nil : members.reduce(0) { $0 + $1.cpu },
            rssBytes: members.isEmpty ? nil : members.reduce(0) { $0 + $1.rssKiB * 1024 }, available: true)
    }
    static func sample() -> KorgisProcessSnapshot {
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-ww", "-axo", "pid=,ppid=,%cpu=,rss=,command="]
        var environment = ProcessInfo.processInfo.environment; environment["LC_ALL"] = "C"; task.environment = environment
        let pipe = Pipe(); task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            if task.terminationStatus == 0, let output = String(data: data, encoding: .utf8) {
                let rows = parse(output)
                if !rows.isEmpty { return summarize(rows) }
            }
        } catch {}
        return KorgisProcessSnapshot(time: Date(), roots: 0, count: 0, cpu: nil, rssBytes: nil, available: false)
    }
}
