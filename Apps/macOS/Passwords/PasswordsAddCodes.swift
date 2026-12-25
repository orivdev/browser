import AppKit
import OrivVault
import SwiftUI
import UniformTypeIdentifiers

/// Adds verification codes on Mac: choose or drop pictures of QR codes, or scan the open page,
/// review which login each code joins, then save. Setup links start at the review.
struct PasswordsAddCodesSheet: View {
    enum Step: Equatable { case capture, review, done(VaultCodeSaveResult) }
    enum Guide: String, CaseIterable { case google, microsoft }

    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let passwords: OrivPasswords
    @State private var collector: PasswordsCodeCollector
    @State private var step: Step
    @State private var guide: Guide?
    @State private var choosing = false
    @State private var reading = false
    @State private var targeted = false
    @State private var failed = false

    init(passwords: OrivPasswords, collector: PasswordsCodeCollector? = nil, step: Step = .capture, guide: Guide? = nil) {
        self.passwords = passwords
        _collector = State(initialValue: collector ?? PasswordsCodeCollector())
        _step = State(initialValue: step)
        _guide = State(initialValue: guide)
    }

    /// Where a collector that already holds something starts: one part of a larger export still
    /// needs the rest.
    static func step(for collector: PasswordsCodeCollector, passwords: OrivPasswords) -> Step {
        guard collector.isComplete || collector.collection.isEmpty else { return .capture }
        collector.review(with: passwords)
        return .review
    }

    var body: some View {
        Group {
            switch step {
            case .capture: capture
            case .review: review
            case .done(let result): done(result)
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { read(urls) }
        }
        .onChange(of: collector.note) { _, note in
            if let note { AccessibilityNotification.Announcement(note.text).post() }
        }
    }

    // MARK: Scanning

    private var capture: some View {
        OrivSheet(title: PasswordsCodeSetupText.title,
                  subtitle: "Use the QR code a website shows when you set up an authenticator app, or codes from another app.") {
            VStack(spacing: OrivSpacing.medium) {
                Image(systemName: "qrcode").font(OrivType.windowTitle).foregroundStyle(targeted ? theme.accent : theme.textSecondary)
                    .accessibilityHidden(true)
                Text("Drop pictures of QR codes here").font(OrivType.body).foregroundStyle(theme.text)
                HStack(spacing: OrivSpacing.small) {
                    Button("Choose Pictures…") { choosing = true }
                        .orivButton(.secondary, busy: reading)
                        .disabled(reading)
                        .accessibilityIdentifier("passwordsCodesPictures")
                    Button("Scan Current Page", action: scanPage)
                        .orivButton(.secondary)
                        .disabled(reading)
                        .help("Read the QR code on the page open in Oriv")
                        .accessibilityIdentifier("passwordsCodesScanPage")
                }
            }
            .padding(OrivSpacing.large)
            .frame(maxWidth: .infinity)
            .background(targeted ? theme.fillHover : theme.canvas, in: RoundedRectangle(cornerRadius: OrivRadius.panel))
            .overlay {
                RoundedRectangle(cornerRadius: OrivRadius.panel)
                    .strokeBorder(targeted ? theme.accent : theme.separator, style: StrokeStyle(lineWidth: OrivOutline.enhanced, dash: [OrivSpacing.xs]))
            }
            .dropDestination(for: URL.self) { urls, _ in read(urls); return !urls.isEmpty } isTargeted: { targeted = $0 }
            if let note = collector.note {
                Label(note.text, systemImage: note.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(OrivType.detail).foregroundStyle(note.isProblem ? theme.warning : theme.success)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("passwordsCodesNote")
            }
            VStack(alignment: .leading, spacing: OrivSpacing.medium) {
                Picker("Move from another app", selection: $guide) {
                    Text("Choose an App").tag(Guide?.none)
                    Text(PasswordsCodeSetupText.googleTitle).tag(Guide?.some(.google))
                    Text(PasswordsCodeSetupText.microsoftTitle).tag(Guide?.some(.microsoft))
                }
                .accessibilityIdentifier("passwordsCodesGuide")
                switch guide {
                case .google:
                    steps(PasswordsCodeSetupText.googleSteps + [PasswordsCodeSetupText.googleScan])
                case .microsoft:
                    paragraph(PasswordsCodeSetupText.microsoftWhy)
                    steps(["Open the account’s website in Oriv.", PasswordsCodeSetupText.microsoftSteps[1],
                           "Choose Scan Current Page here, then enter Oriv’s code on the website."])
                    paragraph(PasswordsCodeSetupText.microsoftWork)
                    paragraph(PasswordsCodeSetupText.microsoftPasswords)
                case nil: EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsGroupSurface()
        } actions: {
            OrivSheetCancel { dismiss() }
            Button("Next", action: startReview)
                .orivButton(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(collector.collection.setups.isEmpty)
                .accessibilityIdentifier("passwordsCodesNext")
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text).font(OrivType.detail).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    private func steps(_ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.small) {
                    Text("\(index + 1).").font(OrivType.detail.monospacedDigit()).foregroundStyle(theme.accent)
                    Text(step).font(OrivType.detail).foregroundStyle(theme.text).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func read(_ urls: [URL]) {
        reading = true
        Task {
            var data: [Data] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                data.append((try? Data(contentsOf: url, options: .mappedIfSafe)) ?? Data())
            }
            await collector.read(pictures: data)
            reading = false
            if collector.isComplete, collector.note?.isProblem == false { startReview() }
        }
    }

    private func scanPage() {
        reading = true
        Task {
            await collector.readCurrentPage()
            reading = false
            if collector.isComplete, collector.note?.isProblem == false { startReview() }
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
        return OrivSheet(title: "Review Codes",
                         subtitle: arrivals.isEmpty ? nil : "Found \(PasswordsCodeText.count(arrivals.count)). Choose the login each one belongs to.",
                         error: failed ? PasswordsCodeSetupText.saveFailed : nil) {
            if arrivals.isEmpty {
                paragraph(collector.note?.text ?? PasswordsCodeSetupText.unsupported)
            } else {
                if arrivals.count > 5 {
                    // oriv:raw-metric About six codes before the list scrolls.
                    ScrollView { list(arrivals) }.frame(height: 340)
                } else {
                    list(arrivals)
                }
            }
            if collector.collection.unsupported > 0 { paragraph(PasswordsCodeSetupText.skipped(collector.collection.unsupported)) }
        } actions: {
            OrivSheetCancel(isDefault: saving == 0) { dismiss() }
            if saving > 0 {
                Button(PasswordsCodeSetupText.save(saving), action: save)
                    .orivButton(.primary)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("passwordsCodesSave")
            }
        }
    }

    private func list(_ arrivals: [VaultCodeArrival]) -> some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            ForEach(arrivals) { arrival in
                if arrival.id != arrivals.first?.id { SettingsRowDivider() }
                row(arrival)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
    }

    private func row(_ arrival: VaultCodeArrival) -> some View {
        let entry = destinationEntry(arrival)
        let suggested = arrival.suggestions.compactMap(passwords.vault.entry).filter { $0.deletedAt == nil }
        let others = passwords.vault.entries.filter { $0.kind == .login && !arrival.suggestions.contains($0.id) }
        return HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.medium) {
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(arrival.title).font(OrivType.body).foregroundStyle(theme.text).lineLimit(1)
                if !arrival.setup.account.isEmpty, arrival.setup.account != arrival.title {
                    Text(arrival.setup.account).font(OrivType.detail).foregroundStyle(theme.textSecondary).lineLimit(1).truncationMode(.middle)
                }
                if entry?.hasOneTimeCode == true {
                    Text(PasswordsCodeSetupText.replaces).font(OrivType.caption).foregroundStyle(theme.warning)
                }
            }
            Spacer(minLength: OrivSpacing.small)
            Picker("Save \(arrival.title) to", selection: binding(arrival)) {
                Text("New login").tag(VaultCodeArrival.Destination.newLogin)
                Text(arrival.isAlreadySaved ? "Already saved" : "Don’t add").tag(VaultCodeArrival.Destination.skip)
                if !suggested.isEmpty { Section("Suggested") { ForEach(suggested) { option($0) } } }
                if !others.isEmpty { Section("Other logins") { ForEach(others) { option($0) } } }
            }
            .labelsHidden()
            // oriv:raw-metric Lines up the menus and leaves the names room.
            .frame(width: 240)
            .accessibilityIdentifier("passwordsCodeArrival-\(arrival.title)")
        }
    }

    private func option(_ entry: VaultEntry) -> some View {
        Text(entry.username.isEmpty ? entry.displayTitle : "\(entry.displayTitle) (\(entry.username))")
            .tag(VaultCodeArrival.Destination.login(entry.id))
    }

    private func destinationEntry(_ arrival: VaultCodeArrival) -> VaultEntry? {
        if case .login(let id) = arrival.destination { passwords.vault.entry(id) } else { nil }
    }

    private func binding(_ arrival: VaultCodeArrival) -> Binding<VaultCodeArrival.Destination> {
        Binding(get: { collector.arrivals?.first { $0.id == arrival.id }?.destination ?? arrival.destination },
                set: { new in
                    guard let index = collector.arrivals?.firstIndex(where: { $0.id == arrival.id }) else { return }
                    collector.arrivals?[index].destination = new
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
        OrivSheet(title: "Codes Added", subtitle: PasswordsCodeSetupText.done(result)) {
            // One code usually means a website is waiting for it.
            if result.logins.count == 1, let entry = passwords.vault.entry(result.logins[0]) {
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    Text(entry.displayTitle).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    HStack {
                        OneTimeCodeView(entry: entry, passwords: passwords)
                        Spacer(minLength: OrivSpacing.small)
                        Button("Copy Code") {
                            guard let code = passwords.oneTimeCode(entry) else { return }
                            SecretPasteboard.copy(code.code, secret: true)
                            AccessibilityNotification.Announcement("Verification code copied").post()
                        }
                        .orivButton(.secondary)
                    }
                    paragraph(PasswordsCodeSetupText.enterOnWebsite)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsGroupSurface()
            } else {
                paragraph(PasswordsCodeSetupText.keepOther)
            }
            if collector.usedPictures {
                Label(PasswordsCodeSetupText.deletePictures, systemImage: "exclamationmark.triangle.fill")
                    .font(OrivType.detail).foregroundStyle(theme.warning).fixedSize(horizontal: false, vertical: true)
            }
        } actions: {
            Button("Done") { dismiss() }
                .orivButton(.primary)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("passwordsCodesDone")
        }
    }
}
