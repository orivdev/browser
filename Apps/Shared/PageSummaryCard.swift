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
    @State private var copied = false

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
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            header
            if case .failed(let message) = summary.state {
                Text(message).font(OrivType.body).foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, OrivSpacing.small)
                    .accessibilityIdentifier("summaryProblem")
                failedActions.padding(.horizontal, OrivSpacing.small)
            } else {
                if !summary.points.isEmpty { points }
                if summary.state == .done { footer }
            }
        }
        .modifier(CardShape(mode: cardMode))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Page summary")
        .onChange(of: summary.state) { _, state in
            switch state {
            case .working: break
            case .done: AccessibilityNotification.Announcement("Summary ready, \(summary.points.count) \(summary.points.count == 1 ? "point" : "points")").post()
            case .failed(let message): AccessibilityNotification.Announcement(message).post()
            }
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: OrivSpacing.small) {
            Group {
                if isWorking { ProgressView().controlSize(.small) }
                else { Image(systemName: "text.line.3.summary").foregroundStyle(theme.textSecondary) }
            }
            .frame(width: OrivSpacing.large).accessibilityHidden(true)
            Text(status).font(Self.titleFont).monospacedDigit().foregroundStyle(theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            if isWorking, summary.progress.of > 1 {
                textButton("Stop") { summary.stop() }.accessibilityIdentifier("summaryStop")
            } else if summary.state == .done {
                textButton(copied ? "Copied" : "Copy", action: copy).accessibilityIdentifier("summaryCopy")
            }
            closeButton
        }
        .padding(.leading, OrivSpacing.small)
        #if os(macOS)
        .padding(.trailing, OrivSpacing.xs)
        #endif
    }
    #if os(macOS)
    private static let titleFont = OrivType.headline
    private static let textTarget = CGSize(width: OrivTarget.macMinimum.width, height: OrivTarget.macToolbar.height)
    #else
    private static let titleFont = OrivType.title
    private static let textTarget = OrivTarget.touch
    #endif
    /// A word to press beside the close button, with as much room around it.
    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(OrivType.body).foregroundStyle(theme.accent).padding(.horizontal, OrivSpacing.small)
                .frame(minWidth: Self.textTarget.width, minHeight: Self.textTarget.height).contentShape(Rectangle())
        }
        .orivButton(.quiet)
    }
    @ViewBuilder private var closeButton: some View {
        #if os(macOS)
        ToolbarButton(label: "Close summary", symbol: "xmark", identifier: "summaryClose") { tab.closeSummary() }
        #else
        Button { tab.closeSummary() } label: {
            Image(systemName: "xmark").foregroundStyle(theme.textSecondary)
                .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Close summary").accessibilityIdentifier("summaryClose")
        #endif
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
            .padding(.horizontal, OrivSpacing.small).padding(.top, OrivSpacing.xs)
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

    private func copy() {
        let text = summary.points.map { "• " + $0.text }.joined(separator: "\n") + (tab.url.map { "\n\n" + $0.absoluteString } ?? "")
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        copied = true
        AccessibilityNotification.Announcement("Copied").post()
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }

    #if os(macOS)
    private var cardMode: OrivMacV3.AppearanceMode { mode }
    private struct CardShape: ViewModifier {
        let mode: OrivMacV3.AppearanceMode
        func body(content: Content) -> some View {
            content
                .padding(.horizontal, OrivSpacing.xs)
                .padding(.top, OrivSpacing.xs).padding(.bottom, OrivSpacing.medium)
                .frame(maxWidth: 380)
                .modifier(BrowserGlass(radius: OrivRadius.control + OrivSpacing.xs))
                .orivV3Shadow(OrivMacV3.Popover.elevation(mode))
                .browserGeometryMarker("pageSummaryCard")
        }
    }
    #else
    private var cardMode: Void { () }
    private struct CardShape: ViewModifier {
        let mode: Void
        func body(content: Content) -> some View {
            content
                .padding(.horizontal, OrivSpacing.small)
                .padding(.top, OrivSpacing.xs).padding(.bottom, OrivSpacing.medium)
                .modifier(OrivMaterial.overlay())
                .padding(.horizontal, OrivSpacing.medium)
        }
    }
    #endif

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
                .modifier(ListSelection(selected: isShown, radius: OrivRadius.tile, drawsMarker: false))
                .contentShape(Rectangle())
            }
            .orivButton(.quiet)
            .help("Show this part of the page")
            .accessibilityHint("Shows this part of the page")
            .accessibilityIdentifier("summaryPoint")
        }
    }
}
