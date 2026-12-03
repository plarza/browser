import Foundation

/// Where Browser keeps the little it keeps: one folder of small JSON files,
/// with history.db, the compiled rules and the icons beside them.
nonisolated public enum Store {
    public static let directory: URL = {
        #if DEBUG
        // Debug builds only: `-browserStore <folder>` keeps a test instance out
        // of the tabs, history and settings of the Browser someone is using.
        if let path = UserDefaults.standard.string(forKey: "browserStore") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "Browser", directoryHint: .isDirectory)
    }()

    /// How a file is written: whole or not at all, and on iPhone and iPad locked while the device is. macOS
    /// refuses a write asked for that protection (it can't make the temporary file), so on a Mac it's atomic
    /// alone: with it, nothing written this way was ever saved there.
    public static let writing: Data.WritingOptions = {
        #if os(iOS)
        [.atomic, .completeFileProtection]
        #else
        [.atomic]
        #endif
    }()

    /// The file or folder called `name`, in a directory that exists.
    public static func url(_ name: String) -> URL {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: name)
    }

    /// False only when the file is there and can't be read, as a protected
    /// file can't while the device is locked.
    static func isReadable(_ name: String) -> Bool {
        let file = url(name)
        return !FileManager.default.fileExists(atPath: file.path) || (try? Data(contentsOf: file)) != nil
    }

    static func read<Value: Decodable>(_ type: Value.Type = Value.self, _ name: String) -> Value? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func write(_ value: some Encodable, _ name: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url(name), options: writing)
    }
}
