import BrowserCore
import BrowserEngine
import SwiftUI

/// The controls shown while the person chooses parts of a page to hide.
struct PageItemPickerBar: View {
    @Environment(\.browserTheme) private var theme
    let tab: BrowserTab
    let picker: PageItemPicker
    #if os(macOS)
    let mode: OrivMacV3.AppearanceMode
    #endif

    /// What to do next, or what is chosen.
    static func title(_ picker: PageItemPicker) -> String {
        if let item = picker.item, picker.isChosen { return item.kind }
        if picker.foundNothing { return "Nothing to hide there" }
        #if os(macOS)
        return picker.hidden.isEmpty ? "Click something to hide" : "Hidden. Click something else"
        #else
        return picker.hidden.isEmpty ? "Tap something to hide" : "Hidden. Tap something else"
        #endif
    }
    /// Where the chosen item will be hidden.
    static func scope(_ picker: PageItemPicker, site: String?) -> String? {
        guard let rule = picker.item?.rule else { return nil }
        return rule.isWholeSite ? "Hides on all of \(site ?? "this site")" : "Hides on this page only"
    }
    private var title: String { Self.title(picker) }
    private var scope: String? { Self.scope(picker, site: tab.url.flatMap(URLDisplay.site)) }

    private var smaller: some View { step("Smaller part", "minus", id: "hideItemSmaller", enabled: picker.item?.canShrink == true) { await picker.shrink() } }
    private var larger: some View { step("Larger part", "plus", id: "hideItemLarger", enabled: picker.item?.canGrow == true) { await picker.grow() } }
    private var hide: some View {
        Button("Hide") { picker.hide() }.orivButton(.primary).disabled(!picker.isChosen).accessibilityIdentifier("hideItemHide")
    }
    @ViewBuilder private var undo: some View {
        if !picker.hidden.isEmpty {
            Button("Undo") { picker.undo() }.orivButton(.secondary).accessibilityIdentifier("hideItemUndo")
        }
    }
    private var done: some View { Button("Done") { picker.finish() }.orivButton(.secondary).accessibilityIdentifier("hideItemDone") }

    var body: some View {
        content
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Hide part of the page")
            .onChange(of: [title, scope ?? ""]) { _, words in
                AccessibilityNotification.Announcement(words.filter { !$0.isEmpty }.joined(separator: ". ")).post()
            }
    }

    #if os(macOS)
    private var content: some View {
        HStack(spacing: OrivSpacing.small) {
            Image(systemName: "eye.slash").foregroundStyle(theme.textSecondary).accessibilityHidden(true)
            HStack(spacing: OrivSpacing.xs) {
                Text(title).font(OrivType.body).foregroundStyle(theme.text).fixedSize()
                if let scope { Text(scope).font(OrivType.caption).foregroundStyle(theme.textSecondary).lineLimit(1).truncationMode(.middle) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: OrivSpacing.small)
            HStack(spacing: .zero) { smaller; larger }
            undo; hide; done
        }
        .padding(.leading, OrivSpacing.medium)
        .padding(.trailing, OrivSpacing.small)
        .padding(.vertical, OrivSpacing.xs)
        .frame(maxWidth: 560)
        .modifier(BrowserGlass(radius: OrivRadius.control + OrivSpacing.xs))
        .orivV3Shadow(OrivMacV3.Popover.elevation(mode))
        .browserGeometryMarker("pageItemPickerBar")
    }
    private func step(_ label: String, _ symbol: String, id: String, enabled: Bool, _ action: @escaping () async -> Void) -> some View {
        ToolbarButton(label: label, symbol: symbol, help: symbol == "plus" ? "Larger part (↑)" : "Smaller part (↓)", identifier: id) {
            Task { @MainActor in await action() }
        }
        .disabled(!enabled)
    }
    #else
    private var content: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.medium) {
            HStack(spacing: OrivSpacing.small) {
                VStack(alignment: .leading, spacing: .zero) {
                    Text(title).font(OrivType.body.weight(.semibold)).foregroundStyle(theme.text)
                    Text(scope ?? "It stays hidden until you bring it back.").font(OrivType.caption).foregroundStyle(theme.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                done
            }
            HStack(spacing: OrivSpacing.small) {
                smaller; larger
                Spacer(minLength: .zero)
                undo; hide
            }
        }
        .controlSize(.large)
        .padding(OrivSpacing.large)
        .modifier(OrivMaterial.overlay())
        .padding(.horizontal, OrivSpacing.medium)
        .padding(.top, OrivSpacing.small)
        .sensoryFeedback(.selection, trigger: picker.item?.rule)
        .sensoryFeedback(.success, trigger: picker.hidden.count)
    }
    private func step(_ label: String, _ symbol: String, id: String, enabled: Bool, _ action: @escaping () async -> Void) -> some View {
        Button { Task { @MainActor in await action() } } label: {
            Image(systemName: symbol).frame(minWidth: OrivSpacing.xl, minHeight: OrivSpacing.xl).accessibilityHidden(true)
        }
        .orivButton(.secondary).disabled(!enabled).accessibilityLabel(label).accessibilityIdentifier(id)
    }
    #endif
}

/// How much is hidden on the site this page belongs to, and a way to bring it back.
struct HiddenItemsRow: View {
    let session: BrowserSession
    let tab: BrowserTab
    var body: some View {
        let count = session.settings.hiddenItems(for: tab.url, isPrivate: tab.isPrivate).count
        if count > 0 {
            LabeledContent("Hidden parts: \(count)") {
                Button("Show All") { session.settings.showHiddenItems(for: tab.url, isPrivate: tab.isPrivate) }
                    .accessibilityLabel("Show all hidden parts of this site")
                    .accessibilityIdentifier("showHiddenItemsButton")
            }
        }
    }
}
