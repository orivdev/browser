import BrowserCore
import SwiftUI

/// Edits a profile's look: style, color, second color and see-through, with a small preview.
/// Settings → Appearance edits the current profile; Manage Profiles edits the selected one and
/// also shows its appearance, since the editor is the only place that profile's look is visible.
struct ProfileLookEditor: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var hostScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var look: SidebarLook
    @Binding var appearance: BrowserAppearance
    let profileColor: ProfileColor
    var showsAppearancePicker = false

    private var black: Bool { appearance == .t3Code }
    private var opaqueAccessibility: Bool { reduceTransparency || contrast == .increased }
    /// Swatches and the preview follow the edited profile's appearance, not the window's.
    private var dark: Bool { black || (appearance.colorScheme ?? hostScheme) == .dark }

    var body: some View {
        VStack(alignment: .leading, spacing: MacSettingsLayout.rowGap) {
            ProfileLookPreview(look: look, appearance: appearance, profileColor: profileColor, dark: dark)
                .padding(.bottom, OrivSpacing.xs)
            if showsAppearancePicker {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: OrivSpacing.medium) {
                        Text("Appearance").fixedSize()
                        Spacer(minLength: .zero)
                        appearancePicker
                    }
                    VStack(alignment: .leading, spacing: OrivSpacing.small) {
                        Text("Appearance")
                        appearancePicker
                    }
                }
            }
            if black {
                Text("Black uses an opaque window. Look options apply in System, Light and Dark.")
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("profileLookBlackNotice")
            }
            LabeledContent("Style") {
                Picker("Style", selection: $look.style) {
                    ForEach(SidebarLook.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    .accessibilityIdentifier("profileLookStyle")
            }
            .disabled(black || opaqueAccessibility)
            .opacity(black || opaqueAccessibility ? OrivMacV3.LookEditor.disabledOpacity : 1)
            colorRow
            secondColorRow
            SettingRow(detail: seeThroughDetail) {
                LabeledContent("See-through") {
                    HStack(spacing: OrivSpacing.small) {
                        Slider(value: $look.seeThrough, in: 0...1)
                            .accessibilityLabel("See-through")
                            .accessibilityValue("\(percent) percent")
                            .accessibilityIdentifier("profileLookSeeThrough")
                        Text("\(percent)%").font(OrivType.detail.monospacedDigit())
                            .foregroundStyle(theme.textSecondary)
                            .frame(width: OrivMacV3.LookEditor.percentLabelWidth, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                }
                .disabled(seeThroughDisabled)
                .opacity(seeThroughDisabled ? OrivMacV3.LookEditor.disabledOpacity : 1)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var appearancePicker: some View {
        Picker("Appearance", selection: $appearance) {
            ForEach(BrowserAppearance.allCases) { Text($0.displayName).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
    }

    private var percent: Int { Int((look.seeThrough * 100).rounded()) }
    private var seeThroughDisabled: Bool { black || opaqueAccessibility || look.style == .flat }

    private var seeThroughDetail: String? {
        if black { return nil }
        if opaqueAccessibility { return "macOS uses opaque surfaces with your accessibility settings." }
        if look.style == .flat { return "See-through is available in Glass style." }
        return "Makes the sidebar more translucent, then blends the desktop into the window."
    }

    // MARK: Color

    private var colorRow: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            HStack(spacing: OrivSpacing.small) {
                Text("Color")
                Spacer(minLength: .zero)
                Text(colorName).foregroundStyle(theme.textSecondary)
                if look.color == .custom {
                    ColorPicker("Custom color", selection: customBinding, supportsOpacity: false)
                        .labelsHidden()
                        .accessibilityIdentifier("profileLookCustomColor")
                }
            }
            .opacity(black ? OrivMacV3.LookEditor.disabledOpacity : 1)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: OrivSpacing.small),
                                     count: OrivMacV3.LookEditor.swatchColumns),
                      alignment: .leading, spacing: OrivSpacing.small) {
                ForEach(SidebarColor.allCases, id: \.self) { swatch($0) }
            }
            .opacity(black ? (dark ? OrivMacV3.LookEditor.disabledSwatchOpacityDark : OrivMacV3.LookEditor.disabledOpacity) : 1)
        }
        .disabled(black)
    }

    private var colorName: String {
        switch look.color {
        case .profile: "\(OrivStrings.profileColor) (\(profileColor.title))"
        default: look.color.title
        }
    }

    private func tokens(_ choice: SidebarColor) -> Theme.SidebarChromaticTokens {
        let custom = choice == .custom ? look.customColor : nil
        return Theme.SidebarChromaticTokens.resolve(choice, profile: profileColor, dark: dark, black: false, custom: custom)
    }

    private func swatch(_ choice: SidebarColor) -> some View {
        let selected = look.color == choice
        let tokens = tokens(choice)
        // Custom shows the color wheel until it's the chosen color, so it always reads as "pick any".
        let showsWheel = choice == .custom && !selected
        let diameter = OrivMacV3.LookEditor.swatchDiameter
        let gap = OrivMacV3.LookEditor.swatchRingGap
        // Dark swatches use the brighter selection tone, so presets stay distinguishable.
        // Graphite's Dark selection is the system blue, so its swatch uses a neutral charcoal instead.
        let darkLead = choice == .graphite ? OrivMacV3.LookEditor.graphiteDarkSwatchHex : tokens.active
        let fill: [Color] = choice == .custom ? [Theme.hex(look.customColor ?? OrivMacV3.LookEditor.defaultCustomHex)]
            : dark ? [Theme.hex(darkLead), Theme.hex(tokens.top)] : [Theme.hex(tokens.top), Theme.hex(tokens.bottom)]
        let checkBase = choice == .custom ? (look.customColor ?? OrivMacV3.LookEditor.defaultCustomHex) : dark ? darkLead : tokens.top
        return Button {
            if choice == .custom && look.customColor == nil { look.customColor = OrivMacV3.LookEditor.defaultCustomHex }
            look.color = choice
        } label: {
            ZStack {
                if showsWheel {
                    Circle().fill(OrivMacV3.LookEditor.customWheel)
                } else {
                    Circle().fill(LinearGradient(colors: fill, startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                Circle().strokeBorder(dark ? OrivMacV3.LookEditor.swatchBorderDark : OrivMacV3.LookEditor.swatchBorderLight,
                                      lineWidth: contrast == .increased ? OrivOutline.enhanced : OrivOutline.hairline)
                if selected {
                    Image(systemName: "checkmark").font(OrivType.caption.weight(.semibold))
                        .foregroundStyle(OrivMacV3.LookEditor.checkInk(on: checkBase))
                } else if choice == .profile {
                    Image(systemName: "person.fill").font(.system(size: OrivMacV3.LookEditor.profileGlyphSize))
                        .foregroundStyle(OrivMacV3.LookEditor.checkInk(on: checkBase))
                }
            }
            .frame(width: diameter, height: diameter)
            .padding(gap)
            .overlay {
                if selected {
                    Circle().strokeBorder(contrast == .increased ? theme.separatorStrong : theme.accent,
                                          lineWidth: OrivOutline.focus)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(choice == .profile ? "\(OrivStrings.profileColor) (\(profileColor.title))" : choice.title)
        .accessibilityLabel(choice == .profile ? "\(OrivStrings.profileColor), \(profileColor.title)"
                            : choice == .custom ? "Custom color" : choice.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("profileLookColor-\(choice.rawValue)")
    }

    private var customBinding: Binding<Color> {
        Binding {
            Theme.hex(look.customColor ?? OrivMacV3.LookEditor.defaultCustomHex)
        } set: { color in
            look.customColor = OrivMacV3.LookEditor.hex(of: color)
        }
    }

    // MARK: Second color

    private var firstColorHex: UInt32 { tokens(look.color).bloom }

    private var secondColorRow: some View {
        LabeledContent("Second color") {
            if let second = look.secondColor {
                HStack(spacing: OrivSpacing.small) {
                    ColorPicker("Second color", selection: Binding {
                        Theme.hex(second)
                    } set: { color in
                        look.secondColor = OrivMacV3.LookEditor.hex(of: color)
                    }, supportsOpacity: false)
                    .labelsHidden()
                    .accessibilityIdentifier("profileLookSecondColor")
                    Button("Remove Second Color", systemImage: "xmark") { look.secondColor = nil }
                        .labelStyle(.iconOnly)
                        .orivButton(.quiet)
                        .help("Remove Second Color")
                }
            } else {
                Button("Add", systemImage: "plus") {
                    look.secondColor = OrivMacV3.LookEditor.suggestedSecond(after: firstColorHex)
                }
                .orivButton(.secondary)
                .accessibilityLabel("Add second color")
                .accessibilityIdentifier("profileLookAddSecondColor")
            }
        }
        .disabled(black)
        .opacity(black ? OrivMacV3.LookEditor.disabledOpacity : 1)
    }
}

/// A small browser window in a look: the desktop, the window backdrop, the sidebar and a page.
struct ProfileLookPreview: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let look: SidebarLook
    let appearance: BrowserAppearance
    let profileColor: ProfileColor
    let dark: Bool

    var body: some View {
        let black = appearance == .t3Code
        let opaque = black || reduceTransparency || contrast == .increased
        let mode: OrivMacV3.AppearanceMode = black ? .black : dark ? .dark : .light
        let first = Theme.SidebarChromaticTokens.resolve(look.color, profile: profileColor, dark: dark, black: black,
                                                          custom: look.activeCustomColor)
        let tint = black ? nil : look.backdropTint(profile: profileColor, dark: dark)
        let backdropOpacity = opaque ? 1 : look.backdropOpacity
        let shape = RoundedRectangle(cornerRadius: OrivRadius.panel, style: .continuous)
        ZStack {
            if backdropOpacity < 1 {
                (dark ? OrivMacV3.LookEditor.previewWallpaperDark : OrivMacV3.LookEditor.previewWallpaperLight)
                    .blur(radius: OrivMacV3.LookEditor.previewWallpaperBlur)
            }
            OrivMacV3.Backdrop.BackdropView(mode: mode, startPage: true, profileColor: profileColor, reduced: opaque, tint: tint)
                .opacity(backdropOpacity)
            HStack(spacing: OrivSpacing.small) {
                sidebar(tokens: first, mode: mode, flat: opaque || look.style == .flat)
                page(mode: mode)
            }
            .padding(OrivSpacing.small)
        }
        .frame(height: OrivMacV3.LookEditor.previewHeight)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(contrast == .increased ? theme.separatorStrong : theme.separator,
                               lineWidth: contrast == .increased ? OrivOutline.enhanced : OrivOutline.hairline)
        }
        .accessibilityHidden(true)
    }

    private func sidebar(tokens: Theme.SidebarChromaticTokens, mode: OrivMacV3.AppearanceMode, flat: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: OrivRadius.control, style: .continuous)
        let recipe = look.sidebarRecipe(profile: profileColor, mode: mode, level: flat ? .solid : look.level)
        return VStack(alignment: .leading, spacing: OrivSpacing.xs) {
            HStack(spacing: OrivSpacing.xxs) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(OrivMacV3.Ink.tertiary(mode, onSidebar: true))
                        .frame(width: OrivMacV3.LookEditor.previewDot, height: OrivMacV3.LookEditor.previewDot)
                }
            }
            .padding(.bottom, OrivSpacing.xxs)
            Capsule().fill(Theme.hex(flat ? tokens.opaqueActive : tokens.active))
                .overlay { Capsule().strokeBorder(Theme.hex(tokens.rim).opacity(OrivMacV3.LookEditor.previewRimOpacity),
                                                  lineWidth: OrivOutline.hairline) }
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.hex(tokens.ink))
                        .frame(height: OrivMacV3.LookEditor.previewInkBarHeight)
                        .padding(.horizontal, OrivSpacing.xs).padding(.trailing, OrivSpacing.medium)
                }
                .frame(height: OrivMacV3.LookEditor.previewRowHeight)
            Capsule().fill(OrivMacV3.Ink.tertiary(mode, onSidebar: true).opacity(OrivMacV3.LookEditor.previewInactiveOpacity))
                .frame(height: OrivMacV3.LookEditor.previewBarHeight)
                .padding(.trailing, OrivSpacing.medium)
            Spacer(minLength: .zero)
        }
        .padding(OrivSpacing.small)
        .frame(width: OrivMacV3.LookEditor.previewSidebarWidth)
        .frame(maxHeight: .infinity)
        .background {
            if flat {
                shape.fill(recipe.solidGradient)
            } else {
                shape.fill(recipe.tintColor.opacity(recipe.tintOpacity))
                    .background(.ultraThinMaterial, in: shape)
            }
        }
        .overlay { shape.strokeBorder(recipe.borderColor, lineWidth: OrivOutline.hairline) }
    }

    /// The start page: an address field on the window backdrop, so the color, second color and
    /// see-through all show.
    private func page(mode: OrivMacV3.AppearanceMode) -> some View {
        GeometryReader { proxy in
            let rest = OrivMacV3.Address.restFill(mode)
            Capsule().fill(rest.solidColor)
                .overlay {
                    Capsule().strokeBorder(contrast == .increased ? rest.increasedBorderColor : rest.borderColor,
                                           lineWidth: OrivOutline.hairline)
                }
                .frame(width: proxy.size.width * OrivMacV3.LookEditor.previewAddressWidthShare,
                       height: OrivMacV3.LookEditor.previewAddressHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
