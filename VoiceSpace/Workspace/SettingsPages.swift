import SwiftUI

/// In-app pages behind the Settings and Home menu rows (Android SettingsPages).
@MainActor
struct SettingsPages {
    static let costs = 1, support = 2, appearance = 3, privacy = 4, faq = 5, background = 6,
               models = 7, legal = 8, export = 9, account = 10

    let model: WorkspaceModel
    private var theme: AppTheme { AppTheme.shared }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3"
    }

    func header(_ which: Int) -> some View {
        let title: String
        switch which {
        case Self.costs: title = "ws_api_costs"
        case Self.support: title = "ws_support"
        case Self.appearance: title = "ws_appearance"
        case Self.privacy: title = "ws_privacy"
        case Self.background: title = "ws_background"
        case Self.models: title = "ws_models"
        case Self.legal: title = "set_legal_title"
        case Self.export: title = "op_export_title"
        case Self.account: title = model.local ? "op_sign_in_title" : "ws_account"
        default: title = "ws_faq_title"
        }
        return HStack(spacing: 0) {
            Button { model.closePage() } label: {
                Icon(name: "settings_ic_back", tint: theme.INK).padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 11)
                    .frame(width: 46, height: 46).background(Circle().fill(theme.SURFACE)).contentShape(Circle())
            }
            .buttonStyle(PillPressStyle())
            .accessibilityLabel(L.s("set_back"))
            WText(L.s(title), size: 22, bold: true, color: theme.INK).padding(.leading, 14)
                .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder func page(_ which: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch which {
            case Self.costs: costs
            case Self.support: support
            case Self.appearance: AppearancePage()
            case Self.privacy: privacy
            case Self.background: BackgroundPage()
            case Self.models: modelsPage
            case Self.legal: LegalPage()
            case Self.export: exportPage
            case Self.account: accountPage
            default: faq
            }
        }
    }

    private var costs: some View {
        Group {
            note("set_costs_note_title", "set_costs_note_body")
            section("set_costs_now", first: false)
            card {
                item(icon("settings_ic_device"), L.s("set_on_device"), L.s("set_costs_on_device_sub"))
                CardDivider()
                modelsRow
            }
            section("set_costs_later")
            card {
                item(icon("settings_ic_card", available: false), L.s("set_costs_paid_api"), nil, available: false)
                CardDivider()
                item(icon("settings_ic_chart", available: false), L.s("set_costs_tracking"), nil, available: false)
            }
        }
    }

    private var support: some View {
        Group {
            section("set_support_help", first: true)
            card {
                item(icon("settings_ic_download"), L.s("set_support_models"), L.s("set_models_download_sub", L.s("ws_models")),
                     action: { model.openModelsPage(recordingId: nil) })
                CardDivider()
                item(icon("settings_ic_cancel"), L.s("set_support_cancel"), L.s("set_support_cancel_sub", L.s("ws_cancel_processing")))
                CardDivider()
                item(icon("figma_crown", inset: 6), L.s("ws_faq_title"), L.s("set_support_guide_sub"), action: { model.openPage(Self.faq) })
            }
            section("set_support_contact")
            card { item(icon("figma_support", inset: 10, available: false), L.s("set_support_request"), nil, available: false) }
            section("set_about")
            card {
                item(icon("settings_ic_file"), L.s("op_licenses"), L.s("set_legal_sub"), action: { model.openPage(Self.legal) })
                CardDivider()
                item(icon("settings_ic_info"), L.s("set_version"), appVersion)
            }
        }
    }

    private var privacy: some View {
        Group {
            section("set_privacy_how", first: true)
            card {
                item(icon("settings_ic_device"), L.s("set_on_device"), nil)
                CardDivider()
                item(icon("settings_ic_download"), L.s("set_privacy_network"), nil)
            }
            section("set_privacy_remember")
            card {
                item(icon("settings_ic_trash"), L.s("set_privacy_delete"), nil)
                CardDivider()
                item(icon("settings_ic_lock"), L.s("set_privacy_access"), nil)
            }
            section("set_about")
            card {
                item(icon("settings_ic_file"), L.s("set_legal_title"), nil, action: { model.openPage(Self.legal) })
            }
        }
    }

    private var faq: some View {
        Group {
            section("set_faq_steps", first: true)
            card {
                step(1, L.s("set_faq_step1"), L.s("set_models_download_sub", L.s("ws_models"))) { model.openModelsPage(recordingId: nil) }
                CardDivider()
                step(2, L.s("set_faq_step2"), L.s("set_faq_step2_sub", L.s("ws_try"), L.s("ws_live_chat")), nil)
                CardDivider()
                step(3, L.s("set_faq_step3"), L.s("set_faq_step3_sub", L.s("ws_library")), nil)
            }
            section("set_faq_more")
            card {
                item(icon("ic_lucide_upload"), L.s("set_faq_library", L.s("ws_library")), L.s("set_faq_library_sub"))
                CardDivider()
                item(icon("figma_members", inset: 6), L.s("set_faq_speakers"), L.s("set_faq_speakers_sub"))
                CardDivider()
                item(icon("settings_ic_cancel"), L.s("set_faq_cancel"), L.s("set_faq_cancel_sub"))
            }
        }
    }

    private var modelsPage: some View {
        let ready = model.modelsReady
        let downloading = model.modelDownloading
        let cancelling = model.modelCancelling
        let busy = model.isWorkspaceBusy
        return Group {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    icon(ready ? "settings_ic_check" : "settings_ic_download", inset: 13)
                    VStack(alignment: .leading, spacing: 0) {
                        WText(L.s(downloading ? "op_downloading_models" : ready ? "op_models_ready" : "op_enable_transcription"),
                              size: 20, bold: true, color: theme.INK)
                            .accessibilityAddTraits(.isHeader)
                        if !model.modelStatus.isEmpty {
                            WText(model.modelStatus, size: 14, bold: false, color: theme.MUTED).padding(.top, 3)
                        }
                    }
                    .padding(.leading, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Text(ready ? L.s("op_models_detail") : L.s("op_download_detail", model.modelRemainingText))
                    .font(theme.font(15, bold: false))
                    .foregroundStyle(theme.MUTED)
                    .lineSpacing(15 * theme.scale * 0.18)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)

                if downloading {
                    GeometryReader { proxy in
                        let fraction = CGFloat(max(0, min(100, model.modelDownloadPercent))) / 100
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 4).fill(theme.OFF)
                            if fraction > 0 {
                                RoundedRectangle(cornerRadius: 4).fill(theme.ACCENT)
                                    .frame(width: proxy.size.width * fraction)
                            }
                        }
                    }
                    .frame(height: 8)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .padding(.top, 16)

                    WText(cancelling ? L.s("op_cancelling") : model.modelDownloadDetail, size: 14, bold: false, color: theme.MUTED)
                        .padding(.top, 10)

                    Button(L.s("op_cancel_operation")) { model.cancelModelDownload() }
                        .buttonStyle(VSButtonStyle(primary: false, size: 17, minHeight: 56, fill: theme.OFF, foreground: theme.INK, wide: true, keepsColorWhenDisabled: true))
                        .disabled(cancelling).opacity(cancelling ? 0.45 : 1)
                        .padding(.top, 14)
                } else {
                    let label = ready ? L.s("op_verify_files")
                        : model.modelPartial ? L.s("op_resume_download")
                        : L.s("op_download_size", model.modelTotalText)
                    Button(label) { model.startModelDownload() }
                        .buttonStyle(VSButtonStyle(primary: !ready, size: 18, minHeight: 60,
                                                   fill: ready ? theme.OFF : theme.ACCENT,
                                                   foreground: ready ? theme.INK : theme.ON,
                                                   wide: true, keepsColorWhenDisabled: true))
                        .disabled(busy).opacity(busy ? 0.45 : 1)
                        .padding(.top, 16)
                    if busy {
                        WText(L.s("op_wait_processing"), size: 14, bold: false, color: theme.MUTED)
                            .padding(.horizontal, 4).padding(.top, 10)
                    }
                }

                if !model.modelNotice.isEmpty && !downloading {
                    Text(model.modelNotice)
                        .font(theme.font(14, bold: false))
                        .foregroundStyle(model.modelNoticeError ? Color(hex: 0xFFFF453A) : theme.ACCENT)
                        .lineSpacing(14 * theme.scale * 0.18)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4).padding(.top, 12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 16)
            .background(RoundedRectangle(cornerRadius: 40).fill(theme.SURFACE))
            .padding(.bottom, 10)

            section("op_about_models")
            card {
                item(icon("settings_ic_device"), L.s("op_on_device"), L.s("set_costs_on_device_sub"))
                CardDivider()
                item(icon("settings_ic_file"), L.s("op_licenses"), L.s("set_legal_sub"), action: { model.openPage(Self.legal) })
            }
        }
    }

    private var exportPage: some View {
        let title = model.exportTitle.isEmpty ? L.s("op_new_recording") : model.exportTitle
        return Group {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    icon("ic_lucide_upload", inset: 13)
                    VStack(alignment: .leading, spacing: 0) {
                        WText(title, size: 20, bold: true, color: theme.INK).accessibilityAddTraits(.isHeader)
                        WText(L.s("op_export_title"), size: 14, bold: false, color: theme.MUTED).padding(.top, 3)
                    }
                    .padding(.leading, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 18)
            .background(RoundedRectangle(cornerRadius: 40).fill(theme.SURFACE))
            .padding(.bottom, 10)

            card {
                item(icon("ic_lucide_upload"), L.s("op_export_share"), L.s("ws_export_share_sub"), action: { model.triggerExportShare() })
                CardDivider()
                item(icon("settings_ic_file"), L.s("op_export_file"), L.s("ws_export_file_sub"), action: { model.triggerExportFile() })
            }

            if !model.exportStatus.isEmpty {
                WText(model.exportStatus, size: 14, bold: false, color: model.exportStatusError ? Color(hex: 0xFFFF453A) : theme.ACCENT)
                    .padding(.horizontal, 20).padding(.top, 6)
            }
        }
    }

    private var accountPage: some View {
        let local = model.local
        let busy = model.isWorkspaceBusy
        let status = busy ? L.s("op_account_wait") : model.accountStatus
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                AvatarView(name: model.displayName, url: model.avatarUrl).frame(width: 50, height: 50)
                WText(model.displayName, size: 20, bold: true, color: theme.INK)
                    .padding(.leading, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            }

            Text(L.s(local ? "op_sign_in_detail" : "op_sign_out_detail"))
                .font(theme.font(15, bold: false))
                .foregroundStyle(theme.MUTED)
                .lineSpacing(15 * theme.scale * 0.20)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)

            Button(L.s(local ? "op_sign_in" : "ws_sign_out")) { model.triggerAccountConfirm() }
                .buttonStyle(VSButtonStyle(primary: local, size: 19, minHeight: 60,
                                           fill: local ? theme.ACCENT : Color(hex: 0xFFFF453A),
                                           foreground: theme.ON, wide: true, keepsColorWhenDisabled: true))
                .disabled(busy).opacity(busy ? 0.45 : 1)
                .padding(.top, 18)

            Button(L.s("op_cancel")) { model.closePage() }
                .buttonStyle(VSButtonStyle(primary: false, size: 17, minHeight: 54, fill: theme.OFF, foreground: theme.INK, wide: true))
                .padding(.top, 8)

            if !status.isEmpty {
                Text(status)
                    .font(theme.font(14, bold: false))
                    .foregroundStyle(busy || model.accountStatusError ? Color(hex: 0xFFFF453A) : theme.MUTED)
                    .lineSpacing(14 * theme.scale * 0.18)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4).padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.vertical, 18)
        .background(RoundedRectangle(cornerRadius: 40).fill(theme.SURFACE))
    }

    private var modelsRow: some View {
        item(icon("settings_ic_download"), L.s("set_models_row"), L.s("set_models_row_sub", L.s("ws_models")),
             action: { model.openModelsPage(recordingId: nil) })
    }

    // MARK: Building blocks

    func note(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            WText(L.s(title), size: 20, bold: true, color: theme.INK).accessibilityAddTraits(.isHeader)
            WText(L.s(body), size: 15, bold: false, color: theme.MUTED).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 20)
        .background(RoundedRectangle(cornerRadius: 40).fill(theme.SURFACE))
        .padding(.bottom, 10)
    }

    func section(_ title: String, first: Bool = false) -> some View {
        WText(L.s(title), size: 15, bold: true, color: theme.MUTED)
            .padding(.horizontal, 20).padding(.top, first ? 4 : 12).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
    }

    func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        SettingsCard { content() }.padding(.bottom, 10)
    }

    func icon(_ name: String, inset: CGFloat = 13, available: Bool = true) -> some View {
        let tinted = !name.hasPrefix("figma_")
        return Badge(image: name, inset: inset, fill: available ? theme.ACCENT : theme.OFF,
                     tint: tinted ? (!available && theme.light ? theme.MUTED : .white) : (!available && theme.light ? theme.MUTED : nil),
                     imageOpacity: available ? 1 : 115.0 / 255)
    }

    func item<Leading: View>(_ badge: Leading, _ title: String, _ subtitle: String?, available: Bool = true, action: (() -> Void)? = nil) -> some View {
        Group {
            if let action {
                Button(action: action) { itemBody(badge, title, subtitle, available: available, chevron: true) }.buttonStyle(RowPressStyle())
            } else { itemBody(badge, title, subtitle, available: available, chevron: false).accessibilityElement(children: .combine) }
        }
    }

    private func itemBody<Leading: View>(_ badge: Leading, _ title: String, _ subtitle: String?, available: Bool, chevron: Bool) -> some View {
        HStack(spacing: 0) {
            badge.frame(width: 50, height: 50)
            VStack(alignment: .leading, spacing: 0) {
                WText(title, size: 17, bold: true, color: available ? theme.INK : theme.MUTED)
                if let subtitle { WText(subtitle, size: 15, bold: false, color: theme.MUTED) }
                if !available {
                    WText(L.s("set_unavailable"), size: 12, bold: true, color: theme.MUTED)
                        .padding(.horizontal, 9).padding(.vertical, 4).background(RoundedRectangle(cornerRadius: 12).fill(theme.OFF)).padding(.top, 5)
                }
            }
            .padding(.leading, 22).padding(.trailing, 4).frame(maxWidth: .infinity, alignment: .leading)
            if chevron { Chevron() }
        }
        .padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 7)
        .frame(minHeight: 74).contentShape(Rectangle())
    }

    private func step(_ number: Int, _ title: String, _ subtitle: String, _ action: (() -> Void)?) -> some View {
        item(Text("\(number)").font(.custom("Matter-SemiBold", fixedSize: 24)).foregroundStyle(theme.ON)
                .frame(width: 50, height: 50).background(RoundedRectangle(cornerRadius: 25).fill(theme.ACCENT)).accessibilityHidden(true),
             title, subtitle, action: action)
            .accessibilityLabel(L.s("set_row_description", L.s("set_step", number), title))
    }
}

/// A 50 x 30 switch track (SettingsPages.toggle).
struct ToggleTrack: View {
    let on: Bool
    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            RoundedRectangle(cornerRadius: 15).fill(on ? AppTheme.shared.ACCENT : AppTheme.shared.OFF)
            Circle().fill(.white).frame(width: 24, height: 24).padding(.horizontal, 3)
        }
        .frame(width: 50, height: 30)
    }
}

struct BackgroundPage: View {
    @ObservedObject var theme = AppTheme.shared
    @State private var record = BackgroundRecording.enabled

    var body: some View {
        let pages = SettingsPagesBlocks()
        VStack(alignment: .leading, spacing: 0) {
            pages.note("set_bg_note_title", "set_bg_note_body")
            pages.section("set_bg_section")
            SettingsCard {
                Button { record.toggle(); BackgroundRecording.enabled = record } label: {
                    pages.toggleRow(icon: "ic_lucide_mic", title: "set_bg_record", subtitle: "set_bg_record_sub", on: record, available: true)
                }
                .buttonStyle(RowPressStyle())
                .accessibilityLabel(L.s("set_row_description", L.s("set_bg_record"), L.s(record ? "set_on" : "set_off")))
                CardDivider()
                // iOS has no drawing over other apps: the floating button is not available.
                pages.toggleRow(icon: "settings_ic_device", title: "set_bg_overlay", subtitle: "set_bg_overlay_sub", on: false, available: false)
                    .accessibilityElement(children: .combine)
            }
            .padding(.bottom, 10)
        }
    }
}

/// Shared blocks for pages that keep their own state.
struct SettingsPagesBlocks {
    private var theme: AppTheme { AppTheme.shared }

    func note(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            WText(L.s(title), size: 20, bold: true, color: theme.INK)
            WText(L.s(body), size: 15, bold: false, color: theme.MUTED).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 20)
        .background(RoundedRectangle(cornerRadius: 40).fill(theme.SURFACE))
        .padding(.bottom, 10)
    }

    func section(_ title: String, first: Bool = false) -> some View {
        WText(L.s(title), size: 15, bold: true, color: theme.MUTED)
            .padding(.horizontal, 20).padding(.top, first ? 4 : 12).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
    }

    func toggleRow(icon: String, title: String, subtitle: String, on: Bool, available: Bool) -> some View {
        HStack(spacing: 0) {
            Badge(image: icon, inset: 13, fill: available ? theme.ACCENT : theme.OFF, tint: !available && theme.light ? theme.MUTED : .white,
                  imageOpacity: available ? 1 : 115.0 / 255)
            VStack(alignment: .leading, spacing: 0) {
                WText(L.s(title), size: 17, bold: true, color: available ? theme.INK : theme.MUTED)
                WText(L.s(subtitle), size: 15, bold: false, color: theme.MUTED)
                if !available {
                    WText(L.s("set_unavailable"), size: 12, bold: true, color: theme.MUTED)
                        .padding(.horizontal, 9).padding(.vertical, 4).background(RoundedRectangle(cornerRadius: 12).fill(theme.OFF)).padding(.top, 5)
                }
            }
            .padding(.leading, 22).padding(.trailing, 4).frame(maxWidth: .infinity, alignment: .leading)
            if available { ToggleTrack(on: on) }
        }
        .padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 7)
        .frame(minHeight: 74).contentShape(Rectangle())
    }
}

struct AppearancePage: View {
    @ObservedObject var theme = AppTheme.shared

    var body: some View {
        let blocks = SettingsPagesBlocks()
        VStack(alignment: .leading, spacing: 0) {
            blocks.section("set_theme", first: true)
            SettingsCard {
                themeRow("settings_theme_moon", "set_theme_dark", light: false)
                CardDivider()
                themeRow("settings_theme_sun", "set_theme_light", light: true)
            }
            .padding(.bottom, 10)
            blocks.section("set_colors")
            SettingsCard {
                choice("set_accent") {
                    let names = ["set_color_blue", "set_color_violet", "set_color_green", "set_color_orange", "set_color_pink", "set_color_teal"]
                    ForEach(0..<AppTheme.accents.count, id: \.self) { i in
                        swatch(AppTheme.accents[i], current: theme.accent == i, name: L.s(names[i])) { theme.setAccent(i) }
                    }
                }
                CardDivider()
                choice("set_background") {
                    let names = theme.light ? ["set_tone_standard", "set_tone_warm", "set_tone_cool"] : ["set_tone_standard", "set_tone_black", "set_tone_navy"]
                    ForEach(0..<AppTheme.tones, id: \.self) { i in
                        swatch(AppTheme.background(light: theme.light, index: i), current: theme.tone == i, name: L.s(names[i])) { theme.setTone(i) }
                    }
                }
            }
            .padding(.bottom, 10)
            blocks.section("set_text_motion")
            SettingsCard {
                VStack(alignment: .leading, spacing: 0) {
                    WText(L.s("set_text_size"), size: 17, bold: true, color: theme.INK).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 0) {
                        let names = ["set_size_small", "set_size_normal", "set_size_large", "set_size_xlarge"]
                        ForEach(0..<AppTheme.textScales.count, id: \.self) { i in
                            Button {
                                withAnimation(theme.motion ? .spring(response: 0.34, dampingFraction: 0.82) : nil) { theme.setText(i) }
                            } label: {
                                Text("A").font(.custom("Matter-SemiBold", fixedSize: CGFloat(13 + i * 3)))
                                    .foregroundStyle(theme.text == i ? theme.ON : theme.INK)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.text == i ? L.s("ws_selected_destination", L.s(names[i])) : L.s(names[i]))
                        }
                    }
                    // One pill that slides between the sizes instead of a fill per option.
                    .background(alignment: .leading) {
                        GeometryReader { proxy in
                            let slot = proxy.size.width / CGFloat(AppTheme.textScales.count)
                            RoundedRectangle(cornerRadius: 20).fill(theme.ACCENT)
                                .frame(width: slot, height: proxy.size.height)
                                .offset(x: slot * CGFloat(theme.text))
                        }
                    }
                    .padding(2).background(RoundedRectangle(cornerRadius: 22).fill(theme.OFF)).padding(.top, 10)
                }
                .padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 12)
                CardDivider()
                Button { theme.setAnimations(!theme.animations) } label: {
                    blocks.toggleRow(icon: "settings_ic_sparkle", title: "set_animations", subtitle: "set_animations_sub", on: theme.animations, available: true)
                }
                .buttonStyle(RowPressStyle())
                .accessibilityLabel(L.s("set_row_description", L.s("set_animations"), L.s(theme.animations ? "set_on" : "set_off")))
            }
            .padding(.bottom, 10)
        }
    }

    private func themeRow(_ icon: String, _ title: String, light: Bool) -> some View {
        let current = theme.light == light
        return Button { theme.setLight(light) } label: {
            HStack(spacing: 0) {
                Badge(image: icon, inset: 11, fill: theme.ACCENT, tint: .white)
                WText(L.s(title), size: 17, bold: true, color: theme.INK)
                    .padding(.leading, 22).padding(.trailing, 4).frame(maxWidth: .infinity, alignment: .leading)
                Icon(name: "ic_nav_done", tint: theme.ACCENT).frame(width: 24, height: 24).opacity(current ? 1 : 0)
            }
            .padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 7).frame(minHeight: 74).contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel(current ? L.s("ws_selected_destination", L.s(title)) : L.s(title))
    }

    private func choice<Content: View>(_ title: String, @ViewBuilder _ options: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            WText(L.s(title), size: 17, bold: true, color: theme.INK).accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) { options() }.padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 12)
    }

    private func swatch(_ color: UInt32, current: Bool, name: String, action: @escaping () -> Void) -> some View {
        let luminance = ((Int(color >> 16 & 255) * 3 + Int(color >> 8 & 255) * 6 + Int(color & 255)) / 10)
        return Button(action: action) {
            Icon(name: "settings_ic_check", tint: luminance > 170 ? Color(hex: 0xFF1C1C1E) : .white).opacity(current ? 1 : 0).padding(9)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color(hex: color)))
                .overlay(Circle().strokeBorder(theme.STROKE, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(current ? L.s("ws_selected_destination", name) : name)
    }
}

/// Compact in-app Legal screen: 5 expandable title-only buttons (all collapsed by default).
@MainActor
struct LegalPage: View {
    private static let licenseFiles = ["gigaam-MIT", "nemotron-OpenMDW-1.1", "onnxruntime-MIT",
                                       "Apache-2.0", "lucide", "3dicons-CC0", "fluent-emoji", "roboto-OFL"]

    @ObservedObject var theme = AppTheme.shared
    @State private var expanded: Set<Int> = {
        #if DEBUG
        let initial = UserDefaults.standard.integer(forKey: "VSLegalOpen")
        return (1...5).contains(initial) ? [initial - 1] : []
        #else
        return []
        #endif
    }()
    @State private var cachedLicenses: String?

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3"
    }

    var body: some View {
        SettingsCard {
            row(0, icon: "settings_ic_info", titleKey: "set_legal_app_title")
            CardDivider()
            row(1, icon: "settings_ic_lock", titleKey: "set_legal_data_title")
            CardDivider()
            row(2, icon: "settings_ic_device", titleKey: "set_legal_models_title")
            CardDivider()
            row(3, icon: "settings_ic_sparkle", titleKey: "set_legal_parts_title")
            CardDivider()
            row(4, icon: "settings_ic_file", titleKey: "set_legal_texts_title")
        }
        .padding(.bottom, 10)
        .onAppear {
            if expanded.contains(4) && cachedLicenses == nil {
                cachedLicenses = Self.loadLicenses()
            }
        }
    }

    @ViewBuilder
    private func row(_ index: Int, icon: String, titleKey: String) -> some View {
        let isExpanded = expanded.contains(index)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if !isExpanded && index == 4 && cachedLicenses == nil {
                    cachedLicenses = Self.loadLicenses()
                }
                withAnimation(theme.motion ? .easeOut(duration: 0.2) : nil) {
                    if isExpanded { expanded.remove(index) } else { expanded.insert(index) }
                }
            } label: {
                HStack(spacing: 0) {
                    Badge(image: icon, inset: 13, fill: theme.ACCENT, tint: .white)
                        .frame(width: 50, height: 50)
                    WText(L.s(titleKey), size: 17, bold: true, color: theme.INK)
                        .padding(.leading, 22).padding(.trailing, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Chevron()
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 7)
                .frame(minHeight: 74)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressStyle())

            if isExpanded {
                let textSize: CGFloat = index == 4 ? 12 : 15
                let selectable = index == 4
                let items = paragraphs(for: index)
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, text in
                            let bodyText = Text(text)
                                .font(theme.font(textSize, bold: false))
                                .foregroundStyle(theme.MUTED)
                                .lineSpacing(textSize * theme.scale * 0.18)
                                .fixedSize(horizontal: false, vertical: true)
                            if selectable { bodyText.textSelection(.enabled) } else { bodyText }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 16)
                    .transition(.opacity)
                }
            }
        }
    }

    private func paragraphs(for index: Int) -> [String] {
        switch index {
        case 0: return [L.s("set_legal_app_1", appVersion), L.s("set_legal_app_2"), L.s("set_legal_app_3")]
        case 1: return (1...6).map { L.s("set_legal_data_\($0)") }
        case 2: return (1...4).map { L.s("set_legal_models_\($0)") }
        case 3: return [L.s("set_legal_parts_1")]
        case 4:
            let text = cachedLicenses ?? Self.loadLicenses()
            return text.isEmpty ? [] : [text]
        default: return []
        }
    }

    private static func loadLicenses() -> String {
        licenseFiles.compactMap { name -> String? in
            let url = Bundle.main.url(forResource: name, withExtension: "txt")
                ?? Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "Licenses")
            return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .joined(separator: "\n\n———\n\n")
    }
}
