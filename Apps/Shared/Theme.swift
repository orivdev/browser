import BrowserCore
import BrowserEngine
import SwiftUI
// Shared Oriv tokens (OrivSpacing, OrivRadius, OrivType, OrivOutline, OrivMotion) come from OrivKit; re-exported
// so every file in the app and its tests sees them without importing the kit.
@_exported import OrivDesign

enum OrivLayout {
    static let tileMinimumHeight: CGFloat = 84
    #if os(macOS)
    static let sheetPadding = OrivSpacing.xl
    static let popoverPadding = OrivSpacing.large
    static let macAddressFontSize: CGFloat = 13
    static let sidebarWidth: CGFloat = 256
    static let railWidth: CGFloat = 72
    static let toolbarHeight: CGFloat = 50
    static let controlHeight: CGFloat = 32
    static let tabRowHeight: CGFloat = 32
    static let sidebarProfileHeight: CGFloat = 32
    static let sidebarProfileIconSize: CGFloat = 22
    static let sidebarSearchHeight: CGFloat = 28
    static let sidebarSectionHeight: CGFloat = 24
    static let sidebarPinWidth: CGFloat = 44
    static let sidebarPinHeight: CGFloat = 36
    static let sidebarPinGap = OrivSpacing.small - OrivSpacing.xxs
    static let sidebarPinIconSize: CGFloat = 20
    static let sidebarPinCloseWidth: CGFloat = 20
    static let sidebarPinCloseHeight = sidebarPinHeight / 2
    static let sidebarPinRadius: CGFloat = 10
    static let sidebarSelectionRadius: CGFloat = 13
    static let sidebarFooterHeight: CGFloat = 36
    static let sidebarDownloadBadgeSize: CGFloat = 6
    static let sidebarAccessoryWidth = OrivTarget.macMinimum.width
    static let sidebarBadgeSize: CGFloat = 12
    static let sidebarFaviconSize: CGFloat = 19
    static let sidebarRailFaviconSize: CGFloat = 22
    static let sidebarAccessibilityRowHeight: CGFloat = 60
    static let listRowHeight: CGFloat = 28
    /// Wide enough for the widest symbol in a list of sections.
    static let sectionSymbolWidth: CGFloat = 20
    static let suggestionRowHeight: CGFloat = 38
    static let rowInset = OrivSpacing.small
    static let contentMaxWidth: CGFloat = 640
    #else
    static let toolbarHeight: CGFloat = 48
    static let controlHeight: CGFloat = 44
    static let tabRowHeight: CGFloat = 44
    static let listRowHeight: CGFloat = 44
    static let suggestionRowHeight: CGFloat = 52
    static let rowInset = OrivSpacing.large
    static let contentMaxWidth: CGFloat = 650
    #endif
}

enum OrivIcon {
    static let toolbar: CGFloat = 14
    static let toolbarFont = Font.system(size: toolbar)
    static let rail: CGFloat = 16
    static let footer = rail
    static let inline: CGFloat = 12
    static let close = Font.system(size: 11, weight: .semibold)
    static let bar: CGFloat = 21
    static let secondaryBar: CGFloat = 20
    static let barMaximum: CGFloat = 28

    static func barFont(scaledSize: CGFloat) -> Font {
        .system(size: min(scaledSize, barMaximum), weight: .medium)
    }
}

enum OrivTarget {
    static let macMinimum = CGSize(width: 24, height: 24)
    static let macToolbar = CGSize(width: 28, height: 28)
    static let macRail = CGSize(width: 42, height: 36)
    static let touch = CGSize(width: 44, height: 44)
    static let touchBar = CGSize(width: 48, height: 48)
}

enum OrivElevation: ViewModifier {
    case flat, overlay, drawer

    @ViewBuilder func body(content: Content) -> some View {
        switch self {
        case .flat: content
        case .overlay: content.shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        case .drawer: content.modifier(DrawerShadow())
        }
    }

    private struct DrawerShadow: ViewModifier {
        @Environment(\.layoutDirection) private var direction

        func body(content: Content) -> some View {
            content.shadow(color: .black.opacity(0.12), radius: 8, x: direction == .leftToRight ? 4 : -4)
        }
    }
}

enum OrivMaterial: ViewModifier {
    #if os(macOS)
    case navigation(look: SidebarLook = SidebarLook(), profileColor: ProfileColor? = nil, isPrivateWindow: Bool = false)
    #endif
    case control(radius: CGFloat? = nil)
    case overlay(radius: CGFloat = OrivRadius.panel)
    case sheet

    @ViewBuilder func body(content: Content) -> some View {
        switch self {
        #if os(macOS)
        case let .navigation(look, profileColor, isPrivateWindow):
            content.modifier(MacSidebarGlass(look: look, profileColor: profileColor, isPrivateWindow: isPrivateWindow))
        #endif
        case let .control(radius):
            content.modifier(BrowserGlass(radius: radius))
        case let .overlay(radius):
            content.modifier(OverlaySurface(radius: radius))
        case .sheet:
            content
        }
    }

    private struct OverlaySurface: ViewModifier {
        @Environment(\.browserTheme) private var theme
        @Environment(\.colorSchemeContrast) private var systemContrast
        @Environment(\.chromeContrastOverride) private var captureContrast
        let radius: CGFloat

        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: radius)
            content.background(theme.surface, in: shape)
                .overlay { shape.strokeBorder((captureContrast ?? systemContrast) == .increased ? theme.separatorStrong : theme.separator) }
                .modifier(OrivElevation.overlay)
        }
    }
}

/// Shared by the Mac and iPhone targets. Existing stored appearance names remain valid.
enum BrowserAppearance: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark", t3Code = "T3 Code"
    var id: String { rawValue }
    var displayName: String { self == .t3Code ? OrivStrings.black : rawValue }
    var colorScheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark, .t3Code: .dark }
    }
    var theme: Theme { self == .t3Code ? .t3Code : .graphite }

    /// Read profile defaults without writing a choice for unset or unrecognized values.
    static func saved(_ value: String?) -> BrowserAppearance {
        value.flatMap(Self.init(rawValue:)) ?? .system
    }
}

#if os(macOS)
extension ProfileColor {
    func sidebarInk(dark: Bool) -> Color {
        switch self {
        case .mulberry: Theme.hex(dark ? 0xE9B7EF : 0x692978)
        case .ocean: Theme.hex(dark ? 0x95C8FF : 0x215B9A)
        case .fern: Theme.hex(dark ? 0xA3D79A : 0x346738)
        case .amber: Theme.hex(dark ? 0xF4C17E : 0x845214)
        case .slate: Theme.hex(dark ? 0xB5C7D9 : 0x4B5D70)
        }
    }
}
#endif

/// Color roles are scoped to the owning window, sheet or preview.
struct Theme {
    struct SidebarPalette {
        let backing: Color
        let field: Color
        let selection: Color
        let hover: Color
    }

    let isT3Code: Bool
    let canvas: Color
    let surface: Color
    let surfaceRaised: Color
    let fill: Color
    let chrome: Color
    var separator: Color
    let text: Color
    var textSecondary: Color
    let fillSelected: Color
    let textTertiary: Color
    let warning: Color
    let sidebar: SidebarPalette

    #if os(macOS)
    let accent = Color(nsColor: .controlAccentColor)
    #else
    let accent = Color.accentColor
    #endif
    #if os(macOS)
    // These roles stay legible across the brighter and darker glass inputs.
    private static let glassSecondary = adaptive("GlassSecondary", light: 0x282830, dark: 0xEEEEF2)
    private static let glassPrivate = adaptive("GlassPrivate", light: 0x391552, dark: 0xFAEDFF)
    func sidebarSecondaryText(_ contrast: ColorSchemeContrast) -> Color {
        guard contrast == .increased else { return Self.glassSecondary }
        return isT3Code ? Self.hex(0xB8B8B8) : Self.highContrastSecondary
    }
    var sidebarPrivateAccent: Color { Self.glassPrivate }

    static let sidebarKeyboardFocus = adaptive("SidebarKeyboardFocus", light: 0x0F172A, dark: 0xFFFFFF)

    struct SidebarChromaticTokens: Equatable {
        let top: UInt32
        let bottom: UInt32
        let bloom: UInt32
        let guardColor: UInt32
        let active: UInt32
        let ink: UInt32
        let rim: UInt32
        let opaqueActive: UInt32

        static func resolve(_ color: SidebarColor, profile: ProfileColor?, dark: Bool, black: Bool,
                            custom: UInt32? = nil) -> Self {
            if black { return self.black }
            switch color.effective(profileColor: profile, isT3Code: false) {
            case .graphite: return dark ? graphiteDark : graphiteLight
            case .custom:
                guard let custom else { return dark ? graphiteDark : graphiteLight }
                return Self.custom(custom, dark: dark)
            case .mulberry: return dark ? mulberryDark : mulberryLight
            case .ocean: return dark ? oceanDark : oceanLight
            case .fern: return dark ? fernDark : fernLight
            case .amber: return dark ? amberDark : amberLight
            case .slate: return dark ? slateDark : slateLight
            case .sky: return dark ? skyDark : skyLight
            case .rose: return dark ? roseDark : roseLight
            case .lavender: return dark ? lavenderDark : lavenderLight
            case .peach: return dark ? peachDark : peachLight
            case .butter: return dark ? butterDark : butterLight
            case .mint: return dark ? mintDark : mintLight
            case .sage: return dark ? sageDark : sageLight
            case .profile:
                switch profile {
                case .mulberry: return dark ? mulberryDark : mulberryLight
                case .ocean: return dark ? oceanDark : oceanLight
                case .fern: return dark ? fernDark : fernLight
                case .amber: return dark ? amberDark : amberLight
                case .slate: return dark ? slateDark : slateLight
                case nil: return dark ? graphiteDark : graphiteLight
                }
            }
        }

        // D3 reference colors. Peach, Butter, Mint, Sage and the five profile
        // colors extend the same light/dark roles to the full preference set.
        private static let graphiteLight = Self(top: 0xF2F4FA, bottom: 0xE6EAF3, bloom: 0x93C5FD, guardColor: 0xFFFFFF,
            active: 0xD4E6FF, ink: 0x0C3566, rim: 0x1D6FD1, opaqueActive: 0xC9E0FC)
        private static let graphiteDark = Self(top: 0x2A2F3D, bottom: 0x1E222E, bloom: 0x4E89E8, guardColor: 0x0E1118,
            active: 0x36659E, ink: 0xFFFFFF, rim: 0x99C7FF, opaqueActive: 0x2E5A8F)
        private static let skyLight = Self(top: 0xDCF1FF, bottom: 0xC4E5FF, bloom: 0x60B8FF, guardColor: 0xF2FAFF,
            active: 0xB3DCFF, ink: 0x07335E, rim: 0x0E74D1, opaqueActive: 0xABD7FC)
        private static let skyDark = Self(top: 0x28527D, bottom: 0x1B3857, bloom: 0x4AA3FF, guardColor: 0x0C1D30,
            active: 0x2D6AAC, ink: 0xFFFFFF, rim: 0x9DD4FF, opaqueActive: 0x275C96)
        private static let roseLight = Self(top: 0xFFE3EF, bottom: 0xFCCBDD, bloom: 0xFF8CBA, guardColor: 0xFFF5F9,
            active: 0xFFC0D9, ink: 0x5E0F32, rim: 0xC92A6A, opaqueActive: 0xFBB6D2)
        private static let roseDark = Self(top: 0x693150, bottom: 0x4D223B, bloom: 0xF06CA3, guardColor: 0x260E1C,
            active: 0x9E3B6B, ink: 0xFFFFFF, rim: 0xFFB8D6, opaqueActive: 0x8C325E)
        private static let lavenderLight = Self(top: 0xECE3FF, bottom: 0xDACBFF, bloom: 0xB794FF, guardColor: 0xF8F5FF,
            active: 0xD2BFFF, ink: 0x311366, rim: 0x6F3FD1, opaqueActive: 0xCAB5FC)
        private static let lavenderDark = Self(top: 0x4F3878, bottom: 0x392759, bloom: 0xA67CFF, guardColor: 0x1A112E,
            active: 0x6947B0, ink: 0xFFFFFF, rim: 0xD8C7FF, opaqueActive: 0x5C3D9E)
        private static let peachLight = Self(top: 0xFFE7DA, bottom: 0xFAD4C0, bloom: 0xFFA37D, guardColor: 0xFFF6F0,
            active: 0xFFC8AA, ink: 0x602811, rim: 0xC24F20, opaqueActive: 0xFCC0A0)
        private static let peachDark = Self(top: 0x683B2D, bottom: 0x482B22, bloom: 0xFA9168, guardColor: 0x27150F,
            active: 0x9C4E38, ink: 0xFFFFFF, rim: 0xFFBB9F, opaqueActive: 0x8D422F)
        private static let butterLight = Self(top: 0xFFF3CA, bottom: 0xF9E6AC, bloom: 0xF4CF5D, guardColor: 0xFFFBF0,
            active: 0xFBE196, ink: 0x4F3507, rim: 0x956209, opaqueActive: 0xF6D986)
        private static let butterDark = Self(top: 0x59451F, bottom: 0x3D3118, bloom: 0xD9AE4C, guardColor: 0x241B0A,
            active: 0x826020, ink: 0xFFFFFF, rim: 0xF9D38C, opaqueActive: 0x745319)
        private static let mintLight = Self(top: 0xD8F5E8, bottom: 0xC1ECDA, bloom: 0x63DDB7, guardColor: 0xF0FFF8,
            active: 0xA9E8D2, ink: 0x0A4738, rim: 0x127C68, opaqueActive: 0x9EE1CB)
        private static let mintDark = Self(top: 0x235345, bottom: 0x163C31, bloom: 0x53CDA8, guardColor: 0x0A241C,
            active: 0x267359, ink: 0xFFFFFF, rim: 0x9CEDD1, opaqueActive: 0x20644E)
        private static let sageLight = Self(top: 0xE2EED2, bottom: 0xCFE2BA, bloom: 0xB0D883, guardColor: 0xF7FBEF,
            active: 0xC7E3A4, ink: 0x2C4119, rim: 0x50752D, opaqueActive: 0xBEDB96)
        private static let sageDark = Self(top: 0x445333, bottom: 0x2C3A22, bloom: 0xA5CB73, guardColor: 0x172010,
            active: 0x4E6933, ink: 0xFFFFFF, rim: 0xCFE9AA, opaqueActive: 0x4B6530)
        private static let mulberryLight = Self(top: 0xF6DFF3, bottom: 0xEBCBE9, bloom: 0xDB92DE, guardColor: 0xFFF5FE,
            active: 0xF1C1EF, ink: 0x501855, rim: 0x923D96, opaqueActive: 0xEAB5E8)
        private static let mulberryDark = Self(top: 0x603259, bottom: 0x42213E, bloom: 0xD278D1, guardColor: 0x251021,
            active: 0x863E82, ink: 0xFFFFFF, rim: 0xEFB8ED, opaqueActive: 0x77346F)
        private static let oceanLight = Self(top: 0xD4EEFD, bottom: 0xBDDEF7, bloom: 0x68BCF3, guardColor: 0xF1FAFF,
            active: 0xB4DFFF, ink: 0x0D395E, rim: 0x2275B8, opaqueActive: 0xA7D5F8)
        private static let oceanDark = Self(top: 0x284D74, bottom: 0x1A344E, bloom: 0x589AE6, guardColor: 0x0F1D30,
            active: 0x3367A0, ink: 0xFFFFFF, rim: 0xABD4FF, opaqueActive: 0x2C5A90)
        private static let fernLight = Self(top: 0xDCF3DA, bottom: 0xC7E7C5, bloom: 0x83D788, guardColor: 0xF3FFF2,
            active: 0xBDE7B8, ink: 0x1E4621, rim: 0x3A823E, opaqueActive: 0xB2DFAE)
        private static let fernDark = Self(top: 0x315137, bottom: 0x223B26, bloom: 0x75BE7D, guardColor: 0x122216,
            active: 0x3A6E42, ink: 0xFFFFFF, rim: 0xB4E7B7, opaqueActive: 0x356B3D)
        private static let amberLight = Self(top: 0xFDEBD1, bottom: 0xF5DCB8, bloom: 0xF9BA64, guardColor: 0xFFF9EF,
            active: 0xFFDAA1, ink: 0x5D360A, rim: 0xB36E1D, opaqueActive: 0xF9D194)
        private static let amberDark = Self(top: 0x634325, bottom: 0x47301E, bloom: 0xEAA452, guardColor: 0x291A0D,
            active: 0x955926, ink: 0xFFFFFF, rim: 0xFFCC91, opaqueActive: 0x844B1E)
        private static let slateLight = Self(top: 0xE3EBF6, bottom: 0xCCD9EA, bloom: 0x94B6DB, guardColor: 0xF6FAFF,
            active: 0xCCDDF1, ink: 0x243C59, rim: 0x4E7095, opaqueActive: 0xC3D6EA)
        private static let slateDark = Self(top: 0x3B4B61, bottom: 0x283647, bloom: 0x7A9FCC, guardColor: 0x15202F,
            active: 0x4C6B91, ink: 0xFFFFFF, rim: 0xC3D9F2, opaqueActive: 0x405D81)
        private static let black = Self(top: 0x0A0A0A, bottom: 0x0A0A0A, bloom: 0x242830, guardColor: 0x000000,
            active: 0x292E37, ink: 0xF5F5F5, rim: 0xA3AFC0, opaqueActive: 0x252A32)

        /// The preset whose lightness every custom color follows, role by role.
        static func customReference(dark: Bool) -> Self { dark ? skyDark : skyLight }
        /// Below this saturation a custom color reads as grey, so its tokens keep a faint tint.
        static let customFullSaturation = 0.55
        static let customMinimumStrength = 0.15

        /// Tokens for any color: each role takes the color's hue and the reference preset's
        /// saturation and luminance, so text and selection contrast match the reference.
        /// In Dark, a custom color's panels sit darker and more saturated than the reference, so
        /// warm hues read as ember rather than brown. White ink only gains contrast from this.
        static let customDarkPanelLuminance = 0.65
        static let customDarkSaturationBoost = 1.45
        static let customDarkSaturationLimit = 0.82
        /// Warm hues in this range turn slightly toward red in Dark, away from brown.
        static let customWarmHues = 8.0...48.0
        static let customWarmTurn = -6.0

        static func custom(_ hex: UInt32, dark: Bool) -> Self {
            let reference = customReference(dark: dark)
            let source = ChromaticColor(hex: hex)
            let strength = min(1, max(customMinimumStrength, source.saturation / customFullSaturation))
            let warm = dark && customWarmHues.contains(source.hue) && source.saturation > customMinimumStrength
            func shade(_ role: UInt32, panel: Bool = false, surface: Bool = false) -> UInt32 {
                let model = ChromaticColor(hex: role)
                var saturation = model.saturation * strength
                var luminance = model.luminance
                var hue = source.hue
                if dark && (panel || surface) {
                    saturation = min(customDarkSaturationLimit, saturation * customDarkSaturationBoost)
                }
                if dark && panel {
                    luminance *= customDarkPanelLuminance
                    if warm { hue = (hue + customWarmTurn + 360).truncatingRemainder(dividingBy: 360) }
                }
                return ChromaticColor.matching(luminance: luminance, hue: hue, saturation: saturation)
            }
            return Self(top: shade(reference.top, panel: true), bottom: shade(reference.bottom, panel: true),
                        bloom: shade(reference.bloom), guardColor: shade(reference.guardColor),
                        active: shade(reference.active, surface: true),
                        ink: dark ? reference.ink : shade(reference.ink), rim: shade(reference.rim),
                        opaqueActive: shade(reference.opaqueActive, surface: true))
        }
    }

    /// An sRGB color in hue, saturation and lightness, with its WCAG relative luminance.
    struct ChromaticColor {
        let hue: Double
        let saturation: Double
        let lightness: Double

        init(hex: UInt32) {
            let r = Double((hex >> 16) & 255) / 255, g = Double((hex >> 8) & 255) / 255, b = Double(hex & 255) / 255
            let high = max(r, g, b), low = min(r, g, b), delta = high - low
            lightness = (high + low) / 2
            saturation = delta == 0 ? 0 : delta / (1 - abs(2 * lightness - 1))
            var h: Double = 0
            if delta > 0 {
                if high == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
                else if high == g { h = (b - r) / delta + 2 }
                else { h = (r - g) / delta + 4 }
            }
            hue = (h * 60 + 360).truncatingRemainder(dividingBy: 360)
        }

        var luminance: Double { Self.luminance(Self.hex(hue: hue, saturation: saturation, lightness: lightness)) }

        static func luminance(_ hex: UInt32) -> Double {
            func linear(_ value: UInt32) -> Double {
                let c = Double(value & 255) / 255
                return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(hex >> 16) + 0.7152 * linear(hex >> 8) + 0.0722 * linear(hex)
        }

        static func hex(hue: Double, saturation: Double, lightness: Double) -> UInt32 {
            let c = (1 - abs(2 * lightness - 1)) * saturation
            let x = c * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1))
            let m = lightness - c / 2
            let (r, g, b): (Double, Double, Double)
            switch hue {
            case ..<60: (r, g, b) = (c, x, 0)
            case ..<120: (r, g, b) = (x, c, 0)
            case ..<180: (r, g, b) = (0, c, x)
            case ..<240: (r, g, b) = (0, x, c)
            case ..<300: (r, g, b) = (x, 0, c)
            default: (r, g, b) = (c, 0, x)
            }
            func channel(_ value: Double) -> UInt32 { UInt32((min(1, max(0, value + m)) * 255).rounded()) }
            return channel(r) << 16 | channel(g) << 8 | channel(b)
        }

        /// The lightest color of this hue and saturation whose luminance doesn't exceed `luminance`.
        static func matching(luminance target: Double, hue: Double, saturation: Double) -> UInt32 {
            var low = 0.0, high = 1.0
            for _ in 0..<24 {
                let middle = (low + high) / 2
                if luminance(hex(hue: hue, saturation: saturation, lightness: middle)) <= target { low = middle } else { high = middle }
            }
            return hex(hue: hue, saturation: saturation, lightness: low)
        }
    }

    enum SidebarTone {
        case selection, hover, search

        // The contrast gate reads these values and composites them over all tint backings.
        private static let selectionTone = (light: 0.42, dark: 0.06)
        private static let hoverTone = (light: 0.05, dark: 0.045)
        private static let searchTone = (light: 0.06, dark: 0.06)

        private func opacity(dark: Bool) -> Double {
            let pair = switch self {
            case .selection: Self.selectionTone
            case .hover: Self.hoverTone
            case .search: Self.searchTone
            }
            return dark ? pair.dark : pair.light
        }

        func fill(in theme: Theme, dark: Bool, opaque: Bool) -> Color {
            if opaque || theme.isT3Code {
                switch self {
                case .selection: return theme.sidebar.selection
                case .hover: return theme.sidebar.hover
                case .search: return theme.sidebar.field
                }
            }
            return (dark || self == .selection ? Color.white : Color.black).opacity(opacity(dark: dark))
        }

        func blend(over backing: SIMD3<Double>, dark: Bool) -> SIMD3<Double> {
            SidebarChromaticStyle.blend(SIMD3(repeating: dark || self == .selection ? 1 : 0),
                                        over: backing, opacity: opacity(dark: dark))
        }
    }

    func sidebarRim(dark: Bool, opaque: Bool) -> Color {
        opaque ? separatorStrong : Color.white.opacity(dark ? 0.16 : 0.55)
    }

    #endif

    var fillHover: Color { sidebar.hover }
    var separatorStrong: Color { isT3Code ? Self.hex(0x818181) : Self.highContrastSeparator }
    let danger = adaptive("Danger", light: 0xB3261E, dark: 0xFF9A8F)
    let success = adaptive("Success", light: 0x1D6B3A, dark: 0x7FD99A)
    let controlPrivate = adaptive("ControlPrivate", light: 0x391552, dark: 0xFAEDFF)
    let privateWash = adaptive("PrivateWash", light: 0xF3E9F9, dark: 0x33263D)
    let iconPlate = Color.white.opacity(0.88)

    @available(*, deprecated, renamed: "surfaceRaised")
    var row: Color { surfaceRaised }
    @available(*, deprecated, renamed: "fill")
    var field: Color { fill }
    @available(*, deprecated, renamed: "fillSelected")
    var selection: Color { fillSelected }
    @available(*, deprecated, renamed: "textSecondary")
    var secondaryText: Color { textSecondary }
    @available(*, deprecated, renamed: "textSecondary")
    var fieldText: Color { textSecondary }
    @available(*, deprecated, renamed: "canvas")
    var page: Color { canvas }
    @available(*, deprecated, message: "Use the private color role.")
    var privateAccent: Color { self.private }

    func onAccent(for resolvedAccent: Color.Resolved) -> Color {
        Self.luminance(resolvedAccent) < sqrt(1.05 * 0.05) - 0.05 ? .white : .black
    }

    /// Preserve the system hue while meeting the 3:1 requirement on app-drawn selections.
    func markerAccent(on background: Color.Resolved, in environment: EnvironmentValues) -> Color {
        let resolved = accent.resolve(in: environment)
        let base = Self.luminance(background)
        let foreground = Self.luminance(resolved)
        let minimum: Float = 3.1
        guard (max(base, foreground) + 0.05) / (min(base, foreground) + 0.05) < minimum else { return accent }
        let darken = base >= 0.30
        let target = darken ? (base + 0.05) / minimum - 0.05 : (base + 0.05) * minimum - 0.05
        let endpoint: Float = darken ? 0 : 1
        let amount = (target - foreground) / (endpoint - foreground)
        return Color(.sRGBLinear,
                     red: Double(resolved.linearRed + (endpoint - resolved.linearRed) * amount),
                     green: Double(resolved.linearGreen + (endpoint - resolved.linearGreen) * amount),
                     blue: Double(resolved.linearBlue + (endpoint - resolved.linearBlue) * amount))
    }

    static func luminance(_ color: Color.Resolved) -> Float {
        0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
    }

    static let privateLight = hex(0x713692)
    static let privateDark = hex(0xD5AAF8)
    let `private` = adaptive("Private", light: 0x713692, dark: 0xD5AAF8)

    static let t3Code = Theme(isT3Code: true, canvas: hex(0x000000),
        surface: hex(0x111111), surfaceRaised: hex(0x111111), fill: hex(0x1E1E1E), chrome: hex(0x0A0A0A), separator: hex(0x191919),
        text: hex(0xF5F5F5), textSecondary: hex(0xA3A3A3), fillSelected: hex(0x1C1C1C),
        textTertiary: hex(0x8A8A8A),
        warning: hex(0xD9A04A),
        sidebar: SidebarPalette(backing: hex(0x0A0A0A), field: hex(0x1E1E1E),
                               selection: hex(0x1C1C1C), hover: hex(0x171717)))

    static let graphite = Theme(isT3Code: false,
        canvas: adaptive("Canvas", light: 0xFFFFFF, dark: 0x1C1C1E),
        surface: adaptive("Surface", light: 0xF5F5F7, dark: 0x242426),
        surfaceRaised: adaptive("Row", light: 0xFFFFFF, dark: 0x2E2E30),
        fill: adaptive("Field", light: 0xE6E6EA, dark: 0x323236),
        chrome: adaptive("Chrome", light: 0xF0F0F3, dark: 0x252528),
        separator: adaptive("Separator", light: 0xC9C9CF, dark: 0x48484D),
        text: adaptive("Text", light: 0x1D1D1F, dark: 0xF5F5F7),
        textSecondary: adaptive("Secondary", light: 0x4E4E54, dark: 0xC2C2C8),
        fillSelected: adaptive("Selection", light: 0xDEDEE3, dark: 0x3D3D42),
        textTertiary: adaptive("Tertiary", light: 0x6A6A70, dark: 0xA1A1A8),
        warning: adaptive("Warning", light: 0x794900, dark: 0xE0AA55),
        sidebar: SidebarPalette(
            backing: adaptive("SidebarBacking", light: 0xF0F0F3, dark: 0x252528),
            field: adaptive("SidebarField", light: 0xE6E6EA, dark: 0x323236),
            selection: adaptive("SidebarSelection", light: 0xDEDEE3, dark: 0x3D3D42),
            hover: adaptive("SidebarHover", light: 0xE7E7EB, dark: 0x303034)))

    func respecting(_ contrast: ColorSchemeContrast) -> Theme {
        guard contrast == .increased else { return self }
        var palette = self
        palette.separator = separatorStrong
        palette.textSecondary = isT3Code ? Self.hex(0xB8B8B8) : Self.highContrastSecondary
        return palette
    }

    private static let highContrastSeparator = adaptive("StrongSeparator", light: 0x646469, dark: 0xA3A3A9)
    private static let highContrastSecondary = adaptive("StrongSecondary", light: 0x36363B, dark: 0xD9D9DD)

    static func hex(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255, opacity: 1)
    }
    static func adaptive(_ name: String, light: UInt32, dark: UInt32) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: name) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
        #else
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
        #endif
    }
}

#if os(macOS)
/// Resolves the panel and the tab treatments from the same appearance and glass level.
struct SidebarChromaticStyle: Equatable {
    let tokens: Theme.SidebarChromaticTokens
    let isGraphite: Bool
    let dark: Bool
    let black: Bool
    let level: SidebarGlassOpacity
    let opaque: Bool
    let increased: Bool
    let panel: FaviconBacking
    let hoveredPanel: FaviconBacking
    let activePanel: FaviconBacking

    static let balancedBacking = (light: 0.65, dark: 0.65)
    static let balancedGuard = (light: 0.65, dark: 0.65)
    static let highBacking = 0.86
    static let blackBacking = (balanced: 0.86, high: 0.94)
    static let blackGuard = 0.36
    static let satinBloom = (light: 0.055, dark: 0.055)
    static let satinSheen = (light: 0.025, dark: 0.025)
    static let activeOpacity = (light: 0.43, dark: 0.43)
    static let cushionHue = (light: 0.07, dark: 0.10)
    static let lightFrost: UInt32 = 0xFFFFFF
    static let darkFrost: UInt32 = 0x10141D
    static let primaryInk = Theme.adaptive("SidebarPrimaryInk", light: 0x141822, dark: 0xFFFFFF)
    static let secondaryInk = Theme.adaptive("SidebarSecondaryInk", light: 0x2A3446, dark: 0xE8EFFA)
    static let bloomStart: CGFloat = 8
    static let bloomEnd: CGFloat = 230
    static let sheenEnd = UnitPoint(x: 0.5, y: 0.22)
    static let selectionRim: CGFloat = 1
    static let iconHairline: CGFloat = 0.5
    static let cushionInset: CGFloat = 2.5

    let backingOpacity: Double
    let guardOpacity: Double
    let bloomOpacity: Double
    let sheenOpacity: Double
    let selectionOpacity: Double

    var sheen: Color { .white.opacity(sheenOpacity) }
    var ink: Color { Theme.hex(tokens.ink) }
    var fill: Color { Theme.hex(opaque ? tokens.opaqueActive : tokens.active).opacity(selectionOpacity) }
    var rimTop: Color { dark ? Theme.hex(tokens.rim).opacity(0.38) : .white.opacity(0.60) }
    var rimBottom: Color { Theme.hex(tokens.rim).opacity(dark ? 0.14 : 0.24) }
    var glow: Color { Theme.hex(dark ? tokens.bloom : tokens.rim).opacity(dark ? 0.13 : 0.09) }
    var iconEdge: Color { dark ? .white.opacity(0.20) : .black.opacity(0.14) }

    func v3ActiveInk(mode: OrivMacV3.AppearanceMode) -> Color {
        if mode == .private || mode == .black || isGraphite {
            return OrivMacV3.Sidebar.activeInk(mode)
        }
        return ink
    }

    func cushion(light: Bool) -> Color {
        Self.color(Self.cushion(light: light, bloom: tokens.bloom))
    }

    func selectionGlow<Content: View>(_ content: Content) -> some View {
        content.shadow(color: glow, radius: 4, y: 1)
    }

    init(color: SidebarColor = .graphite, profile: ProfileColor? = nil, level: SidebarGlassOpacity = .balanced,
         custom: UInt32? = nil, environment: EnvironmentValues, overlay: Bool = false) {
        let black = environment.browserTheme.isT3Code
        let dark = black || environment.colorScheme == .dark
        let increased = environment.sidebarContrast == .increased
        let opaque = environment.sidebarNeedsOpaqueChrome || level == .solid
        let tokens = Theme.SidebarChromaticTokens.resolve(color, profile: profile, dark: dark, black: black, custom: custom)
        let effective = color.effective(profileColor: profile, isT3Code: black)
        self.tokens = tokens
        self.isGraphite = black || effective == .graphite || (effective == .profile && profile == nil)
            || (effective == .custom && custom == nil)
        self.level = level
        self.dark = dark
        self.black = black
        self.increased = increased
        self.opaque = opaque

        let backingOpacity: Double
        switch level {
        case .balanced: backingOpacity = black ? Self.blackBacking.balanced : dark ? Self.balancedBacking.dark : Self.balancedBacking.light
        case .high: backingOpacity = black ? Self.blackBacking.high : Self.highBacking
        case .solid: backingOpacity = 1
        }
        let guardOpacity = black ? Self.blackGuard : dark ? Self.balancedGuard.dark : Self.balancedGuard.light
        let bloomOpacity = black ? 0 : dark ? Self.satinBloom.dark : Self.satinBloom.light
        let sheenOpacity = black ? 0 : dark ? Self.satinSheen.dark : Self.satinSheen.light
        let selectionOpacity = opaque ? 1 : dark ? Self.activeOpacity.dark : Self.activeOpacity.light
        self.backingOpacity = backingOpacity
        self.guardOpacity = guardOpacity
        self.bloomOpacity = bloomOpacity
        self.sheenOpacity = sheenOpacity
        self.selectionOpacity = selectionOpacity

        // The renderer can't inspect live Liquid Glass behind a row. Bound the
        // backing from the layers' minimum and maximum channel contributions.
        let quiet: SIMD3<Double>
        let bright: SIMD3<Double>
        if overlay {
            let surface = environment.browserTheme.surface.resolve(in: environment)
            quiet = SIMD3(Double(surface.red), Double(surface.green), Double(surface.blue))
            bright = quiet
        } else {
            let top = Self.rgb(tokens.top), bottom = Self.rgb(tokens.bottom)
            let lower = pointwiseMin(top, bottom), upper = pointwiseMax(top, bottom)
            if opaque {
                quiet = lower
                bright = upper
            } else {
                let white = SIMD3(repeating: 1.0)
                let guardRGB = Self.rgb(tokens.guardColor)
                let darkest = Self.blend(lower, over: guardRGB * guardOpacity, opacity: backingOpacity)
                let lightest = Self.blend(upper, over: Self.blend(guardRGB, over: white, opacity: guardOpacity),
                                          opacity: backingOpacity)
                let bloom = Self.rgb(tokens.bloom)
                quiet = pointwiseMin(darkest, Self.blend(bloom, over: darkest, opacity: bloomOpacity))
                let bloomed = pointwiseMax(lightest, Self.blend(bloom, over: lightest, opacity: bloomOpacity))
                bright = Self.blend(white, over: bloomed, opacity: sheenOpacity)
            }
        }
        let lightCushion = Self.luminance(Self.cushion(light: true, bloom: tokens.bloom))
        let darkCushion = Self.luminance(Self.cushion(light: false, bloom: tokens.bloom))
        func iconBacking(_ first: SIMD3<Double>, _ second: SIMD3<Double>) -> FaviconBacking {
            let a = Self.luminance(first), b = Self.luminance(second)
            return FaviconBacking(luminance: min(a, b)...max(a, b), lightCushion: lightCushion, darkCushion: darkCushion)
        }
        panel = iconBacking(quiet, bright)
        if opaque || black {
            let hover = environment.browserTheme.sidebar.hover.resolve(in: environment)
            let rgb = SIMD3(Double(hover.red), Double(hover.green), Double(hover.blue))
            hoveredPanel = iconBacking(rgb, rgb)
        } else {
            hoveredPanel = iconBacking(Theme.SidebarTone.hover.blend(over: quiet, dark: dark),
                                       Theme.SidebarTone.hover.blend(over: bright, dark: dark))
        }
        let active = Self.rgb(opaque ? tokens.opaqueActive : tokens.active)
        activePanel = iconBacking(Self.blend(active, over: quiet, opacity: selectionOpacity),
                                  Self.blend(active, over: bright, opacity: selectionOpacity))
    }

    fileprivate static func blend(_ front: SIMD3<Double>, over back: SIMD3<Double>, opacity: Double) -> SIMD3<Double> {
        front * opacity + back * (1 - opacity)
    }

    private static func rgb(_ hex: UInt32) -> SIMD3<Double> {
        SIMD3(Double((hex >> 16) & 255), Double((hex >> 8) & 255), Double(hex & 255)) / 255
    }

    private static func color(_ rgb: SIMD3<Double>) -> Color {
        Color(.sRGB, red: rgb.x, green: rgb.y, blue: rgb.z)
    }

    private static func luminance(_ rgb: SIMD3<Double>) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.x) + 0.7152 * linear(rgb.y) + 0.0722 * linear(rgb.z)
    }

    private static func cushion(light: Bool, bloom: UInt32) -> SIMD3<Double> {
        blend(rgb(bloom), over: rgb(light ? lightFrost : darkFrost), opacity: light ? cushionHue.light : cushionHue.dark)
    }
}

extension EnvironmentValues {
    @Entry var sidebarChromaticStyle: SidebarChromaticStyle? = nil
    @Entry var sidebarRowHovered = false

    var sidebarStyle: SidebarChromaticStyle { sidebarChromaticStyle ?? SidebarChromaticStyle(environment: self) }
}
#endif

private struct BrowserThemeKey: EnvironmentKey { static let defaultValue: Theme = .graphite }
extension EnvironmentValues {
    var browserTheme: Theme {
        get { self[BrowserThemeKey.self] }
        set { self[BrowserThemeKey.self] = newValue }
    }
}

private struct BrowserAppearanceModifier: ViewModifier {
    let appearance: BrowserAppearance
    var followsPage = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        let theme = appearance.theme.respecting(contrast)
        content.environment(\.browserTheme, theme)
            .preferredColorScheme(followsPage ? nil : appearance.colorScheme)
            .tint(theme.accent)
            #if os(iOS)
            .background(theme.canvas)
            #endif
            .transaction { transaction in
                if reduceMotion { transaction.animation = nil; transaction.disablesAnimations = true }
            }
            #if os(iOS)
            .toolbarBackground(theme.chrome, for: .navigationBar, .tabBar)
            .toolbarBackground((theme.isT3Code || reduceTransparency) ? .visible : .automatic, for: .navigationBar, .tabBar)
            #endif
    }
}

/// Row titles stay on one line at standard sizes and may wrap to two at accessibility text sizes.
private struct RowTitleLines: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    func body(content: Content) -> some View { content.lineLimit(size.isAccessibilitySize ? 2 : 1) }
}

extension View {
    func rowTitleLines() -> some View { modifier(RowTitleLines()) }

    func browserAppearance(_ appearance: BrowserAppearance, followsPage: Bool = false) -> some View {
        modifier(BrowserAppearanceModifier(appearance: appearance, followsPage: followsPage))
    }
}

/// Both settings screens render their samples from the same palette as the live browser.
struct AppearancePreview: View {
    let choice: BrowserAppearance
    @Environment(\.colorScheme) private var systemScheme
    var body: some View {
        Group {
            if choice == .system {
                // Half light, half dark, so it doesn't look like the one in use now.
                preview(.light).overlay {
                    preview(.dark).mask { HStack(spacing: 0) { Color.clear; Color.black } }
                }
            } else {
                preview(choice)
            }
        }.accessibilityHidden(true)
    }
    private func preview(_ choice: BrowserAppearance) -> some View {
        PreviewContent().environment(\.browserTheme, choice.theme)
            .environment(\.colorScheme, choice.colorScheme ?? systemScheme)
    }
    private struct PreviewContent: View {
        @Environment(\.browserTheme) private var theme
        var body: some View {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Circle().fill(theme.accent).frame(width: 8, height: 8)
                    RoundedRectangle(cornerRadius: 2).fill(theme.secondaryText.opacity(0.5)).frame(height: 4)
                    RoundedRectangle(cornerRadius: 2).fill(theme.secondaryText.opacity(0.3)).frame(height: 4)
                    Spacer()
                }.padding(OrivSpacing.small).frame(width: 36).background(theme.canvas)
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    Capsule().fill(theme.field).frame(height: 8)
                    RoundedRectangle(cornerRadius: 2).fill(theme.accent).frame(width: 32, height: 5)
                    RoundedRectangle(cornerRadius: 2).fill(theme.secondaryText.opacity(0.4)).frame(height: 3)
                    Spacer()
                }.padding(OrivSpacing.small).frame(maxWidth: .infinity)
            }.frame(height: 78).background(theme.page).clipShape(.rect(cornerRadius: OrivRadius.control))
                .overlay { RoundedRectangle(cornerRadius: OrivRadius.control).strokeBorder(theme.separator, lineWidth: 1) }
        }
    }
}

/// Site-owned favicons, with a local monogram while unavailable.
#if os(macOS)
extension EnvironmentValues {
    @Entry var sidebarDefersIconHydration: ((URL) -> Bool)? = nil
}
#endif

struct SiteIdentity: View {
    @Environment(\.siteIcons) private var icons
    @Environment(\.browserTheme) private var theme
    var url: URL?
    var size: CGFloat = 32
    var isPrivate = false
    var isSelected = false
    var sidebarIcon = false
    var showsSidebarPrivateBadge = false
    /// Off leaves the space empty until the site's own icon is known.
    var showsFallback = true
    var cachedOnly = false
    var previewIcons: [String: SiteIcon]? = nil
    var sidebarSelectedInk: Color? = nil
    #if os(macOS)
    var sidebarMode: OrivMacV3.AppearanceMode? = nil
    var sidebarStyle: SidebarChromaticStyle? = nil
    @Environment(\.self) private var environment

    private var resolvedSidebarMode: OrivMacV3.AppearanceMode {
        sidebarMode ?? OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: environment.colorScheme,
                                                        isPrivateWindow: environment.v3AppearanceMode == .private)
    }

    @ViewBuilder private func sidebarArtwork(_ icon: SiteIcon) -> some View {
        let style = sidebarStyle ?? environment.sidebarStyle
        let mode = resolvedSidebarMode
        let backing = isSelected ? style.activePanel : environment.sidebarRowHovered ? style.hoveredPanel : style.panel
        let image = Image(decorative: icon.image, scale: 2).resizable()
        let cornerRadius = min(OrivMacV3.Radius.sidebarFavicon, size * 0.28)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        switch icon.treatment(on: backing) {
        case .fullBleed(let hairline):
            image.scaledToFit().clipShape(shape).overlay {
                if hairline { shape.strokeBorder(style.iconEdge, lineWidth: SidebarChromaticStyle.iconHairline) }
            }
        case .bare:
            image.scaledToFit()
        case .ink:
            image.renderingMode(.template).scaledToFit()
                .foregroundStyle(sidebarSelectedInk ?? (isSelected ? style.v3ActiveInk(mode: mode) : OrivMacV3.Ink.primary(mode)))
        case .cushion(let light):
            image.scaledToFit().padding(SidebarChromaticStyle.cushionInset)
                .background(style.cushion(light: light), in: shape)
                .overlay { shape.strokeBorder(style.iconEdge, lineWidth: SidebarChromaticStyle.iconHairline) }
        }
    }
    #endif

    @ViewBuilder private func favicon(_ icon: SiteIcon) -> some View {
        #if os(macOS)
        if sidebarIcon {
            sidebarArtwork(icon)
        } else {
            platedArtwork(icon)
        }
        #else
        platedArtwork(icon)
        #endif
    }

    private func platedArtwork(_ icon: SiteIcon) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27).fill(theme.field)
            RoundedRectangle(cornerRadius: size * 0.2).fill(theme.iconPlate).padding(1)
            Image(decorative: icon.image, scale: 2).resizable().scaledToFit().padding(size * 0.12)
        }
    }

    /// The site's own name (apple in developer.apple.com), not a subdomain such as en. or www.
    private var host: String {
        SiteMonogram.label(for: url?.host()) ?? ""
    }
    private var symbol: String? {
        if isPrivate { return "eyeglasses" }
        if url == nil && sidebarIcon { return "magnifyingglass" }
        if url == nil || host.isEmpty { return "globe" }
        if host.first?.isLetter != true { return "globe" }
        return nil
    }
    private var icon: SiteIcon? {
        if let previewIcons {
            guard let url, let key = SiteIconStore.key(url, isPrivate: isPrivate) else { return nil }
            return previewIcons[key]
        }
        return icons?.icon(for: url, isPrivate: isPrivate)
    }

    @ViewBuilder private var fallbackBadge: some View {
        #if os(macOS)
        if sidebarIcon {
            let mode = resolvedSidebarMode
            let opaque = sidebarStyle?.opaque ?? environment.sidebarNeedsOpaqueChrome
            RoundedRectangle(cornerRadius: min(OrivMacV3.Radius.sidebarFavicon, size * 0.28), style: .continuous)
                .fill(OrivMacV3.Sidebar.faviconFallbackBg(mode, selected: isSelected, solid: opaque))
        } else {
            RoundedRectangle(cornerRadius: size * 0.27).fill(theme.field)
        }
        #else
        RoundedRectangle(cornerRadius: size * 0.27).fill(theme.field)
        #endif
    }

    private var fallbackForeground: Color {
        #if os(macOS)
        if sidebarIcon {
            let mode = resolvedSidebarMode
            if isPrivate {
                let increased = sidebarStyle?.increased ?? (environment.sidebarContrast == .increased)
                return OrivMacV3.Semantic.privateAccent(mode, increasedContrast: increased)
            }
            return sidebarSelectedInk ?? OrivMacV3.Sidebar.faviconFallbackInk(mode, selected: isSelected)
        }
        #endif
        return isPrivate ? theme.privateAccent : (sidebarSelectedInk ?? (isSelected ? theme.text : theme.secondaryText))
    }

    var body: some View {
        let artwork = icon
        return ZStack {
            if let icon = artwork {
                favicon(icon)
            } else if !showsFallback {
                Color.clear
            } else if let symbol {
                fallbackBadge
                Image(systemName: symbol).font(.system(size: size * 0.44, weight: .medium))
            } else {
                fallbackBadge
                Text(String(host.prefix(1)).uppercased())
                    #if os(macOS)
                    .font(.system(size: size * 0.48, weight: .semibold, design: .rounded))
                    #else
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    // Decorative identity stays within its icon; readable row text scales separately.
                    .dynamicTypeSize(.large)
                    #endif
            }
        }
        .foregroundStyle(fallbackForeground)
        .frame(width: size, height: size)
        #if os(macOS)
        .overlay(alignment: .topTrailing) {
            if sidebarIcon && showsSidebarPrivateBadge && isPrivate && artwork != nil {
                Image(systemName: "eyeglasses").resizable().scaledToFit()
                    .padding(OrivSpacing.xxs)
                    .frame(width: OrivLayout.sidebarBadgeSize, height: OrivLayout.sidebarBadgeSize)
                    .foregroundStyle(theme.sidebarPrivateAccent)
                    .background(theme.surface, in: Circle())
                    .accessibilityHidden(true)
            }
        }
        #endif
        .task(id: "\(url?.absoluteString ?? "")-\(isPrivate)-\((!sidebarIcon && !cachedOnly && url.flatMap { icons?.document?($0, isPrivate) } != nil))") {
            // Sidebar and start-page tiles are cache-only. The
            // session's completed-document path discovers icons. Sleeping
            // regular rows may hydrate their own profile's disk cache only.
            if let url, previewIcons == nil {
                if sidebarIcon || cachedOnly {
                    #if os(macOS)
                    if sidebarIcon && !isPrivate && environment.sidebarDefersIconHydration?(url) == true { return }
                    #endif
                    if !isPrivate { await icons?.loadCached(url) }
                } else { await icons?.load(url, isPrivate: isPrivate) }
            }
        }
        .accessibilityHidden(true)
    }
}

extension View {
    /// Shared list and form backdrop for app-owned rows.
    func orivListStyle(_ theme: Theme) -> some View {
        scrollContentBackground(.hidden).background(theme.surface)
    }
}

/// The address line under a row's title (see `URLDisplay`). Pass the list's context so rows
/// with the same title gain just enough path or query to be told apart.
func secondaryLine(title: String, url: URL?, in context: URLDisplay.Context? = nil) -> String? {
    if let context { return context.secondaryLine(title: title, url: url) }
    return URLDisplay.secondaryLine(title: title, url: url)
}

#if os(macOS)
/// Design v3 token system and Liquid Glass recipes for macOS 26.
/// Existing `Theme`, `OrivSpacing`, `OrivRadius`, `OrivType`, `OrivLayout`,
/// `OrivMotion`, `OrivElevation`, and `OrivMaterial` symbols stay untouched so
/// iPhone and unmodified Mac views keep compiling without change.
enum OrivMacV3 {
    enum AppearanceMode: String, CaseIterable {
        case light, dark, black, `private`

        static func resolve(theme: Theme, colorScheme: ColorScheme, isPrivateWindow: Bool = false) -> Self {
            if isPrivateWindow { return .private }
            if theme.isT3Code { return .black }
            return colorScheme == .dark ? .dark : .light
        }

        var isDark: Bool { self != .light }
    }

    struct ShadowSpec: Equatable {
        let color: Color
        let radius: CGFloat
        let x: CGFloat
        let y: CGFloat

        init(color: Color, radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) {
            self.color = color
            self.radius = radius
            self.x = x
            self.y = y
        }
    }

    struct DualShadow: Equatable {
        let primary: ShadowSpec?
        let secondary: ShadowSpec?

        static let none = DualShadow(primary: nil, secondary: nil)

        init(primary: ShadowSpec?, secondary: ShadowSpec? = nil) {
            self.primary = primary
            self.secondary = secondary
        }
    }

    struct RadialGlow: Equatable {
        let hex: UInt32
        let opacity: Double
        let center: UnitPoint
        let radiusFraction: CGFloat

        var color: Color { Theme.hex(hex).opacity(opacity) }
    }

    /// Dual-path Liquid Glass recipe per §6.3:
    /// - Live glass: `.glassEffect` with `tintOpacity <= 0.35` plus optional guard `<= 0.20`.
    /// - Solid fallback: opaque color/gradient matching the mock appearance composited over its backdrop.
    struct GlassRecipe: Equatable {
        let tintHex: UInt32
        let tintOpacity: Double
        let guardHex: UInt32?
        let guardOpacity: Double
        let solidTopHex: UInt32
        let solidBottomHex: UInt32
        let interactive: Bool
        let clearGlass: Bool
        let borderColor: Color
        let borderWidth: CGFloat
        let specularTop: Color?
        let increasedBorderColor: Color

        init(tintHex: UInt32, tintOpacity: Double,
             guardHex: UInt32? = nil, guardOpacity: Double = 0,
             solidTopHex: UInt32, solidBottomHex: UInt32? = nil,
             interactive: Bool = false, clearGlass: Bool = false,
             borderColor: Color, borderWidth: CGFloat = OrivOutline.hairline,
             specularTop: Color? = nil, increasedBorderColor: Color) {
            self.tintHex = tintHex
            self.tintOpacity = tintOpacity
            self.guardHex = guardHex
            self.guardOpacity = guardOpacity
            self.solidTopHex = solidTopHex
            self.solidBottomHex = solidBottomHex ?? solidTopHex
            self.interactive = interactive
            self.clearGlass = clearGlass
            self.borderColor = borderColor
            self.borderWidth = borderWidth
            self.specularTop = specularTop
            self.increasedBorderColor = increasedBorderColor
        }

        /// This recipe with its tint and guard opacities moved `amount` (0 to 1) toward `other`'s.
        /// Colors, borders and ink stay this recipe's, so blending from High toward Balanced never
        /// drops below Balanced contrast.
        func blendingOpacity(toward other: GlassRecipe, amount: Double) -> GlassRecipe {
            let t = min(1, max(0, amount))
            return GlassRecipe(tintHex: tintHex, tintOpacity: tintOpacity + (other.tintOpacity - tintOpacity) * t,
                               guardHex: guardHex, guardOpacity: guardOpacity + (other.guardOpacity - guardOpacity) * t,
                               solidTopHex: solidTopHex, solidBottomHex: solidBottomHex,
                               interactive: interactive, clearGlass: clearGlass,
                               borderColor: borderColor, borderWidth: borderWidth,
                               specularTop: specularTop, increasedBorderColor: increasedBorderColor)
        }

        var tintColor: Color { Theme.hex(tintHex) }
        var guardColor: Color? { guardHex.map(Theme.hex) }
        var solidColor: Color { Theme.hex(solidTopHex) }
        var solidGradient: LinearGradient {
            LinearGradient(colors: [Theme.hex(solidTopHex), Theme.hex(solidBottomHex)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    /// Shared opacity/compositing check matching `BrowserGlass` and `MacSidebarGlass`.
    @MainActor static func usesOpaqueSurface(theme: Theme, reduceTransparency: Bool, captureReduceTransparency: Bool,
                                             contrast: ColorSchemeContrast, forceSolid: Bool = false) -> Bool {
        reduceTransparency || captureReduceTransparency || contrast == .increased
            || theme.isT3Code || BackgroundUIMode.isEnabled || forceSolid
    }

    /// True semicircular stadium path stroked cleanly without SwiftUI's macOS 26
    /// `Capsule().strokeBorder` vertical-tangent artifact at line widths >= 1.5 pt.
    struct CapsuleBorder: View {
        let color: Color
        let lineWidth: CGFloat
        var inset: CGFloat = 0

        var body: some View {
            GeometryReader { proxy in
                let totalInset = inset + lineWidth / 2
                let rect = CGRect(origin: .zero, size: proxy.size).insetBy(dx: totalInset, dy: totalInset)
                if rect.width > 0, rect.height > 0 {
                    let radius = min(rect.width, rect.height) / 2
                    Path { path in
                        path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius), style: .circular)
                    }
                    .stroke(color, lineWidth: lineWidth)
                }
            }
            .allowsHitTesting(false)
        }
    }

    struct CapsuleSpecular: View {
        let color: Color

        var body: some View {
            GeometryReader { proxy in
                let totalInset = OrivOutline.hairline + 0.5
                let rect = CGRect(origin: .zero, size: proxy.size).insetBy(dx: totalInset, dy: totalInset)
                if rect.width > 0, rect.height > 0 {
                    let radius = min(rect.width, rect.height) / 2
                    Path { path in
                        path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius), style: .circular)
                    }
                    .stroke(
                        LinearGradient(colors: [color, .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.12)),
                        lineWidth: 1
                    )
                }
            }
            .allowsHitTesting(false)
        }
    }

    struct GlassModifier<S: InsettableShape>: ViewModifier {
        let recipe: GlassRecipe
        let shape: S
        var forceSolid = false

        @Environment(\.browserTheme) private var theme
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Environment(\.colorSchemeContrast) private var systemContrast
        @Environment(\.chromeContrastOverride) private var captureContrast
        @Environment(\.chromeReduceTransparencyOverride) private var captureReduceTransparency

        func body(content: Content) -> some View {
            let contrast = captureContrast ?? systemContrast
            let opaque = OrivMacV3.usesOpaqueSurface(
                theme: theme,
                reduceTransparency: reduceTransparency,
                captureReduceTransparency: captureReduceTransparency,
                contrast: contrast,
                forceSolid: forceSolid
            )
            let increased = contrast == .increased
            if opaque {
                content
                    .background(recipe.solidGradient, in: shape)
                    .overlay {
                        if !increased, let specular = recipe.specularTop {
                            if S.self == Capsule.self {
                                CapsuleSpecular(color: specular)
                            } else {
                                shape.inset(by: OrivOutline.hairline)
                                    .stroke(
                                        LinearGradient(colors: [specular, .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.12)),
                                        lineWidth: 1
                                    )
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                    .overlay {
                        borderOverlay(color: increased ? recipe.increasedBorderColor : recipe.borderColor,
                                      lineWidth: increased ? OrivOutline.enhanced : recipe.borderWidth)
                    }
            } else {
                liveGlass(content, increased: increased)
            }
        }

        @ViewBuilder private func borderOverlay(color: Color, lineWidth: CGFloat) -> some View {
            if S.self == Capsule.self {
                CapsuleBorder(color: color, lineWidth: lineWidth)
            } else {
                shape.strokeBorder(color, lineWidth: lineWidth)
                    .allowsHitTesting(false)
            }
        }

        @ViewBuilder private func liveGlass(_ content: Content, increased: Bool) -> some View {
            let base = content.background {
                if let guardColor = recipe.guardColor, recipe.guardOpacity > 0 {
                    shape.fill(guardColor.opacity(recipe.guardOpacity)).allowsHitTesting(false)
                }
            }
            if recipe.clearGlass {
                base.glassEffect(.clear, in: shape)
                    .overlay {
                        borderOverlay(color: recipe.borderColor, lineWidth: recipe.borderWidth)
                    }
            } else if recipe.interactive {
                base.glassEffect(.regular.interactive().tint(recipe.tintColor.opacity(recipe.tintOpacity)), in: shape)
                    .overlay {
                        borderOverlay(color: recipe.borderColor, lineWidth: recipe.borderWidth)
                    }
            } else {
                base.glassEffect(.regular.tint(recipe.tintColor.opacity(recipe.tintOpacity)), in: shape)
                    .overlay {
                        borderOverlay(color: recipe.borderColor, lineWidth: recipe.borderWidth)
                    }
            }
        }
    }

    struct DualShadowModifier: ViewModifier {
        let shadow: DualShadow
        @Environment(\.colorSchemeContrast) private var systemContrast
        @Environment(\.chromeContrastOverride) private var captureContrast

        func body(content: Content) -> some View {
            let increased = (captureContrast ?? systemContrast) == .increased
            let primary = increased ? nil : shadow.primary
            let secondary = increased ? nil : shadow.secondary
            content
                .shadow(color: primary?.color ?? .clear, radius: primary?.radius ?? 0, x: primary?.x ?? 0, y: primary?.y ?? 0)
                .shadow(color: secondary?.color ?? .clear, radius: secondary?.radius ?? 0, x: secondary?.x ?? 0, y: secondary?.y ?? 0)
        }
    }

    static func blendHex(_ front: UInt32, over back: UInt32, opacity: Double) -> UInt32 {
        let fr = Double((front >> 16) & 0xFF), fg = Double((front >> 8) & 0xFF), fb = Double(front & 0xFF)
        let br = Double((back >> 16) & 0xFF), bg = Double((back >> 8) & 0xFF), bb = Double(back & 0xFF)
        let r = UInt32((fr * opacity + br * (1 - opacity)).rounded()) & 0xFF
        let g = UInt32((fg * opacity + bg * (1 - opacity)).rounded()) & 0xFF
        let b = UInt32((fb * opacity + bb * (1 - opacity)).rounded()) & 0xFF
        return (r << 16) | (g << 8) | b
    }

    static func rgba(_ hex: UInt32, _ opacity: Double) -> Color {
        Theme.hex(hex).opacity(opacity)
    }

    // MARK: - 2.1 Window Backdrop
    enum Backdrop {
        static let lightStops: [UInt32] = [0xDDE6F5, 0xE7EBF3, 0xE1E7F0]
        static let darkStops: [UInt32] = [0x111521, 0x151822, 0x0F121B]
        static let privateStops: [UInt32] = [0x160F24, 0x120D1D, 0x0E0A16]

        static let lightBase = LinearGradient(
            stops: [
                .init(color: Theme.hex(0xDDE6F5), location: 0),
                .init(color: Theme.hex(0xE7EBF3), location: 0.48),
                .init(color: Theme.hex(0xE1E7F0), location: 1),
            ],
            startPoint: UnitPoint(x: 0.29, y: 0),
            endPoint: UnitPoint(x: 0.71, y: 1)
        )
        static let lightAmbient: [RadialGlow] = [
            RadialGlow(hex: 0xA8CEFF, opacity: 0.92, center: UnitPoint(x: 0.14, y: 0.12), radiusFraction: 0.48),
            RadialGlow(hex: 0xD4C6FA, opacity: 0.85, center: UnitPoint(x: 0.06, y: 0.86), radiusFraction: 0.44),
            RadialGlow(hex: 0xFFDEC4, opacity: 0.72, center: UnitPoint(x: 0.24, y: 0.48), radiusFraction: 0.34),
        ]

        static let startLightBaseHex: UInt32 = 0xF4F5FA
        static let startLightBase = Theme.hex(startLightBaseHex)
        static let startLightAmbient: [RadialGlow] = [
            RadialGlow(hex: 0x96BAFF, opacity: 0.48, center: UnitPoint(x: 0.22, y: 0.12), radiusFraction: 0.36),
            RadialGlow(hex: 0xFFC8AA, opacity: 0.42, center: UnitPoint(x: 0.86, y: 0.20), radiusFraction: 0.34),
            RadialGlow(hex: 0xC4AAFF, opacity: 0.34, center: UnitPoint(x: 0.62, y: 0.96), radiusFraction: 0.40),
            RadialGlow(hex: 0x96E2D6, opacity: 0.32, center: UnitPoint(x: 0.06, y: 0.92), radiusFraction: 0.34),
        ]
        static let startLightProfileMix: Double = 0.05

        static let darkBase = LinearGradient(
            stops: [
                .init(color: Theme.hex(0x111521), location: 0),
                .init(color: Theme.hex(0x151822), location: 0.50),
                .init(color: Theme.hex(0x0F121B), location: 1),
            ],
            startPoint: UnitPoint(x: 0.29, y: 0),
            endPoint: UnitPoint(x: 0.71, y: 1)
        )
        static let darkAmbient: [RadialGlow] = [
            RadialGlow(hex: 0x3E6CC6, opacity: 0.52, center: UnitPoint(x: 0.10, y: 0.16), radiusFraction: 0.62),
            RadialGlow(hex: 0x6E44B6, opacity: 0.44, center: UnitPoint(x: 0.16, y: 0.84), radiusFraction: 0.60),
            RadialGlow(hex: 0x2C8092, opacity: 0.34, center: UnitPoint(x: 0.24, y: 0.48), radiusFraction: 0.56),
        ]

        // Q7: Regular Dark start page uses cool slate-blue glows + profile bloom; purple stays Private-only.
        static let startDarkBaseHex: UInt32 = 0x111521
        static let startDarkBase = Theme.hex(startDarkBaseHex)
        static func startDarkAmbient(profileColor: ProfileColor = .ocean) -> [RadialGlow] {
            let tokens = Theme.SidebarChromaticTokens.resolve(.profile, profile: profileColor, dark: true, black: false)
            return [
                RadialGlow(hex: 0x3E6CC6, opacity: 0.38, center: UnitPoint(x: 0.20, y: 0.10), radiusFraction: 0.52),
                RadialGlow(hex: 0x2C8092, opacity: 0.30, center: UnitPoint(x: 0.86, y: 0.22), radiusFraction: 0.48),
                RadialGlow(hex: tokens.bloom, opacity: 0.22, center: UnitPoint(x: 0.60, y: 0.96), radiusFraction: 0.60),
            ]
        }

        static let blackHex: UInt32 = 0x000000
        static let black = Theme.hex(blackHex)

        static let privateBase = LinearGradient(
            stops: [
                .init(color: Theme.hex(0x160F24), location: 0),
                .init(color: Theme.hex(0x120D1D), location: 0.52),
                .init(color: Theme.hex(0x0E0A16), location: 1),
            ],
            startPoint: UnitPoint(x: 0.29, y: 0),
            endPoint: UnitPoint(x: 0.71, y: 1)
        )
        static let privateAmbient: [RadialGlow] = [
            RadialGlow(hex: 0x8B5CF6, opacity: 0.44, center: UnitPoint(x: 0.12, y: 0.14), radiusFraction: 0.64),
            RadialGlow(hex: 0xC084FC, opacity: 0.28, center: UnitPoint(x: 0.18, y: 0.88), radiusFraction: 0.62),
            RadialGlow(hex: 0x5B21B6, opacity: 0.24, center: UnitPoint(x: 0.62, y: 0.20), radiusFraction: 0.60),
        ]

        static let startPrivateBaseHex: UInt32 = 0x15101A
        static let startPrivateBase = Theme.hex(startPrivateBaseHex)
        static let startPrivateAmbient: [RadialGlow] = [
            RadialGlow(hex: 0x784EAA, opacity: 0.55, center: UnitPoint(x: 0.20, y: 0.10), radiusFraction: 0.52),
            RadialGlow(hex: 0x463C8C, opacity: 0.45, center: UnitPoint(x: 0.88, y: 0.22), radiusFraction: 0.48),
            RadialGlow(hex: 0x964696, opacity: 0.34, center: UnitPoint(x: 0.60, y: 1.00), radiusFraction: 0.60),
        ]

        static let reducedLightHex: UInt32 = 0xE7EBF3
        static let reducedDarkHex: UInt32 = 0x151822
        static let reducedPrivateHex: UInt32 = 0x120D1D
        static let reducedLight = Theme.hex(reducedLightHex)
        static let reducedDark = Theme.hex(reducedDarkHex)
        static let reducedPrivate = Theme.hex(reducedPrivateHex)

        static func reduced(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: reducedLight
            case .dark: reducedDark
            case .black: black
            case .private: reducedPrivate
            }
        }

        /// How strongly a profile's color washes over the window backdrop.
        static let tintMix = (light: 0.50, dark: 0.34)
        /// A profile color's glows replace the ambient ones at this share of their opacity.
        static let tintGlowShare = (light: 0.7, dark: 0.55)
        /// The base under a tinted Dark backdrop, without the default's blue.
        static let neutralDarkHex: UInt32 = 0x121316

        /// The colors a profile's look paints the window backdrop with.
        struct Tint: Equatable {
            let first: Theme.SidebarChromaticTokens
            let second: Theme.SidebarChromaticTokens
        }

        struct BackdropView: View {
            let mode: AppearanceMode
            var startPage = false
            var profileColor: ProfileColor = .mulberry
            var reduced = false
            /// Paints the backdrop in a profile's color, or keeps the default when nil.
            var tint: Tint? = nil

            var body: some View {
                GeometryReader { proxy in
                    let maxDim = max(proxy.size.width, proxy.size.height)
                    let tint = mode == .light || mode == .dark ? self.tint : nil
                    let mix = mode == .dark ? Backdrop.tintMix.dark : Backdrop.tintMix.light
                    ZStack {
                        if mode == .black {
                            Backdrop.black
                        } else if reduced {
                            startPage ? Card.fillStartPageSolid(mode) : Backdrop.reduced(mode)
                            if let tint {
                                LinearGradient(colors: [Theme.hex(tint.first.top), Theme.hex(tint.second.bottom)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
                                    .opacity(mix)
                            }
                        } else if let tint {
                            if mode == .dark { Theme.hex(Backdrop.neutralDarkHex) } else { baseLayer }
                            LinearGradient(colors: [Theme.hex(tint.first.top), Theme.hex(tint.second.bottom)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                                .opacity(mix)
                            let share = mode == .dark ? Backdrop.tintGlowShare.dark : Backdrop.tintGlowShare.light
                            ForEach(Array(glows.enumerated()), id: \.offset) { _, glow in
                                // Each glow takes the color of the corner it sits nearest.
                                let first = glow.center.x + glow.center.y < 1
                                let color = Theme.hex(first ? tint.first.bloom : tint.second.bloom)
                                    .opacity(glow.opacity * share)
                                RadialGradient(colors: [color, color.opacity(0)], center: glow.center, startRadius: 0,
                                               endRadius: max(1, maxDim * glow.radiusFraction))
                            }
                        } else {
                            baseLayer
                            ForEach(Array(glows.enumerated()), id: \.offset) { _, glow in
                                RadialGradient(
                                    colors: [glow.color, glow.color.opacity(0)],
                                    center: glow.center,
                                    startRadius: 0,
                                    endRadius: max(1, maxDim * glow.radiusFraction)
                                )
                            }
                            if startPage && mode == .light {
                                let profileTokens = Theme.SidebarChromaticTokens.resolve(.profile, profile: profileColor, dark: false, black: false)
                                RadialGradient(
                                    colors: [Theme.hex(profileTokens.bloom).opacity(Backdrop.startLightProfileMix), .clear],
                                    center: UnitPoint(x: 0.50, y: 0.25),
                                    startRadius: 0,
                                    endRadius: max(1, maxDim * 0.45)
                                )
                            }
                        }
                    }
                }
            }

            @ViewBuilder private var baseLayer: some View {
                switch (mode, startPage) {
                case (.light, false): Backdrop.lightBase
                case (.light, true): Backdrop.startLightBase
                case (.dark, false): Backdrop.darkBase
                case (.dark, true): Backdrop.startDarkBase
                case (.black, _): Backdrop.black
                case (.private, false): Backdrop.privateBase
                case (.private, true): Backdrop.startPrivateBase
                }
            }

            private var glows: [RadialGlow] {
                switch (mode, startPage) {
                case (.light, false): Backdrop.lightAmbient
                case (.light, true): Backdrop.startLightAmbient
                case (.dark, false): Backdrop.darkAmbient
                case (.dark, true): Backdrop.startDarkAmbient(profileColor: profileColor)
                case (.black, _): []
                case (.private, false): Backdrop.privateAmbient
                case (.private, true): Backdrop.startPrivateAmbient
                }
            }
        }
    }

    // MARK: - 2.2 Inset Page Card
    enum Card {
        static let fillLightHex: UInt32 = 0xFBFBF9
        static let fillDarkHex: UInt32 = 0x17181C
        static let fillBlackHex: UInt32 = 0x0A0A0A
        static let fillPrivateHex: UInt32 = 0x120D1A
        static let fillPrivateTopHex: UInt32 = 0x161020

        static let fillLight = Theme.hex(fillLightHex)
        static let fillDark = Theme.hex(fillDarkHex)
        static let fillBlack = Theme.hex(fillBlackHex)
        static let fillPrivate = Theme.hex(fillPrivateHex)
        static let fillPrivateGradient = LinearGradient(
            colors: [Theme.hex(fillPrivateTopHex), Theme.hex(fillPrivateHex)],
            startPoint: .top, endPoint: .bottom
        )
        static let fillStartPage: Color = .clear

        static let startSolidLightHex: UInt32 = 0xF4F5FA
        static let startSolidDarkHex: UInt32 = 0x151822
        static let startSolidBlackHex: UInt32 = 0x000000
        static let startSolidPrivateHex: UInt32 = 0x15101A

        static func fill(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: fillLight
            case .dark: fillDark
            case .black: fillBlack
            case .private: fillPrivate
            }
        }

        static func fillStartPageSolid(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: Theme.hex(startSolidLightHex)
            case .dark: Theme.hex(startSolidDarkHex)
            case .black: Theme.hex(startSolidBlackHex)
            case .private: Theme.hex(startSolidPrivateHex)
            }
        }

        static let rimLight = rgba(0x0F172A, 0.085)
        static let rimDark = rgba(0xFFFFFF, 0.085)
        static let rimBlack = rgba(0xFFFFFF, 0.12)
        static let rimPrivate = rgba(0xD8B4FE, 0.14)

        static func rim(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return rimIncreasedContrast(mode) }
            switch mode {
            case .light: return rimLight
            case .dark: return rimDark
            case .black: return rimBlack
            case .private: return rimPrivate
            }
        }

        static let rimICLightHex: UInt32 = 0x646469
        static let rimICDarkHex: UInt32 = 0xA3A3A9
        static let rimICBlackHex: UInt32 = 0x818181
        static let rimICPrivateHex: UInt32 = 0xD8B4FE

        static func rimIncreasedContrast(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: Theme.hex(rimICLightHex)
            case .dark: Theme.hex(rimICDarkHex)
            case .black: Theme.hex(rimICBlackHex)
            case .private: Theme.hex(rimICPrivateHex)
            }
        }

        static let shadowLight = DualShadow(
            primary: ShadowSpec(color: rgba(0x0F172A, 0.06), radius: 12, y: 2),
            secondary: ShadowSpec(color: rgba(0x0F172A, 0.04), radius: 2, y: 0.5)
        )
        static let shadowDark = DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.42), radius: 24, y: 6))
        static let shadowBlack = DualShadow.none
        static let shadowPrivate = DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.48), radius: 26, y: 6))

        static func shadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light: shadowLight
            case .dark: shadowDark
            case .black: shadowBlack
            case .private: shadowPrivate
            }
        }

        static func elevation(_ mode: AppearanceMode) -> DualShadow { shadow(mode) }
    }

    // MARK: - 2.3 Sidebar Glass Tint, Contrast Guard, and Controls
    enum Sidebar {
        // §6.3 live-glass bounds: tint <= 0.35, guard <= 0.20 (tuned per tint for WCAG >= 4.5:1 over v3 backdrops).
        static let v3TintOpacity = (balanced: 0.30, high: 0.35)
        static let v3HighGuardOpacity: Double = 0.20
        static let v3ChromaticSolidMix: Double = 0.65
        /// A custom color's balanced guard: the strongest any preset needs in that mode.
        static func v3CustomGuard(dark: Bool) -> Double {
            v3BalancedGuardByTint.filter { $0.key.hasSuffix(dark ? "Dark" : "Light") }.values.max() ?? v3HighGuardOpacity
        }

        // Balanced per-tint guards (0.00 where raw glass already clears 4.5:1 over all backdrop stops & glows).
        static let v3BalancedGuardByTint: [String: Double] = [
            "graphiteLight": 0.00, "graphiteDark": 0.00,
            "amberLight": 0.00, "amberDark": 0.14,
            "butterLight": 0.00, "butterDark": 0.14,
            "fernLight": 0.00, "fernDark": 0.16,
            "lavenderLight": 0.06, "lavenderDark": 0.12,
            "mintLight": 0.00, "mintDark": 0.17,
            "mulberryLight": 0.05, "mulberryDark": 0.10,
            "oceanLight": 0.00, "oceanDark": 0.18,
            "peachLight": 0.00, "peachDark": 0.12,
            "roseLight": 0.04, "roseDark": 0.10,
            "sageLight": 0.00, "sageDark": 0.18,
            "skyLight": 0.00, "skyDark": 0.20,
            "slateLight": 0.00, "slateDark": 0.20,
            "private": 0.14, "black": 0.00,
        ]

        static let graphiteLightTint = GlassRecipe(
            tintHex: 0xF7F9FE, tintOpacity: v3TintOpacity.balanced,
            guardHex: 0xFFFFFF, guardOpacity: 0.00,
            solidTopHex: 0xF2F4FA, solidBottomHex: 0xE6EAF3,
            borderColor: border(.light), specularTop: specularTop(.light),
            increasedBorderColor: Card.rimIncreasedContrast(.light)
        )
        static let graphiteDarkTint = GlassRecipe(
            tintHex: 0x242A3A, tintOpacity: v3TintOpacity.balanced,
            guardHex: 0x0E1118, guardOpacity: 0.00,
            solidTopHex: 0x242A3A, solidBottomHex: 0x191E2A,
            borderColor: border(.dark), specularTop: specularTop(.dark),
            increasedBorderColor: Card.rimIncreasedContrast(.dark)
        )
        static let blackTint = GlassRecipe(
            tintHex: 0x0A0A0A, tintOpacity: 0.35,
            guardHex: 0x000000, guardOpacity: 0.00,
            solidTopHex: 0x0A0A0A, solidBottomHex: 0x0A0A0A,
            borderColor: border(.black), specularTop: nil,
            increasedBorderColor: Card.rimIncreasedContrast(.black)
        )
        static let privateTint = GlassRecipe(
            tintHex: 0x301C4E, tintOpacity: v3TintOpacity.balanced,
            guardHex: 0x120C1C, guardOpacity: 0.14,
            solidTopHex: 0x301C4E, solidBottomHex: 0x1E1232,
            borderColor: border(.private), specularTop: specularTop(.private),
            increasedBorderColor: Card.rimIncreasedContrast(.private)
        )

        static func chromaticSwatches(color: SidebarColor, profile: ProfileColor?, mode: AppearanceMode,
                                      level: SidebarGlassOpacity = .balanced, custom: UInt32? = nil) -> GlassRecipe {
            if mode == .black { return blackTint }
            if mode == .private {
                let tintAlpha = level == .high ? v3TintOpacity.high : v3TintOpacity.balanced
                let guardAlpha = level == .high ? v3HighGuardOpacity : (v3BalancedGuardByTint["private"] ?? 0.14)
                return GlassRecipe(
                    tintHex: 0x301C4E, tintOpacity: tintAlpha,
                    guardHex: 0x120C1C, guardOpacity: guardAlpha,
                    solidTopHex: 0x301C4E, solidBottomHex: 0x1E1232,
                    borderColor: border(.private), specularTop: specularTop(.private),
                    increasedBorderColor: Card.rimIncreasedContrast(.private)
                )
            }
            let dark = mode == .dark
            let effective = color.effective(profileColor: profile, isT3Code: false)
            let key: String
            switch effective {
            case .graphite: key = dark ? "graphiteDark" : "graphiteLight"
            case .profile:
                key = (profile?.rawValue ?? "graphite") + (dark ? "Dark" : "Light")
            case .custom:
                key = custom == nil ? (dark ? "graphiteDark" : "graphiteLight") : (dark ? "customDark" : "customLight")
            default:
                key = effective.rawValue + (dark ? "Dark" : "Light")
            }
            let tokens = Theme.SidebarChromaticTokens.resolve(color, profile: profile, dark: dark, black: false, custom: custom)
            let tintAlpha = level == .high ? v3TintOpacity.high : v3TintOpacity.balanced
            let guardAlpha = level == .high ? v3HighGuardOpacity
                : (v3BalancedGuardByTint[key] ?? (key.hasPrefix("custom") ? v3CustomGuard(dark: dark) : 0.0))
            let isGraphite = effective == .graphite || (effective == .profile && profile == nil)
                || (effective == .custom && custom == nil)
            let tintHex: UInt32 = isGraphite ? (dark ? 0x242A3A : 0xF7F9FE) : tokens.top
            // Custom colors blend over a neutral dark, so warm hues don't mix with the blue backdrop.
            let backdropHex: UInt32 = dark ? (key.hasPrefix("custom") ? Backdrop.neutralDarkHex : Backdrop.reducedDarkHex)
                : Backdrop.reducedLightHex
            let solidTop: UInt32 = isGraphite ? (dark ? 0x242A3A : 0xF2F4FA) : blendHex(tokens.top, over: backdropHex, opacity: v3ChromaticSolidMix)
            let solidBottom: UInt32 = isGraphite ? (dark ? 0x191E2A : 0xE6EAF3) : blendHex(tokens.bottom, over: backdropHex, opacity: v3ChromaticSolidMix)
            return GlassRecipe(
                tintHex: tintHex, tintOpacity: tintAlpha,
                guardHex: tokens.guardColor, guardOpacity: guardAlpha,
                solidTopHex: solidTop, solidBottomHex: solidBottom,
                borderColor: border(mode), specularTop: specularTop(mode),
                increasedBorderColor: Card.rimIncreasedContrast(mode)
            )
        }

        static func border(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(0xFFFFFF, 0.72)
            case .dark: rgba(0xFFFFFF, 0.14)
            case .black: rgba(0xFFFFFF, 0.12)
            case .private: rgba(0xD8B4FE, 0.22)
            }
        }

        static func specularTop(_ mode: AppearanceMode) -> Color? {
            switch mode {
            case .light: rgba(0xFFFFFF, 0.85)
            case .dark: rgba(0xFFFFFF, 0.18)
            case .black: nil
            case .private: rgba(0xE9D5FF, 0.24)
            }
        }

        static func shadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light:
                DualShadow(
                    primary: ShadowSpec(color: rgba(0x0F172A, 0.07), radius: 26, y: 8),
                    secondary: ShadowSpec(color: rgba(0x0F172A, 0.05), radius: 3, y: 1)
                )
            case .dark:
                DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.35), radius: 30, y: 10))
            case .black:
                .none
            case .private:
                DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.42), radius: 32, y: 10))
            }
        }

        static func elevation(_ mode: AppearanceMode) -> DualShadow { shadow(mode) }

        static func toggleFill(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(0xFFFFFF, 0.36)
            case .dark: rgba(0xFFFFFF, 0.06)
            case .black: rgba(0xFFFFFF, 0.08)
            case .private: rgba(0xD8B4FE, 0.08)
            }
        }

        static func toggleRecipe(_ mode: AppearanceMode) -> GlassRecipe {
            switch mode {
            case .light:
                GlassRecipe(tintHex: 0xFFFFFF, tintOpacity: 0.24, solidTopHex: 0xF7F8FC,
                            clearGlass: true, borderColor: rgba(0xFFFFFF, 0.78),
                            increasedBorderColor: Card.rimIncreasedContrast(.light))
            case .dark:
                GlassRecipe(tintHex: 0xFFFFFF, tintOpacity: 0.06, solidTopHex: 0x303034,
                            clearGlass: true, borderColor: rgba(0xFFFFFF, 0.14),
                            increasedBorderColor: Card.rimIncreasedContrast(.dark))
            case .black:
                GlassRecipe(tintHex: 0xFFFFFF, tintOpacity: 0.08, solidTopHex: 0x171717,
                            clearGlass: true, borderColor: rgba(0xFFFFFF, 0.12),
                            increasedBorderColor: Card.rimIncreasedContrast(.black))
            case .private:
                GlassRecipe(tintHex: 0xD8B4FE, tintOpacity: 0.08, solidTopHex: 0x3B255E,
                            clearGlass: true, borderColor: rgba(0xE9D5FF, 0.18),
                            increasedBorderColor: Card.rimIncreasedContrast(.private))
            }
        }

        static func searchFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(0xE3E7F0)
                case .dark: return Theme.hex(0x2F3545)
                case .black: return Theme.hex(0x1E1E1E)
                case .private: return Theme.hex(0x3B265B)
                }
            }
            switch mode {
            case .light: return rgba(0x141A28, 0.055)
            case .dark: return rgba(0xFFFFFF, 0.065)
            case .black: return Theme.hex(0x1E1E1E)
            case .private: return rgba(0xD8B4FE, 0.075)
            }
        }

        static func searchInnerRim(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(0x0F172A, 0.07)
            case .dark: rgba(0xFFFFFF, 0.09)
            case .black: rgba(0xFFFFFF, 0.08)
            case .private: rgba(0xE9D5FF, 0.12)
            }
        }

        static func pinFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(0xFFFFFF)
                case .dark: return Theme.hex(0x2E3444)
                case .black: return Theme.hex(0x171717)
                case .private: return Theme.hex(0x3E2861)
                }
            }
            switch mode {
            case .light: return rgba(0xFFFFFF, 0.52)
            case .dark: return rgba(0xFFFFFF, 0.075)
            case .black: return Theme.hex(0x171717)
            case .private: return rgba(0xD8B4FE, 0.10)
            }
        }

        static func pinHoverFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid && mode == .black { return Theme.hex(0x222226) }
            switch mode {
            case .light: return rgba(0xFFFFFF, 0.74)
            case .dark: return rgba(0xFFFFFF, 0.13)
            case .black: return Theme.hex(0x222226)
            case .private: return rgba(0xD8B4FE, 0.16)
            }
        }

        static func pinTopHighlight(_ mode: AppearanceMode) -> Color? {
            switch mode {
            case .light: rgba(0xFFFFFF, 0.85)
            case .dark: rgba(0xFFFFFF, 0.16)
            case .black: nil
            case .private: rgba(0xE9D5FF, 0.20)
            }
        }

        static func pinBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Card.rimIncreasedContrast(mode) }
            switch mode {
            case .light: return rgba(0xFFFFFF, 0.78)
            case .dark: return rgba(0xFFFFFF, 0.13)
            case .black: return rgba(0xFFFFFF, 0.10)
            case .private: return rgba(0xD8B4FE, 0.18)
            }
        }

        static func pinShadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light: DualShadow(primary: ShadowSpec(color: rgba(0x0F172A, 0.045), radius: 3, y: 1))
            case .dark: DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.18), radius: 6, y: 2))
            case .black: .none
            case .private: DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.22), radius: 6, y: 2))
            }
        }

        static func rowHover(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(0xE5E9F2)
                case .dark: return Theme.hex(0x2D3343)
                case .black: return Theme.hex(0x171717)
                case .private: return Theme.hex(0x3D275E)
                }
            }
            switch mode {
            case .light: return rgba(0x141A28, 0.05)
            case .dark: return rgba(0xFFFFFF, 0.06)
            case .black: return Theme.hex(0x171717)
            case .private: return rgba(0xD8B4FE, 0.08)
            }
        }

        /// Profiles other than the current one rest quieter and brighten under the pointer.
        /// Dark emoji need a little more on dark sidebars to stay visible.
        static func profileTileInactiveOpacity(_ mode: AppearanceMode, increasedContrast: Bool) -> Double {
            if increasedContrast { return 1 }
            return mode == .light ? 0.68 : 0.78
        }
        static func profileTileHoverOpacity(increasedContrast: Bool) -> Double { increasedContrast ? 1 : 0.9 }

        /// The current profile's tile in the sidebar switcher: a light fill with a hairline rim.
        static func profileTileSelectedFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            switch (mode, solid) {
            case (.light, false): rgba(0xFFFFFF, 0.58)
            case (.light, true): Theme.hex(0xFFFFFF)
            case (.dark, false): rgba(0xFFFFFF, 0.12)
            case (.dark, true): Theme.hex(0x343A4A)
            case (.black, _): Theme.hex(0x222226)
            case (.private, false): rgba(0xD8B4FE, 0.16)
            case (.private, true): Theme.hex(0x3E2861)
            }
        }

        static func profileTileSelectedBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Card.rimIncreasedContrast(mode) }
            return switch mode {
            case .light: rgba(0x0F172A, 0.10)
            case .dark: rgba(0xFFFFFF, 0.14)
            case .black: rgba(0xFFFFFF, 0.22)
            case .private: rgba(0xD8B4FE, 0.30)
            }
        }

        static func profileTileSelectedBorderWidth(increasedContrast: Bool) -> CGFloat {
            increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline
        }

        static let activeSolidHex: [AppearanceMode: UInt32] = [
            .light: 0xE5F0FE,
            .dark: 0x2E5A8F,
            .black: 0x252A32,
            .private: 0x5A2C8A,
        ]

        static func activeFill(_ mode: AppearanceMode, solid: Bool = false) -> LinearGradient {
            if solid || mode == .black {
                if mode == .light {
                    return LinearGradient(colors: [Theme.hex(0xF6FAFF), Theme.hex(0xE5F0FE)],
                                          startPoint: .top, endPoint: .bottom)
                }
                let hex = activeSolidHex[mode] ?? 0x252A32
                return LinearGradient(colors: [Theme.hex(hex), Theme.hex(hex)], startPoint: .top, endPoint: .bottom)
            }
            switch mode {
            case .light:
                return LinearGradient(colors: [rgba(0xFFFFFF, 0.86), rgba(0xE0EEFF, 0.78)],
                                      startPoint: .top, endPoint: .bottom)
            case .dark:
                return LinearGradient(colors: [rgba(0x4E86E0, 0.40), rgba(0x3666B2, 0.34)],
                                      startPoint: .top, endPoint: .bottom)
            case .black:
                return LinearGradient(colors: [Theme.hex(0x292E37), Theme.hex(0x292E37)],
                                      startPoint: .top, endPoint: .bottom)
            case .private:
                return LinearGradient(colors: [rgba(0xA855F7, 0.36), rgba(0x7E22CE, 0.28)],
                                      startPoint: .top, endPoint: .bottom)
            }
        }

        static func activeBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return activeInk(mode) }
            switch mode {
            case .light: return rgba(0x1D6FD1, 0.22)
            case .dark: return rgba(0x99C7FF, 0.34)
            case .black: return rgba(0xA3AFC0, 0.30)
            case .private: return rgba(0xD8B4FE, 0.40)
            }
        }

        static func activeTopHighlight(_ mode: AppearanceMode) -> Color? {
            switch mode {
            case .light: rgba(0xFFFFFF, 0.95)
            case .dark: rgba(0xBEDCFF, 0.32)
            case .black: nil
            case .private: rgba(0xF3E8FF, 0.34)
            }
        }

        static func activeShadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light:
                DualShadow(
                    primary: ShadowSpec(color: rgba(0x1D6FD1, 0.10), radius: 8, y: 2),
                    secondary: ShadowSpec(color: rgba(0x0F172A, 0.06), radius: 2, y: 0.5)
                )
            case .dark:
                DualShadow(primary: ShadowSpec(color: rgba(0x3B82F6, 0.22), radius: 12, y: 3))
            case .black:
                .none
            case .private:
                DualShadow(primary: ShadowSpec(color: rgba(0x8B5CF6, 0.28), radius: 14, y: 3))
            }
        }

        static let activeInkLightHex: UInt32 = 0x0B3D78
        static let activeInkDarkHex: UInt32 = 0xFFFFFF
        static let activeInkBlackHex: UInt32 = 0xF5F5F5
        static let activeInkPrivateHex: UInt32 = 0xFFFFFF

        static func activeInk(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: Theme.hex(activeInkLightHex)
            case .dark: Theme.hex(activeInkDarkHex)
            case .black: Theme.hex(activeInkBlackHex)
            case .private: Theme.hex(activeInkPrivateHex)
            }
        }

        // Light audio ink uses #0066D6 so all 13 Light tints clear 3.0:1 non-text contrast.
        static let audioInkLightHex: UInt32 = 0x0066D6
        static let audioInkDarkHex: UInt32 = 0x7CC0FF
        static let audioInkPrivateHex: UInt32 = 0xD8B4FE

        static func audioInk(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: Theme.hex(audioInkLightHex)
            case .dark, .black: Theme.hex(audioInkDarkHex)
            case .private: Theme.hex(audioInkPrivateHex)
            }
        }

        static func closeAccessoryOpacity(_ mode: AppearanceMode, active: Bool, increasedContrast: Bool) -> Double {
            if increasedContrast { return 1.0 }
            if active { return mode == .light ? 0.72 : 0.78 }
            return 1.0
        }

        static func faviconFallbackBg(_ mode: AppearanceMode, selected: Bool, solid: Bool = false) -> Color {
            if mode == .black { return Theme.hex(selected ? 0x353B47 : 0x1E1E22) }
            if solid {
                switch mode {
                case .light: return rgba(0x141A28, selected ? 0.09 : 0.07)
                case .dark: return rgba(0xFFFFFF, selected ? 0.16 : 0.12)
                case .black: return Theme.hex(0x1E1E22)
                case .private: return rgba(0xD8B4FE, selected ? 0.20 : 0.14)
                }
            }
            switch mode {
            case .light: return rgba(0x141A28, selected ? 0.08 : 0.065)
            case .dark: return rgba(0xFFFFFF, selected ? 0.15 : 0.11)
            case .black: return Theme.hex(0x1E1E22)
            case .private: return rgba(0xD8B4FE, selected ? 0.18 : 0.13)
            }
        }

        static func faviconFallbackInk(_ mode: AppearanceMode, selected: Bool) -> Color {
            if selected { return activeInk(mode) }
            switch mode {
            case .light: return Ink.secondary(.light)
            case .dark: return Theme.hex(0xD5DCE8)
            case .black: return Ink.primary(.black)
            case .private: return Ink.primary(.private)
            }
        }

        static func loadingRingTrack(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(Semantic.accentLightHex, 0.18)
            case .dark, .black: rgba(Semantic.accentDarkHex, 0.24)
            case .private: rgba(Semantic.privateAccentStrongHex, 0.24)
            }
        }

        static func profileAvatarRim(_ mode: AppearanceMode) -> Color? {
            switch mode {
            case .light: rgba(0xFFFFFF, 0.70)
            case .dark: rgba(0xFFFFFF, 0.20)
            case .black: nil
            case .private: rgba(0xE9D5FF, 0.24)
            }
        }

        static func profileDotFill(_ profile: ProfileColor, mode: AppearanceMode) -> Color {
            if mode.isDark {
                switch profile {
                case .mulberry: return Theme.hex(0xD8B4FE)
                case .ocean: return Theme.hex(0x7DD3FC)
                case .fern: return Theme.hex(0x6EE7B7)
                case .amber: return Theme.hex(0xFCD34D)
                case .slate: return Theme.hex(0xCBD5E1)
                }
            }
            return profileDotColor(profile)
        }

        static func profileAvatarBg(_ mode: AppearanceMode, profile: ProfileColor = .mulberry) -> LinearGradient {
            if mode == .private {
                return LinearGradient(colors: [rgba(0xC084FC, 0.24), rgba(0xC084FC, 0.24)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            if mode == .black {
                return LinearGradient(colors: [Theme.hex(0x242428), Theme.hex(0x1B1B1F)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            let dark = mode == .dark
            let baseHex: UInt32
            switch profile {
            case .mulberry: baseHex = dark ? 0xA855F7 : 0x8B5CF6
            case .ocean: baseHex = 0x3B82F6
            case .fern: baseHex = 0x22C55E
            case .amber: baseHex = 0xF59E0B
            case .slate: baseHex = 0x64748B
            }
            let topOpacity = dark ? 0.30 : 0.20
            let bottomOpacity = dark ? 0.20 : 0.30
            return LinearGradient(colors: [rgba(baseHex, topOpacity), rgba(baseHex, bottomOpacity)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }

        static func profileAvatarInk(_ mode: AppearanceMode, profile: ProfileColor = .mulberry) -> Color {
            switch mode {
            case .private: Theme.hex(0xD8B4FE)
            case .light: profile == .mulberry ? Theme.hex(0x6B21A8) : profile.sidebarInk(dark: false)
            case .dark, .black: profile == .mulberry ? Theme.hex(0xE5B8FF) : profile.sidebarInk(dark: true)
            }
        }

        static func footerSeparator(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Card.rimIncreasedContrast(mode) }
            switch mode {
            case .light: return rgba(0x14161A, 0.085)
            case .dark: return rgba(0xFFFFFF, 0.09)
            case .black: return Theme.hex(0x191919)
            case .private: return rgba(0xD8B4FE, 0.13)
            }
        }

        static func downloadDotRing(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(0xF4F7FD, 0.95)
            case .dark: rgba(0x191E2A, 0.95)
            case .black: Theme.hex(0x0A0A0A)
            case .private: Theme.hex(0x1E1232)
            }
        }

        static let trafficLightClose = Theme.hex(0xFF5F57)
        static let trafficLightMinimize = Theme.hex(0xFEBC2E)
        static let trafficLightZoom = Theme.hex(0x28C840)
        static let trafficLightRim = rgba(0x000000, 0.14)

        static func profileDotColor(_ profile: ProfileColor) -> Color {
            switch profile {
            case .mulberry: Theme.hex(0x9333EA)
            case .ocean: Theme.hex(0x3B82F6)
            case .fern: Theme.hex(0x22C55E)
            case .amber: Theme.hex(0xF59E0B)
            case .slate: Theme.hex(0x64748B)
            }
        }
    }

    // MARK: - 2.4 Toolbar Glass and Scroll Edge
    enum Toolbar {
        static let solidLightHex: UInt32 = 0xFEFEFD
        static let solidDarkHex: UInt32 = 0x282C36
        static let solidBlackHex: UInt32 = 0x161618
        static let solidPrivateHex: UInt32 = 0x342250

        static func groupTint(_ mode: AppearanceMode) -> GlassRecipe {
            switch mode {
            case .light:
                GlassRecipe(tintHex: 0xFFFFFF, tintOpacity: 0.30,
                            solidTopHex: solidLightHex, interactive: true,
                            borderColor: groupBorder(.light), specularTop: groupTopHighlight(.light),
                            increasedBorderColor: Card.rimIncreasedContrast(.light))
            case .dark:
                GlassRecipe(tintHex: 0x282C36, tintOpacity: 0.30,
                            solidTopHex: solidDarkHex, interactive: true,
                            borderColor: groupBorder(.dark), specularTop: groupTopHighlight(.dark),
                            increasedBorderColor: Card.rimIncreasedContrast(.dark))
            case .black:
                GlassRecipe(tintHex: 0x161618, tintOpacity: 0.35,
                            solidTopHex: solidBlackHex, interactive: true,
                            borderColor: groupBorder(.black), specularTop: nil,
                            increasedBorderColor: Card.rimIncreasedContrast(.black))
            case .private:
                GlassRecipe(tintHex: 0x342250, tintOpacity: 0.32,
                            solidTopHex: solidPrivateHex, interactive: true,
                            borderColor: groupBorder(.private), specularTop: groupTopHighlight(.private),
                            increasedBorderColor: Card.rimIncreasedContrast(.private))
            }
        }

        static func groupBorder(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(0x0F172A, 0.085)
            case .dark: rgba(0xFFFFFF, 0.14)
            case .black: rgba(0xFFFFFF, 0.14)
            case .private: rgba(0xD8B4FE, 0.20)
            }
        }

        static func groupTopHighlight(_ mode: AppearanceMode) -> Color? {
            switch mode {
            case .light: rgba(0xFFFFFF, 0.92)
            case .dark: rgba(0xFFFFFF, 0.18)
            case .black: nil
            case .private: rgba(0xE9D5FF, 0.20)
            }
        }

        static func groupShadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light:
                DualShadow(
                    primary: ShadowSpec(color: rgba(0x0F172A, 0.065), radius: 10, y: 2),
                    secondary: ShadowSpec(color: rgba(0x0F172A, 0.04), radius: 2, y: 0.5)
                )
            case .dark:
                DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.32), radius: 14, y: 4))
            case .black:
                .none
            case .private:
                DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.34), radius: 14, y: 4))
            }
        }

        static func divider(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Card.rimIncreasedContrast(mode) }
            switch mode {
            case .light: return rgba(0x0F172A, 0.12)
            case .dark: return rgba(0xFFFFFF, 0.12)
            case .black: return rgba(0xFFFFFF, 0.14)
            case .private: return rgba(0xD8B4FE, 0.16)
            }
        }

        static func disabledOpacity(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Double {
            if increasedContrast { return 0.50 }
            return mode == .black ? 0.35 : 0.30
        }

        static let shieldDotRingWidth: CGFloat = 1.5
        static let scrollEdgeFadeExtension: CGFloat = 18

        static func shieldDot(_ mode: AppearanceMode) -> Color {
            mode == .light ? Theme.hex(0x16A34A) : Theme.hex(0x4ADE80)
        }

        static func shieldDotRing(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(0xFFFFFF, 0.92)
            case .dark: rgba(0x222630, 0.95)
            case .black: Theme.hex(0x161618)
            case .private: Theme.hex(0x342250)
            }
        }

        static func scrollEdge(_ mode: AppearanceMode, tint: Color? = nil, solid: Bool = false) -> LinearGradient {
            let base: UInt32
            switch mode {
            case .light: base = Card.fillLightHex
            case .dark: base = Card.fillDarkHex
            case .black: base = Card.fillBlackHex
            case .private: base = Card.fillPrivateTopHex
            }
            let baseColor = mode == .black ? Theme.hex(base) : (tint ?? Theme.hex(base))
            if solid || mode == .black {
                return LinearGradient(colors: [baseColor, baseColor], startPoint: .top, endPoint: .bottom)
            }
            let topOpacity = mode == .light ? 0.88 : 0.80
            let midOpacity = mode == .light ? 0.66 : 0.48
            return LinearGradient(
                stops: [
                    .init(color: baseColor.opacity(topOpacity), location: 0),
                    .init(color: baseColor.opacity(midOpacity), location: 0.54),
                    .init(color: baseColor.opacity(0), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
    }

    // MARK: - 2.5 Address Capsule
    enum Address {
        static let restSolidLightHex: UInt32 = 0xFEFEFE
        static let restSolidDarkHex: UInt32 = 0x2A2E38
        static let restSolidBlackHex: UInt32 = 0x18181B
        static let restSolidPrivateHex: UInt32 = 0x362354

        static let focusSolidLightHex: UInt32 = 0xFFFFFF
        static let focusSolidDarkHex: UInt32 = 0x222630
        static let focusSolidBlackHex: UInt32 = 0x1E1E22
        static let focusSolidPrivateHex: UInt32 = 0x301E4A

        static func restFill(_ mode: AppearanceMode) -> GlassRecipe {
            switch mode {
            case .light:
                GlassRecipe(tintHex: 0xFFFFFF, tintOpacity: 0.32,
                            solidTopHex: restSolidLightHex, interactive: true,
                            borderColor: restBorder(.light), specularTop: restTopHighlight(.light),
                            increasedBorderColor: Card.rimIncreasedContrast(.light))
            case .dark:
                GlassRecipe(tintHex: 0x2A2E38, tintOpacity: 0.30,
                            solidTopHex: restSolidDarkHex, interactive: true,
                            borderColor: restBorder(.dark), specularTop: restTopHighlight(.dark),
                            increasedBorderColor: Card.rimIncreasedContrast(.dark))
            case .black:
                GlassRecipe(tintHex: 0x18181B, tintOpacity: 0.35,
                            solidTopHex: restSolidBlackHex, interactive: true,
                            borderColor: restBorder(.black), specularTop: nil,
                            increasedBorderColor: Card.rimIncreasedContrast(.black))
            case .private:
                GlassRecipe(tintHex: 0x362354, tintOpacity: 0.34,
                            solidTopHex: restSolidPrivateHex, interactive: true,
                            borderColor: restBorder(.private), specularTop: restTopHighlight(.private),
                            increasedBorderColor: Card.rimIncreasedContrast(.private))
            }
        }

        static func hoverFill(_ mode: AppearanceMode) -> GlassRecipe {
            switch mode {
            case .light:
                GlassRecipe(tintHex: 0xFFFFFF, tintOpacity: 0.35,
                            solidTopHex: 0xFFFFFF, interactive: true,
                            borderColor: restBorder(.light), specularTop: restTopHighlight(.light),
                            increasedBorderColor: Card.rimIncreasedContrast(.light))
            case .dark:
                GlassRecipe(tintHex: 0x323743, tintOpacity: 0.35,
                            solidTopHex: 0x323743, interactive: true,
                            borderColor: restBorder(.dark), specularTop: restTopHighlight(.dark),
                            increasedBorderColor: Card.rimIncreasedContrast(.dark))
            case .black:
                GlassRecipe(tintHex: 0x222226, tintOpacity: 0.35,
                            solidTopHex: 0x222226, interactive: true,
                            borderColor: restBorder(.black), specularTop: nil,
                            increasedBorderColor: Card.rimIncreasedContrast(.black))
            case .private:
                GlassRecipe(tintHex: 0x422B66, tintOpacity: 0.35,
                            solidTopHex: 0x422B66, interactive: true,
                            borderColor: restBorder(.private), specularTop: restTopHighlight(.private),
                            increasedBorderColor: Card.rimIncreasedContrast(.private))
            }
        }

        static func restBorder(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(0x0F172A, 0.09)
            case .dark: rgba(0xFFFFFF, 0.15)
            case .black: rgba(0xFFFFFF, 0.16)
            case .private: rgba(0xD8B4FE, 0.26)
            }
        }

        static func restTopHighlight(_ mode: AppearanceMode) -> Color? {
            switch mode {
            case .light: rgba(0xFFFFFF, 0.96)
            case .dark: rgba(0xFFFFFF, 0.19)
            case .black: nil
            case .private: rgba(0xF3E8FF, 0.22)
            }
        }

        static func restShadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light:
                DualShadow(
                    primary: ShadowSpec(color: rgba(0x0F172A, 0.06), radius: 10, y: 2),
                    secondary: ShadowSpec(color: rgba(0x0F172A, 0.04), radius: 2, y: 0.5)
                )
            case .dark:
                DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.34), radius: 16, y: 4))
            case .black:
                .none
            case .private:
                DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.36), radius: 16, y: 4))
            }
        }

        static func focusFill(_ mode: AppearanceMode) -> GlassRecipe {
            switch mode {
            case .light:
                GlassRecipe(tintHex: 0xFFFFFF, tintOpacity: 0.35, guardHex: 0xFFFFFF, guardOpacity: 0.20,
                            solidTopHex: focusSolidLightHex, interactive: true,
                            borderColor: focusBorder(.light), borderWidth: 1.5,
                            increasedBorderColor: focusBorder(.light, increasedContrast: true))
            case .dark:
                GlassRecipe(tintHex: 0x222630, tintOpacity: 0.35, guardHex: 0x222630, guardOpacity: 0.20,
                            solidTopHex: focusSolidDarkHex, interactive: true,
                            borderColor: focusBorder(.dark), borderWidth: 1.5,
                            increasedBorderColor: focusBorder(.dark, increasedContrast: true))
            case .black:
                GlassRecipe(tintHex: 0x1E1E22, tintOpacity: 0.35,
                            solidTopHex: focusSolidBlackHex, interactive: true,
                            borderColor: focusBorder(.black), borderWidth: 1.5,
                            increasedBorderColor: focusBorder(.black, increasedContrast: true))
            case .private:
                GlassRecipe(tintHex: 0x301E4A, tintOpacity: 0.35, guardHex: 0x301E4A, guardOpacity: 0.20,
                            solidTopHex: focusSolidPrivateHex, interactive: true,
                            borderColor: focusBorder(.private), borderWidth: 1.5,
                            increasedBorderColor: focusBorder(.private, increasedContrast: true))
            }
        }

        static func focusBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            switch mode {
            case .light:
                increasedContrast ? Theme.hex(Semantic.accentLightHex) : rgba(Semantic.accentLightHex, 0.88)
            case .dark:
                increasedContrast ? Theme.hex(Semantic.accentDarkHex) : rgba(Semantic.accentDarkHex, 0.90)
            case .black:
                increasedContrast ? Theme.hex(Semantic.accentDarkHex) : rgba(Semantic.accentDarkHex, 0.92)
            case .private:
                increasedContrast ? Theme.hex(0xD8B4FE) : rgba(0xC084FC, 0.90)
            }
        }

        static func focusHalo(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(Semantic.accentLightHex, 0.18)
            case .dark, .black: rgba(Semantic.accentDarkHex, 0.24)
            case .private: rgba(0xC084FC, 0.24)
            }
        }

        static func focusShadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light: DualShadow(primary: ShadowSpec(color: rgba(0x0F172A, 0.12), radius: 20, y: 6))
            case .dark: DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.40), radius: 20, y: 6))
            case .black: .none
            case .private: DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.44), radius: 20, y: 6))
            }
        }

        static let inlineCompletionInkLightHex: UInt32 = 0x0B3D78
        static let inlineCompletionInkDarkHex: UInt32 = 0xE0EEFF
        static let inlineCompletionInkBlackHex: UInt32 = 0xFFFFFF
        static let inlineCompletionInkPrivateHex: UInt32 = 0xF7F2FD

        static let inlineCompletionCornerRadius: CGFloat = 3
        static let inlineCompletionTrailingPadding: CGFloat = 2
        static let inlineCompletionVerticalPadding: CGFloat = 1
        static let inlineCompletionCaretWidth: CGFloat = 1.5
        static let inlineCompletionCaretHeight: CGFloat = 15
        static let bigFieldInlineCompletionCaretHeight: CGFloat = 19

        static func inlineCompletionBg(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(0x007AFF, 0.16)
            case .dark: rgba(0x3B82F6, 0.28)
            case .black: rgba(0x3B82F6, 0.30)
            case .private: rgba(0xC084FC, 0.28)
            }
        }

        static func inlineCompletionInk(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: Theme.hex(inlineCompletionInkLightHex)
            case .dark: Theme.hex(inlineCompletionInkDarkHex)
            case .black: Theme.hex(inlineCompletionInkBlackHex)
            case .private: Theme.hex(inlineCompletionInkPrivateHex)
            }
        }

        static func inlineCompletionNSBackground(_ mode: AppearanceMode) -> NSColor {
            NSColor(inlineCompletionBg(mode))
        }

        static func inlineCompletionNSForeground(_ mode: AppearanceMode) -> NSColor {
            NSColor(inlineCompletionInk(mode))
        }

        static func inlineCompletionNSCaret(_ mode: AppearanceMode) -> NSColor {
            NSColor(focusBorder(mode))
        }

        @MainActor static var clearSelectionNSColor: NSColor { .clear }
        @MainActor static var defaultSelectionAttributes: [NSAttributedString.Key: Any] {
            [
                .backgroundColor: NSColor.selectedTextBackgroundColor,
                .foregroundColor: NSColor.selectedTextColor,
            ]
        }
        @MainActor static var focusedNSFont: NSFont { NSFont.systemFont(ofSize: 13.5) }
        @MainActor static var focusedTypedNSFont: NSFont { NSFont.systemFont(ofSize: 13.5, weight: .medium) }
        @MainActor static var restNSFont: NSFont { NSFont.systemFont(ofSize: 13, weight: .medium) }
        @MainActor static var bigFieldNSFont: NSFont { NSFont.systemFont(ofSize: 16, weight: .regular) }

        static let tabHintSolidLightHex: UInt32 = 0xF1F1F2
        static let tabHintSolidDarkHex: UInt32 = 0x363A43
        static let tabHintSolidBlackHex: UInt32 = 0x2A2A2E
        static let tabHintSolidPrivateHex: UInt32 = 0x443060

        static func tabHintFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(tabHintSolidLightHex)
                case .dark: return Theme.hex(tabHintSolidDarkHex)
                case .black: return Theme.hex(tabHintSolidBlackHex)
                case .private: return Theme.hex(tabHintSolidPrivateHex)
                }
            }
            switch mode {
            case .light: return rgba(0x0F172A, 0.06)
            case .dark: return rgba(0xFFFFFF, 0.09)
            case .black: return Theme.hex(tabHintSolidBlackHex)
            case .private: return rgba(0xD8B4FE, 0.12)
            }
        }

        static func tabHintBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Card.rimIncreasedContrast(mode) }
            switch mode {
            case .light: return rgba(0x0F172A, 0.10)
            case .dark: return rgba(0xFFFFFF, 0.14)
            case .black: return Theme.hex(0x3F3F46)
            case .private: return rgba(0xD8B4FE, 0.22)
            }
        }

        static func tabHintInk(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            Ink.secondary(mode, increasedContrast: increasedContrast)
        }

        static func focusSearchIconInk(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            focusBorder(mode, increasedContrast: increasedContrast)
        }

        static func clearIconInk(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            Suggestions.headerInk(mode, increasedContrast: increasedContrast)
        }

        static let privatePillFill = rgba(0xC084FC, 0.24)
        static let privatePillBorder = rgba(0xD8B4FE, 0.34)
        static let privatePillInkHex: UInt32 = 0xEAD2FF
        static let privatePillInk = Theme.hex(privatePillInkHex)
        static let privatePillSolidFillHex: UInt32 = 0x33263D
        static let privatePillSolidInkHex: UInt32 = 0xD5AAF8
        static let privatePillSolidFill = Theme.hex(privatePillSolidFillHex)
        static let privatePillSolidInk = Theme.hex(privatePillSolidInkHex)

        struct PrivatePillStyle {
            let fill: Color
            let border: Color
            let borderWidth: CGFloat
            let ink: Color
        }

        static func privatePillStyle(mode: AppearanceMode, solid: Bool, increasedContrast: Bool) -> PrivatePillStyle {
            let borderWidth = increasedContrast ? OrivOutline.enhanced : OrivOutline.hairline
            if mode == .private && !solid && !increasedContrast {
                return PrivatePillStyle(fill: privatePillFill, border: privatePillBorder,
                                        borderWidth: borderWidth, ink: privatePillInk)
            }
            return PrivatePillStyle(
                fill: privatePillSolidFill,
                border: increasedContrast ? Card.rimIncreasedContrast(mode) : privatePillBorder,
                borderWidth: borderWidth,
                ink: privatePillSolidInk
            )
        }

        /// From the line's leading end to its tip.
        static func progressStops(_ mode: AppearanceMode) -> [Gradient.Stop] {
            switch mode {
            case .light:
                [.init(color: rgba(0x007AFF, 0.18), location: 0),
                 .init(color: Theme.hex(0x007AFF), location: 0.70),
                 .init(color: Theme.hex(0x60A5FA), location: 1)]
            case .dark:
                [.init(color: rgba(0x60A5FA, 0.15), location: 0),
                 .init(color: Theme.hex(0x60A5FA), location: 0.70),
                 .init(color: Theme.hex(0x93C5FD), location: 1)]
            case .black:
                [.init(color: Theme.hex(0x60A5FA), location: 0), .init(color: Theme.hex(0x60A5FA), location: 1)]
            case .private:
                [.init(color: rgba(0xC084FC, 0.20), location: 0),
                 .init(color: Theme.hex(0xC084FC), location: 0.70),
                 .init(color: Theme.hex(0xE9D5FF), location: 1)]
            }
        }

        static func progressGlow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light: DualShadow(primary: ShadowSpec(color: rgba(0x007AFF, 0.35), radius: 6))
            case .dark: DualShadow(primary: ShadowSpec(color: rgba(0x60A5FA, 0.65), radius: 8))
            case .black: .none
            case .private: DualShadow(primary: ShadowSpec(color: rgba(0xC084FC, 0.55), radius: 8))
            }
        }
    }

    // MARK: - 2.6 Popover, Suggestions, and Handoff Bar
    enum Popover {
        static let popoverSolidLightHex: UInt32 = 0xFCFDFF
        static let popoverSolidDarkHex: UInt32 = 0x22252E
        static let popoverSolidBlackHex: UInt32 = 0x141416
        static let popoverSolidPrivateHex: UInt32 = 0x2A1A42

        static func glassFill(_ mode: AppearanceMode) -> GlassRecipe {
            switch mode {
            case .light:
                GlassRecipe(tintHex: 0xFCFDFF, tintOpacity: 0.35, guardHex: 0xFCFDFF, guardOpacity: 0.20,
                            solidTopHex: popoverSolidLightHex, borderColor: border(.light),
                            specularTop: rgba(0xFFFFFF, 0.95),
                            increasedBorderColor: Card.rimIncreasedContrast(.light))
            case .dark:
                GlassRecipe(tintHex: 0x22252E, tintOpacity: 0.35, guardHex: 0x22252E, guardOpacity: 0.20,
                            solidTopHex: popoverSolidDarkHex, borderColor: border(.dark),
                            increasedBorderColor: Card.rimIncreasedContrast(.dark))
            case .black:
                GlassRecipe(tintHex: 0x141416, tintOpacity: 0.35,
                            solidTopHex: popoverSolidBlackHex, borderColor: border(.black),
                            increasedBorderColor: Card.rimIncreasedContrast(.black))
            case .private:
                GlassRecipe(tintHex: 0x2A1A42, tintOpacity: 0.35, guardHex: 0x2A1A42, guardOpacity: 0.20,
                            solidTopHex: popoverSolidPrivateHex, borderColor: border(.private),
                            increasedBorderColor: Card.rimIncreasedContrast(.private))
            }
        }

        static func border(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(0x0F172A, 0.09)
            case .dark: rgba(0xFFFFFF, 0.14)
            case .black: rgba(0xFFFFFF, 0.14)
            case .private: rgba(0xD8B4FE, 0.24)
            }
        }

        static func shadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light:
                DualShadow(
                    primary: ShadowSpec(color: rgba(0x0F172A, 0.22), radius: 54, y: 22),
                    secondary: ShadowSpec(color: rgba(0x0F172A, 0.08), radius: 14, y: 4)
                )
            case .dark:
                DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.55), radius: 54, y: 22))
            case .black:
                DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.70), radius: 36, y: 14))
            case .private:
                DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.58), radius: 54, y: 22))
            }
        }

        static func elevation(_ mode: AppearanceMode) -> DualShadow { shadow(mode) }
    }

    enum Suggestions {
        static func scrim(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return .clear }
            switch mode {
            case .light: return rgba(0x0F1420, 0.08)
            case .dark: return rgba(0x000000, 0.24)
            case .black: return rgba(0x000000, 0.40)
            case .private: return rgba(0x080410, 0.28)
            }
        }

        // Group headers over the elevated popover surface (tuned for >= 4.5:1 on popoverSolid in all modes).
        static let headerLightHex: UInt32 = 0x6E7380
        static let headerDarkHex: UInt32 = 0x9097A6
        static let headerBlackHex: UInt32 = 0x8A8A8A
        static let headerPrivateHex: UInt32 = 0x9683B0

        static func headerInk(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Ink.secondary(mode, increasedContrast: true) }
            switch mode {
            case .light: return Theme.hex(headerLightHex)
            case .dark: return Theme.hex(headerDarkHex)
            case .black: return Theme.hex(headerBlackHex)
            case .private: return Theme.hex(headerPrivateHex)
            }
        }

        static func rowHover(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(0xF0F2F6)
                case .dark: return Theme.hex(0x2E323D)
                case .black: return Theme.hex(0x1C1C20)
                case .private: return Theme.hex(0x382555)
                }
            }
            switch mode {
            case .light: return rgba(0x0F172A, 0.045)
            case .dark: return rgba(0xFFFFFF, 0.06)
            case .black: return Theme.hex(0x1C1C20)
            case .private: return rgba(0xD8B4FE, 0.08)
            }
        }

        static let selectedSolidLightHex: UInt32 = 0xD6E9FF
        static let selectedSolidDarkHex: UInt32 = 0x293F66
        static let selectedSolidBlackHex: UInt32 = 0x252A36
        static let selectedSolidPrivateHex: UInt32 = 0x522D7C

        static func selectedFill(_ mode: AppearanceMode, solid: Bool = false) -> LinearGradient {
            if solid || mode == .black {
                let hex: UInt32 = switch mode {
                case .light: selectedSolidLightHex
                case .dark: selectedSolidDarkHex
                case .black: selectedSolidBlackHex
                case .private: selectedSolidPrivateHex
                }
                return LinearGradient(colors: [Theme.hex(hex), Theme.hex(hex)], startPoint: .top, endPoint: .bottom)
            }
            switch mode {
            case .light:
                return LinearGradient(colors: [rgba(0x007AFF, 0.15), rgba(0x007AFF, 0.11)],
                                      startPoint: .top, endPoint: .bottom)
            case .dark:
                return LinearGradient(colors: [rgba(0x3B82F6, 0.28), rgba(0x3B82F6, 0.22)],
                                      startPoint: .top, endPoint: .bottom)
            case .black:
                return LinearGradient(colors: [Theme.hex(selectedSolidBlackHex), Theme.hex(selectedSolidBlackHex)],
                                      startPoint: .top, endPoint: .bottom)
            case .private:
                return LinearGradient(colors: [rgba(0xA855F7, 0.32), rgba(0xA855F7, 0.24)],
                                      startPoint: .top, endPoint: .bottom)
            }
        }

        static func selectedTopHighlight(_ mode: AppearanceMode) -> Color? {
            mode == .light ? rgba(0xFFFFFF, 0.72) : nil
        }

        static func selectedBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return selectedTitleInk(mode) }
            switch mode {
            case .light: return rgba(0x007AFF, 0.24)
            case .dark: return rgba(0x93C5FD, 0.30)
            case .black: return rgba(0x93C5FD, 0.32)
            case .private: return rgba(0xD8B4FE, 0.36)
            }
        }

        static let selectedTitleLightHex: UInt32 = 0x08346B
        static let selectedURLLightHex: UInt32 = 0x1E5494
        static let selectedURLDarkHex: UInt32 = 0xC7DCFF
        static let selectedURLPrivateHex: UInt32 = 0xEAD2FF

        static func selectedTitleInk(_ mode: AppearanceMode) -> Color {
            mode == .light ? Theme.hex(selectedTitleLightHex) : Theme.hex(0xFFFFFF)
        }

        static func selectedURLInk(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: Theme.hex(selectedURLLightHex)
            case .dark, .black: Theme.hex(selectedURLDarkHex)
            case .private: Theme.hex(selectedURLPrivateHex)
            }
        }

        static let alreadyOpenPillSolidLightHex: UInt32 = 0xDEEDFF
        static let alreadyOpenPillSolidDarkHex: UInt32 = 0x28395A
        static let alreadyOpenPillSolidBlackHex: UInt32 = 0x1D2C47
        static let alreadyOpenPillSolidPrivateHex: UInt32 = 0x4B316B
        static let alreadyOpenPillInkLightHex: UInt32 = 0x0B3D78
        static let alreadyOpenPillInkDarkHex: UInt32 = 0xCFE4FF
        static let alreadyOpenPillInkPrivateHex: UInt32 = 0xEAD2FF

        static func alreadyOpenPillFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(alreadyOpenPillSolidLightHex)
                case .dark: return Theme.hex(alreadyOpenPillSolidDarkHex)
                case .black: return Theme.hex(alreadyOpenPillSolidBlackHex)
                case .private: return Theme.hex(alreadyOpenPillSolidPrivateHex)
                }
            }
            switch mode {
            case .light: return rgba(0x007AFF, 0.12)
            case .dark, .black: return rgba(0x3B82F6, 0.22)
            case .private: return rgba(0xC084FC, 0.22)
            }
        }

        static func alreadyOpenPillBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return alreadyOpenPillInk(mode) }
            switch mode {
            case .light: return rgba(0x007AFF, 0.20)
            case .dark, .black: return rgba(0x93C5FD, 0.30)
            case .private: return rgba(0xD8B4FE, 0.34)
            }
        }

        static func alreadyOpenPillInk(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: Theme.hex(alreadyOpenPillInkLightHex)
            case .dark, .black: Theme.hex(alreadyOpenPillInkDarkHex)
            case .private: Theme.hex(alreadyOpenPillInkPrivateHex)
            }
        }

        static let returnKeyChipSolidLightHex: UInt32 = 0xF6FAFF
        static let returnKeyChipSolidDarkHex: UInt32 = 0x475A7B
        static let returnKeyChipSolidBlackHex: UInt32 = 0x444852
        static let returnKeyChipSolidPrivateHex: UInt32 = 0x6A4593
        static let returnKeyChipInkLightHex: UInt32 = 0x0B3D78
        static let returnKeyChipInkDarkHex: UInt32 = 0xFFFFFF

        static func returnKeyChipFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(returnKeyChipSolidLightHex)
                case .dark: return Theme.hex(returnKeyChipSolidDarkHex)
                case .black: return Theme.hex(returnKeyChipSolidBlackHex)
                case .private: return Theme.hex(returnKeyChipSolidPrivateHex)
                }
            }
            switch mode {
            case .light: return rgba(0xFFFFFF, 0.78)
            case .dark, .black: return rgba(0xFFFFFF, 0.14)
            case .private: return rgba(0xD8B4FE, 0.18)
            }
        }

        static func returnKeyChipBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return returnKeyChipInk(mode) }
            switch mode {
            case .light: return rgba(0x007AFF, 0.25)
            case .dark, .black: return rgba(0x93C5FD, 0.32)
            case .private: return rgba(0xD8B4FE, 0.36)
            }
        }

        static func returnKeyChipInk(_ mode: AppearanceMode) -> Color {
            mode == .light ? Theme.hex(returnKeyChipInkLightHex) : Theme.hex(returnKeyChipInkDarkHex)
        }

        static func returnKeyChipShadow(_ mode: AppearanceMode) -> DualShadow {
            mode == .light ? DualShadow(primary: ShadowSpec(color: rgba(0x007AFF, 0.08), radius: 2, y: 1)) : .none
        }

        static let enginePillSolidLightHex: UInt32 = 0xF0F2F4
        static let enginePillSolidDarkHex: UInt32 = 0x34363F
        static let enginePillSolidBlackHex: UInt32 = 0x222226
        static let enginePillSolidPrivateHex: UInt32 = 0x3B2955
        static let enginePillInkLightHex: UInt32 = 0x5A5F6B

        static func enginePillFill(_ mode: AppearanceMode, selected: Bool = false, solid: Bool = false) -> Color {
            // On the selected row the pill takes a tint of the selection instead of a grey lozenge.
            if selected {
                switch (mode, solid) {
                case (.light, false): return rgba(0x007AFF, 0.10)
                case (.light, true): return Theme.hex(0xC2DFFF)
                case (.dark, false): return rgba(0xFFFFFF, 0.12)
                case (.dark, true): return Theme.hex(0x3A5078)
                case (.black, false): return rgba(0xFFFFFF, 0.10)
                case (.black, true): return Theme.hex(0x343946)
                case (.private, false): return rgba(0xD8B4FE, 0.14)
                case (.private, true): return Theme.hex(0x633B8F)
                }
            }
            if solid {
                switch mode {
                case .light: return Theme.hex(enginePillSolidLightHex)
                case .dark: return Theme.hex(enginePillSolidDarkHex)
                case .black: return Theme.hex(enginePillSolidBlackHex)
                case .private: return Theme.hex(enginePillSolidPrivateHex)
                }
            }
            switch mode {
            case .light: return rgba(0x0F172A, 0.05)
            case .dark: return rgba(0xFFFFFF, 0.08)
            case .black: return Theme.hex(enginePillSolidBlackHex)
            case .private: return rgba(0xD8B4FE, 0.10)
            }
        }

        static func enginePillInk(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Ink.secondary(mode, increasedContrast: true) }
            return mode == .light ? Theme.hex(enginePillInkLightHex) : Ink.secondary(mode)
        }

        static func searchIconFill(_ mode: AppearanceMode, selected: Bool = false) -> Color {
            if selected {
                switch mode {
                case .light: return rgba(0x007AFF, 0.12)
                case .dark, .black: return rgba(0xFFFFFF, 0.14)
                case .private: return rgba(0xD8B4FE, 0.18)
                }
            }
            switch mode {
            case .light: return rgba(0x0F172A, 0.06)
            case .dark: return rgba(0xFFFFFF, 0.08)
            case .black: return Theme.hex(enginePillSolidBlackHex)
            case .private: return rgba(0xD8B4FE, 0.10)
            }
        }

        static func divider(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Card.rimIncreasedContrast(mode) }
            switch mode {
            case .light: return rgba(0x0F172A, 0.09)
            case .dark: return rgba(0xFFFFFF, 0.10)
            case .black: return Theme.hex(0x222226)
            case .private: return rgba(0xD8B4FE, 0.14)
            }
        }
    }

    enum Handoff {
        static let solidBgHex: UInt32 = 0x33263D
        static let pickerSolidFillHex: UInt32 = 0x43374C
        static let messageInkHex: UInt32 = 0xEAD8FF
        // Top stop tightened from #A855F7 (3.96:1) to #9B44F0 (4.68:1) so white ink passes WCAG AA across the full gradient.
        static let moveButtonTopHex: UInt32 = 0x9B44F0
        static let moveButtonBottomHex: UInt32 = 0x9333EA
        static let moveButtonSolidHex: UInt32 = 0x7E22CE

        static let bar = GlassRecipe(
            tintHex: 0x3C265E, tintOpacity: 0.34, guardHex: 0x161020, guardOpacity: 0.14,
            solidTopHex: solidBgHex, borderColor: rgba(0xD8B4FE, 0.24),
            specularTop: rgba(0xF3E8FF, 0.16),
            increasedBorderColor: Card.rimIncreasedContrast(.private)
        )
        static let shadow = DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.26), radius: 20, y: 6))
        static let messageInk = Theme.hex(messageInkHex)
        static let pickerFill = rgba(0xFFFFFF, 0.08)
        static let pickerHoverFill = rgba(0xFFFFFF, 0.14)
        static let pickerBorder = rgba(0xD8B4FE, 0.20)
        static let moveButtonGradient = LinearGradient(
            colors: [Theme.hex(moveButtonTopHex), Theme.hex(moveButtonBottomHex)],
            startPoint: .top, endPoint: .bottom
        )
        static let moveButtonSolid = Theme.hex(moveButtonSolidHex)
        static let moveButtonInk = Theme.hex(0xFFFFFF)
        static let moveButtonSpecularTop = rgba(0xFFFFFF, 0.30)
        static let moveButtonHoverOverlay = rgba(0xFFFFFF, 0.08)
        static let moveButtonPressedOverlay = rgba(0x000000, 0.14)
        static let dismissHoverFill = rgba(0xD8B4FE, 0.10)
        static let dismissPressedFill = rgba(0xD8B4FE, 0.16)

        static func messageForeground(increasedContrast: Bool) -> Color {
            increasedContrast ? Ink.primary(.private) : messageInk
        }

        static func pickerSurface(solid: Bool, hovered: Bool = false) -> Color {
            if solid { return hovered ? Theme.hex(0x52425D) : Theme.hex(pickerSolidFillHex) }
            return hovered ? pickerHoverFill : pickerFill
        }

        static func pickerOutline(increasedContrast: Bool) -> Color {
            increasedContrast ? Card.rimIncreasedContrast(.private) : pickerBorder
        }

        static func keepForeground(increasedContrast: Bool) -> Color {
            Ink.secondary(.private, increasedContrast: increasedContrast)
        }
    }

    // MARK: - 2.7 Start Page Surface Tokens
    enum StartPage {
        static let bigFieldSolidLightHex: UInt32 = 0xFFFFFF
        static let bigFieldSolidDarkHex: UInt32 = 0x2E2E30
        static let bigFieldSolidBlackHex: UInt32 = 0x18181B
        static let bigFieldSolidPrivateHex: UInt32 = 0x2B1D3B

        static func bigFieldFill(_ mode: AppearanceMode, focused: Bool = false) -> GlassRecipe {
            switch mode {
            case .light:
                GlassRecipe(tintHex: 0xFFFFFF, tintOpacity: focused ? 0.35 : 0.30,
                            guardHex: 0xFFFFFF, guardOpacity: focused ? 0.20 : 0.10,
                            solidTopHex: bigFieldSolidLightHex, interactive: true,
                            borderColor: focused ? bigFieldFocusBorder(.light) : rgba(0x141C2D, 0.09),
                            borderWidth: focused ? 1 : OrivOutline.hairline,
                            specularTop: rgba(0xFFFFFF, 0.95),
                            increasedBorderColor: focused ? bigFieldFocusBorder(.light, increasedContrast: true) : Card.rimIncreasedContrast(.light))
            case .dark:
                GlassRecipe(tintHex: 0x4A4D56, tintOpacity: focused ? 0.35 : 0.30,
                            guardHex: 0x222630, guardOpacity: focused ? 0.20 : 0.10,
                            solidTopHex: bigFieldSolidDarkHex, interactive: true,
                            borderColor: focused ? bigFieldFocusBorder(.dark) : rgba(0xFFFFFF, 0.18),
                            borderWidth: focused ? 1 : OrivOutline.hairline,
                            specularTop: rgba(0xFFFFFF, 0.22),
                            increasedBorderColor: focused ? bigFieldFocusBorder(.dark, increasedContrast: true) : Card.rimIncreasedContrast(.dark))
            case .black:
                GlassRecipe(tintHex: 0x18181B, tintOpacity: 0.35,
                            solidTopHex: bigFieldSolidBlackHex, interactive: true,
                            borderColor: focused ? bigFieldFocusBorder(.black) : rgba(0xFFFFFF, 0.16),
                            borderWidth: focused ? 1.5 : OrivOutline.hairline,
                            increasedBorderColor: focused ? bigFieldFocusBorder(.black, increasedContrast: true) : Card.rimIncreasedContrast(.black))
            case .private:
                GlassRecipe(tintHex: 0x604676, tintOpacity: focused ? 0.35 : 0.30,
                            guardHex: 0x2B1D3B, guardOpacity: focused ? 0.20 : 0.12,
                            solidTopHex: bigFieldSolidPrivateHex, interactive: true,
                            borderColor: focused ? bigFieldFocusBorder(.private) : rgba(0xD8B4FE, 0.24),
                            borderWidth: focused ? 1 : OrivOutline.hairline,
                            specularTop: rgba(0xEBCDFF, 0.24),
                            increasedBorderColor: focused ? bigFieldFocusBorder(.private, increasedContrast: true) : Card.rimIncreasedContrast(.private))
            }
        }

        static func bigFieldFocusBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            switch mode {
            case .light: Theme.hex(Semantic.linkLightHex)
            case .dark, .black: Theme.hex(0x3B9BFF)
            case .private: increasedContrast ? Theme.hex(0xD8B4FE) : Theme.hex(0xC792F5)
            }
        }

        static func bigFieldFocusHalo(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: rgba(0x0A6CF5, 0.14)
            case .dark, .black: rgba(0x3B9BFF, 0.20)
            case .private: rgba(0xC792F5, 0.22)
            }
        }

        static func bigFieldShadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light:
                DualShadow(
                    primary: ShadowSpec(color: rgba(0x141C3C, 0.22), radius: 20, y: 10),
                    secondary: ShadowSpec(color: rgba(0x141C3C, 0.08), radius: 6, y: 2)
                )
            case .dark, .private:
                DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.55), radius: 22, y: 10))
            case .black:
                .none
            }
        }

        static let engineChipSolidLightHex: UInt32 = 0xF1F1F1
        static let engineChipSolidDarkHex: UInt32 = 0x3F3F41
        static let engineChipSolidBlackHex: UInt32 = 0x242428
        static let engineChipSolidPrivateHex: UInt32 = 0x3C2F4B

        static func engineChipFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(engineChipSolidLightHex)
                case .dark: return Theme.hex(engineChipSolidDarkHex)
                case .black: return Theme.hex(engineChipSolidBlackHex)
                case .private: return Theme.hex(engineChipSolidPrivateHex)
                }
            }
            switch mode {
            case .light: return rgba(0x000000, 0.055)
            case .dark, .private: return rgba(0xFFFFFF, 0.08)
            case .black: return Theme.hex(engineChipSolidBlackHex)
            }
        }

        static func bigFieldPlaceholderInk(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Ink.secondary(mode, increasedContrast: true) }
            switch mode {
            case .light: return Ink.tertiary(.light)
            case .dark, .black, .private: return Ink.secondary(mode)
            }
        }

        static let linkLightHex: UInt32 = 0x0058C2
        static let linkDarkHex: UInt32 = 0x60A5FA
        static let linkICLightHex: UInt32 = 0x0046A0
        static let linkICDarkHex: UInt32 = 0x93C5FD

        static func linkInk(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            switch (mode, increasedContrast) {
            case (.light, false): Theme.hex(linkLightHex)
            case (.light, true): Theme.hex(linkICLightHex)
            case (.private, _): Semantic.privateAccent(.private, increasedContrast: increasedContrast)
            case (_, false): Theme.hex(linkDarkHex)
            case (_, true): Theme.hex(linkICDarkHex)
            }
        }

        static let tileHoverSolidLightHex: UInt32 = 0xFFFFFF
        static let tileHoverSolidDarkHex: UInt32 = 0x2E323D
        static let tileHoverSolidBlackHex: UInt32 = 0x1C1C1C
        static let tileHoverSolidPrivateHex: UInt32 = 0x33263D

        static func tileHoverFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(tileHoverSolidLightHex)
                case .dark: return Theme.hex(tileHoverSolidDarkHex)
                case .black: return Theme.hex(tileHoverSolidBlackHex)
                case .private: return Theme.hex(tileHoverSolidPrivateHex)
                }
            }
            switch mode {
            case .light: return rgba(0xFFFFFF, 0.86)
            case .dark: return rgba(0xFFFFFF, 0.16)
            case .black: return Theme.hex(tileHoverSolidBlackHex)
            case .private: return rgba(0xD5AAF8, 0.20)
            }
        }

        static func tileHoverBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Card.rimIncreasedContrast(mode) }
            switch mode {
            case .light: return rgba(0x141C2D, 0.07)
            case .dark: return rgba(0xFFFFFF, 0.16)
            case .black: return Theme.hex(0x262626)
            case .private: return rgba(0xD5AAF8, 0.24)
            }
        }

        static func tileHoverShadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light: DualShadow(primary: ShadowSpec(color: rgba(0x141C2D, 0.13), radius: 2.5, y: 1))
            case .dark, .private: DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.30), radius: 3, y: 1))
            case .black: .none
            }
        }

        static func appIconShadow(_ mode: AppearanceMode) -> DualShadow {
            switch mode {
            case .light: DualShadow(primary: ShadowSpec(color: rgba(0x141C3C, 0.35), radius: 14, y: 6))
            case .dark, .private: DualShadow(primary: ShadowSpec(color: rgba(0x000000, 0.45), radius: 14, y: 6))
            case .black: .none
            }
        }

        static func appIconInnerRim(_ mode: AppearanceMode) -> Color {
            mode == .light ? rgba(0x000000, 0.08) : rgba(0xFFFFFF, 0.12)
        }

        static let frequentCardSolidLightHex: UInt32 = 0xFFFFFF
        static let frequentCardSolidDarkHex: UInt32 = 0x24262E
        static let frequentCardSolidBlackHex: UInt32 = 0x111111
        static let frequentCardSolidPrivateHex: UInt32 = 0x23192E

        static func frequentCardFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(frequentCardSolidLightHex)
                case .dark: return Theme.hex(frequentCardSolidDarkHex)
                case .black: return Theme.hex(frequentCardSolidBlackHex)
                case .private: return Theme.hex(frequentCardSolidPrivateHex)
                }
            }
            switch mode {
            case .light: return rgba(0xFFFFFF, 0.86)
            case .dark, .private: return rgba(0xFFFFFF, 0.07)
            case .black: return Theme.hex(frequentCardSolidBlackHex)
            }
        }

        static let frequentHostLightHex: UInt32 = 0x5E6370
        static let frequentHostDarkHex: UInt32 = 0x9EA5B5
        static let frequentHostBlackHex: UInt32 = 0x949494

        static func frequentHostInk(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Ink.secondary(mode, increasedContrast: true) }
            switch mode {
            case .light: return Theme.hex(frequentHostLightHex)
            case .dark: return Theme.hex(frequentHostDarkHex)
            case .black: return Theme.hex(frequentHostBlackHex)
            case .private: return Ink.secondary(.private)
            }
        }

        static func frequentRowHover(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(0xF0F2F6)
                case .dark: return Theme.hex(0x2F323E)
                case .black: return Theme.hex(0x1C1C1E)
                case .private: return Theme.hex(0x332442)
                }
            }
            switch mode {
            case .light: return rgba(0x000000, 0.05)
            case .dark: return rgba(0xFFFFFF, 0.08)
            case .black: return Theme.hex(0x1C1C1E)
            case .private: return rgba(0xD5AAF8, 0.12)
            }
        }

        static func frequentCardBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Card.rimIncreasedContrast(mode) }
            switch mode {
            case .light: return rgba(0x141C2D, 0.07)
            case .dark: return rgba(0xFFFFFF, 0.10)
            case .black: return Theme.hex(0x262626)
            case .private: return rgba(0xD5AAF8, 0.18)
            }
        }

        static func frequentCardShadow(_ mode: AppearanceMode) -> DualShadow {
            mode == .light ? DualShadow(primary: ShadowSpec(color: rgba(0x141C2D, 0.13), radius: 2.5, y: 1)) : .none
        }

        static let privateCardFill = rgba(0xD5AAF8, 0.09)
        static let privateCardBorder = rgba(0xD5AAF8, 0.25)
        static let privateCardSolidFillHex: UInt32 = 0x23192E
        static let privateCardSolidBorderHex: UInt32 = 0x6E4B8E
        static let privateCardSolidFill = Theme.hex(privateCardSolidFillHex)
        static let privateCardSolidBorder = Theme.hex(privateCardSolidBorderHex)

        static let footerLightHex: UInt32 = 0x505562
        static let footerDarkHex: UInt32 = 0x9AA2B2
        static let footerBlackHex: UInt32 = 0x949494
        static let footerPrivateHex: UInt32 = 0xB4A2CE

        static func footerInk(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return Ink.secondary(mode, increasedContrast: true) }
            switch mode {
            case .light: return Theme.hex(footerLightHex)
            case .dark: return Theme.hex(footerDarkHex)
            case .black: return Theme.hex(footerBlackHex)
            case .private: return Theme.hex(footerPrivateHex)
            }
        }

        static let keycapSolidLightHex: UInt32 = 0xE7E8EC
        static let keycapSolidDarkHex: UInt32 = 0x282A34
        static let keycapSolidBlackHex: UInt32 = 0x1C1C1E
        static let keycapSolidPrivateHex: UInt32 = 0x28232C

        static func keycapFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            if solid {
                switch mode {
                case .light: return Theme.hex(keycapSolidLightHex)
                case .dark: return Theme.hex(keycapSolidDarkHex)
                case .black: return Theme.hex(keycapSolidBlackHex)
                case .private: return Theme.hex(keycapSolidPrivateHex)
                }
            }
            switch mode {
            case .light: return rgba(0x000000, 0.055)
            case .dark, .private: return rgba(0xFFFFFF, 0.08)
            case .black: return Theme.hex(keycapSolidBlackHex)
            }
        }

        static func keycapInk(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            Ink.secondary(mode, increasedContrast: increasedContrast)
        }

        static func profileChipGradient(_ color: ProfileColor) -> LinearGradient {
            let pair: (UInt32, UInt32) = switch color {
            case .mulberry: (0xB35EC4, 0x843394)
            case .ocean: (0x2D7BE0, 0x195BB5)
            case .fern: (0x2D8A56, 0x1E683E)
            case .amber: (0xC97416, 0x9C530A)
            case .slate: (0x5D6E82, 0x3F4F61)
            }
            return LinearGradient(colors: [Theme.hex(pair.0), Theme.hex(pair.1)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }

        static let appIconOnColorHex: UInt32 = 0xFFFFFF
        static let appIconOnColor = Theme.hex(appIconOnColorHex)

        // Contrast-verified (>= 4.5:1 with white ink) macOS app-icon squircle gradients for bookmark & frequent monograms.
        static let appIconPalette: [(top: UInt32, bottom: UInt32)] = [
            (0x6E6E73, 0x48484A), // Graphite
            (0x1B72DB, 0x1452A8), // Cobalt
            (0xD4441A, 0xB83015), // Vermilion
            (0x24292F, 0x17161C), // Charcoal
            (0x5D7383, 0x3E5466), // Slate
            (0x1F7E60, 0x166149), // Emerald
            (0x6B4ED6, 0x5134B8), // Indigo
            (0xC2560E, 0x993D06), // Amber
        ]

        static func appIconGradient(for host: String) -> LinearGradient {
            let hash = host.unicodeScalars.reduce(UInt64(5381)) { (($0 << 5) &+ $0) &+ UInt64($1.value) }
            let pair = appIconPalette[Int(hash % UInt64(appIconPalette.count))]
            return LinearGradient(colors: [Theme.hex(pair.top), Theme.hex(pair.bottom)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }

        static func sampleAppIconGradient(_ index: Int) -> LinearGradient {
            switch index {
            case 0:
                LinearGradient(colors: [Theme.hex(0x4DA3FF), Theme.hex(0x1765D8)], startPoint: .topLeading, endPoint: .bottomTrailing)
            case 1:
                LinearGradient(colors: [Theme.hex(0xFF7A4D), Theme.hex(0xE8432B)], startPoint: .topLeading, endPoint: .bottomTrailing)
            case 2:
                LinearGradient(colors: [Theme.hex(0x6C8292), Theme.hex(0x42586A)], startPoint: .topLeading, endPoint: .bottomTrailing)
            default:
                LinearGradient(colors: [Theme.hex(0x24292F), Theme.hex(0x17161C)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }

    // MARK: - 2.8 Ink, Semantic Colours, and Focus Rings
    enum Ink {
        static let primaryLightHex: UInt32 = 0x14161A
        static let primaryDarkHex: UInt32 = 0xF5F6FA
        static let primaryBlackHex: UInt32 = 0xF5F5F5
        static let primaryPrivateHex: UInt32 = 0xF7F2FD

        static let secondaryLightHex: UInt32 = 0x4A4E59
        static let secondaryDarkHex: UInt32 = 0xB4BAC7
        static let secondaryBlackHex: UInt32 = 0xA3A3A3
        static let secondaryPrivateHex: UInt32 = 0xC8B7DE

        static let secondaryICLightHex: UInt32 = 0x36363B
        static let secondaryICDarkHex: UInt32 = 0xD9D9DD
        static let secondaryICBlackHex: UInt32 = 0xB8B8B8
        static let secondaryICPrivateHex: UInt32 = 0xE8D8FC

        static let tertiaryCardLightHex: UInt32 = 0x6E7380
        static let tertiaryCardDarkHex: UInt32 = 0x7E8594
        static let tertiaryCardBlackHex: UInt32 = 0x8A8A8A
        static let tertiaryCardPrivateHex: UInt32 = 0x9683B0

        // Tuned sidebar tertiary values so all 13 SidebarColor tints + Private pass >= 4.5:1
        // on panel/hover/search within the §6.3 live-glass guard <= 0.20 cap.
        static let tertiarySidebarLightHex: UInt32 = 0x4E5360
        static let tertiarySidebarDarkHex: UInt32 = 0xB4BAC7
        static let tertiarySidebarBlackHex: UInt32 = 0x8A8A8A
        static let tertiarySidebarPrivateHex: UInt32 = 0xB4A2CE

        static func primary(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: Theme.hex(primaryLightHex)
            case .dark: Theme.hex(primaryDarkHex)
            case .black: Theme.hex(primaryBlackHex)
            case .private: Theme.hex(primaryPrivateHex)
            }
        }

        static func secondary(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            switch (mode, increasedContrast) {
            case (.light, false): Theme.hex(secondaryLightHex)
            case (.light, true): Theme.hex(secondaryICLightHex)
            case (.dark, false): Theme.hex(secondaryDarkHex)
            case (.dark, true): Theme.hex(secondaryICDarkHex)
            case (.black, false): Theme.hex(secondaryBlackHex)
            case (.black, true): Theme.hex(secondaryICBlackHex)
            case (.private, false): Theme.hex(secondaryPrivateHex)
            case (.private, true): Theme.hex(secondaryICPrivateHex)
            }
        }

        static func tertiary(_ mode: AppearanceMode, onSidebar: Bool = false, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return secondary(mode, increasedContrast: true) }
            switch (mode, onSidebar) {
            case (.light, false): return Theme.hex(tertiaryCardLightHex)
            case (.light, true): return Theme.hex(tertiarySidebarLightHex)
            case (.dark, false): return Theme.hex(tertiaryCardDarkHex)
            case (.dark, true): return Theme.hex(tertiarySidebarDarkHex)
            case (.black, _): return Theme.hex(tertiaryCardBlackHex)
            case (.private, false): return Theme.hex(tertiaryCardPrivateHex)
            case (.private, true): return Theme.hex(tertiarySidebarPrivateHex)
            }
        }
    }

    enum Semantic {
        static let accentLightHex: UInt32 = 0x007AFF
        static let linkLightHex: UInt32 = 0x0A6CF5
        static let accentDarkHex: UInt32 = 0x3B82F6
        static let privateAccentLightHex: UInt32 = 0x713692
        static let privateAccentDarkHex: UInt32 = 0xD8B4FE
        static let privateAccentStrongHex: UInt32 = 0xC084FC
        static let privateAccentICLightHex: UInt32 = 0x521E70
        static let privateAccentICDarkHex: UInt32 = 0xF0DBFF

        static func accent(_ mode: AppearanceMode) -> Color {
            mode == .private ? Theme.hex(privateAccentDarkHex) : Color(nsColor: .controlAccentColor)
        }

        static func danger(_ mode: AppearanceMode) -> Color {
            mode == .light ? Theme.hex(0xB3261E) : Theme.hex(0xFF9A8F)
        }

        static func warning(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: Theme.hex(0x794900)
            case .dark, .private: Theme.hex(0xE0AA55)
            case .black: Theme.hex(0xD9A04A)
            }
        }

        static func success(_ mode: AppearanceMode) -> Color {
            mode == .light ? Theme.hex(0x1D6B3A) : Theme.hex(0x7FD99A)
        }

        static func privateAccent(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            switch (mode, increasedContrast) {
            case (.light, false): Theme.hex(privateAccentLightHex)
            case (.light, true): Theme.hex(privateAccentICLightHex)
            case (_, false): Theme.hex(privateAccentDarkHex)
            case (_, true): Theme.hex(privateAccentICDarkHex)
            }
        }
    }

    enum Focus {
        static let sidebarRingLightHex: UInt32 = 0x0F172A
        static let sidebarRingDarkHex: UInt32 = 0xFFFFFF
        static let sidebarRingPrivateHex: UInt32 = 0xF7F2FD
        static let sidebarRingWidth: CGFloat = OrivOutline.focus
        static let sidebarRingInset: CGFloat = OrivOutline.focusInset
        static let addressHaloWidth: CGFloat = 3.5

        static func sidebarRing(_ mode: AppearanceMode) -> Color {
            switch mode {
            case .light: Theme.hex(sidebarRingLightHex)
            case .dark, .black: Theme.hex(sidebarRingDarkHex)
            case .private: Theme.hex(sidebarRingPrivateHex)
            }
        }

        static func addressRing(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            Address.focusBorder(mode, increasedContrast: increasedContrast)
        }

        static func addressRingWidth(increasedContrast: Bool = false) -> CGFloat {
            increasedContrast ? OrivOutline.focus : 1.5
        }
    }

    // MARK: - Profile look editor
    enum LookEditor {
        static let swatchDiameter: CGFloat = 26
        /// The gap between a swatch and its selection ring.
        static let swatchRingGap = OrivSpacing.xs
        static let swatchColumns = 8
        static let swatchBorderLight = rgba(0x0F172A, 0.14)
        static let swatchBorderDark = rgba(0xFFFFFF, 0.18)
        static let disabledOpacity = 0.45
        /// Dark swatches stay a little stronger when dimmed, so they don't vanish in Black.
        static let disabledSwatchOpacityDark = 0.55
        static let customWheel = AngularGradient(colors: [0xFF5E7E, 0xFFAD5C, 0xF7E36D, 0x5FD49A, 0x5CA8FF, 0xB77CFF, 0xFF5E7E]
            .map(Theme.hex), center: .center)
        static let percentLabelWidth: CGFloat = 36
        static let previewHeight: CGFloat = 88
        static let previewInactiveOpacity = 0.22
        static let previewInkBarHeight: CGFloat = 3
        static let previewAddressWidthShare: CGFloat = 0.52
        static let previewAddressHeight: CGFloat = 14
        /// Graphite's Dark swatch: a neutral charcoal, since its Dark selection is the system blue.
        static let graphiteDarkSwatchHex: UInt32 = 0x4B515E
        static let previewRimOpacity = 0.35
        /// Manage Profiles grows to fit the look editor.
        static let profilesSheetHeight: CGFloat = 720
        static let previewSidebarWidth: CGFloat = 68
        static let previewDot: CGFloat = 5
        static let previewRowHeight: CGFloat = 10
        static let previewBarHeight: CGFloat = 6
        static let previewWallpaperBlur: CGFloat = 6
        static let previewWallpaperLight = LinearGradient(colors: [0xF6C28B, 0x9AD0F5, 0x6C7BD9].map(Theme.hex),
                                                          startPoint: .topLeading, endPoint: .bottomTrailing)
        static let previewWallpaperDark = LinearGradient(colors: [0x3B2A5C, 0x1F4D6B, 0x0E1A2E].map(Theme.hex),
                                                         startPoint: .topLeading, endPoint: .bottomTrailing)
        /// Hue turn from the first color to the suggested second color.
        static let secondHueOffset = 35.0
        /// A custom color starts here until one is picked.
        static let defaultCustomHex: UInt32 = 0xFF6B4A
        static let profileGlyphSize: CGFloat = 10
        static let darkCheck = Theme.hex(0x141822)
        static let lightCheck = Theme.hex(0xFFFFFF)

        /// A checkmark that reads on a swatch of this color.
        static func checkInk(on hex: UInt32) -> Color {
            Theme.ChromaticColor.luminance(hex) > 0.35 ? darkCheck : lightCheck
        }

        /// A second color a little further round the hue circle from the first.
        static func suggestedSecond(after hex: UInt32) -> UInt32 {
            let color = Theme.ChromaticColor(hex: hex)
            return Theme.ChromaticColor.hex(hue: (color.hue + secondHueOffset).truncatingRemainder(dividingBy: 360),
                                            saturation: max(color.saturation, 0.45), lightness: color.lightness)
        }

        /// The sRGB hex of a color from a color picker.
        static func hex(of color: Color) -> UInt32 {
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return defaultCustomHex }
            func channel(_ value: CGFloat) -> UInt32 { UInt32((min(1, max(0, value)) * 255).rounded()) }
            return channel(rgb.redComponent) << 16 | channel(rgb.greenComponent) << 8 | channel(rgb.blueComponent)
        }
    }

    // MARK: - ⌘T command bar
    /// The floating command bar: a sibling of the address suggestions popover, centered in the window.
    enum CommandBar {
        static let idealWidth: CGFloat = 620
        static let minWidth: CGFloat = 380
        static let horizontalMargin: CGFloat = OrivSpacing.large
        static let topOffsetFraction: CGFloat = 0.14
        static let topOffsetRange: ClosedRange<CGFloat> = 72...132
        static let bottomMargin: CGFloat = OrivSpacing.xl
        static let maxHeight: CGFloat = 468
        static let cornerRadius: CGFloat = Radius.startCard
        /// Below this panel width, hints shorten and the footer drops its Background hint.
        static let compactWidth: CGFloat = 460

        static let inputHeight: CGFloat = 48
        /// With the 24-pt icon, typed text starts where result titles do.
        static let inputGap: CGFloat = 11
        static let inputIconSize: CGFloat = 24
        static let inputIconFont: Font = .system(size: 16, weight: .medium)
        static let scopePillHeight: CGFloat = 28
        static let scopePillGap: CGFloat = 6
        static let scopePillCloseFont: Font = .system(size: 10, weight: .semibold)
        static let scopePillSymbolFont: Font = .system(size: 12, weight: .semibold)
        static let scopePillTrailingPadding: CGFloat = 2
        /// Pulls the clear button's 24-pt target past the edge so its 14-pt glyph lines up with it.
        static let clearButtonOverhang: CGFloat = -4
        static let keycapPaddingHorizontal: CGFloat = 6
        static let keycapPaddingVertical: CGFloat = 2

        static let listPadding: CGFloat = 6
        static let pageRowHeight: CGFloat = 40
        /// Every one-line row: commands, searches and addresses to open.
        static let commandRowHeight: CGFloat = 34
        static let groupDividerPaddingVertical: CGFloat = 2
        static let groupHeaderPaddingTop: CGFloat = 4
        static let groupHeaderPaddingTopAfterDivider: CGFloat = 2
        static let groupHeaderPaddingBottom: CGFloat = 2
        static let scopedEmptyHeight: CGFloat = 76
        static let footerHeight: CGFloat = 30
        static let footerKeycapPaddingHorizontal: CGFloat = 5
        static let footerKeycapPaddingVertical: CGFloat = 1
        static let recentTabsLimit = 5
        static let tabLimit = 3
        static let commandLimit = 4
        static let bookmarkLimit = 3
        static let historyLimit = 3
        static let archivedLimit = 3

        static let openScale: CGFloat = 0.97
        static let openOffsetY: CGFloat = -6

        static func width(window: CGFloat) -> CGFloat {
            let available = window - horizontalMargin * 2
            return available < minWidth ? max(1, available) : min(idealWidth, available)
        }

        static func topOffset(window: CGFloat) -> CGFloat {
            min(topOffsetRange.upperBound, max(topOffsetRange.lowerBound, window * topOffsetFraction))
        }

        static func scrim(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            if increasedContrast { return .clear }
            switch mode {
            case .light: return rgba(0x0F1420, 0.14)
            case .dark: return rgba(0x000000, 0.30)
            case .black: return rgba(0x000000, 0.48)
            case .private: return rgba(0x080410, 0.34)
            }
        }

        static func footerFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            switch (mode, solid) {
            case (.light, false): return rgba(0x0F172A, 0.025)
            case (.light, true): return Theme.hex(0xF3F5F9)
            case (.dark, false): return rgba(0xFFFFFF, 0.03)
            case (.dark, true): return Theme.hex(0x1C1F27)
            case (.black, _): return Theme.hex(0x0E0E10)
            case (.private, false): return rgba(0xD8B4FE, 0.04)
            case (.private, true): return Theme.hex(0x231538)
            }
        }
    }

    /// The ⌃Tab switcher: a list of the window's tabs, most recently used first, centred while Control is held.
    enum TabSwitcher {
        static let idealWidth: CGFloat = 440
        static let minWidth: CGFloat = 320
        static let horizontalMargin: CGFloat = OrivSpacing.large
        static let verticalMargin: CGFloat = 32
        static let maxHeight: CGFloat = 436
        /// Below this panel width the footer drops its Next hint.
        static let compactWidth: CGFloat = 380
        static let cornerRadius: CGFloat = Radius.startCard
        static let rowHeight: CGFloat = CommandBar.pageRowHeight
        static let headerHeight: CGFloat = 30
        static let headerPaddingTop: CGFloat = 10
        static let headerPaddingBottom: CGFloat = 6
        static let footerHeight: CGFloat = CommandBar.footerHeight
        static let pinSymbolFont: Font = .system(size: 11, weight: .medium)
        static let badgeSymbolFont: Font = .system(size: 12, weight: .medium)
        static let currentPillPaddingHorizontal: CGFloat = 6
        static let currentPillPaddingVertical: CGFloat = 2
        static let openScale: CGFloat = 0.97
        static let closeDuration: TimeInterval = 0.08
        static let close = Animation.easeOut(duration: closeDuration)

        static func width(window: CGFloat) -> CGFloat {
            let available = window - horizontalMargin * 2
            return available < minWidth ? max(1, available) : min(idealWidth, available)
        }

        static func height(window: CGFloat) -> CGFloat { max(rowHeight, min(maxHeight, window - verticalMargin * 2)) }
    }

    /// Two tabs side by side in one page card, split by a hairline. A short bar on the
    /// card's top edge marks the pane the toolbar acts on.
    /// A link shown over its page (Mac).
    enum LinkPreview {
        static let headerHeight: CGFloat = 40
        static let maxWidth: CGFloat = 1180
        static let sideMargin: CGFloat = 40
        static let narrowSideMargin: CGFloat = OrivSpacing.medium
        static let narrowPage: CGFloat = 760
        static let topMargin: CGFloat = OrivSpacing.small
        static let bottomMargin: CGFloat = OrivSpacing.large
        /// Below this the header drops its labels and keeps its symbols.
        static let labelledHeaderWidth: CGFloat = 560
        static let siteIconSize: CGFloat = 16

        static func width(page: CGFloat) -> CGFloat {
            min(maxWidth, max(0, page - 2 * (page < narrowPage ? narrowSideMargin : sideMargin)))
        }
    }

    /// A compact window for one page (Mac).
    enum SmallWindow {
        /// The close, minimize and zoom buttons at the start of its header.
        static let windowButtonsWidth: CGFloat = 86
    }

    enum SplitView {
        /// Below two of these the window shows only the focused pane.
        static let minPaneWidth: CGFloat = 320
        static let snapTolerance: CGFloat = 6
        static let keyboardStep: Double = 0.05
        static let dividerLineWidth: CGFloat = OrivOutline.hairline * 2
        static let dividerLineWidthIncreasedContrast: CGFloat = OrivOutline.enhanced
        static let dividerHitWidth: CGFloat = Frame.sidebarCardGap
        static let dividerHandleWidth: CGFloat = 3
        static let dividerHandleHeight: CGFloat = 32
        static let dividerHandleDragHeight: CGFloat = 36
        static let focusBarHeight: CGFloat = 2
        static let focusBarHeightIncreasedContrast: CGFloat = 3
        /// The bar clears the card's corner on the outer side, and the divider on the inner side.
        static let focusBarOuterInset: CGFloat = Radius.pageCard
        static let focusBarInnerInset: CGFloat = OrivSpacing.small
        static let paneSymbolFont: Font = .system(size: 12, weight: .medium)
        static let sidebarSymbolFont: Font = .system(size: 11, weight: .medium)
        /// The tab beside the selected one wears the selection, faded; more when hovered.
        static let sidebarPartnerOpacity: Double = 0.45
        static let sidebarPartnerHoverOpacity: Double = 0.7

        // Dragging a sidebar tab over the page previews the half it would open in.
        static let dropPreviewOuterInset: CGFloat = OrivSpacing.small
        /// Half the gutter either side of the split line.
        static let dropPreviewDividerInset: CGFloat = OrivSpacing.xs
        /// Nests inside the page card's corner at the outer inset.
        static let dropPreviewCornerRadius: CGFloat = Radius.control
        static let dropPreviewHiddenScale: CGFloat = 0.985
        static let dropPreviewPillGap: CGFloat = 6
        static let dropPreviewPillPaddingHorizontal: CGFloat = 12
        static let dropPreviewPillPaddingVertical: CGFloat = 7
        static let dropPreviewSolidExtraOpacity: Double = 0.06

        static func dropPreviewBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            Focus.addressRing(mode, increasedContrast: increasedContrast)
        }
        static func dropPreviewBorderWidth(increasedContrast: Bool = false) -> CGFloat {
            Focus.addressRingWidth(increasedContrast: increasedContrast)
        }
        /// A light tint that keeps the page under it readable; a little stronger without transparency.
        static func dropPreviewFill(_ mode: AppearanceMode, solid: Bool = false) -> Color {
            let extra = solid ? dropPreviewSolidExtraOpacity : 0
            return switch mode {
            case .light: rgba(Semantic.accentLightHex, 0.12 + extra)
            case .dark, .black: rgba(Semantic.accentDarkHex, 0.18 + extra)
            case .private: rgba(0xC084FC, 0.18 + extra)
            }
        }

        static func focusBarHeight(increasedContrast: Bool) -> CGFloat {
            increasedContrast ? focusBarHeightIncreasedContrast : focusBarHeight
        }
        static func dividerWidth(increasedContrast: Bool) -> CGFloat {
            increasedContrast ? dividerLineWidthIncreasedContrast : dividerLineWidth
        }
        static func focusBar(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            Focus.addressRing(mode, increasedContrast: increasedContrast)
        }
        static func divider(_ mode: AppearanceMode, hovering: Bool = false, dragging: Bool = false,
                            increasedContrast: Bool = false) -> Color {
            if dragging { return Focus.addressRing(mode, increasedContrast: increasedContrast) }
            // Strong enough to read between two pages of either brightness.
            if hovering { return Ink.tertiary(mode, increasedContrast: increasedContrast) }
            return Toolbar.divider(mode, increasedContrast: increasedContrast)
        }
        static func dividerHandle(_ mode: AppearanceMode, dragging: Bool = false, increasedContrast: Bool = false) -> Color {
            if dragging { return Focus.addressRing(mode, increasedContrast: increasedContrast) }
            return increasedContrast ? Card.rimIncreasedContrast(mode) : Ink.tertiary(mode)
        }
        static func sidebarPartnerOpacity(hovered: Bool) -> Double { hovered ? sidebarPartnerHoverOpacity : sidebarPartnerOpacity }
        static func sidebarPartnerBorder(_ mode: AppearanceMode, increasedContrast: Bool = false) -> Color {
            increasedContrast ? Card.rimIncreasedContrast(mode) : Sidebar.activeBorder(mode)
        }

        /// The leading pane's width share once both panes keep `minPaneWidth`, or nil when they can't.
        static func fraction(_ fraction: Double, width: CGFloat) -> Double? {
            guard width >= minPaneWidth * 2 + dividerHitWidth else { return nil }
            let least = Double(minPaneWidth / width)
            return min(max(fraction, least), 1 - least)
        }
    }

    // MARK: - 3.1 Radius Ladder
    enum Radius {
        static let sidebarFavicon: CGFloat = 5
        static let tabHint: CGFloat = 5
        static let accessory: CGFloat = 6
        static let profileAvatar: CGFloat = 7
        static let profileTile: CGFloat = 7
        static let control: CGFloat = 8
        static let sidebarSearch: CGFloat = 9
        static let row: CGFloat = 10
        static let pageCard: CGFloat = 12
        static let startAppIcon: CGFloat = 12.5
        static let sidebar: CGFloat = 14
        static let startCard: CGFloat = 16
        static let privateCard: CGFloat = 20
        static let bigField: CGFloat = 26
        static let capsule = Capsule()
    }

    // MARK: - 3.2 Window Frame, Insets, and Fullscreen
    enum Frame {
        static let windowInset: CGFloat = 8
        static let sidebarCardGap: CGFloat = 8
        static let expandedReservation: CGFloat = SidebarLayout.width + windowInset + sidebarCardGap // 272
        static let railReservation: CGFloat = SidebarLayout.railWidth + windowInset + sidebarCardGap // 88
        static let fullscreenInset: CGFloat = 8
        static let webpageFullscreenInset: CGFloat = 0

        static func expandedReservation(sidebarWidth: CGFloat) -> CGFloat {
            sidebarWidth + windowInset + sidebarCardGap
        }
    }

    // MARK: - 3.3 Sidebar, Rail, and Traffic Lights (Q1, Q2, Q3 applied)
    enum SidebarLayout {
        static let width: CGFloat = 256
        static let widthRange: ClosedRange<CGFloat> = 220...360
        static let railWidth: CGFloat = 72 // Q2
        static let innerPaddingHorizontal: CGFloat = 8
        static let innerPaddingBottom: CGFloat = 8
        static let innerPaddingTop: CGFloat = 0
        // Q1: Sidebar titlebar (52 pt) and toolbar band (52 pt) share one horizontal centre line at y = 34 pt.
        static let titlebarHeight: CGFloat = 52
        static let lightsLeading: CGFloat = 22
        static let lightsRailLeading: CGFloat = 17
        static let lightsCenterY: CGFloat = 34 // 8 pt windowInset + 26 pt half of 52 pt titlebar
        static let lightsSpacing: CGFloat = 20
        static let lightDiameter: CGFloat = 12
        static let lightGap: CGFloat = 8
        static let toggleSize: CGFloat = 28
        static let profileHeight: CGFloat = 34
        static let profileBottomMargin: CGFloat = 6
        static let profileAvatarSize: CGFloat = 22
        static let profileAvatarSymbolSize: CGFloat = 12
        static let searchHeight: CGFloat = 30
        static let searchBottomMargin: CGFloat = 14
        static let searchPaddingHorizontal: CGFloat = 9
        static let searchInnerGap: CGFloat = 7
        static let sectionHeight: CGFloat = 22
        static let sectionBottomMargin: CGFloat = 5
        static let sectionTotalHeight: CGFloat = sectionHeight + sectionBottomMargin
        static let sectionPaddingHorizontal: CGFloat = 8
        // Q3: Adaptive columns with 52 pt minimum tile width and 40 pt height (4 cols at 256 pt, up to 6 at 360 pt).
        static let pinMinWidth: CGFloat = 52
        static let pinColumns: Int = 4
        static let pinMaxColumns: Int = 6
        static let pinHeight: CGFloat = 40
        static let pinGap: CGFloat = 6
        static let pinBottomMargin: CGFloat = 16
        static let pinIconSize: CGFloat = 18
        static let pinIconMaxSize: CGFloat = 20
        static let tabRowHeight: CGFloat = 34
        static let tabRowGap: CGFloat = 2
        static let tabRowPaddingHorizontal: CGFloat = 8
        static let tabRowInnerGap: CGFloat = 9
        static let tabFaviconSize: CGFloat = 18
        static let loadingRingSize: CGFloat = 16
        /// The site icon inside the loading ring.
        static let loadingIconSize: CGFloat = 10
        static let accessoryVisual: CGFloat = 20
        static let accessoryHitTarget: CGFloat = 24
        static let newTabHeight: CGFloat = 34
        static let newTabTopMargin: CGFloat = 6
        static let newTabLeadingPadding: CGFloat = 8
        static let profileDotSize: CGFloat = 7
        /// The rounded square behind the current or hovered profile in the sidebar switcher.
        static let profileTileSize: CGFloat = 24
        /// A profile's symbol in the sidebar switcher.
        static let profileIconSize: CGFloat = 12
        /// A profile's emoji in the icon picker.
        static let profileTileEmojiSize: CGFloat = 17
        /// A profile's emoji in the sidebar switcher.
        static let profileSwitcherEmojiSize: CGFloat = 13.5
        static let profileDotGap: CGFloat = 10
        /// Each profile's slot in the switcher; slots spread apart as the sidebar allows.
        static let profileDotItemWidth: CGFloat = 26
        static let profileTileMinGap: CGFloat = 4
        static let profileTileMaxGap: CGFloat = 20
        /// Padding at either end of the row once it scrolls.
        static let profileTileOverflowInset: CGFloat = 4
        /// An edge of the row fades over this width while more profiles are scrolled past it.
        static let profileTileOverflowFadeWidth: CGFloat = 20
        static let profileDotsPaddingTop: CGFloat = 6
        static let profileDotsPaddingBottom: CGFloat = 6
        static let profileDotHitTarget: CGFloat = 28
        static let footerHeight: CGFloat = 40
        static let footerPaddingTop: CGFloat = 6
        static let footerGap: CGFloat = 4
        static let footerButtonSize: CGFloat = 32
        static let footerIconSize: CGFloat = 15
        static let downloadDotSize: CGFloat = 6
        static let railItemSize = CGSize(width: 42, height: 36)
        static let railFaviconSize: CGFloat = 22
    }

    // MARK: - 3.4 Toolbar, Address Capsule, Suggestions, and Handoff Bar (Q1 applied)
    enum ToolbarLayout {
        // Q1: Toolbar band inside page card is 52 pt (centres at y = 34 pt from window top with 8 pt inset).
        static let overlayHeight: CGFloat = 52
        static let innerHeight: CGFloat = 36
        static let paddingHorizontal: CGFloat = 14
        static let groupHeight: CGFloat = 34
        static let groupPadding: CGFloat = 3
        static let groupGap: CGFloat = 2
        static let buttonSize: CGFloat = 28
        static let dividerSize = CGSize(width: 0.5, height: 14)
        static let dividerMarginHorizontal: CGFloat = 1
        static let shieldDotSize: CGFloat = 5
        static let shieldDotInset: CGFloat = 5
        static let addressRestWidth: CGFloat = 520
        static let addressMinWidth: CGFloat = 230
        static let addressRestHeight: CGFloat = 34
        static let addressRestPaddingHorizontal: CGFloat = 5
        static let addressInlineIconSize: CGFloat = 24
        static let addressSideSlotWidth: CGFloat = 48
        static let addressFocusWidth: CGFloat = 576
        static let addressFocusHeight: CGFloat = 36
        static let addressFocusLeadingPadding: CGFloat = 10
        static let addressFocusTrailingPadding: CGFloat = 6
        static let addressFocusGap: CGFloat = 8
        static let addressFocusIconWidth: CGFloat = 16
        static let addressTabHintPaddingHorizontal: CGFloat = 6
        static let addressTabHintPaddingVertical: CGFloat = 2
        static let privatePillHeight: CGFloat = 24
        static let privatePillPaddingHorizontal: CGFloat = 9
        static let privatePillGap: CGFloat = 5
        static let progressHeight: CGFloat = 2
        static let progressHorizontalInset: CGFloat = 16
        static let suggestionsWidth: CGFloat = 576
        static let suggestionsTopGap: CGFloat = 7
        static let suggestionsPadding: CGFloat = 8
        static let suggestionGroupPaddingTop: CGFloat = 6
        static let suggestionGroupPaddingBottom: CGFloat = 4
        static let suggestionDividerPaddingVertical: CGFloat = 5
        static let suggestionRowHeight: CGFloat = 46
        static let suggestionRowPaddingHorizontal: CGFloat = 10
        static let suggestionRowGap: CGFloat = 11
        static let suggestionTextGap: CGFloat = 1
        static let suggestionChipGap: CGFloat = 6
        static let suggestionIconSize: CGFloat = 24
        static let suggestionSearchRowHeight: CGFloat = 38
        static let suggestionAlreadyOpenPaddingHorizontal: CGFloat = 9
        static let suggestionAlreadyOpenPaddingVertical: CGFloat = 3
        static let suggestionReturnChipPaddingHorizontal: CGFloat = 7
        static let suggestionReturnChipPaddingVertical: CGFloat = 2
        static let suggestionEnginePillPaddingHorizontal: CGFloat = 8
        static let suggestionEnginePillPaddingVertical: CGFloat = 2
        static let handoffHeight: CGFloat = 44
        static let handoffTopOffset: CGFloat = 58
        static let handoffTopGap: CGFloat = handoffTopOffset - overlayHeight
        static let handoffBottomGap: CGFloat = OrivSpacing.small
        static let handoffHorizontalInset: CGFloat = 24
        static let handoffLeadingPadding: CGFloat = 14
        static let handoffTrailingPadding: CGFloat = 10
        static let handoffGap: CGFloat = 12
        static let handoffMediumGap: CGFloat = 10
        static let handoffCompactGap: CGFloat = OrivSpacing.small
        static let handoffControlHeight: CGFloat = 26
        static let handoffPickerDotSize: CGFloat = 8
        static let handoffPickerPaddingHorizontal: CGFloat = 9
        static let handoffPickerInnerGap: CGFloat = 6
        static let handoffMovePaddingHorizontal: CGFloat = 11
        static let handoffDismissPaddingHorizontal: CGFloat = 6
        static let handoffDismissInnerGap: CGFloat = 5
        static let handoffMessageMinWidth: CGFloat = 120
        static let handoffMessageIdealWidth: CGFloat = 132
        static let handoffCompactMessageMinWidth: CGFloat = 72
        static let handoffCompactMessageIdealWidth: CGFloat = 80
    }

    // MARK: - 3.5 Start Page Geometry (Mac-only; Q8 applied)
    enum StartLayout {
        static let columnWidth: CGFloat = 724
        static let columnMinWidth: CGFloat = 280
        static let columnMinHorizontalMargin: CGFloat = 24
        static let headerTopMargin: CGFloat = 150
        static let headerMinTopMargin: CGFloat = 68
        static let shortWindowHeightThreshold: CGFloat = 760
        static let shortWindowMinHeight: CGFloat = 520
        static let profileChipAvatar: CGFloat = 18
        static let profileChipGap: CGFloat = 8
        static let titleTopGap: CGFloat = 8
        static let bigFieldSize = CGSize(width: 724, height: 52)
        static let bigFieldTopMargin: CGFloat = 26
        static let bigFieldLeadingPadding: CGFloat = 18
        static let bigFieldTrailingPadding: CGFloat = 10
        static let bigFieldGap: CGFloat = 12
        static let bigFieldTextHeight: CGFloat = 26
        static let engineChipHeight: CGFloat = 32
        static let engineChipPaddingHorizontal: CGFloat = 12
        static let engineChipGap: CGFloat = 6
        static let engineChipIconSize: CGFloat = 12
        static let sectionTopGap: CGFloat = 44
        static let sectionContentTopGap: CGFloat = 10
        static let bookmarkColumns: Int = 8
        static let bookmarkCompactColumns: Int = 4
        static let bookmarkAccessibilityColumns: Int = 2
        static let bookmarkWrapCardWidth: CGFloat = 772
        static let bookmarkGap: CGFloat = 8
        static let bookmarkIconSize: CGFloat = 52
        static let bookmarkTilePaddingTop: CGFloat = 12
        static let bookmarkTilePaddingHorizontal: CGFloat = 4
        static let bookmarkTilePaddingBottom: CGFloat = 10
        static let bookmarkTileGap: CGFloat = 8
        static let frequentCardPadding: CGFloat = 6
        static let frequentCardRowGap: CGFloat = 2
        static let frequentColumns: Int = 2
        static let frequentCollapseCardWidth: CGFloat = 600
        static let frequentRowHeight: CGFloat = 40
        static let frequentRowPaddingHorizontal: CGFloat = 10
        static let frequentRowGap: CGFloat = 10
        static let frequentFaviconSize: CGFloat = 20
        static let frequentFaviconRadius: CGFloat = 4.8
        static let privateCardTopGap: CGFloat = 40
        static let privateCardPaddingVertical: CGFloat = 22
        static let privateCardPaddingHorizontal: CGFloat = 26
        static let privateCardColumns: Int = 2
        static let privateCardRowGap: CGFloat = 10
        static let privateCardColumnGap: CGFloat = 34
        static let privateCardHeadingBottomGap: CGFloat = 4
        static let privateCardItemTopMargin: CGFloat = 8
        static let privateCardItemGap: CGFloat = 10
        static let privateCardItemTextGap: CGFloat = 2
        static let privateCardIconSize: CGFloat = 16
        static let emptyStatePaddingVertical: CGFloat = 28
        static let emptyStatePaddingHorizontal: CGFloat = 24
        static let footerBottomInset: CGFloat = 22
        static let footerGap: CGFloat = 22
        static let footerCompactGap: CGFloat = 14
        static let footerWrapCardWidth: CGFloat = 560
        static let keycapPaddingVertical: CGFloat = 1
        static let keycapPaddingHorizontal: CGFloat = 5
        static let keycapTrailingMargin: CGFloat = 5

        static func columnWidth(for cardWidth: CGFloat) -> CGFloat {
            let available = max(0, cardWidth - 2 * columnMinHorizontalMargin)
            return min(columnWidth, max(min(columnMinWidth, available), available))
        }

        static let heroTitleLineHeight: CGFloat = 35

        /// The start page's header margin: narrow cards wrap bookmarks to two rows,
        /// so they use the compact margin whatever their height.
        static func pageTopMargin(for cardSize: CGSize, hasTopBars: Bool) -> CGFloat {
            cardSize.width < bookmarkWrapCardWidth
                ? headerTopMargin(for: .zero, hasTopBars: hasTopBars)
                : headerTopMargin(for: cardSize.height, hasTopBars: hasTopBars)
        }

        /// Where the big field sits before the start page reports its measured slot.
        static func bigFieldTop(for cardSize: CGSize, hasTopBars: Bool) -> CGFloat {
            pageTopMargin(for: cardSize, hasTopBars: hasTopBars) + profileChipAvatar + titleTopGap
                + heroTitleLineHeight + bigFieldTopMargin
        }

        static func headerTopMargin(for cardHeight: CGFloat, hasTopBars: Bool = false) -> CGFloat {
            let base: CGFloat
            if cardHeight >= shortWindowHeightThreshold {
                base = headerTopMargin
            } else {
                let span = max(1, shortWindowHeightThreshold - shortWindowMinHeight)
                let fraction = max(0, min(1, (cardHeight - shortWindowMinHeight) / span))
                base = headerMinTopMargin + (headerTopMargin - headerMinTopMargin) * fraction
            }
            return hasTopBars ? max(OrivSpacing.xl, base - ToolbarLayout.overlayHeight) : base
        }
    }

    // MARK: - 4.1 Typography
    // Named `Typography` instead of `Type` because Swift always resolves `.Type` as a metatype.
    enum Typography {
        static let startHeroTitle: Font = .system(size: 30, weight: .bold)
        static let startHeroTracking: CGFloat = -0.5
        static let startBigField: Font = .system(size: 16, weight: .regular)
        static let addressFocused: Font = .system(size: 13.5, weight: .regular)
        static let addressFocusedTyped: Font = .system(size: 13.5, weight: .medium)
        static let addressRest: Font = .system(size: 13, weight: .medium)
        static let sidebarProfile: Font = .system(size: 13, weight: .semibold)
        static let sidebarRowActive: Font = .system(size: 13, weight: .semibold)
        static let sidebarRow: Font = .system(size: 13, weight: .regular)
        static let sidebarNewTab: Font = .system(size: 13, weight: .medium)
        static let startSectionHeader: Font = .system(size: 13, weight: .semibold)
        static let startBody: Font = .system(size: 13, weight: .regular)
        static let handoffMessage: Font = .system(size: 12.5, weight: .regular)
        static let handoffAppName: Font = .system(size: 12.5, weight: .semibold)
        static let detail: Font = .system(size: 12, weight: .regular)
        static let detailSemibold: Font = .system(size: 12, weight: .semibold)
        static let suggestionURL: Font = .system(size: 11.5, weight: .regular)
        static let sectionLabel: Font = .system(size: 11, weight: .semibold)
        static let sectionCount: Font = .system(size: 11, weight: .medium).monospacedDigit()
        static let shortcutHint: Font = .system(size: 10.5, weight: .medium).monospacedDigit()
        static let shortcutHintBold: Font = .system(size: 10.5, weight: .semibold).monospacedDigit()
        static let suggestionAlreadyOpenArrow: Font = .system(size: 10, weight: .semibold)
        static let suggestionSearchSymbol: Font = .system(size: 13, weight: .medium)
        static let suggestionEnginePill: Font = .system(size: 11, weight: .regular)
        static let addressFocusSearchIcon: Font = .system(size: 14, weight: .medium)
        static let startBigFieldSearchIcon: Font = .system(size: 16, weight: .regular)
        static let startProfileChipSymbol: Font = .system(size: 10, weight: .semibold)
        static let startPrivateChipIcon: Font = .system(size: 15, weight: .medium)
        static let startPrivateCardIcon: Font = .system(size: 15, weight: .regular)
        static let startFooter: Font = .system(size: 11, weight: .regular)
        static let startKeycap: Font = .system(size: 11, weight: .medium).monospacedDigit()
        static let frequentFaviconMonogram: Font = .system(size: 11, weight: .bold)
        static let appIconMonogram: Font = .system(size: 28, weight: .bold)
        static let tightTracking: CGFloat = -0.065
        static let labelTracking: CGFloat = 0.22
    }

    // MARK: - 4.2 Motion
    enum Motion {
        static let quickDuration: TimeInterval = 0.10
        static let standardDuration: TimeInterval = 0.20
        static let reducedDuration: TimeInterval = 0.15
        static let popoverReducedDuration: TimeInterval = 0.12
        static let profileSettleDuration: TimeInterval = 0.30
        static let profileSettleMass: CGFloat = 1
        static let profileSettleStiffness: CGFloat = 320
        static let profileSettleDamping: CGFloat = 34
        static let reflowDuration: TimeInterval = 0.15

        static let quick = Animation.easeOut(duration: quickDuration)
        static let standard = Animation.easeInOut(duration: standardDuration)
        static let standardReduced = Animation.easeInOut(duration: reducedDuration)
        static let addressFocus = Animation.spring(response: 0.24, dampingFraction: 0.88)
        /// Start page <-> toolbar: the capsule moves home in one frame, then fades in from
        /// this opacity, with the start page fading in on the same curve.
        static let addressSwitchStartOpacity: Double = 0.35
        static let addressSwitchFade = Animation.easeOut(duration: 0.14)
        static let addressSwitchFadeReduced = Animation.easeOut(duration: 0.1)
        static func addressSwitchFade(reduceMotion: Bool) -> Animation { reduceMotion ? addressSwitchFadeReduced : addressSwitchFade }
        static let addressMorph = Animation.timingCurve(0.2, 0.85, 0.25, 1.0, duration: 0.22)
        static let addressMorphReduced = Animation.easeInOut(duration: reducedDuration)
        static let popover = Animation.spring(response: 0.22, dampingFraction: 0.92)
        static let popoverReduced = Animation.easeInOut(duration: popoverReducedDuration)
        static let progressStepDuration: TimeInterval = 0.18
        static let splitDropAppear = Animation.easeOut(duration: 0.14)
        static let splitDropSwitch = Animation.spring(response: 0.22, dampingFraction: 0.88)
        static func splitDropAppear(reduceMotion: Bool) -> Animation { reduceMotion ? addressSwitchFadeReduced : splitDropAppear }
        static func splitDropSwitch(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : splitDropSwitch }
        /// One turn of a loading ring.
        static let tabLoadingDuration: TimeInterval = 0.90

        static func quick(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : quick }
        static func standard(reduceMotion: Bool) -> Animation { reduceMotion ? standardReduced : standard }
        static func standardGeometry(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : standard }
        static func addressFocus(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : addressFocus }
        static func addressMorph(reduceMotion: Bool) -> Animation { reduceMotion ? addressMorphReduced : addressMorph }
        static func addressMorphGeometry(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : addressMorph }
        static func popover(reduceMotion: Bool) -> Animation { reduceMotion ? popoverReduced : popover }
        static func caFadeDuration(reduceMotion: Bool) -> TimeInterval { reduceMotion ? reducedDuration : standardDuration }
    }
}

extension EnvironmentValues {
    @Entry var v3AppearanceMode: OrivMacV3.AppearanceMode = .light
}

extension View {
    func orivV3Glass<S: InsettableShape>(_ recipe: OrivMacV3.GlassRecipe, in shape: S, forceSolid: Bool = false) -> some View {
        modifier(OrivMacV3.GlassModifier(recipe: recipe, shape: shape, forceSolid: forceSolid))
    }

    func orivV3Shadow(_ shadow: OrivMacV3.DualShadow) -> some View {
        modifier(OrivMacV3.DualShadowModifier(shadow: shadow))
    }
}
#endif

#if os(macOS)
/// Marks drawn over a web page, which can be any color, so they're the same in every appearance.
enum OrivPageMark {
    static let shade = NSColor.black.withAlphaComponent(0.32)
    static let line = NSColor.white
    static let lineEdge = NSColor.black.withAlphaComponent(0.55)
    static let label = NSColor.black.withAlphaComponent(0.78)
    static let labelEdge = NSColor.white.withAlphaComponent(0.18)
    static let labelText = NSColor.white
}
#endif

#if os(macOS)
extension Theme {
    static let chatGPTForeground = hex(0xFFFFFF)
    static let chatGPTBackground = hex(0x000000)
}
#endif
