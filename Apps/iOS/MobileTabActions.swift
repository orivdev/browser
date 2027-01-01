import SwiftUI
import Observation
import BrowserCore
import BrowserEngine
import WebKit

extension MobileController {
    /// Closing asks, as on the Mac, only when something couldn't be brought back: text you typed and
    /// haven't sent, several private tabs, or more tabs than Recently Closed keeps. Close All always asks.
    func closeNeedsConfirmation(_ ids: [UUID], confirmAll: Bool = false) -> Bool {
        confirmAll || session.closeRisk(ids, leaving: leavingTabs) != nil
    }
    /// A page closed itself. A regular one goes without asking; Recently Closed has it.
    func closeByPage(_ tab: BrowserTab) {
        if tab.isPrivate { close([tab.id]) } else { finishClosing([tab.id]) }
    }
    private func finishClosing(_ ids: [UUID], keeping kept: UUID? = nil) {
        session.closeTabs(ids, keeping: kept)
        ids.forEach(tabPresentation.remove)
    }
    func close(_ ids: [UUID], keeping kept: UUID? = nil, confirmAll: Bool = false, beforeClosing: (() -> Bool)? = nil, completion: (() -> Void)? = nil,
               animation: ((@escaping () -> Void) -> Void)? = nil, cancelled: (() -> Void)? = nil) {
        let open = Set(session.tabs.map(\.id))
        var seen = Set<UUID>()
        let ids = ids.filter { open.contains($0) && seen.insert($0).inserted }, closing = seen
        guard !ids.isEmpty else { completion?(); return }
        let privateTabs = session.tabs.contains { closing.contains($0.id) && $0.isPrivate }
        let risk = session.closeRisk(ids, leaving: leavingTabs)
        let operation = { [weak self] in
            guard let self else { return }
            leavingTabs.formUnion(closing)
            let finish = { [weak self] in
                self?.leavingTabs.subtract(closing)
                guard let self else { cancelled?(); return }
                // While the question was open, the tab that stays can have closed itself, and others been pinned.
                let others = kept.map { Set(self.session.otherTabIDs($0)) }
                let ids = ids.filter { others?.contains($0) != false }
                guard !ids.isEmpty, beforeClosing?() != false else { cancelled?(); return }
                finishClosing(ids, keeping: kept)
                completion?()
            }
            if let animation { animation(finish) } else { finish() }
        }
        guard confirmAll || risk != nil else { operation(); return }
        guard closeConfirmation == nil, let presenter = MobileWebDelegate.presenter,
              !(presenter is UIAlertController) else { cancelled?(); return }
        let title = confirmAll ? (privateTabs ? "Close All Private Tabs?" : "Close All Tabs?") : risk?.title ?? "Close Tabs?"
        let message = if let risk { risk.message }
            else if privateTabs { "Private tabs can’t be reopened from History or Recently Closed." }
            else { "This closes \(ids.count) tabs. You can reopen them from Recently Closed Tabs." }
        // At the bottom, like every other question before something goes. A tap beside it cancels.
        let alert = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
        alert.popoverPresentationController?.sourceView = presenter.view
        alert.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 80, width: 1, height: 1)
        closeConfirmation = alert
        pendingTabClose = MobileTabCloseConfirmation(confirm:operation,cancel:cancelled ?? {})
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in self?.resolveTabClose(confirm:false) })
        alert.addAction(UIAlertAction(title: confirmAll ? "Close All Tabs" : ids.count == 1 ? OrivStrings.closeTab : "Close Tabs", style: .destructive) { [weak self] _ in
            self?.resolveTabClose(confirm:true)
        })
        presenter.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }
    func resolveTabClose(confirm:Bool) {
        let request = pendingTabClose
        pendingTabClose = nil; closeConfirmation = nil
        request?.resolve(confirm:confirm)
    }
    func closeAllTabs() { close(session.tabsInSelectedMode.map(\.id), confirmAll: true) }
    func closeOtherTabs(_ tab: BrowserTab) {
        guard session.tabs.contains(where: { $0 === tab }) else { return }
        close(session.otherTabIDs(tab.id), keeping: tab.id)
    }
    func pasteAddress(search: Bool = false) {
        // No pasteboard contents are read while constructing a menu.
        guard let text = UIPasteboard.general.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        perform("open what you copied") {
            if search { session.selectedTab?.navigate(to: session.settings.searchEngine.searchURL(text)) }
            else { try session.navigate(text) }
        }
    }
    /// `tab` is the page the items come from. The share sheet closes with it.
    func share(_ items: [Any], of tab: UUID? = nil, sourceView: UIView? = nil, finished: (() -> Void)? = nil) {
        guard session.isProfileActive, sheet == nil, tab.map(isOpen) != false else { finished?(); return }
        if let presenter = MobileWebDelegate.idlePresenter { share(items, of: tab, from: presenter, sourceView: sourceView, finished: finished); return }
        // The menu that asked for this may still be closing.
        Task { @MainActor [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, session.isProfileActive, sheet == nil, tab.map(isOpen) != false else { break }
                if let presenter = MobileWebDelegate.idlePresenter { share(items, of: tab, from: presenter, sourceView: sourceView, finished: finished); return }
            }
            finished?()
        }
    }
    private func share(_ items: [Any], of tab: UUID?, from presenter: UIViewController, sourceView: UIView?, finished: (() -> Void)?) {
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        var pending = finished, closed = false
        let isClosed = { closed }
        let finish = { let callback = pending; pending = nil; callback?() }
        // Cancelling a chosen action returns to the sheet, which hasn't finished yet.
        activity.completionWithItemsHandler = { action, completed, _, _ in if completed || action == nil { finish() } }
        activity.popoverPresentationController?.sourceView = sourceView ?? presenter.view
        activity.popoverPresentationController?.sourceRect = sourceView?.bounds ?? CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
        presenter.present(activity, animated: !UIAccessibility.isReduceMotionEnabled)
        pageCover = tab.map { MobilePageCover(tab: $0, controller: activity, closed: { closed = true; finish() }) }
        // UIKit opens this sheet a moment later, so only one that never opened is given up. Its page can go before that.
        Task { @MainActor [weak activity] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(50))
                if let presenting = activity?.presentingViewController {
                    if isClosed() { presenting.dismiss(animated: false) }
                    return
                }
            }
            finish()
        }
    }
    func move(_ tab: BrowserTab, to profile: BrowserProfile, keepPrivate: Bool = false) {
        guard let profiles, let url = tab.url,
              let profile = profiles.profiles.first(where: { $0.id == profile.id }),
              profiles.canMove(tab, from: self, to: profile, keepPrivate: keepPrivate) else { return }
        let selection = session.selectedTabID, revision = tab.documentRevision
        close([tab.id], beforeClosing: { [weak self, weak profiles] in
            guard let self, let profiles, tab.url == url, tab.documentRevision == revision,
                  session.selectedTabID == selection,
                  profiles.canMove(tab, from: self, to: profile, keepPrivate: keepPrivate) else { return false }
            if profileID != profile.id { profiles.select(profile) }
            guard profiles.current.profileID == profile.id else { return false }
            sheet = nil
            profiles.current.session.addTab(url: url, isPrivate: tab.isPrivate && keepPrivate)
            return true
        })
    }
}

struct MobileMoveTabMenu: View {
    let controller: MobileController
    let profiles: MobileProfiles
    let tab: BrowserTab

    private var others: [BrowserProfile] { available.filter { $0.id != controller.profileID } }
    private var available: [BrowserProfile] { profiles.profiles.filter { $0.archivedAt == nil } }
    private var destinations: [BrowserProfile] { tab.isPrivate ? available : others }
    private var canMove: Bool { ExternalLinkRouting.movableURL(tab.url) != nil && !destinations.isEmpty }
    private var keepTitle: String { "Keep Private in…" }

    var body: some View {
        Menu("Move to Profile", systemImage: "person.crop.circle") {
            buttons(destinations)
            if tab.isPrivate && !others.isEmpty {
                Section(keepTitle) { buttons(others, keepPrivate: true) }
            }
        }.disabled(!canMove)
    }
    private func buttons(_ choices: [BrowserProfile], keepPrivate: Bool = false) -> some View {
        ForEach(choices) { profile in
            Button { controller.move(tab, to: profile, keepPrivate: keepPrivate) } label: {
                Label { Text(profile.name) } icon: { profile.displayIcon.image(pointSize: 17) }
            }
        }
    }
    var menu: UIMenu {
        func actions(_ choices: [BrowserProfile], keepPrivate: Bool = false) -> [UIMenuElement] {
            choices.map { profile in
                UIAction(title: profile.name, image: profile.displayIcon.uiImage(), attributes: canMove ? [] : .disabled) { _ in
                    controller.move(tab, to: profile, keepPrivate: keepPrivate)
                }
            }
        }
        var children = actions(destinations)
        if tab.isPrivate && !others.isEmpty {
            children.append(UIMenu(title: keepTitle, options: .displayInline, children: actions(others, keepPrivate: true)))
        }
        return UIMenu(title: "Move to Profile", image: UIImage(systemName: "person.crop.circle"), children: children)
    }
}

struct MobileHistoryMenu: View {
    let tab: BrowserTab?
    let forward: Bool
    var body: some View {
        if let tab {
            let items = forward ? tab.webView.backForwardList.forwardList : tab.webView.backForwardList.backList.reversed()
            if items.isEmpty { Text("No \(forward ? "forward" : "back") history") }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Button(item.title ?? URLDisplay.site(item.url) ?? item.url.absoluteString) { tab.go(to: item) }
            }
        }
    }
}

extension MobileController {
    /// The whole page, for the share sheet, where it can be saved to Photos or Files, or for a printer.
    enum PageCopy { case picture, pdf, print }
    func copyPage(as copy: PageCopy) {
        guard !isMakingPicture, let tab = session.selectedTab, tab.url != nil else { return }
        let revision = tab.documentRevision, title = tab.displayTitle
        isMakingPicture = true
        Task { @MainActor [weak self, weak tab] in
            guard let self else { return }
            defer { isMakingPicture = false }
            guard let tab, session.selectedTab === tab, tab.documentRevision == revision, session.isProfileActive else { return }
            do { try await handOver(PageShot.whole(tab.webView), as: copy, of: tab, revision: revision, title: title) }
            catch {
                if session.selectedTab === tab, tab.documentRevision == revision, session.isProfileActive {
                    fail(copy == .print ? "print the page" : "save the page", error)
                }
            }
        }
    }
    /// A page that didn't fit is only handed over once the person knows.
    func handOver(_ shot: PageShot, as copy: PageCopy, of tab: BrowserTab, revision: Int, title: String) async throws {
        let paper = Self.paper
        let (data, isCutShort) = try await Task.detached(priority: .userInitiated) {
            guard copy == .picture else { return (try shot.pdf(paper: paper, margin: 28, title: title), shot.isCutShort) }
            let picture = try shot.picture()
            return (picture.png, picture.isCutShort)
        }.value
        guard session.selectedTab === tab, tab.documentRevision == revision, session.isProfileActive, sheet == nil,
              let presenter = MobileWebDelegate.idlePresenter else { return }
        guard isCutShort else { try open(data, as: copy, of: tab.id, title: title); return }
        // Only the picture is too short when the page itself was read to its end.
        let hasWholePDF = !shot.isCutShort
        let part = shot.isTooWide ? "left" : "top"
        let alert = UIAlertController(title: "Only the \(part) of this page", message: hasWholePDF
            ? "This page is too long for one picture, so it holds the top part. Save as PDF keeps the whole page."
            : "This page is very \(shot.isTooWide ? "wide" : "long"), so only its \(part) part can be \(copy == .print ? "printed" : "saved").", preferredStyle: .alert)
        func choice(_ title: String, _ action: @escaping @MainActor (MobileController) async throws -> Void) {
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self, weak tab] _ in
                Task { @MainActor in
                    // The alert has to be gone before anything else opens.
                    for _ in 0..<20 where MobileWebDelegate.idlePresenter == nil { try? await Task.sleep(for: .milliseconds(50)) }
                    guard let self, let tab, self.session.selectedTab === tab, self.session.isProfileActive else { return }
                    let task = copy == .print ? "print the page" : "save the page"
                    guard tab.documentRevision == revision else { self.fail(task, "The page changed in the meantime. Try again."); return }
                    guard self.sheet == nil, MobileWebDelegate.idlePresenter != nil else { return }
                    do { try await action(self) } catch { self.fail(task, error) }
                }
            })
        }
        if hasWholePDF {
            choice("Save as PDF") { [weak tab] controller in
                guard let tab, !controller.isMakingPicture else { return }
                controller.isMakingPicture = true
                defer { controller.isMakingPicture = false }
                try await controller.handOver(shot, as: .pdf, of: tab, revision: revision, title: title)
            }
        }
        choice("\(copy == .print ? "Print" : "Save") \(part.capitalized) Part") { [id = tab.id] in try $0.open(data, as: copy, of: id, title: title) }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        presenter.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
        pageCover = MobilePageCover(tab: tab.id, controller: alert)
    }
    /// The share sheet, or iOS's print screen.
    private func open(_ data: Data, as copy: PageCopy, of tab: UUID, title: String) throws {
        if copy == .print { printPage(data, title: title); return }
        let folder = URL.temporaryDirectory.appending(path: "OrivPicture", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: Self.pictureName(title, ending: copy == .pdf ? "pdf" : "png"))
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        // Nothing of the page stays behind once the sheet closes.
        share([file], of: tab) { try? FileManager.default.removeItem(at: folder) }
    }
    /// The sheets are already laid out, so iOS shows and prints them as they are.
    private func printPage(_ data: Data, title: String) {
        let printer = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general; info.jobName = title
        printer.printInfo = info
        printer.printingItem = data
        printer.present(animated: !UIAccessibility.isReduceMotionEnabled)
    }
    /// US Letter where it's the usual paper, and A4 everywhere else.
    static var paper: CGSize {
        ["US", "CA", "MX", "PH", "CO", "CL", "VE"].contains(Locale.current.region?.identifier) ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
    }
    static func pictureName(_ title: String, ending: String = "png") -> String {
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines))
            .joined(separator: " ").trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return (safe.isEmpty ? "Page" : String(safe.prefix(80))) + "." + ending
    }

    func isOpen(_ tab: UUID) -> Bool { session.tabs.contains { $0.id == tab } }

    /// Show Page Source: the selected page's current markup, read on this iPhone and kept in memory.
    @discardableResult func showPageSource() -> Task<Void, Never>? {
        guard let tab = session.selectedTab else { return nil }
        let revision = tab.documentRevision
        return Task { @MainActor [weak self, weak tab] in
            guard let self, let tab, session.selectedTab === tab, tab.documentRevision == revision, session.isProfileActive else { return }
            do {
                let source = try await PageSourceService.source(of: tab)
                guard session.selectedTab === tab, session.isProfileActive, tab.documentRevision == revision, sheet == nil else { return }
                pageSource = source
                sheet = .source
            } catch {
                if session.selectedTab === tab, tab.documentRevision == revision, session.isProfileActive, sheet == nil { fail("show the page source", error) }
            }
        }
    }

    /// A button route to the image commands for people who do not use a hold gesture.
    func showPageImages() {
        guard let tab = session.selectedTab, let adapter = tab.webView.uiDelegate as? MobileWebDelegate else { return }
        let revision = tab.documentRevision
        Task { @MainActor [weak self, weak tab, weak adapter] in
            guard let self, let tab else { return }
            do {
                let result = try await tab.webView.callAsyncJavaScript("return Array.from(document.images).slice(0,100).map(i=>({image:i.currentSrc||i.src,title:i.alt||'',link:i.closest('a[href]')?.href||''}))", arguments: [:], in: nil, contentWorld: .world(name: "OrivContext"))
                guard session.selectedTabID == tab.id, tab.documentRevision == revision, session.isProfileActive else { return }
                let items = (result as? [[String: String]] ?? []).enumerated().compactMap { index, item in
                    item["image"].flatMap(URL.init(string:)).map { image in
                        MobilePageImageList.Item(id: index, title: item["title"].flatMap { $0.isEmpty ? nil : $0 } ?? "Image \(index + 1)", image: image,
                                                 link: item["link"].flatMap(URL.init(string:)).flatMap { AddressResolver.isWebURL($0) ? $0 : nil })
                    }
                }
                guard sheet == nil else { return }
                pageImages = MobilePageImageList(tab: tab.id, items: items) { [weak self, weak tab, weak adapter] item in
                    Task { @MainActor in
                        // The sheet has to be gone before the page can show a menu.
                        try? await Task.sleep(for: .milliseconds(350))
                        guard let self, let tab, self.session.selectedTab === tab, tab.documentRevision == revision,
                              self.session.isProfileActive, self.sheet == nil else { return }
                        adapter?.showImageMenu(image: item.image, link: item.link, point: CGPoint(x: tab.webView.bounds.midX, y: tab.webView.bounds.midY), in: tab.webView)
                    }
                }
                sheet = .images
            } catch { fail("list the images", error) }
        }
    }
}

/// A bottom-bar menu attaches above its source, leaving the address visible.
struct MobileAddressMenuSource: UIViewRepresentable {
    let controller: MobileController
    let profiles: MobileProfiles
    let tab: BrowserTab?
    var compact = false
    let action: () -> Void
    func makeUIView(context: Context) -> MobileAddressMenuButton { MobileAddressMenuButton(frame: .zero) }
    func updateUIView(_ button: MobileAddressMenuButton, context: Context) {
        button.tap = action
        button.tintColor = .label
        let cue = tab.map { ConnectionCue($0) }
        let state = [tab?.isPrivate == true ? OrivStrings.privateBrowsing : nil, cue.flatMap { $0.showsInCapsule ? $0.label : nil }].compactMap(\.self)
        button.accessibilityValue = state.isEmpty ? nil : state.joined(separator: ", ")
        button.accessibilityIdentifier = compact ? "browserCompactAddress" : "browserAddressDisplay"
        button.accessibilityLabel = compact ? "Expand browser controls, \(tab?.hostname ?? "Oriv")" : "Address and search, \(tab?.url?.absoluteString ?? "new tab")"
        func item(_ title: String, _ symbol: String, disabled: Bool = false, destructive: Bool = false, _ perform: @escaping () -> Void) -> UIAction {
            item(title, image: UIImage(systemName: symbol), disabled: disabled, destructive: destructive, perform)
        }
        func item(_ title: String, image: UIImage?, disabled: Bool = false, destructive: Bool = false, _ perform: @escaping () -> Void) -> UIAction {
            UIAction(title: title, image: image, attributes: destructive ? .destructive : disabled ? .disabled : []) { _ in perform() }
        }
        func group(_ children: [UIMenuElement]) -> UIMenu { UIMenu(options: .displayInline, children: children) }
        let copy = item(OrivStrings.copyLink, "doc.on.doc", disabled: tab?.url == nil) { if let url = tab?.url { controller.copyLink(url) } }
        let original = item("Copy Original Link", "link", disabled: tab?.url == nil) { if let url = tab?.url { controller.copyLink(url, original: true) } }
        var groups = [group([copy, original,
            item("Paste and Go", "doc.on.clipboard") { controller.pasteAddress() },
            item("Paste and Search", "magnifyingglass") { controller.pasteAddress(search: true) }
        ])]
        var sharing: [UIMenuElement] = [item("Share", "square.and.arrow.up", disabled: tab?.url == nil) { if let url = tab?.url { controller.share([URLCleaner.clean(url)], of: tab?.id) } }]
        if let tab {
            sharing.append(MobileMoveTabMenu(controller: controller, profiles: profiles, tab: tab).menu)
            sharing.append(MobileSendDestinations(url: tab.url, title: tab.title, isPrivate: tab.isPrivate, controller: controller, profiles: profiles)
                .menu(controller: controller, profiles: profiles))
            groups.append(group(sharing))
            groups.append(group([
                item(OrivStrings.closeTab, "xmark", destructive: true) { controller.close([tab.id]) },
                item("Close All Tabs", "xmark.square", destructive: true) { controller.closeAllTabs() }
            ]))
        } else { groups.append(group(sharing)) }
        button.menu = UIMenu(children: groups)
    }
}

/// History uses the same native, above-bar menu anchor as the address menu.
/// A one-row SwiftUI Menu can otherwise overlap its source and lose taps there.
struct MobileHistoryMenuSource: UIViewRepresentable {
    let tab: BrowserTab?
    let forward: Bool
    func makeUIView(context:Context) -> MobileAddressMenuButton { MobileAddressMenuButton(frame:.zero) }
    func updateUIView(_ button:MobileAddressMenuButton,context:Context) {
        button.accessibilityLabel = forward ? "Forward" : "Back"
        button.isEnabled = forward ? tab?.canGoForward == true : tab?.canGoBack == true
        button.tap = { if forward { tab?.goForward() } else { tab?.goBack() } }
        button.menuProvider = { [weak tab] in
            guard let tab, tab.isInstantiated else { return UIMenu(children:[]) }
            let items = forward ? tab.webView.backForwardList.forwardList : Array(tab.webView.backForwardList.backList.reversed())
            return UIMenu(children:items.map { item in
                UIAction(title:item.title ?? URLDisplay.site(item.url) ?? item.url.absoluteString) { _ in
                    #if DEBUG
                    MobileTransitionMetrics.note("history-action",["forward":forward,"belongs":(tab.webView.backForwardList.backList + tab.webView.backForwardList.forwardList).contains { $0 === item }])
                    #endif
                    tab.go(to:item)
                }
            })
        }
    }
}

final class MobileAddressMenuButton: UIControl {
    var menu: UIMenu?
    var menuProvider: (() -> UIMenu?)?
    var tap: (() -> Void)?
    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        isContextMenuInteractionEnabled = true
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func tapped() { tap?() }
    override func accessibilityActivate() -> Bool { tap?(); return true }
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        let menu = menuProvider?() ?? menu
        let configuration = UIContextMenuConfiguration(actionProvider: { _ in menu })
        configuration.preferredMenuElementOrder = .fixed
        return configuration
    }
    override func menuAttachmentPoint(for configuration: UIContextMenuConfiguration) -> CGPoint {
        CGPoint(x: bounds.midX, y: bounds.minY - 12)
    }
}

/// Cancel transient touch state when UIKit suspends or deactivates a scene.
@MainActor final class MobileGestureCancellation: NSObject {
    private let action: () -> Void
    private(set) var suspended = false
    init(_ action: @escaping () -> Void) {
        self.action = action
        super.init()
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                     UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(cancel), name: name, object: nil)
        }
        for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(resume), name: name, object: nil)
        }
    }
    @objc private func cancel() { suspended = true; action() }
    @objc private func resume() { suspended = false }
    deinit { NotificationCenter.default.removeObserver(self) }
}

/// Shared by SwiftUI's drag callbacks and native cancellation tests. Only an
/// ended gesture with its original source may commit a tab or grid transition.
@MainActor @Observable final class MobileChromeGestureState {
    var translation: CGFloat = 0
    private(set) var axis: Axis?
    private(set) var source: UUID?
    var gridProgress: CGFloat = 0
    var gridPresented = false
    var gridClosing = false
    var finishingSwipe = false
    @ObservationIgnored private var cancellation: MobileGestureCancellation?
    init() { cancellation = MobileGestureCancellation { [weak self] in self?.cancel() } }
    static func commitsSwipe(_ distance:CGFloat,predicted:CGFloat,target:TabSwipeTarget) -> Bool {
        guard target != .boundary else { return false }
        if abs(distance) > (target == .newTab ? 125 : 70) { return true }
        // A short, deliberate flick should commit without requiring the same
        // distance as a drag. Projection must continue in the drag's direction.
        let velocity = (predicted-distance)/0.2
        return target != .newTab && abs(distance)>25 && distance*velocity>0 && abs(velocity)>=500
    }
    func cancel() {
        translation = 0; axis = nil; source = nil; finishingSwipe = false
        gridProgress = gridPresented ? 1 : 0
        gridClosing = false
    }
    @discardableResult func capsule(_ phase: UIGestureRecognizer.State, translation delta: CGSize,
                                   predicted: CGSize = .zero, session: BrowserSession) -> Bool {
        if phase == .cancelled || phase == .failed { cancel(); return false }
        guard session.isProfileActive, cancellation?.suspended != true else { cancel(); return false }
        if phase == .began || phase == .changed {
            if phase == .began { source = session.selectedTabID }
            else if source == nil { return false }
            if axis == nil {
                // UIKit may report zero translation on .began. Lock only once
                // deliberate movement exists, as SwiftUI's old 14pt drag did.
                guard hypot(delta.width,delta.height) >= 14 else { return false }
                axis = abs(delta.width) > abs(delta.height) ? .horizontal : .vertical
            }
            if axis == .horizontal {
                let target = session.tabSwipeTarget(delta.width < 0 ? 1 : -1)
                translation = delta.width * (target == .boundary ? 0.18 : target == .newTab ? 0.45 : 1)
            } else { gridProgress = min(max(-delta.height / 320, 0), 1) }
        } else if phase == .ended {
            guard let source, session.selectedTabID == source else { cancel(); return false }
            var openGrid = false
            if axis == .horizontal {
                let direction = delta.width < 0 ? 1 : -1
                let target = session.tabSwipeTarget(direction)
                if Self.commitsSwipe(delta.width,predicted:predicted.width,target:target) {
                    session.commitTabSwipe(direction, from: source)
                }
            } else { openGrid = gridProgress > 0.3 }
            cancel()
            return openGrid
        }
        return false
    }
}


/// Observe only touches which START inside the rendered capsule. The bar's
/// hosting view keeps floating UIKit menus outside this recognizer's subtree;
/// UIKit still gives system edge gestures their normal precedence.
struct MobileCapsulePan: UIViewRepresentable {
    let enabled: Bool
    var availability:(() -> Bool)? = nil
    let action: (UIGestureRecognizer.State, CGSize, CGSize) -> Void
    func makeUIView(context:Context) -> Host { Host() }
    func updateUIView(_ host:Host,context:Context) { host.action = action; host.enabled = enabled; host.availability = availability }
    static func dismantleUIView(_ host:Host,coordinator:()) { host.detach() }

    final class Host: UIView, UIGestureRecognizerDelegate {
        var action: ((UIGestureRecognizer.State,CGSize,CGSize) -> Void)?
        var enabled = true
        var availability:(() -> Bool)?
        var acceptsInput:Bool { enabled && (availability?() ?? true) }
        private weak var attachedWindow: UIWindow?
        private weak var attachedView: UIView?
        private var cancellation: MobileGestureCancellation?
        private(set) var tracking = false
        private lazy var pan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target:self,action:#selector(changed(_:)))
            pan.maximumNumberOfTouches = 1; pan.delegate = self
            pan.cancelsTouchesInView = true
            return pan
        }()
        override init(frame:CGRect) {
            super.init(frame:frame)
            cancellation = MobileGestureCancellation { [weak self] in self?.cancel() }
        }
        required init?(coder:NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard attachedWindow !== window else { return }
            detach()
            if let window {
                var responder: UIResponder? = self
                var root: UIView?
                while let next = responder?.next {
                    if let controller = next as? UIViewController { root = controller.view; break }
                    responder = next
                }
                attachedWindow = window
                attachedView = root ?? window
                attachedView?.addGestureRecognizer(pan)
            }
        }
        func detach() { cancel(); attachedView?.removeGestureRecognizer(pan); attachedView = nil; attachedWindow = nil }
        func cancel() {
            let wasTracking = tracking; tracking = false
            if wasTracking { action?(.cancelled,.zero,.zero) }
            pan.isEnabled = false; pan.isEnabled = true
        }
        static func acceptsStart(_ point:CGPoint,bar:CGRect,window:CGRect,insets:UIEdgeInsets) -> Bool {
            let safe = window.inset(by:insets)
            // Reserve both horizontal edges for native history/system gestures.
            return bar.contains(point) && point.y < safe.maxY && point.y >= safe.minY &&
                point.x >= safe.minX+20 && point.x < safe.maxX-20
        }
        func gestureRecognizer(_ recognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
            guard acceptsInput, cancellation?.suspended != true, let window else { return false }
            let accepted = Self.acceptsStart(touch.location(in:window),bar:convert(bounds,to:window),window:window.bounds,insets:window.safeAreaInsets)
            #if DEBUG
            MobileTransitionMetrics.note("capsule-touch",["accepted":accepted,"x":touch.location(in:window).x,"y":touch.location(in:window).y,"bar":NSCoder.string(for:convert(bounds,to:window)),"view":touch.view.map { String(describing:type(of:$0)) } ?? "none","parent":touch.view?.superview.map { String(describing:type(of:$0)) } ?? "none"])
            #endif
            return accepted
        }
        override func gestureRecognizerShouldBegin(_ recognizer:UIGestureRecognizer) -> Bool {
            guard acceptsInput, cancellation?.suspended != true, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in:window)
            #if DEBUG
            MobileTransitionMetrics.note("capsule-intent",["x":v.x,"y":v.y])
            #endif
            return abs(v.x) > abs(v.y)*1.35 || v.y < -abs(v.x)*1.35
        }
        @objc private func changed(_ pan:UIPanGestureRecognizer) {
            if pan.state == .began { tracking = acceptsInput && cancellation?.suspended != true }
            guard tracking else { return }
            guard acceptsInput else { cancel(); return }
            let delta = pan.translation(in:window), velocity = pan.velocity(in:window)
            #if DEBUG
            if pan.state != .changed { MobileTransitionMetrics.note("capsule-phase",["phase":pan.state.rawValue,"x":delta.x,"y":delta.y,"velocityX":velocity.x,"velocityY":velocity.y]) }
            #endif
            let predicted = CGSize(width:delta.x+velocity.x*0.2,height:delta.y+velocity.y*0.2)
            action?(pan.state,CGSize(width:delta.x,height:delta.y),predicted)
            if pan.state == .ended || pan.state == .cancelled || pan.state == .failed { tracking = false }
        }
    }
}

/// The alert and native frame regressions resolve the same one-shot request.
/// Clear it before delivery so repeated confirmation cannot close twice.
@MainActor final class MobileTabCloseConfirmation {
    private var confirmAction:(() -> Void)?
    private var cancelAction:(() -> Void)?
    init(confirm:@escaping () -> Void,cancel:@escaping () -> Void) { confirmAction = confirm; cancelAction = cancel }
    func resolve(confirm:Bool) {
        let action = confirm ? confirmAction : cancelAction
        confirmAction = nil; cancelAction = nil; action?()
    }
}
