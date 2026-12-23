import BrowserCore
import BrowserEngine
import SwiftUI
import Translation

/// The controls over a page that is being translated.
struct PageTranslationBar: View {
    @Environment(\.browserTheme) private var theme
    let tab: BrowserTab
    let translator: PageTranslator
    #if os(macOS)
    let mode: OrivMacV3.AppearanceMode
    private static let device = "Mac"
    #else
    private static let device = "iPhone"
    #endif
    @State private var download: TranslationSession.Configuration?
    @State private var targets: [Locale.Language] = []
    /// Scrolling goes back and forth between translating and translated. Hearing each once is enough.
    @State private var announced: Set<String> = []

    static func title(_ state: PageTranslator.State, from source: Locale.Language?) -> String {
        let name = source.map(PageTranslator.name) ?? "this language"
        switch state {
        case .checking: return "Checking the language…"
        case .needsDownload: return "\(name) isn’t on this \(device) yet"
        case .downloading: return "Downloading \(name)…"
        case .translating: return "Translating from \(name)…"
        case .translated: return "Translated from \(name)"
        case .failed(let message): return message
        }
    }
    private var title: String { Self.title(translator.state, from: translator.source) }
    private var isBusy: Bool { [.checking, .downloading, .translating].contains(translator.state) }

    var body: some View {
        content
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Page translation")
            .task { targets = await PageTranslator.targets() }
            .translationTask(download) { session in
                // The system asks before it downloads anything.
                // Only this closure uses the session, which Apple hands over without marking it as safe to send.
                nonisolated(unsafe) let session = session
                do { try await session.prepareTranslation(); translator.downloadStarted() } catch {}
                download = nil
            }
            .onChange(of: title) { _, title in
                if announced.insert(title).inserted { AccessibilityNotification.Announcement(title).post() }
            }
    }

    @ViewBuilder private var symbol: some View {
        if isBusy { ProgressView().controlSize(.small).accessibilityHidden(true) }
        else { Image(systemName: "translate").foregroundStyle(theme.textSecondary).accessibilityHidden(true) }
    }
    private var language: some View {
        Menu {
            Picker("Translate into", selection: Binding(get: { PageTranslator.name(of: translator.target) }, set: { name in
                if let target = targets.first(where: { PageTranslator.name(of: $0) == name }) { tab.translatePage(to: target) }
            })) {
                ForEach(targets.map(PageTranslator.name), id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            #if os(macOS)
            Text(PageTranslator.name(of: translator.target))
            #else
            HStack(spacing: OrivSpacing.xs) {
                Text(PageTranslator.name(of: translator.target))
                Image(systemName: "chevron.up.chevron.down").font(OrivType.caption).accessibilityHidden(true)
            }
            #endif
        }
        .accessibilityLabel("Translate into").accessibilityValue(PageTranslator.name(of: translator.target))
        .accessibilityIdentifier("translationLanguage")
    }
    @ViewBuilder private var action: some View {
        switch translator.state {
        case .needsDownload:
            Button("Download") {
                guard let source = translator.source else { return }
                // The quicker translator suits a whole page, and is the smaller download.
                if #available(macOS 26.4, iOS 26.4, *) { download = .init(source: source, target: translator.target, preferredStrategy: .lowLatency) }
                else { download = .init(source: source, target: translator.target) }
            }
            .orivButton(.primary).disabled(download != nil).accessibilityIdentifier("translationDownload")
        case .failed:
            Button("Try Again") { tab.translatePage() }.orivButton(.secondary).accessibilityIdentifier("translationRetry")
        default:
            Button("Show Original") { tab.showOriginalPage() }.orivButton(.secondary).accessibilityIdentifier("translationOriginal")
        }
    }
    /// A translation that is under way goes on without the controls. Anything else ends with them.
    private func close() {
        switch translator.state {
        case .needsDownload, .failed: tab.showOriginalPage()
        default: translator.showsBar = false
        }
    }

    #if os(macOS)
    private var content: some View {
        HStack(spacing: OrivSpacing.small) {
            symbol.frame(width: OrivSpacing.large)
            Text(title).font(OrivType.body).foregroundStyle(theme.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: OrivSpacing.small)
            language.fixedSize()
            action.fixedSize()
            ToolbarButton(label: "Hide translation controls", symbol: "xmark", identifier: "translationClose", action: close)
        }
        .padding(.leading, OrivSpacing.medium)
        .padding(.trailing, OrivSpacing.small)
        .padding(.vertical, OrivSpacing.xs)
        .frame(maxWidth: 520)
        .modifier(BrowserGlass(radius: OrivRadius.control + OrivSpacing.xs))
        .orivV3Shadow(OrivMacV3.Popover.elevation(mode))
        .browserGeometryMarker("pageTranslationBar")
    }
    #else
    private var content: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            HStack(spacing: OrivSpacing.small) {
                symbol
                Text(title).font(OrivType.body.weight(.semibold)).foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Button(action: close) {
                    Image(systemName: "xmark").foregroundStyle(theme.textSecondary)
                        .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Hide translation controls").accessibilityIdentifier("translationClose")
            }
            HStack(spacing: OrivSpacing.small) {
                language.orivButton(.secondary)
                Spacer(minLength: .zero)
                action
            }
            .controlSize(.large)
            .padding(.trailing, OrivSpacing.small)
        }
        .padding(.leading, OrivSpacing.large).padding(.trailing, OrivSpacing.small)
        .padding(.top, OrivSpacing.xs).padding(.bottom, OrivSpacing.medium)
        .modifier(OrivMaterial.overlay())
        .padding(.horizontal, OrivSpacing.medium)
    }
    #endif
}
