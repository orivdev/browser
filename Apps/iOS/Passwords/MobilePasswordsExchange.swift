import OrivVault
import SwiftUI
import UIKit

/// Shows what another app sent with Credential Exchange ("Export Data to Another App"), over
/// whatever is on screen, after Face ID. Nothing is saved until the person reviews it.
struct MobilePasswordsExchangeSheet: ViewModifier {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.siteIcons) private var siteIcons
    @Environment(\.scenePhase) private var phase
    private let exchange: PasswordsExchange
    private let passwords: OrivPasswords
    @State private var request: PasswordsExchange.Request?

    init(exchange: PasswordsExchange = .shared, passwords: OrivPasswords = .shared) {
        self.exchange = exchange
        self.passwords = passwords
    }

    /// An export can launch Oriv. Face ID needs the app in front, and until Passwords has finished
    /// starting nobody can say whether it's on.
    private var canReview: Bool { phase == .active && !passwords.isStarting }

    func body(content: Content) -> some View {
        content
            .onChange(of: exchange.changes, initial: true) { _, _ in takeNext() }
            .onChange(of: canReview) { _, _ in takeNext() }
            .sheet(item: $request, onDismiss: takeNext) { request in
                NavigationStack {
                    MobilePasswordsExchangeImport(passwords: passwords, exchange: exchange, request: request) { close(request) }
                }
                .passwordsSheetEnvironment(theme: theme, scheme: colorScheme, siteIcons: siteIcons)
            }
    }

    private func takeNext() {
        guard request == nil, canReview else { return }
        request = exchange.next()
    }

    /// A review that ends late must not take down the next export's sheet.
    private func close(_ ended: PasswordsExchange.Request) {
        if request?.id == ended.id { request = nil }
    }
}

/// Unlocks Oriv Passwords, asks the other app's export for its passwords, then hands them to the
/// usual import review.
struct MobilePasswordsExchangeImport: View {
    @Environment(\.browserTheme) private var theme
    let passwords: OrivPasswords
    let exchange: PasswordsExchange
    let request: PasswordsExchange.Request
    /// Closes this review's own sheet, never a later one's.
    let close: () -> Void
    @State private var plan: VaultImportPlan?
    @State private var sourceName: String?
    @State private var failure: String?

    var body: some View {
        Group {
            if let plan, passwords.isWindowUnlocked {
                MobilePasswordsImport(passwords: passwords, step: .review(plan, source: .app(sourceName)))
            } else if let failure {
                ContentUnavailableView {
                    Label("Passwords Not Imported", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Done") { close() }.orivButton(.primary)
                }
                .navigationTitle("Import Passwords")
                .navigationBarTitleDisplayMode(.inline)
            } else {
                ProgressView().accessibilityLabel("Unlocking Oriv Passwords")
            }
        }
        .task { await prepare() }
        .onChange(of: passwords.isWindowUnlocked) { _, unlocked in
            guard !unlocked else { return }
            if plan != nil { close() } else if failure == nil { failure = PasswordsExchange.lockedMessage }
        }
    }

    private func prepare() async {
        if let problem = request.problem { failure = problem; return }
        guard passwords.isReady else {
            failure = switch passwords.status {
            case .failed(let message): message
            case .needsRecoveryKey: "Finish setting up Oriv Passwords in Settings → Passwords, then export from the other app again."
            default: "Turn on Oriv Passwords in Settings → Passwords, then export from the other app again."
            }
            return
        }
        guard await passwords.unlockWindow() else {
            if failure == nil {
                failure = "Oriv Passwords stayed locked, so nothing was imported. Export from the other app again when you’re ready."
            }
            return
        }
        let arrival = await exchange.read(request)
        // Locked or closed while the other app was sending: the passwords go no further.
        guard failure == nil, !Task.isCancelled else { return }
        switch arrival {
        case .problem(let message): failure = message
        case .file(let file):
            do {
                sourceName = file.sourceName
                plan = try passwords.importPlan(for: file)
            } catch {
                failure = PasswordImportText.message(for: error)
            }
        }
    }
}

/// The key window, for the system's export sheet.
@MainActor func passwordsPresentationAnchor() -> UIWindow? {
    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
}
