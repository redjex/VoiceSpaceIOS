import SwiftUI

// MARK: Shared pieces (RecordingsView.settingsCard / settingsRow / cardEdges)

/// SURFACE card, 40dp corners; first/last rows get 8dp extra (cardEdges).
struct SettingsCard<Content: View>: View {
    @ObservedObject var theme = AppTheme.shared
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 40).fill(theme.SURFACE))
            .clipShape(RoundedRectangle(cornerRadius: 40))
    }
}

struct CardDivider: View {
    var left: CGFloat = 100
    var body: some View { Rectangle().fill(AppTheme.shared.LINE).frame(height: 1).padding(.leading, left).padding(.trailing, 14) }
}

/// 50dp badge on a 25dp-radius fill.
struct Badge: View {
    let image: String
    var inset: CGFloat = 10
    var fill: Color
    var tint: Color? = nil
    var imageOpacity: Double = 1
    var body: some View {
        Icon(name: image, tint: tint).opacity(imageOpacity).padding(inset)
            .frame(width: 50, height: 50).background(RoundedRectangle(cornerRadius: 25).fill(fill))
            .accessibilityHidden(true)
    }
}

/// A 74dp row: badge, 17sp title (+ 15sp subtitle), trailing accessory.
struct SettingsRow<Leading: View, Trailing: View>: View {
    @ObservedObject var theme = AppTheme.shared
    let title: String
    var subtitle: String? = nil
    var titleColor: Color? = nil
    var compact = false
    var action: (() -> Void)? = nil
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        let row = HStack(spacing: 0) {
            leading.frame(width: 50, height: 50)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(theme.font(17, bold: true)).foregroundStyle(titleColor ?? theme.INK).fixedSize(horizontal: false, vertical: true)
                if let subtitle { Text(subtitle).font(theme.font(15, bold: false)).foregroundStyle(theme.MUTED).fixedSize(horizontal: false, vertical: true) }
                extra
            }
            .padding(.leading, compact ? 12 : 22).padding(.trailing, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.leading, compact ? 14 : 20).padding(.trailing, 14).padding(.vertical, 7)
        .frame(minHeight: 74)
        .contentShape(Rectangle())
        if let action {
            Button(action: action) { row }.buttonStyle(RowPressStyle())
        } else { row.accessibilityElement(children: .combine) }
    }

    var extra: some View { EmptyView() }
}

struct Chevron: View {
    var body: some View { Image("figma_chevron").resizable().frame(width: 20, height: 20).accessibilityHidden(true) }
}

// MARK: Home

struct HomePage: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var theme = AppTheme.shared
    let openPage: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Image("figma_world_map").resizable().scaledToFit().padding(.top, 12).padding(.bottom, 13)
                    .frame(maxWidth: .infinity).frame(height: 196).background(theme.ACCENT).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(L.s("ws_transcription")).font(theme.font(20, bold: true)).foregroundStyle(theme.INK)
                    Text(L.s("ws_transcription_description")).font(theme.font(15, bold: false)).foregroundStyle(theme.MUTED)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                    Button(L.s(model.recording ? "ws_stop_recording" : "ws_try")) { model.record() }
                        .buttonStyle(VSButtonStyle(size: 20, minHeight: 60, wide: true))
                        .disabled(!(model.recording || !model.busy)).opacity(model.recording || !model.busy ? 1 : 0.45)
                        .padding(.top, 15)
                        .accessibilityLabel(L.s(model.recording ? "ws_save_recording" : "ws_start_recording"))
                }
                .padding(.horizontal, 12).padding(.top, 7).padding(.bottom, 10)
            }
            .background(RoundedRectangle(cornerRadius: 40).fill(theme.SURFACE))
            .clipShape(RoundedRectangle(cornerRadius: 40))
            SettingsCard {
                helpRow(L.s("ws_privacy"), L.s("ws_privacy_subtitle"), "figma_members") { openPage(SettingsPages.privacy) }
                CardDivider()
                helpRow(L.s("ws_faq"), L.s("ws_faq_subtitle"), "figma_crown") { openPage(SettingsPages.faq) }
            }
            .padding(.top, 20)
        }
    }

    private func helpRow(_ title: String, _ subtitle: String, _ image: String, action: @escaping () -> Void) -> some View {
        SettingsRow(title: title, subtitle: subtitle, action: action) {
            Badge(image: image, inset: 6, fill: theme.ACCENT)
        } trailing: { Chevron() }
    }
}

// MARK: Live chat

struct LivePage: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var theme = AppTheme.shared
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.recording {
                Text(Format.clock(model.elapsedMs)).font(theme.font(12, bold: true).monospacedDigit()).foregroundStyle(theme.INK)
            }
            if !state.isEmpty {
                Text(state).font(theme.font(13, bold: false)).foregroundStyle(theme.MUTED).accessibilityAddTraits(.updatesFrequently)
            }
            Color.clear.frame(height: 8)
            if model.busy && !model.recording {
                Button(L.s("ws_cancel_processing")) { model.cancelJob() }
                    .buttonStyle(VSButtonStyle(primary: false, wide: true)).padding(.bottom, 16)
            }
            if let transcript = model.transcript {
                ForEach(Array(transcript.segments.enumerated()), id: \.offset) { _, segment in
                    if !segment.text.trimmingCharacters(in: .whitespaces).isEmpty { bubble(segment) }
                }
                if !model.recording && !model.busy && !transcript.exportText.isEmpty {
                    Button { model.exportChat(title: transcript.title, text: transcript.exportHeader + transcript.exportText) } label: {
                        HStack(spacing: 8) { Icon(name: "ic_lucide_upload", tint: theme.INK).frame(width: 22, height: 22); Text(L.s("ws_export_chat")) }
                    }
                    .buttonStyle(VSButtonStyle(primary: false, wide: true)).padding(.top, 5)
                }
            }
            if (model.recording || model.busy) && !unavailable {
                HStack(spacing: 8) {
                    ForEach(Array((theme.light ? [0xFFC4C4C6, 0xFF99999F, theme.inkHex] : [0xFF99999F, 0xFFC4C4C6, theme.inkHex]).enumerated()), id: \.offset) { _, color in
                        Circle().fill(Color(hex: UInt32(color))).frame(width: 10, height: 10)
                    }
                }
                .frame(width: 80, height: 33).background(RoundedRectangle(cornerRadius: 20).fill(theme.SURFACE))
                .accessibilityLabel(L.s("ws_recognition_running"))
            }
        }
    }

    private func bubble(_ segment: Segment) -> some View {
        let right = segment.speaker == "2"
        let available = width
        let bubbleWidth = max(1, min(available - 34, (available * 278 / 402).rounded()))
        return VStack(alignment: .leading, spacing: 0) {
            Text(Recording.speakerName(segment.speaker)).font(theme.font(10, bold: true))
                .foregroundStyle(right ? Color.white.opacity(0x8F / 255) : theme.MUTED)
            Text(segment.text.trimmingCharacters(in: .whitespaces)).font(theme.font(20, bold: true))
                .foregroundStyle(right ? theme.ON : theme.INK).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
        .padding(.leading, 13).padding(.trailing, 13).padding(.top, 11).padding(.bottom, 12)
        .frame(width: bubbleWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 25).fill(right ? theme.ACCENT : theme.SURFACE))
        .frame(maxWidth: .infinity, alignment: right ? .trailing : .leading)
        .padding(.bottom, 11)
        .transition(.opacity)
    }

    private var unavailable: Bool {
        let status = model.liveStatus.lowercased()
        return status.contains("недоступен") || status.contains("unavailable")
    }

    private var preparing: Bool {
        let status = model.liveStatus.lowercased()
        return ["загружаем", "готовим", "loading", "preparing"].contains { status.contains($0) }
    }

    private var state: String {
        let status = model.liveStatus
        if unavailable { return L.s(model.recording ? "ws_unavailable_recording" : "ws_unavailable_saved") }
        if preparing { return L.s("ws_preparing") }
        if model.recording { return status.isEmpty ? L.s("op_live_running") : status }
        if model.busy {
            if status.hasPrefix("Diarization ") { return L.s("op_separating_speakers") + " " + status.dropFirst(12) }
            return status.isEmpty ? L.s("ws_processing") : status
        }
        guard let transcript = model.transcript else { return "" }
        if transcript.status == "speaker_error" { return L.s("op_speaker_retry") }
        if transcript.status == "failed" { return L.s("op_transcription_retry") }
        return ""
    }
}

// MARK: Finished recordings

struct LibraryPage: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var theme = AppTheme.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    let importAudio: () -> Void

    private var compact: Bool { theme.text >= 3 || typeSize >= .accessibility1 }

    var body: some View {
        let items = model.entries.filter { $0.status != "recording" }.sorted { $0.createdAt > $1.createdAt }
        VStack(alignment: .leading, spacing: 0) {
            if items.isEmpty { empty } else {
                let total = items.reduce(Int64(0)) { $0 + max(0, $1.durationMs) }
                let count = L.plural("lib_count", items.count)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        Badge(image: "library_waveform", inset: 13, fill: theme.ACCENT, tint: .white)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(L.s("ws_library")).font(theme.font(23, bold: true)).foregroundStyle(theme.INK)
                            Text(total > 0 ? L.s("lib_summary", count, Format.duration(total)) : count).font(theme.font(15, bold: false)).foregroundStyle(theme.MUTED)
                        }
                        .padding(.leading, 13).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 6).padding(.trailing, 9)
                    importButton(compact: compact).padding(.top, 15)
                }
                .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 14)
                .background(RoundedRectangle(cornerRadius: 40).fill(theme.SURFACE))
                ForEach(groups(items), id: \.day) { group in
                    if group.label.isEmpty { Color.clear.frame(height: 10) } else {
                        Text(group.label).font(theme.font(15, bold: true)).foregroundStyle(theme.MUTED)
                            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
                    }
                    SettingsCard {
                        ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { CardDivider(left: compact ? 84 : 100) }
                            row(entry, day: group.label)
                        }
                    }
                }
            }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image("library_empty_art").renderingMode(.template).resizable().scaledToFit().foregroundStyle(.white)
                .padding(.vertical, compact ? 30 : 42).frame(maxWidth: .infinity).frame(height: compact ? 124 : 160)
                .background(theme.ACCENT).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(L.s("lib_empty_title")).font(theme.font(20, bold: true)).foregroundStyle(theme.INK)
                Text(L.s("lib_empty_text")).font(theme.font(13, bold: false)).foregroundStyle(theme.MUTED)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                importButton(compact: compact).padding(.top, 15)
            }
            .padding(.horizontal, 12).padding(.top, 7).padding(.bottom, 14)
        }
        .background(RoundedRectangle(cornerRadius: 40).fill(theme.SURFACE))
        .clipShape(RoundedRectangle(cornerRadius: 40))
    }

    private func importButton(compact: Bool) -> some View {
        let enabled = !model.recording && !model.busy
        return Button(action: importAudio) {
            HStack(spacing: 10) { Icon(name: "ic_lucide_upload", tint: enabled ? theme.ON : theme.MUTED).frame(width: 22, height: 22); Text(L.s("ws_import")) }
        }
        .buttonStyle(VSButtonStyle(size: compact ? 17 : 20, minHeight: 60, fill: enabled ? theme.ACCENT : theme.OFF, wide: true))
        .frame(maxWidth: .infinity).disabled(!enabled)
    }

    private struct Group { let day: Int64; let label: String; var entries: [Recording] }

    private func groups(_ items: [Recording]) -> [Group] {
        var result: [Group] = []
        let calendar = Calendar.current, now = Date()
        for entry in items {
            let date = Date(timeIntervalSince1970: Double(entry.createdAt) / 1000)
            let day = entry.createdAt > 0 ? Int64(calendar.startOfDay(for: date).timeIntervalSince1970) : 0
            if let last = result.last, last.day == day { result[result.count - 1].entries.append(entry); continue }
            result.append(Group(day: day, label: label(entry.createdAt, now: now), entries: [entry]))
        }
        return result
    }

    private func label(_ createdAt: Int64, now: Date) -> String {
        guard createdAt > 0 else { return "" }
        let calendar = Calendar.current, date = Date(timeIntervalSince1970: Double(createdAt) / 1000)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return L.s("lib_today") }
        if days == 1 { return L.s("lib_yesterday") }
        let formatter = DateFormatter(); formatter.locale = L.locale
        formatter.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "dMMMM" : "dMMMMy")
        return formatter.string(from: date)
    }

    private func row(_ entry: Recording, day: String) -> some View {
        let kind = entry.kind
        let title = entry.title.trimmingCharacters(in: .whitespaces).isEmpty ? L.s("ws_conversation") : entry.title.trimmingCharacters(in: .whitespaces)
        let status = L.s(kind == .text ? "ws_with_text" : kind == .processing ? "ws_processing" : kind == .noSpeech ? "lib_state_no_speech"
                         : kind == .unfinished ? "lib_state_unfinished" : "ws_audio")
        let formatter = DateFormatter(); formatter.locale = L.locale
        formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") == true ? "h:mm a" : "HH:mm"
        let clock = entry.createdAt <= 0 ? "" : formatter.string(from: Date(timeIntervalSince1970: Double(entry.createdAt) / 1000))
        let length = entry.durationMs > 0 ? Format.duration(entry.durationMs) : ""
        var prefix = ""
        if !clock.isEmpty { prefix += clock + " · " }
        if !length.isEmpty { prefix += length + " · " }
        let accent = kind == .text || kind == .processing
        let enabled = !model.recording && !model.busy
        var spoken = title
        if !day.isEmpty { spoken += ", " + day }
        spoken += ", " + (prefix + status).replacingOccurrences(of: " · ", with: ", ")
        return Button { model.openRecording(entry.id) } label: {
            HStack(spacing: 0) {
                Badge(image: kind == .text ? "library_text" : kind == .processing ? "library_clock" : "library_waveform", inset: 13,
                      fill: kind == .text ? theme.ACCENT : theme.OFF, tint: kind != .text && theme.light ? theme.MUTED : .white)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(theme.font(17, bold: true)).foregroundStyle(theme.INK).lineLimit(2)
                    (Text(prefix) + Text(status).foregroundColor(accent ? theme.ACCENT : theme.MUTED))
                        .font(theme.font(15, bold: false)).foregroundStyle(theme.MUTED)
                }
                .padding(.leading, compact ? 12 : 22).padding(.trailing, 4).frame(maxWidth: .infinity, alignment: .leading)
                Chevron()
            }
            .padding(.leading, compact ? 14 : 20).padding(.trailing, 14).padding(.vertical, 9)
            .frame(minHeight: 74).contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .disabled(!enabled).opacity(enabled ? 1 : 0.45)
        .accessibilityLabel(spoken)
    }
}

// MARK: Settings

struct SettingsPage: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var theme = AppTheme.shared
    let openPage: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    AvatarView(name: model.displayName, url: model.avatarUrl).frame(width: 50, height: 50)
                    GreedyText(text: model.displayName, font: theme.uiFont(23, bold: true), color: UIColor(theme.INK)).padding(.leading, 13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 6).padding(.trailing, 9)
                Button(L.s("ws_connect_model")) { model.models() }
                    .buttonStyle(VSButtonStyle(size: 20, minHeight: 60, wide: true)).padding(.top, 15)
            }
            .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 10)
            .background(RoundedRectangle(cornerRadius: 40).fill(theme.SURFACE))
            SettingsCard {
                row(L.s("ws_api_costs"), image: nil) { openPage(SettingsPages.costs) }
                CardDivider()
                row(L.s("ws_support"), image: "figma_support") { openPage(SettingsPages.support) }
            }
            .padding(.top, 10)
            SettingsCard {
                row(L.s("ws_appearance"), image: "figma_appearance") { openPage(SettingsPages.appearance) }
                CardDivider()
                row(L.s("ws_background"), image: "ic_lucide_mic") { openPage(SettingsPages.background) }
                CardDivider()
                languageRow
            }
            .padding(.top, 10)
            Button(L.s("ws_sign_out")) { model.signOut() }
                .buttonStyle(VSButtonStyle(primary: false, size: 20, minHeight: 60, fill: Color(hex: 0xFFFF453A), foreground: theme.ON, wide: true))
                .padding(.top, 20)
        }
    }

    private func icon(_ image: String?) -> some View {
        Group {
            if let image { Icon(name: image, tint: image.hasPrefix("ic_") ? .white : nil).padding(10) }
            else { Text(L.s("ws_currency_icon")).font(theme.font(32, bold: true)).foregroundStyle(theme.ON) }
        }
        .frame(width: 50, height: 50).background(RoundedRectangle(cornerRadius: 25).fill(theme.ACCENT)).accessibilityHidden(true)
    }

    private func row(_ title: String, image: String?, action: @escaping () -> Void) -> some View {
        SettingsRow(title: title, action: action) { icon(image) } trailing: { Chevron() }
    }

    private var languageRow: some View {
        let english = theme.language == "en"
        return SettingsRow(title: L.s("ws_change_language"), action: { theme.toggleLanguage() }) { icon("figma_language") } trailing: {
            HStack(spacing: 0) {
                Text("RU").font(theme.font(13, bold: true)).foregroundStyle(english ? theme.INK : theme.ON)
                    .frame(width: 39, height: 28).background(RoundedRectangle(cornerRadius: 22).fill(english ? .clear : theme.ACCENT))
                Text("EN").font(theme.font(13, bold: true)).foregroundStyle(english ? theme.ON : theme.INK)
                    .frame(width: 39, height: 28).background(RoundedRectangle(cornerRadius: 22).fill(english ? theme.ACCENT : .clear))
            }
            .padding(2).background(RoundedRectangle(cornerRadius: 24).fill(theme.OFF))
        }
        .accessibilityLabel(L.s("ws_change_language") + ", " + L.s(english ? "ws_language_english" : "ws_language_russian"))
    }
}

// MARK: Dialogs

/// MaterialAlertDialog (Material 3), measured against the Android build: window 95% of the
/// screen minus 24dp background insets, 18sp title, 14sp/20 body with 0.25sp tracking and
/// 48dp text buttons that stack end-aligned (positive, negative, neutral) when they do not fit.
struct MaterialDialogView: View {
    @ObservedObject var theme = AppTheme.shared
    let dialog: MDialog
    let dismiss: () -> Void

    var body: some View {
        GeometryReader { root in
            let width = min(560, (root.size.width * 0.95).rounded() - 48)
            let large = Self.titleSize(dialog.title, screen: root.size.width) == 24
            ZStack {
                Color.black.opacity(0.32).ignoresSafeArea().onTapGesture { if dialog.cancelable { dismiss() } }
                VStack(alignment: .leading, spacing: 0) {
                    GreedyText(text: dialog.title, font: Fonts.sansUI(large ? 24 : 18), color: UIColor(theme.INK))
                        .padding(.horizontal, 24).padding(.top, large ? 21.3 : 20.7)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if let message = dialog.message {
                                // contentPanel keeps a minimum height, so one- or two-line messages leave extra space.
                                GreedyText(text: message, font: Fonts.sansUI(14), color: UIColor(theme.MUTED), pitch: 20, kern: 0.25)
                                    .padding(.horizontal, 24).padding(.top, large ? 15 : 14.6)
                                    .frame(minHeight: (large ? 15 : 14.6) + 49.9, alignment: .top)
                            }
                            ForEach(dialog.items) { item in
                                Button { dismiss(); item.action() } label: {
                                    Text(item.title).font(Fonts.sans(16)).foregroundStyle(theme.MUTED)
                                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).padding(.horizontal, 24).contentShape(Rectangle())
                                }
                                .buttonStyle(RowPressStyle())
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    buttons(width: width - 48).padding(.horizontal, 24).padding(.bottom, 13.3)
                }
                .frame(width: width)
                .background(RoundedRectangle(cornerRadius: 28).fill(theme.DIALOG))
                .frame(maxHeight: root.size.height - 160)
            }
            .frame(width: root.size.width, height: root.size.height)
        }
        .ignoresSafeArea()
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder private func buttons(width: CGFloat) -> some View {
        let all = dialog.buttons + (dialog.neutral.map { [$0] } ?? [])
        let needed = all.reduce(CGFloat(0)) { $0 + Self.buttonWidth($1.title) } + CGFloat(max(0, all.count - 1)) * 8
        if needed > width {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(dialog.buttons.reversed() + (dialog.neutral.map { [$0] } ?? [])) { button($0) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 15.4)
        } else {
            HStack(spacing: 8) {
                if let neutral = dialog.neutral { button(neutral) }
                Spacer(minLength: 0)
                ForEach(dialog.buttons) { button($0) }
            }
            .padding(.top, 15.4)
        }
    }

    /// ViewRootImpl first measures WRAP_CONTENT dialogs at config_prefDialogWidth (320dp); a 24sp
    /// title ellipsized there makes DialogTitle switch to TextAppearance.Medium (18sp, two lines).
    static func titleSize(_ title: String, screen: CGFloat) -> CGFloat {
        let width = (title as NSString).size(withAttributes: [.font: Fonts.sansUI(24)]).width
        return width > min(320, screen) - 96 ? 18 : 24
    }

    private static func buttonWidth(_ title: String) -> CGFloat {
        max(48, ceil((title as NSString).size(withAttributes: [.font: Fonts.sansUI(14, medium: true), .kern: 0.1]).width) + 24)
    }

    private func button(_ action: DialogAction) -> some View {
        Button { dismiss(); action.action() } label: {
            Text(action.title).font(Fonts.sans(14, medium: true)).tracking(0.1).foregroundStyle(theme.DIALOG_BUTTON)
                .padding(.horizontal, 12).frame(minWidth: 48, minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Progress dialog: title, horizontal bar, status text and the cancel button.
struct ProgressDialog: View {
    @ObservedObject var theme = AppTheme.shared
    let progress: WorkspaceProgress
    let cancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Text(progress.title).font(Fonts.sans(24)).foregroundStyle(theme.INK).padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 16)
                VStack(alignment: .leading, spacing: 24) {
                    Group {
                        if let fraction = progress.fraction, !progress.cancelling {
                            ProgressView(value: fraction).progressViewStyle(.linear)
                        } else { ProgressView().progressViewStyle(.linear) }
                    }
                    .tint(Color(hex: 0xFF202124)).frame(height: 6)
                    Text(progress.text).font(Fonts.sans(14)).foregroundStyle(theme.MUTED).fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
                HStack {
                    Spacer()
                    Button(action: cancel) {
                        Text(L.s("op_cancel_operation")).font(Fonts.sans(14, medium: true))
                            .foregroundStyle(progress.cancelling ? theme.MUTED : theme.DIALOG_BUTTON)
                            .padding(.horizontal, 12).frame(minHeight: 40).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(progress.cancelling)
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
            .frame(minWidth: 280, maxWidth: 560)
            .background(RoundedRectangle(cornerRadius: 28).fill(theme.DIALOG))
            .padding(.horizontal, 24)
        }
        .accessibilityAddTraits(.isModal)
    }
}
