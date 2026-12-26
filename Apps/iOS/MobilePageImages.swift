import BrowserCore
import SwiftUI

/// The pictures of one page, read when the person asked for them.
struct MobilePageImageList {
    struct Item: Identifiable {
        let id: Int
        let title: String
        let image: URL
        let link: URL?
    }

    let tab: UUID
    let items: [Item]
    /// Shows the same menu as touching and holding the picture.
    let choose: (Item) -> Void
}

/// “Images on This Page”, for people who don't touch and hold. It lists names and addresses only:
/// loading every picture again could tell the site.
struct MobilePageImages: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// Its own, because the controller lets go of the list before the sheet has slid away.
    @State private var copy: MobilePageImageList?
    private let isOpen: (UUID) -> Bool

    init(list: MobilePageImageList?, isOpen: @escaping (UUID) -> Bool) {
        _copy = State(initialValue: list)
        self.isOpen = isOpen
    }

    /// Nothing of a closed tab stays on screen, not even while the sheet slides away.
    private var list: MobilePageImageList? { copy.flatMap { isOpen($0.tab) ? $0 : nil } }

    var body: some View {
        Group {
            if let list, !list.items.isEmpty {
                List {
                    Section {
                        ForEach(list.items) { item in
                            Button { dismiss(); list.choose(item) } label: { row(item) }
                                .accessibilityHint("Shows what you can do with this image")
                        }
                    } footer: { Text("Choose an image to save, copy or share it.") }
                    .listRowBackground(theme.surfaceRaised)
                }
                .orivListStyle(theme)
            } else if list != nil {
                BrowserEmptyState("No images on this page.").frame(maxHeight: .infinity).background(theme.surface)
            } else {
                theme.surface
            }
        }
        .onChange(of: list == nil) { _, gone in if gone { copy = nil } }
        .navigationTitle("Images on this page").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }

    private func row(_ item: MobilePageImageList.Item) -> some View {
        HStack(spacing: OrivSpacing.medium) {
            Image(systemName: "photo").foregroundStyle(theme.textSecondary)
                .frame(minWidth: OrivSpacing.xl).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(item.title).font(OrivType.body).foregroundStyle(theme.text).rowTitleLines()
                Text(item.image.scheme == "data" ? "Part of the page" : item.image.host() ?? item.image.absoluteString)
                    .font(OrivType.detail).foregroundStyle(theme.textSecondary).lineLimit(1).truncationMode(.middle)
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .frame(maxWidth: .infinity, minHeight: OrivTarget.touch.height, alignment: .leading).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
