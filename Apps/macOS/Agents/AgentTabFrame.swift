import AppKit
import BrowserEngine
import OrivVault
import SwiftUI

/// The coloured edge of a page an AI agent can read. Drawn over the whole page card, toolbar included.
struct AgentTabEdge: View {
    @Environment(\.browserTheme) private var theme
    let tab: BrowserTab
    let server: AgentServer
    let radius: CGFloat
    var increasedContrast = false

    var body: some View {
        if server.pages.status(of: tab) != nil {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(theme.accent, lineWidth: increasedContrast ? 2 * OrivOutline.focus : OrivOutline.focus)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Shown over a page an AI agent can read: who it is and until when, what it did, and Stop.
struct AgentTabFrame: View {
    @Environment(\.browserTheme) private var theme
    let tab: BrowserTab
    let server: AgentServer
    let mode: OrivMacV3.AppearanceMode
    @State private var showsActivity = false

    var body: some View {
        if let status = server.pages.status(of: tab) {
            bar(status).padding(OrivSpacing.medium).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    static func title(_ status: AgentPages.Status) -> String {
        guard let site = status.site else { return "\(status.agent) can’t read this website" }
        return status.isReading ? "\(status.agent) is reading \(site)" : "\(status.agent) can read \(site)"
    }

    /// The same words with the agent and the site standing out.
    private func title(_ status: AgentPages.Status) -> Text {
        let agent = Text(status.agent).font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
        guard let site = status.site else { return Text("\(agent) can’t read this website") }
        return Text("\(agent) \(status.isReading ? "is reading" : "can read") \(Text(site).font(OrivType.bodyEmphasized).foregroundStyle(theme.text))")
    }

    private func bar(_ status: AgentPages.Status) -> some View {
        HStack(spacing: OrivSpacing.small) {
            Image(systemName: status.site == nil ? "eye.slash" : "eye.fill").foregroundStyle(theme.accent).accessibilityHidden(true)
            HStack(spacing: OrivSpacing.xs) {
                title(status).font(OrivType.body).foregroundStyle(theme.textSecondary).lineLimit(1).truncationMode(.middle)
                if let end = status.expiresAt {
                    Text("until \(end.formatted(date: .omitted, time: .shortened))")
                        .font(OrivType.caption.monospacedDigit()).foregroundStyle(theme.textSecondary).fixedSize()
                }
            }
            .accessibilityElement(children: .combine)
            ToolbarButton(label: "What \(status.agent) did", symbol: "list.bullet", identifier: "agentActivity") { showsActivity.toggle() }
                .popover(isPresented: $showsActivity, arrowEdge: .top) { activity(status) }
            Button("Stop") { server.stopAgent(status.connection) }
                .orivButton(.destructive)
                .help("Stop \(status.agent) reading in Oriv. ⌥⌘. stops every agent")
                .accessibilityLabel("Stop \(status.agent)")
                .accessibilityIdentifier("agentStop")
        }
        .padding(.leading, OrivSpacing.medium)
        .padding(.trailing, OrivSpacing.small)
        .padding(.vertical, OrivSpacing.xs)
        // Solid, so it reads over any page.
        .orivV3Glass(OrivMacV3.Popover.glassFill(mode), in: Capsule(), forceSolid: true)
        .orivV3Shadow(OrivMacV3.Address.restShadow(mode))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AI agent")
        .browserGeometryMarker("agentTabBar")
    }

    private func activity(_ status: AgentPages.Status) -> some View {
        AgentActivityList(entries: AgentActivity.entries(server, connection: status.connection, limit: 12))
            .padding(OrivLayout.popoverPadding)
            // oriv:raw-metric Wide enough for one action a line.
            .frame(width: 340, alignment: .leading)
    }
}

/// What agents did, in words, newest first: pages read and logins filled.
@MainActor enum AgentActivity {
    struct Entry: Identifiable, Equatable {
        let id: UUID
        let date: Date
        let text: String
        var isWarning = false
    }

    static func entries(_ server: AgentServer, connection: Int? = nil, limit: Int) -> [Entry] {
        let pages = server.pages.log.filter { connection == nil || $0.connection == connection }.map(entry)
        let logins = connection == nil ? server.passwords.agentLog.map(entry) : []
        return Array((pages + logins).sorted { $0.date > $1.date }.prefix(limit))
    }

    private static func entry(_ event: AgentPages.Event) -> Entry {
        let what = switch event.kind {
        case .allowed: "allowed to read \(event.site)"
        case .declined: "not allowed to read \(event.site)"
        case .opened: "opened a page on \(event.site)"
        case .read: "read a page on \(event.site)"
        case .searched: "searched a page on \(event.site)"
        case .pictured: "took a picture on \(event.site)"
        case .left: "no longer reads your tab, which left \(event.site)"
        case .stopped: "stopped on \(event.site)"
        }
        return Entry(id: event.id, date: event.date, text: "\(time(event.date)) · \(event.agent) \(what)")
    }

    private static func entry(_ event: VaultAgentEvent) -> Entry {
        let host = AgentSettings.host(event.site)
        // A login titled after its site needn't be named twice.
        let login = event.item.flatMap { $0.isEmpty || $0.caseInsensitiveCompare(host) == .orderedSame ? nil : "“\($0)”" }
        let what = switch event.action {
        case .granted: "allowed to sign in on \(host)"
        case .filled: "filled \(login ?? "a login") on \(host)"
        case .filledCode: "filled a verification code for \(login ?? "a login") on \(host)"
        case .refused: "refused on \(host)"
        case .revoked: "no longer signs in on \(host)"
        }
        return Entry(id: event.id, date: event.date, text: "\(time(event.date)) · \(event.agent) \(what)", isWarning: event.action == .refused)
    }

    private static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(date: .abbreviated, time: .shortened)
    }
}

struct AgentActivityList: View {
    @Environment(\.browserTheme) private var theme
    let entries: [AgentActivity.Entry]

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.xs) {
            ForEach(entries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.xs) {
                    if entry.isWarning {
                        Image(systemName: "exclamationmark.triangle.fill").font(OrivType.caption).foregroundStyle(theme.warning).accessibilityHidden(true)
                    }
                    Text(entry.text).font(OrivType.caption.monospacedDigit())
                        .foregroundStyle(entry.isWarning ? theme.warning : theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
