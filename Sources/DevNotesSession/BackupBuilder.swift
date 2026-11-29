import DevNotesCore
import Foundation

/// A built archive: the bytes, plus the name they should be saved under. Returned as a pair so the
/// zip and the folder inside it can't drift apart — both come from the one name stamped when the
/// backup was built, not from two separate reads of the clock.
public struct NoteBackup: Sendable {
    /// `DevNotes-Backup-<DTG>`, without the `.zip` extension.
    public let name: String
    public let data: Data
}

/// Why a backup couldn't be built, surfaced verbatim in the Settings alert.
public enum BackupError: LocalizedError, Equatable {
    /// No on-disk notes directory (an in-memory repository in tests/previews).
    case noNotesDirectory
    /// A note couldn't be copied into the staging folder the archive is built from.
    case staging(String)
    case coordination(String)

    public var errorDescription: String? {
        switch self {
        case .noNotesDirectory:
            return "There's no notes folder on this device to back up."
        case .staging(let detail):
            return "The notes couldn't be gathered for the backup: \(detail)"
        case .coordination(let detail):
            return "The notes folder couldn't be archived: \(detail)"
        }
    }
}

/// Builds the backup zip. All of the file work — copying every note, the coordinated zip read —
/// runs OFF the main actor (it used to run on it and froze the window for a large library).
///
/// The notes directory is not zipped in place. Each note is first staged into a temporary folder
/// **named after the archive**, under its *title* rather than its on-disk `<UUID>.md` name, so that
/// unzipping `DevNotes-Backup-20260805-155658.zip` yields a `DevNotes-Backup-20260805-155658` folder
/// of readable file names. A `_manifest.txt` maps every archived name back to the file it came from.
/// That staged folder is what the `NSFileCoordinator` `.forUploading` read turns into a zip.
public enum BackupBuilder {
    public static func name(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "DevNotes-Backup-\(formatter.string(from: date))"
    }

    public static func build(directory: URL, notes: [NoteSummary], date: Date = Date()) async throws -> NoteBackup {
        try await Task.detached(priority: .userInitiated) {
            try buildSynchronously(directory: directory, notes: notes, date: date)
        }.value
    }

    private static func buildSynchronously(directory: URL, notes: [NoteSummary], date: Date) throws -> NoteBackup {
        let name = name(for: date)
        let entries = BackupNaming.entries(for: notes)
        let fileManager = FileManager.default
        let staging = fileManager.temporaryDirectory
            .appendingPathComponent("DevNotesBackup-\(UUID().uuidString)", isDirectory: true)
        let root = staging.appendingPathComponent(name, isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }

        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            for entry in entries {
                let source = directory.appendingPathComponent((entry.id as NSString).lastPathComponent)
                try fileManager.copyItem(at: source, to: root.appendingPathComponent(entry.fileName))
            }
            let manifest = BackupNaming.manifest(
                for: entries,
                archiveName: name,
                created: date.formatted(date: .abbreviated, time: .standard)
            )
            try manifest.write(to: root.appendingPathComponent("_manifest.txt"), atomically: true, encoding: .utf8)
        } catch {
            throw BackupError.staging(error.localizedDescription)
        }
        return NoteBackup(name: name, data: try zip(root))
    }

    /// Materialises `directory` as a zip via the `NSFileCoordinator` `.forUploading` read. The
    /// archive's single root entry is the directory's own name, which is why the staged folder is
    /// named after the backup.
    private static func zip(_ directory: URL) throws -> Data {
        var data: Data?
        var readError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: .forUploading, error: &coordinationError) { zippedURL in
            do { data = try Data(contentsOf: zippedURL) } catch { readError = error }
        }
        if let coordinationError { throw BackupError.coordination(coordinationError.localizedDescription) }
        if let readError { throw BackupError.coordination(readError.localizedDescription) }
        guard let data else { throw BackupError.coordination("The archive could not be read.") }
        return data
    }
}
