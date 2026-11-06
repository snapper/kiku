import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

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

            Section("Storage") {
                Button("Show Transcripts Folder") {
                    let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("SpeakerScribe")
                    NSWorkspace.shared.open(url)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}
