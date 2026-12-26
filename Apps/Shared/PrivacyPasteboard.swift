import BrowserCore
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor enum PrivacyPasteboard {
    #if os(macOS)
    /// Whether the clipboard took it.
    @discardableResult
    static func copy(_ url: URL, original: Bool = false, to pasteboard: NSPasteboard = .general) -> Bool {
        let value = original ? url : URLCleaner.clean(url)
        pasteboard.clearContents()
        let took = pasteboard.writeObjects([value as NSURL])
        return pasteboard.setString(value.absoluteString, forType: .string) && took
    }

    /// Text that isn’t secret, such as a summary. Passwords go through `SecretPasteboard`.
    @discardableResult
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
    #else
    /// iOS doesn’t say whether the clipboard took it.
    @discardableResult
    static func copy(_ url: URL, original: Bool = false) -> Bool {
        UIPasteboard.general.url = original ? url : URLCleaner.clean(url)
        return true
    }

    /// Text that isn’t secret, such as a summary. Passwords go through `SecretPasteboard`.
    @discardableResult
    static func copy(_ text: String) -> Bool {
        UIPasteboard.general.string = text
        return true
    }
    #endif
}
