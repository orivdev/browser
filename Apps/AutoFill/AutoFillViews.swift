import AuthenticationServices
import OrivDesign
import OrivVault
import SwiftUI

/// The list the system shows when the person picks Oriv from the key menu (iPhone) or the
/// passwords menu of a login field (Mac).
struct AutoFillListView: View {
    @Bindable var model: AutoFillModel
    let fill: (AutoFillModel.Credential) -> Void
    let cancel: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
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
    private var searching: Bool { !model.search.trimmingCharacters(in: .whitespaces).isEmpty }

    #if os(iOS)
    private var chrome: some View {
        NavigationStack {
            content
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
                Text(text.title).font(OrivType.title).accessibilityAddTraits(.isHeader)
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
        .onExitCommand(perform: hasList ? nil : cancel)
        .onAppear(perform: selectFirst)
        .onChange(of: model.search) { selectFirst() }
        .frame(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 520) // oriv:raw-metric (sheet size)
    }

    private var searchField: some View {
        HStack(spacing: OrivSpacing.xs) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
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
                Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, OrivSpacing.small)
        .padding(.vertical, OrivSpacing.xs)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: OrivRadius.control))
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
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(text.loading)
        case .unavailable(let title, let message, let symbol):
            ContentUnavailableView {
                Label(title, systemImage: symbol)
            } description: {
                Text(message)
            }
        case .ready:
            list
        }
    }

    @ViewBuilder private var list: some View {
        if model.all.isEmpty {
            ContentUnavailableView(text.emptyTitle, systemImage: text.symbol,
                                   description: Text(text.emptyMessage))
        } else {
            let lists = model.filtered
            let noResults = searching && lists.suggested.isEmpty && lists.others.isEmpty
            #if os(iOS)
            List { sections(lists) }
                .searchable(text: $model.search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(text.search))
                .overlay { if noResults { ContentUnavailableView.search(text: model.search) } }
                // Blocks a second tap while Face ID runs, without dimming the list.
                .allowsHitTesting(!model.isFilling)
            #else
            if noResults {
                ContentUnavailableView.search(text: model.search)
            } else {
                List(selection: $selection) { sections(lists) }
                    .listStyle(.inset)
                    .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
                        if let id = ids.first, let entry = model.all.first(where: { $0.id == id }) { choose(entry) }
                    }
                    .allowsHitTesting(!model.isFilling)
            }
            #endif
        }
    }

    @ViewBuilder private func sections(_ lists: (suggested: [VaultEntry], others: [VaultEntry])) -> some View {
        if (model.site != nil && !searching) || !lists.suggested.isEmpty {
            Section {
                if lists.suggested.isEmpty {
                    Text(text.noneForSite)
                        .font(OrivType.detail)
                        .foregroundStyle(.secondary)
                        #if os(macOS)
                        .selectionDisabled()
                        .listRowSeparator(.hidden)
                        #endif
                }
                ForEach(lists.suggested) { row($0) }
            } header: {
                Text(model.site.map { "For \($0)" } ?? "Suggested")
            }
        }
        if !lists.others.isEmpty {
            Section(lists.suggested.isEmpty ? text.all : text.others) {
                ForEach(lists.others) { row($0) }
            }
        }
    }

    private func choose(_ entry: VaultEntry) {
        Task { if let login = await model.choose(entry) { fill(login) } }
    }

    private func rowContent(_ entry: VaultEntry) -> some View {
        HStack(spacing: OrivSpacing.medium) {
            AutoFillMonogram(entry: entry)
            // A passkey row leads with the account: a site's passkeys differ only by it.
            let leadsWithAccount = model.mode == .passkeys && !entry.username.isEmpty
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(leadsWithAccount ? entry.username : entry.autoFillTitle)
                    .font(OrivType.body)
                    .foregroundStyle(.primary)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                Text(leadsWithAccount ? entry.autoFillHost ?? entry.autoFillTitle : entry.autoFillSubtitle)
                    .font(OrivType.detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: .zero)
            if model.mode != .passwords {
                Image(systemName: text.symbol).foregroundStyle(.tertiary).accessibilityHidden(true)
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
    var search: String { pick("Search Passwords", "Search Codes", "Search Passkeys") }
    var emptyTitle: String { pick("No Passwords", "No Verification Codes", "No Passkeys") }
    var emptyMessage: String {
        pick("Passwords you save in Oriv appear here.",
             "Add a verification code to a login in Oriv, and it appears here.",
             "Passkeys you create with Oriv Passwords appear here.")
    }
    var noneForSite: String {
        pick("No passwords saved for this website.", "No verification codes saved for this website.", "No passkeys saved for this website.")
    }
    var all: String { pick("All Passwords", "All Verification Codes", "All Passkeys") }
    var title: String { pick("Oriv Passwords", "Verification Codes", "Passkeys") }
    var loading: String { pick("Loading passwords", "Loading verification codes", "Loading passkeys") }
    var others: String { pick("Other Passwords", "Other Verification Codes", "Other Passkeys") }
    var this: String { pick("this password", "this verification code", "this passkey") }
    var symbol: String { pick("key", "lock.rotation", "person.badge.key") }
}

/// The site's first letter on a tinted square. Extensions never fetch site icons.
struct AutoFillMonogram: View {
    let entry: VaultEntry
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 32 // oriv:raw-metric (icon box that scales with text)

    var body: some View {
        Text(String((entry.autoFillHost ?? entry.autoFillTitle).prefix(1)).uppercased())
            .font(OrivType.title)
            .minimumScaleFactor(0.6)
            .foregroundStyle(.secondary)
            .frame(width: min(size, 48), height: min(size, 48)) // oriv:raw-metric (cap at large text sizes)
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: OrivRadius.control))
            .accessibilityHidden(true)
    }
}

/// Shown while Face ID or Touch ID runs for a suggestion the person picked.
struct AutoFillProgressView: View {
    var body: some View {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Unlocking Oriv Passwords")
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
            ContentUnavailableView {
                Label {
                    Text(isOnInOriv ? "Oriv Passwords Is On" : "Oriv Is Added to AutoFill")
                } icon: {
                    Image(systemName: isOnInOriv ? "checkmark.circle.fill" : "key.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(isOnInOriv ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
                }
            } description: {
                Text(isOnInOriv
                     ? "Your Oriv passwords now appear \(Self.place) in Safari and other apps. Each fill asks for \(presence)."
                     : "Open Oriv and turn on Passwords in Settings to fill your logins in Safari and other apps.")
            } actions: {
                Button("Done", action: done)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .containerRelativeFrame(.vertical, alignment: .center)
        }
        #if os(macOS)
        .onExitCommand(perform: done)
        .frame(minWidth: 420, minHeight: 360) // oriv:raw-metric (sheet size)
        #endif
    }
}
