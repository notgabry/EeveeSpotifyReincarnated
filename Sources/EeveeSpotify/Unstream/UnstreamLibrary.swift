import Foundation

// Songs saved from an unstream server.
//
// The audio goes into the app's Documents folder: that is the folder Spotify's
// own "Local audio files" feature reads (Files › On My iPhone › Spotify), so a
// saved song shows up in Your Library › Local Files and plays without a
// connection. The index that remembers which Spotify track each file belongs
// to lives in Application Support, out of that folder.
//
// Foundation only, so it can be compiled into a plain swiftc test binary.

final class UnstreamLibrary {
    struct Entry: Codable, Equatable {
        /// Spotify track id (22 characters), or "meta:<artist - title>" when
        /// the song was saved without one.
        let key: String
        let title: String
        let artists: [String]
        let album: String
        let fileName: String
        let quality: String
        let savedAt: Date
        let bytes: Int64
    }

    static let shared = UnstreamLibrary(
        audioDirectory: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
        indexURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EeveeSpotify/unstream-library.json")
    )

    let audioDirectory: URL
    let indexURL: URL
    private let lock = NSLock()
    private var entries: [String: Entry]

    init(audioDirectory: URL, indexURL: URL) {
        self.audioDirectory = audioDirectory
        self.indexURL = indexURL
        if let data = try? Data(contentsOf: indexURL),
           let list = try? Self.decoder.decode([Entry].self, from: data) {
            entries = Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { _, newer in newer })
        } else {
            entries = [:]
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    // MARK: - Keys and names

    /// The key a song is remembered by: its Spotify id when known.
    static func key(trackId: String?, title: String, artists: [String]) -> String {
        if let trackId, isSpotifyTrackId(trackId) { return trackId }
        let artist = artists.filter { !$0.isEmpty }.joined(separator: ", ")
        let text = "\(artist) - \(title)".lowercased()
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return "meta:" + text
    }

    static func isSpotifyTrackId(_ id: String) -> Bool {
        id.count == 22 && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }

    /// "spotify:track:<id>" -> "<id>"
    static func trackId(fromURI uri: String) -> String? {
        guard uri.hasPrefix("spotify:track:") else { return nil }
        let id = String(uri.dropFirst("spotify:track:".count))
        return isSpotifyTrackId(id) ? id : nil
    }

    /// "Artist A, Artist B - Title.mp3", safe for every file system the
    /// Files app can copy to.
    static func fileName(title: String, artists: [String], ext: String) -> String {
        let artist = artists.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var base: String
        switch (artist.isEmpty, cleanTitle.isEmpty) {
        case (false, false): base = "\(artist) - \(cleanTitle)"
        case (true, false): base = cleanTitle
        case (false, true): base = artist
        case (true, true): base = "Unknown"
        }
        base = sanitize(base)
        if base.isEmpty { base = "Unknown" }
        // Most file systems stop at 255 bytes; leave room for " (12)" and the extension.
        while base.utf8.count > 180 { base.removeLast() }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if base.isEmpty { base = "Unknown" }
        let cleanExt = sanitize(ext).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleanExt.isEmpty ? base : "\(base).\(cleanExt)"
    }

    private static func sanitize(_ text: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            scalars.append(forbidden.contains(scalar) ? "_" : scalar)
        }
        var result = String(scalars)
        // A leading dot hides the file in Files; collapse runs of spaces.
        while result.hasPrefix(".") { result.removeFirst() }
        while result.contains("  ") { result = result.replacingOccurrences(of: "  ", with: " ") }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// The extension the server gave the file: from its suggested name, else from the job.
    static func fileExtension(suggestedName: String?, reported: String?) -> String {
        let allowed: Set<String> = ["mp3", "m4a", "aac", "opus", "ogg", "flac", "wav", "webm", "mp4"]
        if let name = suggestedName, let ext = name.split(separator: ".").last.map(String.init)?.lowercased(),
           name.contains("."), allowed.contains(ext) {
            return ext
        }
        if let reported = reported?.lowercased(), allowed.contains(reported) { return reported }
        return "mp3"
    }

    /// A name not yet used in `directory`: "Name.mp3", "Name (2).mp3", ...
    static func uniqueFileName(_ name: String, in directory: URL, fileManager: FileManager = .default) -> String {
        guard fileManager.fileExists(atPath: directory.appendingPathComponent(name).path) else { return name }
        let ns = name as NSString
        let base = ns.deletingPathExtension
        let ext = ns.pathExtension
        var index = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            if !fileManager.fileExists(atPath: directory.appendingPathComponent(candidate).path) { return candidate }
            index += 1
        }
    }

    // MARK: - Index

    func entry(for key: String) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        return entries[key]
    }

    /// Saved and still on disk: a file the person deleted in Files is not "saved".
    func isSaved(_ key: String) -> Bool {
        guard let entry = entry(for: key) else { return false }
        return FileManager.default.fileExists(atPath: fileURL(for: entry).path)
    }

    func fileURL(for entry: Entry) -> URL {
        audioDirectory.appendingPathComponent(entry.fileName)
    }

    var allEntries: [Entry] {
        lock.lock(); defer { lock.unlock() }
        return entries.values.sorted { $0.savedAt > $1.savedAt }
    }

    var totalBytes: Int64 {
        lock.lock(); defer { lock.unlock() }
        return entries.values.reduce(0) { $0 + $1.bytes }
    }

    /// Moves a finished download into the audio folder and remembers it.
    /// Replaces an earlier file for the same key.
    @discardableResult
    func store(downloadedFile: URL, key: String, title: String, artists: [String], album: String,
               ext: String, quality: String, now: Date = Date()) throws -> Entry {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        if let old = entry(for: key) {
            try? fileManager.removeItem(at: fileURL(for: old))
        }
        let name = Self.uniqueFileName(Self.fileName(title: title, artists: artists, ext: ext), in: audioDirectory)
        let destination = audioDirectory.appendingPathComponent(name)
        try fileManager.moveItem(at: downloadedFile, to: destination)
        let size = ((try? fileManager.attributesOfItem(atPath: destination.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let entry = Entry(key: key, title: title, artists: artists, album: album, fileName: name,
                          quality: quality, savedAt: now, bytes: size)
        lock.lock()
        entries[key] = entry
        lock.unlock()
        persist()
        return entry
    }

    func remove(_ key: String) {
        lock.lock()
        let removed = entries.removeValue(forKey: key)
        lock.unlock()
        if let removed { try? FileManager.default.removeItem(at: fileURL(for: removed)) }
        persist()
    }

    /// Deletes every file this feature saved, and only those.
    func removeAll() {
        lock.lock()
        let removed = Array(entries.values)
        entries.removeAll()
        lock.unlock()
        for entry in removed { try? FileManager.default.removeItem(at: fileURL(for: entry)) }
        persist()
    }

    /// Forgets songs whose file was deleted from the Files app.
    @discardableResult
    func pruneMissingFiles() -> Int {
        lock.lock()
        let missing = entries.values.filter { !FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
        for entry in missing { entries.removeValue(forKey: entry.key) }
        lock.unlock()
        if !missing.isEmpty { persist() }
        return missing.count
    }

    private func persist() {
        lock.lock()
        let list = entries.values.sorted { $0.key < $1.key }
        lock.unlock()
        do {
            try FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.encoder.encode(list).write(to: indexURL, options: .atomic)
        } catch {
            // Nothing to show: the files are saved, only the index is behind.
        }
    }
}
