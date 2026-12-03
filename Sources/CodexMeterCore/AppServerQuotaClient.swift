import CoreFoundation
import Darwin
import Foundation

public enum QuotaQueryError: Error, LocalizedError, Sendable {
    case executableUnavailable
    case timedOut
    case invalidResponse
    case serviceUnavailable
    case transientConnection
    case signInRequired
    case accessDenied
    case rateLimited

    public var errorDescription: String? {
        switch self {
        case .executableUnavailable: return "未找到本机 Codex，请先安装或启动 Codex"
        case .timedOut: return "查询超时，请检查网络后重试"
        case .invalidResponse: return "额度响应无效，请更新 Codex 后重试"
        case .signInRequired: return "登录已失效，请重新登录 Codex"
        case .accessDenied: return "额度服务拒绝访问，请检查账户权限或网络"
        case .rateLimited: return "额度服务请求过于频繁，请稍后刷新"
        case .transientConnection: return "额度服务暂时连不上，请稍后重试或检查代理"
        case .serviceUnavailable: return "查询失败，请确认 Codex 已登录并检查网络"
        }
    }
    // Only return fixed messages to the UI. Server diagnostics can contain private details.
    fileprivate static func rpcError(_ object: Any) -> Self {
        guard let error = object as? [String: Any] else { return .serviceUnavailable }
        let message = (error["message"] as? String ?? "").lowercased()
        let data = error["data"] as? [String: Any]
        let status = data?["httpStatusCode"] as? Int ?? error["code"] as? Int
        func mentions(_ code: Int, _ reason: String) -> Bool {
            status == code || message.contains("status \(code)") || message.contains("\(code) \(reason)")
        }
        if mentions(401, "unauthorized") { return .signInRequired }
        if mentions(403, "forbidden") { return .accessDenied }
        if mentions(429, "too many requests") { return .rateLimited }
        if mentions(502, "bad gateway") || mentions(503, "service unavailable")
            || mentions(504, "gateway timeout") || message.contains("error sending request")
            || message.contains("connection reset") { return .transientConnection }
        return .serviceUnavailable
    }

}

public protocol AppServerQueryRunning: Sendable {
    func readRateLimits(executableURL: URL) throws -> Data
}

/// Only the documented initialization handshake and read-only quota method are sent.
public struct AppServerQueryRunner: AppServerQueryRunning {
    public let timeout: TimeInterval
    public init(timeout: TimeInterval = 30) { self.timeout = timeout }

    public func readRateLimits(executableURL: URL) throws -> Data {
        guard timeout.isFinite, timeout > 0 else { throw QuotaQueryError.timedOut }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executableURL
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.standardInput = input
        process.standardOutput = output
        // Never retain authentication diagnostics or unrelated server output.
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        do { try process.run() } catch { throw QuotaQueryError.executableUnavailable }
        try? output.fileHandleForWriting.close()
        try? input.fileHandleForReading.close()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            let stopDeadline = ProcessInfo.processInfo.systemUptime + 0.5
            while process.isRunning, ProcessInfo.processInfo.systemUptime < stopDeadline { usleep(10_000) }
            if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            try? output.fileHandleForReading.close()
        }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var buffer = Data()
        var totalBytes = 0

        func send(_ object: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
            data.append(0x0A)
            do { try input.fileHandleForWriting.write(contentsOf: data) }
            catch { throw QuotaQueryError.serviceUnavailable }
        }
        func response(id: Int, until responseDeadline: TimeInterval) throws -> [String: Any] {
            while true {
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[..<newline])
                    buffer.removeSubrange(...newline)
                    guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          let responseID = object["id"] as? Int, responseID == id else { continue }
                    if let error = object["error"] { throw QuotaQueryError.rpcError(error) }
                    guard let result = object["result"] as? [String: Any] else { throw QuotaQueryError.invalidResponse }
                    return result
                }
                let remaining = responseDeadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { throw QuotaQueryError.timedOut }
                var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&descriptor, 1, Int32(min(remaining * 1000, Double(Int32.max)).rounded(.up)))
                if ready < 0, errno == EINTR { continue }
                guard ready > 0 else { throw ready == 0 ? QuotaQueryError.timedOut : QuotaQueryError.serviceUnavailable }
                var bytes = [UInt8](repeating: 0, count: 8192)
                let count = Darwin.read(descriptor.fd, &bytes, bytes.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw QuotaQueryError.serviceUnavailable }
                totalBytes += count
                guard totalBytes <= 512 * 1024 else { throw QuotaQueryError.invalidResponse }
                buffer.append(contentsOf: bytes.prefix(count))
            }
        }
        try send(["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "codex_meter", "title": "Codex Meter", "version": "0.1.0"]
        ]])
        _ = try response(id: 1, until: min(deadline, ProcessInfo.processInfo.systemUptime + 8))
        try send(["method": "initialized", "params": [:]])
        func readQuota(id: Int) throws -> Data {
            try send(["id": id, "method": "account/rateLimits/read"])
            return try JSONSerialization.data(withJSONObject: response(id: id, until: deadline))
        }
        do {
            return try readQuota(id: 2)
        } catch QuotaQueryError.transientConnection where deadline - ProcessInfo.processInfo.systemUptime > timeout / 2 {
            // Retry a short-lived transport failure once within the original deadline.
            Thread.sleep(forTimeInterval: min(0.25, timeout / 8))
            return try readQuota(id: 3)
        }
    }
}

public struct AppServerQuotaParser: Sendable {
    public init() {}

    public func record(from data: Data, observedAt: Date) throws -> RateLimitRecord {
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QuotaQueryError.invalidResponse
        }
        let grouped = result["rateLimitsByLimitId"] as? [String: Any]
        let aggregate = grouped?["codex"] as? [String: Any]
        guard let quota = aggregate ?? result["rateLimits"] as? [String: Any],
              (quota["limitId"] as? String == "codex" || (quota["limitId"] == nil && aggregate != nil)) else {
            throw QuotaQueryError.invalidResponse
        }
        func window(_ value: Any?) throws -> RateLimitWindow? {
            guard let value, !(value is NSNull) else { return nil }
            guard let object = value as? [String: Any],
                  let used = number(object["usedPercent"]),
                  let reset = number(object["resetsAt"]),
                  let minutes = number(object["windowDurationMins"]),
                  minutes == 300 || minutes == 10_080 else { throw QuotaQueryError.invalidResponse }
            return RateLimitWindow(usedPercent: used, resetsAt: reset, windowMinutes: Int(minutes))
        }
        let record = try RateLimitRecord(limitID: "codex", timestamp: observedAt, fileModifiedAt: observedAt,
                                        primary: window(quota["primary"]), secondary: window(quota["secondary"]),
                                        planType: quota["planType"] as? String)
        guard RateLimitRecordValidator().isValid(record, now: observedAt) else { throw QuotaQueryError.invalidResponse }
        return record
    }

    private func number(_ value: Any?) -> Double? {
        let result: Double?
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            result = number.doubleValue
        } else if let string = value as? String { result = Double(string) }
        else { result = nil }
        return result.flatMap { $0.isFinite ? $0 : nil }
    }
}

public struct CodexExecutableLocator: Sendable {
    public init() {}

    public func locate(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let appPaths = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            homeDirectory.appendingPathComponent("Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path,
            homeDirectory.appendingPathComponent("Applications/Codex.app/Contents/Resources/codex").path
        ]
        for path in appPaths where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        // GUI apps do not inherit interactive shell/nvm PATH settings. Prefer native
        // npm binaries to a JavaScript launcher that would require locating Node.
        #if arch(arm64)
        let triple = "aarch64-apple-darwin"
        let package = "codex-darwin-arm64"
        #else
        let triple = "x86_64-apple-darwin"
        let package = "codex-darwin-x64"
        #endif
        let nvm = homeDirectory.appendingPathComponent(".nvm/versions/node")
        let versions = (try? FileManager.default.contentsOfDirectory(at: nvm, includingPropertiesForKeys: nil)) ?? []
        let roots = ["/opt/homebrew/lib/node_modules", "/usr/local/lib/node_modules"]
            + versions.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
                .map { $0.appendingPathComponent("lib/node_modules").path }
        for root in roots {
            for suffix in ["@openai/codex/node_modules/@openai/\(package)/vendor/\(triple)/bin/codex",
                           "@openai/codex/vendor/\(triple)/bin/codex", "@openai/codex/vendor/\(triple)/codex/codex"] {
                let path = URL(fileURLWithPath: root).appendingPathComponent(suffix)
                if FileManager.default.isExecutableFile(atPath: path.path) { return path }
            }
        }
        return nil
    }
}

public struct AppServerQuotaClient: Sendable {
    private let runner: any AppServerQueryRunning
    private let locateExecutable: @Sendable () -> URL?

    public init(runner: any AppServerQueryRunning = AppServerQueryRunner(),
                locateExecutable: @escaping @Sendable () -> URL? = { CodexExecutableLocator().locate() }) {
        self.runner = runner
        self.locateExecutable = locateExecutable
    }

    public init(runner: any AppServerQueryRunning = AppServerQueryRunner(), executableURL: URL?) {
        self.init(runner: runner, locateExecutable: { executableURL })
    }

    public func refresh(at date: Date) -> QuotaRefreshResult {
        do {
            guard let executableURL = locateExecutable() else { throw QuotaQueryError.executableUnavailable }
            let data = try runner.readRateLimits(executableURL: executableURL)
            let record = try AppServerQuotaParser().record(from: data, observedAt: date)
            return QuotaRefreshResult(
                snapshot: QuotaSnapshot(record: record, sourceName: "Codex 实时查询", lastRefreshAttemptAt: date),
                fingerprint: QuotaFingerprint(record: record, source: .appServer)
            )
        } catch {
            let message = (error as? QuotaQueryError)?.errorDescription ?? QuotaQueryError.invalidResponse.errorDescription!
            return QuotaRefreshResult(snapshot: nil, failureDescription: message)
        }
    }
}
