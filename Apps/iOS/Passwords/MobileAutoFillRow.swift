import AuthenticationServices
import SwiftUI

/// Whether Oriv fills passwords outside Oriv, in Safari and other apps, with a way to turn it on.
/// iOS keeps the switch in Settings → General → AutoFill & Passwords; Oriv can only ask.
struct MobileAutoFillRow: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var isOn: Bool?
    @State private var requesting = false

    var body: some View {
        SettingRow(detail: detail) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    label
                    control
                }
            } else {
                LabeledContent { control } label: { label }
            }
        }
        .accessibilityIdentifier("orivPasswordsAutoFillRow")
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await refresh() } } }
    }

    private var label: some View { rowLabel("Use in Other Apps", "rectangle.and.pencil.and.ellipsis", theme) }

    @ViewBuilder private var control: some View {
        switch isOn {
        case true?: Text("On").foregroundStyle(theme.textSecondary)
        case false?: Button("Turn On", action: turnOn).orivButton(.secondary, busy: requesting).disabled(requesting)
        case nil: EmptyView()
        }
    }

    private var detail: String? {
        switch isOn {
        case true?: "Your Oriv passwords appear above the keyboard in Safari and other apps. Turn this off in Settings → General → AutoFill & Passwords."
        case false?: "Show your Oriv passwords above the keyboard in Safari and other apps, too."
        case nil: nil
        }
    }

    private func refresh() async { isOn = await PasswordsAutoFillIdentities.isProviderEnabled() }

    private func turnOn() {
        guard !requesting else { return }
        requesting = true
        Task {
            // Shows iOS's own prompt to allow Oriv; Settings stays the place to turn it off.
            _ = await ASSettingsHelper.requestToTurnOnCredentialProviderExtension()
            await refresh()
            requesting = false
        }
    }
}
