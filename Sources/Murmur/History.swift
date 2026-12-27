import Foundation

/// Every dictation as plain text, one file per month, readable only by this user.
///
///     2026-12-25 14:03:22 · Notes
///     What was said.
///
struct History {
    struct Entry: Equatable {
        let heading: String // date, time and app
        let text: String
    }

    static let standard = History(folder: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Murmur/History"))

    let folder: URL

    func add(_ text: String, app: String?, date: Date = Date()) throws {
        try createFolder()
        let file = folder.appendingPathComponent(Self.format("yyyy-MM", date) + ".txt")
        if !FileManager.default.fileExists(atPath: file.path) {
            guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
        }
        // One line each, so that a blank line always separates entries.
        func line(_ s: String) -> String { s.split(whereSeparator: \.isNewline).joined(separator: " ") }
        let heading = [Self.format("yyyy-MM-dd HH:mm:ss", date), app.map(line)].compactMap { $0 }.joined(separator: " · ")
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\(heading)\n\(line(text))\n\n".utf8))
    }

    /// Newest first.
    func recent(_ limit: Int) -> [Entry] {
        var entries: [Entry] = []
        for file in files().reversed() where entries.count < limit {
            guard let content = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for block in content.components(separatedBy: "\n\n").reversed() where entries.count < limit {
                let lines = block.split(separator: "\n", maxSplits: 1).map(String.init)
                if lines.count == 2 { entries.append(Entry(heading: lines[0], text: lines[1])) }
            }
        }
        return entries
    }

    /// Deletes the monthly files and nothing else in the folder.
    func clear() throws {
        for file in files() { try FileManager.default.removeItem(at: file) }
    }

    func createFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    private func files() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.range(of: #"^\d{4}-\d{2}\.txt$"#, options: .regularExpression) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func format(_ pattern: String, _ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
