import AppKit
import BrowserEngine
import OrivVault
import SwiftUI

/// Settings → AI Agents: what agents may ask for, how to connect one, what's allowed now and what
/// agents did.
struct AgentSettings: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.chromeContrastOverride) private var captureContrast
    @Bindable var server: AgentServer
    @State private var copied: AgentServer.Setup?
    /// Moves when the soonest permission runs out, so ended ones leave the list.
    @State private var clock = Date.now

    private var passwords: OrivPasswords { server.passwords }

    var body: some View {
        @Bindable var pages = server.pages
        let signIns = passwords.agentGrants.filter { $0.expiresAt > clock }
        let next = (signIns.map(\.expiresAt) + pages.grants.map(\.expiresAt)).min()
        Group {
            SettingsGroup("AI agents", scope: "This Mac", detail: "Agents are apps such as Claude Code and Codex. Only apps on this Mac can connect, and only for what you turn on here.") {
                SettingRow(detail: "Oriv asks you about each website, then the agent reads it in its own marked tab. It can also ask to read the tab you’re on. It can’t click, type, or see private tabs or password fields. Page text and pictures go to the agent and the AI service it uses.") {
                    toggle("Let AI agents read pages you approve", isOn: $pages.isEnabled, id: "orivAgentPagesToggle")
                }
                SettingRow(detail: passwords.isReady
                    ? "Agents ask Oriv to sign in on the tab in front. They never see your passwords or codes: Oriv fills them only on websites you allow with Touch ID or your Mac password, for up to 8 hours."
                    : "Turn on Oriv Passwords first, in Passwords.") {
                    toggle("Let AI agents sign in for you", isOn: $server.isEnabled, id: "orivPasswordsAgentToggle")
                        .disabled(!passwords.isReady && !server.isEnabled)
                }
                if let failure = server.failure, server.isEnabled || pages.isEnabled {
                    Text(failure).font(OrivType.caption).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
            }
            if server.isEnabled || pages.isEnabled {
                SettingsGroup("Connect an agent", detail: "Paste a command into Terminal once, then start the agent again. macOS may ask whether that app can use data from other apps.") {
                    ForEach(AgentServer.Setup.allCases, id: \.self, content: setup)
                }
                if !signIns.isEmpty || !pages.grants.isEmpty {
                    SettingsGroup("Allowed now") {
                        ForEach(pages.grants) { grant in
                            permission("\(grant.agent) reads \(grant.site.name)\(grant.tab == nil ? "" : " in one tab")", until: grant.expiresAt) { pages.end(grant) }
                        }
                        ForEach(signIns) { grant in
                            permission("\(grant.agent) signs in on \(Self.host(grant.site))", until: grant.expiresAt) { passwords.revokeAgentGrant(grant.id) }
                        }
                        if signIns.count + pages.grants.count > 1 {
                            Button("Stop All Agents") { server.stopAllAgents() }.orivButton(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                }
                let recent = AgentActivity.entries(server, limit: 8)
                if !recent.isEmpty {
                    SettingsGroup("Recent activity") {
                        HStack(alignment: .top, spacing: OrivSpacing.small) {
                            AgentActivityList(entries: recent).frame(maxWidth: .infinity, alignment: .leading)
                            Button("Clear") { pages.clearLog(); passwords.clearAgentLog() }
                                .orivButton(.secondary).accessibilityLabel("Clear recent activity")
                        }
                    }
                }
            }
        }
        .task(id: next) {
            clock = .now
            guard let next else { return }
            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow + 1)))
            clock = .now
        }
    }

    private func toggle(_ title: String, isOn: Binding<Bool>, id: String) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: OrivSpacing.small) {
                Text(title)
                Badge(text: "Beta")
            }
        }
        .accessibilityIdentifier(id)
    }

    private func setup(_ kind: AgentServer.Setup) -> some View {
        DisclosureGroup {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(server.setup(kind))
                    .font(OrivType.caption.monospaced())
                    .foregroundStyle(theme.text)
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(OrivSpacing.medium)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: OrivRadius.control))
            .overlay {
                RoundedRectangle(cornerRadius: OrivRadius.control)
                    .strokeBorder(theme.separator, lineWidth: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline)
            }
            .padding(.top, OrivSpacing.xs)
        } label: {
            LabeledContent(kind.title) {
                Button(copied == kind ? "Copied" : "Copy", systemImage: copied == kind ? "checkmark" : "doc.on.doc") { copy(kind) }
                    .orivButton(.secondary)
                    .accessibilityLabel(copied == kind ? "Copied" : "Copy: \(kind.title)")
                    .accessibilityIdentifier("orivAgentCopy-\(kind)")
            }
        }
        .font(OrivType.body)
    }

    private var increasedContrast: Bool { (captureContrast ?? systemContrast) == .increased }

    private func permission(_ title: String, until end: Date, stop: @escaping () -> Void) -> some View {
        HStack(spacing: OrivSpacing.small) {
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(title).font(OrivType.body).rowTitleLines().truncationMode(.middle)
                Text("Until \(end.formatted(date: .omitted, time: .shortened))")
                    .font(OrivType.caption.monospacedDigit()).foregroundStyle(theme.textSecondary)
            }
            Spacer(minLength: OrivSpacing.small)
            Button("Stop", action: stop).orivButton(.secondary).accessibilityLabel("Stop: \(title)")
        }
    }

    private func copy(_ kind: AgentServer.Setup) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(server.setup(kind), forType: .string)
        copied = kind
        Task { try? await Task.sleep(for: .seconds(2)); if copied == kind { copied = nil } }
    }

    static func host(_ site: String) -> String {
        URL(string: site)?.host(percentEncoded: false) ?? site
    }
}
