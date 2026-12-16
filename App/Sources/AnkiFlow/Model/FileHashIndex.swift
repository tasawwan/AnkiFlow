import Foundation

/// Remembers each PDF's SHA-256 against the file's size and modification date,
/// so an export only re-reads the lectures that actually changed.
///
/// The hash still decides everything it decided before -- media filenames,
/// content hashes, whether a note counts as changed. This only skips
/// *recomputing* it when the file on disk is the one that was hashed: same
/// path, same byte count, same modification date. Annotating in Notability
/// rewrites the file and moves the date, so an annotated lecture is always
/// re-hashed. Any doubt -- no date, no size, an unreadable index -- falls back
/// to hashing the file, never to trusting an old value.
///
/// Tiny on disk: one line per lecture, kept beside the slide cache in
/// ~/Library/Caches, which the system may clear. Losing it costs one slow
/// export, nothing more.
enum FileHashIndex {
    private struct Entry: Codable {
        var size: Int64
        var modified: Double
        var sha256: String
    }

    private static let lock = NSLock()
    private static var entries: [String: Entry]?
    private static var dirty = false

    private static var indexURL: URL {
        AppPaths.cacheDirectory.deletingLastPathComponent()
            .appendingPathComponent("pdf-hashes.json")
    }

    /// The file's SHA-256, from the index when the file is unchanged since it
    /// was last hashed, otherwise freshly computed and remembered.
    static func sha256(of url: URL) -> String {
        let path = url.standardizedFileURL.path
        guard let stamp = stamp(of: url) else {
            return LectureDocument.sha256OfFile(at: url)
        }

        lock.lock()
        loadIfNeeded()
        let known = entries?[path]
        lock.unlock()

        if let known, known.size == stamp.size, known.modified == stamp.modified,
           !known.sha256.isEmpty {
            return known.sha256
        }

        let sha = LectureDocument.sha256OfFile(at: url)
        guard !sha.isEmpty else { return sha }
        // Re-read the stamp: if the file changed while it was being hashed, the
        // hash may describe neither version, so it is used once and not kept.
        guard let after = self.stamp(of: url), after.size == stamp.size,
              after.modified == stamp.modified else { return sha }

        lock.lock()
        entries?[path] = Entry(size: stamp.size, modified: stamp.modified, sha256: sha)
        dirty = true
        lock.unlock()
        return sha
    }

    /// Writes the index if anything was added. Called once per export rather
    /// than once per file.
    static func save() {
        lock.lock()
        defer { lock.unlock() }
        guard dirty, let entries else { return }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if (try? data.write(to: indexURL, options: .atomic)) != nil {
            dirty = false
        }
    }

    // MARK: - Private

    private static func loadIfNeeded() {
        guard entries == nil else { return }
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    private static func stamp(of url: URL) -> (size: Int64, modified: Double)? {
        // A fresh URL each time: Foundation caches resource values on a URL
        // instance, and a cached date would defeat the re-check after hashing.
        let fresh = URL(fileURLWithPath: url.path)
        guard let values = try? fresh.resourceValues(forKeys: [.fileSizeKey,
                                                            .contentModificationDateKey]),
              let size = values.fileSize,
              let modified = values.contentModificationDate else { return nil }
        return (Int64(size), modified.timeIntervalSinceReferenceDate)
    }
}
