import Foundation

/// Links on a page that belong to another app, such as mailto: or an app's own scheme.
public enum ExternalAppLink {
    /// Never handed over: what a browser opens itself or keeps to itself, and schemes macOS answers by opening
    /// files, connecting to servers or shells, or running scripts.
    private static let refused: Set<String> = [
        "http", "https", "javascript", "data", "blob", "file", "about", "ws", "wss", "view-source", "resource",
        "webkit-extension", "safari-extension", "safari-web-extension", "chrome", "chrome-extension", "moz-extension", "x-webkit-css",
        "applescript", "help", "x-help-action", "x-help-script", "shortcuts", "workflow", "ssh", "telnet", "x-man-page",
        "ftp", "ftps", "sftp", "smb", "cifs", "afp", "nfs", "webdav", "dav", "davs", "vnc",
    ]

    /// Whether the person may be asked to open this link in another app.
    public static func mayOpen(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty, !url.isFileURL else { return false }
        return !refused.contains(scheme) && !scheme.hasPrefix("oriv")
    }

    /// Links that hand over the secret behind verification codes. Oriv Passwords takes them when it's on.
    public static func setsUpCodes(_ url: URL) -> Bool {
        ["otpauth", "otpauth-migration"].contains(url.scheme?.lowercased())
    }
}
