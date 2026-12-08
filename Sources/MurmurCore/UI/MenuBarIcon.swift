import AppKit
import CoreGraphics
import MurmurKit

// The menu-bar status icon: Icon 4 "Four Stages" as a monochrome template image (FR-6).
//
// Template, so the menu bar does all the tinting: light, dark, the pressed highlight, and the
// tinted or wallpaper-adaptive bars of recent macOS all work with no code here. That rules out
// colour, so every state is told apart by shape and alpha alone, which is also what the brief asks
// of every state anyway ("every state reads as a word first; shape and colour repeat it"). The
// desktop design names no red dot for the menu-bar icon (its red dot is the popover's recording
// chip), so no state needs a non-template image.
//
// Pure in, pixels out: `MenuBarIconState.resolve` and `MenuBarIconAnimation` are plain values so
// both test runners can drive them, and `MenuBarIconDriver` is the thin main-actor shell that
// feeds them the app's state and a timer.

/// What the menu-bar icon is telling the user, one case per distinguishable picture.
public enum MenuBarIconState: Equatable, Sendable, CaseIterable {
    /// The mark as the app icon draws it.
    case ready
    /// Dictation is listening: three bars follow the input level, and a solid dot takes the fourth
    /// bar's place.
    case recordingDictation
    /// A class or meeting is being recorded: the same recording form, with its own label.
    case recordingClass
    /// Dictation is being transcribed or inserted, or classes are being transcribed: the stages
    /// fill in, left to right.
    case processing
    /// Dictation heard nothing: four short pills, a flat line.
    case quiet
    /// Dictation failed: the fourth bar becomes an exclamation mark.
    case error
    /// The speech model is downloading, loading or warming up: all four bars faint.
    case preparing
    /// The speech model failed to load or was never loaded: a hollow ring in place of the fourth
    /// bar, the desktop design's "needs setting up" badge (states.md, D additions).
    case modelMissing
    /// This Mac is not registered with the server, so classes can't be written up: the same
    /// hollow ring. The label says which.
    case notConnected

    /// Dictation, reduced to what the icon distinguishes.
    ///
    /// Its own enum rather than `DictationEngine.State` so this file compiles in the test harness,
    /// which does not build the engine.
    public enum Dictation: Equatable, Sendable {
        case idle
        case recording
        case working
        case quiet
        case failed
    }

    /// Everything the icon depends on.
    public struct Inputs: Equatable, Sendable {
        public var dictation: Dictation
        public var model: ModelManager.State
        public var isRecordingClass: Bool
        public var isTranscribingClasses: Bool
        public var isConnected: Bool

        public init(
            dictation: Dictation = .idle,
            model: ModelManager.State = .ready,
            isRecordingClass: Bool = false,
            isTranscribingClasses: Bool = false,
            isConnected: Bool = true
        ) {
            self.dictation = dictation
            self.model = model
            self.isRecordingClass = isRecordingClass
            self.isTranscribingClasses = isTranscribingClasses
            self.isConnected = isConnected
        }
    }

    /// The one state to show when several are true, most urgent first.
    ///
    /// A live microphone outranks everything: it is the one thing the user must always be able to
    /// see. Dictation's microphone comes before a class's because dictation is what the user is
    /// doing this second. Work in progress comes next, then what went wrong, then what is missing.
    public static func resolve(_ inputs: Inputs) -> MenuBarIconState {
        if inputs.dictation == .recording { return .recordingDictation }
        if inputs.isRecordingClass { return .recordingClass }
        if inputs.dictation == .working { return .processing }
        if inputs.dictation == .failed { return .error }
        if inputs.dictation == .quiet { return .quiet }
        switch inputs.model {
        case .downloading, .loading, .warmingUp: return .preparing
        case .failed, .idle: return .modelMissing
        case .ready: break
        }
        if inputs.isTranscribingClasses { return .processing }
        if !inputs.isConnected { return .notConnected }
        return .ready
    }

    /// What VoiceOver reads for the status item. "Murmur" first, so the item is findable by name.
    public var accessibilityLabel: String {
        switch self {
        case .ready: return "Murmur, ready"
        case .recordingDictation: return "Murmur, recording dictation"
        case .recordingClass: return "Murmur, recording a class"
        case .processing: return "Murmur, transcribing"
        case .quiet: return "Murmur, didn't catch that"
        case .error: return "Murmur, something went wrong"
        case .preparing: return "Murmur, getting the speech model ready"
        case .modelMissing: return "Murmur, speech model missing"
        case .notConnected: return "Murmur, not connected"
        }
    }

    public var isRecording: Bool { self == .recordingDictation || self == .recordingClass }

    /// Whether the picture moves when motion is allowed.
    public var isAnimated: Bool { isRecording || self == .processing }
}

// MARK: - Frames

/// One picture of the icon: a state plus whatever moves within it.
public struct MenuBarIconFrame: Equatable, Sendable {
    public var state: MenuBarIconState
    /// Recording only: the last three input levels, 0...1, oldest first, one per bar. Nil draws
    /// the bars at the mark's own heights (Reduce Motion, or before the first level arrives).
    public var levels: [Float]?
    /// Processing only: how many of the four stages are filled, 1...4.
    public var filledStages: Int

    public init(state: MenuBarIconState, levels: [Float]? = nil, filledStages: Int = MenuBarIconFrame.stillStages) {
        self.state = state
        self.levels = levels
        self.filledStages = filledStages
    }

    /// The static picture of a state, for Reduce Motion and for every state that never moves.
    /// Processing holds at two of four stages: clearly mid-way, and unlike any other state.
    public static let stillStages = 2

    public static func still(_ state: MenuBarIconState) -> MenuBarIconFrame {
        MenuBarIconFrame(state: state)
    }
}

/// The icon's motion as a value: a timer calls `tick`, and `frame` is what to draw.
public struct MenuBarIconAnimation: Equatable, Sendable {
    /// Seconds between ticks while something moves: 10 a second, enough for the level to read as
    /// speech without redrawing the menu bar at the meter's 30.
    public static let tickInterval: TimeInterval = 0.1
    /// Ticks per processing stage: a stage every 0.4 s, a full sweep in 1.6 s.
    public static let ticksPerStage = 4

    public private(set) var state: MenuBarIconState = .ready
    public private(set) var frame: MenuBarIconFrame = .still(.ready)
    public var reduceMotion: Bool = false {
        didSet { if reduceMotion != oldValue { restart() } }
    }

    private var levels: [Float] = []
    private var ticks = 0

    public init(reduceMotion: Bool = false) {
        self.reduceMotion = reduceMotion
    }

    /// Whether a timer needs to be running.
    public var needsTicks: Bool { state.isAnimated && !reduceMotion }

    public mutating func setState(_ newState: MenuBarIconState) {
        guard newState != state else { return }
        state = newState
        restart()
    }

    /// Advance one tick. `level` is the live input level, read only while recording.
    public mutating func tick(level: Float) {
        guard needsTicks else { return }
        ticks += 1
        if state.isRecording {
            levels.append(min(max(level, 0), 1))
            if levels.count > 3 { levels.removeFirst(levels.count - 3) }
            // Until three levels have arrived the bars hold the mark's shape rather than jumping.
            frame = MenuBarIconFrame(state: state, levels: levels.count == 3 ? levels : nil)
        } else {
            frame = MenuBarIconFrame(state: state, filledStages: Self.stages(atTick: ticks))
        }
    }

    /// 1, 2, 3, 4, 1, … never 0: a sweep that never starts empty, so no frame looks like
    /// `preparing` (all four faint).
    static func stages(atTick tick: Int) -> Int {
        (tick / ticksPerStage) % 4 + 1
    }

    private mutating func restart() {
        levels = []
        ticks = 0
        frame = needsTicks && state == .processing
            ? MenuBarIconFrame(state: state, filledStages: 1)
            : .still(state)
    }
}

// MARK: - Geometry

/// Icon 4 at menu-bar size, derived from the app icon's small cut and snapped to whole points.
///
/// `AppIconGeometry.small` is the board's 16 and 32 px cut (bars 17 wide, heights 48/80/60/32 in
/// a 100-unit box). Scaled so its 80-unit span (x 10...90) is 16 pt, the bars come out 3.4 pt wide
/// on a 4.2 pt pitch, 9.6/16/12/6.4 pt tall. Rounded to whole points, with heights rounded to even
/// points so each bar's centre lands on the 18 pt canvas's centre line, that is bars 3 pt wide on a
/// 4 pt pitch (1 pt gaps), 10/16/12/6 pt tall: every edge on a pixel at both 1x and 2x, the mark's
/// proportions within a point of the board's, and fully rounded ends like the app icon's.
public enum MenuBarIconGeometry {
    /// The status item image: 18 × 18 pt, the size Apple's own menu-bar glyphs are drawn in.
    public static let canvas: CGFloat = 18

    /// Points per unit of the board's 100-unit box.
    static let pointsPerUnit: CGFloat = 16.0 / 80.0

    static let source = AppIconGeometry.small

    public static let barWidth: CGFloat = (CGFloat(source[0].width) * pointsPerUnit).rounded()
    public static let pitch: CGFloat = (CGFloat(source[1].x - source[0].x) * pointsPerUnit).rounded()
    public static var gap: CGFloat { pitch - barWidth }
    public static let heights: [CGFloat] = source.map { evenPoints(CGFloat($0.height) * pointsPerUnit) }
    public static var cornerRadius: CGFloat { barWidth / 2 }

    /// The four bars side by side.
    public static var markWidth: CGFloat { pitch * CGFloat(source.count - 1) + barWidth }
    /// Centred on the canvas. Fractional at 1x (1.5 pt); `snap` puts it on a pixel at draw time.
    public static var markOriginX: CGFloat { (canvas - markWidth) / 2 }

    /// The recording dot: a touch wider than a bar so it reads as round, not as a short bar.
    public static let dotDiameter: CGFloat = 4.5
    /// The "needs setting up" ring.
    public static let ringDiameter: CGFloat = 4.5
    public static let ringLineWidth: CGFloat = 1.25
    /// The badge's centre, from the mark's left edge: the fourth bar's centre, nudged right so
    /// the badge clears the third bar by the same gap the bars keep.
    public static var badgeCenterX: CGFloat {
        let thirdBarRight = pitch * 2 + barWidth
        return thirdBarRight + gap + dotDiameter / 2
    }

    /// The exclamation mark in the fourth bar's slot: a stem and a dot, each a bar's width.
    public static let bangStemHeight: CGFloat = 9
    public static let bangGap: CGFloat = 2
    public static var bangDot: CGFloat { barWidth }

    /// "Didn't catch that": four pills this tall.
    public static let quietHeight: CGFloat = 4
    /// The shortest a live-level bar gets, and its share of the mark's height at silence.
    public static let minimumLevelHeight: CGFloat = 4
    public static let silenceFraction: CGFloat = 0.5

    /// Faint bars: preparing, and stages not yet reached. Template images keep alpha, so the
    /// menu bar draws these as a lighter version of its own glyph colour.
    public static let faintAlpha: CGFloat = 0.35

    /// A bar's height for a live level: the mark's own height at full voice, about half of it
    /// at silence, rounded to even points so it stays centred and crisp.
    public static func levelHeight(bar index: Int, level: Float) -> CGFloat {
        let full = heights[index]
        let fraction = silenceFraction + (1 - silenceFraction) * CGFloat(min(max(level, 0), 1))
        return min(full, max(minimumLevelHeight, evenPoints(full * fraction)))
    }

    static func evenPoints(_ value: CGFloat) -> CGFloat {
        (value / 2).rounded() * 2
    }
}

// MARK: - Drawing

/// Draws `MenuBarIconFrame`s. Black with alpha only: the image is a template.
public enum MenuBarIconArt {

    /// The status item image for `frame`: 18 × 18 pt, template, drawn afresh at each scale the
    /// system asks for so 1x and 2x both land on whole pixels.
    public static func image(_ frame: MenuBarIconFrame) -> NSImage {
        let side = MenuBarIconGeometry.canvas
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let scale = abs(context.userSpaceToDeviceSpaceTransform.a)
            draw(frame, in: context, scale: scale > 0 ? scale : 1)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = frame.state.accessibilityLabel
        return image
    }

    /// Draws into an 18 × 18 pt space, origin bottom left. `scale` is device pixels per point.
    public static func draw(_ frame: MenuBarIconFrame, in context: CGContext, scale: CGFloat) {
        typealias G = MenuBarIconGeometry
        let originX = snap(G.markOriginX, scale: scale)
        let midY = G.canvas / 2

        func fillBar(_ index: Int, height: CGFloat, alpha: CGFloat = 1) {
            let rect = CGRect(
                x: originX + G.pitch * CGFloat(index), y: midY - height / 2,
                width: G.barWidth, height: height
            )
            fillRounded(rect, alpha: alpha, in: context)
        }

        let state = frame.state
        switch state {
        case .ready:
            for index in 0..<4 { fillBar(index, height: G.heights[index]) }

        case .recordingDictation, .recordingClass:
            for index in 0..<3 {
                let height = frame.levels.map { G.levelHeight(bar: index, level: $0[index]) } ?? G.heights[index]
                fillBar(index, height: height)
            }
            let d = G.dotDiameter
            let dot = CGRect(x: originX + G.badgeCenterX - d / 2, y: midY - d / 2, width: d, height: d)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillEllipse(in: dot)

        case .processing:
            for index in 0..<4 {
                fillBar(index, height: G.heights[index], alpha: index < frame.filledStages ? 1 : G.faintAlpha)
            }

        case .quiet:
            for index in 0..<4 { fillBar(index, height: G.quietHeight) }

        case .error:
            for index in 0..<3 { fillBar(index, height: G.heights[index]) }
            // Stem over dot, centred on the canvas's middle line, in the fourth bar's slot.
            let total = G.bangStemHeight + G.bangGap + G.bangDot
            let x = originX + G.pitch * 3
            let bottom = midY - total / 2
            fillRounded(CGRect(x: x, y: bottom, width: G.barWidth, height: G.bangDot), alpha: 1, in: context)
            fillRounded(
                CGRect(x: x, y: bottom + G.bangDot + G.bangGap, width: G.barWidth, height: G.bangStemHeight),
                alpha: 1, in: context
            )

        case .preparing:
            for index in 0..<4 { fillBar(index, height: G.heights[index], alpha: G.faintAlpha) }

        case .modelMissing, .notConnected:
            for index in 0..<3 { fillBar(index, height: G.heights[index]) }
            let inset = G.ringLineWidth / 2
            let d = G.ringDiameter - G.ringLineWidth
            let ring = CGRect(
                x: originX + G.badgeCenterX - G.ringDiameter / 2 + inset,
                y: midY - G.ringDiameter / 2 + inset, width: d, height: d
            )
            context.setStrokeColor(CGColor(gray: 0, alpha: 1))
            context.setLineWidth(G.ringLineWidth)
            context.strokeEllipse(in: ring)
        }
    }

    /// A raster of `frame` at `scale` pixels per point, for tests and contact sheets.
    public static func cgImage(_ frame: MenuBarIconFrame, scale: Int) -> CGImage? {
        let pixels = Int(MenuBarIconGeometry.canvas) * scale
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        draw(frame, in: context, scale: CGFloat(scale))
        return context.makeImage()
    }

    private static func fillRounded(_ rect: CGRect, alpha: CGFloat, in context: CGContext) {
        let radius = min(MenuBarIconGeometry.cornerRadius, rect.width / 2, rect.height / 2)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setFillColor(CGColor(gray: 0, alpha: alpha))
        context.fillPath()
    }

    /// Puts a point value on a device pixel, rounding down: at 1x the mark's 1.5 pt margin
    /// becomes 1 pt, which leaves the badge states their room on the right.
    static func snap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale).rounded(.down) / scale
    }
}
