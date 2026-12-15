import AppKit
import Foundation
import KikuCore

/// Watches a folder and transcribes audio and video files that appear in it, for example
/// recordings Audio Hijack saves there, or files you download from Plaud.
///
/// Every few seconds it looks at the files directly inside the folder. A file is taken once its
/// size has stopped changing and it hasn't been touched for a few seconds (so recordings in
/// progress and downloads are left alone). It's moved into the "Transcribed" subfolder first, so
/// it's never picked up twice and the transcript can keep playing it, then queued like a dropped file.
@MainActor
final class WatchFolder: ObservableObject {
    static let shared = WatchFolder()

    static let enabledKey = "watchFolderEnabled"
    static let pathKey = "watchFolderPath"
    /// UUID string of the kiku folder new recordings are filed into ("" = Unfiled).
    static let filingKey = "watchFolderFiling"

    static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/kiku Inbox", isDirectory: true).path
    }

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var folderURL: URL {
        let path = UserDefaults.standard.string(forKey: pathKey).flatMap { $0.isEmpty ? nil : $0 } ?? defaultPath
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// Shown in Settings when something's wrong (folder missing, no permission…).
    @Published private(set) var problem: String?

    private weak var model: AppModel?
    private var loop: Task<Void, Never>?
    /// Sizes seen in the previous scan, by file name.
    private var lastSizes: [String: Int64] = [:]
    private var lastFolder: URL?

    func start(model: AppModel) {
        self.model = model
        guard loop == nil else { return }
        AppLog.info("watch", "watch folder \(Self.enabled ? "on" : "off")")
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.scan()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    /// Create the folder (and its Transcribed subfolder) and show it in Finder.
    func reveal() {
        let url = Self.folderURL
        try? FileManager.default.createDirectory(
            at: url.appendingPathComponent(WatchFolderRules.doneFolderName), withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    private func scan() {
        guard Self.enabled, let model else {
            lastSizes = [:]
            problem = nil
            return
        }
        let fm = FileManager.default
        let folder = Self.folderURL
        if folder != lastFolder {
            lastSizes = [:]
            lastFolder = folder
        }
        let done = folder.appendingPathComponent(WatchFolderRules.doneFolderName, isDirectory: true)
        do {
            try fm.createDirectory(at: done, withIntermediateDirectories: true)
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            let urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            var entries: [WatchFolderRules.Entry] = []
            for url in urls {
                let values = try? url.resourceValues(forKeys: Set(keys))
                guard values?.isRegularFile == true else { continue }
                entries.append(.init(
                    name: url.lastPathComponent,
                    size: Int64(values?.fileSize ?? 0),
                    modified: values?.contentModificationDate ?? Date()))
            }
            let ready = WatchFolderRules.ready(
                previous: lastSizes, current: entries, extensions: AppModel.supportedExtensions)
            lastSizes = Dictionary(entries.map { ($0.name, $0.size) }, uniquingKeysWith: { a, _ in a })
            if problem != nil { problem = nil }
            guard !ready.isEmpty else { return }

            var taken: [URL] = []
            let existing = Set((try? fm.contentsOfDirectory(atPath: done.path)) ?? [])
            var names = existing
            for name in ready {
                let target = done.appendingPathComponent(WatchFolderRules.uniqueName(name, existing: names))
                do {
                    try fm.moveItem(at: folder.appendingPathComponent(name), to: target)
                    names.insert(target.lastPathComponent)
                    taken.append(target)
                    lastSizes[name] = nil
                } catch {
                    AppLog.warn("watch", "couldn't move a new file into Transcribed: \(error.localizedDescription)")
                }
            }
            guard !taken.isEmpty else { return }
            AppLog.info("watch", "queued \(taken.count) new file(s) from the watch folder")
            model.enqueue(taken, filingInto: filingFolder(model), select: false, automatic: true)
        } catch {
            let message = "Can't read \(folder.path): \(error.localizedDescription)"
            if problem != message {
                problem = message
                AppLog.warn("watch", message)
            }
        }
    }

    private func filingFolder(_ model: AppModel) -> UUID? {
        guard let raw = UserDefaults.standard.string(forKey: Self.filingKey), let id = UUID(uuidString: raw),
              model.store.folder(id) != nil
        else { return nil }
        return id
    }
}
