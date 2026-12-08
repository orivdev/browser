import SwiftUI

/// The surface states shared by address suggestions and the command bar, so both popovers read as one family.
struct SuggestionRowBackground: ViewModifier {
    let mode: OrivMacV3.AppearanceMode
    let selected: Bool
    let hovered: Bool
    let solid: Bool
    let increasedContrast: Bool
    var radius: CGFloat = OrivMacV3.Radius.row

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if selected {
                    shape.fill(OrivMacV3.Suggestions.selectedFill(mode, solid: solid))
                        .overlay {
                            if !increasedContrast, let highlight = OrivMacV3.Suggestions.selectedTopHighlight(mode) {
                                shape.inset(by: OrivOutline.hairline)
                                    .stroke(LinearGradient(colors: [highlight, .clear], startPoint: .top,
                                                           endPoint: UnitPoint(x: 0.5, y: 0.14)),
                                            lineWidth: OrivOutline.hairline)
                            }
                        }
                        .overlay {
                            shape.strokeBorder(OrivMacV3.Suggestions.selectedBorder(mode, increasedContrast: increasedContrast),
                                               lineWidth: increasedContrast ? OrivOutline.focus : OrivOutline.hairline)
                        }
                } else if hovered {
                    shape.fill(OrivMacV3.Suggestions.rowHover(mode, solid: solid))
                }
            }
            .contentShape(shape)
    }
}

/// The ↩ chip on the selected row; the same glyph as the footer hints.
struct SuggestionReturnKeyChip: View {
    let mode: OrivMacV3.AppearanceMode
    let solid: Bool
    let increasedContrast: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OrivMacV3.Radius.accessory, style: .continuous)
        Text("↩")
            .font(OrivMacV3.Typography.sectionLabel)
            .foregroundStyle(OrivMacV3.Suggestions.returnKeyChipInk(mode))
            .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionReturnChipPaddingHorizontal)
            .padding(.vertical, OrivMacV3.ToolbarLayout.suggestionReturnChipPaddingVertical)
            .background(OrivMacV3.Suggestions.returnKeyChipFill(mode, solid: solid), in: shape)
            .overlay {
                shape.strokeBorder(OrivMacV3.Suggestions.returnKeyChipBorder(mode, increasedContrast: increasedContrast),
                                   lineWidth: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline)
            }
            .orivV3Shadow(OrivMacV3.Suggestions.returnKeyChipShadow(mode))
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// The "Switch to Tab" pill on a page that's already open.
struct SuggestionAlreadyOpenPill: View {
    let mode: OrivMacV3.AppearanceMode
    let solid: Bool
    let increasedContrast: Bool

    var body: some View {
        HStack(spacing: OrivSpacing.xs) {
            Image(systemName: "arrow.right")
                .font(OrivMacV3.Typography.suggestionAlreadyOpenArrow)
                .accessibilityHidden(true)
            Text(OrivStrings.alreadyOpen)
                .font(OrivMacV3.Typography.shortcutHintBold)
        }
        .foregroundStyle(OrivMacV3.Suggestions.alreadyOpenPillInk(mode))
        .padding(.horizontal, OrivMacV3.ToolbarLayout.suggestionAlreadyOpenPaddingHorizontal)
        .padding(.vertical, OrivMacV3.ToolbarLayout.suggestionAlreadyOpenPaddingVertical)
        .background(OrivMacV3.Suggestions.alreadyOpenPillFill(mode, solid: solid), in: Capsule())
        .overlay {
            OrivMacV3.CapsuleBorder(color: OrivMacV3.Suggestions.alreadyOpenPillBorder(mode, increasedContrast: increasedContrast),
                                    lineWidth: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline)
        }
        .fixedSize()
    }
}

/// A symbol in the rounded tile that search and command rows use in place of a site icon.
struct SuggestionSymbolTile: View {
    let symbol: String
    let mode: OrivMacV3.AppearanceMode
    let selected: Bool
    let increasedContrast: Bool
    var ink: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OrivMacV3.Radius.profileAvatar, style: .continuous)
        ZStack {
            shape.fill(OrivMacV3.Suggestions.searchIconFill(mode, selected: selected))
            Image(systemName: symbol)
                .font(OrivMacV3.Typography.suggestionSearchSymbol)
                .foregroundStyle(selected ? OrivMacV3.Suggestions.selectedTitleInk(mode)
                                 : ink ?? OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast))
        }
        .frame(width: OrivMacV3.ToolbarLayout.suggestionIconSize, height: OrivMacV3.ToolbarLayout.suggestionIconSize)
        .accessibilityHidden(true)
    }
}

/// A key and what it does, in a floating panel's footer: the command bar and the ⌃Tab switcher.
struct PanelFooterHint: View {
    let key: String
    let label: String
    let mode: OrivMacV3.AppearanceMode
    let solid: Bool
    let increasedContrast: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OrivMacV3.Radius.tabHint, style: .continuous)
        HStack(spacing: OrivMacV3.StartLayout.keycapTrailingMargin) {
            Text(key)
                .font(OrivMacV3.Typography.startKeycap)
                .foregroundStyle(OrivMacV3.StartPage.keycapInk(mode, increasedContrast: increasedContrast))
                .padding(.horizontal, OrivMacV3.CommandBar.footerKeycapPaddingHorizontal)
                .padding(.vertical, OrivMacV3.CommandBar.footerKeycapPaddingVertical)
                .background(OrivMacV3.StartPage.keycapFill(mode, solid: solid), in: shape)
                .overlay {
                    shape.strokeBorder(OrivMacV3.Address.tabHintBorder(mode, increasedContrast: increasedContrast),
                                       lineWidth: increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline)
                }
            Text(label)
                .font(OrivMacV3.Typography.startFooter)
                .foregroundStyle(OrivMacV3.StartPage.footerInk(mode, increasedContrast: increasedContrast))
        }
        .fixedSize()
    }
}
