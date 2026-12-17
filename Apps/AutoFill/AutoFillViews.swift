import AuthenticationServices
import OrivDesign
import OrivVault
import SwiftUI

/// The list the system shows when the person picks Oriv from the key menu (iPhone) or the
/// passwords menu of a login field (Mac).
struct AutoFillListView: View {
    @Bindable var model: AutoFillModel
    let fill: (ASPasswordCredential) -> Void
    let cancel: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    private let presence = AutoFillModel.presence()

    var body: some View {
        chrome
            .alert(confirmTitle, isPresented: confirming, presenting: model.mismatch) { mismatch in
                Button("Cancel", role: .cancel) { model.mismatch = nil }
                Button("Use Password") { Task { if let login = await model.useAnyway(mismatch) { fill(login) } } }
            } message: { mismatch in
                Text(confirmMessage(mismatch))
            }
    }

    #if os(iOS)
    private var chrome: some View {
        NavigationStack {
            content
                .navigationTitle("Oriv Passwords")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                }
        }
    }
    #else
    /// The Mac sheet: a title and search field on top, the list, and Cancel at the bottom.
    private var chrome: some View {
        VStack(spacing: .zero) {
            VStack(alignment: .leading, spacing: OrivSpacing.small) {
                Text("Oriv Passwords").font(OrivType.title)
                if model.state == .ready, !model.all.isEmpty {
                    TextField("Search Passwords", text: $model.search, prompt: Text("Search Passwords"))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Search Passwords")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OrivSpacing.large)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
            }
            .padding(OrivSpacing.large)
        }
        .frame(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 520) // oriv:raw-metric (sheet size)
    }
    #endif

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Loading passwords")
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
            ContentUnavailableView("No Passwords", systemImage: "key",
                                   description: Text("Passwords you save in Oriv appear here."))
        } else {
            let lists = model.filtered
            let searching = !model.search.trimmingCharacters(in: .whitespaces).isEmpty
            List {
                if (model.site != nil && !searching) || !lists.suggested.isEmpty {
                    Section {
                        if lists.suggested.isEmpty {
                            Text("No passwords saved for this website.")
                                .font(OrivType.detail)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(lists.suggested) { row($0) }
                    } header: {
                        Text(model.site.map { "For \($0)" } ?? "Suggested")
                    }
                }
                if !lists.others.isEmpty {
                    Section(lists.suggested.isEmpty ? "All Passwords" : "Other Passwords") {
                        ForEach(lists.others) { row($0) }
                    }
                }
            }
            #if os(iOS)
            .searchable(text: $model.search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Passwords")
            #else
            .listStyle(.inset)
            #endif
            .overlay {
                if searching && lists.suggested.isEmpty && lists.others.isEmpty {
                    ContentUnavailableView.search(text: model.search)
                }
            }
            // Blocks a second tap while Face ID or Touch ID runs, without dimming the list.
            .allowsHitTesting(!model.isFilling)
        }
    }

    private func row(_ entry: VaultEntry) -> some View {
        Button {
            Task { if let login = await model.choose(entry) { fill(login) } }
        } label: {
            HStack(spacing: OrivSpacing.medium) {
                AutoFillMonogram(entry: entry)
                VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                    Text(entry.autoFillTitle)
                        .font(OrivType.body)
                        .foregroundStyle(.primary)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    Text(entry.autoFillSubtitle)
                        .font(OrivType.detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                Spacer(minLength: .zero)
            }
            .contentShape(Rectangle())
        }
        #if os(iOS)
        // Keeps the system's tap highlight; a List button otherwise tints its whole label blue.
        .tint(.primary)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(entry.autoFillSubtitle == entry.autoFillTitle
                            ? entry.autoFillTitle : "\(entry.autoFillTitle), \(entry.autoFillSubtitle)")
        .accessibilityHint("Confirms with \(presence), then fills this password")
    }

    private var confirmTitle: String {
        model.mismatch.map { "Use Password on \($0.site)?" } ?? ""
    }

    private func confirmMessage(_ mismatch: AutoFillModel.Mismatch) -> String {
        let savedFor = mismatch.entry.autoFillHost ?? "another website"
        let what = mismatch.entry.autoFillTitle == savedFor ? "This password" : "The password for \(mismatch.entry.autoFillTitle)"
        return "\(what) was saved for \(savedFor). Only use it on \(mismatch.site) if you trust this site."
    }

    private var confirming: Binding<Bool> {
        Binding { model.mismatch != nil } set: { if !$0 { model.mismatch = nil } }
    }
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
            }
            .containerRelativeFrame(.vertical, alignment: .center)
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360) // oriv:raw-metric (sheet size)
        #endif
    }
}
