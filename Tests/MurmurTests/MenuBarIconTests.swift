import AppKit
import XCTest
@testable import MurmurKit
@testable import MurmurCore

/// The menu-bar icon: which state wins, what each looks like, and what VoiceOver hears.
final class MenuBarIconTests: XCTestCase {

    typealias Inputs = MenuBarIconState.Inputs

    // MARK: - State mapping

    func testIdleWithEverythingInPlaceIsReady() {
        XCTAssertEqual(MenuBarIconState.resolve(Inputs()), .ready)
    }

    func testEachDictationStateHasItsOwnPicture() {
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(dictation: .recording)), .recordingDictation)
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(dictation: .working)), .processing)
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(dictation: .quiet)), .quiet)
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(dictation: .failed)), .error)
    }

    func testRecordingAClass() {
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(isRecordingClass: true)), .recordingClass)
    }

    func testTranscribingClassesIsProcessing() {
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(isTranscribingClasses: true)), .processing)
    }

    func testModelStates() {
        let progress = ModelLoadProgress(fraction: 0.4, phase: .downloading(completedFiles: 4, totalFiles: 10))
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(model: .downloading(progress))), .preparing)
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(model: .loading)), .preparing)
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(model: .warmingUp)), .preparing)
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(model: .failed("gone"))), .modelMissing)
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(model: .idle)), .modelMissing)
    }

    func testNotConnected() {
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(isConnected: false)), .notConnected)
    }

    /// A live microphone is never hidden behind anything else.
    func testALiveMicrophoneOutranksEverything() {
        let everythingWrong = Inputs(
            dictation: .recording, model: .failed("x"), isRecordingClass: true,
            isTranscribingClasses: true, isConnected: false
        )
        XCTAssertEqual(MenuBarIconState.resolve(everythingWrong), .recordingDictation)

        var classOnly = everythingWrong
        classOnly.dictation = .failed
        XCTAssertEqual(MenuBarIconState.resolve(classOnly), .recordingClass)
    }

    func testPriorityBelowRecording() {
        // Dictation working beats an error elsewhere; an error beats a missing model; a missing
        // model beats transcribing classes (which can't run without it) and not being connected.
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(dictation: .working, model: .failed("x"))), .processing)
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(dictation: .failed, model: .failed("x"))), .error)
        XCTAssertEqual(
            MenuBarIconState.resolve(Inputs(model: .loading, isTranscribingClasses: true, isConnected: false)),
            .preparing
        )
        XCTAssertEqual(MenuBarIconState.resolve(Inputs(isTranscribingClasses: true, isConnected: false)), .processing)
    }

    // MARK: - Accessibility

    func testEveryStateHasAMurmurLabelOfItsOwn() {
        let labels = MenuBarIconState.allCases.map(\.accessibilityLabel)
        XCTAssertEqual(Set(labels).count, MenuBarIconState.allCases.count)
        for label in labels { XCTAssertTrue(label.hasPrefix("Murmur, "), label) }
        XCTAssertEqual(MenuBarIconState.ready.accessibilityLabel, "Murmur, ready")
        XCTAssertEqual(MenuBarIconState.recordingDictation.accessibilityLabel, "Murmur, recording dictation")
        XCTAssertEqual(MenuBarIconState.recordingClass.accessibilityLabel, "Murmur, recording a class")
    }

    // MARK: - Image

    func testImagesAreEighteenPointTemplatesLabelledByState() {
        for state in MenuBarIconState.allCases {
            let image = MenuBarIconArt.image(.still(state))
            XCTAssertTrue(image.isTemplate, "\(state)")
            XCTAssertEqual(image.size, NSSize(width: 18, height: 18), "\(state)")
            XCTAssertEqual(image.accessibilityDescription, state.accessibilityLabel)
        }
    }

    /// Template images must be black with alpha only: any colour would be thrown away by the
    /// menu bar, and a colour that mattered would be a bug.
    func testRastersAreBlackWithAlphaOnly() throws {
        for state in MenuBarIconState.allCases {
            for scale in [1, 2] {
                let pixels = try XCTUnwrap(rgba(MenuBarIconArt.cgImage(.still(state), scale: scale)))
                XCTAssertEqual(pixels.width, 18 * scale)
                var inked = 0
                for index in stride(from: 0, to: pixels.bytes.count, by: 4) {
                    let (r, g, b, a) = (pixels.bytes[index], pixels.bytes[index + 1],
                                        pixels.bytes[index + 2], pixels.bytes[index + 3])
                    XCTAssertEqual([r, g, b], [0, 0, 0], "\(state) @\(scale)x")
                    if a > 0 { inked += 1 }
                }
                XCTAssertGreaterThan(inked, 0, "\(state) @\(scale)x draws nothing")
            }
        }
    }

    /// Every state draws its own picture, with two deliberate pairs: dictating and recording a
    /// class share the recording form, and the two "not set up" states share the desktop design's
    /// hollow-ring badge. In both pairs the accessibility label is what differs.
    func testStillPicturesDifferExceptTheTwoDeliberatePairs() throws {
        var groups: [Data: Set<MenuBarIconState>] = [:]
        for state in MenuBarIconState.allCases {
            let data = try XCTUnwrap(rgba(MenuBarIconArt.cgImage(.still(state), scale: 2))).bytes
            groups[data, default: []].insert(state)
        }
        let shared = Set(groups.values.filter { $0.count > 1 })
        XCTAssertEqual(shared, [[.recordingDictation, .recordingClass], [.modelMissing, .notConnected]])
        XCTAssertEqual(groups.count, MenuBarIconState.allCases.count - 2)
    }

    // MARK: - Geometry

    /// Derived from the app icon's small cut, not typed in: 3 pt bars on a 4 pt pitch,
    /// 10/16/12/6 pt tall.
    func testGeometryComesFromTheAppIconsSmallCut() {
        XCTAssertEqual(MenuBarIconGeometry.barWidth, 3)
        XCTAssertEqual(MenuBarIconGeometry.pitch, 4)
        XCTAssertEqual(MenuBarIconGeometry.gap, 1)
        XCTAssertEqual(MenuBarIconGeometry.heights, [10, 16, 12, 6])
        XCTAssertEqual(MenuBarIconGeometry.cornerRadius, 1.5)
        // Same order of heights as the board.
        let board = AppIconGeometry.small.map(\.height)
        XCTAssertEqual(
            MenuBarIconGeometry.heights.indices.sorted { MenuBarIconGeometry.heights[$0] < MenuBarIconGeometry.heights[$1] },
            board.indices.sorted { board[$0] < board[$1] }
        )
    }

    func testBarsSitOnWholePixelsAtOneAndTwoX() {
        for height in MenuBarIconGeometry.heights {
            // Even heights in an 18 pt canvas put both ends on whole points.
            XCTAssertEqual(((MenuBarIconGeometry.canvas - height) / 2).truncatingRemainder(dividingBy: 1), 0)
        }
        XCTAssertEqual(MenuBarIconArt.snap(MenuBarIconGeometry.markOriginX, scale: 1), 1)
        XCTAssertEqual(MenuBarIconArt.snap(MenuBarIconGeometry.markOriginX, scale: 2), 1.5)
    }

    func testLevelHeightsStayInsideTheMarkAndEven() {
        for bar in 0..<3 {
            for level in stride(from: Float(0), through: 1, by: 0.05) {
                let height = MenuBarIconGeometry.levelHeight(bar: bar, level: level)
                XCTAssertLessThanOrEqual(height, MenuBarIconGeometry.heights[bar])
                XCTAssertGreaterThanOrEqual(height, MenuBarIconGeometry.minimumLevelHeight)
                XCTAssertEqual(height.truncatingRemainder(dividingBy: 2), 0)
            }
            XCTAssertEqual(MenuBarIconGeometry.levelHeight(bar: bar, level: 1), MenuBarIconGeometry.heights[bar])
        }
    }

    // MARK: - Motion

    func testStillStatesNeverTick() {
        var animation = MenuBarIconAnimation()
        for state in MenuBarIconState.allCases where !state.isAnimated {
            animation.setState(state)
            XCTAssertFalse(animation.needsTicks, "\(state)")
            animation.tick(level: 1)
            XCTAssertEqual(animation.frame, .still(state))
        }
    }

    func testRecordingBarsFollowTheLastThreeLevels() {
        var animation = MenuBarIconAnimation()
        animation.setState(.recordingDictation)
        XCTAssertTrue(animation.needsTicks)
        animation.tick(level: 0.1)
        animation.tick(level: 0.2)
        XCTAssertNil(animation.frame.levels, "holds the mark's shape until three levels are in")
        animation.tick(level: 0.3)
        animation.tick(level: 1.5)
        XCTAssertEqual(animation.frame.levels, [0.2, 0.3, 1])
        XCTAssertEqual(animation.frame.state, .recordingDictation)
    }

    func testProcessingSweepsOneToFourAndNeverEmpties() {
        var animation = MenuBarIconAnimation()
        animation.setState(.processing)
        XCTAssertEqual(animation.frame.filledStages, 1)
        var seen: [Int] = []
        for _ in 0..<(MenuBarIconAnimation.ticksPerStage * 8) {
            animation.tick(level: 0)
            seen.append(animation.frame.filledStages)
        }
        XCTAssertEqual(Set(seen), [1, 2, 3, 4])
        XCTAssertFalse(seen.contains(0))
    }

    func testReduceMotionHoldsAStillPicture() {
        var animation = MenuBarIconAnimation(reduceMotion: true)
        for state in [MenuBarIconState.recordingDictation, .recordingClass, .processing] {
            animation.setState(state)
            XCTAssertFalse(animation.needsTicks)
            animation.tick(level: 0.8)
            XCTAssertEqual(animation.frame, .still(state))
        }
        XCTAssertEqual(MenuBarIconFrame.still(.processing).filledStages, 2)

        // Turning it on mid-animation drops straight to the still picture.
        var moving = MenuBarIconAnimation()
        moving.setState(.processing)
        for _ in 0..<9 { moving.tick(level: 0) }
        moving.reduceMotion = true
        XCTAssertEqual(moving.frame, .still(.processing))
    }

    // MARK: - Helpers

    private struct Pixels { let width: Int; let bytes: Data }

    /// Un-premultiplied RGBA bytes. Premultiplied black is black at every alpha, so reading the
    /// raw buffer checks the colour without dividing by alpha.
    private func rgba(_ image: CGImage?) -> Pixels? {
        guard let image, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                  bytesPerRow: image.width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return nil }
        return Pixels(width: image.width, bytes: Data(bytes: data, count: image.width * image.height * 4))
    }
}
