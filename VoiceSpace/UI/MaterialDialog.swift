import SwiftUI

struct DialogAction: Identifiable {
    let id = UUID()
    let title: String
    var enabled = true
    var action: () -> Void = { }
}

/// MaterialAlertDialogBuilder equivalent: title, message or items, and end-aligned text buttons.
struct MDialog: Identifiable {
    let id = UUID()
    var title: String
    var message: String? = nil
    var items: [DialogAction] = []
    /// Start-aligned neutral button, then end-aligned negative and positive buttons.
    var neutral: DialogAction? = nil
    var buttons: [DialogAction] = []
    var cancelable = true
}

struct MaterialDialogView: View {
    let dialog: MDialog
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea()
                .onTapGesture { if dialog.cancelable { dismiss() } }
            VStack(alignment: .leading, spacing: 0) {
                Text(dialog.title).font(Theme.sans(24)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.top, 24)
                    .padding(.bottom, dialog.items.isEmpty ? 16 : 12)
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let message = dialog.message {
                            Text(message).font(Theme.sans(14)).lineSpacing(6).foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 24)
                        }
                        ForEach(dialog.items) { item in
                            Button { dismiss(); item.action() } label: {
                                Text(item.title).font(Theme.sans(16)).foregroundStyle(Theme.muted)
                                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                    .padding(.horizontal, 24).contentShape(Rectangle())
                            }
                            .buttonStyle(RippleStyle())
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if let neutral = dialog.neutral { textButton(neutral) }
                    Spacer(minLength: 0)
                    ForEach(dialog.buttons) { button in textButton(button) }
                }
                .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 24)
            }
            .frame(minWidth: 280, maxWidth: 560)
            .background(RoundedRectangle(cornerRadius: 28).fill(Theme.dialog))
            .padding(.horizontal, 24).padding(.vertical, 80)
        }
        .accessibilityAddTraits(.isModal)
    }

    private func textButton(_ button: DialogAction) -> some View {
        Button { dismiss(); button.action() } label: {
                            Text(button.title).font(Theme.sans(14, medium: true))
                                .foregroundStyle(button.enabled ? Theme.ink : Theme.ink.opacity(0.38))
                                .padding(.horizontal, 12).frame(minHeight: 40).contentShape(Rectangle())
                        }
                        .buttonStyle(RippleStyle(radius: 20))
                        .disabled(!button.enabled)
    }
}

/// Approximates Material ripple/state layers on press.
struct RippleStyle: ButtonStyle {
    var radius: CGFloat = 0
    var color = Color.black.opacity(0.08)
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: radius).fill(configuration.isPressed ? color : .clear))
    }
}

extension View {
    func materialDialog(_ dialog: Binding<MDialog?>) -> some View {
        overlay {
            if let value = dialog.wrappedValue {
                MaterialDialogView(dialog: value) { dialog.wrappedValue = nil }
            }
        }
    }
}
