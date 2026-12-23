import AppKit
import CoreIslandKit
import QuartzCore
import SwiftUI

/// Core's persistent visual identity across every compact notch state.
///
/// The eyes are Core's immutable identity, not a status indicator. Their
/// geometry, white color, glow, spacing, and blink remain identical while the
/// approved Metal field carries the surrounding cognitive state.
struct CoreNotchStateVisual: View {
    let state: IslandState
    var speechSignal: CoreSpeechSignal = .resting
    var replayID = 0
    var splitByHardwareNotch = false
    var hardwareNotchWidth = CoreEyesMetrics.hardwareGap

    var body: some View {
        ZStack {
            stateAtmosphere
                .id(state)
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.96)),
                        removal: .opacity
                    )
                )
            CoreStateEyesView(
                state: state,
                speechSignal: speechSignal,
                splitByHardwareNotch: splitByHardwareNotch,
                hardwareNotchWidth: hardwareNotchWidth
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(IslandMotion.atmosphereEnter, value: state)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    @ViewBuilder
    private var stateAtmosphere: some View {
        switch state {
        case .idle:
            Color.clear
        case .listening, .speaking:
            SparklingReactiveControl(
                intensity: voiceIntensity,
                replayID: replayID,
                presentation: .centeredCognition
            )
        default:
            MetalNotchSignalView(
                mode: .productionMode(for: state),
                intensity: stateIntensity,
                replayID: replayID,
                visualScale: MetalNotchMode.productionVisualScale(for: state)
            )
        }
    }

    private var voiceIntensity: Double {
        min(1.55, 0.40 + speechSignal.level * 0.66 + speechSignal.presence * 0.48)
    }

    private var stateIntensity: Double {
        switch state {
        case .idle: 0.72
        case .listening: voiceIntensity
        case .thinking: 0.92
        case .proposing: 1.04
        case .awaitingApproval: 0.78
        case .executing: 1.22
        case .complete: 1.08
        case .speaking: voiceIntensity
        case .failure: 0.94
        }
    }

    private var accessibilityLabel: String {
        switch state {
        case .idle: "Core is available"
        case .listening: "Core is listening"
        case .thinking: "Core is thinking"
        case .proposing: "Core is preparing a proposal"
        case .awaitingApproval: "Core is awaiting approval"
        case .executing: "Core is working"
        case .complete: "Core completed the work"
        case .speaking: "Core is speaking"
        case .failure: "Core encountered a problem"
        }
    }
}

/// Compatibility wrapper for the established idle identity used by previews.
struct CoreIdleEyesView: View {
    var splitByHardwareNotch = false
    var hardwareNotchWidth = CoreEyesMetrics.hardwareGap

    var body: some View {
        CoreStateEyesView(
            state: .idle,
            splitByHardwareNotch: splitByHardwareNotch,
            hardwareNotchWidth: hardwareNotchWidth
        )
    }
}

struct CoreStateEyesView: View {
    let state: IslandState
    var speechSignal: CoreSpeechSignal = .resting
    var splitByHardwareNotch = false
    var hardwareNotchWidth = CoreEyesMetrics.hardwareGap

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CoreEyesLayerRepresentable(
            state: state,
            speechSignal: speechSignal,
            splitByHardwareNotch: splitByHardwareNotch,
            hardwareNotchWidth: hardwareNotchWidth,
            reduceMotion: reduceMotion
        )
    }
}

/// The SwiftUI animation timeline previously drove the eyes from a render
/// callback that macOS could evaluate away from the main executor. Several
/// production crash reports ended in that closure. Keep the exact pose model,
/// but advance its tiny two-layer presentation from the main run loop instead.
private struct CoreEyesLayerRepresentable: NSViewRepresentable {
    let state: IslandState
    let speechSignal: CoreSpeechSignal
    let splitByHardwareNotch: Bool
    let hardwareNotchWidth: CGFloat
    let reduceMotion: Bool

    func makeNSView(context: Context) -> CoreEyesLayerView {
        CoreEyesLayerView(
            state: state,
            speechSignal: speechSignal,
            splitByHardwareNotch: splitByHardwareNotch,
            hardwareNotchWidth: hardwareNotchWidth,
            reduceMotion: reduceMotion
        )
    }

    func updateNSView(_ view: CoreEyesLayerView, context: Context) {
        view.update(
            state: state,
            speechSignal: speechSignal,
            splitByHardwareNotch: splitByHardwareNotch,
            hardwareNotchWidth: hardwareNotchWidth,
            reduceMotion: reduceMotion
        )
    }
}

@MainActor
private final class CoreEyesLayerView: NSView {
    private var state: IslandState
    private var speechSignal: CoreSpeechSignal
    private var splitByHardwareNotch: Bool
    private var hardwareNotchWidth: CGFloat
    private var reduceMotion: Bool
    private var animationTimer: Timer?
    private let glowLayers = [CALayer(), CALayer()]
    private let eyeLayers = [CAGradientLayer(), CAGradientLayer()]

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(
        state: IslandState,
        speechSignal: CoreSpeechSignal,
        splitByHardwareNotch: Bool,
        hardwareNotchWidth: CGFloat,
        reduceMotion: Bool
    ) {
        self.state = state
        self.speechSignal = speechSignal
        self.splitByHardwareNotch = splitByHardwareNotch
        self.hardwareNotchWidth = hardwareNotchWidth
        self.reduceMotion = reduceMotion
        super.init(frame: .zero)

        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        for index in eyeLayers.indices {
            let glow = glowLayers[index]
            glow.backgroundColor = NSColor.white.cgColor
            glow.shadowColor = NSColor.white.cgColor
            glow.shadowOffset = .zero
            glow.shadowOpacity = 0.54
            layer?.addSublayer(glow)

            let eye = eyeLayers[index]
            eye.colors = [
                NSColor.white.withAlphaComponent(0.98).cgColor,
                NSColor.white.cgColor,
                NSColor.white.withAlphaComponent(0.90).cgColor,
            ]
            eye.locations = [0, 0.5, 1]
            eye.startPoint = CGPoint(x: 0.5, y: 0)
            eye.endPoint = CGPoint(x: 0.5, y: 1)
            eye.shadowColor = NSColor.white.cgColor
            eye.shadowOffset = .zero
            eye.shadowOpacity = 0.54
            eye.shadowRadius = 3.5
            layer?.addSublayer(eye)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reconcileAnimationClock()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            animationTimer?.invalidate()
            animationTimer = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func layout() {
        super.layout()
        layer?.frame = bounds
        render(at: Date.timeIntervalSinceReferenceDate)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(
        state: IslandState,
        speechSignal: CoreSpeechSignal,
        splitByHardwareNotch: Bool,
        hardwareNotchWidth: CGFloat,
        reduceMotion: Bool
    ) {
        self.state = state
        self.speechSignal = speechSignal
        self.splitByHardwareNotch = splitByHardwareNotch
        self.hardwareNotchWidth = hardwareNotchWidth
        self.reduceMotion = reduceMotion
        reconcileAnimationClock()
        render(at: Date.timeIntervalSinceReferenceDate)
    }

    private func reconcileAnimationClock() {
        guard window != nil, !reduceMotion else {
            animationTimer?.invalidate()
            animationTimer = nil
            return
        }
        guard animationTimer == nil else { return }
        let timer = Timer(
            timeInterval: 1 / 30,
            target: self,
            selector: #selector(animationTick),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    @objc private func animationTick() {
        render(at: Date.timeIntervalSinceReferenceDate)
    }

    private func render(at time: TimeInterval) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let pose = CoreEyePose.resolve(
            state: state,
            signal: speechSignal,
            time: reduceMotion ? 0 : time,
            reduceMotion: reduceMotion
        )
        let centers = CoreEyesMetrics.centers(
            in: bounds.width,
            spacing: pose.spacing,
            splitByHardwareNotch: splitByHardwareNotch,
            hardwareNotchWidth: hardwareNotchWidth
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for index in eyeLayers.indices {
            let signed: CGFloat = index == 0 ? -1 : 1
            let position = CGPoint(
                x: centers[index] + pose.groupOffset + pose.independentOffset * signed,
                y: bounds.midY + pose.verticalOffset
            )
            let eyeSize = CGSize(width: pose.width, height: max(3, pose.height))
            let glowSize = CGSize(width: pose.width + 7, height: pose.height + 10)

            let glow = glowLayers[index]
            glow.bounds = CGRect(origin: .zero, size: glowSize)
            glow.position = position
            glow.cornerRadius = min(glowSize.width, glowSize.height) / 2
            glow.opacity = Float(pose.glowOpacity)
            glow.shadowRadius = pose.glowRadius

            let eye = eyeLayers[index]
            eye.bounds = CGRect(origin: .zero, size: eyeSize)
            eye.position = position
            eye.cornerRadius = min(eyeSize.width, eyeSize.height) / 2
            eye.transform = CATransform3DMakeRotation(
                pose.rotation * Double(signed) * .pi / 180,
                0,
                0,
                1
            )
        }
        CATransaction.commit()
    }
}

struct CoreEyePose: Equatable {
    let width: CGFloat
    let height: CGFloat
    let spacing: CGFloat
    let rotation: Double
    let groupOffset: CGFloat
    let independentOffset: CGFloat
    let verticalOffset: CGFloat
    let glowRadius: CGFloat
    let glowOpacity: Double
    let accent: Color

    static func resolve(
        state: IslandState,
        signal: CoreSpeechSignal,
        time: TimeInterval,
        reduceMotion: Bool
    ) -> CoreEyePose {
        let blink = idleOpenness(at: time, reduceMotion: reduceMotion)
        let movement = gazeMovement(
            for: state,
            signal: signal,
            time: time,
            reduceMotion: reduceMotion
        )
        return pose(
            height: 27 * blink,
            spacing: 43,
            groupOffset: movement.x,
            verticalOffset: movement.y,
            glow: 0.23,
            accent: .white
        )
    }

    /// Motion changes attention, never identity. Both eyes retain the exact
    /// same geometry, white material, spacing, glow, and synchronized blink.
    /// A low-frequency gaze gives speech a conversational ease and lets silent
    /// execution read as attentive scanning rather than a frozen status icon.
    private static func gazeMovement(
        for state: IslandState,
        signal: CoreSpeechSignal,
        time: TimeInterval,
        reduceMotion: Bool
    ) -> CGPoint {
        guard !reduceMotion else { return .zero }

        let presence = min(1, max(0, signal.presence * 0.64 + signal.level * 0.36))
        switch state {
        case .listening:
            let amplitude = 0.55 + CGFloat(presence) * 0.65
            return CGPoint(
                x: sin(time * 1.08) * amplitude,
                y: sin(time * 0.72 + 0.6) * 0.34
            )
        case .speaking:
            let amplitude = 0.85 + CGFloat(presence) * 0.90
            return CGPoint(
                x: sin(time * 0.92) * amplitude,
                y: sin(time * 1.34 + 0.45) * (0.28 + CGFloat(presence) * 0.24)
            )
        case .thinking:
            return CGPoint(x: sin(time * 0.62) * 1.45, y: sin(time * 0.39) * 0.22)
        case .proposing:
            return CGPoint(x: sin(time * 0.48) * 1.10, y: sin(time * 0.71) * 0.18)
        case .executing:
            // Silent file and tool work gets the most legible side-to-side
            // scan, but remains below three pixels so Core never looks manic.
            return CGPoint(x: sin(time * 0.84) * 2.65, y: sin(time * 0.46) * 0.20)
        case .awaitingApproval:
            return CGPoint(x: sin(time * 0.34) * 0.48, y: 0)
        case .complete, .failure, .idle:
            return .zero
        }
    }

    private static func pose(
        width: CGFloat = 12,
        height: CGFloat,
        spacing: CGFloat,
        rotation: Double = 0,
        groupOffset: CGFloat = 0,
        independentOffset: CGFloat = 0,
        verticalOffset: CGFloat = 0,
        glow: Double,
        radius: CGFloat = 6,
        accent: Color
    ) -> CoreEyePose {
        CoreEyePose(
            width: width,
            height: max(3, height),
            spacing: spacing,
            rotation: rotation,
            groupOffset: groupOffset,
            independentOffset: independentOffset,
            verticalOffset: verticalOffset,
            glowRadius: radius,
            glowOpacity: glow,
            accent: accent
        )
    }

    /// One quiet synchronized blink approximately every six seconds.
    private static func idleOpenness(at time: TimeInterval, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion else { return 1 }
        let phase = time.truncatingRemainder(dividingBy: 6.2)
        guard phase > 5.72 else { return 1 }

        let blink = (phase - 5.72) / 0.30
        let normalized = blink <= 0.5 ? blink * 2 : (1 - blink) * 2
        let eased = smootherstep(max(0, min(1, normalized)))
        return 1 - CGFloat(eased) * 0.88
    }

    private static func smootherstep(_ value: Double) -> Double {
        value * value * value * (value * (value * 6 - 15) + 10)
    }
}

enum CoreEyesMetrics {
    static let hitWidth: CGFloat = 25
    static let hitHeight: CGFloat = 43

    /// The physical camera housing occupies this center region on a MacBook.
    /// One eye is rendered in each auxiliary wing instead of pretending pixels
    /// can be drawn over the hardware notch.
    static let hardwareGap: CGFloat = 210

    static func centers(
        in width: CGFloat,
        spacing: CGFloat,
        splitByHardwareNotch: Bool,
        hardwareNotchWidth: CGFloat
    ) -> [CGFloat] {
        guard splitByHardwareNotch else {
            let offset = (hitWidth + spacing) / 2
            return [width / 2 - offset, width / 2 + offset]
        }

        let wingWidth = max(0, (width - hardwareNotchWidth) / 2)
        return [wingWidth / 2, width - wingWidth / 2]
    }
}
