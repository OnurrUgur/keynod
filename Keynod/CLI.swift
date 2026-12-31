import Darwin
import Foundation

/// The `keynod` command. This is the same binary as the app, started through a
/// symlink named `keynod`; it only talks to the running app over the socket and
/// never touches the Vault or the Keychain itself.
enum CLI {
    static let usage = """
    keynod \u{2014} biometric secret vault & AI agent approval gate

    usage:
      keynod list [--json] [query...]            secrets and their fields (concealed values are never shown);
                                                 with a query, only secrets matching every word
                                                 (title, description, #tags, field labels, plain values)
      keynod secret add --title "T" [--details "text #tags"] [--field "Label=value"]...
                        [--concealed "Label"]... [--file "Label=path"]...
                                                 create a new secret (asks for approval; never modifies
                                                 an existing one, refuses a duplicate title or Key ID).
                                                 A --concealed value is typed without echo (or read from
                                                 stdin), so it stays out of argv and shell history
      keynod secret request --title "T" [--field "Label"] [--reason "why"]
                                                 for agents: ask the user for a key that isn't in the
                                                 Vault. They type it into a Keynod window on the Mac, or
                                                 decline; prints only that it was stored
      keynod secret delete <id or full title>... permanently delete secrets and their values
                                                 (asks for approval every time; exact id or full title only)
      keynod import <file> [--title "T"] [--map] [--plain NAME]... [--dry-run]
                                                 store the variables of a .env file as one new secret,
                                                 one concealed field per variable (asks for approval;
                                                 never prints a value; the file itself is left as it is).
                                                 --map writes a keynod.toml next to it that names them all;
                                                 --plain keeps a setting such as PORT readable
      <another tool> | keynod import - --title "T" [--map] [--plain NAME]... [--dry-run]
                                                 the same for NAME=value lines from standard input, such
                                                 as `op inject`'s or `doppler secrets download`'s;
                                                 --map writes the keynod.toml in the current folder
      keynod import --check <file> [--title "T"] which of the file's variables are in the Vault and in
                                                 keynod.toml, by name, and whether the file can go
      keynod scan [path]... [--json]             find keys that sit in files in plain text (this folder,
                                                 shell profiles and history, agent settings, Claude's
                                                 transcripts; or only the paths). Shows what and where,
                                                 never a value; reads only, needs no approval. Exits
                                                 with 1 when it finds a key, 0 when it doesn't, 2 on error
                                                 or when it found none but couldn't read everything
      keynod run [--env NAME=ref]... [--file NAME=ref]... -- cmd args...
                                                 run cmd with secrets in its environment / temp files
                                                 (output that isn't a terminal shows secret values, and
                                                 their base64, URL, hex and JSON forms, as <concealed>);
                                                 with no --env or --file, the variables come from the
                                                 nearest keynod.toml, once it is allowed (keynod allow)
      keynod allow [path]                        trust a keynod.toml (this folder's or its parents'
                                                 nearest, or path) with exactly its current contents
                                                 (asks for approval; refused inside Claude Code)
      keynod deny [path]                         take that trust away again
      keynod mapping [path]                      which keynod.toml applies here, what it maps, and
                                                 whether it is allowed
      keynod inject ref --to path [--force]      write a secret value to a 0600 file
      keynod get ref --reveal                    print a value (refused inside Claude Code sessions)
      keynod decide "Question?" --option A --option B [--text] [--timeout 30m]
                                                 ask on the paired iPhone and print the answer
      keynod code "Service" [--timeout 10m]      ask on the paired iPhone for a verification code
      keynod hooks install | uninstall | status  manage Claude Code hooks (~/.claude/settings.json)
                                                 that forward permission prompts and questions to iPhone
      keynod hook permission | stop | question   invoked by Claude Code with JSON on stdin
      keynod mcp                                 MCP server for Claude Code and other agents (stdin/stdout):
                                                 lists secrets by name, asks the user for a missing one
                                                 and runs commands through `keynod run`; never returns
                                                 a value (docs/mcp.md)

    ref is "<secret>/<field>", e.g. "App Store Connect/Private Key". The secret
    is matched by id or by title (case-insensitive, unique substring is enough).
    The stable form is "<id>/<field label>", e.g. "3F2A9C1E-.../Key ID".
    """

    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        var args = Array(CommandLine.arguments.dropFirst())
        guard !args.isEmpty else { print(usage); exit(0) }
        let command = args.removeFirst()
        if DevMode.isOn {
            if let problem = DevMode.problem(bundleID: AppIdentity.bundleID) { fail(problem) }
            // Hooks print what Claude Code reads; everywhere else, say which Keynod this is.
            if command != "hook" {
                fputs("\(DevMode.commandName): development build, with a vault of its own (not your Keynod's)\n", stderr)
            }
        }
        switch command {
        case "help", "-h", "--help": print(usage); exit(0)
        case "list": list(args)
        case "secret": secret(args)
        case "import": importFile(args)
        case "scan": scan(args)
        case "run": runCommand(args)
        case "inject": inject(args)
        case "get": get(args)
        case "decide": decide(args)
        case "code": code(args)
        case "hook": hook(args)
        case "hooks": hooks(args)
        case "allow": allowMap(args)
        case "deny": denyMap(args)
        case "mapping": mappingStatus(args)
        case "mcp": mcp(args)
        default: fail("unknown command \"\(command)\" (try `keynod help`)")
        }
    }

    // MARK: list

    private static func list(_ args: [String]) -> Never {
        var json = false
        var words: [String] = []
        for a in args {
            if a == "--json" { json = true } else if a.hasPrefix("--") { fail("list: unexpected \"\(a)\"") } else { words.append(a) }
        }
        var secrets = call(CLIRequest(op: "list")).secrets ?? []
        if !words.isEmpty { secrets = secrets.filter { CLIFilter.matches($0, words: words) } }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: (try? encoder.encode(["secrets": secrets])) ?? Data(), as: UTF8.self))
            exit(0)
        }
        if secrets.isEmpty { print(words.isEmpty ? "no secrets" : "no secrets match") }
        for (i, s) in secrets.enumerated() {
            if i > 0 { print("") }
            print("\(s.title)  [\(s.id)]")
            for line in s.details.split(separator: "\n") { print("  \(line)") }
            if !s.tags.isEmpty { print("  tags: " + s.tags.map { "#" + $0 }.joined(separator: " ")) }
            for f in s.fields {
                let shown: String
                if f.concealed {
                    shown = f.filename.map { "(concealed file \($0))" } ?? "(concealed)"
                } else {
                    shown = f.value ?? ""
                }
                print("  \(f.label): \(shown)")
            }
        }
        exit(0)
    }

    // MARK: secret

    private static func secret(_ args: [String]) -> Never {
        guard let sub = args.first else { print(usage); exit(1) }
        if sub == "help" || sub == "--help" || sub == "-h" { print(usage); exit(0) }
        switch sub {
        case "add": secretAdd(Array(args.dropFirst()))
        case "request": secretRequest(Array(args.dropFirst()))
        case "delete": secretDelete(Array(args.dropFirst()))
        default: fail("secret: unknown subcommand \"\(sub)\" (try `keynod secret --help`)")
        }
    }

    private static func secretDelete(_ args: [String]) -> Never {
        if args.contains(where: { $0 == "--help" || $0 == "-h" }) { print(usage); exit(0) }
        if let flag = args.first(where: { $0.hasPrefix("--") }) {
            fail("secret delete: unexpected \"\(flag)\" (it takes only ids or full titles)")
        }
        guard !args.isEmpty else { fail("secret delete: name at least one secret by its id or its full title") }
        let reply = call(CLIRequest(op: "delete", cwd: cwd(), refs: args))
        print(reply.message ?? "deleted")
        exit(0)
    }

    /// An agent's way to a key that isn't in the Vault: the user types it into Keynod's window. This
    /// process never sees it, and the app answers only how the request ended.
    private static func secretRequest(_ args: [String]) -> Never {
        var given: [String: String] = [:]
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--help", "-h": print(usage); exit(0)
            case "--title", "--field", "--reason":
                guard i + 1 < args.count else { fail("secret request: \(a) needs a value") }
                given[a] = args[i + 1]
                i += 1
            default: fail("secret request: unexpected \"\(a)\" (it takes --title, --field and --reason, never a value)")
            }
            i += 1
        }
        do {
            let request = try SecretRequest(title: given["--title"], field: given["--field"], reason: given["--reason"])
            fputs("\(DevMode.commandName): asking for \"\(request.reference)\" in a Keynod window on this Mac\n", stderr)
            let outcome = try send(request)
            guard outcome == .stored else { fail(request.answer(outcome)) }
            print(request.answer(outcome))
            exit(0)
        } catch {
            fail("\(error)")
        }
    }

    /// Waits for the user's answer. Cancelling hangs up, and the app closes the window.
    fileprivate static func send(_ request: SecretRequest, cancel: MCPCancel? = nil) throws -> SecretRequest.Outcome {
        let reply = try send(CLIRequest(op: "request", title: request.title,
                                        fields: [CLIField(label: request.field, concealed: true)],
                                        summary: request.reason), cancel: cancel)
        guard let outcome = reply.outcome.flatMap(SecretRequest.Outcome.init(rawValue:)) else {
            throw CLIError("Keynod gave no answer to the request")
        }
        return outcome
    }

    private static func secretAdd(_ args: [String]) -> Never {
        var title: String?, details: String?
        var fields: [CLIField] = []
        var i = 0
        func next(_ flag: String) -> String {
            guard i + 1 < args.count else { fail("secret add: \(flag) needs a value") }
            i += 1
            return args[i]
        }
        func labelValue(_ flag: String) -> (label: String, value: String) {
            let spec = next(flag)
            guard let eq = spec.firstIndex(of: "=") else { fail("secret add: \(flag) needs Label=value") }
            let label = String(spec[..<eq]).trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty else { fail("secret add: \(flag) has an empty label") }
            return (label, String(spec[spec.index(after: eq)...]))
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--help", "-h": print(usage); exit(0)
            case "--title": title = next(a)
            case "--details": details = next(a)
            case "--field":
                let f = labelValue(a)
                fields.append(CLIField(label: f.label, concealed: false, value: f.value))
            case "--concealed":
                let spec = next(a)
                if spec.contains("=") {
                    // Works, but the value sits in argv (visible to `ps`) and in shell history.
                    fputs("keynod: warning: a value on the command line is visible to other processes and kept in "
                        + "shell history; pass just --concealed \"Label\" to type it instead\n", stderr)
                    i -= 1
                    let f = labelValue(a)
                    fields.append(CLIField(label: f.label, concealed: true, data: Data(f.value.utf8)))
                } else {
                    let label = spec.trimmingCharacters(in: .whitespaces)
                    guard !label.isEmpty else { fail("secret add: \(a) has an empty label") }
                    fields.append(CLIField(label: label, concealed: true, data: nil))
                }
            case "--file":
                let f = labelValue(a)
                let url = URL(fileURLWithPath: absolutePath(f.value))
                guard let data = try? Data(contentsOf: url) else { fail("secret add: could not read \(url.path)") }
                guard data.count <= AppModel.maxFileSize else { fail("secret add: \(url.lastPathComponent) is larger than 1 MB") }
                fields.append(CLIField(label: f.label, concealed: true, filename: url.lastPathComponent, data: data))
            default: fail("secret add: unexpected \"\(a)\" (try `keynod secret --help`)")
            }
            i += 1
        }
        guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fail("secret add: missing --title (try `keynod secret --help`)")
        }
        // Concealed fields given without a value: typed without echo, or read from stdin.
        let missing = fields.indices.filter { fields[$0].concealed && fields[$0].data == nil }
        if !missing.isEmpty {
            if isatty(0) != 0 {
                for index in missing { fields[index].data = Data(promptHidden("\(fields[index].label): ").utf8) }
            } else {
                guard missing.count == 1 else {
                    fail("secret add: stdin can hold the value of only one --concealed field; give the others as Label=value")
                }
                var value = FileHandle.standardInput.readDataToEndOfFile()
                while let last = value.last, last == 0x0A || last == 0x0D { value.removeLast() }
                fields[missing[0]].data = value
            }
            for index in missing where (fields[index].data ?? Data()).isEmpty {
                fail("secret add: no value given for \(fields[index].label)")
            }
        }
        let reply = call(CLIRequest(op: "create", cwd: cwd(), title: title, details: details, fields: fields))
        print(reply.message ?? "created")
        exit(0)
    }

    // MARK: import

    private static let importUsage = "usage: keynod import <file|-> [--title \"T\"] [--map] [--plain NAME]... [--dry-run], "
        + "or keynod import --check <file|-> [--title \"T\"]"

    /// `keynod import <file>`: the variables of a dotenv file become one new secret, one concealed
    /// field per variable (`--plain` names the exceptions), in a single `create` request (always approved; see `CLIServer.create`).
    /// The app names the file from this command's arguments, so they are parsed the way
    /// `ApprovalText.importSource` parses them.
    private static func importFile(_ args: [String]) -> Never {
        var path: String?, title: String?, dryRun = false, writeMap = false, check = false
        var plain: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--help", "-h": print(usage); exit(0)
            case "--title":
                guard title == nil else { fail("import: --title may be given only once") }
                guard i + 1 < args.count else { fail("import: --title needs a value") }
                title = args[i + 1]
                i += 1
            case "--plain":
                guard i + 1 < args.count else { fail("import: --plain needs a variable's name") }
                plain.append(args[i + 1])
                i += 1
            case "--dry-run": dryRun = true
            case "--map": writeMap = true
            case "--check": check = true
            default:
                guard path == nil, (!a.hasPrefix("-") || a == "-") else { fail("import: unexpected \"\(a)\" (\(importUsage))") }
                path = a
            }
            i += 1
        }
        guard let path else { fail(importUsage) }
        guard !check || (!dryRun && !writeMap && plain.isEmpty) else {
            fail("import: --check only compares names; it takes no --map, --plain or --dry-run")
        }
        let fromStdin = (path == "-")
        if fromStdin, title == nil || title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            fail("import: --title is required when reading from standard input")
        }
        let file: String
        let shown: String
        let data: Data
        if fromStdin {
            // Values typed or pasted here would show on the screen.
            if isatty(0) != 0 {
                fail("import: nothing is piped in; put the command that prints the variables before it, for example:"
                    + "\n  op inject --in-file .env | keynod import - --title \"My App\"")
            }
            file = cwd()
            shown = "standard input"
            data = readImportStdin()
        } else {
            guard let resolved = ApprovalText.destination(path, cwd: cwd(), home: NSHomeDirectory(), realpath: realPath) else {
                fail("import: unsupported path \"\(path)\" (use an absolute, relative or ~/ path)")
            }
            file = resolved
            shown = ApprovalText.tilde(file, home: NSHomeDirectory())
            data = readImportFile(file, shown: shown)
        }
        guard let text = String(data: data, encoding: .utf8) else { fail("import: \(shown) is not UTF-8 text") }
        let plan: DotEnv.Plan
        do {
            plan = try DotEnv.plan(try DotEnv.parse(text))
        } catch {
            if fromStdin, "\(error)".contains("no variable with a value to import") {
                fail("import: \(shown): \(error) (the command before the \"|\" may have failed)")
            }
            fail("import: \(shown): \(error)")
        }
        let name = (title ?? DotEnv.defaultTitle(for: file)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("\n") else { fail("import: the title must be one non-empty line") }
        let names = plan.variables.map(\.name)
        plan.notes.forEach { fputs("keynod: note: \($0)\n", stderr) }
        // --check compares names only, so a file that keeps its references can still be checked.
        let refs = check ? [] : DotEnv.unresolvedReferences(in: plan.variables)
        if !refs.isEmpty {
            let refNames = refs.map(\.name).joined(separator: ", ")
            var message = "import: \(shown) has unresolved 1Password references in: \(refNames) (values not shown)."
            message += "\nResolve them first, then import the real values, for example:"
            message += "\n  op inject --in-file \(fromStdin ? ".env" : ApprovalText.shellPath(file, home: NSHomeDirectory()))"
                + " | keynod import - --title \(ClaudeHooks.shellQuoted(ApprovalText.flatten(name)))"
            if refs.contains(where: { $0.value.hasPrefix("op://") && $0.value.contains(" ") }) {
                message += "\nA reference with a space (such as op://dev/aws/Access Keys/id) must be written as {{ op://dev/aws/Access Keys/id }} in the file before op inject can read it."
            }
            fail(message)
        }
        if check { importCheck(plan, file: fromStdin ? cwd() + "/(stdin)" : file, shown: shown, title: name) }
        if let unknown = plain.first(where: { !names.contains($0) }) {
            fail("import: --plain \(unknown): \(shown) has no variable of that name with a value")
        }
        let folder = fromStdin ? cwd() : (file as NSString).deletingLastPathComponent
        let mapPath = folder == "/" ? "/" + ProjectMap.fileName : folder + "/" + ProjectMap.fileName
        let entries = names.map { (name: $0, ref: "\(name)/\($0)") }
        let map = ProjectMap.render(entries)

        if dryRun {
            print("would import \(names.count) variable\(names.count == 1 ? "" : "s") from \(shown) into \"\(name)\":")
            print("  " + names.filter { !plain.contains($0) }.joined(separator: ", "))
            if !plain.isEmpty { print("  readable, without approval: " + names.filter(plain.contains).joined(separator: ", ")) }
            let settings = plan.variables.filter { DotEnv.looksLikeSetting($0) && !plain.contains($0.name) }.map(\.name)
            if !settings.isEmpty {
                print("")
                print("These look like settings, not secrets. To keep them readable (`keynod list` shows them):")
                print("  " + settings.map { "--plain \($0)" }.joined(separator: " "))
            }
            if writeMap {
                print("")
                print(fileExists(mapPath) ? "\(ApprovalText.tilde(mapPath, home: NSHomeDirectory())) is already there; --map would print the lines to add"
                                          : "--map would write \(ApprovalText.tilde(mapPath, home: NSHomeDirectory()))")
            }
            exit(0)
        }
        if writeMap, map == nil {
            fail("import: a \(ProjectMap.fileName) can't name the title \"\(ApprovalText.flatten(name))\"; choose another with --title \"...\"")
        }

        // `secret add` never changes an existing secret; say so before asking for approval.
        let existing = call(CLIRequest(op: "list")).secrets ?? []
        if existing.contains(where: { CLIRef.normalize($0.title) == CLIRef.normalize(name) }) {
            fail("import: a secret titled \"\(name)\" already exists; choose another with --title \"...\"")
        }

        let fields = plan.variables.map { variable in
            plain.contains(variable.name)
                ? CLIField(label: variable.name, concealed: false, value: variable.value)
                : CLIField(label: variable.name, concealed: true, data: Data(variable.value.utf8))
        }
        let reply = call(CLIRequest(op: "create", cwd: cwd(), purpose: "import", title: name, fields: fields))
        print(reply.message.map { $0.replacingOccurrences(of: "created ", with: "imported into ", options: .anchored) }
            ?? "imported into \"\(name)\"")
        print("  " + names.joined(separator: ", "))
        print("")
        // Asked only of a person at a terminal, and only when there is nothing to overwrite.
        if !writeMap, map != nil, !fileExists(mapPath) {
            writeMap = confirm("Write a \(ProjectMap.fileName) next to it, so `keynod run` finds them all? It holds names, no values. [Y/n] ")
        }
        let command = ProjectCommand.guess(contents: { smallFile(folder + "/" + $0) }, exists: { fileExists(folder + "/" + $0) })?
            .joined(separator: " ") ?? "<your usual command>"
        if writeMap, let map {
            let shownMap = ApprovalText.tilde(mapPath, home: NSHomeDirectory())
            if writeNew(mapPath, map) {
                print("wrote \(shownMap): \(names.count) variable\(names.count == 1 ? "" : "s"), no values; safe to commit")
            } else {
                let mapped = Set(((try? ProjectMap.parse(smallFile(mapPath) ?? "")) ?? []).map(\.name))
                let new = entries.filter { !mapped.contains($0.name) }
                print("\(shownMap) is already there and was left as it is." + (new.isEmpty ? "" : " Under its [env], add:"))
                new.forEach { print("  " + ProjectMap.line(name: $0.name, ref: $0.ref)) }
                let old = names.filter(mapped.contains)
                if !old.isEmpty { print("It already maps \(old.joined(separator: ", ")); check that they name what you want.") }
            }
            print("Next: keynod allow, then: keynod run -- \(command)")
        } else {
            print("Use them through Keynod, e.g.:")
            print("  keynod run --env \(names[0])=\"\(name)/\(names[0])\" -- \(command)")
            print("or name them all in a \(ProjectMap.fileName) (see `keynod help`).")
        }
        print("")
        if fromStdin {
            print("The values were read from standard input; Keynod did not write them to a file.")
        } else {
            print("The values are still in plain text in \(shown). `keynod import --check \(ApprovalText.shellPath(file, home: NSHomeDirectory()))` says")
            print("whether every name in it is mapped; once nothing reads the file, delete it.")
            switch gitHistory(of: file) {
            case .tracked:
                print("warning: \(shown) is tracked by git, so these values are in the repository's history.")
            case .committed:
                print("warning: \(shown) was committed to git before, so these values are in the repository's history.")
            case .untracked:
                break
            }
        }
        print("A key that was ever committed, shared, or read by an AI agent is not safe just because it moved:")
        print("rotate it with its provider and store the new one.")
        exit(0)
    }

    /// `keynod import --check <file>`: compares names only, so it needs no approval and shows no value.
    /// Exits 0 when every variable in the file is mapped to a field in the Vault, 1 when something isn't.
    private static func importCheck(_ plan: DotEnv.Plan, file: String, shown: String, title: String) -> Never {
        let names = plan.variables.map(\.name)
        let list = call(CLIRequest(op: "list")).secrets ?? []
        let secrets = list.map { secret in
            Secret(id: UUID(uuidString: secret.id) ?? UUID(), title: secret.title,
                   fields: secret.fields.map { SecretField(label: $0.label, concealed: $0.concealed) })
        }
        func inVault(_ ref: String) -> Bool { (try? CLIRef.resolve(ref, in: secrets)) != nil }
        let map = findMap(nil, from: (file as NSString).deletingLastPathComponent).map { loadMap(at: $0, for: "import") }
        let shownMap = map.map { ApprovalText.tilde($0.path, home: NSHomeDirectory()) }
        // The secret an import of this file makes comes first, then any secret with a field of that name.
        let own = secrets.first { CLIRef.normalize($0.title) == CLIRef.normalize(title) }
        func stored(_ name: String) -> String? {
            ([own].compactMap { $0 } + secrets).first { $0.fields.contains { CLIRef.normalize($0.label) == CLIRef.normalize(name) } }
                .map { "\($0.title)/\(name)" }
        }
        let result = DotEnv.check(names, mapping: Dictionary(map?.entries.map { ($0.name, $0.ref) } ?? [], uniquingKeysWith: { a, _ in a }),
                                  files: Set(map?.entries.filter(\.isFile).map(\.name) ?? []), leftOut: plan.leftOut,
                                  inVault: inVault, stored: stored)

        print("\(shown): \(names.count) variable\(names.count == 1 ? "" : "s") with a value (names compared, not values)")
        if !result.ready.isEmpty {
            print("in the Vault and in \(shownMap ?? ProjectMap.fileName):")
            print("  " + result.ready.joined(separator: ", "))
        }
        if !result.unmapped.isEmpty {
            print("in the Vault, not in \(shownMap ?? "a \(ProjectMap.fileName) (there is none)"); lines to add under [env]:")
            result.unmapped.forEach { print("  " + ProjectMap.line(name: $0.name, ref: $0.ref)) }
        }
        if !result.broken.isEmpty {
            print("in \(shownMap ?? ProjectMap.fileName), but nothing in the Vault matches:")
            result.broken.forEach { print("  \($0.name) <- \($0.ref)") }
        }
        if !result.missing.isEmpty {
            print("not in the Vault:")
            print("  " + result.missing.joined(separator: ", "))
        }
        if !result.asFile.isEmpty {
            print("under [files] in \(shownMap ?? ProjectMap.fileName), so a command gets a file's path, not the value:")
            print("  " + result.asFile.joined(separator: ", "))
        }
        if !result.leftOut.isEmpty {
            print("with text in the file that an import doesn't store (see the notes):")
            print("  " + result.leftOut.joined(separator: ", "))
        }
        print("")
        guard result.isComplete, let map else {
            print(shown == "standard input" ? "Not everything in it reaches a command through Keynod." : "Keep the file for now: not everything in it reaches a command through Keynod.")
            exit(1)
        }
        if (try? allowance(of: map))?.allowed != true { print("Next: keynod allow (\(shownMap ?? ProjectMap.fileName) isn't allowed yet).") }
        print("Every name is mapped; values weren't compared. Check that \(shownMap ?? ProjectMap.fileName) names the secrets you mean.")
        if shown == "standard input" {
            print("The values came from standard input (not a file on disk).")
        } else {
            let rm = ApprovalText.pathDisplaysFaithfully(file) ? ": rm \(ApprovalText.shellPath(file, home: NSHomeDirectory()))" : "."
            print("Once your project runs through `keynod run`, the file can go\(rm)")
        }
        exit(0)
    }

    /// A yes/no question to the person at the terminal; no when there is none.
    private static func confirm(_ question: String) -> Bool {
        guard isatty(0) != 0, isatty(1) != 0 else { return false }
        print(question, terminator: "")
        fflush(stdout)
        guard let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return ["", "y", "yes"].contains(answer)
    }

    private static func fileExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// A project file's text, or nil when it is missing, larger than 1 MB or not text.
    private static func smallFile(_ path: String) -> String? {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= 1024 * 1024 else { return nil }
        return try? String(contentsOfFile: path, encoding: .utf8)
    }

    /// Writes a new file; false when something is already there (nothing is ever overwritten).
    private static func writeNew(_ path: String, _ text: String) -> Bool {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            if errno == EEXIST { return false }
            fail("import: the secret was stored, but \(path) could not be written: \(String(cString: strerror(errno)))")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        handle.write(Data(text.utf8))
        return true
    }

    /// Standard input for `keynod import -`: at most 1 MB, like a file.
    private static func readImportStdin() -> Data {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard data.count <= AppModel.maxFileSize else { fail("import: standard input is larger than 1 MB") }
        return data
    }

    /// The file `keynod import` reads: a regular file, not a symlink (so the approval names the
    /// file that was read), at most 1 MB.
    private static func readImportFile(_ file: String, shown: String) -> Data {
        let fd = open(file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ELOOP {
                fail("import: \(shown) is a symlink; import the file it points to (\(realPath(file) ?? "unknown"))")
            }
            fail("import: could not open \(shown): \(String(cString: strerror(errno)))")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { fail("import: \(shown) is not a regular file") }
        guard Int(info.st_size) <= AppModel.maxFileSize else { fail("import: \(shown) is larger than 1 MB") }
        let data = handle.readDataToEndOfFile()
        guard data.count <= AppModel.maxFileSize else { fail("import: \(shown) is larger than 1 MB") }
        return data
    }

    private enum GitHistory { case untracked, tracked, committed }

    /// Whether git knows the file: tracked now, or in some commit. Local only (no network).
    private static func gitHistory(of file: String) -> GitHistory {
        let dir = (file as NSString).deletingLastPathComponent
        let name = (file as NSString).lastPathComponent
        guard git(dir, ["rev-parse", "--is-inside-work-tree"]) == 0 else { return .untracked }
        if git(dir, ["ls-files", "--error-unmatch", "--", name]) == 0 { return .tracked }
        let log = gitOutput(dir, ["log", "--all", "--format=%h", "-n", "1", "--", name])
        return (log ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .untracked : .committed
    }

    /// Reads a line from the terminal without echoing it (`readpassphrase`).
    private static func promptHidden(_ prompt: String) -> String {
        var buffer = [CChar](repeating: 0, count: 16 * 1024)
        defer { buffer.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress!, 0, $0.count) } }
        guard readpassphrase(prompt, &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else {
            fail("secret add: could not read the value from the terminal")
        }
        return String(cString: buffer)
    }

    // MARK: run

    private static func runCommand(_ args: [String]) -> Never {
        var specs: [(name: String, ref: String, isFile: Bool)] = []
        var command: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--" { command = Array(args[(i + 1)...]); break }
            guard a == "--env" || a == "--file" else { fail("run: unexpected \"\(a)\" (put the command after `--`)") }
            guard i + 1 < args.count, let eq = args[i + 1].firstIndex(of: "=") else {
                fail("run: \(a) needs NAME=ref")
            }
            let spec = args[i + 1]
            let name = String(spec[..<eq])
            let ref = String(spec[spec.index(after: eq)...])
            guard isValidName(name) else { fail("run: invalid variable name \"\(name)\"") }
            specs.append((name, ref, a == "--file"))
            i += 2
        }
        guard !command.isEmpty else { fail("run: missing command (keynod run --env NAME=ref -- cmd args...)") }
        // Without --env or --file, the project's keynod.toml says what to inject. The app releases
        // nothing through it unless the user allowed this file's exact contents (`keynod allow`).
        var mapping: LoadedMap?
        if specs.isEmpty {
            guard let path = findMap(nil) else {
                fail("run: nothing to inject; pass --env NAME=ref or --file NAME=ref, or add a \(ProjectMap.fileName) "
                    + "to the project (see `keynod help`)")
            }
            let map = loadMap(at: path, for: "run")
            specs = map.entries.map { (name: $0.name, ref: $0.ref, isFile: $0.isFile) }
            mapping = map
        }
        // The program is found here, the way posix_spawnp would, so the approval names
        // the exact file that will run (a PATH entry can't swap it afterwards).
        // The real file (symlinks resolved) is what the approval names and what runs; its
        // identity is checked again just before it runs, so a swap in between is refused.
        guard let found = ApprovalText.executable(command[0], path: ProcessInfo.processInfo.environment["PATH"],
                                                  cwd: cwd(), isExecutable: isExecutableFile),
              let program = realPath(found), let identity = fileIdentity(program) else {
            fputs("keynod: \(command[0]): command not found\n", stderr)
            exit(127)
        }

        var request = CLIRequest(op: "read", cwd: cwd(), purpose: "run", refs: specs.map(\.ref))
        request.caller = .current(exec: program, execFound: found == program ? nil : found, programIdentity: identity,
                                  mapping: mapping?.path, mappingDigest: mapping?.digest)
        let reply = call(request)
        guard let values = reply.values, values.count == specs.count else { fail("unexpected reply from Keynod") }

        var env = ProcessInfo.processInfo.environment
        var needles: [Data] = []
        var tempDir: String?
        func cleanup() { if let tempDir { try? FileManager.default.removeItem(atPath: tempDir) } }

        for (spec, value) in zip(specs, values) {
            if value.concealed { needles.append(contentsOf: OutputMask.needles(for: value.data)) }
            if spec.isFile {
                if tempDir == nil {
                    var template = Array((NSTemporaryDirectory() + "keynod-XXXXXX").utf8CString)
                    guard mkdtemp(&template) != nil else { fail("run: could not create a temp directory") }
                    tempDir = String(cString: template)
                    chmod(tempDir!, 0o700)
                }
                let base = (value.filename.map { URL(fileURLWithPath: $0).lastPathComponent }) ?? spec.name
                let path = "\(tempDir!)/\(specs.firstIndex { $0.name == spec.name }!)-\(base)"
                do { try writeFile(path, value.data, force: false) } catch {
                    cleanup()
                    fail("run: could not write temp file: \(error)")
                }
                env[spec.name] = path
            } else {
                guard let text = String(data: value.data, encoding: .utf8) else {
                    cleanup()
                    fail("run: \(value.label) is not text and can't go into an environment variable (use --file)")
                }
                env[spec.name] = text
            }
        }

        guard fileIdentity(program) == identity else {
            cleanup()
            fail("run: \(program) changed while waiting for approval; nothing was run")
        }
        let status = spawn(program, command, env: env, mask: needles, noInput: reply.repeated == true)
        cleanup()
        exit(status)
    }

    /// Runs `program` (an absolute path) with `command` as its arguments. `noInput` is for a run nobody
    /// was asked about: `sh` or `python3 -` would run whatever is piped in, under the same command line.
    private static func spawn(_ program: String, _ command: [String], env: [String: String], mask needles: [Data],
                              noInput: Bool) -> Int32 {
        let maskOut = isatty(1) == 0
        let maskErr = isatty(2) == 0
        var outPipe: [Int32] = [-1, -1]
        var errPipe: [Int32] = [-1, -1]
        for pair in [(maskOut, 0), (maskErr, 1)] where pair.0 {
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else { fail("run: could not create a pipe") }
            fds.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
            if pair.1 == 0 { outPipe = fds } else { errPipe = fds }
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        if noInput { posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) }
        if maskOut { posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1) }
        if maskErr { posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2) }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for s in [SIGINT, SIGQUIT, SIGTERM, SIGHUP, SIGPIPE] { sigaddset(&defaults, s) }
        posix_spawnattr_setsigdefault(&attr, &defaults)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF))

        let argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        signal(SIGINT, SIG_IGN)
        signal(SIGQUIT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGHUP, SIG_IGN)

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, program, &actions, &attr, argv, envp)
        posix_spawn_file_actions_destroy(&actions)
        posix_spawnattr_destroy(&attr)
        if maskOut { close(outPipe[1]) }
        if maskErr { close(errPipe[1]) }
        guard rc == 0 else {
            fputs("keynod: \(program): \(String(cString: strerror(rc)))\n", stderr)
            return rc == ENOENT ? 127 : 126
        }

        let forwarded = [SIGTERM, SIGHUP].map { sig -> DispatchSourceSignal in
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler { kill(pid, sig) }
            source.resume()
            return source
        }
        let group = DispatchGroup()
        if maskOut { pump(from: outPipe[0], to: 1, needles: needles, group: group) }
        if maskErr { pump(from: errPipe[0], to: 2, needles: needles, group: group) }

        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        group.wait()
        forwarded.forEach { $0.cancel() }
        if status & 0x7f == 0 { return (status >> 8) & 0xff }
        return 128 + (status & 0x7f)
    }

    private static func pump(from fd: Int32, to out: Int32, needles: [Data], group: DispatchGroup) {
        group.enter()
        Thread.detachNewThread {
            defer { group.leave(); close(fd) }
            var pending = Data()
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            func emit(_ data: Data) {
                let masked = OutputMask.mask(data, needles: needles)
                masked.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let n = write(out, raw.baseAddress! + offset, raw.count - offset)
                        if n < 0 && errno == EINTR { continue }
                        if n <= 0 { return }
                        offset += n
                    }
                }
            }
            while true {
                let n = read(fd, &chunk, chunk.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                pending.append(contentsOf: chunk[0..<n])
                while let nl = pending.firstIndex(of: 0x0A) {
                    emit(pending[pending.startIndex...nl])
                    pending = Data(pending[(nl + 1)...])
                }
            }
            if !pending.isEmpty { emit(pending) }
        }
    }

    // MARK: scan

    /// `keynod scan`: only reads files. It doesn't talk to the app, the Vault or the Keychain.
    private static func scan(_ args: [String]) -> Never {
        func stop(_ message: String) -> Never {
            fputs("keynod: scan: \(message)\n", stderr)
            exit(2)
        }
        var given: [String] = []
        var json = false
        for arg in args {
            switch arg {
            case "--help", "-h": print(usage); exit(0)
            case "--json": json = true
            default:
                guard !arg.hasPrefix("-") else { stop("unknown option \(arg) (keynod scan [path]... [--json])") }
                given.append(absolutePath(arg))
            }
        }
        let home = NSHomeDirectory()
        var skipped = Scan.Skipped()
        var files: [String] = []
        var transcripts: [String] = []
        var named = Set<String>()
        var notes: [String] = []
        if given.isEmpty {
            // The home folder and those above it are never walked: that would be everything, Documents included.
            if Scan.holdsHome(cwd(), home: realPath(home) ?? home) {
                notes.append("not in a project folder; go to one or name a path to scan it too")
            } else {
                files = Scan.files(under: cwd(), skipped: &skipped)
            }
            // An agent that scans its project is useful; a list of the keys in the person's shell
            // profile isn't for it. A guardrail, not a boundary: it could read those files itself.
            if ProcessInfo.processInfo.environment["CLAUDECODE"] != nil {
                notes.append("inside Claude Code only the project is scanned; run it in your own terminal for the rest")
            } else {
                for (place, paths) in Scan.homePlaces {
                    let found = paths.map { home + "/" + $0 }.filter { FileManager.default.fileExists(atPath: $0) }
                        .flatMap { Scan.files(under: realPath($0) ?? $0, skipped: &skipped) }
                    if place == .transcripts { transcripts = found } else { files += found }
                }
            }
        } else {
            for path in given {
                guard FileManager.default.fileExists(atPath: path) else {
                    stop("no such file or folder: \(ApprovalText.sanitize(path))")
                }
                let real = realPath(path) ?? path
                named.insert(real)
                files += Scan.files(under: real, skipped: &skipped)
            }
        }
        var seen = Set<String>()
        files = files.filter { seen.insert($0).inserted }
        transcripts = transcripts.filter { seen.insert($0).inserted }
        // Named by path, transcripts are listed one by one like any file.
        let maxSize = given.isEmpty ? Scan.maxSize : Scan.maxTranscriptSize
        var result = Scan.Result(reports: Scan.reports(files, maxSize: maxSize, named: named, skipped: &skipped),
                                 files: files.count + transcripts.count, skipped: skipped)
        result.transcripts = (transcripts.count, Scan.reports(transcripts, maxSize: Scan.maxTranscriptSize, skipped: &result.skipped))
        if json { print(Scan.json(result)) } else { print(Scan.text(result, home: home)) }
        for note in notes { fputs("keynod: scan: \(note)\n", stderr) }
        exit(result.exitStatus)
    }

    // MARK: Project mapping (keynod.toml)

    private struct LoadedMap {
        /// The mapping file's real path: what an allowance is tied to.
        let path: String
        /// `ProjectMap.digest` of exactly the bytes that were parsed.
        let digest: String
        let entries: [ProjectMap.Entry]
    }

    /// The mapping file `given` names (a file, or a folder holding keynod.toml), or the
    /// nearest one from `folder` (default: the current folder) up (see `ProjectMap.find`).
    private static func findMap(_ given: String?, from folder: String? = nil) -> String? {
        guard let given else {
            return ProjectMap.find(from: folder ?? cwd(), home: NSHomeDirectory()) { FileManager.default.fileExists(atPath: $0) }
        }
        let full = absolutePath(given)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isFolder) else { return nil }
        return isFolder.boolValue ? full + "/" + ProjectMap.fileName : full
    }

    /// Reads and parses a mapping file. The digest covers exactly the bytes parsed, so the
    /// allowance the app checks is for what this command uses.
    private static func loadMap(at path: String, for command: String) -> LoadedMap {
        do { return try readMap(at: path, for: command) } catch { fail("\(error)") }
    }

    /// `loadMap` for `keynod mcp`, which answers a failure instead of exiting.
    private static func readMap(at path: String, for command: String) throws -> LoadedMap {
        guard let real = realPath(path) else { throw CLIError("\(command): could not find \(path)") }
        let shown = ApprovalText.tilde(real, home: NSHomeDirectory())
        let fd = open(real, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CLIError("\(command): could not open \(shown): \(String(cString: strerror(errno)))") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw CLIError("\(command): \(shown) is not a regular file")
        }
        guard Int(info.st_size) <= ProjectMap.maxSize else { throw CLIError("\(command): \(shown) is larger than 64 KB") }
        let data = handle.readDataToEndOfFile()
        guard data.count <= ProjectMap.maxSize else { throw CLIError("\(command): \(shown) is larger than 64 KB") }
        guard let text = String(data: data, encoding: .utf8) else { throw CLIError("\(command): \(shown) is not UTF-8 text") }
        do {
            return LoadedMap(path: real, digest: ProjectMap.digest(data), entries: try ProjectMap.parse(text))
        } catch {
            throw CLIError("\(command): \(shown): \(error)")
        }
    }

    /// Whether the user allowed exactly these contents of the mapping file, and through which main
    /// checkout when it is in a git worktree (asks the app; no approval).
    private static func allowance(of map: LoadedMap) throws -> (allowed: Bool, through: String?) {
        var request = CLIRequest(op: "mapping", cwd: cwd())
        request.caller = .current(mapping: map.path, mappingDigest: map.digest)
        let reply = try send(request)
        return (reply.allowed == true, reply.allowedThrough)
    }

    private static let mapUsage = "keynod allow|deny|mapping [path to keynod.toml or its folder]"

    private static func mapArgument(_ args: [String]) -> String? {
        if args.contains(where: { $0 == "--help" || $0 == "-h" }) { print(usage); exit(0) }
        guard args.count <= 1, !(args.first ?? "").hasPrefix("-") else { fail("usage: \(mapUsage)") }
        return args.first
    }

    /// `keynod allow [path]`: shows what the mapping file maps, then asks the app to trust
    /// exactly these contents (one approval; the app refuses it inside Claude Code).
    private static func allowMap(_ args: [String]) -> Never {
        let given = mapArgument(args)
        guard let path = findMap(given) else {
            fail("allow: " + (given.map { "no such file or folder: \($0)" }
                ?? "no \(ProjectMap.fileName) in this folder or its parents"))
        }
        let map = loadMap(at: path, for: "allow")
        let shown = ApprovalText.tilde(map.path, home: NSHomeDirectory())
        print("\(shown) maps:")
        for entry in map.entries {
            print("  \(entry.name) <- \(entry.ref)" + (entry.isFile ? " (as a file)" : ""))
        }
        var request = CLIRequest(op: "allow", cwd: cwd(),
                                 mapped: map.entries.map { CLIMapped(name: $0.name, ref: $0.ref, isFile: $0.isFile) })
        request.caller = .current(mapping: map.path, mappingDigest: map.digest)
        let reply = call(request)
        print(reply.message ?? "allowed \(shown)")
        exit(0)
    }

    /// `keynod deny [path]`: forgets the allowance for a mapping file (no approval: it only takes trust away).
    private static func denyMap(_ args: [String]) -> Never {
        let given = mapArgument(args)
        let path: String
        if let found = findMap(given) {
            path = realPath(found) ?? found
        } else if let given {
            // A file that is gone can still be denied by the path it had.
            path = absolutePath(given)
        } else {
            fail("deny: no \(ProjectMap.fileName) in this folder or its parents")
        }
        var request = CLIRequest(op: "deny", cwd: cwd())
        // The contents only tell whether a main checkout still covers them; a file that is gone or broken has none.
        request.caller = .current(mapping: path, mappingDigest: (try? readMap(at: path, for: "deny"))?.digest)
        let reply = call(request)
        print(reply.message ?? "denied")
        exit(0)
    }

    /// `keynod mapping [path]`: which mapping file applies, what it maps, and whether it is allowed.
    private static func mappingStatus(_ args: [String]) -> Never {
        let given = mapArgument(args)
        guard let path = findMap(given) else {
            fail("mapping: " + (given.map { "no such file or folder: \($0)" }
                ?? "no \(ProjectMap.fileName) in this folder or its parents"))
        }
        let map = loadMap(at: path, for: "mapping")
        let allowed: Bool, through: String?
        do { (allowed, through) = try allowance(of: map) } catch { fail("\(error)") }
        let shown = ApprovalText.tilde(map.path, home: NSHomeDirectory())
        print("\(shown): " + (allowed ? "allowed" + (through.map { " through \($0) (this is a git worktree of it)" } ?? "")
            : "not allowed (or changed since it was allowed); `keynod allow` trusts it"))
        for entry in map.entries {
            print("  \(entry.name) <- \(entry.ref)" + (entry.isFile ? " (as a file)" : ""))
        }
        exit(0)
    }

    // MARK: inject / get

    private static func inject(_ args: [String]) -> Never {
        var ref: String?, target: String?, force = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--to":
                guard target == nil else { fail("inject: --to may be given only once") }
                guard i + 1 < args.count else { fail("inject: --to needs a path") }
                target = args[i + 1]; i += 1
            case "--force": force = true
            default:
                guard ref == nil, !args[i].hasPrefix("--") else { fail("inject: unexpected \"\(args[i])\"") }
                ref = args[i]
            }
            i += 1
        }
        guard let ref, let target else { fail("usage: keynod inject ref --to path [--force]") }
        // Resolved the same way the app checks it; this exact path is shown in the approval.
        guard let path = ApprovalText.destination(target, cwd: cwd(), home: NSHomeDirectory(), realpath: realPath) else {
            fail("inject: unsupported destination \"\(target)\" (use an absolute, relative or ~/ path)")
        }
        if !force && FileManager.default.fileExists(atPath: path) {
            fail("inject: \(path) already exists (use --force to overwrite)")
        }
        var request = CLIRequest(op: "read", cwd: cwd(), purpose: "inject", refs: [ref])
        request.caller = .current(target: path)
        let reply = call(request)
        guard let value = reply.values?.first else { fail("unexpected reply from Keynod") }
        do {
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try writeFile(path, value.data, force: force, expected: path)
        } catch {
            fail("inject: could not write \(path): \(error)")
        }
        if !isGitIgnoredOrOutside(path) {
            fputs("keynod: warning: \(path) is inside a git work tree and is not ignored; add it to .gitignore\n", stderr)
        }
        print(path)
        exit(0)
    }

    private static func get(_ args: [String]) -> Never {
        var ref: String?, reveal = false
        for a in args {
            if a == "--reveal" { reveal = true } else if ref == nil, !a.hasPrefix("--") { ref = a } else {
                fail("get: unexpected \"\(a)\"")
            }
        }
        guard let ref else { fail("usage: keynod get ref --reveal") }
        guard reveal else {
            fail("get prints the secret value. Pass --reveal if you really want that; to use a secret in a command or file prefer `keynod run --env NAME=ref -- cmd` or `keynod inject ref --to path`.")
        }
        let reply = call(CLIRequest(op: "read", cwd: cwd(), purpose: "get", refs: [ref]))
        guard let value = reply.values?.first else { fail("unexpected reply from Keynod") }
        var data = value.data
        if isatty(1) != 0, data.last != 0x0A { data.append(0x0A) }
        FileHandle.standardOutput.write(data)
        exit(0)
    }

    // MARK: decide / code

    private static func duration(_ text: String, for command: String) -> TimeInterval {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600]
        var number = t, factor = 1.0
        if let last = t.last, let unit = units[last] { number = String(t.dropLast()); factor = unit }
        guard let n = Double(number), n > 0 else { fail("\(command): bad --timeout \"\(text)\" (use e.g. 90s, 30m, 1h)") }
        return n * factor
    }

    private static func decide(_ args: [String]) -> Never {
        var words: [String] = [], options: [String] = []
        var text = false
        var timeout: TimeInterval = 30 * 60
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--help", "-h": print(usage); exit(0)
            case "--option":
                guard i + 1 < args.count else { fail("decide: --option needs a value") }
                options.append(args[i + 1]); i += 1
            case "--text": text = true
            case "--timeout":
                guard i + 1 < args.count else { fail("decide: --timeout needs a value") }
                timeout = duration(args[i + 1], for: "decide"); i += 1
            default:
                guard !a.hasPrefix("--") else { fail("decide: unexpected \"\(a)\" (keynod decide \"Question?\" --option A --option B [--text])") }
                words.append(a)
            }
            i += 1
        }
        let question = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { fail("decide: missing question (keynod decide \"Question?\" --option A --option B)") }
        guard !options.isEmpty || text else { fail("decide: give at least one --option, or --text for an answer in words") }
        let reply = call(CLIRequest(op: "ask", cwd: cwd(), kind: "decide", command: "Decision", summary: question,
                                    body: question, options: options.isEmpty ? nil : options, input: text ? "text" : nil,
                                    timeout: timeout))
        printAnswer(reply, noAnswer: "decide")
    }

    private static func code(_ args: [String]) -> Never {
        var words: [String] = []
        var timeout: TimeInterval = 10 * 60
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--help", "-h": print(usage); exit(0)
            case "--timeout":
                guard i + 1 < args.count else { fail("code: --timeout needs a value") }
                timeout = duration(args[i + 1], for: "code"); i += 1
            default:
                guard !a.hasPrefix("--") else { fail("code: unexpected \"\(a)\" (keynod code \"Service\" [--timeout 10m])") }
                words.append(a)
            }
            i += 1
        }
        let service = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !service.isEmpty else { fail("code: missing service name (keynod code \"Service\")") }
        let reply = call(CLIRequest(op: "ask", cwd: cwd(), kind: "code", command: "Code",
                                    summary: "\(service) verification code", input: "code", timeout: timeout))
        printAnswer(reply, noAnswer: "code")
    }

    private static func printAnswer(_ reply: CLIResponse, noAnswer command: String) -> Never {
        switch reply.outcome {
        case "answered":
            let choice = reply.choice ?? ""
            let text = (reply.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !choice.isEmpty || !text.isEmpty else { fail("\(command): the iPhone sent an empty answer") }
            if !choice.isEmpty { print(choice) }
            if !text.isEmpty { print(text) }
            exit(0)
        case "denied": fail("\(command): declined on the iPhone")
        case "timedOut": fail("\(command): no answer from the iPhone in time")
        case "unavailable": fail("\(command): the iPhone could not be asked (\(reply.message ?? "unknown reason"))")
        default: fail("\(command): unexpected reply from Keynod")
        }
    }

    // MARK: Claude Code hooks

    private static func hooks(_ args: [String]) -> Never {
        let sub = args.first ?? "status"
        if sub == "help" || sub == "--help" || sub == "-h" { print(usage); exit(0) }
        guard args.count <= 1, ["install", "uninstall", "status"].contains(sub) else {
            fail("hooks: expected install, uninstall or status (try `keynod hooks --help`)")
        }
        // The hooks in ~/.claude/settings.json run the `keynod` command: they belong to the real Keynod.
        if DevMode.isOn, sub != "status" { fail("hooks: a development build doesn't install or remove Claude Code hooks") }
        do {
            if sub == "status" {
                switch ClaudeHooks.state() {
                case .installed: print("installed")
                case .partial: print("partly installed (run `keynod hooks install` to complete it)")
                case .notInstalled: print("not installed")
                case .unreadable(let why): fail("hooks: \(why)")
                }
                exit(0)
            }
            let report = try (sub == "install" ? ClaudeHooks.install() : ClaudeHooks.uninstall())
            report.lines.forEach { print($0) }
            if let backup = report.backup { print("backup: \(backup.path)") }
            exit(0)
        } catch {
            fail("hooks: \(error)")
        }
    }

    private static func hook(_ args: [String]) -> Never {
        if ClaudeHooks.isOff() { exit(0) }
        guard args.count == 1, ["permission", "stop", "question"].contains(args[0]) else {
            fail("usage: keynod hook permission|stop|question")
        }
        if isatty(0) != 0 { fail("hook reads the JSON that Claude Code (or Codex) sends on stdin; it isn't meant to be run by hand") }
        let stdin = FileHandle.standardInput.readDataToEndOfFile()
        if args[0] == "question" { questionHook(stdin) }
        let permission = args[0] == "permission"
        guard let ask = permission ? ClaudeHooks.permissionAsk(stdin: stdin) : ClaudeHooks.stopAsk(stdin: stdin) else { exit(0) }
        let agent = ClaudeHooks.agent()
        if let dir = ask.cwd, dir.hasPrefix("/") { _ = FileManager.default.changeCurrentDirectoryPath(dir) }
        guard let reply = hookCall(CLIRequest(op: "ask", cwd: cwd(), kind: ask.kind, command: ask.command, summary: ask.summary,
                                              body: ask.body, options: ask.options, input: ask.input,
                                              images: ask.images.isEmpty ? nil : ask.images,
                                              timeout: ClaudeHooks.askTimeout, requireRemote: true,
                                              agent: agent.rawValue)) else { exit(0) }
        let output = permission
            ? ClaudeHooks.permissionOutput(outcome: reply.outcome)
            : ClaudeHooks.stopOutput(outcome: reply.outcome, choice: reply.choice, text: reply.text)
        if let output { print(output) }
        exit(0)
    }

    private static func questionHook(_ stdin: Data) -> Never {
        guard let question = ClaudeHooks.toolQuestion(stdin: stdin) else { exit(0) }
        if let dir = question.asks.first?.cwd, dir.hasPrefix("/") { _ = FileManager.default.changeCurrentDirectoryPath(dir) }
        let each = ClaudeHooks.askTimeout / Double(question.asks.count)
        var answers: [ClaudeHooks.ToolAnswer] = []
        for ask in question.asks {
            guard let reply = hookCall(CLIRequest(op: "ask", cwd: cwd(), kind: ask.kind, command: ask.command,
                                                  summary: ask.summary, body: ask.body, options: ask.options,
                                                  input: ask.input, images: ask.images.isEmpty ? nil : ask.images,
                                                  timeout: each, requireRemote: true)),
                  reply.outcome == "answered" else { exit(0) }
            answers.append(ClaudeHooks.ToolAnswer(choice: reply.choice, text: reply.text))
        }
        if let output = ClaudeHooks.toolQuestionOutput(question, answers: answers) { print(output) }
        exit(0)
    }

    /// Nil (so the hook stays silent and Claude Code shows its own prompt) when
    /// Keynod isn't running, or when whatever listens on the socket isn't Keynod.
    private static func hookCall(_ request: CLIRequest) -> CLIResponse? {
        guard case .server(let fd) = CLIProtocol.connectVerified(to: CLIProtocol.socketPath) else { return nil }
        defer { close(fd) }
        guard let reply = try? CLIProtocol.exchange(fd, request), reply.ok else { return nil }
        return reply
    }

    // MARK: Files and git

    /// Never follows a symlink at `path` itself (O_NOFOLLOW).
    /// With `expected`, the opened file's real path (F_GETPATH) must be exactly that before a
    /// byte is written (or an existing file truncated): a folder swapped for a symlink while
    /// waiting for approval is caught, nothing is written, and a file this call created is removed.
    private static func writeFile(_ path: String, _ data: Data, force: Bool, expected: String? = nil) throws {
        var created = true
        var fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd < 0, errno == EEXIST, force {
            created = false
            fd = open(path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { throw CLIError(String(cString: strerror(errno))) }
        defer { close(fd) }
        if let expected {
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
            let actual = fcntl(fd, F_GETPATH, &buffer) == 0 ? String(cString: buffer) : nil
            guard actual == expected else {
                if created { unlink(actual ?? path) }
                throw CLIError("the destination resolves to \(actual ?? "an unknown path") instead of \(expected) "
                    + "(changed while waiting for approval?); nothing was written")
            }
        }
        if !created { guard ftruncate(fd, 0) == 0 else { throw CLIError(String(cString: strerror(errno))) } }
        fchmod(fd, 0o600)
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { throw CLIError(String(cString: strerror(errno))) }
                offset += n
            }
        }
    }

    private static func isGitIgnoredOrOutside(_ path: String) -> Bool {
        let dir = (path as NSString).deletingLastPathComponent
        guard git(dir, ["rev-parse", "--is-inside-work-tree"]) == 0 else { return true }
        return git(dir, ["check-ignore", "-q", path]) == 0
    }

    /// What a git command printed, or nil when it failed.
    private static func gitOutput(_ dir: String, _ args: [String]) -> String? {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func git(_ dir: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    // MARK: Helpers

    private static func isValidName(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, first == "_" || ("A"..."Z").contains(first) || ("a"..."z").contains(first)
        else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    }

    private static func cwd() -> String { FileManager.default.currentDirectoryPath }

    private static func absolutePath(_ p: String) -> String {
        let expanded = (p as NSString).expandingTildeInPath
        let full = expanded.hasPrefix("/") ? expanded : cwd() + "/" + expanded
        return URL(fileURLWithPath: full).standardized.path
    }

    /// This binary's real path (symlinks resolved), from the loader rather than argv[0].
    private static func executablePath() -> String? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        return realPath(String(cString: buffer))
    }

    static func realPath(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        guard realpath(path, &buffer) != nil else { return nil }
        return String(cString: buffer)
    }

    /// Device, inode, size, modification and status-change time: changes when the file is replaced or
    /// rewritten, even if its modification time is set back (`utimes` can't set the status-change time).
    private static func fileIdentity(_ path: String) -> String? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
            + ":\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
    }

    private static func isExecutableFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && access(path, X_OK) == 0
    }

    static func fail(_ message: String) -> Never {
        fputs("keynod: \(message)\n", stderr)
        exit(1)
    }

    // MARK: Transport

    private static func call(_ request: CLIRequest) -> CLIResponse {
        do { return try send(request) } catch { fail("\(error)") }
    }

    /// One request to the running app (started first if needed), answered or thrown with the
    /// message `call` prints. `keynod mcp` uses it as is: a failure there must not end the server.
    /// `cancel` hangs up while the app is still working on the answer.
    private static func send(_ request: CLIRequest, cancel: MCPCancel? = nil) throws -> CLIResponse {
        let fd = try connectLaunchingIfNeeded()
        let connection = NSLock()
        var isOpen = true
        defer { connection.withLock { isOpen = false; close(fd) } }
        cancel?.onCancel { connection.withLock { if isOpen { shutdown(fd, SHUT_RDWR) } } }
        let reply: CLIResponse
        do {
            reply = try CLIProtocol.exchange(fd, request)
        } catch let failure as ChannelKey.Failure {
            throw CLIError("could not talk to Keynod: \(failure). If an older copy of Keynod is still running, quit it and try again.")
        } catch {
            // Whatever the app said in plain text (if anything) is not shown: it isn't authenticated.
            throw CLIError("Keynod refused this command or answered in a way it can't verify (not this Keynod build, "
                + "or an incompatible version). If an older copy of Keynod is still running, quit it and try again.")
        }
        guard reply.ok else { throw CLIError(reply.error ?? "failed") }
        return reply
    }

    /// A connection to the running app, verified before anything is sent. A
    /// socket held by another program counts as "not running": the app is
    /// started (it takes the socket over) and nothing is ever sent to the stand-in.
    private static func connectLaunchingIfNeeded() throws -> Int32 {
        let path = CLIProtocol.socketPath
        var foreign: PeerIdentity.Failure?
        func attempt() -> Int32? {
            switch CLIProtocol.connectVerified(to: path) {
            case .server(let fd): return fd
            case .foreign(let why): foreign = why
            case .none: break
            }
            return nil
        }
        func notRunning(_ fallback: String) -> CLIError {
            guard let foreign else { return CLIError(fallback) }
            return CLIError("Keynod isn't running: \(path) is held by another program (\(foreign)). "
                + "Nothing was sent. If you just rebuilt Keynod, quit the old copy and try again.")
        }
        // A running Keynod decides for itself whether it may answer while an
        // update is unfinished. The CLI only refuses to launch it then.
        if let fd = attempt() { return fd }
        if let obstacle = UpdateGuard.obstacle { throw CLIError(obstacle.description) }
        guard Store.dataDirOverride == nil else { throw notRunning("Keynod isn't running") }
        // argv[0] is just "keynod" when run through PATH: use the real executable.
        guard let executable = executablePath() else { throw CLIError("could not find the Keynod app") }
        let appURL = URL(fileURLWithPath: executable)
            .deletingLastPathComponent() // MacOS
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent() // Keynod.app
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-gj", appURL.path]
        do {
            try UpdateGuard.withLaunchPermit {
                // Check and LaunchServices request are serialized with the
                // updater's exclusive marker creation.
                try p.run()
                p.waitUntilExit()
            }
        } catch let update as UpdateGuard.Failure {
            throw CLIError(update.description)
        } catch {
            throw CLIError("could not launch Keynod")
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            usleep(150_000)
            if let fd = attempt() { return fd }
        }
        throw notRunning("Keynod isn't running (could not start it)")
    }
}

// MARK: - MCP server

extension CLI {
    private static var mcpHelp: String { """
    usage: keynod mcp

    A Model Context Protocol server on stdin and stdout, for Claude Code and other agents.
    Its tools list secrets by name and run commands through `keynod run` (every run asks you
    to approve it); none of them returns a value. Add it to Claude Code with:

      \(mcpAddLine)

    See docs/mcp.md.
    """ }

    /// The setup line, with the path of this app's own command.
    private static var mcpAddLine: String {
        "claude mcp add --scope user \(DevMode.commandName) -- "
            + CommandPath.forShell(CommandPath.current ?? DevMode.commandName) + " mcp"
    }

    /// Kept for the life of the server: the sources that stop it on a signal.
    private static var mcpSignalSources: [DispatchSourceSignal] = []
    /// A message longer than this (without a line break) is answered with a parse error and dropped.
    private static let mcpMaxMessage = 4 * 1024 * 1024

    /// `keynod mcp`: see `MCPServer`. Reads the client's messages from stdin, one per line, and
    /// answers on stdout. Ends when stdin closes or on SIGTERM, SIGINT or SIGHUP, stopping any
    /// command it started.
    fileprivate static func mcp(_ args: [String]) -> Never {
        if args.contains(where: { $0 == "--help" || $0 == "-h" }) { print(mcpHelp); exit(0) }
        guard args.isEmpty else { fail("mcp: unexpected \"\(args[0])\" (keynod mcp takes no arguments)") }
        if isatty(0) != 0 {
            fail("mcp is a server for an agent: it reads Model Context Protocol messages on stdin. "
                + "Add it to Claude Code with `\(mcpAddLine)`")
        }
        let output = NSLock()
        let session = MCPSession(server: MCPServer(backend: MCPAppBackend(), version: appVersion())) { message in
            var line = message
            line.append(0x0A)
            output.lock()
            defer { output.unlock() }
            _ = writeAll(1, line)
        }
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler {
                session.finish()
                exit(0)
            }
            source.resume()
            mcpSignalSources.append(source)
        }

        var pending = Data()
        var dropping = false
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(0, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            pending.append(contentsOf: chunk[0..<n])
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[pending.startIndex..<newline])
                pending = Data(pending[pending.index(after: newline)...])
                if dropping { dropping = false } else { session.receive(line) }
            }
            if pending.count > mcpMaxMessage {
                if !dropping { session.receive(Data("too long".utf8)) }
                dropping = true
                pending = Data()
            }
        }
        if !pending.isEmpty, !dropping { session.receive(pending) }
        session.finish()
        exit(0)
    }

    private static func appVersion() -> String {
        let bundle = AppIdentity.appBundleURL().flatMap { Bundle(url: $0) } ?? Bundle.main
        return bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    /// Writes all of `data` to `fd`; false when the other end is gone.
    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
    }

    /// The folder `given` names (relative to this process's folder; `~/` works), or this
    /// process's folder, as its real path.
    private static func folder(_ given: String?) throws -> String {
        let full = given.map(absolutePath) ?? cwd()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isFolder), isFolder.boolValue,
              let real = realPath(full) else {
            throw CLIError("no such folder: \(given ?? full)")
        }
        return real
    }

    /// `keynod mcp`'s way to Keynod: the same sealed requests the command sends, as the same
    /// verified client, and `keynod run` for commands, so every check and approval applies as it is.
    private final class MCPAppBackend: MCPBackend {
        func secrets() throws -> [MCPSecret] {
            // Only names are kept: `MCPSecret` has no place for a plain field's value either.
            (try CLI.send(CLIRequest(op: "list")).secrets ?? []).map { secret in
                MCPSecret(id: secret.id, title: secret.title, details: secret.details, tags: secret.tags,
                          fields: secret.fields.map {
                              MCPSecret.Field(label: $0.label, concealed: $0.concealed, filename: $0.filename)
                          })
            }
        }

        func request(_ request: SecretRequest, cancel: MCPCancel) throws -> SecretRequest.Outcome {
            try CLI.send(request, cancel: cancel)
        }

        func mapping(in directory: String?) throws -> MCPMapping? {
            let dir = try CLI.folder(directory)
            guard let path = CLI.findMap(nil, from: dir) else { return nil }
            let map = try CLI.readMap(at: path, for: "mapping_status")
            let (allowed, through) = try CLI.allowance(of: map)
            return MCPMapping(path: map.path,
                              entries: map.entries.map { MCPMapping.Entry(name: $0.name, ref: $0.ref, isFile: $0.isFile) },
                              allowed: allowed, allowedThrough: through)
        }

        func run(_ request: MCPRunRequest, cancel: MCPCancel) throws -> MCPRunResult {
            let dir = try CLI.folder(request.directory)
            guard let keynod = AppIdentity.realExecutablePath() else { throw CLIError("could not find the keynod command") }
            // Never Keynod itself, under any name: no `get`, `allow`, `secret add`, `import` through this server.
            if let found = ApprovalText.executable(request.command[0], path: ProcessInfo.processInfo.environment["PATH"],
                                                   cwd: dir, isExecutable: CLI.isExecutableFile),
               CLI.realPath(found) == keynod {
                throw MCPToolError(MCPServer.noKeynod)
            }
            // `keynod run` in a process of its own: the app reads its arguments and folder from the kernel,
            // so the approval shows exactly this command, and its output (a pipe) is masked.
            let name = URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent
            return try CLI.capture(program: keynod, argv: [name] + request.arguments, directory: dir,
                                   timeout: request.timeout, cancel: cancel)
        }
    }

    /// Runs `program` in `directory` in a process group of its own, stdin from /dev/null, and
    /// keeps what it prints. On timeout or cancel the whole group gets SIGTERM, then SIGKILL.
    private static func capture(program: String, argv: [String], directory: String, timeout: TimeInterval,
                                cancel: MCPCancel) throws -> MCPRunResult {
        var outPipe: [Int32] = [-1, -1]
        var errPipe: [Int32] = [-1, -1]
        guard pipe(&outPipe) == 0 else { throw CLIError("could not create a pipe") }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            throw CLIError("could not create a pipe")
        }
        (outPipe + errPipe).forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, directory)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for s in [SIGINT, SIGQUIT, SIGTERM, SIGHUP, SIGPIPE] { sigaddset(&defaults, s) }
        posix_spawnattr_setsigdefault(&attr, &defaults)
        posix_spawnattr_setpgroup(&attr, 0)
        // Only stdin, stdout and stderr reach it: not the client's pipes or anything else this process holds.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let args: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        let env: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { args.forEach { free($0) }; env.forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, program, &actions, &attr, args, env)
        close(outPipe[1])
        close(errPipe[1])
        guard rc == 0 else {
            close(outPipe[0])
            close(errPipe[0])
            throw CLIError("could not start keynod run: \(String(cString: strerror(rc)))")
        }

        let out = MCPOutputCapture()
        let err = MCPOutputCapture()
        let readers = DispatchGroup()
        for (fd, sink) in [(outPipe[0], out), (errPipe[0], err)] {
            readers.enter()
            Thread.detachNewThread {
                defer { close(fd); readers.leave() }
                var chunk = [UInt8](repeating: 0, count: 16 * 1024)
                while true {
                    let n = read(fd, &chunk, chunk.count)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { break }
                    sink.append(Data(chunk[0..<n]))
                }
            }
        }

        // Set once the group is gone, so a late cancel can't signal a recycled process group id.
        let gone = MCPCancel()
        cancel.onCancel { if !gone.isCancelled { kill(-pid, SIGTERM) } }
        let deadline = Date().addingTimeInterval(timeout)
        var stopping: Date?
        var timedOut = false
        var status: Int32 = 0
        var reaped = false
        while true {
            let r = waitpid(pid, &status, WNOHANG)
            if r == pid { reaped = true; break }
            if r < 0 && errno != EINTR { break }
            let now = Date()
            if stopping == nil, now >= deadline {
                timedOut = true
                stopping = now
                kill(-pid, SIGTERM)
            }
            if stopping == nil, cancel.isCancelled { stopping = now }
            if let since = stopping, now.timeIntervalSince(since) > 5 { kill(-pid, SIGKILL) }
            usleep(50_000)
        }
        // Anything it left running in its group (say, a background child still holding the output) stops too.
        if stopping != nil { kill(-pid, SIGKILL) }
        if readers.wait(timeout: .now() + 5) == .timedOut {
            kill(-pid, SIGKILL)
            _ = readers.wait(timeout: .now() + 5)
        }
        gone.cancel()

        let exitCode: Int32
        if !reaped {
            exitCode = -1
        } else if status & 0x7f == 0 {
            exitCode = (status >> 8) & 0xff
        } else {
            exitCode = 128 + (status & 0x7f)
        }
        return MCPRunResult(exitCode: exitCode, stdout: out.text, stderr: err.text, timedOut: timedOut,
                            cancelled: cancel.isCancelled && !timedOut)
    }
}
