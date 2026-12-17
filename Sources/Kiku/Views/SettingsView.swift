import AppKit
import SwiftUI
import KikuCore

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: TranscriptStore
    @State private var copied: String?
    @AppStorage("recogniseVoices") private var recogniseVoices = true
    @AppStorage(TopicFilter.hiddenKey) private var hiddenTopicsText = ""
    @AppStorage(TopicFilter.renamesKey) private var topicRenamesText = ""
    @AppStorage(DemoCopy.replacementsKey) private var demoReplacementsText = ""
    @AppStorage(ChatPreparer.enabledKey) private var prepareChatNotes = true
    @AppStorage(WatchFolder.enabledKey) private var watchFolderEnabled = false
    @AppStorage(WatchFolder.pathKey) private var watchFolderPath = ""
    @AppStorage(WatchFolder.filingKey) private var watchFolderFiling = ""
    @ObservedObject private var watchFolder = WatchFolder.shared
    @ObservedObject private var live = LiveActivityMonitor.shared
    @AppStorage(LiveActivityMonitor.enabledKey) private var streamingSafe = true
    @AppStorage(LiveActivityMonitor.micCameraKey) private var holdForMicCamera = true
    @AppStorage(LiveActivityMonitor.gpuKey) private var holdForGPU = true
    @AppStorage(LiveActivityMonitor.heatKey) private var holdForHeat = true
    @AppStorage(LiveActivityMonitor.keepOffGPUKey) private var keepOffGPU = true
    // Observed so the ignored list below refreshes when Ignore/Remove change it.
    @AppStorage(LiveActivityMonitor.ignoredAppsKey) private var ignoredAppsText = ""

    var body: some View {
        Form {
            Section("Transcription") {
                Picker("Speech model", selection: $model.asrModel) {
                    ForEach(ASRModelChoice.allCases) { choice in
                        Text(choice.label + (choice.isSupported ? "" : " (needs macOS 15)"))
                            .tag(choice)
                            .selectionDisabled(!choice.isSupported)
                    }
                }
                Text(model.asrModel.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Models download once from Hugging Face on first use, then run offline on the Neural Engine.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Streaming-safe mode") {
                Toggle("Hold automatic work while I'm live", isOn: $streamingSafe)
                Group {
                    Toggle("When a microphone or camera is in use", isOn: $holdForMicCamera)
                    Toggle("When the GPU is busy", isOn: $holdForGPU)
                    Toggle("When the Mac is hot or in Low Power Mode", isOn: $holdForHeat)
                }
                .disabled(!streamingSafe)
                .padding(.leading, 16)
                Toggle("Keep speaker separation off the GPU", isOn: $keepOffGPU)
                if ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 14 {
                    Text("On macOS 14 speaker separation may still use the GPU, to avoid a Core ML bug Apple fixed in macOS 15.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Label(
                    streamingSafe
                        ? (live.shouldHold ? "Holding automatic work: \(live.summary)" : "Running normally")
                        : "Off",
                    systemImage: live.shouldHold && streamingSafe ? "pause.circle" : "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(live.shouldHold && streamingSafe ? .orange : .secondary)
                if streamingSafe, let app = live.microphoneApp {
                    HStack {
                        Text("Not a sign you're live?")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Ignore \(LiveActivityMonitor.friendlyName(app))") { live.ignore(app: app) }
                            .help("Stop counting \(app) as being live. Calls you make there will no longer pause kiku either.")
                    }
                }
                let ignored = ignoredAppsText.isEmpty ? [] : LiveActivityMonitor.userIgnoredApps
                if !ignored.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Microphone use ignored for:").font(.caption).foregroundStyle(.secondary)
                        ForEach(ignored, id: \.self) { app in
                            HStack {
                                Text(LiveActivityMonitor.friendlyName(app)).font(.callout)
                                Spacer()
                                Button("Remove") { live.unignore(app: app) }
                            }
                        }
                    }
                }
                if let gpu = live.gpuPercent {
                    Text("GPU use now: \(gpu)%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text("While you're on a call, streaming or recording, kiku waits to transcribe watch-folder files and to prepare chat notes, then catches up when you're done. Files you add yourself, chat and AI coaching still run when you ask. With this on, transcription also runs at a lower priority so live audio and video always come first. Speech recognition always uses the Neural Engine, not the GPU; the last switch keeps speaker separation there too, leaving the GPU to OBS and other video apps.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Watch folder") {
                Toggle("Transcribe new files that appear in a folder", isOn: $watchFolderEnabled)
                HStack {
                    Text(watchFolderPath.isEmpty ? WatchFolder.defaultPath : watchFolderPath)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Choose…", action: chooseWatchFolder)
                    Button("Show in Finder") { WatchFolder.shared.reveal() }
                }
                Picker("File new recordings into", selection: $watchFolderFiling) {
                    Text("Unfiled").tag("")
                    ForEach(store.folders) { f in Text(f.name).tag(f.id.uuidString) }
                }
                if let problem = watchFolder.problem, watchFolderEnabled {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("While kiku is open, audio and video files saved into this folder are transcribed automatically, then moved into its “Transcribed” subfolder (keep them there: transcripts play from them). Files still being recorded or downloaded are left until they're finished. Point Audio Hijack's output here, or save Plaud downloads here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Custom vocabulary") {
                Text("Names, companies and jargon the recogniser should get right. One term per line; optionally list what it mishears after “=”. Folders can add their own terms (folder view → Vocabulary).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $model.globalVocabulary)
                    .font(.body.monospaced())
                    .frame(minHeight: 90)
                    .overlay(alignment: .topLeading) {
                        if model.globalVocabulary.isEmpty {
                            Text("Tincrane = tin crane, tin-crane\nKubernetes\nPyTorch")
                                .font(.body.monospaced())
                                .foregroundStyle(.tertiary)
                                .padding(.top, 1)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel("Custom vocabulary terms")
                let short = Vocabulary.tooShort(Vocabulary.parse(model.globalVocabulary))
                if !short.isEmpty {
                    Label("Ignored (need at least \(Vocabulary.minimumTermLength) characters): \(short.joined(separator: ", "))",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Toggle("Also boost names I've given speakers", isOn: $model.vocabularyIncludesSpeakerNames)
                Text("Applies to new transcriptions. To update an existing one, use Share → Re-transcribe. The first use downloads a ~100 MB helper model.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("You") {
                TextField("Your name", text: $model.myName, prompt: Text("e.g. Jason"))
                Text("kiku recognises you as the speaker with this name, for personal coaching in Insights. You can also mark a speaker with “This is me”.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Hot topics") {
                Text("Words or phrases never shown as hot topics, one per line. A single word also hides phrases containing it. Right-click a topic in Insights to add it here, or to hide it in just one recording.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $hiddenTopicsText)
                    .font(.body.monospaced())
                    .frame(minHeight: 60)
                    .accessibilityLabel("Hidden hot topics")
                Text("Renamed topics, one per line as “found = shown as”.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $topicRenamesText)
                    .font(.body.monospaced())
                    .frame(minHeight: 60)
                    .accessibilityLabel("Renamed hot topics")
                Text("This only changes hot topics (in the app, exported insights and the MCP server). The words still appear in transcripts, chat and the AI debrief.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Demo copies") {
                Text("Words to replace when you make a demo copy of a recording (Share → Make Demo Copy, or right-click it in the sidebar). One per line as “word = replacement”; list other spellings with commas, e.g. “Rowan, Rowen = Casey”. Whole words only, any capitalisation. The original recording isn't changed, and the audio still says the original words.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $demoReplacementsText)
                    .font(.body.monospaced())
                    .frame(minHeight: 70)
                    .overlay(alignment: .topLeading) {
                        if demoReplacementsText.isEmpty {
                            Text("Rowan = Casey\nKit = Morgan")
                                .font(.body.monospaced())
                                .foregroundStyle(.tertiary)
                                .padding(.top, 1)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel("Demo replacements")
            }

            Section("Voice signatures") {
                Toggle("Recognise known voices in new recordings", isOn: $recogniseVoices)
                Text("When you name a speaker, kiku saves a voiceprint for that person, on this Mac only, and uses it to name them in future recordings. Voiceprints are biometric data, so only name people who are happy to be recognised. Manage or forget people in the sidebar under People.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Speakers") {
                Picker("Number of speakers", selection: $model.speakerCount) {
                    Text("Detect automatically").tag(0)
                    ForEach(1...12, id: \.self) { Text("\($0)").tag($0) }
                }
                VStack(alignment: .leading) {
                    Slider(value: $model.clusteringThreshold, in: 0.3...1.0, step: 0.05) {
                        Text("Speaker separation")
                    } minimumValueLabel: {
                        Text("More").font(.caption)
                    } maximumValueLabel: {
                        Text("Fewer").font(.caption)
                    }
                    .disabled(model.speakerCount > 0)
                    Text("Used in automatic mode. Lower if different people are merged together; raise if one person is split into several speakers. Default 0.60.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Chat") {
                switch ChatEngine.availability {
                case .available:
                    Label("Apple Intelligence on-device model is ready.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .unavailable(let why):
                    Label(why, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Toggle("Get long recordings ready for chat in the background", isOn: $prepareChatNotes)
                Text("After transcribing, or when you open a recording, kiku reads it with the on-device model and saves notes, so “summarise this” and other broad questions answer quickly. It pauses while you chat. Turn off to save battery.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Accessible transcripts") {
                Toggle("Keep Markdown copies of every transcript", isOn: $store.markdownMirrorEnabled)
                HStack {
                    Text(store.markdownMirrorPath)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose…", action: chooseMirrorFolder)
                    Button("Show") { NSWorkspace.shared.open(store.markdownMirrorURL) }
                }
                .disabled(!store.markdownMirrorEnabled)
                Text("Mirrors your folders as plain .md files (with YAML front matter), updated automatically. Searchable in Spotlight and readable by Obsidian, editors and other tools. Files you add there yourself are never touched.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error = store.mirrorError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                }
            }

            Section("MCP server (Claude Desktop, Claude Code, other MCP clients)") {
                Text("kiku includes a local, read-only MCP server so AI assistants on this Mac can list, search and read your transcripts and folders. It runs only when a client launches it and makes no network connections.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("Server") {
                    Text(mcpPath)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                if !FileManager.default.isExecutableFile(atPath: mcpPath) {
                    Label("Not found. Build with ./build-app.sh so the server is bundled into the app.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack {
                    Button("Copy Claude Desktop Config") { copy(claudeDesktopConfig, tag: "desktop") }
                    Button("Copy Claude Code Command") { copy("claude mcp add kiku -- \"\(mcpPath)\"", tag: "code") }
                    if let copied {
                        Text(copied == "desktop" ? "Copied: paste into claude_desktop_config.json" : "Copied: run in Terminal")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
                Button("Open Claude Desktop Config Folder") {
                    let url = FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Library/Application Support/Claude")
                    NSWorkspace.shared.open(url)
                }
                .buttonStyle(.link)
            }

            Section("Storage") {
                Button("Show Library Folder") {
                    NSWorkspace.shared.open(LibraryPaths.root)
                }
                Button("Show kiku Log") { AppLog.revealInFinder() }
            }

            Section("About") {
                LabeledContent("Version", value: AppInfo.version)
                LabeledContent("Running from") {
                    Text(Bundle.main.bundlePath)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 620, height: 760)
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    /// The MCP executable sits next to the app executable (Contents/MacOS in the .app bundle,
    /// or .build/<config>/ when launched with `swift run`).
    private var mcpPath: String {
        let dir = Bundle.main.executableURL?.deletingLastPathComponent()
            ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS")
        return dir.appendingPathComponent("kiku-mcp").path
    }

    private var claudeDesktopConfig: String {
        """
        {
          "mcpServers": {
            "kiku": {
              "command": "\(mcpPath)"
            }
          }
        }
        """
    }

    private func copy(_ text: String, tag: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = tag
    }

    private func chooseMirrorFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = store.markdownMirrorURL
        if panel.runModal() == .OK, let url = panel.url {
            store.markdownMirrorPath = url.path
        }
    }
}

extension SettingsView {
    /// Pick the watch folder (an open panel, not a sheet).
    fileprivate func chooseWatchFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Watch This Folder"
        panel.directoryURL = WatchFolder.folderURL.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        watchFolderPath = url.path
    }
}
