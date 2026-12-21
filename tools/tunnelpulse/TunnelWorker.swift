import Foundation
import Darwin

// The guard's stdin is a pipe held only by the UI. EOF (including UI crash)
// requests shutdown. The official process never inherits the guard's stdin.
enum TunnelWorker {
    static func run(_ args: [String]) -> Int32 {
        guard args.count == 3 else { return 64 }
        let config = TunnelConfig(binary: args[0], profile: args[1])
        guard config.valid else { return 64 }
        // The per-user temporary directory is private on macOS. A guard
        // surviving a UI crash holds the lock until its own child is stopped.
        let lockPath = FileManager.default.temporaryDirectory.appendingPathComponent("it.pausio.tunnel.worker.lock").path
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return 73 }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return 75 }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: config.binary)
        child.arguments = config.arguments(healthPath: args[2])
        child.standardInput = FileHandle.nullDevice
        // Raw client logs can contain private information. The official UI
        // provides live diagnostics; no raw output is retained by this utility.
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { return 69 }

        // SIGTERM is delivered to the owned Process only. Escalation checks the
        // same still-running child; there is no pid-file or name-based kill.
        DispatchQueue.global(qos: .utility).async {
            _ = FileHandle.standardInput.readDataToEndOfFile()
            if child.isRunning { child.terminate() }
            for _ in 0..<50 {
                if !child.isRunning { return }
                Thread.sleep(forTimeInterval: 0.1)
            }
            if child.isRunning { Darwin.kill(child.processIdentifier, SIGKILL) }
        }
        child.waitUntilExit()
        return child.terminationStatus
    }
}

@main
private enum TunnelPulseGuardMain {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.first == "--worker" else { exit(64) }
        exit(TunnelWorker.run(Array(args.dropFirst())))
    }
}
