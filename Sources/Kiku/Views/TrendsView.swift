import AppKit
import Charts
import KikuCore
import SwiftUI

/// How you, and the people you meet with, are changing across a folder's recordings.
struct TrendsView: View {
    @EnvironmentObject private var store: TranscriptStore
    @EnvironmentObject private var model: AppModel
    let folder: Folder
    let recordings: [Transcript]

    @State private var trends: FolderTrends?

    private var mePersonID: UUID? { store.people.first(where: \.isMe)?.id }

    /// Recompute when anything the trends depend on changes.
    private var analysisKey: String {
        let parts = recordings.map { t in
            "\(t.id)|\(t.utterances.count)|\(t.sessionType?.rawValue ?? "")|\(t.meSpeakerKey ?? "")|\(TrendsEngine.date(of: t).timeIntervalSince1970)|"
                + t.speakers.map { "\($0.name)=\($0.personID?.uuidString ?? "")" }.joined(separator: ",")
        }
        return parts.joined(separator: ";") + "|\(folder.sessionType?.rawValue ?? "")|\(model.myName)|\(mePersonID?.uuidString ?? "")"
    }

    var body: some View {
        Group {
            if let trends {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        HighlightsCard(trends: trends, folderName: folder.name)
                        if trends.mySeries.isEmpty {
                            TrendsCard(title: "You", subtitle: nil) {
                                Text("Mark which speaker is you (“This is me”) in a few recordings, or set your name in Settings → You, to see your own trends.")
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                            TrendsCard(title: "You, session by session",
                                       subtitle: "Shaded bands are the targets for a \(trends.mainSessionType.label.lowercased()). Hover for details; click a point to open that recording.") {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 20) {
                                    ForEach(trends.mySeries) { series in
                                        TrendChart(series: series) { id in model.selection = .transcript(id) }
                                    }
                                }
                            }
                        }
                        TrendsCard(title: "Participation",
                                   subtitle: "Share of talk time in each recording. People are followed by voice where kiku recognises them, otherwise by name.") {
                            ParticipationTable(trends: trends) { id in model.selection = .transcript(id) }
                        }
                    }
                    .padding(16)
                }
            } else {
                ProgressView("Working out trends across \(recordings.count) recordings…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: analysisKey) {
            let ts = recordings, f = folder, name = model.myName, me = mePersonID
            let started = Date()
            trends = await Task.detached(priority: .userInitiated) {
                TrendsEngine.compute(ts, folder: f, myName: name, mePersonID: me)
            }.value
            AppLog.info("trends", "computed over \(ts.count) recordings: \(AppLog.seconds(since: started))")
        }
    }
}

// MARK: - Pieces

private struct TrendsCard<Content: View>: View {
    let title: String
    let subtitle: String?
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

private struct HighlightsCard: View {
    let trends: FolderTrends
    let folderName: String

    var body: some View {
        TrendsCard(title: "Highlights", subtitle: subtitle) {
            if trends.highlights.isEmpty {
                Text(trends.sessions.count < 3
                     ? "Trends appear once a folder has three or more recordings."
                     : "Nothing has changed much across these recordings.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(trends.highlights, id: \.self) { line in
                        Text(line).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Export Trends Report (.md)…", action: export)
            }
        }
    }

    private var subtitle: String {
        let df = DateFormatter()
        df.dateStyle = .medium
        var s = "\(trends.sessions.count) recordings, mostly \(trends.mainSessionType.label.lowercased())"
        if let first = trends.sessions.first, let last = trends.sessions.last {
            s += ", \(df.string(from: first.date)) – \(df.string(from: last.date))"
        }
        return s
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(folderName) trends.md"
        panel.allowedContentTypes = [ExportFormat.markdown.contentType]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(TrendsReport.markdown(folderName: folderName, trends).utf8).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

/// One metric across sessions: a single line, its target band, hover details, click to open.
private struct TrendChart: View {
    let series: TrendSeries
    let onOpen: (UUID) -> Void
    @State private var hovered: TrendPoint?

    /// Percentages and minutes read better than fractions and seconds on an axis.
    private func display(_ v: Double) -> Double {
        switch series.metric {
        case .talkShare: return v * 100
        case .longestMonologue: return v / 60
        default: return v
        }
    }

    private var axisUnit: String {
        switch series.metric {
        case .talkShare: return "% of talk time"
        case .longestMonologue: return "minutes"
        default: return series.metric.unit
        }
    }

    private var yDomain: ClosedRange<Double> {
        var values = series.points.map { display($0.value) }
        if let t = series.target { values += [display(t.lowerBound), display(min(t.upperBound, (series.points.map(\.value).max() ?? t.upperBound) * 1.5 + 0.0001))] }
        if series.metric == .tone { values += [-1, 1] }
        let lo = min(values.min() ?? 0, 0), hi = max(values.max() ?? 1, 0.001)
        return lo...(hi + (hi - lo) * 0.1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(series.metric.label).font(.subheadline.weight(.semibold))
                Spacer()
                DirectionBadge(direction: series.direction)
            }
            Chart {
                if let t = series.target, let first = series.points.first?.date, let last = series.points.last?.date {
                    RectangleMark(
                        xStart: .value("Start", first), xEnd: .value("End", max(last, first.addingTimeInterval(3_600))),
                        yStart: .value("Target low", max(display(t.lowerBound), yDomain.lowerBound)),
                        yEnd: .value("Target high", min(display(t.upperBound), yDomain.upperBound))
                    )
                    .foregroundStyle(Color.secondary.opacity(0.14))
                }
                if series.metric == .tone {
                    RuleMark(y: .value("Neutral", 0))
                        .foregroundStyle(Color.secondary.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                ForEach(series.points) { p in
                    LineMark(x: .value("Date", p.date), y: .value(axisUnit, display(p.value)))
                        .foregroundStyle(Color.primary)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    PointMark(x: .value("Date", p.date), y: .value(axisUnit, display(p.value)))
                        .foregroundStyle(Color.primary)
                        .symbolSize(hovered?.id == p.id ? 120 : 64)
                }
                if let h = hovered {
                    RuleMark(x: .value("Date", h.date))
                        .foregroundStyle(Color.primary.opacity(0.35))
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(h.title).font(.caption.weight(.semibold)).lineLimit(1)
                                Text("\(h.date.formatted(date: .abbreviated, time: .omitted)) · \(series.metric.format(h.value))")
                                    .font(.caption.monospacedDigit())
                            }
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                        }
                }
            }
            .chartYScale(domain: yDomain)
            .chartYAxisLabel(axisUnit)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    if let plot = proxy.plotFrame {
                        let frame = geo[plot]
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    hovered = nearest(to: proxy.value(atX: location.x - frame.origin.x, as: Date.self))
                                case .ended:
                                    hovered = nil
                                }
                            }
                            .onTapGesture { location in
                                if let p = nearest(to: proxy.value(atX: location.x - frame.origin.x, as: Date.self)) { onOpen(p.transcriptID) }
                            }
                    }
                }
            }
            .frame(height: 150)
            .accessibilityLabel(series.metric.label)
            .accessibilityValue(series.summary)
            Text(series.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func nearest(to date: Date?) -> TrendPoint? {
        guard let date else { return nil }
        return series.points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

private struct DirectionBadge: View {
    let direction: TrendDirection

    private var icon: String {
        switch direction {
        case .improving: return "arrow.up.right.circle.fill"
        case .worsening: return "arrow.down.right.circle.fill"
        case .steady: return "equal.circle"
        case .notEnoughData: return "ellipsis.circle"
        }
    }

    private var tint: Color {
        switch direction {
        case .improving: return Color(nsColor: NSColor(hex: 0x0AAC23))
        case .worsening: return .orange
        case .steady, .notEnoughData: return .secondary
        }
    }

    var body: some View {
        Label {
            Text(direction.label).font(.caption)
        } icon: {
            Image(systemName: icon).foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
    }
}

/// People × recordings, each cell the person's share of talk time (one-hue shading plus the number).
private struct ParticipationTable: View {
    let trends: FolderTrends
    let onOpen: (UUID) -> Void

    var body: some View {
        if trends.people.isEmpty {
            Text("Name speakers in these recordings (or let kiku recognise them by voice) to follow them across sessions.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            let people = Array(trends.people.prefix(12))
            ScrollView(.horizontal, showsIndicators: true) {
                Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow {
                        Text("Person").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(trends.sessions) { s in
                            Button {
                                onOpen(s.transcriptID)
                            } label: {
                                Text(s.date.formatted(.dateTime.month(.abbreviated).day()))
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 52)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("\(s.title). Click to open.")
                        }
                        Text("Trend").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    ForEach(people) { p in
                        GridRow {
                            Text(p.name + (p.isMe ? " (you)" : ""))
                                .lineLimit(1)
                                .frame(minWidth: 110, alignment: .leading)
                            ForEach(trends.sessions) { s in
                                cell(p.shares[s.transcriptID])
                            }
                            DirectionBadge(direction: p.direction)
                                .help(p.summary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(p.summary)
                    }
                }
                .padding(.bottom, 6)
            }
            if trends.people.count > people.count {
                Text("Showing the \(people.count) people in the most recordings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func cell(_ share: Double?) -> some View {
        Text(share.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")
            .font(.caption.monospacedDigit())
            .foregroundStyle(share == nil ? Color.secondary : Color.primary)
            .frame(width: 52, height: 24)
            .background(
                Color(nsColor: NSColor(hex: 0x257DE0)).opacity(share.map { 0.08 + min($0, 1) * 0.55 } ?? 0),
                in: RoundedRectangle(cornerRadius: 4))
    }
}
