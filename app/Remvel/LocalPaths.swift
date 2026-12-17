import Foundation
import UniformTypeIdentifiers

/// Paths to files on this Mac written in copied text: a path copied from a terminal, or the files an
/// agent's report names. The preview shows such a file in place of the bare path, as `cat` would.
enum LocalPaths {
    /// More than this is a list, not a reference worth offering file by file.
    static let maxFiles = 20

    /// `~/…` or an absolute path with at least two parts, up to whitespace, quotes or brackets.
    private static let pattern = try! NSRegularExpression(pattern: #"(?:~|/[A-Za-z0-9._-]+)(?:/[^\s'"`<>()\[\]{}|,;]+)+"#)

    /// Existing regular files named in `text`, in order of first mention, without repeats.
    static func files(in text: String) -> [String] {
        var found: [String] = []
        let range = NSRange(text.startIndex..., in: text)
        for match in pattern.matches(in: text, range: range) {
            guard let token = Range(match.range, in: text).map({ String(text[$0]) }),
                  let path = resolve(token), !found.contains(path) else { continue }
            found.append(path)
            if found.count == maxFiles { break }
        }
        return found
    }

    /// The one file a short single-line text points at: "~/a/brief.md", "cat /Users/me/a/brief.md".
    /// Nil for longer text that merely mentions a file.
    static func file(namedBy text: String) -> String? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.count <= 1024, !line.contains("\n") else { return nil }
        let files = files(in: line)
        guard files.count == 1 else { return nil }
        // Whatever surrounds the path is at most a command word or stray punctuation.
        let rest = pattern.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
        return rest.filter { !$0.isWhitespace }.count <= 12 ? files[0] : nil
    }

    /// The token as an existing file's path: `~` expanded, trailing punctuation dropped, and a home
    /// folder of another Mac ("/Users/other/work/…") read as this one's when only that exists.
    private static func resolve(_ token: String) -> String? {
        var path = (token as NSString).expandingTildeInPath
        while let last = path.last, ".:!?".contains(last) { path.removeLast() }
        if isFile(path) { return path }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count > 2, parts[0] == "Users" else { return nil }
        let here = NSHomeDirectory() + "/" + parts.dropFirst(2).joined(separator: "/")
        return isFile(here) ? here : nil
    }

    /// The file's start as text, or nil when it is not plain text: binary (a NUL byte, not UTF-8) or a type
    /// Quick Look draws better than its source (HTML, RTF, SVG, PDF).
    static func text(of path: String, maxBytes: Int) -> (string: String, truncated: Bool)? {
        let url = URL(fileURLWithPath: path)
        if let type = UTType(filenameExtension: url.pathExtension),
           [.html, .rtf, .svg, .pdf, .image].contains(where: type.conforms(to:)) { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard var data = try? handle.read(upToCount: maxBytes + 1) else { return nil }
        let truncated = data.count > maxBytes
        if truncated {
            data = data.prefix(maxBytes)
            // Cut at a line end, never inside a UTF-8 sequence.
            if let newline = data.lastIndex(of: 0x0A) { data = data.prefix(through: newline) }
        }
        guard !data.contains(0), let string = String(data: data, encoding: .utf8) else { return nil }
        return (string, truncated)
    }

    private static func isFile(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue
    }
}
