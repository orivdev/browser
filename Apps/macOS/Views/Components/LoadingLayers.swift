import AppKit
import SwiftUI

/// The loading animations run in Core Animation. As SwiftUI animations they redrew their
/// surroundings on the main thread for every frame of every page load.

/// A quarter arc that turns for as long as it is on screen, or stands still at the top.
struct TurningArc: NSViewRepresentable {
    let color: Color
    let lineWidth: CGFloat
    let turning: Bool

    func makeNSView(context: Context) -> ArcView { ArcView() }
    func updateNSView(_ view: ArcView, context: Context) {
        view.update(color: NSColor(color), lineWidth: lineWidth, turning: turning)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ArcView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class ArcView: NSView {
        static let animationKey = "turn"
        let arc = CAShapeLayer()
        private var color = NSColor.clear
        private var turning = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            arc.fillColor = nil
            arc.lineCap = .round
            layer?.addSublayer(arc)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(color: NSColor, lineWidth: CGFloat, turning: Bool) {
            self.color = color; self.turning = turning
            CATransaction.begin(); CATransaction.setDisableActions(true)
            arc.strokeColor = color.cgColor
            arc.lineWidth = lineWidth
            CATransaction.commit()
            syncAnimation()
        }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            guard arc.bounds.size != bounds.size || arc.path == nil else { return }
            arc.bounds = CGRect(origin: .zero, size: bounds.size)
            arc.position = CGPoint(x: bounds.midX, y: bounds.midY)
            // From the top, clockwise. The layer's y axis points up.
            let path = CGMutablePath()
            path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: min(bounds.width, bounds.height) / 2,
                        startAngle: .pi / 2, endAngle: 0, clockwise: true)
            arc.path = path
        }

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); syncAnimation() }

        private func syncAnimation() {
            guard turning, window != nil else { arc.removeAnimation(forKey: Self.animationKey); return }
            guard arc.animation(forKey: Self.animationKey) == nil else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = -2 * Double.pi
            turn.duration = OrivMacV3.Motion.tabLoadingDuration
            turn.repeatCount = .infinity
            turn.isRemovedOnCompletion = false
            // Every ring shares one phase, so a row that is rebuilt doesn't jump.
            turn.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: turn.duration)
            arc.add(turn, forKey: Self.animationKey)
        }
    }
}

/// The page's progress as a thin line along the bottom of the address capsule.
struct ProgressLine: NSViewRepresentable {
    let page: UUID?
    let loading: Bool
    let progress: Double
    let stops: [Gradient.Stop]
    let glow: OrivMacV3.ShadowSpec?
    let reduceMotion: Bool

    func makeNSView(context: Context) -> LineView { LineView() }
    func updateNSView(_ view: LineView, context: Context) {
        view.style(stops: stops, glow: glow)
        view.show(page: page, loading: loading, progress: progress, reduceMotion: reduceMotion)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LineView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class LineView: NSView {
        let line = CAGradientLayer()
        private(set) var fraction = 0.0
        private var page: UUID?
        private var loading = false
        private var stops: [Gradient.Stop] = []
        private var glow: OrivMacV3.ShadowSpec?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            line.startPoint = CGPoint(x: 0, y: 0.5); line.endPoint = CGPoint(x: 1, y: 0.5)
            line.cornerRadius = OrivMacV3.ToolbarLayout.progressHeight / 2
            line.anchorPoint = .zero
            line.opacity = 0
            layer?.addSublayer(line)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func style(stops: [Gradient.Stop], glow: OrivMacV3.ShadowSpec?) {
            guard stops != self.stops || glow != self.glow else { return }
            self.stops = stops; self.glow = glow
            CATransaction.begin(); CATransaction.setDisableActions(true)
            line.colors = stops.map { NSColor($0.color).cgColor }
            line.locations = stops.map { NSNumber(value: Double($0.location)) }
            line.shadowColor = glow.map { NSColor($0.color).cgColor }
            line.shadowOpacity = glow == nil ? 0 : 1
            line.shadowRadius = glow?.radius ?? 0
            line.shadowOffset = .zero
            CATransaction.commit()
        }

        func show(page: UUID?, loading: Bool, progress: Double, reduceMotion: Bool) {
            // Another tab's line belongs to another load: show it as it is.
            if page != self.page {
                self.page = page; self.loading = loading
                move(to: loading ? max(0.03, min(1, progress)) : 1, duration: 0)
                fade(to: loading ? 1 : 0, duration: 0)
                return
            }
            let next = loading ? max(0.03, min(1, progress)) : 1
            if loading, !self.loading {
                // A new load starts from the left, whatever the last one was still showing.
                move(to: 0, duration: 0); fade(to: 1, duration: 0)
            } else if !loading, self.loading {
                fade(to: 0, duration: reduceMotion ? 0 : OrivMacV3.Motion.standardDuration)
            } else if !loading || next == fraction { return }
            self.loading = loading
            move(to: next, duration: reduceMotion ? 0 : OrivMacV3.Motion.progressStepDuration)
        }

        override func layout() { super.layout(); move(to: fraction, duration: 0) }

        private func move(to fraction: Double, duration: TimeInterval) {
            self.fraction = fraction
            let inset = OrivMacV3.ToolbarLayout.progressHorizontalInset
            let size = CGSize(width: max(0, bounds.width - 2 * inset) * fraction, height: OrivMacV3.ToolbarLayout.progressHeight)
            change(duration: duration, curve: .easeOut) {
                line.position = CGPoint(x: inset, y: 0)
                line.bounds = CGRect(origin: .zero, size: size)
            }
        }

        private func fade(to opacity: Float, duration: TimeInterval) {
            change(duration: duration, curve: .easeInEaseOut) { line.opacity = opacity }
        }

        private func change(duration: TimeInterval, curve: CAMediaTimingFunctionName, _ apply: () -> Void) {
            CATransaction.begin()
            CATransaction.setDisableActions(duration == 0)
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: curve))
            apply()
            CATransaction.commit()
        }
    }
}
