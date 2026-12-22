import Foundation

/// A username and password the person just sent to a page, held only until they decide
/// whether to save it. Never written to disk in this form.
public struct VaultSubmission: Sendable, Equatable {
    public let page: URL
    public let username: String
    public let password: String

    public init(page: URL, username: String, password: String) {
        self.page = page
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
    }
}

extension VaultSubmission: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultSubmission(\(page.host() ?? "?"), password: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["page": page], displayStyle: .struct) }
}

/// What saving a submission would do. The vault compares passwords itself, so deciding
/// whether to offer a save never hands a stored password to the caller.
public enum VaultSubmissionPlan: Equatable, Sendable {
    /// Already saved exactly like this: offer nothing.
    case unchanged(UUID)
    /// A login saved without a username (a strong password used on a sign-up form)
    /// now learns it. Done quietly, without asking.
    case addUsername(UUID)
    /// Same account, new password: offer to update.
    case updatePassword(UUID)
    /// Offer to save a new login.
    case new
}

public extension Vault {
    func plan(for submission: VaultSubmission) -> VaultSubmissionPlan? {
        guard !isLocked, !submission.password.isEmpty, VaultSite.origin(of: submission.page) != nil else { return nil }
        let candidates = itemIDs.compactMap(item)
            .filter { $0.kind == .login && !$0.isDeleted }
            .compactMap { item in VaultSite.bestMatch(item.sites, page: submission.page).map { (item, $0) } }
            .sorted { ($0.1, $0.0.modifiedAt) > ($1.1, $1.0.modifiedAt) }
            .map(\.0)
        let username = submission.username
        func sameAccount(_ item: VaultItem) -> Bool {
            item.username.compare(username, options: [.caseInsensitive]) == .orderedSame
        }
        if username.isEmpty {
            // A password on its own, such as the second page of a sign-in: it either matches a
            // saved login or, when the site has exactly one, is that login's new password.
            if let same = candidates.first(where: { $0.password == submission.password }) { return .unchanged(same.id) }
            return candidates.count == 1 ? .updatePassword(candidates[0].id) : .new
        }
        if let same = candidates.first(where: { sameAccount($0) && $0.password == submission.password }) {
            return .unchanged(same.id)
        }
        if let unnamed = candidates.first(where: { $0.username.isEmpty && $0.password == submission.password }) {
            return .addUsername(unnamed.id)
        }
        if let account = candidates.first(where: sameAccount) { return .updatePassword(account.id) }
        return .new
    }

    /// Keeps a strong password the moment Oriv puts it into a page's form, so it's never lost if
    /// the page fails or the person ignores the prompt after sending it. A new account is saved
    /// at once. For a login that already has a password the saved one stays in use, because the
    /// website may refuse the change, and the new one waits next to it.
    func keepGenerated(_ submission: VaultSubmission) throws {
        switch plan(for: submission) {
        case .new: try save(submission, as: .new)
        case .updatePassword(let id):
            guard var item = item(id) else { return }
            item.setPendingPassword(submission.password, at: now())
            try persist(item)
        case .unchanged, .addUsername, nil: return
        }
    }

    /// Carries out a plan the person accepted (or `addUsername`, which needs no asking).
    @discardableResult
    func save(_ submission: VaultSubmission, as plan: VaultSubmissionPlan) throws -> VaultEntry? {
        switch plan {
        case .unchanged:
            return nil
        case .addUsername(let id):
            try update(id, with: VaultEdit(username: submission.username))
            return entry(id)
        case .updatePassword(let id):
            var edit = VaultEdit(password: submission.password)
            if !submission.username.isEmpty, entry(id)?.username.isEmpty == true { edit.username = submission.username }
            try update(id, with: edit)
            return entry(id)
        case .new:
            guard let origin = VaultSite.origin(of: submission.page) else { throw VaultAccessError.siteMismatch }
            return try add(VaultEdit(sites: [origin], username: submission.username, password: submission.password))
        }
    }
}
