import BrowserEngine
import SwiftUI

struct ChatGPTSettings: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var plan: ChatGPTPlan
    @State private var selected: UUID?

    var body: some View {
        SettingsGroup("ChatGPT plan") {
            Text("Use your ChatGPT plan or credits. OpenAI receives the conversation and attached page text when you send.")
            if !plan.accounts.isEmpty {
                Picker("Account", selection: $selected) {
                    ForEach(plan.accounts) { account in
                        Text(account.label + (account.id == plan.active ? " (current)" : "")).tag(Optional(account.id))
                    }
                    Text("Add another account or workspace").tag(UUID?.none)
                }
                .disabled(plan.pending)
            }
            if plan.signingIn {
                HStack {
                    Text("Finish signing in at auth.openai.com.")
                    Button("Cancel", action: plan.cancel).orivButton(.secondary)
                }
            } else if plan.pending {
                Text("Checking ChatGPT…")
            } else {
                if let account = plan.accounts.first(where: { $0.id == selected }), account.connected {
                    if !account.enabled { Text("Plan use is off. Continue with ChatGPT to allow it.") }
                    Button("Disconnect") { plan.disconnect(account.id) }.orivButton(.secondary)
                }
                if selected == nil || selected != plan.active || plan.current?.enabled != true || plan.problem == .planExpired {
                    Button { plan.signIn(account: selected) } label: {
                        HStack(spacing: OrivSpacing.small) {
                            Image("ChatGPTLogo").accessibilityHidden(true)
                            Text("Continue with ChatGPT").font(OrivType.headline)
                        }
                        .padding(.horizontal, OrivSpacing.large)
                        .padding(.vertical, OrivSpacing.small)
                        .foregroundStyle(Theme.chatGPTForeground)
                        .background(Theme.chatGPTBackground, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Continue with ChatGPT")
                }
                if plan.current?.enabled == true {
                    if plan.models.isEmpty { Button("Reload models", action: plan.reload).orivButton(.secondary) }
                    else { Text("Choose a ChatGPT model above or under your question.") }
                    ChatGPTUsage(plan: plan)
                }
            }
            if let problem = plan.problem {
                Text(AssistantConversation.reason(problem, service: .openAI)).foregroundStyle(theme.danger)
            }
            if plan.unconfirmed {
                Text("Signed out on this Mac. Oriv couldn’t confirm revocation. Disconnect Oriv in ChatGPT settings.")
            }
        }
        .onAppear { plan.restore(); selected = plan.active }
        .onChange(of: plan.active) { _, active in selected = active }
        .onDisappear { plan.cancel() }
        .alert("You’re using your ChatGPT plan", isPresented: $plan.welcome) {
            Button("Got it") {}
        } message: {
            Text("Questions sent with a ChatGPT model use your plan or credits. Manage usage in ChatGPT settings.")
        }
    }
}

struct ChatGPTUsage: View {
    let plan: ChatGPTPlan

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.xs) {
            if plan.paused { Text("ChatGPT requests paused. Check your plan or Oriv’s limit.") }
            Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
            if plan.paused { Button("Resume requests", action: plan.resume).orivButton(.secondary) }
        }
        .font(OrivType.detail)
    }
}
