import Foundation
import OrivVault

/// Words for security warnings, shared by Mac and iPhone.
extension VaultSecurityIssue {
    var title: String {
        isLeaked ? "Compromised Password" : isReused ? "Reused Password" : "Weak Password"
    }

    /// A row's second line.
    var summary: String {
        if isLeaked { return "Found in a data leak" }
        if isReused { return reusedWith == 1 ? "Also used on 1 other login" : "Also used on \(reusedWith) other logins" }
        return "Easy to guess"
    }

    var explanation: String {
        var lines: [String] = []
        if isLeaked {
            lines.append("This password appeared in a data leak, so attackers may try it. Change it now.")
            if isReused {
                lines.append(reusedWith == 1 ? "It’s also used on another login, which puts that account at risk too."
                             : "It’s also used on \(reusedWith) other logins, which puts those accounts at risk too.")
            }
        } else if isReused {
            lines.append(reusedWith == 1
                ? "This password is also used on another login. If either website leaks it, both accounts are at risk."
                : "This password is also used on \(reusedWith) other logins. If any of those websites leaks it, all of them are at risk.")
            if isWeak { lines.append("It’s also short, common or follows a pattern, so it’s easy to guess.") }
        } else if isWeak {
            lines.append("This password is short, common or follows a pattern, so it’s easy to guess.")
        }
        return lines.joined(separator: " ")
    }

    var symbol: String {
        isLeaked ? "exclamationmark.shield.fill" : isReused ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle.fill"
    }
}

extension Dictionary where Value == VaultSecurityIssue {
    var hasLeaks: Bool { values.contains(where: \.isLeaked) }
}

extension VaultEntry {
    /// The website's standard page for changing a password, which redirects to the right place on
    /// sites that support it and lands on the home page otherwise.
    var changePasswordURL: URL? {
        guard let site = sites.first, var components = URLComponents(string: site) else { return nil }
        components.path = "/.well-known/change-password"
        return components.url
    }

    /// When an item in Recently Deleted goes for good.
    var removalDate: Date? { deletedAt?.addingTimeInterval(Vault.recentlyDeletedLifetime) }

    /// “30 days left”, “1 day left”, “Last day”.
    func removalText(now: Date = .now) -> String {
        guard let removalDate else { return "" }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now),
                                                   to: Calendar.current.startOfDay(for: removalDate)).day ?? 0
        return switch days {
        case ...0: "Last day"
        case 1: "1 day left"
        default: "\(days) days left"
        }
    }
}

enum PasswordsSecurityText {
    static let leakCheckTitle = "Detect Compromised Passwords"
    static let leakCheckDetail = "Checks your passwords against Have I Been Pwned’s list of known data leaks. Your passwords and websites never leave this device: Oriv sends only the first 5 characters of each password’s one-way hash, which thousands of passwords share, and looks for matches here."

    static func status(_ status: OrivPasswords.LeakCheckStatus) -> String? {
        switch status {
        case .idle: nil
        case .checking: "Checking…"
        case .checked(let date): "Checked \(date.recency)"
        case .failed: "Some passwords couldn’t be checked. Oriv will try again."
        }
    }

    static func count(_ issues: [UUID: VaultSecurityIssue]) -> String {
        issues.count == 1 ? "1 password needs attention" : "\(issues.count) passwords need attention"
    }

    /// Where a permanent delete reaches: every device with iCloud, or just this one.
    @MainActor static func everywhere(_ passwords: OrivPasswords) -> String {
        passwords.hasCloud ? "all your devices" : PasswordDevice.this
    }
}
