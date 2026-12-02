import BrowserCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
extension ProfileIcon {
    /// A symbol takes the surrounding font and color. An emoji is drawn at `pointSize` in its own
    /// colors, as an image, so it also works in menus that only accept images.
    func image(pointSize: CGFloat) -> Image {
        switch kind {
        case .symbol(let name): Image(systemName: name)
        case .emoji(let value):
            #if os(macOS)
            Image(nsImage: Self.emojiImage(value, pointSize: pointSize))
            #else
            Image(uiImage: Self.emojiImage(value, pointSize: pointSize))
            #endif
        }
    }

    #if os(iOS)
    /// For UIKit menus.
    func uiImage(pointSize: CGFloat = 17) -> UIImage? {
        switch kind {
        case .symbol(let name): UIImage(systemName: name)
        case .emoji(let value): Self.emojiImage(value, pointSize: pointSize)
        }
    }
    #endif

    #if os(macOS)
    private static let cache = NSCache<NSString, NSImage>()
    static func emojiImage(_ value: String, pointSize: CGFloat) -> NSImage {
        let key = "\(value)|\(pointSize)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let text = NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: pointSize)])
        let bounds = text.boundingRect(with: NSSize(width: pointSize * 4, height: pointSize * 4), options: [.usesLineFragmentOrigin])
        let side = ceil(max(bounds.width, bounds.height))
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            text.draw(at: NSPoint(x: (rect.width - bounds.width) / 2, y: (rect.height - bounds.height) / 2)); return true
        }
        image.accessibilityDescription = value
        cache.setObject(image, forKey: key)
        return image
    }
    #else
    private static let cache = NSCache<NSString, UIImage>()
    static func emojiImage(_ value: String, pointSize: CGFloat) -> UIImage {
        let key = "\(value)|\(pointSize)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let text = NSAttributedString(string: value, attributes: [.font: UIFont.systemFont(ofSize: pointSize)])
        let bounds = text.boundingRect(with: CGSize(width: pointSize * 4, height: pointSize * 4), options: [.usesLineFragmentOrigin], context: nil)
        let side = ceil(max(bounds.width, bounds.height))
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            text.draw(at: CGPoint(x: (side - bounds.width) / 2, y: (side - bounds.height) / 2))
        }
        image.accessibilityLabel = value
        cache.setObject(image, forKey: key)
        return image
    }
    #endif
}

/// A profile's icon in the surrounding font: a symbol in the current color, or an emoji.
struct ProfileIconView: View {
    let icon: ProfileIcon

    var body: some View {
        switch icon.kind {
        case .symbol(let name): Image(systemName: name)
        case .emoji(let value): Text(verbatim: value).fixedSize()
        }
    }
}
