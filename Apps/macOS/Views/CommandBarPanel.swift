import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI

/// The ⌘T command bar: one field that finds open tabs, Oriv's commands, bookmarks, history and
/// sites to search, all on this Mac. Return opens a new tab, ⌘Return opens it behind, Esc creates nothing.
struct CommandBarPanel: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.chromeContrastOverride) private var captureContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.chromeReduceTransparencyOverride) private var captureReduceTransparency
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var controller: BrowserController
    let profiles: BrowserProfiles?
    let mode: OrivMacV3.AppearanceMode
    let width: CGFloat
    let maxHeight: CGFloat
    private var model: CommandBarModel { controller.commandBar }
    @State private var hoveredID: String?
    @State private var listHeight: CGFloat = 0

    private typealias Tokens = OrivMacV3.CommandBar
    private var increasedContrast: Bool { (captureContrast ?? systemContrast) == .increased }
    private var solid: Bool {
        OrivMacV3.usesOpaqueSurface(theme: theme, reduceTransparency: reduceTransparency,
                                    captureReduceTransparency: captureReduceTransparency,
                                    contrast: captureContrast ?? systemContrast)
    }
    private var compact: Bool { width < Tokens.compactWidth }
    private var isPrivate: Bool { controller.commandBarIsPrivate }
    private var divider: some View {
        Rectangle().fill(OrivMacV3.Suggestions.divider(mode, increasedContrast: increasedContrast))
            .frame(height: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline)
            .accessibilityHidden(true)
    }

    private struct UpdateKey: Equatable { let query: String; let scope: String?; let isPrivate: Bool }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.cornerRadius, style: .continuous)
        let commands = OrivCommandRegistry.commands(OrivCommandContext(
            controller: controller, profiles: profiles,
            openPrivateWindow: { [openWindow] in
                if let profiles { openWindow(id: "private-browser", value: profiles.createPrivateWindow()) }
            },
            openSettings: { [openSettings] in openSettings() }))
        let resultsMax = max(Tokens.pageRowHeight, maxHeight - Tokens.inputHeight - Tokens.footerHeight - OrivOutline.enhanced * 2)
        VStack(spacing: .zero) {
            inputRow
            divider
            if let scope = model.scope, model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("Type to search \(scope.name)")
                    .font(OrivMacV3.Typography.detail)
                    .foregroundStyle(OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast))
                    .frame(maxWidth: .infinity, minHeight: Tokens.scopedEmptyHeight)
            } else if model.rows.isEmpty {
                // Results arrive a moment after opening; only typed text can have none.
                if !model.query.isEmpty {
                    BrowserEmptyState(noResultsFor: model.query)
                        .padding(.vertical, OrivMacV3.StartLayout.emptyStatePaddingVertical)
                }
            } else {
                results.frame(height: min(listHeight, resultsMax))
            }
            divider
            footer
        }
        .frame(width: width)
        .clipShape(shape)
        .orivV3Glass(OrivMacV3.Popover.glassFill(mode), in: shape)
        .orivV3Shadow(OrivMacV3.Popover.elevation(mode))
        .environment(\.v3AppearanceMode, mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isPrivate ? "Private command bar" : "Command bar")
        .task(id: UpdateKey(query: model.query, scope: model.scope?.id, isPrivate: isPrivate)) {
            guard controller.commandBarPresented, !Task.isCancelled else { return }
            await model.update(session: controller.session, commands: commands, isPrivate: isPrivate)
        }
    }

    // MARK: Input

    private var inputRow: some View {
        HStack(spacing: Tokens.inputGap) {
            if let scope = model.scope {
                scopePill(scope)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(Tokens.inputIconFont)
                    .foregroundStyle(isPrivate ? OrivMacV3.Semantic.privateAccent(mode, increasedContrast: increasedContrast)
                                     : OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast))
                    .frame(width: Tokens.inputIconSize, height: Tokens.inputIconSize)
                    .accessibilityHidden(true)
            }
            CommandBarField(text: Bindable(model).query, placeholder: placeholder, mode: mode,
                            increasedContrast: increasedContrast, handler: handleKey)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(placeholder)
                .accessibilityHint("Use Up and Down arrows to choose a result, Return to open, Command-Return to open in the background, Escape to close")
            if let site = model.siteMatch {
                Button { _ = model.enterScope() } label: {
                    HStack(spacing: Tokens.scopePillGap) {
                        Text(compact ? site.name : "Search \(site.name)")
                            .font(OrivMacV3.Typography.detail)
                            .lineLimit(1).fixedSize()
                            .foregroundStyle(OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast))
                        keycap("Tab", selected: false)
                    }
                    .frame(minHeight: OrivTarget.macCompact.height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search \(site.name)")
                .accessibilityIdentifier("commandBarSiteHint")
            }
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(OrivIcon.toolbarFont)
                        .foregroundStyle(OrivMacV3.Address.clearIconInk(mode, increasedContrast: increasedContrast))
                        .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The glyph sits flush with the 16-pt edge while the hit target overhangs it.
                .padding(.trailing, Tokens.clearButtonOverhang)
                .accessibilityLabel("Clear")
            } else if isPrivate {
                privatePill
            }
        }
        .padding(.horizontal, OrivSpacing.large)
        .frame(minHeight: Tokens.inputHeight, maxHeight: typeSize.isAccessibilitySize ? nil : Tokens.inputHeight)
    }

    private var placeholder: String {
        if let scope = model.scope { return "Search \(scope.name)" }
        return isPrivate ? "Private search or run a command" : "Search or run a command"
    }

    private func scopePill(_ site: SiteSearch) -> some View {
        let shape = RoundedRectangle(cornerRadius: OrivMacV3.Radius.control, style: .continuous)
        return HStack(spacing: .zero) {
            HStack(spacing: Tokens.scopePillGap) {
                Image(systemName: "magnifyingglass").font(Tokens.scopePillSymbolFont).accessibilityHidden(true)
                Text(site.name).font(OrivMacV3.Typography.sidebarProfile).lineLimit(1).fixedSize()
            }
            Button { model.leaveScope() } label: {
                Image(systemName: "xmark").font(Tokens.scopePillCloseFont)
                    .frame(width: OrivTarget.macCompact.width, height: Tokens.scopePillHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(site.name) search")
        }
        .foregroundStyle(OrivMacV3.Suggestions.alreadyOpenPillInk(mode))
        .padding(.leading, OrivSpacing.small)
        .padding(.trailing, Tokens.scopePillTrailingPadding)
        .frame(height: Tokens.scopePillHeight)
        .background(OrivMacV3.Suggestions.alreadyOpenPillFill(mode, solid: solid), in: shape)
        .overlay {
            shape.strokeBorder(OrivMacV3.Suggestions.alreadyOpenPillBorder(mode, increasedContrast: increasedContrast),
                               lineWidth: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline)
        }
        .accessibilityIdentifier("commandBarScope")
    }

    private var privatePill: some View {
        let style = OrivMacV3.Address.privatePillStyle(mode: mode, solid: solid, increasedContrast: increasedContrast)
        return Label("Private", systemImage: "eyeglasses")
            .font(OrivMacV3.Typography.shortcutHintBold)
            .foregroundStyle(style.ink)
            .padding(.horizontal, OrivSpacing.small)
            .frame(height: OrivTarget.macCompact.height)
            .background(style.fill, in: Capsule())
            .overlay { OrivMacV3.CapsuleBorder(color: style.border, lineWidth: style.borderWidth) }
            .fixedSize()
    }

    /// A shortcut or key hint. On the selected row it's quiet metadata, leaving the ↵ chip as the one key to press.
    private func keycap(_ key: String, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: OrivMacV3.Radius.accessory, style: .continuous)
        return Text(key)
            .font(OrivMacV3.Typography.shortcutHint.monospacedDigit())
            .foregroundStyle(selected ? OrivMacV3.Suggestions.selectedURLInk(mode)
                             : OrivMacV3.Address.tabHintInk(mode, increasedContrast: increasedContrast))
            .padding(.horizontal, Tokens.keycapPaddingHorizontal)
            .padding(.vertical, Tokens.keycapPaddingVertical)
            .background(selected ? OrivMacV3.Suggestions.searchIconFill(mode, selected: true)
                        : OrivMacV3.Address.tabHintFill(mode, solid: solid), in: shape)
            .overlay {
                if !selected || increasedContrast {
                    shape.strokeBorder(OrivMacV3.Address.tabHintBorder(mode, increasedContrast: increasedContrast),
                                       lineWidth: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline)
                }
            }
            .fixedSize()
            .accessibilityHidden(true)
    }

    // MARK: Results

    private var results: some View {
        let rows = model.rows
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: OrivMacV3.SidebarLayout.tabRowGap) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        let startsGroup = index == 0 || rows[index - 1].group != row.group
                        if startsGroup && index > 0 {
                            divider.padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionRowPaddingHorizontal)
                                .padding(.vertical, Tokens.groupDividerPaddingVertical)
                        }
                        if startsGroup && row.group.showsHeader {
                            Text(row.group.rawValue)
                                .font(OrivMacV3.Typography.sectionLabel)
                                .tracking(OrivMacV3.Typography.labelTracking)
                                .foregroundStyle(OrivMacV3.Suggestions.headerInk(mode, increasedContrast: increasedContrast))
                                .padding(.top, index > 0 ? Tokens.groupHeaderPaddingTopAfterDivider : Tokens.groupHeaderPaddingTop)
                                .padding(.bottom, Tokens.groupHeaderPaddingBottom)
                                .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionRowPaddingHorizontal)
                                .accessibilityAddTraits(.isHeader)
                        }
                        Button { controller.runCommandBarRow(row, background: false) } label: {
                            rowView(row, selected: index == model.selected, hovered: hoveredID == row.id)
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside { hoveredID = row.id } else if hoveredID == row.id { hoveredID = nil }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("commandBarRow-\(index)")
                        .accessibilityAddTraits(index == model.selected ? [.isSelected] : [])
                        .id(row.id)
                    }
                }
                .padding(Tokens.listPadding)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: model.selected) { _, index in
                if model.rows.indices.contains(index) { reader.scrollTo(model.rows[index].id) }
            }
        }
    }

    private func rowView(_ row: CommandBarRow, selected: Bool, hovered: Bool) -> some View {
        let height = row.subtitle == nil ? Tokens.commandRowHeight : Tokens.pageRowHeight
        let titleInk = selected ? OrivMacV3.Suggestions.selectedTitleInk(mode) : OrivMacV3.Ink.primary(mode)
        let subtitleInk = selected ? OrivMacV3.Suggestions.selectedURLInk(mode)
            : OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast)
        let query = model.query
        return HStack(spacing: OrivMacV3.ToolbarLayout.suggestionRowGap) {
            icon(row, selected: selected)
            VStack(alignment: .leading, spacing: OrivMacV3.ToolbarLayout.suggestionTextGap) {
                title(row, query: query)
                    .font(OrivMacV3.Typography.sidebarRow)
                    .foregroundStyle(titleInk)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .truncationMode(.tail)
                if let subtitle = row.subtitle {
                    // Addresses mark the first match lightly; prose subtitles, such as "Current: Dark", aren't marked.
                    (row.url == nil ? Text(subtitle) : suggestionText(subtitle, query: query, weight: .medium, firstOnly: true))
                        .font(OrivMacV3.Typography.suggestionURL)
                        .foregroundStyle(subtitleInk)
                        .lineLimit(1)
                        .truncationMode(row.url == nil ? .tail : .middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: OrivMacV3.ToolbarLayout.suggestionChipGap) {
                switch row.kind {
                case .open:
                    actionPill("plus", "New tab", selected: selected)
                case .tab:
                    // Under "Recent tabs" every row is open already, so only search results get the pill.
                    if row.group != .recentTabs { actionPill("arrow.right", "Switch", selected: selected) }
                case .command(let command):
                    if let shortcut = command.shortcut { keycap(shortcut, selected: selected) }
                case .search(_, let provider, nil):
                    Text(provider)
                        .font(OrivMacV3.Typography.suggestionEnginePill)
                        .foregroundStyle(selected ? OrivMacV3.Suggestions.selectedURLInk(mode)
                                         : OrivMacV3.Suggestions.enginePillInk(mode, increasedContrast: increasedContrast))
                        .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionEnginePillPaddingHorizontal)
                        .padding(.vertical, OrivMacV3.ToolbarLayout.suggestionEnginePillPaddingVertical)
                        .background(OrivMacV3.Suggestions.enginePillFill(mode, selected: selected, solid: solid), in: Capsule())
                        .fixedSize()
                default:
                    EmptyView()
                }
                if selected { SuggestionReturnKeyChip(mode: mode, solid: solid, increasedContrast: increasedContrast) }
            }
        }
        .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionRowPaddingHorizontal)
        .frame(minHeight: height, maxHeight: typeSize.isAccessibilitySize ? nil : height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SuggestionRowBackground(mode: mode, selected: selected, hovered: hovered, solid: solid,
                                          increasedContrast: increasedContrast))
        .accessibilityLabel(accessibilityText(row))
    }

    /// A search row marks only the quoted query, not words in "Search … for".
    private func title(_ row: CommandBarRow, query: String) -> Text {
        if case .search = row.kind, let quote = row.title.range(of: "‘", options: .backwards) {
            return Text("\(Text(String(row.title[..<quote.lowerBound])))\(suggestionText(String(row.title[quote.lowerBound...]), query: query, weight: .semibold))")
        }
        return suggestionText(row.title, query: query, weight: .semibold)
    }

    /// What Return does to this row, on the same quiet right rail as shortcuts and the search engine.
    private func actionPill(_ symbol: String, _ label: String, selected: Bool) -> some View {
        HStack(spacing: OrivSpacing.xs) {
            Image(systemName: symbol).font(OrivMacV3.Typography.suggestionAlreadyOpenArrow).accessibilityHidden(true)
            Text(label).font(OrivMacV3.Typography.shortcutHintBold)
        }
        .foregroundStyle(selected ? OrivMacV3.Suggestions.selectedURLInk(mode)
                         : OrivMacV3.Suggestions.enginePillInk(mode, increasedContrast: increasedContrast))
        .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionEnginePillPaddingHorizontal)
        .padding(.vertical, OrivMacV3.ToolbarLayout.suggestionEnginePillPaddingVertical)
        .background(OrivMacV3.Suggestions.enginePillFill(mode, selected: selected, solid: solid), in: Capsule())
        .overlay {
            if increasedContrast {
                OrivMacV3.CapsuleBorder(color: OrivMacV3.Suggestions.alreadyOpenPillBorder(mode, increasedContrast: true),
                                        lineWidth: OrivOutline.enhanced)
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }

    @ViewBuilder private func icon(_ row: CommandBarRow, selected: Bool) -> some View {
        let size = OrivMacV3.ToolbarLayout.suggestionIconSize
        switch row.kind {
        case .open(let url), .tab(_, let url), .page(let url), .archived(_, let url):
            SiteIdentity(url: url, size: size, isPrivate: isPrivate, isSelected: selected).accessibilityHidden(true)
        case .search(_, _, let site):
            if let site {
                SiteIdentity(url: URL(string: "https://\(site.host)"), size: size, isPrivate: isPrivate, isSelected: selected)
                    .accessibilityHidden(true)
            } else {
                SuggestionSymbolTile(symbol: "magnifyingglass", mode: mode, selected: selected, increasedContrast: increasedContrast)
            }
        case .command(let command):
            switch command.icon {
            case .symbol(let name):
                SuggestionSymbolTile(symbol: name, mode: mode, selected: selected, increasedContrast: increasedContrast,
                                     ink: command.isPrivate ? OrivMacV3.Semantic.privateAccent(mode, increasedContrast: increasedContrast) : nil)
            case .profile(let profile):
                ZStack {
                    RoundedRectangle(cornerRadius: OrivMacV3.Radius.profileAvatar, style: .continuous)
                        .fill(OrivMacV3.Sidebar.profileAvatarBg(mode, profile: profile.color))
                    ProfileIconView(icon: profile.displayIcon)
                        .font(OrivMacV3.Typography.suggestionSearchSymbol)
                        .foregroundStyle(OrivMacV3.Sidebar.profileAvatarInk(mode, profile: profile.color))
                }
                .frame(width: size, height: size)
                .accessibilityHidden(true)
            }
        }
    }

    private func accessibilityText(_ row: CommandBarRow) -> String {
        let position = (model.rows.firstIndex { $0.id == row.id } ?? 0) + 1
        let count = "\(position) of \(model.rows.count)"
        switch row.kind {
        case .command(let command):
            return [row.title, "Command", command.shortcut, count].compactMap { $0 }.joined(separator: ", ")
        case .search:
            return "\(row.title), \(count)"
        case .tab(_, let url):
            return [row.title, row.group.rawValue, url.host, "switch to tab", count].compactMap { $0 }.joined(separator: ", ")
        case .archived(_, let url):
            return [row.title, "Archived tab", url.host, "reopens it", count].compactMap { $0 }.joined(separator: ", ")
        case .open(let url):
            return [row.title, row.group.rawValue, url.host, "opens in new tab", count].compactMap { $0 }.joined(separator: ", ")
        case .page(let url):
            return [row.title, row.group.rawValue, url.host, count].compactMap { $0 }.joined(separator: ", ")
        }
    }

    // MARK: Footer

    private var footer: some View {
        let selectedRow = model.selectedRow
        return HStack(spacing: OrivMacV3.StartLayout.footerCompactGap) {
            if let selectedRow { hint("↩", selectedRow.verb(compact: compact)) }
            if let selectedRow, selectedRow.opensInBackground, !compact { hint("⌘↩", "Background") }
            // The Tab hint shows in the field itself, so the footer doesn't repeat it.
            if model.scope != nil, model.query.isEmpty {
                hint("⌫", "Clear scope")
            }
            Spacer(minLength: .zero)
            hint("esc", "Close")
        }
        .padding(.horizontal, OrivSpacing.large)
        .frame(minHeight: Tokens.footerHeight, maxHeight: typeSize.isAccessibilitySize ? nil : Tokens.footerHeight)
        .background(Tokens.footerFill(mode, solid: solid))
        .accessibilityHidden(true)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        PanelFooterHint(key: key, label: label, mode: mode, solid: solid, increasedContrast: increasedContrast)
    }

    // MARK: Keys

    private func handleKey(_ key: CommandBarField.Key) -> Bool {
        switch key {
        case .submit(let background):
            guard let row = model.selectedRow else { return true }
            controller.runCommandBarRow(row, background: background && row.opensInBackground)
        case .move(let offset):
            model.move(offset)
            if let row = model.selectedRow { announce(accessibilityText(row)) }
        case .tab:
            if model.enterScope(), let scope = model.scope { announce("Searching \(scope.name)") }
        case .deleteWhenEmpty:
            guard let scope = model.scope else { return false }
            model.leaveScope()
            announce("Cleared \(scope.name) search")
        case .cancel:
            controller.dismissCommandBar()
        }
        return true
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// The command bar's text field. AppKit's field editor reports Return, ⌘Return, Tab, the arrows,
/// Backspace and Escape before SwiftUI's focus handling can move focus away.
struct CommandBarField: NSViewRepresentable {
    enum Key: Equatable { case submit(background: Bool), move(Int), tab, deleteWhenEmpty, cancel }

    @Binding var text: String
    let placeholder: String
    let mode: OrivMacV3.AppearanceMode
    let increasedContrast: Bool
    let handler: (Key) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = OrivMacV3.Address.bigFieldNSFont
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier("commandBarField")
        field.onCommandReturn = { [weak coordinator = context.coordinator] in
            coordinator?.parent.handler(.submit(background: true)) ?? false
        }
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true { field.stringValue = text }
        field.textColor = NSColor(OrivMacV3.Ink.primary(mode))
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: OrivMacV3.Address.bigFieldNSFont,
            .foregroundColor: NSColor(OrivMacV3.StartPage.bigFieldPlaceholderInk(mode, increasedContrast: increasedContrast)),
        ])
    }

    final class Field: NSTextField {
        var onCommandReturn: (() -> Bool)?
        /// Takes the keyboard as soon as the bar is in the window. The open animation can insert
        /// the field after the next main-queue turn, so focusing once from makeNSView could miss.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.makeFirstResponder(self)
            // AppKit may hand focus back to the view that had it once the key event finishes.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, self.currentEditor() == nil else { return }
                window.makeFirstResponder(self)
            }
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if flags == .command, event.keyCode == 36 || event.keyCode == 76, currentEditor() != nil,
               onCommandReturn?() == true { return true }
            return super.performKeyEquivalent(with: event)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommandBarField
        init(_ parent: CommandBarField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            Self.key(for: selector, text: textView.string).map(parent.handler) ?? false
        }

        /// The command bar key for a field editor command, or nil to let the field handle it.
        static func key(for selector: Selector, text: String) -> Key? {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                .submit(background: false)
            case #selector(NSResponder.moveDown(_:)): .move(1)
            case #selector(NSResponder.moveUp(_:)): .move(-1)
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): .tab
            case #selector(NSResponder.deleteBackward(_:)): text.isEmpty ? .deleteWhenEmpty : nil
            case #selector(NSResponder.cancelOperation(_:)): .cancel
            default: nil
            }
        }
    }
}
