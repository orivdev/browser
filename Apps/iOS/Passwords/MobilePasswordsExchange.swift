import OrivVault
import SwiftUI
import UIKit

/// Shows what another app sent with Credential Exchange ("Export Data to Another App"), over
/// whatever is on screen, after Face ID. Nothing is saved until the person reviews it.
struct MobilePasswordsExchangeSheet: ViewModifier {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.siteIcons) private var siteIcons
    private let exchange: PasswordsExchange
    @State private var arrival: Arrival?

    init(exchange: PasswordsExchange = .shared) { self.exchange = exchange }

    struct Arrival: Identifiable {
        let id = UUID()
        let file: VaultImportFile?
        let error: String?
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: exchange.pendingCount, initial: true) { _, _ in takePending() }
            .sheet(item: $arrival, onDismiss: takePending) { arrival in
                NavigationStack { MobilePasswordsExchangeImport(passwords: .shared, arrival: arrival) }
                    .passwordsSheetEnvironment(theme: theme, scheme: colorScheme, siteIcons: siteIcons)
            }
    }

    private func takePending() {
        guard arrival == nil, exchange.hasPending else { return }
        let (file, error) = exchange.take()
        arrival = Arrival(file: file, error: error)
    }
}

/// Unlocks Oriv Passwords, then hands what arrived to the usual import review.
struct MobilePasswordsExchangeImport: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let passwords: OrivPasswords
    let arrival: MobilePasswordsExchangeSheet.Arrival
    @State private var plan: VaultImportPlan?
    @State private var failure: String?

    var body: some View {
        Group {
            if let plan, passwords.isWindowUnlocked {
                MobilePasswordsImport(passwords: passwords, step: .review(plan, source: .app(arrival.file?.sourceName)))
            } else if let failure {
                ContentUnavailableView {
                    Label("Passwords Not Imported", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Done") { dismiss() }.orivButton(.primary)
                }
                .navigationTitle("Import Passwords")
                .navigationBarTitleDisplayMode(.inline)
            } else {
                ProgressView().accessibilityLabel("Unlocking Oriv Passwords")
            }
        }
        .task { await prepare() }
        .onChange(of: passwords.isWindowUnlocked) { _, unlocked in
            if !unlocked, plan != nil { dismiss() }
        }
    }

    private func prepare() async {
        guard let file = arrival.file else {
            failure = arrival.error ?? "Oriv couldn’t receive the passwords. Export them again from the other app."
            return
        }
        guard passwords.isReady else {
            failure = "Turn on Oriv Passwords in Settings → Passwords, then export from the other app again."
            return
        }
        guard await passwords.unlockWindow() else {
            failure = "Oriv Passwords stayed locked, so nothing was imported. Export from the other app again when you’re ready."
            return
        }
        do {
            plan = try passwords.importPlan(for: file)
        } catch {
            failure = PasswordImportText.message(for: error)
        }
    }
}

/// The key window, for the system's export sheet.
@MainActor func passwordsPresentationAnchor() -> UIWindow? {
    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
}
