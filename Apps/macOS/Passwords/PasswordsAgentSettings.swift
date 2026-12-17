import AppKit
import OrivVault
import SwiftUI

/// Settings → Passwords → AI agents: the switch, how to connect an agent, what's allowed now and
/// what agents did.
struct PasswordsAgentSettings: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.chromeContrastOverride) private var captureContrast
    @Bindable var server: PasswordsAgentServer
    @State private var copied = false
    /// Moves when the soonest grant runs out, so expired grants leave the list.
    @State private var clock = Date.now

    private var passwords: OrivPasswords { server.passwords }

    var body: some View {
        SettingsGroup("AI agents", scope: "This Mac") {
            SettingRow(detail: "Agents that support MCP, such as Claude, can ask Oriv to sign in on the front tab. They never see your passwords or codes: Oriv fills them only on websites you allow with Touch ID or your Mac password, for up to 8 hours.") {
                VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                    Toggle(isOn: $server.isEnabled) {
                        HStack(spacing: OrivSpacing.small) {
                            Text("Let AI agents sign in for you")
                            Badge(text: "Beta")
                        }
                    }
                    .accessibilityIdentifier("orivPasswordsAgentToggle")
                    if let failure = server.failure, server.isEnabled {
                        Text(failure).font(OrivType.caption).foregroundStyle(theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if server.isEnabled {
                connect
                let grants = passwords.agentGrants.filter { $0.expiresAt > clock }
                if !grants.isEmpty { grantsSection(grants) }
                if !passwords.agentLog.isEmpty { activity }
            }
        }
        .task(id: passwords.agentGrants.first?.expiresAt) {
            clock = .now
            guard let next = passwords.agentGrants.first?.expiresAt else { return }
            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow + 1)))
            clock = .now
        }
    }

    private var connect: some View {
        SettingRow(detail: "Copy and paste into your agent’s MCP settings. Only apps running as you on this Mac can connect.") {
            VStack(alignment: .leading, spacing: OrivSpacing.small) {
                LabeledContent("Connect an agent") {
                    Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") { copy() }
                        .orivButton(.secondary)
                        .accessibilityLabel(copied ? "Copied MCP settings" : "Copy MCP settings")
                        .accessibilityIdentifier("orivPasswordsAgentCopy")
                }
                DisclosureGroup("Show MCP configuration") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(server.configuration)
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
                }
                .font(OrivType.body)
            }
        }
    }

    private var increasedContrast: Bool { (captureContrast ?? systemContrast) == .increased }

    private func grantsSection(_ grants: [VaultAgentGrant]) -> some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            HStack(spacing: OrivSpacing.small) {
                Text("Allowed now").font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
                Spacer(minLength: OrivSpacing.small)
                if grants.count > 1 {
                    Button("Revoke All") { passwords.revokeAllAgentGrants() }.orivButton(.secondary)
                }
            }
            ForEach(grants) { grant in
                HStack(spacing: OrivSpacing.small) {
                    VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                        Text("\(grant.agent) on \(Self.host(grant.site))").font(OrivType.body)
                            .rowTitleLines().truncationMode(.middle)
                        Text("Until \(grant.expiresAt.formatted(date: .omitted, time: .shortened))")
                            .font(OrivType.caption.monospacedDigit()).foregroundStyle(theme.textSecondary)
                    }
                    Spacer(minLength: OrivSpacing.small)
                    Button("Revoke") { passwords.revokeAgentGrant(grant.id) }
                        .orivButton(.secondary)
                        .accessibilityLabel("Revoke \(grant.agent) on \(Self.host(grant.site))")
                }
            }
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            HStack(spacing: OrivSpacing.small) {
                Text("Recent activity").font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
                Spacer(minLength: OrivSpacing.small)
                Button("Clear") { passwords.clearAgentLog() }
                    .orivButton(.secondary)
                    .accessibilityLabel("Clear recent activity")
            }
            VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                ForEach(Array(passwords.agentLog.suffix(5).reversed())) { event in
                    HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.xs) {
                        if event.action == .refused {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(OrivType.caption).foregroundStyle(theme.warning)
                                .accessibilityHidden(true)
                        }
                        Text(Self.describe(event))
                            .font(OrivType.caption.monospacedDigit())
                            .foregroundStyle(event.action == .refused ? theme.warning : theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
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

    static func describe(_ event: VaultAgentEvent, now: Date = .now) -> String {
        let time = Calendar.current.isDate(event.date, inSameDayAs: now)
            ? event.date.formatted(date: .omitted, time: .shortened)
            : event.date.formatted(date: .abbreviated, time: .shortened)
        let host = host(event.site)
        // A login titled after its site needn't be named twice.
        let login = event.item.flatMap { $0.isEmpty || $0.caseInsensitiveCompare(host) == .orderedSame ? nil : "“\($0)”" }
        let what = switch event.action {
        case .granted: "allowed on \(host)"
        case .filled: "filled \(login ?? "a login") on \(host)"
        case .filledCode: "filled a verification code for \(login ?? "a login") on \(host)"
        case .refused: "refused on \(host)"
        case .revoked: "revoked on \(host)"
        }
        return "\(time) · \(event.agent) \(what)"
    }
}
