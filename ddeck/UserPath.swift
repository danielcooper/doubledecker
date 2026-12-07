import Foundation

/// The PATH the user's own terminal has: what an interactive login shell
/// ends up with after .zprofile and .zshrc. Learned once when the daemon
/// starts; until then (or if it fails) callers keep their own PATH.
enum UserPath {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var learned: String?

    static var value: String? {
        lock.lock()
        defer { lock.unlock() }
        return learned
    }

    static func learn(shell: String) {
        let marker = "__DDECK_PATH__"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-i", "-c", "printf '\(marker)%s\(marker)' \"$PATH\""]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        do { try process.run() } catch { return }
        // Shell startup files can hang or prompt; don't wait forever.
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
            if process.isRunning { process.terminate() }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // Startup files may print their own output, so read between the markers.
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: marker),
              let end = text.range(of: marker, range: start.upperBound ..< text.endIndex) else { return }
        let path = String(text[start.upperBound ..< end.lowerBound])
        guard !path.isEmpty else { return }
        lock.lock()
        learned = path
        lock.unlock()
        daemonLog("using the PATH from \(shell)'s interactive login")
    }
}
