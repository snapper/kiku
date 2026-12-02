import KikuCore
import SwiftUI

/// People kiku recognises by voice: rename, mark yourself, see their recordings, or forget them.
struct PeopleView: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel

    @State private var renaming: Person?
    @State private var draftName = ""
    @State private var forgetting: Person?
    @State private var forgettingAll = false

    private var sortedPeople: [Person] {
        store.people.sorted {
            if $0.isMe != $1.isMe { return $0.isMe }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Label("People", systemImage: "person.2.wave.2").font(.title2.weight(.semibold))
                    Spacer()
                    Toggle("Recognise voices", isOn: $store.recogniseVoices)
                        .toggleStyle(.switch)
                        .help("Name known voices automatically in new recordings")
                }
                Text("kiku learns a voice when you name a speaker, then names that person in future recordings. A “?” means it isn't sure: click the speaker to confirm or correct it, and corrections improve matching. Voiceprints stay on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            Divider()

            if store.people.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "person.wave.2").font(.system(size: 40)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("No voices learned yet").font(.headline)
                    Text("Name a speaker in a recording made with kiku 0.7 or later, and they'll appear here. For older recordings, use Share → Re-transcribe once: everyone you've already named is learned.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(sortedPeople) { person in
                        row(person)
                    }
                }
                .listStyle(.inset)
                HStack {
                    Spacer()
                    Button("Forget All Voices…", role: .destructive) { forgettingAll = true }
                        .buttonStyle(.link)
                }
                .padding(12)
            }
        }
        .navigationTitle("People")
        .alert("Rename \(renaming?.name ?? "")", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $draftName)
            Button("Rename") {
                if let p = renaming { store.renamePerson(p.id, to: draftName) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("Updates their name in every recording where their voice is linked.")
        }
        .confirmationDialog(
            "Forget \(forgetting?.name ?? "")'s voice?",
            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })
        ) {
            Button("Forget Voice", role: .destructive) {
                if let p = forgetting { store.forgetPerson(p.id) }
                forgetting = nil
            }
        } message: {
            Text("Deletes their voiceprints. Their name stays in existing transcripts, but kiku won't recognise them any more.")
        }
        .confirmationDialog("Forget every voice?", isPresented: $forgettingAll) {
            Button("Forget All Voices", role: .destructive) { store.forgetAllVoices() }
        } message: {
            Text("Deletes all voiceprints. Names in transcripts stay.")
        }
    }

    private func row(_ person: Person) -> some View {
        let recordings = store.recordings(of: person.id)
        let lastHeard = recordings.map(\.createdAt).max()
        return HStack(spacing: 12) {
            Image(systemName: person.isMe ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(person.name).fontWeight(.medium)
                    if person.isMe {
                        Text("you")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.18), in: Capsule())
                    }
                }
                Text(detail(recordings: recordings.count, samples: person.voiceprints.count, lastHeard: lastHeard))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Rename…") {
                    draftName = person.name
                    renaming = person
                }
                Button(person.isMe ? "This Is Not Me" : "This Is Me") { store.setPersonIsMe(person.id, !person.isMe) }
                if !recordings.isEmpty {
                    Menu("Open Recording") {
                        ForEach(recordings.sorted { $0.createdAt > $1.createdAt }) { t in
                            Button(t.title) { model.selection = .transcript(t.id) }
                        }
                    }
                }
                Divider()
                Button("Forget Voice…", role: .destructive) { forgetting = person }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Actions for \(person.name)")
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(person.name)\(person.isMe ? ", you" : ""), \(detail(recordings: recordings.count, samples: person.voiceprints.count, lastHeard: lastHeard))")
    }

    private func detail(recordings: Int, samples: Int, lastHeard: Date?) -> String {
        var parts = ["\(recordings) recording\(recordings == 1 ? "" : "s")", "\(samples) voice sample\(samples == 1 ? "" : "s")"]
        if let lastHeard { parts.append("last heard \(lastHeard.formatted(date: .abbreviated, time: .omitted))") }
        return parts.joined(separator: " · ")
    }
}
