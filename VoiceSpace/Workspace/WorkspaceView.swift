import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceView: View {
    @ObservedObject var model: WorkspaceModel
    var account: () -> Void
    @State private var showImporter = false
    @State private var storageInfo = false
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
        .background(Theme.bg)
        .preferredColorScheme(.light)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio]) { model.importAudio($0) }
        .alert(item: $model.alert) { Alert(title: Text($0.title), message: Text($0.message), dismissButton: .default(Text("Понятно"))) }
        .confirmationDialog("Модели готовы", isPresented: $model.modelsMenu, titleVisibility: .visible) {
            Button("О моделях") { model.aboutModels() }
            Button("Проверить файлы") { model.verifyModels() }
            Button("Лицензии") { model.showLicenses() }
            Button("Закрыть", role: .cancel) { }
        }
        .alert("Включить расшифровку", isPresented: $model.downloadOffer) {
            Button(model.remainingModelBytes < model.totalModelBytes ? "Продолжить загрузку"
                   : "Скачать · " + SpeechModels.mb(model.totalModelBytes)) { model.downloadModels() }
            Button("Лицензии") { model.showLicenses() }
            Button("Позже", role: .cancel) { }
        } message: {
            Text("Русская речь и спикеры — на устройстве. Аудио не отправляется.\n\nСкачать: \(SpeechModels.mb(model.remainingModelBytes)). Дополнительно нужно 101 МБ свободного места.\nЗагрузка с Hugging Face; прерванную можно продолжить.")
        }
        .alert("Локальный режим", isPresented: $storageInfo) {
            Button("Понятно", role: .cancel) { }
        } message: {
            Text("Вход в аккаунт не требуется. Записи хранятся только на этом устройстве, отдельно от аккаунтов, и не отправляются на сервер. Интернет нужен для скачивания моделей. Удаление приложения удалит эти записи.")
        }
        .sheet(isPresented: Binding(get: { model.licenses != nil }, set: { if !$0 { model.licenses = nil } })) {
            NavigationStack {
                ScrollView { Text(model.licenses ?? "").font(.system(size: 13)).textSelection(.enabled).padding(20) }
                    .navigationTitle("Лицензии моделей и runtime").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Понятно") { model.licenses = nil } }
            }
        }
        .overlay { if let progress = model.progress { ProgressOverlay(progress: progress, cancel: model.cancelJob) } }
    }

    private var home: some View {
        VStack(spacing: 0) {
            HStack {
                Text("VoiceSpace").font(.system(size: 16)).foregroundStyle(Theme.ink)
                Spacer()
                Menu {
                    Button("Модели") { model.models() }
                    if model.localMode {
                        Button("О хранении записей") { storageInfo = true }
                        Button("Войти в аккаунт", action: account)
                    } else {
                        Button("Аккаунт", action: account)
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 18)).foregroundStyle(Theme.ink)
                        .frame(width: 48, height: 48).contentShape(Rectangle())
                }
                .accessibilityLabel("Меню")
                .disabled(model.recording)
            }
            .padding(.leading, 20).padding(.trailing, 8).frame(minHeight: 48)
            Divider1()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Мои записи").font(.system(size: 28)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                    Text(model.localMode ? "На этом устройстве" : model.displayName)
                        .font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.top, 8)
                    if !model.modelsReady { modelCard.padding(.top, 24) }
                    if model.recording { recordingPanel.padding(.top, 16) }
                    list.padding(.top, 16)
                }
                .padding(.horizontal, 24).padding(.top, 32).padding(.bottom, 24)
            }
        }
    }

    private var modelCard: some View {
        let layout = typeSize >= .accessibility1 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                 : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            modelCopy.frame(maxWidth: .infinity, alignment: .leading)
            modelAction
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
    }

    private var modelCopy: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Аудио → текст").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
            Text(model.modelStatus.isEmpty ? "Скачайте модели один раз, чтобы расшифровывать разговоры на устройстве" : model.modelStatus)
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var modelAction: some View {
        Button("Загрузить") { model.models() }
            .font(.system(size: 13)).foregroundStyle(Theme.ink).frame(minHeight: 48).padding(.horizontal, 12)
            .disabled(model.busy || model.recording)
            .accessibilityLabel("Загрузить модели. " + model.modelStatus)
    }

    private var recordingPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Идёт запись").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.recording)
            Text(Format.time(model.elapsedMs)).font(.system(size: 40).monospacedDigit()).foregroundStyle(Theme.ink).padding(.top, 12)
            // No generated animation: every filled pixel represents the real microphone amplitude.
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.border)
                    Capsule().fill(Theme.ink).frame(width: proxy.size.width * CGFloat(max(0, min(1, model.amplitude))))
                }
            }
            .frame(height: 6).padding(.vertical, 9).padding(.top, 16).accessibilityHidden(true)
            Text("Нажмите «Сохранить», чтобы завершить запись").font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.top, 8)
            Text("При выходе с экрана запись остановится. Запись — до 1 часа, расшифровка — до 10 минут")
                .font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 8)
        }
        .padding(.bottom, 24)
    }

    @ViewBuilder private var list: some View {
        if model.entries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Пока нет записей").font(.system(size: 24)).foregroundStyle(Theme.ink)
                Text("Сохраните разговор, к которому захочется вернуться").font(.system(size: 16)).foregroundStyle(Theme.muted).padding(.top, 12)
                Divider1().padding(.top, 24)
                Text("Записать").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink).padding(.top, 16)
                Text("Начните с микрофона внизу экрана").font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.top, 4)
                Text("Импортировать аудио").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink).padding(.top, 20)
                Text("Выберите готовый файл — до 1 часа и 256 МБ").font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.top, 4)
            }
            .padding(.top, 16).padding(.bottom, 40)
        } else {
            Text("Все записи · \(model.entries.count)").font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.bottom, 12)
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
        return Button { model.open(entry.id) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.displayTitle).font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.ink).multilineTextAlignment(.leading)
                Text(metadata).font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 8)
                Text(status).font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.top, 4)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.vertical, 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.recording || model.busy)
        .accessibilityLabel("\(entry.displayTitle). \(metadata). \(status). Открыть запись")
    }

    /// The same three destinations remain within reach in the library and transcript.
    private var dock: some View {
        VStack(spacing: 0) {
            Divider1()
            HStack(alignment: .bottom) {
                dockSlot(icon: "list.bullet", label: "Записи", description: "Список записей", size: 48,
                         fill: model.transcript == nil ? Theme.selected : Theme.bg, foreground: Theme.ink) { model.leaveTranscript() }
                    .disabled(model.busy)
                dockSlot(icon: model.recording ? "stop.fill" : "mic", label: model.recording ? "Сохранить" : "Записать",
                         description: model.recording ? "Остановить запись" : "Начать запись", size: 56,
                         fill: model.busy ? Theme.border : Theme.ink, foreground: Theme.bg) {
                    if model.transcript != nil { model.leaveTranscript() }
                    model.record()
                }
                .disabled(model.busy)
                dockSlot(icon: "square.and.arrow.down", label: "Импорт", description: "Импортировать аудио", size: 48,
                         fill: Theme.bg, foreground: Theme.ink) { showImporter = true }
                    .disabled(model.recording || model.busy)
                    .opacity(model.recording || model.busy ? 0.45 : 1)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .background(Theme.bg)
    }

    private func dockSlot(icon: String, label: String, description: String, size: CGFloat, fill: Color, foreground: Color,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 22, weight: .regular)).foregroundStyle(foreground)
                    .frame(width: size, height: size)
                    .background(RoundedRectangle(cornerRadius: size == 56 ? 28 : 16).fill(fill))
                Text(label).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(description)
    }
}

private struct ProgressOverlay: View {
    let progress: WorkspaceProgress
    let cancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                Text(progress.title).font(.system(size: 20)).foregroundStyle(Theme.ink)
                if let fraction = progress.fraction, !progress.cancelling {
                    ProgressView(value: fraction).tint(Theme.ink)
                } else {
                    ProgressView().progressViewStyle(.linear).tint(Theme.ink)
                }
                Text(progress.text).font(.system(size: 14)).foregroundStyle(Theme.muted)
                    .accessibilityAddTraits(.updatesFrequently)
                HStack {
                    Spacer()
                    Button("Отменить", action: cancel).disabled(progress.cancelling).foregroundStyle(Theme.ink).frame(minHeight: 44)
                }
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: 28).fill(Theme.bg))
            .padding(.horizontal, 28)
        }
        .accessibilityAddTraits(.isModal)
    }
}
