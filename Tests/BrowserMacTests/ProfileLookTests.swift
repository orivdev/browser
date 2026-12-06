import BrowserCore
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor final class ProfileLookTests: XCTestCase {
    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let x = Theme.ChromaticColor.luminance(a), y = Theme.ChromaticColor.luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// Custom colors take each role's luminance from the reference preset, so text, selection and
    /// rim contrast never fall below the preset's (allowing for 8-bit rounding).
    func testCustomColorsKeepTheReferencePresetsContrastForEveryHue() {
        let samples: [UInt32] = stride(from: 0.0, to: 360.0, by: 15).flatMap { hue in
            [(1.0, 0.5), (0.6, 0.35), (0.9, 0.85), (0.1, 0.5)].map { saturation, lightness in
                Theme.ChromaticColor.hex(hue: hue, saturation: saturation, lightness: lightness)
            }
        } + [0xFFFFFF, 0x000000, 0x808080, 0xFFFF00, 0x00FFFF]
        for dark in [false, true] {
            let reference = Theme.SidebarChromaticTokens.customReference(dark: dark)
            for hex in samples {
                let tokens = Theme.SidebarChromaticTokens.custom(hex, dark: dark)
                for (role, value, referenceValue) in [("top", tokens.top, reference.top), ("bottom", tokens.bottom, reference.bottom),
                                                      ("active", tokens.active, reference.active),
                                                      ("opaqueActive", tokens.opaqueActive, reference.opaqueActive)] {
                    let expected = contrast(reference.ink, referenceValue)
                    XCTAssertGreaterThanOrEqual(contrast(tokens.ink, value), expected * 0.97,
                                                String(format: "%06X %@ %@", hex, dark ? "dark" : "light", role))
                    XCTAssertGreaterThanOrEqual(contrast(tokens.ink, value), 4.5, String(format: "%06X %@", hex, role))
                }
            }
        }
    }

    func testCustomTokensFollowTheChosenHue() {
        let red = Theme.ChromaticColor(hex: Theme.SidebarChromaticTokens.custom(0xFF0000, dark: false).active)
        let green = Theme.ChromaticColor(hex: Theme.SidebarChromaticTokens.custom(0x00C000, dark: true).active)
        XCTAssertLessThan(min(red.hue, 360 - red.hue), 10)
        XCTAssertEqual(green.hue, 120, accuracy: 10)
    }

    func testSeeThroughMapsToGlassLevelAndBackdropOpacity() {
        var look = SidebarLook()
        XCTAssertEqual(look.level, .balanced, "New looks keep today's default glass")
        XCTAssertEqual(look.backdropOpacity, 1, "and today's opaque window")
        look.seeThrough = 0
        XCTAssertEqual(look.level, .high)
        XCTAssertEqual(look.backdropOpacity, 1)
        look.seeThrough = 1
        XCTAssertEqual(look.level, .balanced)
        XCTAssertEqual(look.backdropOpacity, SidebarLook.minimumBackdropOpacity, accuracy: 0.001)
        look.seeThrough = 0.6
        XCTAssertLessThan(look.backdropOpacity, 1)
        XCTAssertGreaterThan(look.backdropOpacity, SidebarLook.minimumBackdropOpacity)
        look.style = .flat
        XCTAssertEqual(look.level, .solid)
        XCTAssertEqual(look.backdropOpacity, 1, "Flat never shows the desktop")
    }

    func testFirstPartOfTheSliderLightensTheGlassSmoothly() {
        for mode in [OrivMacV3.AppearanceMode.light, .dark] {
            var look = SidebarLook(color: .ocean)
            look.seeThrough = 0
            let high = look.sidebarRecipe(profile: nil, mode: mode, level: .high)
            look.seeThrough = 0.1
            let middle = look.sidebarRecipe(profile: nil, mode: mode, level: look.level)
            look.seeThrough = SidebarLook.balancedThreshold
            let balanced = look.sidebarRecipe(profile: nil, mode: mode, level: look.level)
            XCTAssertEqual(look.level, .balanced)
            XCTAssertLessThan(middle.tintOpacity + middle.guardOpacity, high.tintOpacity + high.guardOpacity,
                              "10% is lighter than 0% in \(mode)")
            XCTAssertGreaterThan(middle.tintOpacity + middle.guardOpacity,
                                 balanced.tintOpacity + balanced.guardOpacity,
                                 "and still heavier than Balanced, so contrast stays above Balanced's")
            XCTAssertEqual(middle.tintHex, high.tintHex)
        }
    }

    func testLooksSaveAndMigrateFromTheMacWideGlassSetting() throws {
        let suite = "ProfileLookTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(SidebarColor.rose.rawValue, forKey: SidebarColor.preferenceKey)
        XCTAssertEqual(SidebarLook.saved(defaults, legacyGlass: .solid), SidebarLook(style: .flat, color: .rose))
        XCTAssertEqual(SidebarLook.saved(defaults, legacyGlass: .high).seeThrough, 0)
        XCTAssertEqual(SidebarLook.saved(defaults, legacyGlass: nil).seeThrough, SidebarLook.balancedThreshold)

        let look = SidebarLook(style: .glass, color: .custom, customColor: 0x12AB34, secondColor: 0xABCDEF, seeThrough: 0.7)
        look.save(to: defaults)
        XCTAssertEqual(SidebarLook.saved(defaults, legacyGlass: .solid), look, "A saved look ignores the old setting")
        XCTAssertEqual(look.activeCustomColor, 0x12AB34)

        var cleared = look
        cleared.secondColor = nil
        cleared.color = .sky
        cleared.save(to: defaults)
        let reread = SidebarLook.saved(defaults, legacyGlass: nil)
        XCTAssertNil(reread.secondColor)
        XCTAssertEqual(reread.customColor, 0x12AB34, "The custom color is kept for later")
        XCTAssertNil(reread.activeCustomColor)

        defaults.set(SidebarColor.custom.rawValue, forKey: SidebarColor.preferenceKey)
        defaults.removeObject(forKey: SidebarLook.customColorKey)
        XCTAssertEqual(SidebarLook.saved(defaults, legacyGlass: nil).color, .graphite, "Custom without a color falls back")
    }

    func testBackdropTintOnlyWhenTheLookHasColor() {
        XCTAssertNil(SidebarLook().backdropTint(profile: .ocean, dark: false), "Graphite keeps the default backdrop")
        XCTAssertNotNil(SidebarLook(color: .sky).backdropTint(profile: .ocean, dark: false))
        XCTAssertNotNil(SidebarLook(color: .profile).backdropTint(profile: .ocean, dark: true))
        let second = SidebarLook(secondColor: 0xFF8800).backdropTint(profile: .ocean, dark: false)
        XCTAssertEqual(second?.second, Theme.SidebarChromaticTokens.custom(0xFF8800, dark: false))
    }

    func testProfilesSaveAndReadAnotherProfilesLookWithoutLoadingIt() throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let suite = "ProfileLookTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        profiles.savedPreferencesOverride = { _ in defaults }
        let work = try profiles.create(name: "Work", color: .fern, symbol: .work)
        let chrome = ProfileChrome(appearance: .dark, look: SidebarLook(style: .flat, color: .amber, secondColor: 0x336699))
        profiles.setChrome(chrome, for: work)
        XCTAssertEqual(profiles.savedChrome(for: work), chrome)

        var active = profiles.savedChrome(for: profiles.active)
        active.look.color = .lavender
        profiles.setChrome(active, for: profiles.active)
        XCTAssertEqual(profiles.controller.sidebarLook.color, .lavender, "The loaded profile's controller takes the change")
    }
}
