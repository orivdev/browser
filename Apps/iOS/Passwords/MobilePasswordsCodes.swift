import OrivVault
import SwiftUI
import UIKit

/// Every login's verification code in one place, like an authenticator app. Tapping a row
/// copies its code.
struct MobilePasswordsCodesView: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.siteIcons) private var siteIcons
    let passwords: OrivPasswords
    let maskGeneration: Int
    let open: (URL) -> Void
    let edit: (PasswordDraft) -> Void
    let delete: (VaultEntry) -> Void
    /// The list's offer to bring back what was just deleted, shown here too.
    var undo: MobileUndoOffer?
    @State private var search = ""
    @State private var copied: UUID?
    @State private var copies = 0
    @State private var shownDetail: UUID?
    @State private var adding = false

    var body: some View {
        let all = passwords.vault.entries.filter(\.hasOneTimeCode)
            .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        let shown = all.filter { $0.matches(search) }
        List {
            if shown.isEmpty {
                (all.isEmpty ? BrowserEmptyState(PasswordsCodeText.empty) : BrowserEmptyState(noResultsFor: search))
                    .listRowBackground(theme.surfaceRaised).listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(shown) { entry in row(entry) }
                } footer: {
                    Text("Tap a code to copy it.")
                }
                .listRowBackground(theme.surfaceRaised)
            }
        }
        .orivListStyle(theme)
        .listStyle(.insetGrouped)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: OrivStrings.search("codes"))
        .navigationTitle(PasswordsCodeText.listTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $shownDetail) { id in
            MobilePasswordDetail(id: id, passwords: passwords, maskGeneration: maskGeneration, open: open, edit: edit, delete: delete)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add Codes", systemImage: "plus") { adding = true }
                    .disabled(!passwords.isWindowUnlocked)
                    .accessibilityIdentifier("passwordsCodesAdd")
            }
        }
        .modifier(MobileSheetDone())
        .mobileUndo(undo)
        .sheet(isPresented: $adding) {
            NavigationStack { MobilePasswordsAddCodes(passwords: passwords, open: open, close: { adding = false }) }
                .passwordsSheetEnvironment(theme: theme, scheme: colorScheme, siteIcons: siteIcons)
        }
        .onChange(of: passwords.isWindowUnlocked) { _, open in if !open { adding = false } }
        .sensoryFeedback(.impact(weight: .light), trigger: copies)
        .task(id: copies) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = nil }
        }
    }

    private func row(_ entry: VaultEntry) -> some View {
        HStack(spacing: OrivSpacing.small) {
            Button { copy(entry) } label: {
                PasswordsRow(entry: entry) {
                    HStack(spacing: OrivSpacing.small) {
                        OneTimeCodeView(entry: entry, passwords: passwords, selectable: false)
                        if copied == entry.id {
                            Label(OrivStrings.copied, systemImage: "checkmark").font(OrivType.detail).foregroundStyle(theme.success)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            // Borderless, not plain: it still shows a press, and the info button stays separate.
            .buttonStyle(.borderless)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Copies the code")
            .accessibilityIdentifier("passwordsCode-\(entry.id.uuidString)")
            Button { shownDetail = entry.id } label: {
                Image(systemName: "info.circle").font(OrivType.body).foregroundStyle(theme.accent)
                    .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Details for \(entry.displayTitle)")
        }
    }

    private func copy(_ entry: VaultEntry) {
        guard let code = passwords.oneTimeCode(entry) else { return }
        SecretPasteboard.copy(code.code, secret: true)
        copied = entry.id
        copies += 1
        UIAccessibility.post(notification: .announcement, argument: "Verification code copied")
    }
}
