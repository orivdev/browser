import AppKit
import BrowserCore
import SwiftUI
import UniformTypeIdentifiers

extension LinkRule {
    /// "Slack links to github.com", "All Mail links" or "Links to github.com".
    var summary: String {
        switch (source, site) {
        case (let source?, let site?): "\(source.name) links to \(site.title)"
        case (let source?, nil): "All \(source.name) links"
        case (nil, let site?): "Links to \(site.title)"
        case (nil, nil): "No links"
        }
    }
}

/// The rule being written, as the fields hold it.
struct LinkRuleDraft: Identifiable, Equatable {
    var id = UUID()
    var source: LinkSource?
    var site = ""
    var destination: LinkDestination

    init(destination: LinkDestination) { self.destination = destination }
    init(_ rule: LinkRule) {
        id = rule.id; source = rule.source; site = rule.site?.title ?? ""; destination = rule.destination
    }
    private var hasSite: Bool { !site.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// The finished rule, or nil while a field still needs something.
    var rule: LinkRule? {
        let place = LinkSite(site)
        guard !hasSite || place != nil else { return nil }
        let rule = LinkRule(id: id, source: source, site: place, destination: destination)
        return rule.isComplete ? rule : nil
    }
    var problem: String? {
        hasSite && LinkSite(site) == nil ? "Enter a site such as github.com, or part of one such as github.com/acme." : nil
    }
}

/// Settings for where links from chosen apps and sites open, with a box to try one.
struct LinkRulesGroup: View {
    @Environment(\.browserTheme) private var theme
    let profiles: BrowserProfiles
    @State private var draft: LinkRuleDraft?
    @State private var testLink = ""
    @State private var testSource: LinkSource?
    @State private var deleting: LinkRule?

    var body: some View {
        SettingsGroup(OrivStrings.linkRules, scope: "All profiles on this Mac",
                      detail: "Choose where links from an app, or to a site, open. The first rule that matches is used. Every other link follows the settings above.") {
            ForEach(profiles.linkRules) { rule in row(rule) }
            Button("Add Rule…", systemImage: "plus") { draft = LinkRuleDraft(destination: .profile(profiles.active.id)) }
                .orivButton(.secondary)
                .accessibilityIdentifier("addLinkRule")
            if !profiles.linkRules.isEmpty { testBox }
        }
        .sheet(item: $draft) { draft in
            LinkRuleEditor(draft: draft, isNew: !profiles.linkRules.contains { $0.id == draft.id }, profiles: profiles.available,
                           save: save)
        }
        .confirmationDialog("Delete this link rule?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                            presenting: deleting) { rule in
            Button("Delete Rule", role: .destructive) { profiles.linkRules.removeAll { $0.id == rule.id } }
            Button("Cancel", role: .cancel) {}
        } message: { rule in Text("“\(rule.summary)” is deleted. These links then follow your other rules and settings.") }
    }

    private func save(_ rule: LinkRule) {
        if let index = profiles.linkRules.firstIndex(where: { $0.id == rule.id }) { profiles.linkRules[index] = rule }
        else { profiles.linkRules.append(rule) }
    }
    private func move(_ rule: LinkRule, by step: Int) {
        guard let index = profiles.linkRules.firstIndex(where: { $0.id == rule.id }),
              profiles.linkRules.indices.contains(index + step) else { return }
        profiles.linkRules.swapAt(index, index + step)
    }

    private func row(_ rule: LinkRule) -> some View {
        let missing = isMissing(rule)
        return VStack(alignment: .leading, spacing: OrivSpacing.xs) {
            HStack(spacing: OrivSpacing.small) {
                LinkSourceIcon(source: rule.source)
                Text(rule.summary).font(OrivType.body).lineLimit(2).truncationMode(.middle)
                Spacer(minLength: OrivSpacing.small)
                LinkDestinationLabel(destination: rule.destination, profiles: profiles.available)
                Menu {
                    Button("Edit…") { draft = LinkRuleDraft(rule) }
                    Button("Move Up") { move(rule, by: -1) }.disabled(profiles.linkRules.first?.id == rule.id)
                    Button("Move Down") { move(rule, by: 1) }.disabled(profiles.linkRules.last?.id == rule.id)
                    Divider()
                    Button("Delete Rule…", role: .destructive) { deleting = rule }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                }
                    .menuStyle(.button).orivButton(.quiet).menuIndicator(.hidden).fixedSize()
                    .help("Rule Options")
                    .accessibilityLabel("Options for \(rule.summary)")
            }
            if missing {
                OrivErrorLabel("This rule is skipped because its profile isn’t available. Edit it to choose another.")
            }
        }
        .accessibilityElement(children: .contain)
    }
    private func isMissing(_ rule: LinkRule) -> Bool {
        if case .profile(let id) = rule.destination { return !profiles.available.contains { $0.id == id } }
        return false
    }

    /// The apps the rules name. Any other app gives the same answer as every app not listed.
    private var sources: [LinkSource] {
        profiles.linkRules.compactMap(\.source).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
    private var testBox: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            HStack(spacing: OrivSpacing.small) {
                TextField("Test a link", text: $testLink, prompt: Text("Paste a link to see where it opens"))
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("linkRuleTest")
                if !sources.isEmpty {
                    Picker("From", selection: $testSource) {
                        Text("Any other app").tag(LinkSource?.none)
                        ForEach(sources, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }.fixedSize()
                }
            }
            if let answer = Self.answer(testLink, from: sources.contains { $0 == testSource } ? testSource : nil, profiles: profiles) {
                Text(answer).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("linkRuleAnswer")
            }
        }
    }

    /// What happens to a link, decided by the same code that opens it.
    static func answer(_ text: String, from source: LinkSource?, profiles: BrowserProfiles) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let url = URL(string: text.contains("://") ? text : "https://" + text), url.host?.isEmpty == false,
              ExternalLinkRouting.accepts(url) else { return "This isn’t a web link." }
        let (destination, rule) = profiles.linkDestination(for: url, from: source?.id)
        let place: String = switch destination {
        case .privately: "in a private tab"
        case .profile(let id): "in \(profiles.available.first { $0.id == id }?.name ?? profiles.active.name)"
        }
        if let rule { return "Opens \(place), because of “\(rule.summary)”." }
        if profiles.asksWhereToOpen(url, from: source?.id) { return "No rule matches, and it may sign you in or work only once, so Oriv asks first." }
        return "No rule matches, so it opens \(place)."
    }
}

/// The app a rule is about, or a globe for a rule about a site.
private struct LinkSourceIcon: View {
    @Environment(\.browserTheme) private var theme
    let source: LinkSource?

    var body: some View {
        Group {
            if let source, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.id) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable()
            } else {
                Image(systemName: source == nil ? "globe" : "app.dashed").foregroundStyle(theme.textSecondary)
            }
        }
        .frame(width: OrivSpacing.xl, height: OrivSpacing.xl)
        .accessibilityHidden(true)
    }
}

private struct LinkDestinationLabel: View {
    @Environment(\.browserTheme) private var theme
    let destination: LinkDestination
    let profiles: [BrowserProfile]

    var body: some View {
        HStack(spacing: OrivSpacing.xs) {
            switch destination {
            case .privately:
                Image(systemName: "eyeglasses").foregroundStyle(theme.private).accessibilityHidden(true)
                Text("Private tab")
            case .profile(let id):
                if let profile = profiles.first(where: { $0.id == id }) {
                    ProfileIconView(icon: profile.displayIcon)
                        .foregroundStyle(profile.color == .mulberry ? theme.private : profile.color.tint(in: theme))
                        .accessibilityHidden(true)
                    Text(profile.name).lineLimit(1)
                } else { Text("Missing profile").foregroundStyle(theme.danger) }
            }
        }
        .font(OrivType.body)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Where these links open")
    }
}

struct LinkRuleEditor: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State var draft: LinkRuleDraft
    let isNew: Bool
    let profiles: [BrowserProfile]
    let save: (LinkRule) -> Void

    var body: some View {
        OrivSheet(title: isNew ? "New link rule" : "Edit link rule",
                  subtitle: "Choose an app, a site, or both.", size: .small) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: OrivSpacing.medium, verticalSpacing: OrivSpacing.medium) {
                GridRow {
                    label("Links from")
                    sourceMenu
                }
                GridRow {
                    label("To the site")
                    VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                        TextField("Site", text: $draft.site, prompt: Text("Any site"))
                            .labelsHidden().textFieldStyle(.roundedBorder)
                            .accessibilityLabel("To the site")
                            .accessibilityIdentifier("linkRuleSite")
                        Text(draft.problem ?? "For example github.com, or github.com/acme for one part of it. Subdomains are included.")
                            .font(OrivType.caption).foregroundStyle(draft.problem == nil ? theme.textSecondary : theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                GridRow {
                    label("Open in")
                    Picker("Open in", selection: $draft.destination) {
                        ForEach(profiles) { Text($0.name).tag(LinkDestination.profile($0.id)) }
                        Divider()
                        Text("Private tab").tag(LinkDestination.privately)
                    }.labelsHidden().fixedSize()
                }
            }
        } actions: {
            OrivSheetCancel { dismiss() }
            Button(isNew ? "Add Rule" : "Save") {
                if let rule = draft.rule { save(rule); dismiss() }
            }
            .orivButton(.primary).keyboardShortcut(.defaultAction)
            .disabled(draft.rule == nil || !hasDestination)
        }
    }

    /// Each control says its own name to VoiceOver.
    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(theme.textSecondary).gridColumnAlignment(.trailing).accessibilityHidden(true)
    }

    private var hasDestination: Bool {
        if case .profile(let id) = draft.destination { return profiles.contains { $0.id == id } }
        return true
    }

    /// Open apps are the likely ones; any other can be chosen from its file.
    private var sourceMenu: some View {
        Menu(draft.source?.name ?? "Any app") {
            Button("Any app") { draft.source = nil }
            Divider()
            ForEach(Self.openApps(), id: \.self) { app in Button(app.name) { draft.source = app } }
            Divider()
            Button("Choose Another App…", action: chooseApp)
        }
        .fixedSize()
        .accessibilityLabel("Links from \(draft.source?.name ?? "any app")")
        .accessibilityIdentifier("linkRuleSource")
    }
    private static func openApps() -> [LinkSource] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { app in app.bundleIdentifier.flatMap { id in app.localizedName.map { LinkSource(id: id, name: $0) } } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Choose"
        panel.message = "Choose the app whose links this rule is for."
        Task { @MainActor in
            guard await panel.begin() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
            draft.source = LinkSource(id: id, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
        }
    }
}
