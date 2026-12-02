import KikuCore
import SwiftUI

/// People kiku recognises by voice: rename, mark yourself, see their recordings, or forget them.
///
/// Built only from pieces used elsewhere in the app (a scrolling stack of rows, plain alerts, a
/// setting read directly from UserDefaults) after the first version blanked the whole window.
struct PeopleView: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel

    /// Read straight from UserDefaults (same key the store uses), not through the store.
    @AppStorage("recogniseVoices") private var recogniseVoices = true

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
                HStack {
                    Label("People", systemImage: "person.2.wave.2").font(.title2.weight(.semibold))
                    Spacer()
                    Toggle("Recognise voices", isOn: $recogniseVoices)
                        .help("Name known voices automatically in new recordings")
                }
                if !store.people.isEmpty {
                    Text("\(store.people.count) \(store.people.count == 1 ? "person" : "people") recognised by voice")
                        .font(.subheadline)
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
                    Image(systemName: "person.wave.2")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("No voices learned yet").font(.headline)
                    Text("Name a speaker in a recording made with kiku 0.7 or later, and they'll appear here. For older recordings, use Share → Re-transcribe once: everyone you've already named is learned.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 420)
                }
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sortedPeople) { person in
                            PersonRow(
                                person: person,
                                recordings: store.recordings(of: person.id),
                                onRename: {
                                    draftName = person.name
                                    renaming = person
                                },
                                onToggleMe: { store.setPersonIsMe(person.id, !person.isMe) },
                                onOpen: { model.selection = .transcript($0) },
                                onForget: { forgetting = person })
                            Divider()
                        }
                    }
                    .padding(.horizontal, 16)
                }
                Divider()
                HStack {
                    Spacer()
                    Button("Forget All Voices…") { forgettingAll = true }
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
        .alert("Forget \(forgetting?.name ?? "")'s voice?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })) {
            Button("Forget Voice", role: .destructive) {
                if let p = forgetting { store.forgetPerson(p.id) }
                forgetting = nil
            }
            Button("Cancel", role: .cancel) { forgetting = nil }
        } message: {
            Text("Deletes their voiceprints. Their name stays in existing transcripts, but kiku won't recognise them any more.")
        }
        .alert("Forget every voice?", isPresented: $forgettingAll) {
            Button("Forget All Voices", role: .destructive) { store.forgetAllVoices() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes all voiceprints. Names in transcripts stay.")
        }
    }
}

private struct PersonRow: View {
    let person: Person
    let recordings: [Transcript]
    let onRename: () -> Void
    let onToggleMe: () -> Void
    let onOpen: (UUID) -> Void
    let onForget: () -> Void

    private var detail: String {
        var parts = [
            "\(recordings.count) recording\(recordings.count == 1 ? "" : "s")",
            "\(person.voiceprints.count) voice sample\(person.voiceprints.count == 1 ? "" : "s")",
        ]
        if let last = recordings.map(\.createdAt).max() {
            parts.append("last heard \(last.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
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
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Rename…", action: onRename)
                Button(person.isMe ? "This Is Not Me" : "This Is Me", action: onToggleMe)
                if !recordings.isEmpty {
                    Menu("Open Recording") {
                        ForEach(recordings.sorted { $0.createdAt > $1.createdAt }) { t in
                            Button(t.title) { onOpen(t.id) }
                        }
                    }
                }
                Divider()
                Button("Forget Voice…", role: .destructive, action: onForget)
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .fixedSize()
            .help("Actions for \(person.name)")
        }
        .padding(.vertical, 8)
    }
}
