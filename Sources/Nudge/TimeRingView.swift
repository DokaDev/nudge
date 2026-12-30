import AppKit
import NotifierCore

/// A small circular countdown (decided 2026-12-24, option A). Replaces the bar under the card (2026-12-23).
/// With the bar it was hard to judge how much was left. Diameter 14pt, line 2pt.
/// On a faint base circle (15% of the text colour), an arc in the kind colour is drawn clockwise from 12 o'clock; its length is the proportion left.
/// As time passes, the end of the arc retreats backwards towards 12 o'clock and it empties.
/// A fast-shrinking arc is shortened continuously by a CABasicAnimation on strokeEnd; slow arcs and Reduce Motion are changed intermittently by a one-shot step timer
/// (stepTimer). Whenever the banner area or cursor toast redraws, it is reset to the board's (or toast lifetime's) numbers. So it never drifts from the real deadline.
/// When paused it stops at that arc and fades to 40%, and it blinks gently once in the last 3 seconds.
/// If the arc shrinks less than 1pt a second (a question expiring far off), no continuous animation is applied; it changes only once per roughly 0.5pt of shrinkage.
/// With Reduce Motion, there is no animation or blink; only the arc changes, at intervals of 1 second or more (TimeRingMotion).
@MainActor
final class TimeRingView: NSView {
    static let diameter: CGFloat = 14
    static let lineWidth: CGFloat = 2
    /// The remaining time (seconds) at which blinking starts.
    private static let pulseLead: TimeInterval = 3
    private static let pulseDuration: CFTimeInterval = 0.9
    private static let pausedAlpha: CGFloat = 0.4
    private static let trackAlpha: CGFloat = 0.15
    private static let progressOpacity: Float = 0.9
    private static let circumference = TimeRingMotion.circumference(diameter: Double(diameter), lineWidth: Double(lineWidth))

    private let track = CAShapeLayer()
    private let progress = CAShapeLayer()
    /// The time the blink was scheduled (on the CACurrentMediaTime clock). A blink already started is not scheduled again (only once).
    private var pulseBegin: CFTimeInterval?
    /// The timer for intermittent changes and its reference point.
    private var stepTimer: Timer?
    private var stepBase: (fraction: Double, remaining: TimeInterval, at: CFTimeInterval, interval: TimeInterval)?
    /// The kind colour. A dynamic system colour, so it is resolved again when the appearance (light, dark) changes.
    private var colour: NSColor?

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        for shape in [track, progress] {
            shape.fillColor = nil
            shape.lineWidth = Self.lineWidth
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        track.strokeEnd = 1
        progress.strokeEnd = 0
        progress.opacity = Self.progressOpacity
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.diameter),
            heightAnchor.constraint(equalToConstant: Self.diameter),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        isHidden = true
        setAccessibilityElement(false)
    }

    convenience init() { self.init(frame: .zero) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // Set the baseline so that in the title row (firstBaseline alignment) the circle's centre sits around the middle of the text height.
    // With the default (the bottom edge as baseline) the ring appears to float above the text.
    override var firstBaselineOffsetFromTop: CGFloat { Self.diameter / 2 + 4.5 }
    override var lastBaselineOffsetFromBottom: CGFloat { Self.diameter / 2 - 4.5 }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let radius = (bounds.width - Self.lineWidth) / 2
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        // One turn clockwise starting at 12 o'clock. If the view is not flipped, y grows upwards, so clockwise: true is clockwise on screen too.
        let top: CGFloat = isFlipped ? -.pi / 2 : .pi / 2
        let path = CGMutablePath()
        path.addArc(center: centre, radius: radius, startAngle: top, endAngle: top - 2 * .pi * (isFlipped ? -1 : 1),
                    clockwise: !isFlipped)
        for shape in [track, progress] {
            shape.frame = bounds
            shape.path = path
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// Resolves colours with this view's appearance (not NSAppearance.current).
    private func applyColours() {
        let trackColour = NSColor.labelColor.withAlphaComponent(Self.trackAlpha)
        var resolvedTrack = trackColour.cgColor
        var resolvedProgress = colour?.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolvedTrack = trackColour.cgColor
            resolvedProgress = self.colour?.cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.strokeColor = resolvedTrack
        progress.strokeColor = resolvedProgress
        CATransaction.commit()
    }

    /// Sets the ring to the current values. Hidden if ring is nil.
    func sync(_ ring: BoardTimeRing?, colour: NSColor, reduceMotion: Bool) {
        guard let ring, ring.total > 0 else {
            clear()
            return
        }
        isHidden = false
        self.colour = colour
        applyColours()
        alphaValue = ring.isRunning ? 1 : Self.pausedAlpha
        let fraction = ring.fraction
        progress.removeAnimation(forKey: "shrink")
        stopSteps()

        switch TimeRingMotion.plan(ring, circumference: Self.circumference, reduceMotion: reduceMotion) {
        case .still:
            setStrokeEnd(fraction)
            cancelPendingPulse()
        case .steps(let interval):
            setStrokeEnd(fraction)
            startSteps(fraction: fraction, remaining: ring.remaining, interval: interval)
            if reduceMotion { cancelPendingPulse() } else { schedulePulse(remaining: ring.remaining) }
        case .continuous:
            // Shorten evenly from the current arc to 0 over the remaining time. The model value is set to the end (0).
            setStrokeEnd(0)
            let shrink = CABasicAnimation(keyPath: "strokeEnd")
            shrink.fromValue = fraction
            shrink.toValue = 0
            shrink.duration = ring.remaining
            shrink.timingFunction = CAMediaTimingFunction(name: .linear)
            progress.add(shrink, forKey: "shrink")
            schedulePulse(remaining: ring.remaining)
        }
    }

    func clear() {
        isHidden = true
        progress.removeAllAnimations()
        stopSteps()
        pulseBegin = nil
    }

    private func setStrokeEnd(_ fraction: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progress.strokeEnd = CGFloat(fraction)
        CATransaction.commit()
    }

    // MARK: - Blink in the last 3 seconds

    private func schedulePulse(remaining: TimeInterval) {
        let now = CACurrentMediaTime()
        if let begun = pulseBegin, begun <= now {
            // It has already blinked or is blinking. If there is plenty of time again (merge, return), the next blink can be scheduled.
            guard remaining > Self.pulseLead + 0.5 else { return }
        }
        progress.removeAnimation(forKey: "pulse")
        let begin = now + max(0, remaining - Self.pulseLead)
        let pulse = CAKeyframeAnimation(keyPath: "opacity")
        pulse.values = [Self.progressOpacity, 0.3, Self.progressOpacity]
        pulse.keyTimes = [0, 0.5, 1]
        pulse.duration = Self.pulseDuration
        pulse.beginTime = begin
        pulse.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        progress.add(pulse, forKey: "pulse")
        pulseBegin = begin
    }

    /// Cancels only a blink that has not started yet (pause, Reduce Motion).
    private func cancelPendingPulse() {
        guard let begun = pulseBegin, begun > CACurrentMediaTime() else { return }
        progress.removeAnimation(forKey: "pulse")
        pulseBegin = nil
    }

    // MARK: - Intermittent changes: Reduce Motion (1 second or more), slow rings (every 0.5pt)

    private func startSteps(fraction: Double, remaining: TimeInterval, interval: TimeInterval) {
        stepBase = (fraction, remaining, CACurrentMediaTime(), interval)
        scheduleStep()
    }

    /// Scheduled one shot at a time and rescheduled in step. If the view goes (the weak reference becomes nil), the chain breaks by itself.
    private func scheduleStep() {
        guard let base = stepBase else { return }
        let timer = Timer(timeInterval: base.interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        stepTimer = timer
    }

    private func step() {
        stepTimer = nil
        guard let base = stepBase, base.remaining > 0 else {
            stopSteps()
            return
        }
        let elapsed = CACurrentMediaTime() - base.at
        let left = max(0, base.remaining - elapsed)
        let fraction = base.fraction * left / base.remaining
        setStrokeEnd(fraction)
        if left <= 0 { stopSteps() } else { scheduleStep() }
    }

    private func stopSteps() {
        stepTimer?.invalidate()
        stepTimer = nil
        stepBase = nil
    }
}
