import KikuCore
import SwiftUI

/// People kiku recognises by voice: rename, mark yourself, see their recordings, or forget them.
///
/// Opening this screen blanked the whole window on macOS 27 with nothing logged. Tests showed a
/// plain text screen works while the full screen with sheets attached doesn't, so the default
/// has no presentation modifiers at all (rename and forget happen inline). A hidden switch
/// isolates the rest if needed:
///
///     defaults write com.tincrane.kiku debugPeopleVariant -int N   (then ⌘2)
///     1 plain text · 2 header only · 3 header without the switch · 4 list only
///     5 header + list, no actions · 6 the previous version with sheets
///     defaults delete com.tincrane.kiku debugPeopleVariant         (normal)
struct PeopleView: View {
    @AppStorage("debugPeopleVariant") private var variant = 0

    var body: some View {
        variantView
            .navigationTitle("People")
            .onAppear { AppLog.info("people", "People screen appeared (variant \(variant))") }
            .onDisappear { AppLog.info("people", "People screen disappeared") }
    }

    @ViewBuilder
    private var variantView: some View {
        switch variant {
        case 1:
            Text("People (test variant 1: plain text)")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case 2:
            VStack(alignment: .leading, spacing: 0) {
                PeopleHeader(showsToggle: true)
                Spacer()
            }
        case 3:
            VStack(alignment: .leading, spacing: 0) {
                PeopleHeader(showsToggle: false)
                Spacer()
            }
        case 4:
            PeopleList(allowsActions: false)
        case 5:
            VStack(alignment: .leading, spacing: 0) {
                PeopleHeader(showsToggle: true)
                Divider()
                PeopleList(allowsActions: false)
            }
        case 6:
            PeopleContent(allowsActions: true)
        default:
            PeopleList(allowsActions: true, showsHeader: true)
        }
    }
}

private struct PeopleHeader: View {
    @EnvironmentObject private var store: TranscriptStore
    @AppStorage("recogniseVoices") private var recogniseVoices = true
    let showsToggle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                // No SF Symbol here: drawing person.2.wave.2 at this size blanked the whole window
                // on macOS 27 (nothing logged). The window title already says People.
                Text("People").font(.title2.weight(.semibold))
                Spacer()
                if showsToggle {
                    Toggle("Recognise voices", isOn: $recogniseVoices)
                        .help("Name known voices automatically in new recordings")
                }
            }
            if !store.people.isEmpty {
                Text("\(store.people.count) \(store.people.count == 1 ? "person" : "people") recognised by voice")
                    .font(.subheadline)
            }
            // No .fixedSize(vertical:) here: outside a scroll view it made this paragraph report
            // a huge minimum height (one word per line at the narrowest width), the window
            // couldn't satisfy it and drew nothing at all. Inside a ScrollView it wraps normally.
            Text("kiku learns a voice when you name a speaker, then names that person in future recordings. A “?” means it isn't sure: click the speaker to confirm or correct it, and corrections improve matching. Voiceprints stay on this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(16)
    }
}

/// The people list with inline actions: no sheets, alerts or dialogs.
private struct PeopleList: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    let allowsActions: Bool
    /// Put the header inside the same scroll view as the rows (keeps the window's layout sane).
    var showsHeader = false

    @State private var renamingID: UUID?
    @State private var draftName = ""
    @State private var confirmingForgetID: UUID?
    @State private var confirmingForgetAll = false

    private var sortedPeople: [Person] {
        store.people.sorted {
            if $0.isMe != $1.isMe { return $0.isMe }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        if store.people.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if showsHeader {
                        PeopleHeader(showsToggle: true)
                        Divider()
                    }
                    VStack(spacing: 10) {
                        Image(systemName: "person.2")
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
                    .frame(maxWidth: .infinity)
                }
            }
        } else {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if showsHeader {
                            PeopleHeader(showsToggle: true)
                            Divider()
                        }
                        ForEach(sortedPeople) { person in
                            row(person)
                                .padding(.horizontal, 16)
                            Divider()
                        }
                    }
                }
                if allowsActions {
                    Divider()
                    HStack(spacing: 10) {
                        Spacer()
                        if confirmingForgetAll {
                            Text("Delete every voiceprint? Names in transcripts stay.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button("Cancel") { confirmingForgetAll = false }
                            Button("Forget All Voices", role: .destructive) {
                                store.forgetAllVoices()
                                confirmingForgetAll = false
                            }
                        } else {
                            Button("Forget All Voices…") { confirmingForgetAll = true }
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ person: Person) -> some View {
        let recordings = store.recordings(of: person.id)
        VStack(alignment: .leading, spacing: 8) {
            PersonRow(
                person: person,
                recordings: recordings,
                allowsActions: allowsActions && renamingID != person.id && confirmingForgetID != person.id,
                onRename: {
                    draftName = person.name
                    confirmingForgetID = nil
                    renamingID = person.id
                },
                onToggleMe: { store.setPersonIsMe(person.id, !person.isMe) },
                onOpen: { model.selection = .transcript($0) },
                onForget: {
                    renamingID = nil
                    confirmingForgetID = person.id
                })
            if renamingID == person.id {
                HStack(spacing: 8) {
                    TextField("Name", text: $draftName)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                        .onSubmit { saveRename(person) }
                    Button("Cancel") { renamingID = nil }
                    Button("Rename") { saveRename(person) }
                }
                Text("Updates their name in every recording where their voice is linked.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)
            }
            if confirmingForgetID == person.id {
                HStack(spacing: 8) {
                    Text("Forget \(person.name)'s voice? Their name stays in transcripts.")
                        .font(.callout)
                    Spacer()
                    Button("Cancel") { confirmingForgetID = nil }
                    Button("Forget Voice", role: .destructive) {
                        store.forgetPerson(person.id)
                        confirmingForgetID = nil
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    private func saveRename(_ person: Person) {
        store.renamePerson(person.id, to: draftName)
        renamingID = nil
    }
}

/// The previous version (sheets attached), kept as test variant 6.
private struct PeopleContent: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    let allowsActions: Bool

    /// Read straight from UserDefaults (same key the store uses), not through the store.
    @AppStorage("recogniseVoices") private var recogniseVoices = true

    @State private var renaming: Person?
    @State private var forgetting: Person?
    @State private var forgettingAll = false

    private var sortedPeople: [Person] {
        store.people.sorted {
            if $0.isMe != $1.isMe { return $0.isMe }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        let _ = AppLog.info("people", "drawing People content: \(store.people.count) people, actions \(allowsActions)")
        content
            .navigationTitle("People")
            .sheet(item: $renaming) { person in
                RenamePersonSheet(person: person) { newName in
                    store.renamePerson(person.id, to: newName)
                }
            }
            .sheet(item: $forgetting) { person in
                ConfirmSheet(
                    title: "Forget \(person.name)'s voice?",
                    message: "Deletes their voiceprints. Their name stays in existing transcripts, but kiku won't recognise them any more.",
                    action: "Forget Voice"
                ) { store.forgetPerson(person.id) }
            }
            .sheet(isPresented: $forgettingAll) {
                ConfirmSheet(
                    title: "Forget every voice?",
                    message: "Deletes all voiceprints. Names in transcripts stay.",
                    action: "Forget All Voices"
                ) { store.forgetAllVoices() }
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    // No SF Symbol here: drawing person.2.wave.2 at this size blanked the whole window
                // on macOS 27 (nothing logged). The window title already says People.
                Text("People").font(.title2.weight(.semibold))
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
                    Image(systemName: "person.2")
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
                                allowsActions: allowsActions,
                                onRename: { renaming = person },
                                onToggleMe: { store.setPersonIsMe(person.id, !person.isMe) },
                                onOpen: { model.selection = .transcript($0) },
                                onForget: { forgetting = person })
                            Divider()
                        }
                    }
                    .padding(.horizontal, 16)
                }
                if allowsActions {
                    Divider()
                    HStack {
                        Spacer()
                        Button("Forget All Voices…") { forgettingAll = true }
                    }
                    .padding(12)
                }
            }
        }
    }
}

private struct PersonRow: View {
    let person: Person
    let recordings: [Transcript]
    let allowsActions: Bool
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
            if allowsActions {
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
        }
        .padding(.vertical, 8)
    }
}

private struct RenamePersonSheet: View {
    @Environment(\.dismiss) private var dismiss
    let person: Person
    let onSave: (String) -> Void
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename \(person.name)").font(.headline)
            Text("Updates their name in every recording where their voice is linked.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { name = person.name }
    }

    private func save() {
        onSave(name)
        dismiss()
    }
}

private struct ConfirmSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let message: String
    let action: String
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action, role: .destructive) {
                    onConfirm()
                    dismiss()
                }
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
