import Foundation

// Runs the providers' own command-line tools. The app doesn't read their tokens or cookies; the one exception is
// the Nexus key, and only if the user turns on its reset times.

enum CLIError: Error { case launch(String), timedOut, closed }

enum CLI {
    /// Apps opened from Finder don't inherit the shell's PATH. Look where these tools install themselves,
    /// then wherever the user's shell would, which covers npm installs and the Node they need.
    static let searchPaths: [String] = {
        let home = NSHomeDirectory()
        // For development: a folder to look in first.
        let extra = ProcessInfo.processInfo.environment["SIGHTGLASS_TOOLS"].map { [$0] } ?? []
        return extra + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local",
                "\(home)/.grok/bin", "\(home)/.kimi-code/bin", "\(home)/.bun/bin", "\(home)/.npm-global/bin", "\(home)/.volta/bin"]
            + shellPaths()
    }()

    private static func shellPaths() -> [String] {
        let process = Process()
        // The account's login shell. $SHELL can differ, and then the wrong startup files get read.
        let shell = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? "/bin/zsh"
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", "/usr/bin/env"] // `env` prints PATH the same way whatever the shell
        process.standardError = FileHandle.nullDevice
        let output = (try? run(process, timeout: 5)) ?? ""
        let line = output.split(separator: "\n").last { $0.hasPrefix("PATH=") }
        return line.map { $0.dropFirst(5).split(separator: ":").map(String.init) } ?? []
    }

    static func find(_ name: String, in directories: [String] = searchPaths) -> String? {
        directories.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// An empty folder to run in, so no project's settings or instructions get loaded.
    static let workFolder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("\(appName)/work", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    static func makeProcess(_ path: String, _ arguments: [String]) -> Process {
        var env = ProcessInfo.processInfo.environment
        // An API key would make a CLI report on the key instead of the subscription.
        for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY", "XAI_API_KEY", "CLAUDECODE"] {
            env[key] = nil
        }
        // Antigravity: a usage check must never update the tool or open a sign-in page by itself.
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        env["BROWSER"] = "/usr/bin/false"
        env["PATH"] = (searchPaths + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = env
        process.currentDirectoryURL = workFolder
        process.standardError = FileHandle.nullDevice
        return process
    }

    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    /// Runs a command to completion and returns its standard output. Blocks; call off the main thread.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval, includingErrors: Bool = false) throws -> String {
        let process = makeProcess(path, arguments)
        return try run(process, timeout: timeout, includingErrors: includingErrors)
    }

    private static func run(_ process: Process, timeout: TimeInterval, includingErrors: Bool = false) throws -> String {
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        if includingErrors { process.standardError = pipe }
        let exited = DispatchSemaphore(value: 0), drained = DispatchSemaphore(value: 0)
        let output = LockedData()
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { throw CLIError.launch(error.localizedDescription) }
        DispatchQueue.global().async {
            while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty { output.append(chunk) }
            drained.signal()
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            stop(process)
            throw CLIError.timedOut
        }
        // A background helper can keep the pipe open after the command exits, so don't wait for it forever.
        _ = drained.wait(timeout: .now() + 1)
        return String(decoding: output.value, as: UTF8.self)
    }
}

final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) { lock.lock(); data.append(chunk); lock.unlock() }
    var value: Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// A child process that stays up for a few questions: JSON-RPC over its input and output for Codex and
/// Grok, or a local web server for Kimi.
final class ToolSession {
    private let process: Process
    private let input = Pipe(), output = Pipe()
    private var buffer = Data()
    private var nextID = 0
    private let watchdog: DispatchWorkItem

    init(_ path: String, _ arguments: [String], timeout: TimeInterval) throws {
        let process = CLI.makeProcess(path, arguments)
        process.standardInput = input
        process.standardOutput = output
        self.process = process
        // Killing the process ends its output, which unblocks `call`.
        watchdog = DispatchWorkItem { CLI.stop(process) }
        do { try process.run() } catch { throw CLIError.launch(error.localizedDescription) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
    }

    func close() {
        watchdog.cancel()
        try? input.fileHandleForWriting.close()
        CLI.stop(process)
    }

    private func send(_ message: JSONObject) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func notify(_ method: String) throws { try send(["jsonrpc": "2.0", "method": method]) }

    /// Returns the whole reply, including any `error`.
    func call(_ method: String, _ params: JSONObject = [:]) throws -> JSONObject {
        let id = nextID
        nextID += 1
        try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        while let line = readLine() {
            guard let reply = parseJSONObject(line), reply["id"] as? Int == id, reply["method"] == nil else { continue }
            return reply
        }
        throw CLIError.closed
    }

    func readLine() -> String? {
        while true {
            if let end = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...end)
                return line
            }
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { return nil }
            buffer.append(chunk)
        }
    }
}

enum Fetcher {
    /// Blocks while the CLI runs; call off the main thread.
    static func fetch(_ id: ProviderID) -> ProviderStatus {
        if id.usesKey {
            do { return try KeyStore.read(id).map(API.openRouter) ?? .signedOut }
            catch { return .failed("macOS didn't let \(appName) read your key from the Keychain.") }
        }
        guard let path = CLI.find(id.binary) else { return .notInstalled }
        do {
            switch id {
            case .claude: return try claude(path)
            case .codex: return try codex(path)
            case .grok: return try grok(path)
            case .kimi: return try kimi(path)
            case .antigravity:
                return AntigravityParser.status(output: try CLI.run(path, ["usage", "--json"], timeout: 45, includingErrors: true))
            case .nexus: return try nexus(path)
            case .openrouter: return .signedOut // handled above
            }
        } catch CLIError.timedOut, CLIError.closed {
            return .failed("\(id.name) didn't respond.")
        } catch CLIError.launch(let reason) {
            return .failed("Couldn't start \(id.name): \(reason)")
        } catch {
            return .failed("Couldn't read \(id.name): \(error.localizedDescription)")
        }
    }

    private static func claude(_ path: String) throws -> ProviderStatus {
        guard let auth = parseJSONObject(try CLI.run(path, ["auth", "status"], timeout: 15)) else {
            return .failed("Claude's sign-in status was unreadable.")
        }
        if let settled = ClaudeParser.status(auth: auth, usage: nil) { return settled }
        // /usage is answered by the CLI itself: no model call, no tokens. The flags keep it from
        // starting MCP servers, running hooks or saving a session.
        let output = try CLI.run(path, ["-p", "/usage", "--output-format", "json", "--no-session-persistence",
                                        "--strict-mcp-config", "--setting-sources", "",
                                        "--settings", #"{"disableAllHooks":true}"#], timeout: 30)
        guard let reply = parseJSONObject(output), let text = reply["result"] as? String else {
            return .failed("Claude's usage was unreadable.")
        }
        return ClaudeParser.status(auth: auth, usage: text) ?? .failed("Claude's usage was unreadable.")
    }

    private static func codex(_ path: String) throws -> ProviderStatus {
        let session = try ToolSession(path, ["app-server"], timeout: 25)
        defer { session.close() }
        _ = try session.call("initialize", ["clientInfo": ["name": "sightglass", "version": "1.0"]])
        try session.notify("initialized")
        let account = try session.call("account/read")
        guard let result = account["result"] as? JSONObject else { return .failed("Codex's account was unreadable.") }
        if let settled = CodexParser.status(account: result, limits: nil) { return settled }
        let limits = try session.call("account/rateLimits/read")
        if let error = limits["error"] as? JSONObject {
            return .failed("Codex: \(error["message"] as? String ?? "unknown error")")
        }
        return CodexParser.status(account: result, limits: limits["result"] as? JSONObject ?? [:])
            ?? .failed("Codex's limits were unreadable.")
    }

    private static func grok(_ path: String) throws -> ProviderStatus {
        let session = try ToolSession(path, ["agent", "stdio"], timeout: 25)
        defer { session.close() }
        let hello = try session.call("initialize", ["protocolVersion": 1, "clientCapabilities": JSONObject()])
        // Signing in again with the saved login makes the tool look up the plan. It otherwise repeats
        // the last one it saw, so a new subscription can stay "Free" for about an hour.
        let methods = (hello["result"] as? JSONObject)?["authMethods"] as? [JSONObject] ?? []
        if methods.contains(where: { $0["id"] as? String == "cached_token" }) {
            _ = try session.call("authenticate", ["methodId": "cached_token"])
        }
        return GrokParser.status(response: try session.call("_x.ai/billing"))
    }

    /// `kimi web --json` serves Kimi's own interface on this Mac only and prints a token that works until
    /// it stops. It runs for about a second. Kimi keeps the account's sign-in to itself.
    private static func kimi(_ path: String) throws -> ProviderStatus {
        let session = try ToolSession(path, ["web", "--json"], timeout: 25)
        defer { session.close() }
        guard let line = session.readLine(), let ready = parseJSONObject(line), let token = ready["token"] as? String,
              let origin = (ready["origin"] as? String).flatMap({ URL(string: $0) }), origin.host == "127.0.0.1" else {
            return .failed("Kimi didn't start. It may need an update.")
        }
        func get(_ name: String) -> JSONObject? {
            var request = URLRequest(url: origin.appendingPathComponent("api/v1/oauth/\(name)"), timeoutInterval: 12)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            return fetchJSON(request)?["data"] as? JSONObject
        }
        guard let usage = get("usage") else { return .failed("Kimi's usage was unreadable.") }
        let signedIn = usage["kind"] as? String != "error"
        return KimiParser.status(usage: usage, user: signedIn ? get("userinfo") : nil, cards: signedIn ? get("quota-reset-cards") : nil)
    }

    /// `nexus status` checks the plan, then saves the percentages, without keys or personal details, for
    /// Nexus's own status line. It doesn't print them, so they're read from there. One file per key: the newest is this one's.
    private static func nexus(_ path: String) throws -> ProviderStatus {
        guard let report = parseJSONObject(try CLI.run(path, ["status", "--json"], timeout: 30)) else {
            return .failed("Nexus's status was unreadable.")
        }
        let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".nexus/statusline-refresh")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let saved = files.filter { $0.lastPathComponent.wholeMatch(of: #/credit-standing-(cache|[0-9a-f]{16})\.json/#) != nil }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.compactMap(parseJSONObject)
        let newest = saved.max { ($0["fetchedAt"] as? Double ?? 0) < ($1["fetchedAt"] as? Double ?? 0) }
        let status = NexusParser.status(report: report, usage: newest)
        guard case .ready = status, UserDefaults.standard.bool(forKey: API.nexusResetsKey), let auth = report["auth"] as? JSONObject,
              let account = auth["accountId"] as? String, let email = auth["email"] as? String,
              let key = (try? CLI.run(path, ["key", "export", "--stored-only"], timeout: 15))?.trimmingCharacters(in: .whitespacesAndNewlines),
              key.hasPrefix("fw_") else { return status }
        return NexusParser.adding(resets: API.nexusUsage(key: key, account: account, email: email), to: status)
    }

    private static let localOnly: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:] // a system proxy must not see this
        return URLSession(configuration: configuration)
    }()

    private static func fetchJSON(_ request: URLRequest) -> JSONObject? {
        let done = DispatchSemaphore(value: 0), body = LockedData()
        localOnly.dataTask(with: request) { data, _, _ in
            if let data { body.append(data) }
            done.signal()
        }.resume()
        done.wait()
        return parseJSONObject(String(decoding: body.value, as: UTF8.self))
    }
}
