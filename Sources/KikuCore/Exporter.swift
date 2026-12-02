import Foundation
import UniformTypeIdentifiers

public enum ExportFormat: String, CaseIterable, Identifiable {
    case text, markdown, srt, vtt, json

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .text: return "Plain Text (.txt)"
        case .markdown: return "Markdown (.md)"
        case .srt: return "Subtitles (.srt)"
        case .vtt: return "WebVTT (.vtt)"
        case .json: return "JSON (.json)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .text: return "txt"
        case .markdown: return "md"
        case .srt: return "srt"
        case .vtt: return "vtt"
        case .json: return "json"
        }
    }

    public var contentType: UTType {
        UTType(filenameExtension: fileExtension) ?? .plainText
    }
}

public enum Exporter {
    public static func render(_ t: Transcript, as format: ExportFormat) throws -> Data {
        switch format {
        case .text:
            return Data(t.plainText().utf8)

        case .markdown:
            return Data(markdown(t).utf8)

        case .srt:
            var out = ""
            for (i, cue) in cues(t).enumerated() {
                out += "\(i + 1)\n"
                out += "\(TimeFormat.subtitle(cue.start, separator: ",")) --> \(TimeFormat.subtitle(cue.end, separator: ","))\n"
                out += "\(cue.speaker): \(cue.text)\n\n"
            }
            return Data(out.utf8)

        case .vtt:
            var out = "WEBVTT\n\n"
            for cue in cues(t) {
                out += "\(TimeFormat.subtitle(cue.start, separator: ".")) --> \(TimeFormat.subtitle(cue.end, separator: "."))\n"
                out += "<v \(cue.speaker)>\(cue.text)\n\n"
            }
            return Data(out.utf8)

        case .json:
            var copy = t
            copy.chat = []
            copy.sectionNotes = nil
            copy.summary = nil
            // Voiceprints are biometric data and never leave the Mac in an export.
            copy.speakers = copy.speakers.map { speaker in
                var s = speaker
                s.voiceprint = nil
                return s
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            return try encoder.encode(copy)
        }
    }

    /// Markdown with YAML front matter (works nicely with Obsidian, Spotlight, grep…).
    public static func markdown(_ t: Transcript, folderName: String? = nil) -> String {
        let iso = ISO8601DateFormatter()
        func yaml(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        var md = "---\n"
        md += "title: \(yaml(t.title))\n"
        md += "id: \(t.id.uuidString)\n"
        md += "date: \(iso.string(from: t.createdAt))\n"
        md += "duration_seconds: \(Int(t.duration.rounded()))\n"
        if let folderName { md += "folder: \(yaml(folderName))\n" }
        md += "speakers: [\(t.speakers.map { yaml($0.name) }.joined(separator: ", "))]\n"
        md += "source: \(yaml(t.sourcePath))\n"
        md += "model: \(yaml(t.modelName))\n"
        md += "---\n\n"
        md += "# \(t.title)\n\n"
        md += "*\(TimeFormat.duration(t.duration)) · \(t.speakers.count) speaker\(t.speakers.count == 1 ? "" : "s") · transcribed with \(t.modelName)*\n\n"
        md += "| Speaker | Talk time | Share |\n|---|---|---|\n"
        for s in t.speakerStats {
            md += "| \(s.speaker.name) | \(TimeFormat.duration(s.talkTime)) | \(Int((s.share * 100).rounded()))% |\n"
        }
        md += "\n---\n\n"
        for u in t.utterances {
            md += "**\(t.speakerName(u.speakerKey))** `\(TimeFormat.clock(u.start))`  \n\(u.text)\n\n"
        }
        return md
    }

    private struct Cue { var start: Double; var end: Double; var speaker: String; var text: String }

    /// Subtitle cues of at most ~7 s / 84 chars, never crossing speakers.
    private static func cues(_ t: Transcript) -> [Cue] {
        var out: [Cue] = []
        for u in t.utterances {
            let name = t.speakerName(u.speakerKey)
            guard !u.words.isEmpty else {
                out.append(Cue(start: u.start, end: u.end, speaker: name, text: u.text))
                continue
            }
            var bucket: [Word] = []
            func flush() {
                guard let f = bucket.first, let l = bucket.last else { return }
                out.append(Cue(start: f.start, end: l.end, speaker: name, text: bucket.map(\.text).joined(separator: " ")))
                bucket.removeAll()
            }
            for w in u.words {
                let chars = bucket.reduce(0) { $0 + $1.text.count + 1 }
                if let f = bucket.first, w.end - f.start > 7 || chars + w.text.count > 84 { flush() }
                bucket.append(w)
            }
            flush()
        }
        return out
    }
}
