import OrivVault
import PhotosUI
import SwiftUI

/// Shows one login as a QR code for the person next to you.
struct MobileShareLoginView: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let entry: VaultEntry
    let passwords: OrivPasswords
    @State private var maskGeneration = 0

    var body: some View {
        ScrollView {
            VStack(spacing: OrivSpacing.xs) {
                Text(entry.displayTitle).font(OrivType.title).foregroundStyle(theme.text)
                if !entry.username.isEmpty {
                    Text(entry.username).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                }
                PasswordShareCode(entry: entry, passwords: passwords, maskGeneration: maskGeneration)
                    .padding(.top, OrivSpacing.medium)
            }
            .multilineTextAlignment(.center)
            .padding(OrivSpacing.large)
        }
        .background(theme.surface)
        .navigationTitle("Share Login")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("passwordsShareDone") } }
        // Face ID makes Oriv inactive for a moment, so only leaving hides the code; the app
        // switcher's picture is covered by the Passwords screen's own veil.
        .onChange(of: scenePhase) { _, phase in if phase == .background { maskGeneration += 1 } }
    }
}

/// Takes in a login someone nearby is showing: scan it, check it, save it.
struct MobileSharedLoginView: View {
    @Environment(\.browserTheme) private var theme
    let passwords: OrivPasswords
    let close: () -> Void
    @State private var login: VaultSharedLogin?
    @State private var unread = false
    @State private var failed = false
    @State private var picture: PhotosPickerItem?

    init(passwords: OrivPasswords, login: VaultSharedLogin? = nil, close: @escaping () -> Void) {
        self.passwords = passwords
        self.close = close
        _login = State(initialValue: login)
    }

    var body: some View {
        Group {
            if let login, let plan = passwords.plan(for: login) { review(login, plan) } else { scan }
        }
        .orivListStyle(theme)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) } }
        .sensoryFeedback(.success, trigger: login)
        .sensoryFeedback(.warning, trigger: unread) { _, now in now }
        .sensoryFeedback(.error, trigger: failed) { _, now in now }
        .onChange(of: unread) { _, now in if now { AccessibilityNotification.Announcement(PasswordsSharingText.notShared).post() } }
    }

    private func read(_ text: String) {
        guard login == nil else { return }
        login = VaultSharedLogin(text)
        unread = login == nil
    }

    private var scan: some View {
        Form {
            Section {
                MobileCodeCamera(found: read)
                    // oriv:raw-metric Square enough to frame a QR code, with room for the text under it.
                    .frame(height: 300)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                PhotosPicker(selection: $picture, matching: .images) {
                    Label("Choose a Picture…", systemImage: "photo.on.rectangle").foregroundStyle(theme.accent)
                        .frame(minHeight: OrivTarget.touch.height)
                }
            } footer: {
                if unread {
                    Label(PasswordsSharingText.notShared, systemImage: "exclamationmark.triangle.fill").foregroundStyle(theme.warning)
                        .accessibilityIdentifier("passwordsSharedNote")
                } else {
                    Text("Ask the other person to open the login in Oriv Passwords and choose “Share with Someone Nearby”, then scan the code on their screen.")
                }
            }
            .listRowBackground(theme.surfaceRaised)
        }
        .navigationTitle("Scan a Login")
        .onChange(of: picture) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                let texts = await Task.detached(priority: .userInitiated) {
                    data.flatMap(PasswordsCodeSetupPicture.image).map(PasswordsCodeScan.texts) ?? []
                }.value
                read(texts.first { VaultSharedLogin($0) != nil } ?? "")
                picture = nil
            }
        }
    }

    private func review(_ login: VaultSharedLogin, _ plan: VaultSharedLoginPlan) -> some View {
        Form {
            Section {
                field("Title", login.title.isEmpty ? "Not set" : login.title)
                field("User Name", login.username.isEmpty ? "Not set" : login.username)
                if !login.password.isEmpty { field("Password", "••••••••••••") }
                if !login.oneTimeCode.isEmpty { field("Verification Codes", "Included") }
            }
            .listRowBackground(theme.surfaceRaised)
            if !login.sites.isEmpty {
                Section(login.sites.count == 1 ? "Website" : "Websites") {
                    ForEach(login.sites, id: \.self) { Text(PasswordDraft.display($0)).font(OrivType.body).foregroundStyle(theme.text) }
                }
                .listRowBackground(theme.surfaceRaised)
            }
            Section {} footer: {
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    Text(PasswordsSharingText.review(plan)).accessibilityIdentifier("passwordsSharedPlan")
                    if failed { Text("Oriv couldn’t save this login. Try again.").foregroundStyle(theme.danger) }
                }
            }
        }
        .navigationTitle("Shared Login")
        .safeAreaInset(edge: .bottom, spacing: .zero) {
            MobilePasswordsBottomButton(title: PasswordsSharingText.save(plan), id: "passwordsSharedSave") {
                if case .alreadySaved = plan { close(); return }
                if passwords.save(login) != nil { close() } else { failed = true }
            }
        }
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
            Text(label).font(OrivType.caption).foregroundStyle(theme.textSecondary)
            Text(value).font(OrivType.body).foregroundStyle(theme.text)
        }
        .accessibilityElement(children: .combine)
    }
}
