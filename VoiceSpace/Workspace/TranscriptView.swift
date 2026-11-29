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
                    Label("Все записи", systemImage: "chevron.left").font(.system(size: 13)).foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                }
                Text(entry.displayTitle).font(.system(size: 28)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader).padding(.top, 16)
                Text(Format.date(entry.createdAt) + " · " + Format.time(entry.durationMs))
                    .font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.top, 12)
                Button(model.playingId == entry.id ? "Остановить воспроизведение" : "Слушать запись") { model.play(entry.id, from: 0) }
                    .buttonStyle(PrimaryButtonStyle()).padding(.top, 20)
                Text("Расшифровка").font(.system(size: 16)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader).padding(.top, 28)
                if entry.actualSpeakerCount > 0 {
                    Text("Спикеров: ≈\(entry.actualSpeakerCount) · Таймкоды приблизительные")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.top, 8)
                }
                if entry.status == "speaker_error" {
                    Text("Не удалось разделить спикеров").font(.system(size: 14)).foregroundStyle(Theme.error).padding(.top, 8)
                    Button("Повторить распознавание") { model.transcribe(entry.id) }
                        .buttonStyle(PrimaryButtonStyle(primary: false)).disabled(model.busy)
                }
                if entry.hasText { segments.padding(.top, 16) } else { notice.padding(.top, 16) }
            }
            .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 32)
        }
    }

    private var notice: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider1()
            Text(entry.status == "no_speech" ? "Речь не обнаружена" : "Текст пока недоступен")
                .font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.ink).padding(.top, 20)
            Text(model.modelsReady ? entry.statusText : "Для расшифровки нужны модели").font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.top, 12)
            Text("Русская речь · записи до 10 минут").font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 8)
            if !model.modelsReady {
                Button("Настроить модели") { model.models() }.buttonStyle(PrimaryButtonStyle(primary: false)).padding(.top, 20)
            }
            Button("Распознать") { model.transcribe(entry.id) }.buttonStyle(PrimaryButtonStyle()).disabled(model.busy).padding(.top, 12)
        }
        .padding(.bottom, 24)
    }

    private var segments: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Порядок", selection: $bySpeaker) {
                Text("По времени").tag(false)
                Text("По спикерам").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.bottom, 16)
            ForEach(Array(entry.orderedSegments(bySpeaker: bySpeaker).enumerated()), id: \.offset) { _, segment in
                VStack(alignment: .leading, spacing: 4) {
                    Text(Recording.speakerLabel(segment.speaker)).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                    Button(Format.time(segment.startMs) + "–" + Format.time(max(segment.startMs, segment.endMs))) {
                        model.play(entry.id, from: max(0, segment.startMs))
                    }
                    .font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted)
                    .frame(minHeight: 36)
                    .accessibilityLabel("Слушать фрагмент с " + Format.time(segment.startMs))
                    Text(segment.text.trimmingCharacters(in: .whitespaces)).font(.system(size: 16)).lineSpacing(4)
                        .foregroundStyle(Theme.ink).textSelection(.enabled)
                }
                .padding(.top, 16).padding(.bottom, 20)
                Divider1()
            }
        }
    }
}
