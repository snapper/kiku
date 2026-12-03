import Charts
import KikuCore
import SwiftUI

/// The Insights tab of a recording: stats, coaching, charts and hot topics.
struct InsightsView: View {
    @EnvironmentObject private var store: TranscriptStore
    let transcript: Transcript
    let sessionType: SessionType
    let meKey: String?
    @ObservedObject var player: AudioPlayer
    /// Switch to the transcript and search for a phrase.
    let onFind: (String) -> Void

    @State private var insights: SessionInsights?
    @AppStorage(TopicFilter.hiddenKey) private var hiddenTopicsText = ""
    @AppStorage(TopicFilter.renamesKey) private var topicRenamesText = ""

    private var topicFilter: TopicFilter {
        TopicFilter.forRecording(transcript, hiddenText: hiddenTopicsText, renamesText: topicRenamesText)
    }

    /// Recompute when anything the analysis depends on changes.
    private var analysisKey: String {
        let speakers = transcript.speakers.map { "\($0.id)=\($0.name)" }.joined(separator: ",")
        let topics = "\(hiddenTopicsText)|\(topicRenamesText)|\((transcript.hiddenTopics ?? []).joined(separator: ","))"
        return "\(transcript.id)|\(transcript.utterances.count)|\(speakers)|\(sessionType.rawValue)|\(meKey ?? "")|\(topics)"
    }

    var body: some View {
        Group {
            if let insights {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        StatTiles(insights: insights)
                        AIDebriefCard(
                            transcript: transcript, insights: insights,
                            aiKey: AICoachingPrompt.analysisKey(transcript, sessionType: sessionType, meKey: meKey),
                            player: player)
                        CoachingCard(transcript: transcript, insights: insights, player: player)
                        Card(title: "Talk time") {
                            TalkTimeChart(transcript: transcript, insights: insights)
                        }
                        Card(title: "Who spoke when", subtitle: "Hover to see who was speaking; click to play from there.") {
                            TimelineChart(transcript: transcript, insights: insights, player: player)
                        }
                        Card(title: "Tone over time",
                             subtitle: "How warm or cool the wording was compared with this session's typical tone (the middle line). Apple's sentiment scorer reads everyday speech as slightly negative, so the middle is this session's norm, not zero. A rough signal; the AI mood labels below say what was going on.") {
                            ToneChart(insights: insights)
                            MoodList(
                                transcript: transcript, sessionType: sessionType,
                                aiKey: AICoachingPrompt.analysisKey(transcript, sessionType: sessionType, meKey: meKey),
                                player: player)
                        }
                        Card(title: "Hot topics", subtitle: "Phrases that came up most, weighted towards ones that are distinctive for this session. Right-click a topic to hide or rename it.") {
                            TopicsList(transcript: transcript, insights: insights, player: player, onFind: onFind)
                        }
                        Card(title: "Speakers") {
                            SpeakerTable(transcript: transcript, insights: insights)
                        }
                    }
                    .padding(16)
                }
            } else {
                ProgressView("Analysing…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: analysisKey) {
            let t = transcript, type = sessionType, me = meKey, corpus = store.transcripts, filter = topicFilter
            AICoach.prewarm()
            let started = Date()
            insights = await Task.detached(priority: .userInitiated) {
                InsightsEngine.analyze(t, sessionType: type, meKey: me, corpus: corpus, topicFilter: filter)
            }.value
            AppLog.info("insights", "analysed \(t.utterances.count) lines: \(AppLog.seconds(since: started))")
        }
    }
}

// MARK: - Shared pieces

/// Names and colours for charts, in the transcript's speaker order.
private struct SpeakerScale {
    let names: [String]
    let colors: [Color]
    private let nameForKey: [String: String]

    init(_ t: Transcript, meKey: String?) {
        var seen: [String: Int] = [:]
        var names: [String] = [], map: [String: String] = [:]
        for s in t.speakers {
            var name = s.name + (s.id == meKey ? " (you)" : "")
            if let n = seen[name] { seen[name] = n + 1; name += " (\(n + 1))" } else { seen[name] = 1 }
            names.append(name)
            map[s.id] = name
        }
        self.names = names
        self.colors = t.speakers.map { SpeakerPalette.color($0.colorIndex) }
        self.nameForKey = map
    }

    func name(_ key: String) -> String { nameForKey[key] ?? key }
}

private struct Card<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }
}

private func percent(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }

// MARK: - Stat tiles

private struct StatTiles: View {
    let insights: SessionInsights

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], spacing: 12) {
            tile(TimeFormat.duration(insights.duration), "Duration")
            tile(percent(insights.duration > 0 ? insights.speechTime / insights.duration : 0), "Time spent talking")
            if let balance = insights.balance {
                tile("\(Int((balance * 100).rounded()))/100", "Balance (100 = even)")
            }
            tile("\(insights.questions)", "Questions asked")
            tile("\(insights.interruptions)", "Interruptions")
            tile(String(format: "%.1f", insights.turnsPerMinute), "Speaker changes / min")
        }
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.semibold))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Coaching

private struct CoachingCard: View {
    let transcript: Transcript
    let insights: SessionInsights
    @ObservedObject var player: AudioPlayer

    private var heading: String {
        let type = insights.sessionType.label
        guard let key = insights.focusKeys.first, let name = transcript.speaker(key)?.name else {
            return "Coaching · \(type)"
        }
        return key == insights.meKey ? "Coaching for you (\(name)) · \(type)" : "Coaching for \(name) · \(type)"
    }

    var body: some View {
        Card(title: heading, subtitle: insights.sessionType.summary) {
            if insights.tips.isEmpty {
                Text("Nothing stood out. Mark which speaker is you, or pick a session type, for personal coaching.")
                    .foregroundStyle(.secondary)
            } else {
                section("What went well", icon: "checkmark.circle.fill", tint: Color(nsColor: NSColor(hex: 0x0AAC23)), kind: .strength)
                section("To work on", icon: "arrow.up.right.circle.fill", tint: .orange, kind: .improve)
                section("Worth noting", icon: "info.circle.fill", tint: .secondary, kind: .note)
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, icon: String, tint: Color, kind: CoachingTip.Kind) -> some View {
        let tips = insights.tips.filter { $0.kind == kind }
        if !tips.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .labelStyle(TintedIconLabelStyle(tint: tint))
                ForEach(tips) { tip in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(tip.title).fontWeight(.medium)
                            if let at = tip.at {
                                Button("at \(TimeFormat.clock(at))") { player.jump(to: at) }
                                    .buttonStyle(.link)
                                    .font(.callout.monospacedDigit())
                                    .help("Play from here")
                            }
                        }
                        Text(tip.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 26)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct TintedIconLabelStyle: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

// MARK: - Charts

private struct TalkTimeChart: View {
    let transcript: Transcript
    let insights: SessionInsights

    var body: some View {
        let scale = SpeakerScale(transcript, meKey: insights.meKey)
        let rows = insights.speakers.filter { $0.talkTime > 0 }
        Chart(rows) { s in
            BarMark(
                x: .value("Minutes", s.talkTime / 60),
                y: .value("Speaker", scale.name(s.id)),
                height: .fixed(16)
            )
            .foregroundStyle(by: .value("Speaker", scale.name(s.id)))
            .cornerRadius(4)
            .annotation(position: .trailing, spacing: 6) {
                Text("\(percent(s.share)) · \(TimeFormat.duration(s.talkTime))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .chartForegroundStyleScale(domain: scale.names, range: scale.colors)
        .chartLegend(.hidden)  // speaker names on the axis identify each bar
        .chartYScale(domain: rows.map { scale.name($0.id) })
        .chartXAxisLabel("Minutes")
        .chartXAxis { AxisMarks { _ in AxisGridLine(); AxisValueLabel() } }
        .frame(height: CGFloat(max(rows.count, 1)) * 32 + 36)
        .accessibilityLabel("Talk time by speaker")
    }
}

private struct TimelineChart: View {
    let transcript: Transcript
    let insights: SessionInsights
    @ObservedObject var player: AudioPlayer
    @State private var hoverMinute: Double?

    var body: some View {
        let scale = SpeakerScale(transcript, meKey: insights.meKey)
        let order = insights.speakers.filter { $0.talkTime > 0 }.map { scale.name($0.id) }
        Chart {
            ForEach(insights.timeline) { seg in
                RectangleMark(
                    xStart: .value("Start", seg.start / 60),
                    xEnd: .value("End", max(seg.end, seg.start + 1) / 60),
                    y: .value("Speaker", scale.name(seg.speakerKey)),
                    height: .ratio(0.6)
                )
                .foregroundStyle(by: .value("Speaker", scale.name(seg.speakerKey)))
                .cornerRadius(2)
            }
            if let m = hoverMinute {
                RuleMark(x: .value("Time", m))
                    .foregroundStyle(Color.primary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Text(hoverLabel(m, scale: scale))
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    }
            }
        }
        .chartForegroundStyleScale(domain: scale.names, range: scale.colors)
        .chartLegend(.hidden)
        .chartYScale(domain: order)
        .chartXScale(domain: 0...max(insights.duration / 60, 0.1))
        .chartXAxisLabel("Minutes")
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let plot = proxy.plotFrame {
                    let frame = geo[plot]
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let p):
                                hoverMinute = proxy.value(atX: p.x - frame.origin.x, as: Double.self)
                                    .map { min(max($0, 0), insights.duration / 60) }
                            case .ended:
                                hoverMinute = nil
                            }
                        }
                        .onTapGesture { location in
                            if let m = proxy.value(atX: location.x - frame.origin.x, as: Double.self) {
                                player.play(from: max(0, m * 60))
                            }
                        }
                }
            }
        }
        .frame(height: CGFloat(max(order.count, 1)) * 30 + 44)
        .accessibilityLabel("Timeline of who spoke when")
    }

    private func hoverLabel(_ minute: Double, scale: SpeakerScale) -> String {
        let t = minute * 60
        let who = insights.timeline.first { t >= $0.start && t <= $0.end }.map { scale.name($0.speakerKey) } ?? "silence"
        return "\(TimeFormat.clock(t)) · \(who)"
    }
}

/// Tone relative to the session's own typical tone. Apple's sentiment scorer rates ordinary
/// spoken conversation as slightly negative (it was built for written text such as reviews), so
/// an absolute zero line put whole neutral sessions "below neutral". The middle line here is this
/// session's median; the chart shows when the wording got warmer or cooler than usual.
private struct ToneChart: View {
    let insights: SessionInsights
    @State private var hoverMinute: Double?

    private var baseline: Double {
        let values = insights.tone.map(\.value).sorted()
        guard !values.isEmpty else { return 0 }
        return values.count % 2 == 1
            ? values[values.count / 2]
            : (values[values.count / 2 - 1] + values[values.count / 2]) / 2
    }

    /// Symmetric scale around the baseline, at least ±0.3 so small wobbles don't look dramatic.
    private var span: Double {
        let b = baseline
        let biggest = insights.tone.map { abs($0.value - b) }.max() ?? 0
        return max(0.3, biggest * 1.15)
    }

    var body: some View {
        if insights.tone.isEmpty {
            Text("Not enough speech to estimate tone.").foregroundStyle(.secondary)
        } else {
            let b = baseline, d = span
            Chart {
                RuleMark(y: .value("Typical", 0))
                    .foregroundStyle(Color.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                ForEach(insights.tone) { p in
                    LineMark(x: .value("Minute", p.time / 60), y: .value("Relative tone", p.value - b))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .foregroundStyle(Color.primary)
                    PointMark(x: .value("Minute", p.time / 60), y: .value("Relative tone", p.value - b))
                        .symbolSize(64)
                        .foregroundStyle(Color.primary)
                }
                if let m = hoverMinute, let p = nearest(m) {
                    RuleMark(x: .value("Minute", p.time / 60))
                        .foregroundStyle(Color.primary.opacity(0.4))
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            Text("\(TimeFormat.clock(p.start))–\(TimeFormat.clock(p.end)) · \(relativeWord(p.value - b)) (raw score \(String(format: "%+.2f", p.value)))")
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                        }
                }
            }
            .chartYScale(domain: -d...d)
            .chartYAxis {
                AxisMarks(values: [-d, 0, d]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(v > 0 ? "Warmer" : (v < 0 ? "Cooler" : "Typical"))
                        }
                    }
                }
            }
            .chartXScale(domain: 0...max(insights.duration / 60, 0.1))
            .chartXAxisLabel("Minutes")
            .chartOverlay { proxy in
                GeometryReader { geo in
                    if let plot = proxy.plotFrame {
                        let frame = geo[plot]
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let p): hoverMinute = proxy.value(atX: p.x - frame.origin.x, as: Double.self)
                                case .ended: hoverMinute = nil
                                }
                            }
                    }
                }
            }
            .frame(height: 180)
            .accessibilityLabel("Tone over time, relative to this session's typical tone")
        }
    }

    private func nearest(_ minute: Double) -> TonePoint? {
        insights.tone.min { abs($0.time / 60 - minute) < abs($1.time / 60 - minute) }
    }

    private func relativeWord(_ delta: Double) -> String {
        delta > 0.12 ? "warmer than usual" : (delta < -0.12 ? "cooler than usual" : "typical")
    }
}

// MARK: - Topics and table

private struct TopicsList: View {
    @EnvironmentObject private var store: TranscriptStore
    @AppStorage(TopicFilter.hiddenKey) private var hiddenTopicsText = ""
    @AppStorage(TopicFilter.renamesKey) private var topicRenamesText = ""
    let transcript: Transcript
    let insights: SessionInsights
    @ObservedObject var player: AudioPlayer
    let onFind: (String) -> Void

    // Renaming happens inline (no alerts or sheets).
    @State private var renamingID: String?
    @State private var draftName = ""

    private var hiddenHere: [String] { transcript.hiddenTopics ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if insights.topics.isEmpty {
                Text("No phrase came up often enough to call it a topic.").foregroundStyle(.secondary)
            } else {
                let top = Double(insights.topics.map(\.mentions).max() ?? 1)
                ForEach(insights.topics) { topic in
                    row(topic, top: top)
                    if renamingID == topic.id { renameField(topic) }
                }
            }
            if !hiddenHere.isEmpty {
                HStack(spacing: 6) {
                    Text("\(hiddenHere.count) hidden in this recording")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Show Again") { store.update(transcript.id) { $0.hiddenTopics = nil } }
                        .buttonStyle(.link)
                        .font(.caption)
                }
                .padding(.top, 4)
            }
        }
    }

    private func row(_ topic: Topic, top: Double) -> some View {
        HStack(spacing: 12) {
            Button(topic.phrase) { onFind(topic.originalPhrase) }
                .buttonStyle(.link)
                .fontWeight(.medium)
                .help(topic.phrase == topic.originalPhrase ? "Find in transcript" : "Find “\(topic.originalPhrase)” in transcript")
            GeometryReader { geo in
                Capsule()
                    .fill(Color.accentColor.opacity(0.75))
                    .frame(width: max(4, geo.size.width * Double(topic.mentions) / top), height: 6)
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 12)
            .accessibilityHidden(true)
            Text("\(topic.mentions)×")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            Button("first at \(TimeFormat.clock(topic.firstMention))") { player.jump(to: topic.firstMention) }
                .buttonStyle(.link)
                .font(.caption.monospacedDigit())
            Menu {
                menuItems(topic)
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("Topic actions")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Hide or rename “\(topic.phrase)”")
        }
        .contentShape(Rectangle())
        .contextMenu { menuItems(topic) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(topic.phrase), \(topic.mentions) mentions")
    }

    @ViewBuilder
    private func menuItems(_ topic: Topic) -> some View {
        Button("Hide in This Recording") {
            store.update(transcript.id) { $0.hiddenTopics = ($0.hiddenTopics ?? []) + [topic.originalPhrase] }
        }
        Button("Hide Everywhere") {
            var hidden = TopicFilter.list(hiddenTopicsText)
            hidden.insert(topic.originalPhrase.lowercased())
            hiddenTopicsText = TopicFilter.listText(hidden)
        }
        Divider()
        Button("Rename…") {
            draftName = topic.phrase
            renamingID = topic.id
        }
        if topic.phrase != topic.originalPhrase {
            Button("Restore “\(topic.originalPhrase)”") { setRename(topic, to: nil) }
        }
    }

    private func renameField(_ topic: Topic) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField("Show as", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                    .onSubmit { saveRename(topic) }
                Button("Cancel") { renamingID = nil }
                Button("Rename") { saveRename(topic) }
            }
            Text("Changes how “\(topic.originalPhrase)” is shown in hot topics everywhere. The transcript isn't changed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.bottom, 6)
    }

    private func saveRename(_ topic: Topic) {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        setRename(topic, to: name.isEmpty || name.lowercased() == topic.originalPhrase.lowercased() ? nil : name)
        renamingID = nil
    }

    private func setRename(_ topic: Topic, to name: String?) {
        var renames = TopicFilter.renames(topicRenamesText)
        renames[topic.originalPhrase.lowercased()] = name
        topicRenamesText = TopicFilter.renamesText(renames)
    }
}

private struct SpeakerTable: View {
    let transcript: Transcript
    let insights: SessionInsights

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    ForEach(["Speaker", "Share", "Turns", "Longest", "Pace", "Questions", "Fillers", "Interrupts", "Tone"], id: \.self) {
                        Text($0).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(insights.speakers) { s in
                    GridRow {
                        HStack(spacing: 6) {
                            Circle().fill(SpeakerPalette.color(s.speaker.colorIndex)).frame(width: 8, height: 8)
                            Text(s.speaker.name + (s.id == insights.meKey ? " (you)" : "")).lineLimit(1)
                        }
                        Text(percent(s.share))
                        Text("\(s.turns)")
                        Text(s.longestTurn.map { TimeFormat.duration($0.duration) } ?? "–")
                        Text(s.wordsPerMinute.map { "\(Int($0)) wpm" } ?? "–")
                        Text("\(s.questions)")
                        Text(String(format: "%.1f/100w", s.fillersPer100Words))
                        Text("\(s.interruptionsMade) / \(s.interruptionsReceived)")
                            .help("Cut in on others / was cut in on")
                        Text(s.tone.map { String(format: "%+.2f", $0) } ?? "–")
                    }
                    .font(.callout.monospacedDigit())
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.bottom, 6)
        }
    }
}


// MARK: - AI coaching (Apple Intelligence, on-device)

private struct AIDebriefCard: View {
    @EnvironmentObject private var store: TranscriptStore
    let transcript: Transcript
    let insights: SessionInsights
    let aiKey: String
    @ObservedObject var player: AudioPlayer

    @State private var running = false
    @State private var errorText: String?
    private let availability = ChatEngine.availability

    private var isStale: Bool { transcript.aiDebrief != nil && transcript.aiAnalysisKey != aiKey }

    var body: some View {
        Card(title: "AI debrief",
             subtitle: "Written on-device by Apple Intelligence from the numbers and short excerpts of this session. Check it against the recording.") {
            if case .unavailable(let why) = availability {
                Label(why, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let debrief = transcript.aiDebrief {
                debriefBody(debrief)
                HStack(spacing: 12) {
                    if isStale {
                        Label("Out of date: speakers or session type changed", systemImage: "clock.arrow.circlepath")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Written \(debrief.generatedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(isStale ? "Rewrite" : "Rewrite…") { generate() }
                        .disabled(running)
                }
            } else if !running {
                HStack(spacing: 12) {
                    Button("Write My Debrief") { generate() }
                        .buttonStyle(.borderedProminent)
                    Text("Usually takes 10–30 seconds.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Writing your debrief…").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
        }
    }

    @ViewBuilder
    private func debriefBody(_ d: AIDebrief) -> some View {
        Text(d.summary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        pointList("Went well", icon: "checkmark.circle.fill", tint: Color(nsColor: NSColor(hex: 0x0AAC23)), points: d.strengths)
        pointList("To work on", icon: "arrow.up.right.circle.fill", tint: .orange, points: d.improvements)
        if !d.tryNext.isEmpty {
            Label {
                Text("**Try next time:** \(d.tryNext)").fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
            }
        }
    }

    @ViewBuilder
    private func pointList(_ title: String, icon: String, tint: Color, points: [AIPoint]) -> some View {
        if !points.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(title).font(.subheadline.weight(.semibold))
                } icon: {
                    Image(systemName: icon).foregroundStyle(tint)
                }
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(p.title).fontWeight(.medium)
                            if let at = p.at {
                                Button("at \(TimeFormat.clock(at))") { player.jump(to: at) }
                                    .buttonStyle(.link)
                                    .font(.callout.monospacedDigit())
                            }
                        }
                        Text(p.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let q = p.quote {
                            Text("“\(q)”")
                                .font(.callout.italic())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.leading, 26)
                    .textSelection(.enabled)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func generate() {
        running = true
        errorText = nil
        let t = transcript, i = insights, key = aiKey
        Task { @MainActor in
            do {
                let debrief = try await AICoach.debrief(for: t, insights: i)
                store.update(t.id) {
                    $0.aiDebrief = debrief
                    $0.aiAnalysisKey = key
                }
                AccessibilityNotification.Announcement("Debrief ready").post()
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            running = false
        }
    }
}

private struct MoodList: View {
    @EnvironmentObject private var store: TranscriptStore
    let transcript: Transcript
    let sessionType: SessionType
    let aiKey: String
    @ObservedObject var player: AudioPlayer

    @State private var progress: (done: Int, total: Int)?
    @State private var errorText: String?
    private let availability = ChatEngine.availability

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack {
                Text("Mood by section").font(.subheadline.weight(.semibold))
                Spacer()
                if availability == .available, progress == nil {
                    Button(transcript.aiMoods == nil ? "Label Moods with AI" : "Relabel") { generate() }
                        .help("Apple Intelligence reads each section and labels its mood, on-device")
                }
            }
            if let moods = transcript.aiMoods, !moods.isEmpty {
                if transcript.aiMoodsKey != aiKey {
                    Text("Out of date: speakers or session type changed since these were labelled.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(moods) { m in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Button("\(TimeFormat.clock(m.start))") { player.jump(to: m.start) }
                            .buttonStyle(.link)
                            .font(.callout.monospacedDigit())
                            .frame(width: 56, alignment: .leading)
                        Label(m.mood.label, systemImage: symbol(m.mood))
                            .font(.callout.weight(.medium))
                            .frame(width: 130, alignment: .leading)
                        Text(m.note)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            } else if availability != .available {
                Text("Mood labels need Apple Intelligence (macOS 26 or later).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if progress == nil {
                Text("Labels each part of the session (enthusiasm, agreement, confusion, concern, frustration) with a one-line reason.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let progress {
                HStack(spacing: 8) {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                        .frame(width: 160)
                    Text("Reading section \(min(progress.done + 1, max(progress.total, 1))) of \(max(progress.total, 1))…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            }
        }
    }

    private func symbol(_ mood: MoodLabel) -> String {
        switch mood {
        case .enthusiasm: return "flame"
        case .agreement: return "hand.thumbsup"
        case .neutral: return "minus.circle"
        case .confusion: return "questionmark.circle"
        case .concern: return "exclamationmark.triangle"
        case .frustration: return "bolt"
        case .skipped: return "eye.slash"
        }
    }

    private func generate() {
        errorText = nil
        progress = (0, 0)
        let t = transcript, type = sessionType, key = aiKey
        Task { @MainActor in
            do {
                let moods = try await AICoach.moods(for: t, sessionType: type) { done, total in
                    progress = (done, total)
                }
                store.update(t.id) {
                    $0.aiMoods = moods
                    $0.aiMoodsKey = key
                }
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            progress = nil
        }
    }
}
