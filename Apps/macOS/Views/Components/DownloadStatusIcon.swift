import SwiftUI

/// The downloads icon: a ring that fills while files download, then a checkmark for a moment
/// when the last one is saved. With Reduce Motion the states change without movement.
struct DownloadStatusIcon: View {
    @Environment(\.browserReduceMotion) private var reduceMotion
    @Environment(\.v3AppearanceMode) private var mode
    let indicator: DownloadIndicator
    let idleSymbol: String
    let size: CGFloat

    var body: some View {
        ZStack {
            switch indicator {
            case .idle:
                Image(systemName: idleSymbol)
                    .transition(.opacity)
            case .downloading(let percent):
                ZStack {
                    DownloadProgressRing(percent: percent, mode: mode)
                        .frame(width: ringSize, height: ringSize)
                    Image(systemName: "arrow.down")
                        .font(.system(size: size * 0.6, weight: .semibold))
                }
                .transition(reduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
                .browserGeometryMarker("downloadStatusProgress")
            case .completed:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(OrivMacV3.Semantic.accent(mode))
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
                    .browserGeometryMarker("downloadStatusCompleted")
            }
        }
        .font(.system(size: size))
        .frame(width: ringSize, height: ringSize)
        .animation(OrivMacV3.Motion.standard(reduceMotion: reduceMotion), value: Phase(indicator))
        .accessibilityHidden(true)
    }

    /// Matches the circle in the SF Symbol it replaces.
    private var ringSize: CGFloat { (size * 16 / 15).rounded() }

    /// Animates changes between states, not every percent.
    private enum Phase { case idle, downloading, completed
        init(_ indicator: DownloadIndicator) {
            switch indicator {
            case .idle: self = .idle
            case .downloading: self = .downloading
            case .completed: self = .completed
            }
        }
    }
}

/// Fills to the combined percent. Before any size is known it shows a short turning arc,
/// like a loading tab, which stands still with Reduce Motion.
private struct DownloadProgressRing: View {
    @Environment(\.browserReduceMotion) private var reduceMotion
    let percent: Int?
    let mode: OrivMacV3.AppearanceMode
    @State private var spinning = false

    var body: some View {
        let turning = percent == nil && spinning && !reduceMotion
        ZStack {
            Circle().stroke(OrivMacV3.Sidebar.loadingRingTrack(mode), lineWidth: OrivOutline.focus)
            Circle()
                .trim(from: .zero, to: percent.map { max(0.04, CGFloat($0) / 100) } ?? 0.25)
                .stroke(OrivMacV3.Semantic.accent(mode), style: StrokeStyle(lineWidth: OrivOutline.focus, lineCap: .round))
                .rotationEffect(.degrees(turning ? 270 : -90))
                .animation(percent == nil ? OrivMacV3.Motion.tabLoading(reduceMotion: reduceMotion) : nil, value: turning)
                .animation(OrivMacV3.Motion.quick(reduceMotion: reduceMotion), value: percent)
        }
        .onAppear { spinning = true }
        .onDisappear { spinning = false }
    }
}
