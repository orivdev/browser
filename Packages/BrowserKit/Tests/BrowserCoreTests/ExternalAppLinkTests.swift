import Foundation
import Testing
@testable import BrowserCore

struct ExternalAppLinkTests {
    @Test(arguments: ["mailto:ana@example.com", "tel:+15550100", "sms:+15550100", "facetime:ana@example.com", "example-app://signed-in?code=1",
                      "com.example.app:/callback", "zoommtg://example.com/join", "otpauth://totp/x?secret=a"])
    func otherAppsMayBeAsked(_ address: String) throws {
        #expect(ExternalAppLink.mayOpen(try #require(URL(string: address))))
    }
    @Test(arguments: ["https://example.com", "HTTP://example.com", "javascript:alert(1)", "JavaScript:alert(1)", "data:text/html,a", "blob:https://example.com/1",
                      "file:///Applications", "FILE:///etc/hosts", "about:blank", "oriv:settings", "oriv-internal://x", "webkit-extension://a/b",
                      "applescript://com.apple.scripteditor?action=new", "shortcuts://run-shortcut?name=x", "ssh://example.com", "smb://example.com/a",
                      "x-help-script://a", "ftp://example.com", "vnc://example.com"])
    func theseNeverAre(_ address: String) throws {
        #expect(!ExternalAppLink.mayOpen(try #require(URL(string: address))))
    }
}
