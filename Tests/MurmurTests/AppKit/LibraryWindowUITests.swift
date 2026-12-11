import AppKit
import CoreText
import Foundation
import SwiftUI
import XCTest
@testable import MurmurCore
@testable import MurmurKit

@MainActor
final class LibraryWindowUITests: XCTestCase {

    // MARK: - Finding 3 & Review item 1 / 5: Narrow Library window, pane collapse & toggle labels

    func testMinimumSizeAllowsHalfScreenStudy() {
        XCTAssertEqual(LibraryPaneLayout.minimumSize.width, 820)
        XCTAssertEqual(LibraryPaneLayout.minimumSize.height, 600)
    }

    func testHomeAlwaysShowsSidebarAndNeverCardColumn() {
        for width in [CGFloat(820), 1080, 1160, 1280] {
            for expanded in [false, true] {
                let layout = LibraryPaneLayout.resolve(
                    windowWidth: width, hasSelection: false, isReadingExpanded: expanded
                )
                XCTAssertTrue(layout.showsSidebar)
                XCTAssertFalse(layout.showsCardColumn)
                XCTAssertFalse(layout.cardColumnAutoCollapsed)
                XCTAssertFalse(layout.usesCompactToolbar)
            }
        }
    }

    func testWideReadingShowsThreePanesByDefault() {
        let layout = LibraryPaneLayout.resolve(
            windowWidth: 1280, hasSelection: true, isReadingExpanded: false
        )
        XCTAssertTrue(layout.showsSidebar)
        XCTAssertTrue(layout.showsCardColumn)
        XCTAssertFalse(layout.cardColumnAutoCollapsed)
        XCTAssertFalse(layout.usesCompactToolbar)
        XCTAssertEqual(layout.toggleLabel, "Hide sidebar and lectures")
    }

    func testNarrowReadingAutoCollapsesCardColumnAt820_1080_1160() {
        let at820 = LibraryPaneLayout.resolve(
            windowWidth: 820, hasSelection: true, isReadingExpanded: false
        )
        XCTAssertTrue(at820.showsSidebar)
        XCTAssertFalse(at820.showsCardColumn)
        XCTAssertTrue(at820.cardColumnAutoCollapsed)
        XCTAssertTrue(at820.usesCompactToolbar)
        XCTAssertEqual(at820.toggleLabel, "Hide sidebar")

        for width in [CGFloat(1080), 1160] {
            let layout = LibraryPaneLayout.resolve(
                windowWidth: width, hasSelection: true, isReadingExpanded: false
            )
            XCTAssertTrue(layout.showsSidebar)
            XCTAssertFalse(layout.showsCardColumn)
            XCTAssertTrue(layout.cardColumnAutoCollapsed)
            XCTAssertFalse(layout.usesCompactToolbar)
            XCTAssertEqual(layout.toggleLabel, "Hide sidebar")
        }
    }

    func testExpandedReadingToggleLabelReflectsPanesThatReturn() {
        let narrow = LibraryPaneLayout.resolve(
            windowWidth: 1080, hasSelection: true, isReadingExpanded: true
        )
        XCTAssertFalse(narrow.showsSidebar)
        XCTAssertFalse(narrow.showsCardColumn)
        XCTAssertFalse(narrow.usesCompactToolbar)
        XCTAssertEqual(narrow.toggleLabel, "Show sidebar")

        let wide = LibraryPaneLayout.resolve(
            windowWidth: 1280, hasSelection: true, isReadingExpanded: true
        )
        XCTAssertFalse(wide.showsSidebar)
        XCTAssertFalse(wide.showsCardColumn)
        XCTAssertFalse(wide.usesCompactToolbar)
        XCTAssertEqual(wide.toggleLabel, "Show sidebar and lectures")
    }

    /// Hosts the real `LibraryWindow` with Export and the long disabled writing-state Regenerate
    /// label ("Already regenerating") in Google Sans Flex at 820, 1080, 1160 and 1280pt, and
    /// verifies that the Close control renders unclipped inside the window at every width.
    func testReadingToolbarFitsWithoutClippingAt820_1080_1160_1280() async throws {
        Self.registerBundledFont()
        let sections = try JSONDecoder().decode(
            NoteSections.self,
            from: Data(#"{"summary": "A radian measures an angle by its arc."}"#.utf8)
        )
        let note = NoteVersion(id: "n1", sections: sections, model: "premium", generatedAt: Date())
        let summary = CaptureSummary(
            id: "c1", type: .lecture, title: "Radians and the unit circle",
            startedAt: Date(), durationSeconds: 3000, status: "generating",
            hasNotes: true, noteFailure: nil, noteSummary: nil, folderId: "f1"
        )
        let detail = CaptureDetail(
            id: "c1", type: .lecture, title: "Radians and the unit circle",
            startedAt: Date(), durationSeconds: 3000, status: "generating",
            hasNotes: true, noteFailure: nil, folderId: "f1",
            transcript: CaptureDetail.TranscriptBody(
                fullText: "Take a circle of radius one.",
                segments: [TranscriptSegment(text: "Take a circle of radius one.", startMs: 0, endMs: 4000)],
                engine: "parakeet"
            ),
            bookmarks: [], notes: [note]
        )
        let folder = Folder(
            id: "f1", name: "MATH 2010", tint: .clay, subject: .maths,
            captureCount: 4, createdAt: Date(), updatedAt: Date()
        )
        let reader = StubReader(folders: [folder], captures: [summary], detail: detail)
        let model = LibraryModel(reader: { reader })
        await model.load()
        await model.select(captureId: "c1")
        XCTAssertTrue(model.isWritingNotes)

        let drive = DriveSettingsModel(api: { nil }, library: { nil }, authenticate: { _, _ in nil })

        for width in [CGFloat(820), 1080, 1160, 1280] {
            let size = CGSize(width: width, height: 600)
            let layout = LibraryPaneLayout.resolve(
                windowWidth: width, hasSelection: true, isReadingExpanded: false
            )
            let edgePadding: CGFloat = layout.usesCompactToolbar ? 16 : 20

            let (window, rep) = try await renderOffscreen(
                LibraryWindow(model: model, drive: drive, waiting: { [] }, refreshWaiting: {}),
                size: size
            )
            defer {
                window.orderOut(nil)
                window.close()
            }

            // Close button is 40×40 at trailing `edgePadding`, vertically centred in the 64pt toolbar.
            // Its inner charcoal-control surface sits at [width - edgePadding - 38 .. width - edgePadding - 2]
            // and its white `×` glyph sits near the centre (width - edgePadding - 20, y = 32 from top).
            let closeCenterX = Int(width - edgePadding - 20)
            let toolbarMidY = 32
            let rightMarginX = Int(width - edgePadding / 2)

            // Margin outside Close must be charcoal (#252525), proving Close did not overflow right.
            let marginColor = try XCTUnwrap(pixelRGB(in: rep, x: rightMarginX, yFromTop: toolbarMidY))
            XCTAssertEqual(marginColor.r, 0x25 / 255.0, accuracy: 0.03, "width \(width): right margin clipped")

            // Inside Close's 40×40 box we must see both control fill (#3B3B3B) and bright glyph pixels.
            let boxPixels = sampleRegion(
                in: rep,
                xs: (closeCenterX - 14)...(closeCenterX + 14),
                ysFromTop: (toolbarMidY - 14)...(toolbarMidY + 14)
            )
            let maxLum = boxPixels.map(\.luminance).max() ?? 0
            XCTAssertGreaterThan(maxLum, 0.5, "width \(width): Close glyph not visible inside toolbar")
        }
    }

    // MARK: - Review item 2: Rendered-pixel AA contrast for disabled controls

    func testDisabledControlsKeepAAContrastWithoutSystemDimming() async throws {
        Self.registerBundledFont()

        // 1. Disabled LibraryToolbarButton ("Already regenerating") on charcoal ground.
        let buttonView = LibraryToolbarButton(title: "Already regenerating", action: {})
            .disabled(true)
            .fixedSize()
            .frame(width: 260, height: 80, alignment: .center)
            .background(LibraryPalette.charcoal)
            .ignoresSafeArea()
        let (btnWin, btnRep) = try await renderOffscreen(buttonView, size: CGSize(width: 260, height: 80))
        defer { btnWin.orderOut(nil); btnWin.close() }

        // Control is centred at (130, 40), 40pt tall (y: 20...60). Sample fill near top-centre of button.
        let btnFill = try XCTUnwrap(pixelRGB(in: btnRep, x: 130, yFromTop: 23))
        XCTAssertEqual(btnFill.r, 0x3B / 255.0, accuracy: 0.04, "disabled toolbar button fill was dimmed")
        let btnTextPixels = sampleRegion(in: btnRep, xs: 60...200, ysFromTop: 28...52)
        let btnMaxLum = btnTextPixels.map(\.luminance).max() ?? 0
        XCTAssertGreaterThanOrEqual(
            contrastRatio(btnMaxLum, btnFill.luminance), 4.5,
            "disabled toolbar button label fell below WCAG AA (likely system-dimmed)"
        )

        // 2. Disabled LibrarySegmentedControl segment ("Transcript") on charcoal ground.
        let segView = LibrarySegmentedControl(
            segments: [
                .init(id: 0, title: "Note", isEnabled: true),
                .init(id: 1, title: "Transcript", isEnabled: false),
            ],
            selection: 0,
            onSelect: { _ in }
        )
        .fixedSize()
        .frame(width: 240, height: 80, alignment: .center)
        .background(LibraryPalette.charcoal)
        .ignoresSafeArea()
        let (segWin, segRep) = try await renderOffscreen(segView, size: CGSize(width: 240, height: 80))
        defer { segWin.orderOut(nil); segWin.close() }

        // Disabled "Transcript" segment sits on the right half of the centred control (x ~ 115...190, y: 20...60).
        let segFill = try XCTUnwrap(pixelRGB(in: segRep, x: 155, yFromTop: 24))
        XCTAssertEqual(segFill.r, 0x3B / 255.0, accuracy: 0.04, "disabled segment fill was dimmed")
        let segTextPixels = sampleRegion(in: segRep, xs: 120...185, ysFromTop: 28...52)
        let segMaxLum = segTextPixels.map(\.luminance).max() ?? 0
        XCTAssertGreaterThanOrEqual(
            contrastRatio(segMaxLum, segFill.luminance), 4.5,
            "disabled segment label fell below WCAG AA (likely system-dimmed)"
        )

        // 3. Disabled PastelToggleStyle (on and off) on raised ground.
        let toggleView = HStack(spacing: 24) {
            Toggle("On", isOn: .constant(true)).labelsHidden().toggleStyle(PastelToggleStyle()).disabled(true)
            Toggle("Off", isOn: .constant(false)).labelsHidden().toggleStyle(PastelToggleStyle()).disabled(true)
        }
        .fixedSize()
        .frame(width: 160, height: 80, alignment: .center)
        .background(PastelCards.raised)
        .ignoresSafeArea()
        let (togWin, togRep) = try await renderOffscreen(toggleView, size: CGSize(width: 160, height: 80))
        defer { togWin.orderOut(nil); togWin.close() }

        // HStack width = 38 + 24 + 38 = 100, centred in 160 -> x: 30...130; y centred at 40.
        // Left toggle (disabled ON, x: 30...68): track #A3A3A3 on left (x=38), knob #1C1C1C on right (x=57).
        let onTrack = try XCTUnwrap(pixelRGB(in: togRep, x: 38, yFromTop: 40))
        let onKnob = try XCTUnwrap(pixelRGB(in: togRep, x: 57, yFromTop: 40))
        XCTAssertEqual(onTrack.r, 0xA3 / 255.0, accuracy: 0.04, "disabled-on toggle track was dimmed")
        XCTAssertGreaterThanOrEqual(contrastRatio(onTrack.luminance, onKnob.luminance), 4.5)

        // Right toggle (disabled OFF, x: 92...130): knob #B5B5B5 on left (x=103), track #3B3B3B on right (x=122).
        let offKnob = try XCTUnwrap(pixelRGB(in: togRep, x: 103, yFromTop: 40))
        let offTrack = try XCTUnwrap(pixelRGB(in: togRep, x: 122, yFromTop: 40))
        XCTAssertEqual(offTrack.r, 0x3B / 255.0, accuracy: 0.04, "disabled-off toggle track was dimmed")
        XCTAssertGreaterThanOrEqual(contrastRatio(offKnob.luminance, offTrack.luminance), 4.5)
    }

    // MARK: - Finding 11 & Review item 3: Marks match transcript segments and untimed fallback

    func testTranscriptMarkMatcherFindsContainingAndNearestSegments() {
        let segments = [
            TranscriptSegment(text: "First point about radians.", startMs: 10_000, endMs: 20_000),
            TranscriptSegment(text: "   \n  ", startMs: 21_000, endMs: 25_000),
            TranscriptSegment(text: "This will be on the exam.", startMs: 30_000, endMs: 40_000),
            TranscriptSegment(text: "Closing remarks.", startMs: 60_000, endMs: 70_000),
        ]
        let body = CaptureDetail.TranscriptBody(fullText: "", segments: segments, engine: "parakeet")
        let filtered = TranscriptMarkMatcher.nonEmptySegments(in: body)
        XCTAssertEqual(filtered.count, 3)

        // Exact containment.
        XCTAssertEqual(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 35_000, in: filtered), 1)
        XCTAssertEqual(
            TranscriptMarkMatcher.spokenQuote(atMs: 35_000, in: filtered),
            "This will be on the exam."
        )

        // Midpoint tie between [10_000, 20_000] and [30_000, 40_000] breaks toward earlier segment.
        XCTAssertEqual(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 25_000, in: filtered), 0)

        // Closer to the second segment.
        XCTAssertEqual(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 28_000, in: filtered), 1)

        // Before first and after last.
        XCTAssertEqual(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 0, in: filtered), 0)
        XCTAssertEqual(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 99_000, in: filtered), 2)

        // Empty transcript yields nil.
        XCTAssertNil(TranscriptMarkMatcher.nearestSegmentIndex(atMs: 10_000, in: []))
        XCTAssertNil(TranscriptMarkMatcher.spokenQuote(atMs: 10_000, in: []))
    }

    func testMarkRowActionDistinguishesTimedUntimedAndUnavailableTranscripts() {
        let segments = [
            TranscriptSegment(text: "On the exam.", startMs: 30_000, endMs: 40_000),
        ]

        let timed = TranscriptMarkMatcher.rowAction(
            atMs: 35_000, transcriptAvailable: true, segments: segments
        )
        XCTAssertEqual(timed, .jumpToSegment(0))
        XCTAssertEqual(timed.trailingTitle, "Transcript")
        XCTAssertEqual(timed.accessibilityHint, "Opens the transcript at this mark")
        XCTAssertEqual(timed.helpText(atMs: 35_000), "Open the transcript at 0:35")

        // Full-text-only transcript (no timed segments) must not advertise an at-this-mark jump.
        let untimed = TranscriptMarkMatcher.rowAction(
            atMs: 35_000, transcriptAvailable: true, segments: []
        )
        XCTAssertEqual(untimed, .openTranscript)
        XCTAssertEqual(untimed.trailingTitle, "Open transcript")
        XCTAssertEqual(untimed.accessibilityHint, "Opens the transcript")
        XCTAssertEqual(untimed.helpText(atMs: 35_000), "Open the transcript")

        // No transcript at all stays inert.
        let unavailable = TranscriptMarkMatcher.rowAction(
            atMs: 35_000, transcriptAvailable: false, segments: segments
        )
        XCTAssertEqual(unavailable, .none)
        XCTAssertNil(unavailable.trailingTitle)
        XCTAssertNil(unavailable.accessibilityHint)
    }

    // MARK: - Finding 16 & Review item 5: Folder subject formatting (including capital English)

    func testFolderSubtitleIncludesSubjectAndPreservesEnglishCapitalisation() {
        XCTAssertEqual(CardColumn.subtitleText(count: 14, subject: nil), "14 lectures")
        XCTAssertEqual(
            CardColumn.subtitleText(count: 14, subject: .maths),
            "14 lectures · notes shaped for maths"
        )
        XCTAssertEqual(
            CardColumn.subtitleText(count: 6, subject: .english),
            "6 lectures · notes shaped for English"
        )
        XCTAssertEqual(
            CardColumn.subtitleText(count: 1, subject: .computerScience),
            "1 lecture · notes shaped for computer science"
        )
    }

    func testReadingPaneMetadataIncludesSubjectAndPreservesEnglishCapitalisation() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let startedAt = now.addingTimeInterval(-3600)
        let plain = ReadingPaneMetadata.line(
            startedAt: startedAt, durationSeconds: 52 * 60, subject: nil, now: now
        )
        let maths = ReadingPaneMetadata.line(
            startedAt: startedAt, durationSeconds: 52 * 60, subject: .maths, now: now
        )
        let english = ReadingPaneMetadata.line(
            startedAt: startedAt, durationSeconds: 52 * 60, subject: .english, now: now
        )
        XCTAssertFalse(plain.contains("notes"))
        XCTAssertEqual(maths, "\(plain) · maths notes")
        XCTAssertEqual(english, "\(plain) · English notes")
    }

    // MARK: - Finding 20: Segmented control height & deduped regeneration copy

    func testSegmentedControlMatchesToolbarControlHeight() {
        XCTAssertEqual(LibrarySegmentedControl.outerHeight, PastelChrome.controlSize)
    }

    func testRegenerationNoteIsSuppressedWhenNewVersionBannerIsVisible() throws {
        let sections = try JSONDecoder().decode(
            NoteSections.self,
            from: Data(#"{"summary": "Kept summary."}"#.utf8)
        )
        let note = NoteVersion(id: "n1", sections: sections, model: "premium", generatedAt: Date())
        let generating = CaptureDetail(
            id: "c1", type: .lecture, title: "Radians", startedAt: Date(),
            durationSeconds: 3000, status: "generating", hasNotes: true,
            noteFailure: nil, folderId: nil, transcript: nil, bookmarks: [], notes: [note]
        )

        XCTAssertFalse(ReadingPaneMetadata.showsRegenerationNote(
            detail: generating, isShowingTranscript: false, regenerationNote: "A new version is coming."
        ))
        XCTAssertTrue(ReadingPaneMetadata.showsRegenerationNote(
            detail: generating, isShowingTranscript: true, regenerationNote: "A new version is coming."
        ))

        let ready = CaptureDetail(
            id: "c1", type: .lecture, title: "Radians", startedAt: Date(),
            durationSeconds: 3000, status: "ready", hasNotes: true,
            noteFailure: nil, folderId: nil, transcript: nil, bookmarks: [], notes: [note]
        )
        XCTAssertTrue(ReadingPaneMetadata.showsRegenerationNote(
            detail: ready, isShowingTranscript: false, regenerationNote: "Could not reach server."
        ))
        XCTAssertFalse(ReadingPaneMetadata.showsRegenerationNote(
            detail: ready, isShowingTranscript: false, regenerationNote: nil
        ))
    }

    // MARK: - Offscreen render helpers

    private final class StubReader: LibraryReading, @unchecked Sendable {
        let folders: [Folder]
        let captures: [CaptureSummary]
        let detail: CaptureDetail

        init(folders: [Folder], captures: [CaptureSummary], detail: CaptureDetail) {
            self.folders = folders
            self.captures = captures
            self.detail = detail
        }

        func listFolders() async throws -> [Folder] { folders }
        func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary] { captures }
        func fetchCapture(id: String) async throws -> CaptureDetail { detail }
        func regenerateNotes(captureId: String) async throws -> RegenerationRequest {
            RegenerationRequest(model: nil, alreadyRunning: true)
        }
    }

    private struct RGB {
        let r: Double
        let g: Double
        let b: Double

        var luminance: Double {
            func linear(_ c: Double) -> Double {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
    }

    private func contrastRatio(_ l1: Double, _ l2: Double) -> Double {
        (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func renderOffscreen<V: View>(
        _ view: V, size: CGSize
    ) async throws -> (NSWindow, NSBitmapImageRep) {
        let window = UnconstrainedTestWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentViewController = NSHostingController(rootView: view.preferredColorScheme(.dark))
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(350))

        let content = try XCTUnwrap(window.contentView)
        let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: rep)
        return (window, rep)
    }

    private func pixelRGB(in rep: NSBitmapImageRep, x: Int, yFromTop: Int) -> RGB? {
        let scaleX = Double(rep.pixelsWide) / Double(max(1, rep.size.width))
        let scaleY = Double(rep.pixelsHigh) / Double(max(1, rep.size.height))
        let px = max(0, min(rep.pixelsWide - 1, Int((Double(x) * scaleX).rounded())))
        let py = max(0, min(rep.pixelsHigh - 1, Int((Double(yFromTop) * scaleY).rounded())))
        guard let color = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { return nil }
        return RGB(r: Double(color.redComponent), g: Double(color.greenComponent), b: Double(color.blueComponent))
    }

    private func sampleRegion(
        in rep: NSBitmapImageRep, xs: ClosedRange<Int>, ysFromTop: ClosedRange<Int>
    ) -> [RGB] {
        var result: [RGB] = []
        for y in ysFromTop {
            for x in xs {
                if let rgb = pixelRGB(in: rep, x: x, yFromTop: y) {
                    result.append(rgb)
                }
            }
        }
        return result
    }

    private static var fontRegistered = false
    private static func registerBundledFont() {
        guard !fontRegistered else { return }
        fontRegistered = true
        var root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            let parent = root.deletingLastPathComponent()
            guard parent.path != root.path else { return }
            root = parent
        }
        let directory = root.appendingPathComponent("Resources/Fonts")
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("GoogleSansFlex") && $0.pathExtension == "ttf" }
        for file in files { CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) }
    }
}

private final class UnconstrainedTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
