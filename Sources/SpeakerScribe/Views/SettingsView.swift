import AppKit
import SwiftUI
import SpeakerScribeCore

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: TranscriptStore
    @State private var copied: String?

    var body: some View {
        Form {
            Section("Transcription") {
                Picker("Speech model", selection: $model.asrModel) {
                    ForEach(ASRModelChoice.allCases) { Text($0.label).tag($0) }
                }
                Text("Models download once from Hugging Face on first use (~0.5 GB), then run offline on the Neural Engine.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                Text("SpeakerScribe includes a local, read-only MCP server so AI assistants on this Mac can list, search and read your transcripts and folders. It runs only when a client launches it and makes no network connections.")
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
                    Button("Copy Claude Code Command") { copy("claude mcp add speakerscribe -- \"\(mcpPath)\"", tag: "code") }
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
            }
        }
        .formStyle(.grouped)
        .frame(width: 600, height: 680)
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    /// The MCP executable sits next to the app executable (Contents/MacOS in the .app bundle,
    /// or .build/<config>/ when launched with `swift run`).
    private var mcpPath: String {
        let dir = Bundle.main.executableURL?.deletingLastPathComponent()
            ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS")
        return dir.appendingPathComponent("speakerscribe-mcp").path
    }

    private var claudeDesktopConfig: String {
        """
        {
          "mcpServers": {
            "speakerscribe": {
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
