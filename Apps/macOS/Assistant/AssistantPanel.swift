import BrowserEngine
import SwiftUI

struct AssistantPanel: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.openSettings) private var openSettings
    @Environment(\.sidebarContrast) private var contrast
    let controller: BrowserController
    @Bindable var conversation: AssistantConversation
    @FocusState private var focused: Bool
    @State private var picking = false
    @State private var following = true
    @State private var copied: UUID?

    private var preferences: AssistantPreferences { controller.assistantPreferences }

    var body: some View {
        VStack(spacing: .zero) {
            HStack(spacing: OrivSpacing.xs) {
                Text("Ask about this page").font(OrivType.title).accessibilityAddTraits(.isHeader)
                Spacer()
                ToolbarButton(label: "New Conversation", symbol: "square.and.pencil") {
                    conversation.clear()
                    focused = true
                }
                .disabled(conversation.turns.isEmpty && conversation.draft.isEmpty)
                ToolbarButton(label: "Close Assistant", symbol: "xmark", action: controller.closeAssistant)
            }
            .padding(.leading, OrivSpacing.large)
            .padding(.trailing, OrivSpacing.small)
            .frame(height: MacBrowserLayout.headerHeight)
            Divider()
            if let model = conversation.model {
                transcript
                composer(model)
            } else {
                Spacer()
                BrowserEmptyState(preferences.deviceDetail + " Sign in with ChatGPT or add a key in Settings.") {
                    settingsButton.orivButton(.secondary)
                }
                Spacer()
            }
        }
        .font(OrivType.body)
        .foregroundStyle(theme.text)
        .onAppear { if preferences.enabled { preferences.services.plan?.restore() } }
        .onDisappear { if !preferences.enabled { controller.closeAssistant() } }
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
        }
        .onChange(of: conversation.state) { _, state in
            switch state {
            case .done: AccessibilityNotification.Announcement("Answer ready").post()
            case .failed(let reason): AccessibilityNotification.Announcement(reason).post()
            case .stopped: AccessibilityNotification.Announcement("Stopped").post()
            default: break
            }
        }
    }

    private var settingsButton: some View {
        Button("Assistant Settings…") {
            SettingsNavigation.main.show(.assistant)
            openSettings()
        }
    }

    @ViewBuilder private var transcript: some View {
        if conversation.turns.isEmpty {
            Spacer()
            if !conversation.attached.isEmpty && conversation.draft.isEmpty && conversation.modelAvailable {
                VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                    ForEach(["What are the main points?", "Explain this simply"], id: \.self) { prompt in
                        Button {
                            conversation.draft = prompt
                            conversation.send()
                        } label: {
                            HStack {
                                Text(prompt)
                                Spacer()
                                Image(systemName: "arrow.up.left").foregroundStyle(theme.textSecondary)
                            }
                            .padding(.horizontal, OrivSpacing.small)
                            .frame(minHeight: OrivLayout.controlHeight)
                            .contentShape(Rectangle())
                        }
                        .orivButton(.quiet)
                    }
                }
                .padding(.horizontal, OrivSpacing.medium)
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: OrivSpacing.large) {
                        ForEach(conversation.turns) { turn in
                            if turn !== conversation.turns.first { Divider() }
                            turnView(turn)
                        }
                        Rectangle().fill(.clear).frame(height: OrivSpacing.xxs).id("end")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.top, .horizontal], OrivSpacing.large)
                }
                .onScrollPhaseChange { _, phase, context in
                    let geometry = context.geometry
                    following = phase == .idle && geometry.visibleRect.maxY >= geometry.contentSize.height - OrivSpacing.large
                }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                    if following { proxy.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: conversation.turns.last?.id) { _, _ in following = true; proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    private func turnView(_ turn: AssistantConversation.Turn) -> some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.small) {
                Text(verbatim: turn.question).font(OrivType.headline).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: .zero)
                if turn === conversation.turns.last && !turn.state.busy {
                    ToolbarButton(label: "Edit last question", symbol: "pencil") { conversation.edit(); focused = true }
                }
            }
            if !turn.pages.isEmpty {
                ForEach(turn.pages) { page in
                    Label(page.title + (page.isPartial ? " · Part of page" : ""), systemImage: "doc.plaintext")
                        .font(OrivType.caption).lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, OrivSpacing.small).padding(.vertical, OrivSpacing.xs)
                        .background(theme.fill, in: Capsule()).help(page.url?.absoluteString ?? "")
                }
                if turn.changed { note("The page changed. This question used the updated text.") }
            }
            Text(turn.model.name).font(OrivType.sectionLabel).foregroundStyle(theme.textSecondary)
                .padding(.top, OrivSpacing.small)
            if !turn.answer.text.isEmpty {
                AssistantAnswer(answer: turn.answer) { url in
                    guard controller.assistantVisible else { return }
                    controller.session.addTab(url: url)
                }
                if let text = turn.readingNote { note(text) }
            }
            switch turn.state {
            case .waiting: note("Waiting…")
            case .thinking: note("Thinking…")
            case .stopped: note("Stopped")
            case .failed(let reason):
                Text(reason).fixedSize(horizontal: false, vertical: true)
                if turn === conversation.turns.last {
                    Button("Try Again", action: conversation.retry).orivButton(.secondary)
                        .disabled(!conversation.modelAvailable)
                }
            default: EmptyView()
            }
            if !turn.answer.text.isEmpty && !turn.state.busy {
                Button(copied == turn.id ? "Copied" : "Copy", systemImage: copied == turn.id ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(turn.answer.text, forType: .string)
                    copied = turn.id
                }
                .orivButton(.quiet).accessibilityLabel("Copy answer")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(OrivType.detail).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    private func composer(_ model: AssistantModel) -> some View {
        let shape = RoundedRectangle(cornerRadius: OrivRadius.panel)
        return VStack(alignment: .leading, spacing: OrivSpacing.small) {
            VStack(alignment: .leading, spacing: OrivSpacing.small) {
                attachments.disabled(conversation.state.busy)
                HStack(alignment: .bottom, spacing: OrivSpacing.small) {
                    TextField(conversation.editing ? "Edit your question" : "Ask a question", text: $conversation.draft, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...5).focused($focused)
                        .padding(.vertical, OrivSpacing.small)
                        .onSubmit { conversation.send() }
                        .onAppear { focused = true }
                    if conversation.state.busy {
                        ToolbarButton(label: "Stop", symbol: "stop.fill", help: "Stop (Esc)", active: true, action: conversation.stop)
                    } else {
                        ToolbarButton(label: conversation.editing ? "Resend" : "Send", symbol: "arrow.up",
                                      active: !conversation.draft.isEmpty, action: conversation.send)
                            .disabled(!conversation.modelAvailable || conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(.leading, OrivSpacing.xs)
            }
            .padding(OrivSpacing.small)
            .background(theme.surfaceRaised, in: shape)
            .overlay { shape.strokeBorder(focused ? theme.accent : theme.separatorStrong,
                                          lineWidth: contrast == .increased ? OrivOutline.enhanced : OrivOutline.hairline) }
            HStack(spacing: OrivSpacing.xs) {
                Menu {
                    ForEach(preferences.usable) { option in
                        Button { conversation.selected = option } label: {
                            if option == model { Label(option.name, systemImage: "checkmark") }
                            else { Text(option.name) }
                        }
                    }
                    Divider()
                    settingsButton
                } label: {
                    HStack(spacing: OrivSpacing.xs) {
                        Text(model.name).font(OrivType.sectionLabel)
                        Image(systemName: "chevron.down")
                    }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(conversation.state.busy)
                if !model.usesPlan {
                    Text("· " + model.service.destination).foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(OrivType.caption)
            .padding(.horizontal, OrivSpacing.xs)
            .frame(minHeight: OrivTarget.macMinimum.height)
            if model.usesPlan, let plan = preferences.services.plan {
                note("OpenAI receives your conversation and attached page text.")
                if plan.models.contains(model), let account = plan.current {
                    note("Using ChatGPT plan · " + account.label)
                    ChatGPTUsage(plan: plan)
                } else {
                    note(plan.pending ? "Checking ChatGPT…" : "Check ChatGPT in Assistant settings or choose another model.")
                    settingsButton.orivButton(.secondary)
                }
            } else if !conversation.modelAvailable {
                note(model.service == .onDevice ? preferences.deviceDetail : "Add your \(model.service.title) key or choose another model.")
            }
        }
        .padding(OrivSpacing.medium)
    }

    private var attachments: some View {
        let tabs = conversation.available
        return HStack(alignment: .top, spacing: OrivSpacing.xs) {
            ToolbarButton(label: "Add open tab", symbol: "plus") { picking.toggle() }
                .disabled(conversation.attached.count >= AssistantConversation.limit)
                .popover(isPresented: $picking) { AssistantTabPicker(conversation: conversation) }
            VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                ForEach(conversation.attached, id: \.self) { id in
                    let tab = tabs.first { $0.id == id }
                    let title = tab?.displayTitle ?? "Closed tab"
                    HStack(spacing: OrivSpacing.xs) {
                        Image(systemName: "doc.plaintext")
                        Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                        if let tab, conversation.changed(tab) { Text("Updated").font(OrivType.sectionLabel) }
                        Button { conversation.remove(id) } label: {
                            Image(systemName: "xmark").frame(width: OrivTarget.macMinimum.width, height: OrivTarget.macMinimum.height)
                        }
                        .orivButton(.quiet).accessibilityLabel("Remove \(title)")
                    }
                    .font(OrivType.detail).padding(.leading, OrivSpacing.small)
                    .background(theme.fill, in: Capsule()).help(tab?.url?.absoluteString ?? title)
                }
            }
            .padding(.vertical, OrivSpacing.xxs)
            Spacer(minLength: .zero)
        }
    }
}

private struct AssistantTabPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.browserTheme) private var theme
    let conversation: AssistantConversation
    @State private var query = ""

    var body: some View {
        let matches = conversation.available.filter {
            !conversation.attached.contains($0.id) && (query.isEmpty || $0.displayTitle.localizedCaseInsensitiveContains(query)
                                                       || $0.url?.absoluteString.localizedCaseInsensitiveContains(query) == true)
        }
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            OrivSearchField(text: $query) { TextField("Search open tabs", text: $query) }
            if matches.isEmpty { Text("No matching tabs").foregroundStyle(theme.textSecondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: OrivSpacing.xs) {
                    ForEach(matches) { tab in
                        Button {
                            conversation.attach(tab)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                                Text(verbatim: tab.displayTitle).font(OrivType.body)
                                Text(tab.url?.host ?? "Start page").font(OrivType.caption).foregroundStyle(theme.textSecondary)
                            }
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(OrivSpacing.xs).contentShape(Rectangle())
                        }
                        .orivButton(.quiet)
                    }
                }
            }
        }
        .padding(OrivLayout.popoverPadding).frame(width: 320, height: 300)
    }
}
