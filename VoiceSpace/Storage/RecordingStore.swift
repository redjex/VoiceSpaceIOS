import CryptoKit
import Foundation

struct Segment: Codable, Equatable, Sendable {
    var startMs: Int64
    var endMs: Int64
    var speaker: String = ""
    var text: String = ""
}

struct Recording: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var audioURL: URL?
    var status: String
    var ownerId: String
    var createdAt: Int64
    var updatedAt: Int64
    var durationMs: Int64
    var speakerCount: Int
    var segments: [Segment]

    init(
        id: String,
        title: String,
        audioURL: URL?,
        status: String = "awaiting_models",
        ownerId: String = "",
        createdAt: Int64,
        updatedAt: Int64? = nil,
        durationMs: Int64 = 0,
        speakerCount: Int = 0,
        segments: [Segment] = []
    ) {
        self.id = id
        self.title = title
        self.audioURL = audioURL
        self.status = status
        self.ownerId = ownerId
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.durationMs = durationMs
        self.speakerCount = speakerCount
        self.segments = segments
    }

    var hasAudio: Bool { audioURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    var hasCompleteText: Bool { !segments.isEmpty && (status == "completed" || status == "speaker_error") }
}

/// Private local audio and atomic transcript metadata. Never synced implicitly.
/// The JSON layout matches the Android app's RecordingStore.
final class RecordingStore: @unchecked Sendable {
    static let uuidPattern = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

    let directory: URL
    private let lock = NSLock()

    private struct Metadata: Codable {
        var id: String
        var title: String
        var audioFile: String?
        var status: String?
        var ownerId: String?
        var createdAt: Int64
        var updatedAt: Int64?
        var durationMs: Int64
        var speakerCount: Int?
        var segments: [Segment]?
    }

    init(root: URL? = nil) throws {
        let base = try root ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
        let recordingsRoot = base.appendingPathComponent("recordings", isDirectory: true)
        var directory = recordingsRoot.appendingPathComponent("local", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        self.directory = directory
        Self.migrateLegacy(root: recordingsRoot, target: directory)
        Self.migrateLegacy(root: base.appendingPathComponent("local-recordings", isDirectory: true), target: directory)
    }

    static func isValidUUID(_ id: String) -> Bool {
        id.range(of: uuidPattern, options: .regularExpression) != nil
    }

    static func migrateLegacy(root: URL, target: URL) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        let targetPath = target.standardizedFileURL.resolvingSymlinksInPath()
        for folder in folders {
            let isDir = (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isDir || folder.standardizedFileURL.resolvingSymlinksInPath() == targetPath { continue }
            if let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) {
                for file in files {
                    let isRegular = (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                    if !isRegular { continue }
                    let dest = target.appendingPathComponent(file.lastPathComponent)
                    if !fm.fileExists(atPath: dest.path) {
                        try? fm.moveItem(at: file, to: dest)
                    }
                }
            }
            if let remaining = try? fm.contentsOfDirectory(atPath: folder.path), remaining.isEmpty {
                try? fm.removeItem(at: folder)
            }
        }
    }

    func create(title: String, extension ext: String) -> Recording {
        let id = UUID().uuidString.lowercased()
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return Recording(id: id, title: title, audioURL: directory.appendingPathComponent(id + ext),
                         createdAt: now, updatedAt: now)
    }

    private func metadataURL(_ id: String) throws -> URL {
        guard Self.isValidUUID(id) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return directory.appendingPathComponent(id + ".json")
    }

    private func writeEntry(_ entry: Recording) throws {
        let metadata = Metadata(
            id: entry.id,
            title: entry.title,
            audioFile: entry.audioURL?.lastPathComponent ?? "",
            status: entry.status,
            ownerId: entry.ownerId,
            createdAt: entry.createdAt,
            updatedAt: max(entry.updatedAt, entry.createdAt),
            durationMs: entry.durationMs,
            speakerCount: entry.speakerCount,
            segments: entry.segments
        )
        try JSONEncoder().encode(metadata).write(
            to: try metadataURL(entry.id),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    private func readEntry(_ file: URL) -> Recording? {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONDecoder().decode(Metadata.self, from: data) else { return nil }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let audioURL: URL?
        let audioName = json.audioFile ?? ""
        if !audioName.isEmpty {
            let audio = directory.appendingPathComponent(audioName)
            var isDir: ObjCBool = false
            guard audio.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent() == root,
                  FileManager.default.fileExists(atPath: audio.path, isDirectory: &isDir),
                  !isDir.boolValue else { return nil }
            audioURL = audio
        } else {
            audioURL = nil
        }
        let segments = json.segments ?? []
        if audioURL == nil && segments.isEmpty { return nil }
        return Recording(
            id: json.id,
            title: json.title,
            audioURL: audioURL,
            status: json.status ?? "awaiting_models",
            ownerId: json.ownerId ?? "",
            createdAt: json.createdAt,
            updatedAt: json.updatedAt ?? json.createdAt,
            durationMs: json.durationMs,
            speakerCount: json.speakerCount ?? 0,
            segments: segments
        )
    }

    func save(_ entry: Recording) throws {
        lock.lock(); defer { lock.unlock() }
        var copy = entry
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        copy.updatedAt = max(copy.updatedAt, max(copy.createdAt, now))
        try writeEntry(copy)
    }

    func claimOwner(id: String, ownerId: String) {
        guard Self.isValidUUID(id), !ownerId.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        guard let meta = try? metadataURL(id), FileManager.default.fileExists(atPath: meta.path) else { return }
        guard var existing = readEntry(meta), existing.ownerId.isEmpty else { return }
        existing.ownerId = ownerId
        try? writeEntry(existing)
    }

    @discardableResult
    func saveSynced(_ remote: Recording) throws -> Bool {
        guard Self.isValidUUID(remote.id) else { return false }
        lock.lock(); defer { lock.unlock() }
        let meta = try metadataURL(remote.id)
        var merged = remote
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: meta.path, isDirectory: &isDir), !isDir.boolValue {
            guard let existing = readEntry(meta) else { return false }
            if existing.status == "recording" || existing.status == "processing" { return false }
            if existing.updatedAt >= merged.updatedAt { return false }
            if let localAudio = existing.audioURL { merged.audioURL = localAudio }
        }
        if merged.audioURL == nil && merged.segments.isEmpty { return false }
        try writeEntry(merged)
        return true
    }

    func list() -> [Recording] {
        lock.lock(); defer { lock.unlock() }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var entries: [Recording] = []
        for file in files where file.pathExtension == "json" {
            // One damaged record must not hide the remaining files.
            if let entry = readEntry(file) { entries.append(entry) }
        }
        return entries.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    func recoverInterrupted() -> [Recording] {
        var entries = list()
        for index in entries.indices where entries[index].status == "recording" || entries[index].status == "processing" {
            var entry = entries[index]
            do {
                if entry.status == "recording", let url = entry.audioURL {
                    entry.durationMs = try PcmRecorder.recover(url)
                }
                entry.status = entry.durationMs > 0 ? "saved" : "failed"
                try save(entry)
                entries[index] = entry
            } catch { /* Retain audio and metadata for a later recovery attempt. */ }
        }
        return entries
    }
}

enum Hex {
    static func encode<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
    static func sha256(_ data: Data) -> String { encode(SHA256.hash(data: data)) }
}
