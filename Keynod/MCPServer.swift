import Foundation

// MARK: - What the server works with

/// One secret as `keynod mcp` describes it to an agent: names only. The type has no place for
/// a value of any kind (concealed or plain), so no tool can return one.
struct MCPSecret: Equatable {
    struct Field: Equatable {
        let label: String
        let concealed: Bool
        /// For a concealed file field: the file's name.
        let filename: String?
    }

    let id: String
    let title: String
    /// The secret's description (the lines after its title).
    let details: String
    let tags: [String]
    let fields: [Field]
}

/// The project mapping (`keynod.toml`) that applies to a folder.
struct MCPMapping: Equatable {
    struct Entry: Equatable {
        let name: String
        let ref: String
        let isFile: Bool
    }

    /// The mapping file's real path.
    let path: String
    let entries: [Entry]
    /// The user allowed exactly these contents with `keynod allow`.
    let allowed: Bool
    /// The main checkout whose allowance covers this file, when it is in a git worktree.
    var allowedThrough: String?
}

/// A `keynod run` the server starts for the agent.
struct MCPRunRequest: Equatable {
    /// The program and its arguments, as the agent gave them.
    let command: [String]
    /// The arguments after `keynod`: `run`, the `--env` and `--file` pairs, `--`, then `command`.
    let arguments: [String]
    /// The folder to run in, as the agent gave it (nil: the server's own folder).
    let directory: String?
    /// Seconds before the run is stopped, including the time the user takes to approve it.
    let timeout: TimeInterval
}

struct MCPRunResult: Equatable {
    var exitCode: Int32
    /// What `keynod run` printed: already masked by it, since its output is not a terminal.
    var stdout: String
    var stderr: String
    var timedOut = false
    var cancelled = false
}

struct MCPToolError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// What the server needs from Keynod. The real one (in `CLI.swift`) talks to the running app
/// over its socket and starts `keynod run`; tests use a stand-in.
protocol MCPBackend: AnyObject {
    func secrets() throws -> [MCPSecret]
    /// Has the user type a missing key into Keynod's own window; only how that ended comes back.
    func request(_ request: SecretRequest, cancel: MCPCancel) throws -> SecretRequest.Outcome
    /// The mapping that applies to `directory` (nil: the server's own folder), or nil when there is none.
    func mapping(in directory: String?) throws -> MCPMapping?
    func run(_ request: MCPRunRequest, cancel: MCPCancel) throws -> MCPRunResult
}

/// Lets a `notifications/cancelled` (or the client going away) stop a running tool call.
final class MCPCancel {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [() -> Void] = []

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        guard !cancelled else { lock.unlock(); return }
        cancelled = true
        let run = handlers
        handlers = []
        lock.unlock()
        run.forEach { $0() }
    }

    /// Runs `handler` when the call is cancelled, or at once if it already was.
    func onCancel(_ handler: @escaping () -> Void) {
        lock.lock()
        if cancelled {
            lock.unlock()
            handler()
            return
        }
        handlers.append(handler)
        lock.unlock()
    }
}

/// Keeps the start and the end of a command's output, which can be long, and counts what it left out.
final class MCPOutputCapture {
    let headLimit: Int
    let tailLimit: Int
    private let lock = NSLock()
    private var head = Data()
    private var tail = Data()
    private var total = 0

    init(headLimit: Int = 32 * 1024, tailLimit: Int = 32 * 1024) {
        self.headLimit = headLimit
        self.tailLimit = tailLimit
    }

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        total += chunk.count
        var rest = chunk
        if head.count < headLimit {
            let take = min(headLimit - head.count, rest.count)
            head.append(rest.prefix(take))
            rest = rest.dropFirst(take)
        }
        guard !rest.isEmpty else { return }
        tail.append(rest)
        if tail.count > tailLimit { tail = Data(tail.suffix(tailLimit)) }
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        let left = total - head.count - tail.count
        var out = String(decoding: head, as: UTF8.self)
        if left > 0 { out += "\n[\(left) bytes of output left out]\n" }
        return out + String(decoding: tail, as: UTF8.self)
    }
}

// MARK: - The server

/// `keynod mcp`: a Model Context Protocol server over stdin and stdout (JSON-RPC 2.0, one message
/// per line) that lets an agent use the user's secrets without ever seeing them.
///
/// - `list_secrets`: titles, ids, tags, descriptions and field names. No value, plain or
///   concealed; secrets that Key Catcher recognises in a description are replaced.
/// - `request_secret`: names a key that is missing. The user types it into Keynod's own window or
///   declines, and the answer is only "stored", "declined" or "timed out".
/// - `run_with_secrets`: starts `keynod run` with the agent's `--env`/`--file` references and
///   command, so the app's checks, approval (Touch ID or iPhone, every time inside Claude Code)
///   and output masking all apply unchanged. It never runs `keynod` itself.
/// - `mapping_status`: which `keynod.toml` applies and whether the user allowed it.
///
/// There is no tool to read a value, change, delete or import a secret, or allow a mapping, and none
/// adds a secret without the user typing it in Keynod's own window.
final class MCPServer {
    /// Newest first; an `initialize` asking for another version gets the newest.
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let defaultTimeout: TimeInterval = 300
    static let maxTimeout: TimeInterval = 3600
    /// What `run_with_secrets` refuses to run: the Keynod command itself.
    static let keynodNames: Set<String> = ["keynod", "keynod-dev"]

    static let instructions = """
        Keynod keeps the user's API keys and other secrets in their Mac's keychain. These tools never \
        return a secret's value. list_secrets gives the names of secrets and their fields; \
        run_with_secrets runs a command with values in its environment once the user approves it on \
        their Mac or iPhone, and replaces those values with <concealed> in the output. Never ask the \
        user to paste a secret into the chat. If one is missing, request_secret opens a Keynod window \
        on their Mac where they type it, or decline. A whole .env file is theirs to add in their own \
        terminal with keynod import.
        """

    static let noKeynod = "refused: this server doesn't run keynod itself. It has no way to read, change, delete or "
        + "import a secret or to allow a mapping; the user does those in their own terminal. "
        + "For a key that is missing, use request_secret."

    private let backend: MCPBackend
    private let version: String

    init(backend: MCPBackend, version: String) {
        self.backend = backend
        self.version = version
    }

    /// The answer to one JSON-RPC message, or nil when it gets none (a notification or a response).
    func respond(to message: Any, cancel: MCPCancel = MCPCancel()) -> [String: Any]? {
        guard let request = message as? [String: Any] else {
            return Self.error(id: NSNull(), code: -32600, "expected one JSON-RPC message (batches are not supported)")
        }
        let id = request["id"]
        guard let method = request["method"] as? String else {
            // A response to a request of ours (there are none), or nonsense.
            return id == nil || request["result"] != nil || request["error"] != nil
                ? nil : Self.error(id: id!, code: -32600, "missing method")
        }
        guard let id else { return nil }
        let params = request["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize": return Self.result(id: id, initialize(params))
        case "ping": return Self.result(id: id, [String: Any]())
        case "tools/list": return Self.result(id: id, ["tools": Self.tools])
        case "tools/call": return callTool(id: id, params: params, cancel: cancel)
        default: return Self.error(id: id, code: -32601, "method not found: \(method)")
        }
    }

    private func initialize(_ params: [String: Any]) -> [String: Any] {
        let asked = params["protocolVersion"] as? String ?? ""
        return [
            "protocolVersion": Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0],
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": DevMode.commandName,
                           "title": DevMode.isOn ? "Keynod development build" : "Keynod", "version": version],
            "instructions": Self.instructions,
        ]
    }

    // MARK: Tools

    struct ToolOutput {
        let text: String
        let isError: Bool
    }

    private func callTool(id: Any, params: [String: Any], cancel: MCPCancel) -> [String: Any] {
        guard let name = params["name"] as? String else { return Self.error(id: id, code: -32602, "missing tool name") }
        guard let arguments = (params["arguments"] ?? [String: Any]()) as? [String: Any] else {
            return Self.error(id: id, code: -32602, "the tool's arguments must be an object")
        }
        let output: ToolOutput
        do {
            switch name {
            case "list_secrets": output = try listSecrets(arguments)
            case "request_secret": output = try request(arguments, cancel: cancel)
            case "run_with_secrets": output = try run(arguments, cancel: cancel)
            case "mapping_status": output = try mappingStatus(arguments)
            default: return Self.error(id: id, code: -32602, "unknown tool \"\(name)\"")
            }
        } catch {
            output = ToolOutput(text: "\(error)", isError: true)
        }
        let result: [String: Any] = [
            "content": [["type": "text", "text": output.text]],
            "isError": output.isError,
        ]
        return Self.result(id: id, result)
    }

    private func listSecrets(_ arguments: [String: Any]) throws -> ToolOutput {
        guard let query = (arguments["query"] ?? "") as? String else { throw MCPToolError("query must be a string") }
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let secrets = try backend.secrets().map(Self.redacted).filter { Self.matches($0, words: words) }
        if secrets.isEmpty {
            return ToolOutput(text: words.isEmpty ? "Keynod has no secrets yet." : "No secret matches.", isError: false)
        }
        let list: [[String: Any]] = secrets.map { secret in
            var item: [String: Any] = [
                "id": secret.id,
                "title": secret.title,
                "fields": secret.fields.map { field -> [String: Any] in
                    var entry: [String: Any] = [
                        "label": field.label,
                        "concealed": field.concealed,
                        "reference": "\(secret.title)/\(field.label)",
                    ]
                    if let filename = field.filename { entry["file"] = filename }
                    return entry
                },
            ]
            if !secret.details.isEmpty { item["description"] = secret.details }
            if !secret.tags.isEmpty { item["tags"] = secret.tags }
            return item
        }
        let note = "Values are never listed. Pass a field's reference to run_with_secrets, e.g. "
            + "env {\"NAME\": \"<secret>/<field>\"}; \"<id>/<field>\" works too."
        let answer: [String: Any] = ["secrets": list, "note": note]
        return ToolOutput(text: Self.json(answer), isError: false)
    }

    private func request(_ arguments: [String: Any], cancel: MCPCancel) throws -> ToolOutput {
        var given: [String: String] = [:]
        for (name, value) in arguments {
            guard ["title", "field", "reason"].contains(name) else {
                throw MCPToolError("unexpected \"\(name)\": a request takes title, field and reason, never a value")
            }
            guard let text = value as? String else { throw MCPToolError("\(name) must be a string") }
            given[name] = text
        }
        let request = try SecretRequest(title: given["title"], field: given["field"], reason: given["reason"])
        return ToolOutput(text: request.answer(try backend.request(request, cancel: cancel)), isError: false)
    }

    /// A description can hold a key the user pasted by mistake: what Key Catcher recognises is replaced.
    static func redacted(_ secret: MCPSecret) -> MCPSecret {
        MCPSecret(id: secret.id, title: secret.title, details: KeyCatcher.redact(secret.details), tags: secret.tags,
                  fields: secret.fields)
    }

    /// Every word must appear (case- and diacritic-insensitive) in the title, description, tags or
    /// field labels; a `#tag` word must be one of the tags.
    static func matches(_ secret: MCPSecret, words: [String]) -> Bool {
        words.allSatisfy { word in
            if word.hasPrefix("#"), word.count > 1 { return secret.tags.contains(word.dropFirst().lowercased()) }
            let haystack = [secret.title, secret.details] + secret.tags + secret.fields.map(\.label)
            return haystack.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    private func run(_ arguments: [String: Any], cancel: MCPCancel) throws -> ToolOutput {
        let request = try Self.runRequest(arguments)
        let result = try backend.run(request, cancel: cancel)
        var lines = ["exit code: \(result.exitCode)"]
        if result.timedOut {
            lines.append("stopped: no result within \(Int(request.timeout)) seconds (waiting for the approval counts too)")
        }
        if result.cancelled { lines.append("stopped: the call was cancelled") }
        lines.append("stdout:")
        lines.append(result.stdout.isEmpty ? "(empty)" : KeyCatcher.redact(result.stdout))
        lines.append("stderr:")
        lines.append(result.stderr.isEmpty ? "(empty)" : KeyCatcher.redact(result.stderr))
        return ToolOutput(text: lines.joined(separator: "\n"),
                          isError: result.exitCode != 0 || result.timedOut || result.cancelled)
    }

    /// Checks the agent's arguments and builds the `keynod run` command line from them.
    static func runRequest(_ arguments: [String: Any]) throws -> MCPRunRequest {
        guard let command = arguments["command"] as? [String], let program = command.first, !program.isEmpty else {
            throw MCPToolError("command must be a non-empty array of strings: the program, then its arguments, "
                + "e.g. [\"npm\", \"test\"] (for shell syntax: [\"sh\", \"-c\", \"...\"])")
        }
        guard command.allSatisfy({ !$0.unicodeScalars.contains("\u{0}") }) else {
            throw MCPToolError("an argument of the command holds a NUL character")
        }
        if keynodNames.contains((program as NSString).lastPathComponent.lowercased()) {
            throw MCPToolError(noKeynod)
        }
        let env = try variables(arguments["env"], key: "env")
        let files = try variables(arguments["files"], key: "files")
        if let both = env.keys.sorted().first(where: { files[$0] != nil }) {
            throw MCPToolError("\(both) is in both env and files")
        }
        var directory: String?
        if let raw = arguments["cwd"] {
            guard let text = raw as? String, !text.isEmpty, !text.unicodeScalars.contains("\u{0}") else {
                throw MCPToolError("cwd must be a folder path")
            }
            directory = text
        }
        var timeout = defaultTimeout
        if let raw = arguments["timeout_seconds"] {
            guard let number = raw as? NSNumber, !Self.isBoolean(number), number.doubleValue.isFinite else {
                throw MCPToolError("timeout_seconds must be a number of seconds")
            }
            timeout = min(max(number.doubleValue, 1), maxTimeout)
        }
        var line = ["run"]
        for name in env.keys.sorted() { line += ["--env", "\(name)=\(env[name]!)"] }
        for name in files.keys.sorted() { line += ["--file", "\(name)=\(files[name]!)"] }
        line.append("--")
        line += command
        return MCPRunRequest(command: command, arguments: line, directory: directory, timeout: timeout)
    }

    /// JSON `true`/`false` arrive as NSNumber too; they are not a number of seconds.
    static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID()
    }

    /// `env` or `files`: variable names (as `keynod run` takes them) to `<secret>/<field>` references.
    private static func variables(_ raw: Any?, key: String) throws -> [String: String] {
        guard let raw else { return [:] }
        guard let map = raw as? [String: String] else {
            throw MCPToolError("\(key) must be an object of NAME: \"<secret>/<field>\"")
        }
        for (name, ref) in map {
            guard ProjectMap.isValidName(name) else {
                throw MCPToolError("\(key): \"\(name)\" is not a variable name (letters, digits and _, not starting with a digit)")
            }
            let trimmed = ref.trimmingCharacters(in: .whitespaces)
            guard trimmed == ref, !trimmed.isEmpty, trimmed.contains("/"), !trimmed.hasPrefix("/"), !trimmed.hasSuffix("/"),
                  trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !ApprovalText.isHidden($0) }) else {
                throw MCPToolError("\(key): \(name) needs a reference like \"<secret>/<field>\" (see list_secrets)")
            }
        }
        return map
    }

    private func mappingStatus(_ arguments: [String: Any]) throws -> ToolOutput {
        var directory: String?
        if let raw = arguments["directory"] {
            guard let text = raw as? String, !text.isEmpty, !text.unicodeScalars.contains("\u{0}") else {
                throw MCPToolError("directory must be a folder path")
            }
            directory = text
        }
        guard let mapping = try backend.mapping(in: directory) else {
            return ToolOutput(text: "No keynod.toml in \(directory ?? "this folder") or the folders above it. "
                + "run_with_secrets then needs env or files.", isError: false)
        }
        var lines = ["keynod.toml: \(mapping.path)", "allowed: \(mapping.allowed ? "yes" + (mapping.allowedThrough.map { ", through \($0) (a git worktree of it)" } ?? "") : "no")", "maps:"]
        for entry in mapping.entries {
            lines.append("  \(entry.name) <- \(entry.ref)" + (entry.isFile ? " (as a file)" : ""))
        }
        if mapping.allowed {
            lines.append("run_with_secrets without env or files uses it here; every run still asks the user to approve.")
        } else {
            lines.append("It isn't allowed, or it changed since it was allowed, so run_with_secrets without env or "
                + "files is refused here. Ask the user to read it and run `keynod allow` in their own terminal: "
                + "Keynod refuses that from Claude Code, so an agent can't allow its own changes.")
        }
        return ToolOutput(text: lines.joined(separator: "\n"), isError: false)
    }

    // MARK: Tool definitions

    static let tools: [[String: Any]] = [
        tool("list_secrets", title: "List Keynod secrets",
             description: "List the secrets in the user's Keynod vault: titles, ids, tags, descriptions and field names, "
                 + "with a ready \"<secret>/<field>\" reference for each field. Never returns a value. "
                 + "Use the references with run_with_secrets.",
             properties: [
                 "query": [
                     "type": "string",
                     "description": "Optional words; only secrets whose title, description, tags or field names "
                         + "contain every word (#tag matches a tag).",
                 ],
             ],
             annotations: ["readOnlyHint": true, "openWorldHint": false]),
        tool("request_secret", title: "Ask the user for a missing key",
             description: "Ask the user for an API key or token this task needs and list_secrets doesn't have. A Keynod "
                 + "window opens on their Mac with the title, the field and your reason; they type or paste the key "
                 + "there, or decline. Before you call it, tell them the window is coming and where to get the key. "
                 + "The answer is only stored \"<title>/<field>\" (then use that reference with run_with_secrets), "
                 + "declined or timed out (after \(Int(SecretRequest.timeout / 60)) minutes); you never get the value. "
                 + "If they decline, don't ask again: ask in the chat how they want to go on, never for the key itself.",
             properties: [
                 "title": [
                     "type": "string",
                     "description": "Title of the new secret: the service, e.g. \"Resend\". One that exists already is refused.",
                 ],
                 "field": [
                     "type": "string",
                     "description": "Name of the field for the key (default \"\(SecretRequest.defaultField)\").",
                 ],
                 "reason": [
                     "type": "string",
                     "description": "Why you need it, in at most \(SecretRequest.reasonLimit) characters, e.g. "
                         + "\"send the welcome email\". The user sees it as your words.",
                 ],
             ],
             required: ["title"],
             annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false]),
        tool("run_with_secrets", title: "Run a command with Keynod secrets",
             description: "Run a command with secrets from Keynod in its environment, without the values reaching you. "
                 + "Each run asks the user to approve it with Touch ID on their Mac or Face ID on their iPhone, showing "
                 + "the exact command; tell them it is coming. Values in the output come back as <concealed>. "
                 + "With neither env nor files, the variables come from the project's keynod.toml, which the user "
                 + "must have allowed (see mapping_status). Prefer this over running keynod through a shell.",
             properties: [
                 "command": [
                     "type": "array",
                     "items": ["type": "string"],
                     "minItems": 1,
                     "description": "The program and its arguments, run directly without a shell, e.g. "
                         + "[\"npm\", \"test\"]. For shell syntax use [\"sh\", \"-c\", \"...\"].",
                 ],
                 "env": [
                     "type": "object",
                     "additionalProperties": ["type": "string"],
                     "description": "Environment variables to fill from Keynod: NAME -> \"<secret>/<field>\".",
                 ],
                 "files": [
                     "type": "object",
                     "additionalProperties": ["type": "string"],
                     "description": "Like env, but each value goes into a private temporary file and the "
                         + "variable holds its path (for keys a tool reads from a file).",
                 ],
                 "cwd": [
                     "type": "string",
                     "description": "Folder to run in: absolute, or relative to the folder the server started in.",
                 ],
                 "timeout_seconds": [
                     "type": "number",
                     "minimum": 1,
                     "maximum": Int(maxTimeout),
                     "description": "Stop the command after this many seconds (default \(Int(defaultTimeout))); "
                         + "the time the user takes to approve counts too.",
                 ],
             ],
             required: ["command"],
             annotations: ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false, "openWorldHint": true]),
        tool("mapping_status", title: "Keynod project mapping",
             description: "Show which keynod.toml applies to a folder, what it maps (variable names and secret "
                 + "references, no values) and whether the user has allowed it. You can't allow one: if it isn't "
                 + "allowed, ask the user to read it and run `keynod allow` in their own terminal.",
             properties: [
                 "directory": [
                     "type": "string",
                     "description": "Folder to check (default: the folder the server started in).",
                 ],
             ],
             annotations: ["readOnlyHint": true, "openWorldHint": false]),
    ]

    private static func tool(_ name: String, title: String, description: String, properties: [String: [String: Any]],
                             required: [String] = [], annotations: [String: Bool]) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { schema["required"] = required }
        return ["name": name, "title": title, "description": description, "inputSchema": schema,
                "annotations": annotations]
    }

    // MARK: JSON-RPC

    static func result(id: Any, _ result: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func error(id: Any, code: Int, _ message: String) -> [String: Any] {
        let body: [String: Any] = ["code": code, "message": message]
        return ["jsonrpc": "2.0", "id": id, "error": body]
    }

    static func json(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object,
                                                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Session

/// Reads messages one line at a time and answers them. Tool calls run on their own threads, so a
/// long `run_with_secrets` doesn't hold up `ping` or a `notifications/cancelled` that stops it.
final class MCPSession {
    private let server: MCPServer
    private let write: (Data) -> Void
    private let lock = NSLock()
    private var running: [String: MCPCancel] = [:]
    private let calls = DispatchGroup()

    /// `write` gets one serialized message at a time, without the line break.
    init(server: MCPServer, write: @escaping (Data) -> Void) {
        self.server = server
        self.write = write
    }

    func receive(_ line: Data) {
        var line = line
        while let last = line.last, last == 0x0D || last == 0x20 { line.removeLast() }
        guard !line.isEmpty else { return }
        guard let message = try? JSONSerialization.jsonObject(with: line) else {
            send(MCPServer.error(id: NSNull(), code: -32700, "parse error"))
            return
        }
        if let request = message as? [String: Any], let method = request["method"] as? String {
            if method == "notifications/cancelled" {
                let params = request["params"] as? [String: Any]
                if let key = Self.key(params?["requestId"]) {
                    lock.lock()
                    let cancel = running[key]
                    lock.unlock()
                    cancel?.cancel()
                }
                return
            }
            // A tool call must be answerable and cancellable: its id is a string or a number.
            if method == "tools/call", request["id"] != nil, Self.key(request["id"]) == nil {
                send(MCPServer.error(id: NSNull(), code: -32600, "invalid request: id must be a string or a number"))
                return
            }
            if method == "tools/call", let id = request["id"], let key = Self.key(id) {
                let cancel = MCPCancel()
                lock.lock()
                running[key] = cancel
                lock.unlock()
                calls.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let response = self.server.respond(to: request, cancel: cancel)
                    self.lock.lock()
                    if self.running[key] === cancel { self.running[key] = nil }
                    self.lock.unlock()
                    // A cancelled request gets no answer (the client has stopped waiting for it).
                    if let response, !cancel.isCancelled { self.send(response) }
                    self.calls.leave()
                }
                return
            }
        }
        if let response = server.respond(to: message) { send(response) }
    }

    /// The client went away: stops every running call and waits for them to end. The default is
    /// longer than a run's 5-second SIGTERM grace, so a command that ignores SIGTERM has had its
    /// SIGKILL before the server exits.
    func finish(waiting seconds: TimeInterval = 8) {
        lock.lock()
        let all = Array(running.values)
        lock.unlock()
        all.forEach { $0.cancel() }
        _ = calls.wait(timeout: .now() + seconds)
    }

    private func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return }
        write(data)
    }

    /// A request id as a dictionary key: numbers and strings stay apart.
    static func key(_ id: Any?) -> String? {
        if let text = id as? String { return "s:" + text }
        if let number = id as? NSNumber { return "n:" + number.stringValue }
        return nil
    }
}
