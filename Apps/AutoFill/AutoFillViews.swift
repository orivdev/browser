import AuthenticationServices
import OrivDesign
import OrivVault
import SwiftUI

/// The list the system shows when the person picks Oriv from the key menu (iPhone) or the
/// passwords menu of a login field (Mac).
struct AutoFillListView: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Bindable var model: AutoFillModel
    let fill: (AutoFillModel.Credential) -> Void
    let cancel: () -> Void
    private let presence = AutoFillModel.presence()
    #if os(macOS)
    @State private var selection: UUID?
    @FocusState private var searchFocused: Bool
    #endif

    var body: some View {
        chrome
            .alert(confirmTitle, isPresented: confirming, presenting: model.mismatch) { mismatch in
                Button("Cancel", role: .cancel) { model.mismatch = nil }
                Button(text.use) { Task { if let login = await model.useAnyway(mismatch) { fill(login) } } }
            } message: { mismatch in
                Text(confirmMessage(mismatch))
            }
    }

    private var text: AutoFillListText { AutoFillListText(mode: model.mode) }

    private var hasList: Bool { model.state == .ready && !model.all.isEmpty }
    private var secondary: Color { AutoFillPalette.secondary(contrast) }
    private var searching: Bool { !model.search.trimmingCharacters(in: .whitespaces).isEmpty }

    #if os(iOS)
    private var chrome: some View {
        NavigationStack {
            content
                .background(AutoFillPalette.surface)
                .navigationTitle(text.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                }
        }
    }
    #else
    /// The Mac sheet: a title and search field on top, the list, and the buttons at the bottom.
    /// Arrow keys move through the list from the search field; Return or a double-click fills.
    private var chrome: some View {
        VStack(spacing: .zero) {
            VStack(alignment: .leading, spacing: OrivSpacing.small) {
                Text(text.title).font(OrivType.title).foregroundStyle(AutoFillPalette.text).accessibilityAddTraits(.isHeader)
                if hasList { searchField }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OrivSpacing.large)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: OrivSpacing.small) {
                Spacer()
                if hasList {
                    // While a search is typed, Escape clears it first.
                    Button("Cancel", action: cancel).keyboardShortcut(model.search.isEmpty ? .cancelAction : nil)
                    Button(text.use, action: fillSelection)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(selection == nil || model.isFilling)
                } else {
                    Button("Done", action: cancel)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(OrivSpacing.large)
        }
        .background(AutoFillPalette.surface)
        .onExitCommand(perform: hasList ? nil : cancel)
        .onAppear(perform: selectFirst)
        .onChange(of: model.search) { selectFirst() }
        .frame(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 520) // oriv:raw-metric (sheet size)
    }

    private var searchField: some View {
        HStack(spacing: OrivSpacing.xs) {
            Image(systemName: "magnifyingglass").foregroundStyle(secondary).accessibilityHidden(true)
            TextField(text.search, text: $model.search, prompt: Text(text.search))
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onKeyPress(.downArrow) { moveSelection(by: 1); return .handled }
                .onKeyPress(.upArrow) { moveSelection(by: -1); return .handled }
                .onKeyPress(.escape) {
                    guard !model.search.isEmpty else { return .ignored }
                    model.search = ""
                    return .handled
                }
            if !model.search.isEmpty {
                Button { model.search = "" } label: {
                    // Easier to press than the symbol alone, in the symbol's own room.
                    Image(systemName: "xmark.circle.fill").padding(OrivSpacing.small).contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .padding(-OrivSpacing.small)
                    .foregroundStyle(secondary)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, OrivSpacing.small)
        .padding(.vertical, OrivSpacing.xs)
        .background(AutoFillPalette.fill, in: RoundedRectangle(cornerRadius: OrivRadius.control))
        .onAppear { searchFocused = true }
    }

    private var visible: [VaultEntry] { let lists = model.filtered; return lists.suggested + lists.others }

    /// Picks the website's first login, or the first search result, so Return fills it. Nothing
    /// is picked when the website has no login, so Return never offers another site's password.
    private func selectFirst() {
        let lists = model.filtered
        selection = (lists.suggested.first ?? (searching ? lists.others.first : nil))?.id
    }

    private func moveSelection(by step: Int) {
        let ids = visible.map(\.id)
        guard !ids.isEmpty else { return }
        let index = selection.flatMap(ids.firstIndex) ?? (step > 0 ? -1 : ids.count)
        selection = ids[min(max(index + step, 0), ids.count - 1)]
    }

    private func fillSelection() {
        guard let selection, let entry = model.all.first(where: { $0.id == selection }) else { return }
        choose(entry)
    }
    #endif

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            centered(AutoFillMessage(message: text.loading, loading: true))
        case .unavailable(let title, let message, let symbol):
            centered(AutoFillMessage(symbol: symbol, ink: symbol == "exclamationmark.triangle" ? AutoFillPalette.warning : nil,
                                     title: title, message: message))
        case .ready:
            list
        }
    }

    @ViewBuilder private var list: some View {
        if model.all.isEmpty {
            centered(AutoFillMessage(message: text.empty))
        } else {
            let lists = model.filtered
            let noResults = searching && lists.suggested.isEmpty && lists.others.isEmpty
            #if os(iOS)
            List { sections(lists) }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .searchable(text: $model.search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(text.search))
                .overlay { if noResults { centered(AutoFillMessage(message: text.noResults(model.search))) } }
                // Blocks a second tap while Face ID runs, without dimming the list.
                .allowsHitTesting(!model.isFilling)
            #else
            if noResults {
                centered(AutoFillMessage(message: text.noResults(model.search)))
            } else {
                List(selection: $selection) { sections(lists) }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
                        if let id = ids.first, let entry = model.all.first(where: { $0.id == id }) { choose(entry) }
                    }
                    .allowsHitTesting(!model.isFilling)
            }
            #endif
        }
    }

    /// In the middle of the sheet, and scrolling when large text needs more room.
    private func centered(_ message: AutoFillMessage<EmptyView>) -> some View {
        ScrollView { message.containerRelativeFrame(.vertical, alignment: .center) }
            .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private func sections(_ lists: (suggested: [VaultEntry], others: [VaultEntry])) -> some View {
        if (model.site != nil && !searching) || !lists.suggested.isEmpty {
            Section {
                if lists.suggested.isEmpty {
                    Text(text.noneForSite)
                        .font(OrivType.detail)
                        .foregroundStyle(secondary)
                        #if os(macOS)
                        .selectionDisabled()
                        .listRowSeparator(.hidden)
                        #endif
                }
                ForEach(lists.suggested) { row($0) }
            } header: {
                Text(model.site.map { "For \($0)" } ?? "Suggested")
            }
            #if os(iOS)
            .listRowBackground(AutoFillPalette.surfaceRaised)
            #endif
        }
        if !lists.others.isEmpty {
            Section(lists.suggested.isEmpty ? text.all : text.others) {
                ForEach(lists.others) { row($0) }
            }
            #if os(iOS)
            .listRowBackground(AutoFillPalette.surfaceRaised)
            #endif
        }
    }

    private func choose(_ entry: VaultEntry) {
        Task { if let login = await model.choose(entry) { fill(login) } }
    }

    #if os(macOS)
    // The system's own inks, so a selected row stays readable on its accent.
    private static let titleInk = AnyShapeStyle(.primary)
    private var detailInk: AnyShapeStyle { AnyShapeStyle(.secondary) }
    #else
    private static let titleInk = AnyShapeStyle(AutoFillPalette.text)
    private var detailInk: AnyShapeStyle { AnyShapeStyle(secondary) }
    #endif

    private func rowContent(_ entry: VaultEntry) -> some View {
        // A passkey row leads with the account: a site's passkeys differ only by it.
        let leadsWithAccount = model.mode == .passkeys && !entry.username.isEmpty
        return PasswordsRowLayout(title: leadsWithAccount ? entry.username : entry.autoFillTitle,
                                  detail: leadsWithAccount ? entry.autoFillHost ?? entry.autoFillTitle : entry.autoFillSubtitle,
                                  titleInk: Self.titleInk, detailInk: detailInk) {
            AutoFillMonogram(entry: entry)
        } below: { EmptyView() } accessory: {
            if model.mode != .passwords {
                Image(systemName: text.symbol).foregroundStyle(detailInk).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func row(_ entry: VaultEntry) -> some View {
        #if os(iOS)
        Button { choose(entry) } label: { rowContent(entry) }
            // Keeps the system's tap highlight; a List button otherwise tints its whole label blue.
            .tint(.primary)
            .accessibilityLabel(rowLabel(entry))
            .accessibilityHint("Confirms with \(presence), then fills \(text.this)")
        #else
        rowContent(entry)
            .padding(.vertical, OrivSpacing.xxs)
            .listRowSeparator(.hidden)
            .tag(entry.id)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rowLabel(entry))
            .accessibilityHint("Press Return to confirm with \(presence) and fill \(text.this)")
        #endif
    }

    private func rowLabel(_ entry: VaultEntry) -> String {
        entry.autoFillSubtitle == entry.autoFillTitle ? entry.autoFillTitle : "\(entry.autoFillTitle), \(entry.autoFillSubtitle)"
    }

    private var confirmTitle: String {
        model.mismatch.map { "\(text.use) on \($0.site)?" } ?? ""
    }

    private func confirmMessage(_ mismatch: AutoFillModel.Mismatch) -> String {
        let savedFor = mismatch.entry.autoFillHost ?? "another website"
        let noun = model.mode == .codes ? "code" : model.mode == .passkeys ? "passkey" : "password"
        let what = mismatch.entry.autoFillTitle == savedFor ? "This \(noun)" : "The \(noun) for \(mismatch.entry.autoFillTitle)"
        return "\(what) was saved for \(savedFor). Only use it on \(mismatch.site) if you trust this site."
    }

    private var confirming: Binding<Bool> {
        Binding { model.mismatch != nil } set: { if !$0 { model.mismatch = nil } }
    }
}

/// The list's words for passwords or for verification codes.
struct AutoFillListText {
    let mode: AutoFillModel.Mode

    private func pick(_ password: String, _ code: String, _ passkey: String) -> String {
        switch mode {
        case .passwords: password
        case .codes: code
        case .passkeys: passkey
        }
    }

    var use: String { pick("Use Password", "Use Code", "Use Passkey") }
    var search: String { pick("Search passwords", "Search codes", "Search passkeys") }
    var empty: String {
        pick("No passwords yet. Passwords you save in Oriv appear here.",
             "No verification codes yet. Add one to a login in Oriv, and it appears here.",
             "No passkeys yet. Passkeys you create with Oriv Passwords appear here.")
    }
    func noResults(_ search: String) -> String { "No results for “\(search.trimmingCharacters(in: .whitespaces))”." }
    var noneForSite: String {
        pick("No passwords saved for this website.", "No verification codes saved for this website.", "No passkeys saved for this website.")
    }
    var all: String { pick("All passwords", "All verification codes", "All passkeys") }
    var title: String { pick("Passwords", "Verification codes", "Passkeys") }
    var loading: String { pick("Loading passwords…", "Loading verification codes…", "Loading passkeys…") }
    var others: String { pick("Other passwords", "Other verification codes", "Other passkeys") }
    var this: String { pick("this password", "this verification code", "this passkey") }
    var symbol: String { pick("key", "lock.rotation", "person.badge.key") }
}

/// The site's first letter on a tinted square. Extensions never fetch site icons.
struct AutoFillMonogram: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let entry: VaultEntry
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 32 // oriv:raw-metric (icon box that scales with text)

    var body: some View {
        Text(String((entry.autoFillHost ?? entry.autoFillTitle).prefix(1)).uppercased())
            .font(OrivType.title)
            .minimumScaleFactor(0.6)
            .foregroundStyle(AutoFillPalette.secondary(contrast))
            .frame(width: min(size, 48), height: min(size, 48)) // oriv:raw-metric (cap at large text sizes)
            .background(AutoFillPalette.fill, in: RoundedRectangle(cornerRadius: OrivRadius.control))
            .accessibilityHidden(true)
    }
}

/// Shown while Face ID or Touch ID runs for a suggestion the person picked.
struct AutoFillProgressView: View {
    var body: some View {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Unlocking Oriv Passwords")
            .background(AutoFillPalette.surface)
            #if os(macOS)
            .frame(minWidth: 260, minHeight: 140) // oriv:raw-metric (sheet size while Touch ID runs)
            #endif
    }
}

/// Shown once, when the person turns Oriv on in (System) Settings → General → AutoFill & Passwords.
struct AutoFillConfigurationView: View {
    #if os(macOS)
    private static let place = "in login fields"
    #else
    private static let place = "above the keyboard"
    #endif

    /// Whether Oriv Passwords is on inside Oriv. Turning on the extension alone fills nothing.
    let isOnInOriv: Bool
    let presence: String
    let done: () -> Void

    var body: some View {
        ScrollView {
            AutoFillMessage(symbol: isOnInOriv ? "checkmark.circle.fill" : "key.fill",
                            ink: isOnInOriv ? AutoFillPalette.success : nil,
                            title: isOnInOriv ? "Oriv Passwords is on" : "Oriv is added to AutoFill",
                            message: isOnInOriv
                                ? "Your Oriv passwords now appear \(Self.place) in Safari and other apps. Each fill asks for \(presence)."
                                : "Open Oriv and turn on Passwords in Settings to fill your logins in Safari and other apps.") {
                Button("Done", action: done)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .containerRelativeFrame(.vertical, alignment: .center)
        }
        .background(AutoFillPalette.surface)
        #if os(macOS)
        .onExitCommand(perform: done)
        .frame(minWidth: 420, minHeight: 360) // oriv:raw-metric (sheet size)
        #endif
    }
}
