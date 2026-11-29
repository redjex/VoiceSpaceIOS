import Foundation

extension Recording {
    private static func blank(_ value: String) -> Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var displayTitle: String { Self.blank(title) ? "Без названия" : title.trimmingCharacters(in: .whitespaces) }
    var hasText: Bool { segments.contains { !Self.blank($0.text) } }

    var actualSpeakerCount: Int {
        if speakerCount > 0 { return speakerCount }
        return Set(segments.filter { !Self.blank($0.text) && !Self.blank($0.speaker) }
            .map { $0.speaker.trimmingCharacters(in: .whitespaces) }).count
    }

    var statusText: String {
        if hasText { return status == "speaker_error" ? "Без разделения спикеров" : "Расшифровка готова" }
        if Self.blank(status) { return "Без расшифровки" }
        switch status.lowercased() {
        case "recording": return "Записывается"
        case "processing", "transcribing": return "Обработка аудио"
        case "pending", "queued": return "Ожидает обработки"
        case "error", "failed": return "Не удалось расшифровать"
        case "no_speech": return "Речь не обнаружена"
        case "saved", "imported", "ready", "completed", "no_model", "awaiting_models", "unavailable": return "Без расшифровки"
        default: return status
        }
    }

    static func speakerLabel(_ speaker: String) -> String {
        let label = speaker.trimmingCharacters(in: .whitespaces)
        if label.isEmpty { return "Спикер не определён" }
        if label.range(of: "^[0-9]+$", options: .regularExpression) != nil { return "Спикер " + label }
        if label.range(of: "^(?i)speaker[_ -]?[0-9]+$", options: .regularExpression) != nil {
            return "Спикер " + label.filter(\.isNumber)
        }
        return label
    }

    /// Visible segments; speaker mode orders by first appearance of each speaker, then time.
    func orderedSegments(bySpeaker: Bool) -> [Segment] {
        var visible = segments.filter { !Self.blank($0.text) }.enumerated().sorted {
            $0.element.startMs != $1.element.startMs ? $0.element.startMs < $1.element.startMs : $0.offset < $1.offset
        }.map(\.element)
        guard bySpeaker else { return visible }
        var order: [String: Int] = [:]
        for segment in visible { let key = segment.speaker.trimmingCharacters(in: .whitespaces); if order[key] == nil { order[key] = order.count } }
        visible = visible.enumerated().sorted { a, b in
            let ka = order[a.element.speaker.trimmingCharacters(in: .whitespaces)]!, kb = order[b.element.speaker.trimmingCharacters(in: .whitespaces)]!
            if ka != kb { return ka < kb }
            if a.element.startMs != b.element.startMs { return a.element.startMs < b.element.startMs }
            return a.offset < b.offset
        }.map(\.element)
        return visible
    }
}
