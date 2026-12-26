import BrowserEngine
import SwiftUI

struct AdBlockingPopover: View {
    @FocusState private var blockingModeFocused: Bool
    let session: BrowserSession
    private var blocker: AdBlocker { session.adBlocker }
    private var tab: BrowserTab? { session.selectedTab }

    var body: some View {
        OrivPopover(title: OrivStrings.sitePrivacy, symbol: "shield.lefthalf.filled", maximumHeight: 620) {
            SettingRow(detail: "\(blocker.mode.detail) \(OrivStrings.appliesToProfile)") {
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    Text(OrivStrings.adAndTrackerBlocking).font(OrivType.headline).accessibilityHidden(true)
                    Picker(OrivStrings.adAndTrackerBlocking, selection: Binding(get: { blocker.mode }, set: { blocker.setMode($0) })) {
                        ForEach(AdBlockingMode.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                        .focusable().focused($blockingModeFocused)
                }
            }
            if let tab, AdBlocker.host(for: tab.url) != nil {
                Divider()
                PrivacyShieldControls(session: session, tab: tab)
            }
            if blocker.isPreparing { ProgressView("Preparing protection…").controlSize(.small) }
            if let error = blocker.preparationError { OrivErrorLabel(error) }
            if blocker.mode == .strict {
                if blocker.isPreparingCNAME { ProgressView(OrivStrings.preparingTrackerProtection).controlSize(.small) }
                if let error = blocker.cnamePreparationError { OrivErrorLabel(error) }
            }
        }
            .defaultFocus($blockingModeFocused, true)
            .browserGeometryMarker("sitePrivacyPanelGeometry")
    }
}
