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
            SettingsGroup("AI agents", scope: "All profiles on this Mac") {
                SettingRow(detail: "For agents on this Mac, such as Claude Code or Codex. Oriv asks you before one reads a website or your current tab. It can’t click, type, or see private tabs or passwords. Page text and pictures go to the agent’s AI service.") {
                    toggle("Let AI agents read pages you approve", isOn: $pages.isEnabled, id: "orivAgentPagesToggle")
                }
                SettingRow(detail: passwords.isReady
                    ? "Oriv fills your login on websites you allow with Touch ID or your Mac password, for up to 8 hours. Agents never see your passwords or codes."
                    : "Turn on Oriv Passwords first, in Passwords.") {
                    toggle("Let AI agents sign in for you", isOn: $server.isEnabled, id: "orivPasswordsAgentToggle",
                           isAvailable: passwords.isReady || server.isEnabled)
                }
                setup(.command)
                if let failure = server.failure, server.isEnabled || pages.isEnabled {
                    Text(failure).font(OrivType.caption).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
            }
            if server.isEnabled || pages.isEnabled {
                SettingsGroup("Connect an agent", detail: "macOS may ask whether the agent’s app can use data from other apps. Allow it to connect.") {
                    ForEach(AgentServer.Setup.allCases.filter { $0 != .command }, id: \.self, content: setup)
                }
                if !signIns.isEmpty || !pages.grants.isEmpty {
                    SettingsGroup("Allowed now") {
                        ForEach(pages.grants) { grant in
                            permission("\(grant.agent) can read \(grant.site.name)\(grant.tab == nil ? "" : " in one tab")", until: grant.expiresAt) { pages.end(grant) }
                        }
                        ForEach(signIns) { grant in
                            permission("\(grant.agent) can sign in on \(Self.host(grant.site))", until: grant.expiresAt) { server.stopSigningIn(grant) }
                        }
                        if signIns.count + pages.grants.count > 1 {
                            Button("Stop All Agents") { server.stopAllAgents() }.orivButton(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                }
                let recent = AgentActivity.entries(server, limit: 8)
                if !recent.isEmpty {
                    SettingsGroup("Recent activity") {
                        AgentActivityList(entries: recent).frame(maxWidth: .infinity, alignment: .leading)
                        Button("Clear") { pages.clearLog(); passwords.clearAgentLog() }
                            .orivButton(.secondary).accessibilityLabel("Clear recent activity")
                            .frame(maxWidth: .infinity, alignment: .trailing)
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

    private func toggle(_ title: String, isOn: Binding<Bool>, id: String, isAvailable: Bool = true) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: OrivSpacing.small) {
                Text(title).foregroundStyle(isAvailable ? theme.text : theme.textTertiary)
                Badge(text: "Beta").opacity(isAvailable ? 1 : 0.5)
            }
        }
        .disabled(!isAvailable)
        .accessibilityIdentifier(id)
    }

    private func setup(_ kind: AgentServer.Setup) -> some View {
        // The command is there to check before pasting it; Copy is all most people need.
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
            HStack(spacing: OrivSpacing.small) {
                VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                    Text(kind.title)
                    Text(kind.steps).font(OrivType.caption).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: OrivSpacing.small)
                Button(copied == kind ? "Copied" : "Copy", systemImage: copied == kind ? "checkmark" : "doc.on.doc") { copy(kind) }
                    .orivButton(.secondary)
                    .accessibilityLabel(copied == kind ? "Copied" : "Copy for \(kind.title)")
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
