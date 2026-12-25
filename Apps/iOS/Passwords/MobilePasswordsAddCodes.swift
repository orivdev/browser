import OrivVault
import PhotosUI
import SwiftUI
import UIKit

/// Adds verification codes: scan QR codes or choose pictures of them, review which login each
/// code joins, then save. Setup links from websites and other apps start at the review.
struct MobilePasswordsAddCodes: View {
    enum Step: Equatable { case capture, review, done(VaultCodeSaveResult) }

    @Environment(\.browserTheme) private var theme
    let passwords: OrivPasswords
    /// Opens a website, closing this sheet.
    let open: (URL) -> Void
    /// Closes the whole sheet, from a pushed screen too.
    let close: () -> Void
    @State private var collector: PasswordsCodeCollector
    @State private var step: Step
    @State private var pictures: [PhotosPickerItem] = []
    @State private var reading = false
    @State private var failed = false
    @State private var copies = 0

    init(passwords: OrivPasswords, collector: PasswordsCodeCollector? = nil, step: Step = .capture,
         open: @escaping (URL) -> Void, close: @escaping () -> Void) {
        self.passwords = passwords
        self.open = open
        self.close = close
        _collector = State(initialValue: collector ?? PasswordsCodeCollector())
        _step = State(initialValue: step)
    }

    var body: some View {
        Group {
            switch step {
            case .capture: capture
            case .review: review
            case .done(let result): done(result)
            }
        }
        .orivListStyle(theme)
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(trigger: collector.note) { _, note in note.map { $0.isProblem ? .warning : .success } }
        .sensoryFeedback(.success, trigger: step) { _, now in if case .done = now { true } else { false } }
        .sensoryFeedback(.error, trigger: failed) { _, now in now }
        .sensoryFeedback(.impact(weight: .light), trigger: copies)
        .onChange(of: collector.note) { _, note in
            if let note { AccessibilityNotification.Announcement(note.text).post() }
        }
    }

    // MARK: Scanning

    private var capture: some View {
        Form {
            Section {
                MobileCodeCamera { text in
                    collector.read(text)
                    if collector.isComplete { startReview() }
                }
                // oriv:raw-metric Square enough to frame a QR code, with room for the choices under it.
                .frame(height: 300)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                PhotosPicker(selection: $pictures, matching: .images) {
                    HStack(spacing: OrivSpacing.small) {
                        Label("Choose Pictures…", systemImage: "photo.on.rectangle").foregroundStyle(theme.accent)
                        if reading { ProgressView().controlSize(.small) }
                    }
                    .frame(minHeight: OrivTarget.touch.height)
                }
                .disabled(reading)
                .accessibilityIdentifier("passwordsCodesPictures")
            } footer: {
                if let note = collector.note {
                    Label(note.text, systemImage: note.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(note.isProblem ? theme.warning : theme.success)
                        .accessibilityIdentifier("passwordsCodesNote")
                } else {
                    Text("Scan the QR code a website shows when you set up an authenticator app, or one from Google Authenticator.")
                }
            }
            .listRowBackground(theme.surfaceRaised)
            MobileAuthenticatorRows(passwords: passwords, open: open, close: close)
        }
        .navigationTitle(PasswordsCodeSetupText.title)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) }
            // An export with a part that can't be scanned can still go on with the rest.
            if !collector.collection.setups.isEmpty {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Next", action: startReview).accessibilityIdentifier("passwordsCodesNext")
                }
            }
        }
        .onChange(of: pictures) { _, items in
            guard !items.isEmpty else { return }
            reading = true
            Task {
                var data: [Data] = []
                for item in items { if let picture = try? await item.loadTransferable(type: Data.self) { data.append(picture) } }
                await collector.read(pictures: data)
                pictures = []
                reading = false
                if collector.isComplete, collector.note?.isProblem == false { startReview() }
            }
        }
    }

    private func startReview() {
        guard step == .capture else { return }
        collector.review(with: passwords)
        if collector.arrivals != nil { step = .review }
    }

    // MARK: Review

    private var review: some View {
        let arrivals = collector.arrivals ?? []
        let saving = collector.savingCount
        return Form {
            if failed {
                Section {
                    Label(PasswordsCodeSetupText.saveFailed, systemImage: "exclamationmark.triangle.fill")
                        .font(OrivType.detail).foregroundStyle(theme.danger)
                }
                .listRowBackground(theme.surfaceRaised)
            }
            if !arrivals.isEmpty {
                Section {
                    ForEach(arrivals) { arrival in
                        NavigationLink {
                            MobileCodeDestination(arrival: binding(arrival), passwords: passwords)
                        } label: { row(arrival) }
                            .accessibilityIdentifier("passwordsCodeArrival-\(arrival.title)")
                    }
                } header: {
                    Text("Found \(PasswordsCodeText.count(arrivals.count))")
                } footer: {
                    Text("Tap a code to choose the login it belongs to.")
                }
                .listRowBackground(theme.surfaceRaised)
            }
            if collector.collection.unsupported > 0 {
                Section("Not added") {
                    Text(PasswordsCodeSetupText.skipped(collector.collection.unsupported))
                        .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                }
                .listRowBackground(theme.surfaceRaised)
            } else if arrivals.isEmpty, let note = collector.note {
                Section { Text(note.text).font(OrivType.body).foregroundStyle(theme.text) }
                    .listRowBackground(theme.surfaceRaised)
            }
            if saving == 0, !arrivals.isEmpty, arrivals.allSatisfy(\.isAlreadySaved) {
                Section {} footer: { Text("Oriv Passwords already has every one of these codes.") }
            }
        }
        .navigationTitle("Review Codes")
        .navigationBarBackButtonHidden()
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) } }
        .safeAreaInset(edge: .bottom, spacing: .zero) {
            if saving > 0 {
                MobilePasswordsBottomButton(title: PasswordsCodeSetupText.save(saving), id: "passwordsCodesSave", action: save)
            } else {
                MobilePasswordsBottomButton(title: "Done", id: "passwordsCodesDone", action: close)
            }
        }
    }

    private func row(_ arrival: VaultCodeArrival) -> some View {
        let entry = destinationEntry(arrival)
        return VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
            Text(arrival.title).font(OrivType.body).foregroundStyle(theme.text).rowTitleLines()
            if !arrival.setup.account.isEmpty, arrival.setup.account != arrival.title {
                Text(arrival.setup.account).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            // A list spaces a Label's symbol like a row's; this one belongs to a line of text.
            HStack(spacing: OrivSpacing.xxs) {
                Image(systemName: MobileCodeDestination.symbol(arrival.destination)).accessibilityHidden(true)
                Text(PasswordsCodeSetupText.destination(arrival, entry: entry))
            }
            .font(OrivType.detail).foregroundStyle(arrival.destination == .skip ? theme.textTertiary : theme.accent)
            if entry?.hasOneTimeCode == true {
                Text(PasswordsCodeSetupText.replaces).font(OrivType.caption).foregroundStyle(theme.warning)
            }
        }
        .frame(minHeight: OrivTarget.touch.height)
        .accessibilityElement(children: .combine)
    }

    private func destinationEntry(_ arrival: VaultCodeArrival) -> VaultEntry? {
        if case .login(let id) = arrival.destination { passwords.vault.entry(id) } else { nil }
    }

    private func binding(_ arrival: VaultCodeArrival) -> Binding<VaultCodeArrival> {
        Binding(get: { collector.arrivals?.first { $0.id == arrival.id } ?? arrival },
                set: { new in
                    guard let index = collector.arrivals?.firstIndex(where: { $0.id == arrival.id }) else { return }
                    collector.arrivals?[index] = new
                })
    }

    private func save() {
        guard let arrivals = collector.arrivals, let result = passwords.save(arrivals, page: collector.page) else {
            failed = true
            return
        }
        failed = false
        step = .done(result)
    }

    // MARK: Done

    private func done(_ result: VaultCodeSaveResult) -> some View {
        Form {
            Section {
                Label {
                    Text(PasswordsCodeSetupText.done(result)).font(OrivType.body).foregroundStyle(theme.text)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.success)
                }
            }
            .listRowBackground(theme.surfaceRaised)
            // One code usually means a website is waiting for it.
            if result.logins.count == 1, let entry = passwords.vault.entry(result.logins[0]) {
                Section {
                    HStack {
                        OneTimeCodeView(entry: entry, passwords: passwords)
                        Spacer(minLength: OrivSpacing.small)
                        Button("Copy", systemImage: "doc.on.doc") {
                            guard let code = passwords.oneTimeCode(entry) else { return }
                            SecretPasteboard.copy(code.code, secret: true)
                            copies += 1
                            UIAccessibility.post(notification: .announcement, argument: "Verification code copied")
                        }
                        .labelStyle(.iconOnly).foregroundStyle(theme.accent)
                        .frame(minWidth: OrivTarget.touch.width, minHeight: OrivTarget.touch.height)
                        .accessibilityLabel("Copy verification code")
                    }
                } header: { Text(entry.displayTitle) } footer: { Text(PasswordsCodeSetupText.enterOnWebsite) }
                .listRowBackground(theme.surfaceRaised)
            } else {
                Section {
                    Label(PasswordsCodeSetupText.keepOther, systemImage: "arrow.triangle.2.circlepath")
                        .font(OrivType.detail).foregroundStyle(theme.text)
                }
                .listRowBackground(theme.surfaceRaised)
            }
            if collector.usedPictures {
                Section {
                    Label {
                        Text(PasswordsCodeSetupText.deletePictures).font(OrivType.detail).foregroundStyle(theme.text)
                    } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warning) }
                }
                .listRowBackground(theme.surfaceRaised)
            }
        }
        .navigationTitle("Codes Added")
        .navigationBarBackButtonHidden()
        .safeAreaInset(edge: .bottom, spacing: .zero) {
            MobilePasswordsBottomButton(title: "Done", id: "passwordsCodesDone", action: close)
        }
    }
}

/// Chooses the login a code joins.
struct MobileCodeDestination: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Binding var arrival: VaultCodeArrival
    let passwords: OrivPasswords
    @State private var search = ""

    static func symbol(_ destination: VaultCodeArrival.Destination) -> String {
        switch destination {
        case .newLogin: "plus.circle"
        case .login: "key"
        case .skip: "minus.circle"
        }
    }

    var body: some View {
        let suggested = arrival.suggestions.compactMap(passwords.vault.entry).filter { $0.deletedAt == nil }
        let logins = passwords.vault.entries.filter { $0.kind == .login && $0.matches(search) }
            .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        List {
            if search.isBlank {
                Section {
                    choice("New login", detail: nil, .newLogin)
                    choice("Don’t add", detail: nil, .skip)
                }
                .listRowBackground(theme.surfaceRaised)
                if !suggested.isEmpty {
                    Section("Suggested") { ForEach(suggested) { login($0) } }.listRowBackground(theme.surfaceRaised)
                }
            }
            if !logins.isEmpty {
                Section(search.isBlank ? "All logins" : "Results") { ForEach(logins) { login($0) } }.listRowBackground(theme.surfaceRaised)
            } else if !search.isBlank {
                BrowserEmptyState("No results for “\(search.trimmingCharacters(in: .whitespaces))”.")
                    .listRowBackground(theme.surfaceRaised).listRowSeparator(.hidden)
            }
        }
        .orivListStyle(theme)
        .listStyle(.insetGrouped)
        .searchable(text: $search, prompt: "Search logins")
        .navigationTitle(arrival.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func login(_ entry: VaultEntry) -> some View {
        choice(entry.displayTitle, detail: entry.hasOneTimeCode ? "\(entry.subtitle). \(PasswordsCodeSetupText.replaces)" : entry.subtitle,
               .login(entry.id), icon: entry)
    }

    private func choice(_ title: String, detail: String?, _ destination: VaultCodeArrival.Destination, icon: VaultEntry? = nil) -> some View {
        let selected = arrival.destination == destination
        return Button { arrival.destination = destination; dismiss() } label: {
            HStack(spacing: OrivSpacing.medium) {
                if let icon {
                    PasswordsItemIcon(entry: icon, size: OrivSpacing.xxl)
                } else {
                    Image(systemName: Self.symbol(destination)).foregroundStyle(theme.accent)
                        .frame(width: OrivSpacing.xxl, height: OrivSpacing.xxl).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                    Text(title).font(OrivType.body).foregroundStyle(theme.text).rowTitleLines()
                    if let detail { Text(detail).font(OrivType.detail).foregroundStyle(theme.textSecondary).lineLimit(2) }
                }
                Spacer(minLength: OrivSpacing.small)
                if selected { Image(systemName: "checkmark").foregroundStyle(theme.accent).accessibilityHidden(true) }
            }
            .frame(minHeight: OrivTarget.touch.height)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: Other authenticator apps

/// Google Authenticator and Microsoft Authenticator, each with its own way out.
struct MobileAuthenticatorRows: View {
    @Environment(\.browserTheme) private var theme
    let passwords: OrivPasswords
    let open: (URL) -> Void
    let close: () -> Void

    var body: some View {
        Section("Move from another app") {
            NavigationLink { MobileGoogleAuthenticatorGuide(passwords: passwords, open: open, close: close) } label: {
                label(PasswordsCodeSetupText.googleTitle, symbol: "qrcode.viewfinder")
            }
            .accessibilityIdentifier("passwordsGoogleAuthenticator")
            NavigationLink { MobileMicrosoftAuthenticatorGuide(passwords: passwords, open: open) } label: {
                label(PasswordsCodeSetupText.microsoftTitle, symbol: "list.bullet.rectangle")
            }
            .accessibilityIdentifier("passwordsMicrosoftAuthenticator")
        }
        .listRowBackground(theme.surfaceRaised)
    }

    private func label(_ title: String, symbol: String) -> some View {
        Label { Text(title).font(OrivType.body).foregroundStyle(theme.text) } icon: {
            Image(systemName: symbol).foregroundStyle(theme.textSecondary)
        }
        .frame(minHeight: OrivTarget.touch.height)
    }
}

private struct MobileGuideSteps: View {
    @Environment(\.browserTheme) private var theme
    let steps: [String]

    var body: some View {
        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
            HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.medium) {
                Text("\(index + 1)").font(OrivType.bodyEmphasized.monospacedDigit()).foregroundStyle(theme.accent)
                    .accessibilityLabel("Step \(index + 1)")
                Text(step).font(OrivType.body).foregroundStyle(theme.text).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, OrivSpacing.xxs)
            .accessibilityElement(children: .combine)
        }
    }
}

struct MobileGoogleAuthenticatorGuide: View {
    @Environment(\.browserTheme) private var theme
    let passwords: OrivPasswords
    let open: (URL) -> Void
    let close: () -> Void
    @State private var scanning = false

    var body: some View {
        Form {
            Section {
                MobileGuideSteps(steps: PasswordsCodeSetupText.googleSteps + [PasswordsCodeSetupText.googleScan])
            } footer: { Text("Your codes stay in Google Authenticator too, until you remove them there.") }
            .listRowBackground(theme.surfaceRaised)
        }
        .orivListStyle(theme)
        .navigationTitle(PasswordsCodeSetupText.googleTitle)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: .zero) {
            MobilePasswordsBottomButton(title: "Scan QR Codes", id: "passwordsGoogleScan") { scanning = true }
        }
        .navigationDestination(isPresented: $scanning) {
            MobilePasswordsAddCodes(passwords: passwords, open: open, close: close).navigationBarBackButtonHidden()
        }
    }
}

/// Microsoft Authenticator can't export, so this helps set each account up again.
struct MobileMicrosoftAuthenticatorGuide: View {
    @Environment(\.browserTheme) private var theme
    let passwords: OrivPasswords
    let open: (URL) -> Void
    @State private var search = ""

    var body: some View {
        let all = passwords.vault.entries.filter { $0.kind == .login && !$0.hasOneTimeCode && !$0.sites.isEmpty }
            .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        let shown = all.filter { $0.matches(search) }
        List {
            if search.isBlank {
                Section { Text(PasswordsCodeSetupText.microsoftWhy).font(OrivType.body).foregroundStyle(theme.text) }
                    .listRowBackground(theme.surfaceRaised)
                Section("For each account") { MobileGuideSteps(steps: PasswordsCodeSetupText.microsoftSteps) }
                    .listRowBackground(theme.surfaceRaised)
                Section {
                    Label(PasswordsCodeSetupText.microsoftWork, systemImage: "building.2")
                    Label(PasswordsCodeSetupText.microsoftPasswords, systemImage: "key")
                }
                .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                .listRowBackground(theme.surfaceRaised)
            }
            if !all.isEmpty {
                Section {
                    if shown.isEmpty { BrowserEmptyState("No results for “\(search.trimmingCharacters(in: .whitespaces))”.").listRowSeparator(.hidden) }
                    ForEach(shown) { entry in
                        Button { if let url = entry.sites.first.flatMap(URL.init(string:)) { open(url) } } label: {
                            HStack(spacing: OrivSpacing.medium) {
                                PasswordsItemIcon(entry: entry, size: OrivSpacing.xxl)
                                VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                                    Text(entry.displayTitle).font(OrivType.body).foregroundStyle(theme.text).rowTitleLines()
                                    Text(entry.subtitle).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right").font(OrivType.caption).foregroundStyle(theme.textTertiary)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: OrivTarget.touch.height)
                            .contentShape(Rectangle())
                        }
                        .accessibilityHint("Opens the website")
                    }
                } header: { Text("Logins without a code") }
                .listRowBackground(theme.surfaceRaised)
            }
        }
        .orivListStyle(theme)
        .listStyle(.insetGrouped)
        .searchable(text: $search, prompt: "Search logins")
        .navigationTitle(PasswordsCodeSetupText.microsoftTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The wide button under a Passwords sheet's form.
struct MobilePasswordsBottomButton: View {
    @Environment(\.browserTheme) private var theme
    let title: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .orivButton(.primary)
            .controlSize(.large)
            .padding(OrivSpacing.large)
            .background(theme.surface.ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) { Divider() }
            .accessibilityIdentifier(id)
    }
}

// MARK: Setup links

/// Shows a setup link from a website or another app, over whatever is on screen, after Face ID.
struct MobilePasswordsCodeSetupSheet: ViewModifier {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.siteIcons) private var siteIcons
    let open: (URL) -> Void
    @State private var arrival: Arrival?

    struct Arrival: Identifiable {
        let id = UUID()
        let collector: PasswordsCodeCollector
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: PasswordsCodeSetup.shared.pending != nil, initial: true) { _, pending in
                guard pending, let collector = PasswordsCodeSetup.shared.take() else { return }
                arrival = Arrival(collector: collector)
            }
            .sheet(item: $arrival) { arrival in
                NavigationStack {
                    MobilePasswordsCodeSetupView(passwords: .shared, collector: arrival.collector,
                                                 open: { url in self.arrival = nil; open(url) }, close: { self.arrival = nil })
                }
                .passwordsSheetEnvironment(theme: theme, scheme: colorScheme, siteIcons: siteIcons)
            }
    }
}

/// Unlocks Oriv Passwords, or offers to turn it on, then reviews the code.
struct MobilePasswordsCodeSetupView: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.scenePhase) private var phase
    @Bindable var passwords: OrivPasswords
    let collector: PasswordsCodeCollector
    let open: (URL) -> Void
    let close: () -> Void
    /// Set once the codes have been matched to logins, so locking and unlocking keeps the choices.
    @State private var step: MobilePasswordsAddCodes.Step?

    var body: some View {
        Group {
            if passwords.isReady, passwords.isWindowUnlocked, let step {
                MobilePasswordsAddCodes(passwords: passwords, collector: collector, step: step, open: open, close: close)
            } else {
                ScrollView {
                    PasswordsGate(passwords: passwords, unlocksOnAppear: true)
                        .containerRelativeFrame(.vertical, alignment: .center)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .background(theme.canvas)
                .navigationTitle(PasswordsCodeSetupText.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) } }
            }
        }
        .onChange(of: passwords.isReady && passwords.isWindowUnlocked, initial: true) { _, isOpen in
            guard isOpen, step == nil else { return }
            // One part of a larger export starts at the scanner, which asks for the rest.
            if collector.isComplete || collector.collection.isEmpty { collector.review(with: passwords); step = .review } else { step = .capture }
        }
    }
}
