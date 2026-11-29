import SwiftUI
import UniformTypeIdentifiers

/// Port of RecordingsView: Material Components workspace metrics (dp == pt).
struct WorkspaceView: View {
    @ObservedObject var model: WorkspaceModel
    var account: () -> Void
    @State private var showImporter = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            if let entry = model.transcript {
                TranscriptView(model: model, entry: entry)
            } else {
                home
            }
            dock
        }
        .background(Theme.bg.ignoresSafeArea())
        .preferredColorScheme(.light)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio]) { model.importAudio($0) }
        .materialDialog($model.dialog)
        .overlay { if let progress = model.progress { ProgressDialog(progress: progress, cancel: model.cancelJob) } }
    }

    private var home: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("VoiceSpace").font(Theme.sans(16)).foregroundStyle(Theme.ink)
                Spacer()
                Menu {
                    Button("Модели") { model.models() }
                    if model.localMode {
                        Button("О хранении записей") { model.storageInfo() }
                        Button("Войти в аккаунт", action: account)
                    } else {
                        Button("Аккаунт", action: account)
                    }
                } label: {
                    VStack(spacing: 3) { ForEach(0..<3, id: \.self) { _ in Circle().fill(Theme.ink).frame(width: 4, height: 4) } }
                        .frame(width: 48, height: 48).contentShape(Rectangle())
                }
                .accessibilityLabel("Ещё")
                .disabled(model.recording)
            }
            .padding(.leading, 16).padding(.trailing, 8).frame(height: 56)
            Divider1()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    MText("Мои записи", 28).accessibilityAddTraits(.isHeader)
                    MText(model.localMode ? "На этом устройстве" : model.displayName, 14, Theme.muted).padding(.top, 8)
                    if !model.modelsReady { modelCard.padding(.top, 24) }
                    Color.clear.frame(height: 16)
                    if model.recording { recordingPanel }
                    list
                }
                .padding(.horizontal, 24).padding(.top, 32).padding(.bottom, 24)
            }
        }
    }

    private var modelCard: some View {
        let large = typeSize >= .accessibility1
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                MText("Аудио → текст", 14, medium: true)
                MText(model.modelStatus.isEmpty ? "Скачайте модели один раз, чтобы расшифровывать разговоры на устройстве" : model.modelStatus,
                      13, Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { model.models() } label: {
                Text("Загрузить").font(Theme.sans(13))
                    .foregroundStyle(model.busy || model.recording ? Theme.disabled : Theme.accent)
                    .padding(12).frame(minHeight: 48).contentShape(Rectangle())
            }
            .buttonStyle(RippleStyle(radius: 12))
            .disabled(model.busy || model.recording)
            .accessibilityLabel("Загрузить модели. " + model.modelStatus)
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
    }

    private var recordingPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            MText("Идёт запись", 14, Theme.recording, medium: true)
            Text(Format.time(model.elapsedMs)).font(Theme.sans(40).monospacedDigit()).foregroundStyle(Theme.ink).padding(.top, 12)
            // No generated animation: every filled pixel represents the real microphone amplitude.
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(Theme.border)
                    RoundedRectangle(cornerRadius: 3).fill(Theme.ink)
                        .frame(width: proxy.size.width * CGFloat(max(0, min(1, model.amplitude))))
                }
                .frame(height: 6).frame(maxHeight: .infinity)
            }
            .frame(height: 24).padding(.top, 16).accessibilityHidden(true)
            MText("Нажмите «Сохранить», чтобы завершить запись", 14, Theme.muted).padding(.top, 8)
            MText("При выходе с экрана запись остановится. Запись — до 1 часа, расшифровка — до 10 минут", 13, Theme.muted).padding(.top, 8)
        }
        .padding(.bottom, 24)
    }

    @ViewBuilder private var list: some View {
        if model.entries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                MText("Пока нет записей", 24)
                MText("Сохраните разговор, к которому захочется вернуться", 16, Theme.muted).padding(.top, 12)
                Divider1().padding(.top, 24)
                MText("Записать", 14, medium: true).padding(.top, 16)
                MText("Начните с микрофона внизу экрана", 14, Theme.muted).padding(.top, 4)
                MText("Импортировать аудио", 14, medium: true).padding(.top, 20)
                MText("Выберите готовый файл — до 1 часа и 256 МБ", 14, Theme.muted).padding(.top, 4)
            }
            .padding(.top, 32).padding(.bottom, 40)
        } else {
            MText("Все записи · \(model.entries.count)", 12, Theme.muted).padding(.bottom, 12)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(model.entries) { entry in
                    row(entry)
                    Divider1()
                }
            }
        }
    }

    private func row(_ entry: Recording) -> some View {
        let metadata = Format.time(entry.durationMs) + " · " + Format.date(entry.createdAt)
        let speakers = entry.actualSpeakerCount
        let status = entry.statusText + (speakers > 0 ? " · Спикеров: ≈\(speakers)" : "")
        return Button { if !model.recording && !model.busy { model.open(entry.id) } } label: {
            VStack(alignment: .leading, spacing: 0) {
                MText(entry.displayTitle, 18, medium: true)
                MText(metadata, 13, Theme.muted).padding(.top, 8)
                MText(status, 12, Theme.muted).padding(.top, 4)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.vertical, 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(RippleStyle())
        .accessibilityLabel("\(entry.displayTitle). \(metadata). \(status). Открыть запись")
    }

    /// The same three destinations remain within reach in the library and transcript.
    private var dock: some View {
        VStack(spacing: 0) {
            Divider1()
            HStack(alignment: .center, spacing: 0) {
                dockSlot(icon: .list, label: "Записи", description: "Список записей", size: 48, radius: 16,
                         fill: model.transcript == nil ? Theme.selected : Theme.bg, tint: Theme.ink, enabled: !model.busy) { model.leaveTranscript() }
                dockSlot(icon: model.recording ? .stop : .mic, label: model.recording ? "Сохранить" : "Записать",
                         description: model.recording ? "Остановить запись" : "Начать запись", size: 56, radius: 28,
                         fill: Theme.ink, tint: Theme.bg, enabled: !model.busy) {
                    if model.transcript != nil { model.leaveTranscript() }
                    model.record()
                }
                dockSlot(icon: .importAudio, label: "Импорт", description: "Импортировать аудио", size: 48, radius: 16,
                         fill: Theme.bg, tint: Theme.ink, enabled: !model.recording && !model.busy) { showImporter = true }
                    .opacity(model.recording || model.busy ? 0.45 : 1)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .background(Theme.bg)
    }

    private func dockSlot(icon: AppIcon, label: String, description: String, size: CGFloat, radius: CGFloat,
                          fill: Color, tint: Color, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 0) {
                IconView(icon: icon, size: 24, color: enabled ? tint : Theme.disabled)
                    .frame(width: size, height: size)
                    .background(RoundedRectangle(cornerRadius: radius).fill(enabled ? fill : Theme.ink.opacity(0.12)))
                Text(label).font(Theme.sans(12)).foregroundStyle(Theme.muted).padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(description)
    }
}

/// Port of the Android progress dialog: title, 6dp bar, status text and a cancel button.
private struct ProgressDialog: View {
    let progress: WorkspaceProgress
    let cancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Text(progress.title).font(Theme.sans(24)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 16)
                VStack(alignment: .leading, spacing: 12) {
                    Group {
                        if let fraction = progress.fraction, !progress.cancelling {
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Theme.ink.opacity(0.12))
                                    Capsule().fill(Theme.accent).frame(width: proxy.size.width * fraction)
                                }
                            }
                        } else {
                            IndeterminateBar()
                        }
                    }
                    .frame(height: 6)
                    Text(progress.text).font(Theme.sans(14)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                .padding(24)
                HStack {
                    Spacer()
                    Button(action: cancel) {
                        Text("Отменить").font(Theme.sans(14, medium: true))
                            .foregroundStyle(progress.cancelling ? Theme.ink.opacity(0.38) : Theme.ink)
                            .padding(.horizontal, 12).frame(minHeight: 40).contentShape(Rectangle())
                    }
                    .buttonStyle(RippleStyle(radius: 20))
                    .disabled(progress.cancelling)
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
            .frame(minWidth: 280, maxWidth: 560)
            .background(RoundedRectangle(cornerRadius: 28).fill(Theme.dialog))
            .padding(.horizontal, 24)
        }
        .accessibilityAddTraits(.isModal)
    }
}

private struct IndeterminateBar: View {
    @State private var phase: CGFloat = -0.4
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.12))
                Capsule().fill(Theme.accent).frame(width: proxy.size.width * 0.4).offset(x: proxy.size.width * phase)
            }
            .clipShape(Capsule())
        }
        .onAppear { withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1 } }
    }
}
