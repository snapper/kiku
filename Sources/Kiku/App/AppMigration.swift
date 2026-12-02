import Foundation
import KikuCore

/// One-time move from SpeakerScribe (this app's earlier name) to kiku.
///
/// - Settings: macOS keeps preferences per app identity, so the old app's settings (model,
///   speaker options, custom vocabulary, Markdown copies) are copied across.
/// - Library: ~/Library/Application Support/SpeakerScribe → …/kiku.
/// - Markdown copies: ~/Documents/SpeakerScribe → ~/Documents/kiku, only if they were in the
///   old default location (a folder the user chose stays where it is).
///
/// Nothing is merged or overwritten: if kiku already has data, the old copy is left alone.
enum AppMigration {
    private static let doneKey = "migratedFromSpeakerScribe"
    /// The old bundle identifier, and the process name used when it ran via `swift run`.
    private static let legacyDefaultsDomains = ["app.speakerscribe.SpeakerScribe", "SpeakerScribe"]
    private static let settingKeys = [
        "asrModel", "speakerCount", "clusteringThreshold", "globalVocabulary",
        "vocabularyIncludesSpeakerNames", "markdownMirrorEnabled", "markdownMirrorPath",
    ]

    static func runIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }

        // 1. Settings.
        for domain in legacyDefaultsDomains {
            guard let old = defaults.persistentDomain(forName: domain) else { continue }
            for key in settingKeys where defaults.object(forKey: key) == nil {
                if let value = old[key] { defaults.set(value, forKey: key) }
            }
        }

        // 2. Transcript library (not when an explicit location is set via KIKU_LIBRARY).
        if LibraryPaths.overrideRoot == nil {
            do {
                if try LibraryMigration.moveDirectoryIfNeeded(from: LibraryPaths.legacyRoot, to: LibraryPaths.root) {
                    NSLog("kiku: moved library from \(LibraryPaths.legacyRoot.path)")
                }
            } catch {
                NSLog("kiku: could not move library from \(LibraryPaths.legacyRoot.path): \(error)")
            }
        }

        // 3. Markdown copies, only from the old default location.
        if defaults.string(forKey: "markdownMirrorPath") == LibraryPaths.legacyMarkdownDirectory.path {
            defaults.removeObject(forKey: "markdownMirrorPath")  // use the new default instead
        }
        if defaults.string(forKey: "markdownMirrorPath") == nil {
            do {
                try LibraryMigration.moveDirectoryIfNeeded(
                    from: LibraryPaths.legacyMarkdownDirectory, to: LibraryPaths.defaultMarkdownDirectory)
            } catch {
                NSLog("kiku: could not move Markdown copies: \(error)")
            }
        }
    }
}
