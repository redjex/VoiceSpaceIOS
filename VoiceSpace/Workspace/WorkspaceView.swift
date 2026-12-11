import SwiftUI
import UniformTypeIdentifiers

/// Port of RecordingsView: tabs 0 Home, 1 Live chat, 2 Finished, 3 Settings; in-app sub pages.
struct WorkspaceView: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var theme = AppTheme.shared
    @State private var settingsReturnTab = 0
    @State private var showImporter = false
    /// Header: 10 + 46 + 12; dock: 8 + (4 + 62 + 4) + 16 (dp == pt).
    static let footerHeight: CGFloat = 94
    @State private var glow: Double = 0
    @State private var recordReveal: CGFloat = 0
    @State private var navigationPosition: CGFloat = 0
    @State private var dropX: CGFloat?
    /// Set while the bubble is dragged and briefly after: the tab button where the drag began would
    /// otherwise fire on release (iOS keeps buttons pressed ~70pt outside) and undo the new selection.
    @State private var dropTapGuard = false
    /// Resets on cancellation as well as on release; SwiftUI calls onEnded only for the latter.
    @GestureState private var dropTouching = false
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
                            if !model.bannerTitle.isEmpty || !model.bannerMessage.isEmpty {
                                bannerCard
                            }
                            content(width: root.size.width)
                            Color.clear.frame(height: 0).id("bottom")
                        }
                        .padding(.horizontal, 17)
                        .padding(.top, (model.tab == 3 && model.subPage == 0 ? insets.top : insets.top + headerHeight) + pageTop)
                        .padding(.bottom, bottomInset + Self.footerHeight + 20)
                        .id("\(model.tab)-\(model.subPage)")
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
                    .mask(EdgeFade(top: model.tab == 3 && model.subPage == 0 ? insets.top : insets.top + headerHeight, bottom: bottomInset + Self.footerHeight,
                                   topOpacity: topFade, bottomOpacity: bottomFade))
                    .onChange(of: model.transcript?.segments.count) { _, _ in
                        if model.tab == 1 && model.subPage == 0 && (model.recording || model.busy) {
                            withAnimation { reader.scrollTo("bottom", anchor: .bottom) }
                        }
                    }
                }
                .ignoresSafeArea()
                if model.tab == 1 && model.subPage == 0 { liveHint(width: root.size.width) }
                if model.subPage != 0 || model.tab != 3 {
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
            switch result {
            case .success:
                model.setExportStatus(L.s("op_export_saved"), error: false)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    model.setExportStatus(L.s("op_export_error"), error: true)
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.shareText != nil }, set: { if !$0 { model.shareText = nil } })) {
            ShareSheet(items: [model.shareText ?? ""])
        }
        .onChange(of: model.tab) { old, new in
            if new == 3 { settingsReturnTab = old }
            animateTab(new)
        }
        .onChange(of: theme.language) { _, _ in
            model.refreshModels()
        }
        .onAppear {
            glow = model.tab == 1 ? 1 : 0; recordReveal = model.tab == 1 ? 1 : 0; navigationPosition = CGFloat(min(model.tab, 2))
            #if DEBUG
            // UI checks: -VSSlow 20 stretches tab animations, -VSSwitch n changes the tab after two seconds, -VSDrop 0...2 freezes the droplet.
            if UserDefaults.standard.object(forKey: "VSDrop") != nil {
                // Freeze the long-press droplet mid-drag at slot position VSDrop (0...2).
                let position = CGFloat(UserDefaults.standard.double(forKey: "VSDrop"))
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { navigationPosition = position; dropX = 1 }
            }
            if UserDefaults.standard.bool(forKey: "VSDragTest") {
                // Drag from the selected tab to the last one, then deliver the stray tap of the origin button.
                let slot = (min(340, root(width: UIScreen.main.bounds.width)) - 8) / 3
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { moveDrop(to: 4 + slot * 0.5, slot: slot) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { moveDrop(to: 4 + slot * 2.5, slot: slot) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.1) { endDrop(); if !dropTapGuard { select(0) } }
            }
            if UserDefaults.standard.object(forKey: "VSSwitch") != nil {
                let target = UserDefaults.standard.integer(forKey: "VSSwitch")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { select(target) }
            }
            #endif
        }
    }

    /// Measured Android top bars: workspace header 70dp (48dp MaterialButton), settings page header 68dp.
    private var headerHeight: CGFloat { model.subPage != 0 ? 68 : 70 }
    private var pageTop: CGFloat { model.subPage != 0 ? 8 : model.tab == 3 ? 11 : model.tab == 1 ? 25 : 16 }

    private static var slow: Double {
        #if DEBUG
        let value = UserDefaults.standard.double(forKey: "VSSlow"); return value > 0 ? value : 1
        #else
        return 1
        #endif
    }

    private func animateTab(_ tab: Int) {
        let motion = theme.motion, k = Self.slow
        withAnimation(motion ? .timingCurve(0.22, 1, 0.36, 1, duration: 0.28 * k) : nil) { if tab != 3 { navigationPosition = CGFloat(tab) } }
        withAnimation(motion ? .timingCurve(0.4, 0, 0.2, 1, duration: 0.32 * k) : nil) { recordReveal = tab == 1 ? 1 : 0 }
        withAnimation(motion ? .easeOut(duration: 0.42 * k) : nil) { glow = tab == 1 ? 1 : 0 }
    }

    func select(_ index: Int) {
        if model.tab == index {
            if model.subPage != 0 { model.resetPages(animated: true) }
            return
        }
        model.leaveTranscript()
        model.resetPages(animated: false)
        withAnimation(theme.motion ? .easeOut(duration: 0.26 * Self.slow) : nil) { model.tab = index }
    }

    func openPage(_ value: Int) {
        model.openPage(value)
    }

    func closePage() {
        model.closePage()
    }

    /// Back gesture/navigation (RecordingsView.navigateBack).
    func navigateBack() {
        if model.subPage != 0 { model.closePage() } else if model.tab == 3 { select(settingsReturnTab) } else if model.tab != 0 { select(0) }
    }

    // MARK: Banner

    private var bannerCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.bannerTitle.isEmpty {
                WText(model.bannerTitle, size: 16, bold: true, color: theme.INK)
            }
            if !model.bannerMessage.isEmpty {
                Text(model.bannerMessage)
                    .font(theme.font(14, bold: false))
                    .foregroundStyle(theme.MUTED)
                    .lineSpacing(14 * theme.scale * 0.18)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, model.bannerTitle.isEmpty ? 0 : 4)
            }
            HStack {
                Spacer(minLength: 0)
                Button(L.s("op_ok")) { model.dismissBanner() }
                    .buttonStyle(VSButtonStyle(primary: false, size: 14, minHeight: 42, fill: theme.OFF, foreground: theme.INK, horizontal: 18))
            }
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 28).fill(theme.SURFACE))
        .padding(.bottom, 12)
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
        if model.subPage != 0 {
            SettingsPages(model: model).header(model.subPage)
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
                    .buttonStyle(VSButtonStyle(size: 17, minHeight: 46, foreground: theme.ON, horizontal: 18, keepsColorWhenDisabled: true))
                    .disabled(!enabled).opacity(enabled ? 1 : 0.45)
                } else {
                    Button(L.s("ws_models")) { model.openModelsPage(recordingId: nil) }
                        .buttonStyle(VSButtonStyle(size: 17, minHeight: 46, horizontal: 22))
                }
            }
            .padding(.horizontal, 17).padding(.top, 10).padding(.bottom, 12)
        }
    }

    // MARK: Pages

    @ViewBuilder private func content(width: CGFloat) -> some View {
        if model.subPage != 0 {
            SettingsPages(model: model).page(model.subPage)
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

    /// Live chat: the dock and the record button keep clear of the rounded screen corners,
    /// with a tight gap between them (iOS corners are much rounder than Android's).
    private static let liveEdge: CGFloat = 16, liveGap: CGFloat = 6, recordDiameter: CGFloat = 70

    private func footer(width: CGFloat) -> some View {
        let wide = width > 500
        let restWidth = wide ? 340 : max(1, width - 84)
        let barWidth = wide ? 340 + Self.liveGap + Self.recordDiameter : max(1, width - 2 * Self.liveEdge)
        let liveWidth = wide ? 340 : max(1, barWidth - Self.liveGap - Self.recordDiameter)
        let dockWidth = restWidth + (liveWidth - restWidth) * recordReveal
        // Slide the dock from the centre to the bar's leading edge while it narrows.
        let shift = (barWidth - liveWidth) / 2 * recordReveal
        let growth = Self.smooth(min(1, recordReveal / 0.82))
        let size = max(1, Self.recordDiameter * growth)
        let lit = model.recording || (model.transcript != nil && !model.recording && model.playback)
        let listen = model.transcript != nil && !model.recording
        let canPlay = !listen || (model.transcript?.hasAudio ?? false)
        let recordEnabled = model.tab == 1 && (model.recording || (!model.busy && canPlay))
        return DockGlassContainer(spacing: Self.liveGap) {
          ZStack {
            dock(width: dockWidth).frame(width: dockWidth).offset(x: -shift)
            if recordReveal > 0.001 {
            Button {
                if let transcript = model.transcript, !model.recording { model.playRecording(transcript.id, from: 0) } else { model.record() }
            } label: {
                Icon(name: lit ? "ic_dock_stop" : listen ? "ic_dock_play" : "ic_lucide_mic",
                     tint: lit ? theme.ON : listen ? theme.ACCENT : theme.MUTED)
                    .frame(width: 26 * growth, height: 26 * growth)
                    .frame(width: size, height: size)
                    .modifier(DockGlass(shape: Circle(), fill: lit ? theme.ACCENT : theme.DOCK, tint: lit ? theme.ACCENT : nil))
                    .contentShape(Circle())
            }
            .buttonStyle(PillPressStyle())
            .frame(width: barWidth, alignment: .trailing)
            .disabled(!recordEnabled)
            .opacity(listen && !canPlay ? 0.45 : 1)
            .accessibilityHidden(model.tab != 1)
            .accessibilityLabel(L.s(model.recording ? "ws_stop_recording" : listen ? (model.playback ? "ws_stop" : "ws_listen") : "ws_start_recording"))
            }
          }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topLeading) { droplet(width: dockWidth, shift: shift, screen: width) }
        .padding(.top, 8).padding(.bottom, 16)
    }

    #if DEBUG
    private func root(width: CGFloat) -> CGFloat { width > 500 ? 340 : max(1, width - 84) }
    #endif

    private static func smooth(_ x: CGFloat) -> CGFloat { x * x * (3 - 2 * x) }

    /// Selected slot under the finger while the droplet is dragged (nil when idle).
    private var dragSlot: Int? { dropX.map { _ in Int(navigationPosition.rounded()) } }

    private func tabLabel(_ i: Int, active: Bool) -> some View {
        let labels = [L.s("ws_home"), L.s("ws_live_chat"), L.s("ws_library")]
        let icons = ["figma_nav_home", "figma_nav_live", "figma_nav_list"]
        let sizes: [CGSize] = [CGSize(width: 25.93, height: 23.57), CGSize(width: 24, height: 23), CGSize(width: 22, height: 18)]
        let k = min(max(i, 0), 2)
        return VStack(spacing: 4) {
            Icon(name: icons[k], tint: active ? theme.ACCENT : theme.MUTED)
                .frame(width: sizes[k].width, height: sizes[k].height).frame(width: 26, height: 24)
            Text(labels[k]).font(theme.font(12, bold: true)).foregroundStyle(active ? theme.ACCENT : theme.MUTED)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 2)
    }

    private func dock(width: CGFloat) -> some View {
        let labels = [L.s("ws_home"), L.s("ws_live_chat"), L.s("ws_library")]
        let icons = ["figma_nav_home", "figma_nav_live", "figma_nav_list"]
        let sizes: [CGSize] = [CGSize(width: 25.93, height: 23.57), CGSize(width: 24, height: 23), CGSize(width: 22, height: 18)]
        let slot = max(1, (width - 8) / 3)
        let active = dragSlot ?? model.tab
        return HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { i in
                Button { if !dropTapGuard { select(i) } } label: {
                    VStack(spacing: 4) {
                        // Both colours stay in the hierarchy so a tab change never swaps the views:
                        // text and icons then move together with the dock (no separate text animation).
                        ZStack {
                            Icon(name: icons[i], tint: theme.MUTED).opacity(active == i ? 0 : 1)
                            Icon(name: icons[i], tint: theme.ACCENT).opacity(active == i ? 1 : 0)
                        }
                        .frame(width: sizes[i].width, height: sizes[i].height).frame(width: 26, height: 24)
                        ZStack {
                            Text(labels[i]).foregroundStyle(theme.MUTED).opacity(active == i ? 0 : 1)
                            Text(labels[i]).foregroundStyle(theme.ACCENT).opacity(active == i ? 1 : 0)
                        }
                        .font(theme.font(12, bold: true)).lineLimit(1).minimumScaleFactor(0.8)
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
        .background(alignment: .topLeading) {
            GeometryReader { proxy in
                if model.tab != 3 && dropX == nil {
                    RoundedRectangle(cornerRadius: 40).fill(theme.SELECTED)
                        .frame(width: slot, height: max(1, proxy.size.height - 8))
                        .offset(x: 4 + navigationPosition * slot, y: 4)
                }
            }
        }
        .modifier(DockGlass(shape: RoundedRectangle(cornerRadius: 48), fill: theme.DOCK))
        .simultaneousGesture(dropGesture(slot: slot))
        .simultaneousGesture(selectedDragGesture(slot: slot))
        .onChange(of: dropTouching) { _, touching in if !touching { endDrop() } }
        .animation(nil, value: model.tab)
    }

    /// Long-press lens, drawn outside the glass container so it stays a separate droplet
    /// over the tabs instead of merging into the dock's glass.
    private func droplet(width: CGFloat, shift: CGFloat, screen: CGFloat) -> some View {
        let slot = max(1, (width - 8) / 3)
        let left = (screen - width) / 2 - shift
        return ZStack(alignment: .topLeading) {
            if dropX != nil {
                // Like the system tab bar lens: the tab under the finger is drawn sharp on top of the glass.
                DockDroplet(fallback: theme.SELECTED)
                    .overlay(alignment: .leading) {
                        // The tab row continues under the lens and is magnified with it.
                        HStack(spacing: 0) {
                            ForEach(0..<3, id: \.self) { i in
                                tabLabel(i, active: i == (dragSlot ?? model.tab)).frame(width: slot)
                            }
                        }
                        .offset(x: -navigationPosition * slot)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 40))
                    .frame(width: slot, height: 62)
                    .scaleEffect(CGSize(width: 1.14, height: 1.18))
                    .offset(x: left + 4 + navigationPosition * slot, y: 4)
                    .transition(.scale(scale: 0.86).combined(with: .opacity))
            }
        }
        .frame(width: screen, height: 70, alignment: .topLeading)
        .allowsHitTesting(false)
        .animation(theme.motion ? .spring(response: 0.3, dampingFraction: 0.72) : nil, value: dropX != nil)
    }

    /// Long press lifts the selection into a droplet that follows the finger; release opens the tab under it.
    private func dropGesture(slot: CGFloat) -> some Gesture {
        LongPressGesture(minimumDuration: 0.25)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                moveDrop(to: drag?.location.x ?? (4 + (CGFloat(min(model.tab, 2)) + 0.5) * slot), slot: slot)
            }
            .updating($dropTouching) { _, touching, _ in touching = true }
            .onEnded { _ in endDrop() }
    }

    /// Dragging that starts on the selected tab picks the bubble up immediately, without a long press.
    private func selectedDragGesture(slot: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .onChanged { value in
                let start = Int(min(2, max(0, (value.startLocation.x - 4) / slot)))
                guard dropX != nil || (model.tab != 3 && start == model.tab) else { return }
                moveDrop(to: value.location.x, slot: slot)
            }
            .updating($dropTouching) { _, touching, _ in touching = true }
            .onEnded { _ in endDrop() }
    }

    private func moveDrop(to x: CGFloat, slot: CGFloat) {
        let position = min(2, max(0, (x - 4) / slot - 0.5))
        if dropX == nil {
            dropTapGuard = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            withAnimation(theme.motion ? .spring(response: 0.25, dampingFraction: 0.75) : nil) { navigationPosition = position }
        } else {
            if Int(position.rounded()) != Int(navigationPosition.rounded()) { UISelectionFeedbackGenerator().selectionChanged() }
            navigationPosition = position
        }
        dropX = x
    }

    private func endDrop() {
        guard dropX != nil else { return }
        let target = Int(navigationPosition.rounded())
        dropX = nil
        withAnimation(theme.motion ? .timingCurve(0.22, 1, 0.36, 1, duration: 0.28) : nil) { navigationPosition = CGFloat(target) }
        if target != model.tab { select(target) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { dropTapGuard = false }
    }
}

/// System Liquid Glass (iOS 26+) for the dock surfaces; earlier systems keep the Android-drawn fill and stroke.
private struct DockGlass<S: Shape>: ViewModifier {
    @ObservedObject private var theme = AppTheme.shared
    let shape: S
    let fill: Color
    var tint: Color? = nil

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(tint).interactive(), in: shape)
        } else {
            content.background(shape.fill(fill)).overlay(shape.stroke(theme.STROKE, lineWidth: 1))
        }
    }
}

/// Lets the dock and the record button blend and morph into each other as real glass does.
private struct DockGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content
    var body: some View {
        if #available(iOS 26.0, *) { GlassEffectContainer(spacing: spacing) { content } } else { content }
    }
}

/// Selection lifted under the finger: a Liquid Glass lens on iOS 26+, a raised pill before.
private struct DockDroplet: View {
    let fallback: Color
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 40)
        if #available(iOS 26.0, *) {
            Color.clear.glassEffect(.regular.interactive(), in: shape)
        } else {
            shape.fill(fallback)
                .overlay(shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        }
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
