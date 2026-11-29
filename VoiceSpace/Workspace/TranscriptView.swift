import SwiftUI

/// Honest, selectable transcript with approximate, tappable timecodes.
struct TranscriptView: View {
    @ObservedObject var model: WorkspaceModel
    let entry: Recording
    @State private var bySpeaker = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Button { model.leaveTranscript() } label: {
                    HStack(spacing: 8) {
                        IconView(icon: .back, size: 20, color: Theme.ink)
                        Text("Все записи").font(Theme.sans(13)).foregroundStyle(Theme.accent)
                    }
                    .padding(12).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(RippleStyle(radius: 12))
                MText(entry.displayTitle, 28).accessibilityAddTraits(.isHeader).padding(.top, 16)
                MText(Format.date(entry.createdAt) + " · " + Format.time(entry.durationMs), 14, Theme.muted).padding(.top, 12)
                Button(model.playingId == entry.id ? "Остановить воспроизведение" : "Слушать запись") { model.play(entry.id, from: 0) }
                    .buttonStyle(PrimaryButtonStyle()).padding(.top, 20)
                MText("Расшифровка", 16).accessibilityAddTraits(.isHeader).padding(.top, 28)
                if entry.actualSpeakerCount > 0 {
                    MText("Спикеров: ≈\(entry.actualSpeakerCount) · Таймкоды приблизительные", 12, Theme.muted).padding(.top, 8)
                }
                if entry.status == "speaker_error" {
                    MText("Не удалось разделить спикеров", 14, Theme.error).padding(.top, 8)
                    Button("Повторить распознавание") { model.transcribe(entry.id) }
                        .buttonStyle(PrimaryButtonStyle(primary: false)).disabled(model.busy)
                }
                Color.clear.frame(height: 16)
                if entry.hasText { segments } else { notice }
            }
            .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 32)
        }
    }

    private var notice: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider1()
            VStack(alignment: .leading, spacing: 0) {
                MText(entry.status == "no_speech" ? "Речь не обнаружена" : "Текст пока недоступен", 16, medium: true)
                MText(model.modelsReady ? entry.statusText : "Для расшифровки нужны модели", 14, Theme.muted).padding(.top, 12)
                MText("Русская речь · записи до 10 минут", 13, Theme.muted).padding(.top, 8)
                Color.clear.frame(height: 20)
                if !model.modelsReady {
                    Button("Настроить модели") { model.models() }.buttonStyle(PrimaryButtonStyle(primary: false))
                }
                Button("Распознать") { model.transcribe(entry.id) }.buttonStyle(PrimaryButtonStyle()).disabled(model.busy).padding(.top, 12)
            }
            .padding(.top, 20).padding(.bottom, 24)
        }
    }

    private var segments: some View {
        VStack(alignment: .leading, spacing: 0) {
            MaterialTabs(labels: ["По времени", "По спикерам"], selection: Binding(get: { bySpeaker ? 1 : 0 }, set: { bySpeaker = $0 == 1 }))
                .padding(.bottom, 16)
            ForEach(Array(entry.orderedSegments(bySpeaker: bySpeaker).enumerated()), id: \.offset) { _, segment in
                VStack(alignment: .leading, spacing: 0) {
                    MText(Recording.speakerLabel(segment.speaker), 14, medium: true)
                    Button { model.play(entry.id, from: max(0, segment.startMs)) } label: {
                        Text(Format.time(segment.startMs) + "–" + Format.time(max(segment.startMs, segment.endMs)))
                            .font(Theme.sans(13).monospacedDigit()).foregroundStyle(Theme.muted)
                            .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(RippleStyle(radius: 12))
                    .padding(.top, 4)
                    .accessibilityLabel("Слушать фрагмент с " + Format.time(segment.startMs))
                    Text(segment.text.trimmingCharacters(in: .whitespaces)).font(Theme.sans(16)).foregroundStyle(Theme.ink)
                        .lineSpacing(4 + 16 * 0.15 * 1.17)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.top, 4)
                }
                .padding(.top, 16).padding(.bottom, 20)
                Divider1()
            }
        }
    }
}

/// Material 3 fixed TabLayout: equal tabs, 14sp medium labels, 2dp indicator under the label.
struct MaterialTabs: View {
    let labels: [String]
    @Binding var selection: Int
    @Namespace private var indicator

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                Button { withAnimation(.easeOut(duration: 0.2)) { selection = index } } label: {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Text(label).font(Theme.sans(14, medium: true))
                            .foregroundStyle(selection == index ? Theme.ink : Theme.muted)
                            .padding(.bottom, 14)
                            .overlay(alignment: .bottom) {
                                if selection == index {
                                    Rectangle().fill(Theme.ink).frame(height: 2).padding(.horizontal, -2)
                                        .matchedGeometryEffect(id: "indicator", in: indicator)
                                }
                            }
                    }
                    .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                }
                .buttonStyle(RippleStyle())
                .accessibilityAddTraits(selection == index ? [.isSelected] : [])
            }
        }
        .frame(height: 48)
    }
}
