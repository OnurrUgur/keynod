import Darwin
import Foundation

/// Finds the main checkout a file in a linked git worktree belongs to, from git's own files and
/// without running `git`: a `keynod.toml` the user allowed in the main checkout is then trusted,
/// byte for byte the same, in its worktrees too (`MapTrust.allowance`).
///
/// A worktree's `.git` is a small file that names `<repository>/.git/worktrees/<name>`, and that
/// folder's `gitdir` file names the worktree's `.git` back. Both must agree: a folder that only
/// says it belongs to a repository (a copy of a worktree, a hand-written `.git` file) doesn't.
/// Whoever can write to the repository's own `.git` can register any folder, as `git worktree add`
/// does. That gains nothing: the contents must be the allowed ones, and a run needs its approval.
enum GitWorktree {
    /// What the check reads, passed in so tests don't need a disk.
    struct Files {
        /// The contents of a small regular file, never followed through a link; nil for anything else.
        var read: (String) -> String?
        /// True when there is a file, folder or link of that name.
        var exists: (String) -> Bool
        /// The real path (links followed), nil when nothing is there.
        var realPath: (String) -> String?

        static let onDisk = Files(read: { GitWorktree.smallFile($0) },
                                  exists: { path in var info = stat(); return lstat(path, &info) == 0 },
                                  realPath: { path in
                                      guard let real = realpath(path, nil) else { return nil }
                                      defer { free(real) }
                                      return String(cString: real)
                                  })
    }

    struct Main: Equatable {
        /// The main checkout's folder.
        let folder: String
        /// The same file there, whether or not it exists.
        let path: String
    }

    /// For a file (real path) inside a linked worktree: the same file's place in the main
    /// checkout. Nil when it isn't in one, or anything doesn't match.
    static func main(of file: String, files: Files = .onDisk) -> Main? {
        guard file.hasPrefix("/"), let worktree = root(of: file, files: files), file.hasPrefix(worktree + "/") else { return nil }
        // An ordinary checkout has a folder here; only a worktree (or a submodule) has a file.
        guard let pointer = files.read(worktree + "/.git"), let named = line(pointer), named.hasPrefix("gitdir: "),
              let admin = files.realPath(absolute(String(named.dropFirst("gitdir: ".count)), from: worktree)) else { return nil }
        // <main>/.git/worktrees/<name>
        let parts = admin.components(separatedBy: "/")
        guard parts.count > 4, parts[parts.count - 2] == "worktrees", parts[parts.count - 3] == ".git" else { return nil }
        guard let back = files.read(admin + "/gitdir").flatMap(line),
              files.realPath(absolute(back, from: admin)) == worktree + "/.git" else { return nil }
        let folder = parts.dropLast(3).joined(separator: "/")
        guard !folder.isEmpty, folder != worktree else { return nil }
        return Main(folder: folder, path: folder + file.dropFirst(worktree.count))
    }

    /// The nearest folder above `file` that has a `.git` of any kind.
    private static func root(of file: String, files: Files) -> String? {
        var folder = (file as NSString).deletingLastPathComponent
        while folder.count > 1 {
            if files.exists(folder + "/.git") { return folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Both of git's files hold one line.
    private static func line(_ text: String) -> String? {
        let one = text.hasSuffix("\n") ? String(text.dropLast()) : text
        guard !one.isEmpty, one.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) else { return nil }
        return one
    }

    /// git writes absolute paths, or relative ones with `worktree.useRelativePaths`.
    private static func absolute(_ path: String, from folder: String) -> String {
        path.hasPrefix("/") ? path : folder + "/" + path
    }

    private static func smallFile(_ path: String) -> String? {
        let limit = 4096
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
