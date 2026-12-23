import Foundation

/// Guesses the command a project is usually started with, so `keynod import` can print a complete
/// example instead of `<command>`. Only ever printed: nothing is run or changed.
enum ProjectCommand {
    /// Scripts and targets worth naming, best first. Nothing else from the files is ever repeated.
    private static let names = ["dev", "start", "serve", "run", "test"]

    /// `contents` reads a file of the project folder by name (nil when it isn't there or can't be read);
    /// `exists` only looks whether it is there.
    static func guess(contents: (String) -> String?, exists: (String) -> Bool) -> [String]? {
        if let package = contents("package.json"), let script = script(in: package) {
            return [packageManager(exists), "run", script]
        }
        if let makefile = contents("Makefile") ?? contents("makefile"), let target = target(in: makefile) {
            return ["make", target]
        }
        if let procfile = contents("Procfile"), procfile.split(separator: "\n").contains(where: { $0.contains(":") && !$0.hasPrefix("#") }) {
            return ["foreman", "start"]
        }
        return nil
    }

    private static func script(in package: String) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: Data(package.utf8))) as? [String: Any],
              let scripts = root["scripts"] as? [String: Any] else { return nil }
        return names.first { scripts[$0] is String }
    }

    private static func packageManager(_ exists: (String) -> Bool) -> String {
        let lockfiles = [("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("bun.lock", "bun"), ("bun.lockb", "bun")]
        return lockfiles.first { exists($0.0) }?.1 ?? "npm"
    }

    private static func target(in makefile: String) -> String? {
        let targets = Set(makefile.split(separator: "\n").compactMap { line -> String? in
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix("\t"), !line.hasPrefix("#") else { return nil }
            // `NAME := value` is a variable, not a target.
            guard !line[line.index(after: colon)...].hasPrefix("=") else { return nil }
            return line[..<colon].trimmingCharacters(in: .whitespaces)
        })
        return names.first(where: targets.contains)
    }
}
