import CryptoKit
import Foundation

struct Segment: Codable, Equatable {
    var startMs: Int64
    var endMs: Int64
    var speaker: String = ""
    var text: String = ""
}

struct Recording: Identifiable, Equatable {
    var id: String
    var title: String
    var audioURL: URL
    var status = "awaiting_models"
    var createdAt: Int64
    var durationMs: Int64 = 0
    var speakerCount = 0
    var segments: [Segment] = []

    var hasCompleteText: Bool { !segments.isEmpty && (status == "completed" || status == "speaker_error") }
}

/// Private, per-account audio and atomic transcript metadata. Never synced implicitly.
/// The JSON layout matches the Android app's RecordingStore.
final class RecordingStore {
    let directory: URL
    private let lock = NSLock()

    private struct Metadata: Codable {
        var id: String
        var title: String
        var audioFile: String
        var status: String?
        var createdAt: Int64
        var durationMs: Int64
        var speakerCount: Int?
        var segments: [Segment]?
    }

    init(owner: String, local: Bool, root: URL? = nil) throws {
        let base = try root ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
        var directory = base.appendingPathComponent(local ? "local-recordings" : "recordings", isDirectory: true)
            .appendingPathComponent(Hex.sha256(Data(owner.utf8)), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        self.directory = directory
    }

    func create(title: String, extension ext: String) -> Recording {
        let id = UUID().uuidString.lowercased()
        return Recording(id: id, title: title, audioURL: directory.appendingPathComponent(id + ext),
                         createdAt: Int64(Date().timeIntervalSince1970 * 1000))
    }

    private func metadataURL(_ id: String) throws -> URL {
        guard id.range(of: "^[a-f0-9-]{36}$", options: .regularExpression) != nil else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return directory.appendingPathComponent(id + ".json")
    }

    func save(_ entry: Recording) throws {
        lock.lock(); defer { lock.unlock() }
        let metadata = Metadata(id: entry.id, title: entry.title, audioFile: entry.audioURL.lastPathComponent,
                                status: entry.status, createdAt: entry.createdAt, durationMs: entry.durationMs,
                                speakerCount: entry.speakerCount, segments: entry.segments)
        try JSONEncoder().encode(metadata).write(to: metadataURL(entry.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func list() -> [Recording] {
        lock.lock(); defer { lock.unlock() }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        var entries: [Recording] = []
        for file in files where file.pathExtension == "json" {
            // One damaged record must not hide the remaining files.
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONDecoder().decode(Metadata.self, from: data) else { continue }
            let audio = directory.appendingPathComponent(json.audioFile)
            guard audio.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent() == root,
                  FileManager.default.fileExists(atPath: audio.path) else { continue }
            entries.append(Recording(id: json.id, title: json.title, audioURL: audio,
                                     status: json.status ?? "awaiting_models", createdAt: json.createdAt,
                                     durationMs: json.durationMs, speakerCount: json.speakerCount ?? 0,
                                     segments: json.segments ?? []))
        }
        return entries.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    func recoverInterrupted() -> [Recording] {
        var entries = list()
        for index in entries.indices where entries[index].status == "recording" || entries[index].status == "processing" {
            var entry = entries[index]
            do {
                if entry.status == "recording" { entry.durationMs = try PcmRecorder.recover(entry.audioURL) }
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
