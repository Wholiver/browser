import Darwin
import Foundation

enum UDSClientError: Error, LocalizedError {
    case socketUnavailable(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .socketUnavailable(let msg): return msg
        case .invalidResponse: return "Invalid response from Lino."
        }
    }
}

final class PersistentUDSConnection {
    private var fd: Int32 = -1
    private var readBuffer = Data()
    private var chunk = [UInt8](repeating: 0, count: 65_536)

    deinit {
        disconnect()
    }

    func disconnect() {
        if fd >= 0 {
            close(fd)
            fd = -1
        }
        readBuffer.removeAll(keepingCapacity: true)
    }

    func send(payload: [String: Any], expectResponse: Bool = true, autoLaunch: Bool = true) throws -> [String: Any]? {
        var encoded = try JSONSerialization.data(withJSONObject: payload)
        encoded.append(0x0A)

        for attempt in 0..<2 {
            do {
                try ensureConnected(autoLaunch: autoLaunch)
                guard UDSClient.writeAll(fd: fd, data: encoded) else {
                    throw UDSClientError.socketUnavailable("Failed to write request to Lino socket.")
                }
                if !expectResponse {
                    return nil
                }
                return try readNextFrame()
            } catch {
                disconnect()
                if attempt == 1 {
                    throw error
                }
            }
        }
        throw UDSClientError.invalidResponse
    }

    private func ensureConnected(autoLaunch: Bool) throws {
        if fd >= 0 {
            return
        }
        fd = try UDSClient.connectOrLaunch(autoLaunch: autoLaunch)
    }

    private func readNextFrame() throws -> [String: Any] {
        while true {
            if let nl = readBuffer.firstIndex(of: 0x0A) {
                let frame = readBuffer.subdata(in: readBuffer.startIndex..<nl)
                readBuffer.removeSubrange(readBuffer.startIndex...nl)
                guard let obj = try JSONSerialization.jsonObject(with: frame) as? [String: Any] else {
                    throw UDSClientError.invalidResponse
                }
                return obj
            }
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                readBuffer.append(chunk, count: n)
            } else if n == 0 {
                throw UDSClientError.socketUnavailable("Connection closed by Lino.")
            } else if errno == EINTR {
                continue
            } else {
                throw UDSClientError.socketUnavailable("Failed to read response from Lino.")
            }
        }
    }
}

final class UDSClient {
    static var socketPath: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let candidates = ["Lino", "Llino", "Vellum"].map {
            base.appendingPathComponent($0, isDirectory: true).appendingPathComponent("agent.sock")
        }
        // Prefer the current brand folder; fall back to older Llino/Vellum paths if not migrated yet.
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url.path
        }
        return candidates[0].path
    }

    static func defaultSessionID() -> String {
        if let env = ProcessInfo.processInfo.environment["LINO_SESSION"], !env.isEmpty {
            return env
        }
        let cwd = FileManager.default.currentDirectoryPath
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in cwd.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(format: "s_%08llx", hash & 0xFFFF_FFFF)
    }

    static func send(payload: [String: Any], autoLaunch: Bool = true) throws -> [String: Any] {
        let fd = try connectOrLaunch(autoLaunch: autoLaunch)
        defer { close(fd) }

        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(0x0A)
        guard writeAll(fd: fd, data: data) else {
            throw UDSClientError.socketUnavailable("Failed to write request to Lino socket.")
        }

        var responseData = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                responseData.append(buffer, count: n)
                if let nl = responseData.firstIndex(of: 0x0A) {
                    let frame = responseData.subdata(in: responseData.startIndex..<nl)
                    guard let obj = try JSONSerialization.jsonObject(with: frame) as? [String: Any] else {
                        throw UDSClientError.invalidResponse
                    }
                    return obj
                }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        throw UDSClientError.invalidResponse
    }

    static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n > 0 {
                    offset += n
                } else if errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    static func connectOrLaunch(autoLaunch: Bool) throws -> Int32 {
        if let fd = tryConnectOnce() {
            return fd
        }
        guard autoLaunch else {
            throw UDSClientError.socketUnavailable("Lino is not running or Agent Control is disabled.")
        }

        launchLinoSilently()
        let deadline = Date().addingTimeInterval(5.0)
        var polls = 0
        while Date() < deadline {
            usleep(polls < 25 ? 20_000 : 50_000)
            polls += 1
            if let fd = tryConnectOnce() {
                return fd
            }
        }
        throw UDSClientError.socketUnavailable(
            "Timed out waiting for Lino Agent socket. Ensure Lino is installed and Agent Control is enabled in Settings → Agent."
        )
    }

    private static func tryConnectOnce() -> Int32? {
        let path = socketPath
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < maxLen else {
            close(fd)
            return nil
        }
        _ = withUnsafeMutablePointer(to: &addr.sun_path.0) { ptr in
            path.withCString { cstr in
                strncpy(ptr, cstr, maxLen - 1)
            }
        }

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if res == 0 {
            return fd
        }
        close(fd)
        return nil
    }

    private static func launchLinoSilently() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")

        // If running from Lino.app/Contents/Helpers/lino-agent, open that exact app bundle
        let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let candidateApp = execURL
            .deletingLastPathComponent() // Helpers
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent() // Lino.app
        if candidateApp.pathExtension == "app", FileManager.default.fileExists(atPath: candidateApp.path) {
            process.arguments = ["-g", "-a", candidateApp.path]
        } else {
            process.arguments = ["-g", "-b", "com.vellumbrowser.app"]
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
