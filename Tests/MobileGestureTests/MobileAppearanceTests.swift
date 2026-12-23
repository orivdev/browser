import SwiftUI
import XCTest
import BrowserCore
import BrowserEngine
@testable import OrivMobile

/// A profile's own appearance on an iPhone set to the other one.
@MainActor final class MobileAppearanceTests: XCTestCase {
    func testDarkProfileKeepsItsPrivateStartPageDarkOnALightIPhone() async throws {
        let profiles = MobileProfiles(forceEphemeral: true), controller = profiles.current
        defer { controller.session.shutdown(); profiles.continuity.shutdown() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        XCTAssertEqual(scene.traitCollection.userInterfaceStyle, .light, "The simulator stands in for a light iPhone")
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: AppearanceRoot(profiles: profiles))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        try await Task.sleep(for: .milliseconds(800))
        controller.appearance = .dark
        controller.session.addTab(isPrivate: true)
        try await eventually("the private start page is dark", timeout: 10, poll: .milliseconds(250)) {
            try self.lightRows(of: window) == 0
        }
    }

    /// Rows that are light just inside the left edge of the card, clear of its text.
    private func lightRows(of window: UIWindow) throws -> Int {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let picture = try XCTUnwrap(UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }.cgImage)
        let width = picture.width, height = picture.height, column = Int(OrivSpacing.larger) + 6
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (0..<height).filter { pixels[($0 * width + column) * 4 + 1] > 128 }.count
    }
}

private struct AppearanceRoot: View {
    let profiles: MobileProfiles
    var body: some View {
        MobileBrowserView(controller: profiles.current, profiles: profiles).id(profiles.current.profileID)
            .browserAppearance(profiles.current.appearance, followsPage: true).environment(\.scenePhase, .active)
    }
}
