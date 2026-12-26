import BrowserCore
import BrowserEngine
import SwiftUI

/// A summary of the page underneath, made on this device. Choosing a point shows where it came from.
struct PageSummaryCard: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.openURL) private var openURL
    let tab: BrowserTab
    let summary: PageSummary
    #if os(macOS)
    let mode: OrivMacV3.AppearanceMode
    private static let device = "Mac", choose = "Click"
    #else
    private static let device = "iPhone", choose = "Tap"
    #endif
    /// The point being looked at in the page.
    @State private var shown: PageSummary.Point.ID?
    /// The page changed since, so the passage is gone.
    @State private var missing: PageSummary.Point.ID?

    static func status(_ summary: PageSummary) -> String {
        switch summary.state {
        case .working where summary.progress.of == 0: "Reading the page…"
        case .working where summary.progress.of == 1: "Summarizing…"
        case .working: "Summarizing part \(min(summary.progress.read + 1, summary.progress.of)) of \(summary.progress.of)…"
        case .done: "Summary"
        case .failed: "No summary"
        }
    }
    private var status: String { Self.status(summary) }
    private var isWorking: Bool { summary.state == .working }

    var body: some View {
        card
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Page summary")
            .onChange(of: summary.state) { _, state in
                switch state {
                case .working: break
                case .done: AccessibilityNotification.Announcement("Summary ready, \(OrivStrings.count(summary.points.count, "point", "points"))").post()
                case .failed(let message): AccessibilityNotification.Announcement(message).post()
                }
            }
    }

    // MARK: Parts

    #if os(macOS)
    private var card: some View {
        PageToolBar(mode: mode, kind: .card) {
            PageCardHeader(title: status, symbol: Self.symbol, busy: isWorking, close: closing) { headerAction }
            content
        }
        .browserGeometryMarker("pageSummaryCard")
    }
    private static let textTarget = CGSize(width: OrivTarget.macCompact.width, height: OrivTarget.macToolbar.height)
    #else
    private var card: some View {
        PageOverlayCard(title: status, symbol: Self.symbol, busy: isWorking, close: closing) { headerAction } content: { content }
    }
    private static let textTarget = OrivTarget.touch
    #endif
    private static let symbol = "text.line.3.summary"
    private var closing: PageBarClose {
        PageBarClose(label: "Close summary", help: "Close Summary (Esc)", identifier: "summaryClose") { tab.closeSummary() }
    }

    @ViewBuilder private var content: some View {
        if case .failed(let message) = summary.state {
            Text(message).font(OrivType.body).foregroundStyle(theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("summaryProblem")
            failedActions
        } else {
            if !summary.points.isEmpty { points }
            if summary.state == .done { footer }
        }
    }

    @ViewBuilder private var headerAction: some View {
        if isWorking, summary.progress.of > 1 {
            Button { summary.stop() } label: {
                Text("Stop").font(OrivType.body).foregroundStyle(theme.accent).padding(.horizontal, OrivSpacing.small)
                    .frame(minWidth: Self.textTarget.width, minHeight: Self.textTarget.height).contentShape(Rectangle())
            }
            .orivButton(.quiet).accessibilityIdentifier("summaryStop")
        } else if summary.state == .done {
            OrivCopyButton(name: "Copy summary", announcement: "Summary copied") { PrivacyPasteboard.copy(words) }
                .accessibilityIdentifier("summaryCopy")
        }
    }

    private var points: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                ForEach(summary.points) { point in
                    PointRow(text: point.text, isShown: shown == point.id, note: missing == point.id ? "This part of the page has changed." : nil) {
                        Task {
                            let found = await summary.show(point)
                            shown = found ? point.id : nil
                            missing = found ? nil : point.id
                            if !found { AccessibilityNotification.Announcement("This part of the page has changed.").post() }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A point's highlight reaches past the card's text edge.
        .padding(.horizontal, -OrivSpacing.small)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: Self.tallest)
        .fixedSize(horizontal: false, vertical: true)
    }
    /// The page has to stay in view, since the points lead back into it.
    #if os(macOS)
    private static let tallest: CGFloat = 340
    #else
    private static let tallest: CGFloat = 200
    #endif

    private var footer: some View {
        Text("\(Self.choose) a point to see where it came from. \(summary.isPartial ? "Some of the page isn’t covered. " : "")Made on this \(Self.device) by Apple Intelligence, which can be wrong.")
            .font(OrivType.caption).foregroundStyle(theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, OrivSpacing.xs)
    }

    @ViewBuilder private var failedActions: some View {
        #if os(macOS)
        if summary.availability == .off, let settings = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
            HStack(spacing: OrivSpacing.small) {
                Button("Open System Settings") { openURL(settings) }.orivButton(.primary)
                retry
            }
        } else { retry }
        #else
        if summary.availability == .off {
            Text("Turn it on in the Settings app, under Apple Intelligence & Siri.").font(OrivType.detail).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        retry.controlSize(.large)
        #endif
    }
    private var retry: some View {
        Button("Try Again") { summary.retry() }.orivButton(.secondary).accessibilityIdentifier("summaryRetry")
    }

    /// The points and where they came from.
    private var words: String {
        summary.points.map { "• " + $0.text }.joined(separator: "\n") + (tab.url.map { "\n\n" + $0.absoluteString } ?? "")
    }

    private struct PointRow: View {
        @Environment(\.browserTheme) private var theme
        let text: String, isShown: Bool
        let note: String?
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.small) {
                    Circle().fill(isShown ? theme.accent : theme.textSecondary).frame(width: OrivSpacing.xs, height: OrivSpacing.xs)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + OrivSpacing.xs }
                        .frame(width: OrivSpacing.large)
                    VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                        Text(text).font(OrivType.body).foregroundStyle(theme.text)
                        if let note { Text(note).font(OrivType.caption).foregroundStyle(theme.textSecondary) }
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(OrivType.caption)
                        .foregroundStyle(isShown ? theme.accent : theme.textTertiary).accessibilityHidden(true)
                }
                .padding(.vertical, OrivSpacing.xs).padding(.horizontal, OrivSpacing.small)
                #if os(iOS)
                .frame(minHeight: OrivTarget.touch.height)
                #endif
                .modifier(ListSelection(selected: isShown, drawsMarker: false))
                .contentShape(Rectangle())
            }
            .orivButton(.quiet)
            .help("Show This Part of the Page")
            .accessibilityHint("Shows this part of the page")
            .accessibilityIdentifier("summaryPoint")
        }
    }
}
