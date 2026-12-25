import BrowserCore
import Foundation
import Observation

/// The settings in use, saved as they change: each by itself, so that two
/// devices changing different ones both have their way.
@Observable
public final class Preferences {
    public static let shared = Preferences()

    public var settings: Settings {
        get { saved }
        set { save(newValue) }
    }

    private var saved: Settings

    /// The picture someone chose for blank tabs, in the store's own folder.
    public private(set) var newTabImage: URL?
    /// Bumped when another picture is chosen, here or on another device.
    public private(set) var newTabImageVersion = 0

    /// Counts what's changed here, so that a reading from before a change
    /// doesn't undo it.
    @ObservationIgnored private var changes = 0

    private init() {
        let first = Records.shared.first
        saved = Settings(first.settings)
        newTabImage = first.newTabImage.map { URL(filePath: $0) }
    }

    private func save(_ new: Settings) {
        var new = new
        new.whitelist = Whitelist.normalise(new.whitelist)
        let old = saved
        guard new != old else { return }
        let before = old.fields, changed = new.fields.filter { before[$0.key] != $0.value }.map { Named(name: $0.key, value: $0.value) }
        changes += 1
        Records.shared.write { try await $0.setSettings(changed: changed) }
        take(new)
    }

    private func take(_ new: Settings) {
        let old = saved
        saved = new
        // A domain taken off the whitelist leaves nothing behind.
        for gone in Set(old.whitelist).subtracting(new.whitelist) {
            Task { await Identity.forget(whitelisted: gone) }
            if !History.shared.knows(host: gone) { Favicons.shared.forget(host: gone) }
        }
        if new.filterLists != old.filterLists { Blocker.shared.refresh(force: true) }
    }

    /// A picture for blank tabs, or Browser's own again with nil.
    public func setNewTabImage(_ picture: Data?) {
        changes += 1
        Records.shared.write { [weak self] core in
            try await core.setNewTabImage(bytes: picture)
            let file = try await core.newTabImage()
            await self?.take(image: file)
        }
    }

    private func take(image file: String?) {
        let file = file.map { URL(filePath: $0) }
        guard file != newTabImage else { return }
        newTabImage = file
        newTabImageVersion += 1
    }

    /// The picture blank tabs show now: the chosen one, else Browser's own.
    public var newTabImageInUse: URL? {
        newTabImage ?? Bundle.main.url(forResource: "morning", withExtension: "webp")
    }

    /// Another device changed something, or this one did and hears of it.
    func readAgain() {
        let asked = changes
        Records.shared.write { [weak self] core in
            let settings = Settings(try await core.settings()), image = try await core.newTabImage()
            await self?.take(settings, image, asked: asked)
        }
    }

    private func take(_ settings: Settings, _ image: String?, asked: Int) {
        guard asked == changes else { return }
        if settings != saved { take(settings) }
        take(image: image)
    }
}

nonisolated extension Settings {
    /// Each setting as JSON, by name.
    var fields: [String: String] {
        guard let data = try? JSONEncoder.stable.encode(self),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object.compactMapValues { value in
            (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    /// One that can't be read, or that this version doesn't know, is left out.
    init(_ fields: [Named]) {
        var object: [String: Any] = [:]
        for field in fields {
            if let value = try? JSONSerialization.jsonObject(with: Data(field.value.utf8), options: .fragmentsAllowed) { object[field.name] = value }
        }
        let read = (try? JSONSerialization.data(withJSONObject: object)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        self = read ?? Settings()
    }
}
