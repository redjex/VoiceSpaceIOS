import SwiftUI
import UniformTypeIdentifiers

/// Port of RecordingsView: tabs 0 Home, 1 Live chat, 2 Finished, 3 Settings; settings sub pages.
struct WorkspaceView: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var theme = AppTheme.shared
    @State private var subPage: Int = {
        #if DEBUG
        return UserDefaults.standard.integer(forKey: "VSPage")
        #else
        return 0
        #endif
    }()
    @State private var subParent = 0
    @State private var settingsReturnTab = 0
    @State private var showImporter = false
    @State private var legal = false
    /// Header: 10 + 46 + 12; dock: 8 + (4 + 62 + 4) + 16 (dp == pt).
    static let footerHeight: CGFloat = 94
    @State private var glow: Double = 0
    @State private var recordReveal: CGFloat = 0
    @State private var navigationPosition: CGFloat = 0
    @State private var topFade: Double = 0
    @State private var bottomFade: Double = 0

    var body: some View {
        GeometryReader { root in
            let insets = root.safeAreaInsets, bottomInset = Fonts.androidInset(insets.bottom)
            ZStack(alignment: .top) {
                background
                ScrollViewReader { reader in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            Color.clear.frame(height: 0).id("top")
                            content(width: root.size.width)
                            Color.clear.frame(height: 0).id("bottom")
                        }
                        .padding(.horizontal, 17)
                        .padding(.top, (model.tab == 3 && subPage == 0 ? insets.top : insets.top + headerHeight) + pageTop)
                        .padding(.bottom, bottomInset + Self.footerHeight + 20)
                        .id("\(model.tab)-\(subPage)")
                        .transition(.opacity)
                        .background(GeometryReader { content in
                            Color.clear.preference(key: ScrollExtent.self, value: content.frame(in: .named("workspace-scroll")))
                        })
                    }
                    .coordinateSpace(name: "workspace-scroll")
                    .onPreferenceChange(ScrollExtent.self) { frame in
                        // EdgeScrollView.updateFade: an edge fades only while there is content to scroll to.
                        let top: Double = frame.minY < -0.5 ? 1 : 0
                        let bottom: Double = frame.maxY > root.size.height + insets.top + insets.bottom + 0.5 ? 1 : 0
                        if top != topFade || bottom != bottomFade {
                            withAnimation(theme.motion ? .linear(duration: 0.2) : nil) { topFade = top; bottomFade = bottom }
                        }
                    }
                    .mask(EdgeFade(top: model.tab == 3 && subPage == 0 ? insets.top : insets.top + headerHeight, bottom: bottomInset + Self.footerHeight,
                                   topOpacity: topFade, bottomOpacity: bottomFade))
                    .onChange(of: model.transcript?.segments.count) { _, _ in
                        if model.tab == 1 && (model.recording || model.busy) { withAnimation { reader.scrollTo("bottom", anchor: .bottom) } }
                    }
                }
                .ignoresSafeArea()
                if model.tab == 1 { liveHint(width: root.size.width) }
                if subPage != 0 || model.tab != 3 {
                    topBar.padding(.top, insets.top)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                footer(width: root.size.width).padding(.bottom, bottomInset)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .ignoresSafeArea()
        }
        .preferredColorScheme(theme.light ? .light : .dark)
        .environment(\.locale, L.locale)
        .id(theme.language)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio]) { model.importAudio($0) }
        .fileExporter(isPresented: Binding(get: { model.exportPayload != nil }, set: { if !$0 { model.exportPayload = nil } }),
                      document: TextDocument(text: model.exportPayload?.text ?? ""), contentType: .plainText,
                      defaultFilename: (model.exportPayload?.name ?? "VoiceSpace") + ".txt") { result in
            if case .failure = result { model.message(L.s("op_export_title"), L.s("op_export_error")) }
        }
        .sheet(isPresented: Binding(get: { model.shareText != nil }, set: { if !$0 { model.shareText = nil } })) {
            ShareSheet(items: [model.shareText ?? ""])
        }
        .sheet(isPresented: $legal) { LegalSheet() }
        .overlay { if let dialog = model.dialog { MaterialDialogView(dialog: dialog) { model.dialog = nil } } }
        .overlay { if let progress = model.progress { ProgressDialog(progress: progress, cancel: model.cancelJob) } }
        .onChange(of: model.tab) { old, new in
            if new == 3 { settingsReturnTab = old }
            if new == 1 || new == 2 { subPage = 0; subParent = 0 }
            animateTab(new)
        }
        .onAppear { glow = model.tab == 1 ? 1 : 0; recordReveal = model.tab == 1 ? 1 : 0; navigationPosition = CGFloat(min(model.tab, 2)) }
    }

    /// Measured Android top bars: workspace header 70dp (48dp MaterialButton), settings page header 68dp.
    private var headerHeight: CGFloat { subPage != 0 ? 68 : 70 }
    private var pageTop: CGFloat { subPage != 0 ? 8 : model.tab == 3 ? 11 : model.tab == 1 ? 25 : 16 }

    private func animateTab(_ tab: Int) {
        let motion = theme.motion
        withAnimation(motion ? .timingCurve(0.22, 1, 0.36, 1, duration: 0.28) : nil) { if tab != 3 { navigationPosition = CGFloat(tab) } }
        withAnimation(motion ? .timingCurve(0.4, 0, 0.2, 1, duration: 0.32) : nil) { recordReveal = tab == 1 ? 1 : 0 }
        withAnimation(motion ? .easeOut(duration: 0.42) : nil) { glow = tab == 1 ? 1 : 0 }
    }

    func select(_ index: Int) {
        if model.tab == index { if subPage != 0 { subParent = 0; closePage() }; return }
        model.leaveTranscript()
        subPage = 0; subParent = 0
        withAnimation(theme.motion ? .easeOut(duration: 0.26) : nil) { model.tab = index }
    }

    func openPage(_ value: Int) {
        subParent = subPage
        withAnimation(theme.motion ? .easeOut(duration: 0.22) : nil) { subPage = value }
    }

    func closePage() {
        withAnimation(theme.motion ? .easeOut(duration: 0.22) : nil) { subPage = subParent; subParent = 0 }
    }

    /// Back gesture/navigation (RecordingsView.navigateBack).
    func navigateBack() {
        if subPage != 0 { closePage() } else if model.tab == 3 { select(settingsReturnTab) } else if model.tab != 0 { select(0) }
    }

    // MARK: Background

    private var background: some View {
        ZStack(alignment: .top) {
            theme.BG
            LinearGradient(colors: [theme.ACCENT, theme.ACCENT.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 457).opacity(glow)
        }
        .ignoresSafeArea()
    }

    // MARK: Header

    @ViewBuilder private var topBar: some View {
        if subPage != 0 {
            SettingsPages(model: model, workspace: self, legal: $legal).header(subPage)
                .padding(.horizontal, 17).padding(.top, 10).padding(.bottom, 12)
        } else {
            HStack(spacing: 0) {
                Button { select(3) } label: {
                    HStack(spacing: 0) {
                        AvatarView(name: model.displayName, url: model.avatarUrl).frame(width: 39, height: 39)
                        WText(L.s("ws_settings"), size: 17, bold: true, color: theme.INK).padding(.leading, 8)
                    }
                    .padding(.leading, 4).padding(.vertical, 4).padding(.trailing, 16)
                    .frame(minHeight: 46)
                    .background(Capsule().fill(theme.SURFACE))
                    .contentShape(Capsule())
                }
                .buttonStyle(PillPressStyle())
                .accessibilityLabel(L.s("ws_settings"))
                Spacer(minLength: 8)
                if model.tab == 1 {
                    let enabled = model.transcript != nil && !model.recording && !model.busy
                    Button { model.newChat() } label: {
                        HStack(spacing: 6) { Icon(name: "ic_dock_plus", tint: theme.ON).frame(width: 18, height: 18); Text(L.s("ws_new_chat")) }
                    }
                    .buttonStyle(VSButtonStyle(size: 17, minHeight: 46, foreground: theme.ON, horizontal: 18))
                    .disabled(!enabled).opacity(enabled ? 1 : 0.45)
                } else {
                    Button(L.s("ws_models")) { model.models() }
                        .buttonStyle(VSButtonStyle(size: 17, minHeight: 46, horizontal: 22))
                }
            }
            .padding(.horizontal, 17).padding(.top, 10).padding(.bottom, 12)
        }
    }

    // MARK: Pages

    @ViewBuilder private func content(width: CGFloat) -> some View {
        if subPage != 0 {
            SettingsPages(model: model, workspace: self, legal: $legal).page(subPage)
        } else {
            switch model.tab {
            case 0: HomePage(model: model, openPage: openPage)
            case 1: LivePage(model: model, width: width)
            case 2: LibraryPage(model: model, importAudio: { showImporter = true })
            default: SettingsPage(model: model, openPage: openPage)
            }
        }
    }

    @ViewBuilder private func liveHint(width: CGFloat) -> some View {
        let textless = model.transcript.map { $0.segments.isEmpty } ?? false
        if !model.recording && !model.busy && (model.transcript == nil || textless) {
            Text(L.s(textless ? "ws_no_text_found" : "ws_live_empty_hint")).font(theme.font(18, bold: false))
                .foregroundStyle(theme.INK).multilineTextAlignment(.center)
                .padding(.horizontal, 24).padding(.vertical, 16)
                .frame(width: min(340, width - 34), height: min(340, width - 34))
                .opacity(0.4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        }
    }

    // MARK: Dock

    private func footer(width: CGFloat) -> some View {
        let dockWidth = width > 500 ? 340 : max(1, width - 84)
        let growth = Self.smooth(min(1, recordReveal / 0.82))
        let diameter: CGFloat = 70
        let size = max(1, diameter * growth)
        let lit = model.recording || (model.transcript != nil && !model.recording && model.playback)
        let listen = model.transcript != nil && !model.recording
        return ZStack {
            dock.frame(width: dockWidth)
                .offset(x: -((width > 500 ? dockWidth + 78 : width - 6) - dockWidth) / 2 * recordReveal)
            Button {
                if let transcript = model.transcript, !model.recording { model.playRecording(transcript.id, from: 0) } else { model.record() }
            } label: {
                Icon(name: lit ? "ic_dock_stop" : listen ? "ic_dock_play" : "ic_lucide_mic",
                     tint: lit ? theme.ON : listen ? theme.ACCENT : theme.MUTED)
                    .frame(width: 26 * growth, height: 26 * growth)
                    .frame(width: size, height: size)
                    .background(Circle().fill(lit ? theme.ACCENT : theme.DOCK))
                    .overlay(Circle().strokeBorder(theme.STROKE, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(PillPressStyle())
            .frame(width: width > 500 ? dockWidth + 78 : width - 6, alignment: .trailing)
            .opacity(recordReveal <= 0 ? 0 : 1)
            .disabled(!(model.tab == 1 && (model.recording || !model.busy)))
            .accessibilityHidden(model.tab != 1)
            .accessibilityLabel(L.s(model.recording ? "ws_stop_recording" : listen ? (model.playback ? "ws_stop" : "ws_listen") : "ws_start_recording"))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8).padding(.bottom, 16)
    }

    private static func smooth(_ x: CGFloat) -> CGFloat { x * x * (3 - 2 * x) }

    private var dock: some View {
        let labels = [L.s("ws_home"), L.s("ws_live_chat"), L.s("ws_library")]
        let icons = ["figma_nav_home", "figma_nav_live", "figma_nav_list"]
        let sizes: [CGSize] = [CGSize(width: 25.93, height: 23.57), CGSize(width: 24, height: 23), CGSize(width: 22, height: 18)]
        return HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { i in
                Button { select(i) } label: {
                    VStack(spacing: 4) {
                        Icon(name: icons[i], tint: model.tab == i ? theme.ACCENT : theme.MUTED)
                            .frame(width: sizes[i].width, height: sizes[i].height).frame(width: 26, height: 24)
                        Text(labels[i]).font(theme.font(12, bold: true)).foregroundStyle(model.tab == i ? theme.ACCENT : theme.MUTED)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 2).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, minHeight: 62)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.tab == i ? L.s("ws_selected_destination", labels[i]) : labels[i])
            }
        }
        .padding(4)
        .background(alignment: .leading) {
            GeometryReader { proxy in
                if model.tab != 3 {
                    let slot = (proxy.size.width - 8) / 3
                    RoundedRectangle(cornerRadius: 40).fill(theme.SELECTED)
                        .frame(width: slot, height: proxy.size.height - 8)
                        .offset(x: 4 + navigationPosition * slot, y: 4)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 48).fill(theme.DOCK))
        .overlay(RoundedRectangle(cornerRadius: 48).strokeBorder(theme.STROKE, lineWidth: 1))
    }
}

/// Masks scrolling content under the header and dock (EdgeScrollView).
private struct ScrollExtent: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// EdgeScrollView masks: alpha 1 - opacity * strength, strength 1 at the edge and 199/255 at 65%.
private struct EdgeFade: View {
    let top: CGFloat
    let bottom: CGFloat
    var topOpacity: Double
    var bottomOpacity: Double
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(stops: [.init(color: .black.opacity(1 - topOpacity), location: 0),
                                   .init(color: .black.opacity(1 - topOpacity * 199 / 255), location: 0.65),
                                   .init(color: .black, location: 1)],
                           startPoint: .top, endPoint: .bottom).frame(height: top + 22)
            Color.black
            LinearGradient(stops: [.init(color: .black, location: 0),
                                   .init(color: .black.opacity(1 - bottomOpacity * 199 / 255), location: 0.35),
                                   .init(color: .black.opacity(1 - bottomOpacity), location: 1)],
                           startPoint: .top, endPoint: .bottom).frame(height: bottom + 22)
        }
        .ignoresSafeArea()
    }
}

struct PillPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(Capsule().fill(configuration.isPressed ? AppTheme.shared.RIPPLE : .clear))
            .scaleEffect(configuration.isPressed && AppTheme.shared.motion ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct TextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
