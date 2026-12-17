import AppKit
import OrivVault
import SwiftUI

/// Settings → Passwords → AI agents: the switch, how to connect an agent, what's allowed now and
/// what agents did.
struct PasswordsAgentSettings: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var server: PasswordsAgentServer
    @State private var copied = false

    private var passwords: OrivPasswords { server.passwords }

    var body: some View {
        SettingsGroup("AI agents", scope: "This Mac",
                      detail: "Agents never see your passwords or codes. Oriv fills them for the agent, only on websites you allow with Touch ID, for up to 8 hours.") {
            SettingRow(detail: "Agents that support MCP, such as Claude, can ask Oriv to sign in on the website in the front tab.") {
                Toggle(isOn: $server.isEnabled) {
                    HStack(spacing: OrivSpacing.small) {
                        Text("Let AI agents sign in for you")
                        Badge(text: "Beta")
                    }
                }
                .accessibilityIdentifier("orivPasswordsAgentToggle")
            }
            if let failure = server.failure, server.isEnabled {
                Text(failure).font(OrivType.caption).foregroundStyle(theme.warning)
            }
            if server.isEnabled {
                connect
                TimelineView(.periodic(from: .now, by: 30)) { _ in grants }
                activity
            }
        }
    }

    private var connect: some View {
        SettingRow(detail: "Add this to your agent’s MCP settings. Only apps running as you on this Mac can connect.") {
            VStack(alignment: .leading, spacing: OrivSpacing.small) {
                HStack(spacing: OrivSpacing.small) {
                    Text("Connect an agent").font(OrivType.body)
                    Spacer(minLength: OrivSpacing.small)
                    Button(copied ? "Copied" : "Copy") { copy() }
                        .orivButton(.secondary)
                        .accessibilityLabel("Copy the MCP settings")
                        .accessibilityIdentifier("orivPasswordsAgentCopy")
                }
                Text(server.configuration)
                    .font(OrivType.caption.monospaced())
                    .foregroundStyle(theme.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(OrivSpacing.small)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: OrivRadius.control))
            }
        }
    }

    @ViewBuilder private var grants: some View {
        let grants = passwords.agentGrants
        if !grants.isEmpty {
            ForEach(grants) { grant in
                HStack(spacing: OrivSpacing.small) {
                    VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                        Text("\(grant.agent) on \(Self.host(grant.site))").font(OrivType.body).lineLimit(1)
                        Text("Allowed until \(grant.expiresAt.formatted(date: .omitted, time: .shortened))")
                            .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    }
                    Spacer(minLength: OrivSpacing.small)
                    Button("Revoke") { passwords.revokeAgentGrant(grant.id) }
                        .orivButton(.secondary)
                        .accessibilityLabel("Stop \(grant.agent) signing in on \(Self.host(grant.site))")
                }
            }
        }
    }

    @ViewBuilder private var activity: some View {
        let events = passwords.agentLog.suffix(5).reversed()
        if !events.isEmpty {
            SettingRow(detail: nil) {
                VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                    HStack(spacing: OrivSpacing.small) {
                        Text("Recent activity").font(OrivType.body)
                        Spacer(minLength: OrivSpacing.small)
                        Button("Clear") { passwords.clearAgentLog() }
                            .orivButton(.secondary)
                            .accessibilityLabel("Clear agent activity")
                    }
                    ForEach(Array(events)) { event in
                        Text(Self.describe(event)).font(OrivType.caption)
                            .foregroundStyle(event.action == .refused ? theme.warning : theme.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func copy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(server.configuration, forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }

    static func host(_ site: String) -> String {
        URL(string: site)?.host(percentEncoded: false) ?? site
    }

    static func describe(_ event: VaultAgentEvent) -> String {
        let time = event.date.formatted(date: .omitted, time: .shortened)
        let host = host(event.site)
        // A login titled after its site needn't be named twice.
        let login = event.item.flatMap { $0.isEmpty || $0.caseInsensitiveCompare(host) == .orderedSame ? nil : "“\($0)”" }
        let what = switch event.action {
        case .granted: "allowed on \(host)"
        case .filled: "filled \(login ?? "a login") on \(host)"
        case .filledCode: "filled a code for \(login ?? "a login") on \(host)"
        case .refused: "refused on \(host)"
        case .revoked: "stopped on \(host)"
        }
        return "\(time) · \(event.agent) \(what)"
    }
}
