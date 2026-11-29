# D · Pastel Cards Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship direction D · Pastel Cards as one dark-only design system, starting with shared tokens and the Mac app, with the server search endpoint as a prerequisite phase, and with the iPhone, widget and website phases gated on the decisions listed below.

**Architecture:** `design-tokens.json` (repo root) is the normative token file and `DESIGN.md` explains it. Platform-neutral token values, state logic (stage strip, card treatment, masonry packing, search matching, privacy copy, lock-screen text) live in `Sources/MurmurKit` as pure Swift with no SwiftUI, so both the harness and `swift test` cover them and the iPhone app reuses them. Mac views in `Sources/MurmurCore/UI` convert those tokens to SwiftUI `Color`/`Font`. The backend gains `GET /api/search` for note text and transcripts.

**Tech Stack:** Swift 6, SwiftUI + AppKit (macOS 14+), SwiftPM, XCTest (plus the bundled harness in `Tests/Harness`), Next.js 16 route handlers, Drizzle ORM, PGlite + Vitest. Font: Google Sans Flex variable TTF (SIL OFL 1.1).

## Global Constraints

- **D everywhere, dark-only.** No light variant is built. Every Murmur window pins the dark appearance.
- **Tokens:** every colour comes from `design-tokens.json` via `MurmurKit` token types. No hex literal in any view. `rg '#[0-9A-Fa-f]{6}|0x[0-9A-Fa-f]{6}' Sources/MurmurCore/UI` must match nothing after Task 21.
- **Tint mapping (user):** sage→teal `#8FCDBF`, tan→peach `#F6CD8F`, clay→salmon `#F2AB93`, slate→cyan `#94DCE8`, moss→lime `#E7EB9F`, rose→pink `#E895B0`, unfiled→lilac `#C893D6`.
- **Date ink (user):** each pastel's own muted ink (`dateInk` in the token file), never one grey.
- **One red (user):** `#FF6B5E` only for recording; on a pastel or white it carries a 1.5pt `#1C1C1C` ring or sits in an ink chip.
- **States (user):** card language only, no new hues. Ready = filled; on its way = 2pt dashed pastel outline + stage strip; failed / transcript only = `#2F2F2F` card with 2pt solid pastel rim + `#1C1C1C` chip.
- **Stages (user):** Saved → Transcribed → Uploaded → Notes, named only. No percentage on Mac or iPhone.
- **Search (user):** titles, folders, every note section and transcripts. Note text and transcripts come from `GET /api/search` (Phase S).
- **Manual start (user):** the Mac popover has "Start recording" beside the call-detection offer. Recording still only starts on a click.
- **Privacy copy (user):** describes current behaviour, promises nothing, never false. Banned phrases: "never leaves", "never uploaded", "nothing leaves", "never sent", "always stays".
- **Live Activity (user):** Mark only, no Stop. Lecture and folder names hidden unless "Show lecture name" is on (default off). Marks take a word only if "Add a word after marking" is on (default off). iOS deployment target stays 17.0.
- **Distribution (user):** iPhone through the App Store; Mac as a Developer ID–signed, notarised direct download from the website.
- **Paid by subscription (user):** prices are placeholders until supplied. Publisher name is a marked placeholder.
- **NotebookLM (user):** website only, labelled "coming soon".
- **Font:** Google Sans Flex, one variable file, `OFL.txt` shipped beside it. Never use "Google Sans" in a product or domain name.
- **Accessibility:** WCAG 2.2 AA; every text pair in `design-tokens.json › contrastFloors` ≥ its floor; targets ≥ 44pt on iPhone/touch web, ≥ 24pt on Mac; Reduce Motion honoured.
- **Repo rules (WORKLOG):** never `git add -A`, stage exact paths; never run `pnpm smoke:notes` or `pnpm db:migrate`. Tests: `swift test`, `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`, `cd backend && pnpm test`.
- **Commits:** one per task, message as given, ending with the trailer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- **[EYES-ON]** marks a task whose acceptance needs a person to look at the running app (`Scripts/bundle.sh debug && open build/Murmur.app`). The implementer does the automated steps and records what to check; the coordinator gets the human check done before the task is closed.

---

## Decisions needed before starting

Phase 0, Phase S and Phase 1 Tasks 7–20 can start without these. Each decision names what it blocks.

| # | Question | Options | Blocks |
|---|---|---|---|
| Q1 | Who holds the Developer ID Application certificate for the Mac app? Only "Apple Development" and "Murmur Local Signing" identities exist on this machine. | (a) Create one on the existing paid team `8G3H3PA9XJ` (the iOS team); (b) a different team; (c) postpone signing, ship ad-hoc for now | Task 22 |
| Q2 | How does the Mac app update itself? **Decided 2026-11-28: (c) Sparkle 2 with GitHub Releases as the host; which repo hosts the feed is pending** (make `Murmur-App` public, or a public releases-only repo). Built on `feature/mac-sparkle-updater`; see WORKLOG decision 29 | (a) Sparkle 2 with an appcast hosted with the website; (b) no auto-update in v1, the website shows the latest version; (c) Sparkle with GitHub Releases as the host | Task 23 |
| Q3 | Mac download artefact | (a) DMG; (b) ZIP (already produced by `make zip`); (c) both | Task 22, website download button |
| Q4 | Subscription billing and accounts | (a) App Store in-app subscription on iPhone, and a separate web checkout (Stripe or Paddle) for the Mac; (b) one web subscription unlocking both, with accounts; (c) iPhone-only purchase, Mac free for now | Website pricing, the "No account" privacy card, any paywall UI |
| Q5 | Where the website code lives | (a) new `web/` directory in this repo; (b) inside the existing `backend/` Next.js app as public pages; (c) a separate repository | Phase 4 |
| Q6 | Website stack and hosting | (a) Next.js on Vercel (same team as the backend); (b) Astro static site on Vercel; (c) plain HTML/CSS on any static host | Phase 4 |
| Q7 | Widget extension and App Group in the existing Xcode project | (a) yes, App Group `group.com.aariznanji.murmurnotes`; (b) yes, a different identifier | Phases 2 and 3 |
| Q8 | iOS 26 continued-processing task (draws a system progress bar, which conflicts with stages-only) | (a) don't adopt it; transcription finishes in the foreground or on next launch; (b) adopt it on iOS 26 only and accept the system bar; (c) defer | Phase 2 |
| Q9 | Mac Settings window | (a) fully custom D rows as drawn on p-4-0; (b) native `Form` in dark appearance with D colours and Google Sans Flex | Task 17 |
| Q10 | Deploying `GET /api/search` | (a) deploy to production as soon as Phase S passes; (b) preview deployment first, production with the Mac release | Task 20 going live |

---

## File map

**Shared (MurmurKit):**
- Create `Sources/MurmurKit/Design/HexColor.swift`: sRGB colour value and WCAG contrast.
- Create `Sources/MurmurKit/Design/DesignTokens.swift`: `Pastel`, `NeutralToken`, `TextToken`, `RecordingToken`, `PresentationToken`, `FolderTint.pastel`.
- Create `Sources/MurmurKit/Design/MasonryPacking.swift`: shortest-column placement and the featured (wide) card rule.
- Create `Sources/MurmurKit/Capture/StageStrip.swift`: the four named stages for a queued or synced lecture.
- Create `Sources/MurmurKit/Capture/CardTreatment.swift`: filled / outline / rimmed.
- Create `Sources/MurmurKit/Capture/LockScreenText.swift`: what the Lock Screen, Dynamic Island and widgets may say.
- Create `Sources/MurmurKit/Core/PrivacyCopy.swift`: the only privacy sentences the apps print.
- Create `Sources/MurmurKit/Capture/LibrarySearch.swift`: local matching, grouping, highlight ranges, merging server hits.
- Modify `Sources/MurmurKit/Core/MurmurPreferences.swift`: two new settings.
- Modify `Sources/MurmurKit/Sync/MurmurAPIClient.swift`: `search(_:folderId:)`.

**Backend:**
- Create `backend/src/api/search.ts`, `backend/src/app/api/search/route.ts`, `backend/tests/search.test.ts`, `backend/tests/searchRoute.test.ts`.

**Mac (MurmurCore):**
- Create `Sources/MurmurCore/UI/PastelPalette.swift`, `Sources/MurmurCore/UI/PastelType.swift`, `Sources/MurmurCore/UI/Components/` (`LectureCardView.swift`, `StageStripView.swift`, `RoundedControl.swift`, `StateChip.swift`, `Banner.swift`, `MasonryLayout.swift`, `SettingsRow.swift`).
- Create `Sources/MurmurCore/UI/PopoverContent.swift` (pure, harness-compiled), `Sources/MurmurCore/UI/PopoverView.swift`.
- Create `Sources/MurmurCore/UI/Library/SearchPane.swift`, `Sources/MurmurCore/UI/Library/FindBar.swift`.
- Modify `Sources/MurmurCore/MurmurApp.swift`, `Sources/MurmurCore/Core/AppState.swift`, `Sources/MurmurCore/UI/WindowPresenter.swift`, every file in `Sources/MurmurCore/UI/Library/`, `SettingsView.swift`, `OnboardingView.swift`, `MeetingPromptView.swift`, `HUDContentView.swift`, `RecordingHUD.swift`, `MenuBarView.swift` (deleted in Task 14).
- Delete `Sources/MurmurCore/UI/MurmurPalette.swift`, `Sources/MurmurCore/UI/MurmurType.swift` (Task 21).
- Resources: add `Resources/Fonts/GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf` and `Resources/Fonts/OFL-GoogleSansFlex.txt`; remove Figtree and Inter (Task 21). Modify `Resources/Info.plist`.
- Scripts: modify `Scripts/bundle.sh`, `Scripts/run-tests.sh`; create `Scripts/notarize.sh`, `Scripts/make-dmg.sh`.

**Tests:** create `Tests/MurmurTests/HexColorTests.swift`, `DesignTokensTests.swift`, `StageStripTests.swift`, `CardTreatmentTests.swift`, `MasonryPackingTests.swift`, `LockScreenTextTests.swift`, `PrivacyCopyTests.swift`, `LibrarySearchTests.swift`, `PopoverContentTests.swift`; `Tests/MurmurTests/AppKit/GoogleSansFlexTests.swift`, `Tests/MurmurTests/AppKit/PastelPaletteTests.swift`; modify `MurmurAPIClientTests.swift`, delete `Tests/MurmurTests/AppKit/TabularFiguresTests.swift` in Task 21 after its replacement passes.

---

## Phase 0 — Shared tokens and state logic (MurmurKit)

### Task 1: `HexColor` and WCAG contrast

**Files:**
- Create: `Sources/MurmurKit/Design/HexColor.swift`
- Test: `Tests/MurmurTests/HexColorTests.swift`

**Interfaces:**
- Produces: `public struct HexColor: Equatable, Hashable, Sendable { init(_ rgb: UInt32); init?(hexString: String); var rgb: UInt32; var hexString: String; var red/green/blue: Double; var relativeLuminance: Double; func contrast(against: HexColor) -> Double; func mixed(into: HexColor, amount: Double) -> HexColor }`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

/// The colour value every Murmur token is written in, and the contrast maths the design system's
/// accessibility floors are checked with. Plain numbers, no SwiftUI, so the harness runs it too.
final class HexColorTests: XCTestCase {

    func testParsesAndPrintsHex() throws {
        let color = try XCTUnwrap(HexColor(hexString: "#8fcdbf"))
        XCTAssertEqual(color.rgb, 0x8FCDBF)
        XCTAssertEqual(color.hexString, "#8FCDBF")
    }

    func testRejectsMalformedHex() {
        XCTAssertNil(HexColor(hexString: "#8FCDB"))
        XCTAssertNil(HexColor(hexString: "teal"))
        XCTAssertNil(HexColor(hexString: ""))
    }

    func testContrastMatchesTheWCAGFormula() {
        XCTAssertEqual(HexColor(0xFFFFFF).contrast(against: HexColor(0x000000)), 21, accuracy: 0.001)
        XCTAssertEqual(HexColor(0xFFFFFF).contrast(against: HexColor(0x252525)), 15.33, accuracy: 0.01)
        XCTAssertEqual(HexColor(0x929292).contrast(against: HexColor(0x252525)), 4.93, accuracy: 0.01)
        XCTAssertEqual(HexColor(0x423645).contrast(against: HexColor(0xC893D6)), 4.66, accuracy: 0.01)
    }

    func testContrastIsSymmetric() {
        let a = HexColor(0xC893D6), b = HexColor(0x423645)
        XCTAssertEqual(a.contrast(against: b), b.contrast(against: a), accuracy: 1e-9)
    }

    /// The current stage segment is the pastel mixed half into the charcoal. Pinned to the values
    /// in design-tokens.json so the derivation and the file cannot drift.
    func testMixingHalfIntoCharcoalGivesTheStageCurrentValue() {
        XCTAssertEqual(HexColor(0x8FCDBF).mixed(into: HexColor(0x252525), amount: 0.5), HexColor(0x5A7972))
        XCTAssertEqual(HexColor(0xC893D6).mixed(into: HexColor(0x252525), amount: 0.5), HexColor(0x765C7E))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter HexColorTests`
Expected: FAIL to compile with "cannot find 'HexColor' in scope".

- [ ] **Step 3: Write minimal implementation**

```swift
import Foundation

/// An sRGB colour as a 24-bit number.
///
/// MurmurKit may not import SwiftUI or CoreGraphics (see `Package.swift`), so the design tokens
/// are numbers here and each platform turns them into its own colour type. Keeping them numbers
/// is also what lets the harness check contrast without a UI framework.
public struct HexColor: Equatable, Hashable, Sendable {

    public let rgb: UInt32

    public init(_ rgb: UInt32) {
        self.rgb = rgb & 0xFFFFFF
    }

    /// `#RRGGBB` or `RRGGBB`, any case. Nil for anything else.
    public init?(hexString: String) {
        var text = hexString.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(value)
    }

    public var hexString: String { String(format: "#%06X", rgb) }

    public var red: Double { Double((rgb >> 16) & 0xFF) / 255 }
    public var green: Double { Double((rgb >> 8) & 0xFF) / 255 }
    public var blue: Double { Double(rgb & 0xFF) / 255 }

    /// WCAG 2.x relative luminance.
    public var relativeLuminance: Double {
        func linear(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2.x contrast ratio, 1...21.
    public func contrast(against other: HexColor) -> Double {
        let a = relativeLuminance, b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// This colour laid over `ground` at `amount` opacity, per channel, rounded.
    public func mixed(into ground: HexColor, amount: Double) -> HexColor {
        func channel(_ shift: UInt32) -> UInt32 {
            let top = Double((rgb >> shift) & 0xFF)
            let bottom = Double((ground.rgb >> shift) & 0xFF)
            return UInt32((top * amount + bottom * (1 - amount)).rounded())
        }
        return HexColor((channel(16) << 16) | (channel(8) << 8) | channel(0))
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter HexColorTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: PASS under both runners.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Design/HexColor.swift Tests/MurmurTests/HexColorTests.swift
git commit -m "feat(kit): a colour value with WCAG contrast, for the shared design tokens"
```

---

### Task 2: Design tokens in MurmurKit, checked against `design-tokens.json`

**Files:**
- Create: `Sources/MurmurKit/Design/DesignTokens.swift`
- Test: `Tests/MurmurTests/DesignTokensTests.swift`
- Read (do not modify): `design-tokens.json`

**Interfaces:**
- Consumes: `HexColor` (Task 1), `FolderTint` (`Sources/MurmurKit/Capture/FolderTint.swift`).
- Produces:
  - `public enum Pastel: String, CaseIterable, Sendable { case teal, peach, salmon, cyan, lime, pink, lilac; var fill: HexColor; var dateInk: HexColor; var stageCurrent: HexColor }`
  - `extension FolderTint { public var pastel: Pastel }`
  - `public enum NeutralToken: String, CaseIterable, Sendable { case charcoal, sidebar, raised, control, hairline, stagePending, fab, white; var color: HexColor }`
  - `public enum TextToken: String, CaseIterable, Sendable { case primary, body, secondary, tertiary, quiet, faint, onCard, onCardSecondary, onControlInverse; var color: HexColor }`
  - `public enum RecordingToken { static let dot: HexColor; static let ring: HexColor; static let ringWidth: Double }`
  - `public enum PresentationToken: String, CaseIterable, Sendable { case backdrop, inkOnBackdrop, mutedOnBackdrop; var color: HexColor }`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

/// `design-tokens.json` is the normative token file. These tests fail when the Swift tokens and
/// the file disagree, and when any pair the file promises falls under its contrast floor.
final class DesignTokensTests: XCTestCase {

    private struct Missing: Error {}

    /// Walks up from this file, then tries the working directory: the harness compiles a copy of
    /// this file under build/tests, and `Scripts/run-tests.sh` runs from the repo root.
    private func tokens() throws -> [String: Any] {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var candidates: [URL] = []
        for _ in 0..<6 {
            candidates.append(dir.appendingPathComponent("design-tokens.json"))
            dir.deleteLastPathComponent()
        }
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("design-tokens.json"))
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            XCTFail("design-tokens.json not found from \(#filePath)")
            throw Missing()
        }
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func color(_ json: [String: Any]) throws -> [String: Any] {
        try XCTUnwrap(json["color"] as? [String: Any])
    }

    private func hex(_ value: Any?) throws -> HexColor {
        try XCTUnwrap(HexColor(hexString: try XCTUnwrap(value as? String)))
    }

    func testPastelsMatchTheTokenFile() throws {
        let pastels = try XCTUnwrap(try color(tokens())["pastel"] as? [String: [String: String]])
        XCTAssertEqual(Set(pastels.keys), Set(Pastel.allCases.map(\.rawValue)))
        for pastel in Pastel.allCases {
            let entry = try XCTUnwrap(pastels[pastel.rawValue])
            XCTAssertEqual(pastel.fill, try hex(entry["fill"]), "\(pastel) fill")
            XCTAssertEqual(pastel.dateInk, try hex(entry["dateInk"]), "\(pastel) dateInk")
            XCTAssertEqual(pastel.stageCurrent, try hex(entry["stageCurrent"]), "\(pastel) stageCurrent")
        }
    }

    func testStageCurrentIsThePastelHalfIntoCharcoal() {
        for pastel in Pastel.allCases {
            XCTAssertEqual(pastel.stageCurrent, pastel.fill.mixed(into: NeutralToken.charcoal.color, amount: 0.5), "\(pastel)")
        }
    }

    func testTintMappingMatchesTheTokenFile() throws {
        let tint = try XCTUnwrap(try color(tokens())["tint"] as? [String: String])
        for folderTint in FolderTint.allCases {
            XCTAssertEqual(folderTint.pastel.rawValue, tint[folderTint.rawValue], "\(folderTint)")
        }
    }

    /// The user's mapping, spelled out so a reordering of either enum is a visible failure.
    func testTintMappingIsTheUsersMapping() {
        XCTAssertEqual(FolderTint.sage.pastel, .teal)
        XCTAssertEqual(FolderTint.tan.pastel, .peach)
        XCTAssertEqual(FolderTint.clay.pastel, .salmon)
        XCTAssertEqual(FolderTint.slate.pastel, .cyan)
        XCTAssertEqual(FolderTint.moss.pastel, .lime)
        XCTAssertEqual(FolderTint.rose.pastel, .pink)
        XCTAssertEqual(FolderTint.none.pastel, .lilac)
    }

    func testNeutralsTextRecordingAndPresentationMatchTheTokenFile() throws {
        let c = try color(tokens())
        let neutral = try XCTUnwrap(c["neutral"] as? [String: String])
        for token in NeutralToken.allCases { XCTAssertEqual(token.color, try hex(neutral[token.rawValue]), "\(token)") }
        let text = try XCTUnwrap(c["text"] as? [String: String])
        for token in TextToken.allCases { XCTAssertEqual(token.color, try hex(text[token.rawValue]), "\(token)") }
        let presentation = try XCTUnwrap(c["presentation"] as? [String: String])
        for token in PresentationToken.allCases { XCTAssertEqual(token.color, try hex(presentation[token.rawValue]), "\(token)") }
        let recording = try XCTUnwrap(c["recording"] as? [String: Any])
        XCTAssertEqual(RecordingToken.dot, try hex(recording["dot"]))
        XCTAssertEqual(RecordingToken.ring, try hex(recording["ring"]))
        XCTAssertEqual(RecordingToken.ringWidth, try XCTUnwrap(recording["ringWidth"] as? Double), accuracy: 0.001)
    }

    /// Every pair the file lists under contrastFloors, resolved from the file itself.
    func testEveryContrastFloorHolds() throws {
        let json = try tokens()
        let c = try color(json)
        let floors = try XCTUnwrap(json["contrastFloors"] as? [[String: Any]])
        XCTAssertGreaterThan(floors.count, 20)

        func resolve(_ path: String, pastel: String?) throws -> HexColor {
            let parts = path.split(separator: ".").map(String.init)
            if parts[0] == "pastel" {
                let pastels = try XCTUnwrap(c["pastel"] as? [String: [String: String]])
                return try hex(pastels[try XCTUnwrap(pastel)]?[parts[2]])
            }
            let group = try XCTUnwrap(c[parts[0]] as? [String: Any])
            return try hex(group[parts[1]])
        }

        for floor in floors {
            let fg = try XCTUnwrap(floor["fg"] as? String)
            let bg = try XCTUnwrap(floor["bg"] as? String)
            let min = try XCTUnwrap(floor["min"] as? Double)
            let perPastel = fg.contains("*") || bg.contains("*")
            for pastel in perPastel ? Pastel.allCases.map(\.rawValue) : [nil] {
                let ratio = try resolve(fg, pastel: pastel).contrast(against: try resolve(bg, pastel: pastel))
                XCTAssertGreaterThanOrEqual(ratio, min, "\(fg) on \(bg) \(pastel ?? "") is \(ratio)")
            }
        }
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter DesignTokensTests`
Expected: FAIL to compile: "cannot find 'Pastel' in scope".

- [ ] **Step 3: Write minimal implementation**

```swift
import Foundation

/// The D · Pastel Cards tokens, transcribed from `design-tokens.json` at the repo root.
///
/// The JSON is normative; `DesignTokensTests` fails when this file disagrees with it. Every
/// platform reads its colours from here, so a token changes in two places (the JSON and this
/// file) and nowhere else.

/// The seven card colours. A card's pastel is its folder's tint (`FolderTint.pastel`), never its
/// subject.
public enum Pastel: String, CaseIterable, Sendable {
    case teal, peach, salmon, cyan, lime, pink, lilac

    public var fill: HexColor {
        switch self {
        case .teal: return HexColor(0x8FCDBF)
        case .peach: return HexColor(0xF6CD8F)
        case .salmon: return HexColor(0xF2AB93)
        case .cyan: return HexColor(0x94DCE8)
        case .lime: return HexColor(0xE7EB9F)
        case .pink: return HexColor(0xE895B0)
        case .lilac: return HexColor(0xC893D6)
        }
    }

    /// The date and duration lines on a filled card. Quieter than the title, ≥ 4.6:1 on its fill.
    public var dateInk: HexColor {
        switch self {
        case .teal: return HexColor(0x3E514D)
        case .peach: return HexColor(0x655742)
        case .salmon: return HexColor(0x5B463E)
        case .cyan: return HexColor(0x435C60)
        case .lime: return HexColor(0x66674B)
        case .pink: return HexColor(0x503A41)
        case .lilac: return HexColor(0x423645)
        }
    }

    /// The stage segment that is under way: the fill mixed half into the charcoal ground.
    public var stageCurrent: HexColor {
        switch self {
        case .teal: return HexColor(0x5A7972)
        case .peach: return HexColor(0x8E795A)
        case .salmon: return HexColor(0x8C685C)
        case .cyan: return HexColor(0x5C8086)
        case .lime: return HexColor(0x868862)
        case .pink: return HexColor(0x865D6A)
        case .lilac: return HexColor(0x765C7E)
        }
    }
}

extension FolderTint {
    /// The user's mapping. Unfiled is lilac, so no folder shares unfiled's colour.
    public var pastel: Pastel {
        switch self {
        case .sage: return .teal
        case .tan: return .peach
        case .clay: return .salmon
        case .slate: return .cyan
        case .moss: return .lime
        case .rose: return .pink
        case .none: return .lilac
        }
    }
}

public enum NeutralToken: String, CaseIterable, Sendable {
    case charcoal, sidebar, raised, control, hairline, stagePending, fab, white

    public var color: HexColor {
        switch self {
        case .charcoal: return HexColor(0x252525)
        case .sidebar: return HexColor(0x1C1C1C)
        case .raised: return HexColor(0x2F2F2F)
        case .control: return HexColor(0x3B3B3B)
        case .hairline: return HexColor(0x333333)
        case .stagePending: return HexColor(0x4A4A4A)
        case .fab: return HexColor(0x161616)
        case .white: return HexColor(0xFFFFFF)
        }
    }
}

public enum TextToken: String, CaseIterable, Sendable {
    case primary, body, secondary, tertiary, quiet, faint, onCard, onCardSecondary, onControlInverse

    public var color: HexColor {
        switch self {
        case .primary: return HexColor(0xFFFFFF)
        case .body: return HexColor(0xF2F2F2)
        case .secondary: return HexColor(0xD6D6D6)
        case .tertiary: return HexColor(0xB5B5B5)
        case .quiet: return HexColor(0xA3A3A3)
        case .faint: return HexColor(0x929292)
        case .onCard: return HexColor(0x1C1C1C)
        case .onCardSecondary: return HexColor(0x2A2A2A)
        case .onControlInverse: return HexColor(0x1C1C1C)
        }
    }
}

/// The one hue outside the pastels. Only ever means "recording now".
public enum RecordingToken {
    public static let dot = HexColor(0xFF6B5E)
    /// Drawn around the dot whenever it sits on a pastel or on white.
    public static let ring = HexColor(0x1C1C1C)
    public static let ringWidth = 1.5
}

public enum PresentationToken: String, CaseIterable, Sendable {
    case backdrop, inkOnBackdrop, mutedOnBackdrop

    public var color: HexColor {
        switch self {
        case .backdrop: return HexColor(0xF6CD8F)
        case .inkOnBackdrop: return HexColor(0x1C1C1C)
        case .mutedOnBackdrop: return HexColor(0x5A4A2E)
        }
    }
}
```

Also replace the second paragraph of the doc comment on `FolderTint` in `Sources/MurmurKit/Capture/FolderTint.swift` (the one beginning "A *slot*, not a colour.") with:

```swift
/// A *slot*, not a colour. This type names the six tints and the seventh, absent case and holds
/// no red, green or blue. `FolderTint.pastel` (in `Design/DesignTokens.swift`) maps a slot to the
/// D · Pastel Cards colour; the numbers live there, beside every other token, and are checked
/// against `design-tokens.json`.
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter DesignTokensTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: PASS under both runners.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Design/DesignTokens.swift Sources/MurmurKit/Capture/FolderTint.swift Tests/MurmurTests/DesignTokensTests.swift
git commit -m "feat(kit): the Pastel Cards tokens, checked against design-tokens.json and its contrast floors"
```

---

### Task 3: The stage strip (Saved → Transcribed → Uploaded → Notes)

**Files:**
- Create: `Sources/MurmurKit/Capture/StageStrip.swift`
- Test: `Tests/MurmurTests/StageStripTests.swift`

**Interfaces:**
- Consumes: `QueuedCapture` (`Sources/MurmurKit/Sync/SyncQueue.swift`), `WaitingSectionText.status(for:on:)` and `.Device`, `CaptureSummary`, `CaptureBadge.of(_:)`.
- Produces:
  - `public enum PipelineStage: Int, CaseIterable, Sendable { case saved, transcribed, uploaded, notes; var label: String }`
  - `public enum StageProgress: Equatable, Sendable { case done, current, pending, failed }`
  - `public struct StageStrip: Equatable, Sendable { let stages: [StageProgress]; let words: String; let needsAttention: Bool; var activeStage: PipelineStage?; var accessibilityLabel: String; static func of(_ item: QueuedCapture, on device: WaitingSectionText.Device) -> StageStrip; static func of(_ capture: CaptureSummary) -> StageStrip? }`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

/// Where a lecture is, in four named stages and no percentage (user decision).
final class StageStripTests: XCTestCase {

    private func payload() -> CapturePayload {
        CapturePayload(
            clientId: UUID(), type: .lecture, title: "Thermodynamics",
            startedAt: Date(timeIntervalSince1970: 1_000), durationSeconds: 5_400,
            transcript: .notYetTranscribed
        )
    }

    private func summary(status: String, hasNotes: Bool, noteFailure: String? = nil) -> CaptureSummary {
        CaptureSummary(
            id: "cap_1", type: .lecture, title: "Riemann sums",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 3000,
            status: status, hasNotes: hasNotes, noteFailure: noteFailure, folderId: "f_1"
        )
    }

    func testStageLabelsAreTheFourNamedStages() {
        XCTAssertEqual(PipelineStage.allCases.map(\.label), ["Saved", "Transcribed", "Uploaded", "Notes"])
    }

    func testARecordingStillOwingATranscriptIsOnTranscribed() {
        let strip = StageStrip.of(QueuedCapture(payload: payload(), needsTranscription: true), on: .mac)
        XCTAssertEqual(strip.stages, [.done, .current, .pending, .pending])
        XCTAssertEqual(strip.activeStage, .transcribed)
        XCTAssertEqual(strip.words, "Not transcribed yet")
        XCTAssertTrue(strip.needsAttention)
    }

    func testAMissingSpeechModelSaysSoInTheDevicesWords() {
        let item = QueuedCapture(payload: payload(), needsTranscription: true, transcriptionFailure: .speechModelUnavailable)
        XCTAssertEqual(StageStrip.of(item, on: .mac).words, "Not transcribed — the speech model is not on this Mac")
    }

    func testATranscribedRecordingWaitingToUploadIsOnUploaded() {
        let strip = StageStrip.of(QueuedCapture(payload: payload()), on: .phone)
        XCTAssertEqual(strip.stages, [.done, .done, .current, .pending])
        XCTAssertEqual(strip.words, "Waiting to upload")
        XCTAssertFalse(strip.needsAttention)
    }

    func testMakingNotesIsOnNotes() throws {
        let strip = try XCTUnwrap(StageStrip.of(summary(status: "generating", hasNotes: false)))
        XCTAssertEqual(strip.stages, [.done, .done, .done, .current])
        XCTAssertEqual(strip.words, "Making notes…")
    }

    func testNotesThatDidNotGenerateFailTheLastStage() throws {
        let strip = try XCTUnwrap(StageStrip.of(summary(status: "ready", hasNotes: false, noteFailure: "The notes model didn't answer.")))
        XCTAssertEqual(strip.stages, [.done, .done, .done, .failed])
        XCTAssertEqual(strip.words, "Notes did not generate")
        XCTAssertTrue(strip.needsAttention)
    }

    func testAReadyLectureHasNoStrip() {
        XCTAssertNil(StageStrip.of(summary(status: "ready", hasNotes: true)))
    }

    /// A regeneration keeps the old notes readable, so the card stays filled and carries no strip.
    func testANewVersionComingHasNoStrip() {
        XCTAssertNil(StageStrip.of(summary(status: "generating", hasNotes: true)))
    }

    func testVoiceOverReadsTheStepAndTheWords() throws {
        let strip = try XCTUnwrap(StageStrip.of(summary(status: "generating", hasNotes: false)))
        XCTAssertEqual(strip.accessibilityLabel, "Step 4 of 4, Notes. Making notes…")
    }

    func testNoStageWordContainsAPercentage() {
        let strips = [
            StageStrip.of(QueuedCapture(payload: payload(), needsTranscription: true), on: .phone),
            StageStrip.of(QueuedCapture(payload: payload()), on: .phone),
        ] + ["transcribing", "syncing", "generating", "transcript_only", "failed"].compactMap {
            StageStrip.of(summary(status: $0, hasNotes: false))
        }
        for strip in strips { XCTAssertFalse(strip.words.contains("%"), strip.words) }
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter StageStripTests`
Expected: FAIL to compile: "cannot find 'StageStrip' in scope".

- [ ] **Step 3: Write minimal implementation**

```swift
import Foundation

/// The four named stages every lecture passes through, in order, on every surface.
public enum PipelineStage: Int, CaseIterable, Sendable {
    case saved, transcribed, uploaded, notes

    public var label: String {
        switch self {
        case .saved: return "Saved"
        case .transcribed: return "Transcribed"
        case .uploaded: return "Uploaded"
        case .notes: return "Notes"
        }
    }
}

public enum StageProgress: Equatable, Sendable {
    case done, current, pending, failed
}

/// Where one lecture is. Named stages and words only: no percentage, by user decision.
///
/// The words come from the vocabularies the library already speaks (`WaitingSectionText` for
/// what is still on this device, `CaptureBadge` for what the server reports), so the strip and
/// the card's chip can never say two different things.
public struct StageStrip: Equatable, Sendable {

    /// Always four, in `PipelineStage` order.
    public let stages: [StageProgress]
    public let words: String
    /// True when nothing will move without a person: draw the one action beside it.
    public let needsAttention: Bool

    public init(stages: [StageProgress], words: String, needsAttention: Bool) {
        precondition(stages.count == PipelineStage.allCases.count)
        self.stages = stages
        self.words = words
        self.needsAttention = needsAttention
    }

    /// The stage under way, or the one that failed.
    public var activeStage: PipelineStage? {
        stages.firstIndex(where: { $0 == .current || $0 == .failed })
            .flatMap(PipelineStage.init(rawValue:))
    }

    public var accessibilityLabel: String {
        guard let stage = activeStage else { return words }
        return "Step \(stage.rawValue + 1) of \(PipelineStage.allCases.count), \(stage.label). \(words)"
    }

    /// A recording still in this device's outbox.
    public static func of(_ item: QueuedCapture, on device: WaitingSectionText.Device) -> StageStrip {
        let status = WaitingSectionText.status(for: item, on: device)
        let stages: [StageProgress] = item.needsTranscription
            ? [.done, .current, .pending, .pending]
            : [.done, .done, .current, .pending]
        return StageStrip(stages: stages, words: status.label, needsAttention: status.needsAttention)
    }

    /// A lecture the server has. Nil when the card should be filled: notes ready, or a new
    /// version on its way with the old notes still readable.
    public static func of(_ capture: CaptureSummary) -> StageStrip? {
        let words = CaptureBadge.of(capture)?.label ?? capture.status
        if let failure = capture.noteFailure, !failure.isEmpty {
            return capture.hasNotes ? nil : StageStrip(stages: [.done, .done, .done, .failed], words: words, needsAttention: true)
        }
        if capture.hasNotes { return nil }
        switch capture.status {
        case "transcribing":
            return StageStrip(stages: [.done, .current, .pending, .pending], words: words, needsAttention: false)
        case "syncing":
            return StageStrip(stages: [.done, .done, .current, .pending], words: words, needsAttention: false)
        case "generating":
            return StageStrip(stages: [.done, .done, .done, .current], words: words, needsAttention: false)
        case "transcript_only":
            return StageStrip(stages: [.done, .done, .done, .failed], words: words, needsAttention: false)
        case "failed":
            return StageStrip(stages: [.done, .done, .done, .failed], words: words, needsAttention: true)
        default:
            return nil
        }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter StageStripTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Capture/StageStrip.swift Tests/MurmurTests/StageStripTests.swift
git commit -m "feat(kit): name the four stages a lecture passes through, with no percentage"
```

---

### Task 4: Card treatment (filled / outline / rimmed) and the featured card

**Files:**
- Create: `Sources/MurmurKit/Capture/CardTreatment.swift`
- Test: `Tests/MurmurTests/CardTreatmentTests.swift`

**Interfaces:**
- Consumes: `StageStrip` (Task 3), `CaptureSummary`, `QueuedCapture`.
- Produces:
  - `public enum CardTreatment: Equatable, Sendable { case filled(chip: String?); case outline(StageStrip); case rimmed(chip: String, showsAlertGlyph: Bool); static func of(_ capture: CaptureSummary) -> CardTreatment; static func of(_ item: QueuedCapture, on device: WaitingSectionText.Device) -> CardTreatment; static func featuredIndex(in captures: [CaptureSummary]) -> Int? }`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

/// The card language: every state is a fill, a dashed outline or a rim, with words. No new hues.
final class CardTreatmentTests: XCTestCase {

    private func summary(
        id: String = "cap_1", status: String, hasNotes: Bool,
        noteFailure: String? = nil, noteSummary: String? = nil
    ) -> CaptureSummary {
        CaptureSummary(
            id: id, type: .lecture, title: "Riemann sums",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 3000,
            status: status, hasNotes: hasNotes, noteFailure: noteFailure,
            noteSummary: noteSummary, folderId: "f_1"
        )
    }

    func testNotesReadyIsFilledWithNoChip() {
        XCTAssertEqual(CardTreatment.of(summary(status: "ready", hasNotes: true)), .filled(chip: nil))
    }

    func testNewVersionFailedIsFilledWithAChip() {
        XCTAssertEqual(
            CardTreatment.of(summary(status: "ready", hasNotes: true, noteFailure: "No answer.")),
            .filled(chip: "New version failed")
        )
    }

    func testNotesDidNotGenerateIsRimmedWithTheAlertGlyph() {
        XCTAssertEqual(
            CardTreatment.of(summary(status: "ready", hasNotes: false, noteFailure: "No answer.")),
            .rimmed(chip: "Notes did not generate", showsAlertGlyph: true)
        )
    }

    func testTranscriptOnlyIsRimmedWithoutTheGlyph() {
        XCTAssertEqual(
            CardTreatment.of(summary(status: "transcript_only", hasNotes: false)),
            .rimmed(chip: "Transcript only", showsAlertGlyph: false)
        )
    }

    func testDidNotFinishIsRimmedWithTheGlyph() {
        XCTAssertEqual(
            CardTreatment.of(summary(status: "failed", hasNotes: false)),
            .rimmed(chip: "Did not finish", showsAlertGlyph: true)
        )
    }

    func testMakingNotesIsAnOutline() throws {
        guard case .outline(let strip) = CardTreatment.of(summary(status: "generating", hasNotes: false)) else {
            return XCTFail("expected an outline")
        }
        XCTAssertEqual(strip.activeStage, .notes)
    }

    func testAnOutboxItemIsAlwaysAnOutline() {
        let item = QueuedCapture(payload: CapturePayload(
            clientId: UUID(), type: .lecture, title: "Zoom call",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 2820,
            transcript: .notYetTranscribed
        ), needsTranscription: true)
        guard case .outline = CardTreatment.of(item, on: .mac) else { return XCTFail("expected an outline") }
    }

    /// One wide card per grid: the newest lecture with readable notes and a summary line.
    func testTheFeaturedCardIsTheNewestReadyLectureWithASummary() {
        let captures = [
            summary(id: "a", status: "generating", hasNotes: false),
            summary(id: "b", status: "ready", hasNotes: true, noteSummary: nil),
            summary(id: "c", status: "ready", hasNotes: true, noteSummary: "Rotten boroughs."),
            summary(id: "d", status: "ready", hasNotes: true, noteSummary: "Later one."),
        ]
        XCTAssertEqual(CardTreatment.featuredIndex(in: captures), 2)
    }

    func testNoFeaturedCardWithoutASummary() {
        XCTAssertNil(CardTreatment.featuredIndex(in: [summary(status: "ready", hasNotes: true)]))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter CardTreatmentTests`
Expected: FAIL to compile: "cannot find 'CardTreatment' in scope".

- [ ] **Step 3: Write minimal implementation**

```swift
import Foundation

/// How a lecture card is drawn, decided once for every surface.
public enum CardTreatment: Equatable, Sendable {
    /// Pastel fill, ink title. A chip only when a new version failed and the old notes stand.
    case filled(chip: String?)
    /// 2pt dashed pastel outline on charcoal, white title, the stage strip and its words.
    case outline(StageStrip)
    /// `#2F2F2F` card, 2pt solid pastel rim, dark chip. The transcript is inside.
    case rimmed(chip: String, showsAlertGlyph: Bool)

    public static func of(_ capture: CaptureSummary) -> CardTreatment {
        if let failure = capture.noteFailure, !failure.isEmpty {
            return capture.hasNotes
                ? .filled(chip: "New version failed")
                : .rimmed(chip: "Notes did not generate", showsAlertGlyph: true)
        }
        if !capture.hasNotes {
            switch capture.status {
            case "transcript_only": return .rimmed(chip: "Transcript only", showsAlertGlyph: false)
            case "failed": return .rimmed(chip: "Did not finish", showsAlertGlyph: true)
            default: break
            }
        }
        if let strip = StageStrip.of(capture) { return .outline(strip) }
        return .filled(chip: nil)
    }

    public static func of(_ item: QueuedCapture, on device: WaitingSectionText.Device) -> CardTreatment {
        .outline(StageStrip.of(item, on: device))
    }

    /// The one card drawn wide in a grid: the first (newest) with readable notes and a summary.
    public static func featuredIndex(in captures: [CaptureSummary]) -> Int? {
        captures.firstIndex { capture in
            capture.hasNotes
                && (capture.noteFailure ?? "").isEmpty
                && !(capture.noteSummary ?? "").isEmpty
        }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter CardTreatmentTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Capture/CardTreatment.swift Tests/MurmurTests/CardTreatmentTests.swift
git commit -m "feat(kit): decide each lecture card's fill, outline or rim in one place"
```

---

### Task 5: Masonry packing

**Files:**
- Create: `Sources/MurmurKit/Design/MasonryPacking.swift`
- Test: `Tests/MurmurTests/MasonryPackingTests.swift`

**Interfaces:**
- Produces:
  - `public struct MasonryItem: Equatable, Sendable { let height: Double; let spansAllColumns: Bool; init(height:spansAllColumns:) }`
  - `public struct MasonryPlacement: Equatable, Sendable { let column: Int; let y: Double; let spansAllColumns: Bool }`
  - `public enum MasonryPacking { static func place(_ items: [MasonryItem], columnCount: Int, spacing: Double) -> [MasonryPlacement]; static func totalHeight(_ items: [MasonryItem], placements: [MasonryPlacement], spacing: Double) -> Double }`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

/// Cards go into the shortest column, in date order, so reading order stays newest-first.
final class MasonryPackingTests: XCTestCase {

    func testEachItemGoesToTheShortestColumnLeftmostOnTies() {
        let items = [100.0, 50, 80, 30].map { MasonryItem(height: $0) }
        let placed = MasonryPacking.place(items, columnCount: 2, spacing: 10)
        XCTAssertEqual(placed.map(\.column), [0, 1, 1, 0])
        XCTAssertEqual(placed.map(\.y), [0, 0, 60, 110])
    }

    func testAFullWidthItemStartsBelowTheTallestColumn() {
        let items = [
            MasonryItem(height: 100), MasonryItem(height: 40),
            MasonryItem(height: 60, spansAllColumns: true), MasonryItem(height: 20),
        ]
        let placed = MasonryPacking.place(items, columnCount: 2, spacing: 10)
        XCTAssertEqual(placed[2], MasonryPlacement(column: 0, y: 110, spansAllColumns: true))
        XCTAssertEqual(placed[3], MasonryPlacement(column: 0, y: 180, spansAllColumns: false))
    }

    func testTotalHeightIsTheTallestColumnWithoutTrailingSpacing() {
        let items = [100.0, 50, 80].map { MasonryItem(height: $0) }
        let placed = MasonryPacking.place(items, columnCount: 2, spacing: 10)
        XCTAssertEqual(MasonryPacking.totalHeight(items, placements: placed, spacing: 10), 140)
    }

    func testOneColumnIsAPlainStack() {
        let items = [10.0, 20].map { MasonryItem(height: $0) }
        XCTAssertEqual(MasonryPacking.place(items, columnCount: 1, spacing: 5).map(\.y), [0, 15])
    }

    func testEmptyInputPlacesNothing() {
        XCTAssertEqual(MasonryPacking.place([], columnCount: 3, spacing: 12), [])
        XCTAssertEqual(MasonryPacking.totalHeight([], placements: [], spacing: 12), 0)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter MasonryPackingTests`
Expected: FAIL to compile: "cannot find 'MasonryItem' in scope".

- [ ] **Step 3: Write minimal implementation**

```swift
import Foundation

public struct MasonryItem: Equatable, Sendable {
    public let height: Double
    public let spansAllColumns: Bool

    public init(height: Double, spansAllColumns: Bool = false) {
        self.height = height
        self.spansAllColumns = spansAllColumns
    }
}

public struct MasonryPlacement: Equatable, Sendable {
    public let column: Int
    public let y: Double
    public let spansAllColumns: Bool

    public init(column: Int, y: Double, spansAllColumns: Bool) {
        self.column = column
        self.y = y
        self.spansAllColumns = spansAllColumns
    }
}

/// Shortest-column-first placement for the library grids on Mac and iPhone.
///
/// Platform-neutral so both SwiftUI `Layout`s share one tested rule; each platform only measures
/// its cards and positions them where this says.
public enum MasonryPacking {

    public static func place(_ items: [MasonryItem], columnCount: Int, spacing: Double) -> [MasonryPlacement] {
        let columns = max(1, columnCount)
        var bottoms = Array(repeating: 0.0, count: columns)
        var placements: [MasonryPlacement] = []
        for item in items {
            if item.spansAllColumns {
                let y = bottoms.max() ?? 0
                placements.append(MasonryPlacement(column: 0, y: y, spansAllColumns: true))
                bottoms = Array(repeating: y + item.height + spacing, count: columns)
            } else {
                let shortest = bottoms.enumerated().min { $0.element < $1.element }?.offset ?? 0
                placements.append(MasonryPlacement(column: shortest, y: bottoms[shortest], spansAllColumns: false))
                bottoms[shortest] += item.height + spacing
            }
        }
        return placements
    }

    public static func totalHeight(_ items: [MasonryItem], placements: [MasonryPlacement], spacing: Double) -> Double {
        zip(items, placements).map { $1.y + $0.height }.max() ?? 0
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter MasonryPackingTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Design/MasonryPacking.swift Tests/MurmurTests/MasonryPackingTests.swift
git commit -m "feat(kit): shortest-column masonry placement shared by the Mac and iPhone grids"
```

---

### Task 6: Lock Screen privacy and mark-word settings

**Files:**
- Modify: `Sources/MurmurKit/Core/MurmurPreferences.swift` (add after the `asksForNameBeforeRecording` section)
- Create: `Sources/MurmurKit/Capture/LockScreenText.swift`
- Test: `Tests/MurmurTests/LockScreenTextTests.swift`

**Interfaces:**
- Produces:
  - `MurmurPreferences.showsLectureNameWhenLockedKey = "murmur.showsLectureNameWhenLocked"`, `showsLectureNameWhenLocked(in:) -> Bool` (default false), `setShowsLectureNameWhenLocked(_:in:)`
  - `MurmurPreferences.asksForMarkWordKey = "murmur.asksForMarkWord"`, `asksForMarkWord(in:) -> Bool` (default false), `setAsksForMarkWord(_:in:)`
  - `public enum LockScreenText { static func title(lecture: String, showsName: Bool) -> String; static func folderLabel(folder: String?, showsName: Bool) -> String }`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

/// What anyone near the phone can read. Private by default (user decision).
final class LockScreenTextTests: XCTestCase {

    private func defaults() -> UserDefaults {
        let name = "LockScreenTextTests-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        return suite
    }

    func testLectureNameIsHiddenByDefault() {
        XCTAssertFalse(MurmurPreferences.showsLectureNameWhenLocked(in: defaults()))
    }

    func testMarkWordIsOffByDefault() {
        XCTAssertFalse(MurmurPreferences.asksForMarkWord(in: defaults()))
    }

    func testBothSettingsRoundTrip() {
        let suite = defaults()
        MurmurPreferences.setShowsLectureNameWhenLocked(true, in: suite)
        MurmurPreferences.setAsksForMarkWord(true, in: suite)
        XCTAssertTrue(MurmurPreferences.showsLectureNameWhenLocked(in: suite))
        XCTAssertTrue(MurmurPreferences.asksForMarkWord(in: suite))
    }

    func testPrivateTitleSaysRecordingOnly() {
        XCTAssertEqual(LockScreenText.title(lecture: "Thermodynamics 4 — Entropy", showsName: false), "Recording")
    }

    func testNamedTitleShowsTheLecture() {
        XCTAssertEqual(LockScreenText.title(lecture: "Thermodynamics 4 — Entropy", showsName: true), "Thermodynamics 4 — Entropy")
    }

    func testPrivateFolderIsTheWordFolder() {
        XCTAssertEqual(LockScreenText.folderLabel(folder: "Linear Algebra", showsName: false), "Folder")
    }

    func testNamedFolderShowsItOrNoFolder() {
        XCTAssertEqual(LockScreenText.folderLabel(folder: "Linear Algebra", showsName: true), "Linear Algebra")
        XCTAssertEqual(LockScreenText.folderLabel(folder: nil, showsName: true), "No folder")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter LockScreenTextTests`
Expected: FAIL to compile: "type 'MurmurPreferences' has no member 'showsLectureNameWhenLocked'".

- [ ] **Step 3: Write minimal implementation**

In `MurmurPreferences.swift`, inside `public enum MurmurPreferences`, after `setAsksForNameBeforeRecording`:

```swift
    // MARK: - What the Lock Screen, Dynamic Island and widgets may show

    public static let showsLectureNameWhenLockedKey = "murmur.showsLectureNameWhenLocked"

    /// **Off** by user decision: anyone near the phone can read the Lock Screen. Chosen during
    /// onboarding and changeable in Settings › Privacy › Lock Screen & widgets.
    public static func showsLectureNameWhenLocked(in defaults: UserDefaults) -> Bool {
        (defaults.object(forKey: showsLectureNameWhenLockedKey) as? Bool) ?? false
    }

    public static func setShowsLectureNameWhenLocked(_ shows: Bool, in defaults: UserDefaults) {
        defaults.set(shows, forKey: showsLectureNameWhenLockedKey)
    }

    // MARK: - Whether a mark asks for a word

    public static let asksForMarkWordKey = "murmur.asksForMarkWord"

    /// **Off** by user decision: a mark is a bare tap unless the user asked for a word after it.
    public static func asksForMarkWord(in defaults: UserDefaults) -> Bool {
        (defaults.object(forKey: asksForMarkWordKey) as? Bool) ?? false
    }

    public static func setAsksForMarkWord(_ asks: Bool, in defaults: UserDefaults) {
        defaults.set(asks, forKey: asksForMarkWordKey)
    }
```

`Sources/MurmurKit/Capture/LockScreenText.swift`:

```swift
import Foundation

/// The words the Live Activity, Dynamic Island and widgets may print, given the privacy setting.
public enum LockScreenText {

    public static func title(lecture: String, showsName: Bool) -> String {
        showsName ? lecture : "Recording"
    }

    /// In Private mode the folder appears only as its colour swatch beside this word.
    public static func folderLabel(folder: String?, showsName: Bool) -> String {
        guard showsName else { return "Folder" }
        return folder ?? "No folder"
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter LockScreenTextTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Core/MurmurPreferences.swift Sources/MurmurKit/Capture/LockScreenText.swift Tests/MurmurTests/LockScreenTextTests.swift
git commit -m "feat(kit): keep lecture names off the Lock Screen unless asked, and marks a bare tap by default"
```

---

### Task 7: Local library search

**Files:**
- Create: `Sources/MurmurKit/Capture/LibrarySearch.swift`
- Test: `Tests/MurmurTests/LibrarySearchTests.swift`

**Interfaces:**
- Consumes: `CaptureSummary`, `Folder`, `QueuedCapture`.
- Produces:
  - `public enum SearchGroup: Int, CaseIterable, Sendable { case folders, lectureTitles, inNotes, inTranscripts; var heading: String }`
  - `public struct SearchHit: Equatable, Sendable { let group: SearchGroup; let captureId: String?; let folderId: String?; let title: String; let context: String?; let snippet: String?; let matchRanges: [Range<Int>]; let timestampMs: Int?; let note: String? }` (`matchRanges` are character offsets into `snippet` when present, else into `title`)
  - `public enum LibrarySearch { static let minimumQueryLength = 2; static func local(query: String, captures: [CaptureSummary], folders: [Folder], onThisDevice: [QueuedCapture]) -> [SearchHit]; static func ranges(of query: String, in text: String) -> [Range<Int>]; static func merge(local: [SearchHit], server: [SearchHit]) -> [SearchHit] }`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

/// What can be searched without the server: titles, folder names and the summary line the list
/// already holds. Note text and transcripts come from the server (`MurmurAPIClient.search`).
final class LibrarySearchTests: XCTestCase {

    private let day = Date(timeIntervalSince1970: 0)

    private func capture(_ id: String, _ title: String, summary: String? = nil, folderId: String? = "f_hist") -> CaptureSummary {
        CaptureSummary(id: id, type: .lecture, title: title, startedAt: day, durationSeconds: 60,
                       status: "ready", hasNotes: summary != nil, noteSummary: summary, folderId: folderId)
    }

    private let folders = [
        Folder(id: "f_hist", name: "Modern History", captureCount: 7, createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0)),
        Folder(id: "f_calc", name: "Calculus", captureCount: 14, createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0)),
    ]

    func testOneCharacterSearchesNothing() {
        XCTAssertEqual(LibrarySearch.local(query: "h", captures: [capture("a", "History")], folders: folders, onThisDevice: []), [])
    }

    func testRangesAreCaseInsensitiveAndFindEveryOccurrence() {
        XCTAssertEqual(LibrarySearch.ranges(of: "his", in: "History of his"), [0..<3, 11..<14])
    }

    func testFoldersComeBeforeTitlesBeforeSummaries() {
        let hits = LibrarySearch.local(
            query: "history",
            captures: [capture("a", "A short history of the integral", folderId: "f_calc"),
                       capture("b", "Fundamental theorem", summary: "Opened with a little history.", folderId: "f_calc")],
            folders: folders, onThisDevice: []
        )
        XCTAssertEqual(hits.map(\.group), [.folders, .lectureTitles, .inNotes])
        XCTAssertEqual(hits[0].title, "Modern History")
        XCTAssertEqual(hits[0].matchRanges, [7..<14])
        XCTAssertEqual(hits[2].context, "Summary")
        XCTAssertEqual(hits[2].snippet, "Opened with a little history.")
    }

    func testARecordingStillOnThisDeviceMatchesByTitleAndSaysSo() {
        let item = QueuedCapture(payload: CapturePayload(
            clientId: UUID(), type: .lecture, title: "Zoom call history seminar",
            startedAt: day, durationSeconds: 60, transcript: .notYetTranscribed
        ), needsTranscription: true)
        let hits = LibrarySearch.local(query: "history", captures: [], folders: [], onThisDevice: [item])
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].group, .lectureTitles)
        XCTAssertEqual(hits[0].note, "Still on this device. Matched by title only.")
    }

    func testMergeDropsServerDuplicatesAndKeepsGroupOrder() {
        let local = [SearchHit(group: .lectureTitles, captureId: "a", folderId: nil, title: "History", context: nil, snippet: nil, matchRanges: [0..<7], timestampMs: nil, note: nil)]
        let server = [
            SearchHit(group: .inTranscripts, captureId: "b", folderId: nil, title: "Price elasticity", context: "34:12", snippet: "…the history of petrol…", matchRanges: [8..<15], timestampMs: 2_052_000, note: nil),
            SearchHit(group: .inNotes, captureId: "c", folderId: nil, title: "Fundamental theorem", context: "Summary", snippet: "…a little history…", matchRanges: [11..<18], timestampMs: nil, note: nil),
            SearchHit(group: .inNotes, captureId: "c", folderId: nil, title: "Fundamental theorem", context: "Summary", snippet: "…a little history…", matchRanges: [11..<18], timestampMs: nil, note: nil),
        ]
        XCTAssertEqual(LibrarySearch.merge(local: local, server: server).map(\.group), [.lectureTitles, .inNotes, .inTranscripts])
    }

    func testGroupHeadingsAreTheDrawnOnes() {
        XCTAssertEqual(SearchGroup.allCases.map(\.heading), ["Folders", "Lecture titles", "In notes", "In transcripts"])
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter LibrarySearchTests`
Expected: FAIL to compile: "cannot find 'LibrarySearch' in scope".

- [ ] **Step 3: Write minimal implementation**

```swift
import Foundation

public enum SearchGroup: Int, CaseIterable, Sendable {
    case folders, lectureTitles, inNotes, inTranscripts

    public var heading: String {
        switch self {
        case .folders: return "Folders"
        case .lectureTitles: return "Lecture titles"
        case .inNotes: return "In notes"
        case .inTranscripts: return "In transcripts"
        }
    }
}

public struct SearchHit: Equatable, Sendable {
    public let group: SearchGroup
    public let captureId: String?
    public let folderId: String?
    /// The folder name for `.folders`, otherwise the lecture title.
    public let title: String
    /// "Summary", a section heading, or a transcript timestamp like "34:12".
    public let context: String?
    public let snippet: String?
    /// Character offsets into `snippet` when there is one, else into `title`.
    public let matchRanges: [Range<Int>]
    public let timestampMs: Int?
    /// A sentence saying what was not searched for this lecture, or nil.
    public let note: String?

    public init(group: SearchGroup, captureId: String?, folderId: String?, title: String, context: String?,
                snippet: String?, matchRanges: [Range<Int>], timestampMs: Int?, note: String?) {
        self.group = group
        self.captureId = captureId
        self.folderId = folderId
        self.title = title
        self.context = context
        self.snippet = snippet
        self.matchRanges = matchRanges
        self.timestampMs = timestampMs
        self.note = note
    }
}

public enum LibrarySearch {

    public static let minimumQueryLength = 2

    public static func ranges(of query: String, in text: String) -> [Range<Int>] {
        let needle = query.lowercased()
        let haystack = Array(text.lowercased())
        let pattern = Array(needle)
        guard !pattern.isEmpty, pattern.count <= haystack.count else { return [] }
        var found: [Range<Int>] = []
        var index = 0
        while index + pattern.count <= haystack.count {
            if Array(haystack[index..<(index + pattern.count)]) == pattern {
                found.append(index..<(index + pattern.count))
                index += pattern.count
            } else {
                index += 1
            }
        }
        return found
    }

    public static func local(query: String, captures: [CaptureSummary], folders: [Folder], onThisDevice: [QueuedCapture]) -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumQueryLength else { return [] }
        var hits: [SearchHit] = []
        for folder in folders {
            let found = ranges(of: trimmed, in: folder.name)
            if !found.isEmpty {
                hits.append(SearchHit(group: .folders, captureId: nil, folderId: folder.id, title: folder.name,
                                      context: nil, snippet: nil, matchRanges: found, timestampMs: nil, note: nil))
            }
        }
        for item in onThisDevice {
            let found = ranges(of: trimmed, in: item.payload.title)
            if !found.isEmpty {
                hits.append(SearchHit(group: .lectureTitles, captureId: nil, folderId: nil, title: item.payload.title,
                                      context: nil, snippet: nil, matchRanges: found, timestampMs: nil,
                                      note: "Still on this device. Matched by title only."))
            }
        }
        for capture in captures {
            let titleRanges = ranges(of: trimmed, in: capture.title)
            if !titleRanges.isEmpty {
                hits.append(SearchHit(group: .lectureTitles, captureId: capture.id, folderId: capture.folderId, title: capture.title,
                                      context: nil, snippet: nil, matchRanges: titleRanges, timestampMs: nil, note: nil))
            }
            if let summary = capture.noteSummary {
                let summaryRanges = ranges(of: trimmed, in: summary)
                if !summaryRanges.isEmpty {
                    hits.append(SearchHit(group: .inNotes, captureId: capture.id, folderId: capture.folderId, title: capture.title,
                                          context: "Summary", snippet: summary, matchRanges: summaryRanges, timestampMs: nil, note: nil))
                }
            }
        }
        return hits.enumerated()
            .sorted { ($0.element.group.rawValue, $0.offset) < ($1.element.group.rawValue, $1.offset) }
            .map(\.element)
    }

    /// Local hits first within each group, then server hits not already present.
    public static func merge(local: [SearchHit], server: [SearchHit]) -> [SearchHit] {
        var seen = Set<String>()
        var merged: [SearchHit] = []
        for hit in local + server {
            let key = "\(hit.group.rawValue)|\(hit.captureId ?? hit.folderId ?? hit.title)|\(hit.context ?? "")"
            if seen.insert(key).inserted { merged.append(hit) }
        }
        return merged.enumerated()
            .sorted { ($0.element.group.rawValue, $0.offset) < ($1.element.group.rawValue, $1.offset) }
            .map(\.element)
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter LibrarySearchTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Capture/LibrarySearch.swift Tests/MurmurTests/LibrarySearchTests.swift
git commit -m "feat(kit): search titles, folders and summary lines locally, grouped as drawn"
```

---

## Phase S — Server search endpoint (prerequisite for Task 20 and iPhone search)

Backend work in `backend/`. Run `cd backend && pnpm test` and `pnpm typecheck`. No migration is needed: the queries use `ILIKE` over existing columns, which is adequate for one user's library; a `pg_trgm` index is a later optimisation. Do **not** run `pnpm db:migrate`. Deploying is Q10.

### Task S1: Matchers for note sections and transcript segments

**Files:**
- Create: `backend/src/api/search.ts`
- Test: `backend/tests/search.test.ts`

**Interfaces:**
- Consumes: `NoteSections`, `TranscriptSegment` from `@/db/types`.
- Produces:
  - `export interface SearchMatch { section?: string; timestampMs?: number; snippet: string; ranges: [number, number][] }`
  - `export function findInSections(sections: NoteSections, query: string, max?: number): SearchMatch[]`
  - `export function findInSegments(segments: TranscriptSegment[], fullText: string, query: string, max?: number): SearchMatch[]`
  - `export function snippetAround(text: string, start: number, length: number, radius?: number): { snippet: string; offset: number }`

- [ ] **Step 1: Write the failing test**

```ts
import { describe, it, expect } from 'vitest'
import { findInSections, findInSegments, snippetAround } from '@/api/search'

describe('snippetAround', () => {
  it('cuts around the match with ellipses and reports where the match now starts', () => {
    const text = 'Newton and Leibniz found it independently and argued for decades over who was first.'
    const start = text.indexOf('decades')
    const { snippet, offset } = snippetAround(text, start, 'decades'.length, 20)
    expect(snippet.startsWith('…')).toBe(true)
    expect(snippet.endsWith('…')).toBe(true)
    expect(snippet.slice(offset, offset + 7)).toBe('decades')
  })
})

describe('findInSections', () => {
  it('names the section and finds text inside nested records', () => {
    const matches = findInSections({
      summary: 'Opened with a little history: Newton and Leibniz.',
      outline: [{ heading: 'History of the integral', points: [] }] as never,
    }, 'history')
    expect(matches.map((m) => m.section)).toEqual(['summary', 'outline'])
    const first = matches[0]
    expect(first.snippet.slice(first.ranges[0][0], first.ranges[0][1]).toLowerCase()).toBe('history')
  })

  it('is case-insensitive and returns nothing for no match', () => {
    expect(findInSections({ summary: 'Eigenvalues' }, 'EIGEN')).toHaveLength(1)
    expect(findInSections({ summary: 'Eigenvalues' }, 'lagrangian')).toEqual([])
  })
})

describe('findInSegments', () => {
  it('reports the timestamp of the segment that holds the match', () => {
    const segments = [
      { text: 'Right, last time we left the second law.', startMs: 0, endMs: 4000 },
      { text: 'Look at the history of petrol prices since 2008.', startMs: 2_052_000, endMs: 2_056_000 },
    ]
    const matches = findInSegments(segments, segments.map((s) => s.text).join(' '), 'history')
    expect(matches).toHaveLength(1)
    expect(matches[0].timestampMs).toBe(2_052_000)
  })

  it('falls back to the full text when there are no segments', () => {
    const matches = findInSegments([], 'A bit of history on Volta.', 'history')
    expect(matches[0].timestampMs).toBeUndefined()
    expect(matches[0].snippet).toContain('history')
  })
})
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd backend && pnpm vitest run tests/search.test.ts`
Expected: FAIL: "Failed to resolve import '@/api/search'".

- [ ] **Step 3: Write minimal implementation**

```ts
import type { NoteSections, TranscriptSegment } from '@/db/types'

/** One place a query matched: the section or timestamp, a short snippet, and match offsets in it. */
export interface SearchMatch {
  section?: string
  timestampMs?: number
  snippet: string
  ranges: [number, number][]
}

/** Every case-insensitive occurrence of `query` in `text`, as [start, end) offsets. */
function occurrences(text: string, query: string): [number, number][] {
  const haystack = text.toLowerCase()
  const needle = query.toLowerCase()
  const found: [number, number][] = []
  if (!needle) return found
  let index = haystack.indexOf(needle)
  while (index !== -1) {
    found.push([index, index + needle.length])
    index = haystack.indexOf(needle, index + needle.length)
  }
  return found
}

export function snippetAround(text: string, start: number, length: number, radius = 60): { snippet: string; offset: number } {
  const from = Math.max(0, start - radius)
  const to = Math.min(text.length, start + length + radius)
  const prefix = from > 0 ? '…' : ''
  const suffix = to < text.length ? '…' : ''
  return { snippet: `${prefix}${text.slice(from, to).trim()}${suffix}`, offset: prefix.length + (start - from) - (text.slice(from, to).length - text.slice(from, to).trimStart().length) }
}

/** Every string inside a section value, depth-first, so records and arrays are searched too. */
function strings(value: unknown): string[] {
  if (typeof value === 'string') return [value]
  if (Array.isArray(value)) return value.flatMap(strings)
  if (value && typeof value === 'object') return Object.values(value).flatMap(strings)
  return []
}

export function findInSections(sections: NoteSections, query: string, max = 3): SearchMatch[] {
  const matches: SearchMatch[] = []
  for (const [section, value] of Object.entries(sections)) {
    for (const text of strings(value)) {
      const first = occurrences(text, query)[0]
      if (!first) continue
      const { snippet, offset } = snippetAround(text, first[0], first[1] - first[0])
      matches.push({ section, snippet, ranges: [[offset, offset + (first[1] - first[0])]] })
      break
    }
    if (matches.length >= max) break
  }
  return matches
}

export function findInSegments(segments: TranscriptSegment[], fullText: string, query: string, max = 3): SearchMatch[] {
  const matches: SearchMatch[] = []
  if (segments.length === 0) {
    for (const [start, end] of occurrences(fullText, query).slice(0, max)) {
      const { snippet, offset } = snippetAround(fullText, start, end - start)
      matches.push({ snippet, ranges: [[offset, offset + (end - start)]] })
    }
    return matches
  }
  for (const segment of segments) {
    const first = occurrences(segment.text, query)[0]
    if (!first) continue
    const { snippet, offset } = snippetAround(segment.text, first[0], first[1] - first[0])
    matches.push({ timestampMs: segment.startMs, snippet, ranges: [[offset, offset + (first[1] - first[0])]] })
    if (matches.length >= max) break
  }
  return matches
}
```

If the `snippetAround` offset expression proves fiddly in review, replace it with: compute `slice = text.slice(from, to)`, `lead = slice.length - slice.trimStart().length`, `offset = prefix.length + (start - from) - lead`. The test in Step 1 is the arbiter.

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd backend && pnpm vitest run tests/search.test.ts && pnpm typecheck`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add backend/src/api/search.ts backend/tests/search.test.ts
git commit -m "feat(api): find a query inside note sections and transcript segments, with snippets"
```

### Task S2: `searchCaptures` over the database

**Files:**
- Modify: `backend/src/api/search.ts`
- Test: `backend/tests/search.test.ts` (append)

**Interfaces:**
- Consumes: `findInSections`, `findInSegments` (S1); `captures`, `transcripts`, `notes` from `@/db/schema`; `Database` from `@/db/client`.
- Produces:
  - `export interface SearchResult { kind: 'note' | 'transcript'; captureId: string; title: string; folderId: string | null; startedAt: string; section?: string; timestampMs?: number; snippet: string; ranges: [number, number][] }`
  - `export async function searchCaptures(db: Database, options: { query: string; folderId?: string | null; limit?: number }): Promise<{ results: SearchResult[]; truncated: boolean }>`

- [ ] **Step 1: Write the failing test** (append to `backend/tests/search.test.ts`)

```ts
import { beforeEach, afterEach } from 'vitest'
import { createTestDb } from './helpers/db'
import { captures, transcripts, notes, folders } from '@/db/schema'
import { searchCaptures } from '@/api/search'
import type { Database } from '@/db/client'

describe('searchCaptures', () => {
  let db: Database
  let close: () => Promise<void>
  let n = 0

  beforeEach(async () => { ({ db, close } = await createTestDb()) })
  afterEach(async () => { await close() })

  async function lecture(title: string, transcript: string, sections?: object, folderId?: string) {
    n += 1
    const [capture] = await db.insert(captures).values({
      clientId: `eeeeeeee-0000-4000-8000-${String(n).padStart(12, '0')}`,
      type: 'lecture', title, startedAt: new Date(`2026-11-0${n}T09:00:00Z`),
      durationSeconds: 3000, source: 'mac', folderId,
    }).returning()
    await db.insert(transcripts).values({ captureId: capture.id, fullText: transcript, engine: 'parakeet-tdt-v3' })
    if (sections) await db.insert(notes).values({ captureId: capture.id, sections, model: 'fake', promptVersion: '1' })
    return capture
  }

  it('finds note text and transcripts, newest lecture first, notes before transcripts', async () => {
    await lecture('Price elasticity', 'Look at the history of petrol prices.')
    const ftc = await lecture('Fundamental theorem', 'Calculus.', { summary: 'Opened with a little history.' })
    const { results } = await searchCaptures(db, { query: 'history' })
    expect(results.map((r) => [r.title, r.kind])).toEqual([
      ['Fundamental theorem', 'note'],
      ['Price elasticity', 'transcript'],
    ])
    expect(results[0].captureId).toBe(ftc.id)
    expect(results[0].section).toBe('summary')
  })

  it('searches only the newest note version', async () => {
    const c = await lecture('Riemann sums', 'Rectangles.', { summary: 'old wording mentions history' })
    await db.insert(notes).values({ captureId: c.id, sections: { summary: 'new wording' }, model: 'fake', promptVersion: '2', generatedAt: new Date('2027-01-01T00:00:00Z') })
    const { results } = await searchCaptures(db, { query: 'history' })
    expect(results).toEqual([])
  })

  it('scopes to a folder, and to unfiled with null', async () => {
    const [folder] = await db.insert(folders).values({ name: 'History' }).returning()
    await lecture('Filed', 'history here', undefined, folder.id)
    await lecture('Unfiled', 'history there')
    expect((await searchCaptures(db, { query: 'history', folderId: folder.id })).results.map((r) => r.title)).toEqual(['Filed'])
    expect((await searchCaptures(db, { query: 'history', folderId: null })).results.map((r) => r.title)).toEqual(['Unfiled'])
  })

  it('treats LIKE wildcards in the query as literal text', async () => {
    await lecture('Percent', 'growth was 100% that year')
    await lecture('Other', 'nothing to see')
    expect((await searchCaptures(db, { query: '0%' })).results.map((r) => r.title)).toEqual(['Percent'])
    expect((await searchCaptures(db, { query: '%' })).results.map((r) => r.title)).toEqual(['Percent'])
  })

  it('reports truncation at the limit', async () => {
    await lecture('One', 'history')
    await lecture('Two', 'history')
    const { results, truncated } = await searchCaptures(db, { query: 'history', limit: 1 })
    expect(results).toHaveLength(1)
    expect(truncated).toBe(true)
  })
})
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd backend && pnpm vitest run tests/search.test.ts`
Expected: FAIL: "searchCaptures is not exported".

- [ ] **Step 3: Write minimal implementation** (append to `backend/src/api/search.ts`)

```ts
import { and, desc, eq, ilike, inArray, isNull, or, sql } from 'drizzle-orm'
import type { Database } from '@/db/client'
import { captures, notes, transcripts } from '@/db/schema'

export interface SearchResult {
  kind: 'note' | 'transcript'
  captureId: string
  title: string
  folderId: string | null
  startedAt: string
  section?: string
  timestampMs?: number
  snippet: string
  ranges: [number, number][]
}

/** `%`, `_` and `\` are LIKE syntax; a student searching "100%" means the characters. */
function likePattern(query: string): string {
  return `%${query.replace(/[\\%_]/g, (c) => `\\${c}`)}%`
}

export async function searchCaptures(
  db: Database,
  options: { query: string; folderId?: string | null; limit?: number },
): Promise<{ results: SearchResult[]; truncated: boolean }> {
  const limit = options.limit ?? 50
  const pattern = likePattern(options.query)
  const folderFilter = 'folderId' in options
    ? (options.folderId === null ? isNull(captures.folderId) : eq(captures.folderId, options.folderId as string))
    : undefined

  // Candidates: lectures whose transcript or any note version contains the text.
  const candidates = await db.selectDistinct({
    id: captures.id, title: captures.title, folderId: captures.folderId, startedAt: captures.startedAt,
  })
    .from(captures)
    .leftJoin(transcripts, eq(transcripts.captureId, captures.id))
    .leftJoin(notes, eq(notes.captureId, captures.id))
    .where(and(folderFilter, or(ilike(transcripts.fullText, pattern), sql`${notes.sections}::text ILIKE ${pattern}`)))
    .orderBy(desc(captures.startedAt))
    .limit(limit + 1)

  const truncated = candidates.length > limit
  const ids = candidates.slice(0, limit).map((c) => c.id)
  if (ids.length === 0) return { results: [], truncated: false }

  const transcriptRows = await db.select().from(transcripts).where(inArray(transcripts.captureId, ids))
  const noteRows = await db.select().from(notes).where(inArray(notes.captureId, ids)).orderBy(desc(notes.generatedAt))
  const newestNote = new Map<string, (typeof noteRows)[number]>()
  for (const row of noteRows) if (!newestNote.has(row.captureId)) newestNote.set(row.captureId, row)

  const results: SearchResult[] = []
  for (const c of candidates.slice(0, limit)) {
    const base = { captureId: c.id, title: c.title, folderId: c.folderId, startedAt: c.startedAt.toISOString() }
    const note = newestNote.get(c.id)
    if (note) for (const m of findInSections(note.sections, options.query)) results.push({ kind: 'note', ...base, ...m })
  }
  for (const c of candidates.slice(0, limit)) {
    const base = { captureId: c.id, title: c.title, folderId: c.folderId, startedAt: c.startedAt.toISOString() }
    const t = transcriptRows.find((row) => row.captureId === c.id)
    if (t) for (const m of findInSegments(t.segments, t.fullText, options.query)) results.push({ kind: 'transcript', ...base, ...m })
  }
  return { results, truncated }
}
```

(Move the new `import` lines to the top of the file with the existing type import.)

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd backend && pnpm vitest run tests/search.test.ts && pnpm typecheck`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add backend/src/api/search.ts backend/tests/search.test.ts
git commit -m "feat(api): search the newest notes and every transcript, scoped by folder"
```

### Task S3: `GET /api/search` route

**Files:**
- Create: `backend/src/app/api/search/route.ts`
- Test: `backend/tests/searchRoute.test.ts`
- Modify: `backend/README.md` (API table: add the route)

**Interfaces:**
- Consumes: `searchCaptures` (S2), `authenticateRequest`, `unauthorized` (`@/auth/deviceKey`), `isUuid` (`@/api/ids`), `getDb`.
- Produces: `GET /api/search?q=<text>[&folderId=<uuid>|none]` → `200 { query, results: SearchResult[], truncated }`; `400 { error: 'query_too_short' }` when `q` trimmed is under 2 characters or over 200; `400 { error: 'invalid_folder' }`; `401` as other routes.

- [ ] **Step 1: Write the failing test**

```ts
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest'
import { createTestDb } from './helpers/db'
import { devices, captures, transcripts } from '@/db/schema'
import { generateDeviceKey, hashDeviceKey } from '@/auth/deviceKey'
import type { Database } from '@/db/client'

let db: Database
let close: () => Promise<void>
let key: string

vi.mock('@/db/client', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/db/client')>()),
  getDb: () => db,
}))

const { GET } = await import('@/app/api/search/route')

beforeEach(async () => {
  ;({ db, close } = await createTestDb())
  key = generateDeviceKey()
  await db.insert(devices).values({ name: 'mac', keyHash: hashDeviceKey(key) })
  const [c] = await db.insert(captures).values({
    clientId: 'ffffffff-0000-4000-8000-000000000001', type: 'lecture', title: 'Volta',
    startedAt: new Date('2026-11-10T09:00:00Z'), durationSeconds: 60, source: 'mac',
  }).returning()
  await db.insert(transcripts).values({ captureId: c.id, fullText: 'A bit of history on Volta.', engine: 'parakeet-tdt-v3' })
})
afterEach(async () => { await close() })

const get = (query: string, auth: string | false = `Bearer ${key}`) =>
  GET(new Request(`https://murmur.test/api/search${query}`, { headers: auth ? { authorization: auth } : {} }))

describe('GET /api/search', () => {
  it('refuses without a device key', async () => {
    expect((await get('?q=history', false)).status).toBe(401)
  })

  it('refuses a one-character query', async () => {
    const response = await get('?q=h')
    expect(response.status).toBe(400)
    expect(await response.json()).toEqual({ error: 'query_too_short' })
  })

  it('refuses a malformed folder id', async () => {
    expect((await get('?q=history&folderId=nope')).status).toBe(400)
  })

  it('returns transcript matches with a timestamp-free snippet when there are no segments', async () => {
    const response = await get('?q=history')
    expect(response.status).toBe(200)
    const body = await response.json() as { query: string; results: { kind: string; title: string }[]; truncated: boolean }
    expect(body.query).toBe('history')
    expect(body.results.map((r) => [r.kind, r.title])).toEqual([['transcript', 'Volta']])
    expect(body.truncated).toBe(false)
  })

  it('accepts folderId=none for the unfiled lectures', async () => {
    const body = await (await get('?q=history&folderId=none')).json() as { results: unknown[] }
    expect(body.results).toHaveLength(1)
  })
})
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd backend && pnpm vitest run tests/searchRoute.test.ts`
Expected: FAIL: "Failed to resolve import '@/app/api/search/route'".

- [ ] **Step 3: Write minimal implementation**

```ts
import { getDb } from '@/db/client'
import { authenticateRequest, unauthorized } from '@/auth/deviceKey'
import { isUuid } from '@/api/ids'
import { searchCaptures } from '@/api/search'

/**
 * Full-text search over note text and transcripts for the Mac and iPhone libraries. Titles,
 * folders and summary lines are searched on the device; this route covers what the device does
 * not hold. Audio is never searched, because the server never has it.
 */
export async function GET(request: Request): Promise<Response> {
  const db = getDb()
  const auth = await authenticateRequest(request, db)
  if (!auth.ok) return unauthorized(auth.reason)

  const url = new URL(request.url)
  const query = (url.searchParams.get('q') ?? '').trim()
  if (query.length < 2 || query.length > 200) {
    return Response.json({ error: 'query_too_short' }, { status: 400 })
  }

  const folderParam = url.searchParams.get('folderId')
  let options: { query: string; folderId?: string | null } = { query }
  if (folderParam === 'none') options = { query, folderId: null }
  else if (folderParam !== null) {
    if (!isUuid(folderParam)) return Response.json({ error: 'invalid_folder' }, { status: 400 })
    options = { query, folderId: folderParam }
  }

  const { results, truncated } = await searchCaptures(db, options)
  return Response.json({ query, results, truncated })
}
```

Check that `GET /api/captures` uses the same `folderId=none` spelling for unfiled (`FolderFilter.queryValue` in `Sources/MurmurKit`); if it uses a different word, use that word here and in the test.

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd backend && pnpm test && pnpm typecheck`
Expected: PASS, whole suite.

- [ ] **Step 5: Commit**

```bash
git add backend/src/app/api/search/route.ts backend/tests/searchRoute.test.ts backend/README.md
git commit -m "feat(api): GET /api/search for note text and transcripts"
```

### Task S4: `MurmurAPIClient.search`

**Files:**
- Modify: `Sources/MurmurKit/Sync/MurmurAPIClient.swift` (after `listCaptures`)
- Test: `Tests/MurmurTests/MurmurAPIClientTests.swift` (append)

**Interfaces:**
- Consumes: S3's response; `SearchHit`, `SearchGroup`, `LibrarySearch` (Task 7); `CaptureCardText.timestamp(ms:)` for "34:12".
- Produces: `public func search(_ query: String, in filter: FolderFilter = .all) async throws -> (hits: [SearchHit], truncated: Bool)`

- [ ] **Step 1: Write the failing test**

```swift
    func testSearchSendsTheQueryAndMapsGroups() async throws {
        StubProtocol.handler = { _ in (200, #"""
        {"query":"history","truncated":false,"results":[
          {"kind":"note","captureId":"c1","title":"Fundamental theorem","folderId":"f1","startedAt":"2026-11-05T09:00:00.000Z","section":"summary","snippet":"…a little history…","ranges":[[10,17]]},
          {"kind":"transcript","captureId":"c2","title":"Price elasticity","folderId":null,"startedAt":"2026-11-11T09:00:00.000Z","timestampMs":2052000,"snippet":"look at the history","ranges":[[12,19]]}
        ]}
        """#.data(using: .utf8)!) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let (hits, truncated) = try await client.search("history")

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.url?.path, "/api/search")
        XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "history")
        XCTAssertFalse(truncated)
        XCTAssertEqual(hits.map(\.group), [.inNotes, .inTranscripts])
        XCTAssertEqual(hits[0].context, "Summary")
        XCTAssertEqual(hits[1].context, "34:12")
        XCTAssertEqual(hits[1].timestampMs, 2_052_000)
        XCTAssertEqual(hits[0].matchRanges, [10..<17])
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter MurmurAPIClientTests/testSearchSendsTheQueryAndMapsGroups`
Expected: FAIL to compile: "value of type 'MurmurAPIClient' has no member 'search'".

- [ ] **Step 3: Write minimal implementation**

```swift
    /// Note text and transcripts that mention `query`, from `GET /api/search`. Titles, folders
    /// and summary lines are searched locally (`LibrarySearch.local`) and merged by the caller.
    public func search(_ query: String, in filter: FolderFilter = .all) async throws -> (hits: [SearchHit], truncated: Bool) {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/search"), resolvingAgainstBaseURL: false)
        var items = [URLQueryItem(name: "q", value: query)]
        if let value = filter.queryValue { items.append(URLQueryItem(name: "folderId", value: value)) }
        components?.queryItems = items
        guard let url = components?.url else { throw APIError.rejected("unbuildable search URL") }
        var request = authorised(URLRequest(url: url))
        request.timeoutInterval = timeouts.standard
        let (data, status) = try await Self.send(request, using: session)
        try Self.throwIfFailure(status: status, data: data)

        struct Result: Decodable {
            let kind: String; let captureId: String; let title: String; let folderId: String?
            let section: String?; let timestampMs: Int?; let snippet: String; let ranges: [[Int]]
        }
        struct Response: Decodable { let results: [Result]; let truncated: Bool }
        let decoded: Response
        do { decoded = try JSONDecoder().decode(Response.self, from: data) }
        catch { throw APIError.rejected("unreadable search results") }

        let hits = decoded.results.map { r in
            SearchHit(
                group: r.kind == "transcript" ? .inTranscripts : .inNotes,
                captureId: r.captureId, folderId: r.folderId, title: r.title,
                context: r.kind == "transcript"
                    ? r.timestampMs.map { CaptureCardText.timestamp(ms: $0) }
                    : r.section.map(SectionCatalogue.heading(forKey:)),
                snippet: r.snippet,
                matchRanges: r.ranges.compactMap { $0.count == 2 && $0[0] <= $0[1] ? $0[0]..<$0[1] : nil },
                timestampMs: r.timestampMs, note: nil
            )
        }
        return (hits, decoded.truncated)
    }
```

Before writing, open `Sources/MurmurKit/Capture/SectionCatalogue.swift` and use whatever function turns a section key into its display heading (the Library's note pane already prints "Summary" for `summary`); if its name differs from `heading(forKey:)`, call that one. Confirm `CaptureCardText.timestamp(ms:)` prints `34:12` for 2,052,000 ms; the outline already uses it.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter MurmurAPIClientTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Sync/MurmurAPIClient.swift Tests/MurmurTests/MurmurAPIClientTests.swift
git commit -m "feat(kit): ask the server for note text and transcript matches"
```

---

## Phase 1 — Mac app

Phase 1 replaces the archived terracotta "warm" look in every Mac surface: the menu-bar popover (today an `NSMenu`-style `MenuBarExtra`), the meeting offer, the recording HUD, the Library window, Settings and onboarding.

### Task 8: Privacy strings say what happens today, on both platforms

**Files:**
- Create: `Sources/MurmurKit/Core/PrivacyCopy.swift`
- Modify: `Resources/Info.plist:34` (`NSMicrophoneUsageDescription`), `ios/MurmurNotes/Info.plist:28` (`NSMicrophoneUsageDescription`)
- Test: `Tests/MurmurTests/PrivacyCopyTests.swift`

**Interfaces:**
- Produces: `public enum PrivacyCopy { static let bannedPhrases: [String]; static func statusLine(on: WaitingSectionText.Device) -> String; static func whereItGoes(on: WaitingSectionText.Device) -> String }`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

/// User decision: privacy copy describes current behaviour, promises nothing, and is never false.
final class PrivacyCopyTests: XCTestCase {

    private func repoFile(_ relative: String) throws -> String {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<6 {
            let candidate = dir.appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: candidate.path) { return try String(contentsOf: candidate, encoding: .utf8) }
            dir.deleteLastPathComponent()
        }
        return try String(contentsOf: URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(relative), encoding: .utf8)
    }

    private func assertNoPromise(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        for phrase in PrivacyCopy.bannedPhrases {
            XCTAssertFalse(text.lowercased().contains(phrase), "“\(phrase)” in: \(text)", file: file, line: line)
        }
    }

    func testAppCopyMakesNoPromise() {
        for device in [WaitingSectionText.Device.mac, .phone] {
            assertNoPromise(PrivacyCopy.statusLine(on: device))
            assertNoPromise(PrivacyCopy.whereItGoes(on: device))
        }
    }

    func testWhereItGoesNamesTheTranscriptAndTheDevice() {
        let mac = PrivacyCopy.whereItGoes(on: .mac)
        XCTAssertTrue(mac.contains("this Mac"))
        XCTAssertTrue(mac.contains("transcript"))
    }

    func testMacPermissionStringMakesNoPromise() throws {
        assertNoPromise(try repoFile("Resources/Info.plist"))
    }

    func testIPhonePermissionStringMakesNoPromise() throws {
        assertNoPromise(try repoFile("ios/MurmurNotes/Info.plist"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PrivacyCopyTests`
Expected: FAIL to compile ("cannot find 'PrivacyCopy'"); after Step 3's Swift file alone, `testMacPermissionStringMakesNoPromise` fails on "never leaves".

- [ ] **Step 3: Write minimal implementation**

`Sources/MurmurKit/Core/PrivacyCopy.swift`:

```swift
import Foundation

/// The only privacy sentences the apps print. They describe what Murmur does today and promise
/// nothing about the future (user decision). PRODUCT.md › Data flow today is the source.
public enum PrivacyCopy {

    /// Words that turn a description into a promise. `PrivacyCopyTests` keeps them out of the
    /// apps' copy and both permission strings.
    public static let bannedPhrases = ["never leaves", "never uploaded", "nothing leaves", "never sent", "always stays"]

    /// The Mac sidebar footer and similar one-liners.
    public static func statusLine(on device: WaitingSectionText.Device) -> String {
        "Transcribed on \(device.noun)."
    }

    /// Settings › Recording › Where it goes, and the iPhone's "How Murmur handles your recordings".
    public static func whereItGoes(on device: WaitingSectionText.Device) -> String {
        "Recordings are transcribed on \(device.noun). The transcript, not the audio, is sent to "
            + "your Murmur server, which asks an AI model to write the notes."
    }
}
```

`Resources/Info.plist`, replace the `NSMicrophoneUsageDescription` string with:

```xml
	<string>Murmur uses the microphone while you hold your dictation key, and for a class you choose to record after you click Record or Start recording, so your own questions are in the transcript. Speech is transcribed on this Mac.</string>
```

`ios/MurmurNotes/Info.plist`, replace the `NSMicrophoneUsageDescription` string with:

```xml
	<string>Murmur records the lectures you start so it can transcribe them on this iPhone.</string>
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter PrivacyCopyTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurKit/Core/PrivacyCopy.swift Tests/MurmurTests/PrivacyCopyTests.swift Resources/Info.plist ios/MurmurNotes/Info.plist
git commit -m "fix(privacy): describe where a recording goes today, without promising where it never will"
```

### Task 9: Bundle Google Sans Flex and select weights by axis

**Files:**
- Add: `Resources/Fonts/GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf`, `Resources/Fonts/OFL-GoogleSansFlex.txt`
- Create: `Sources/MurmurCore/UI/PastelType.swift`
- Test: `Tests/MurmurTests/AppKit/GoogleSansFlexTests.swift`
- Modify: `Scripts/bundle.sh:71-77` (comment: one variable face plus licences)

**Interfaces:**
- Produces:
  - `enum PastelFont { static let familyName: String; static func nsFont(size: CGFloat, weight: CGFloat, monospacedDigits: Bool = false) -> NSFont; static func font(size: CGFloat, weight: CGFloat, monospacedDigits: Bool = false) -> Font; static var isAvailable: Bool; static func auditOnce() }`
  - `struct PastelTextStyle { size; lineHeight; weight: CGFloat; tracking: CGFloat; monospacedDigits: Bool; var font: Font; var lineSpacing: CGFloat }`
  - `extension View { func pastelText(_ style: PastelTextStyle) -> some View }`
  - `enum PastelType` with one static per Mac role in `design-tokens.json › type.mac` (same names: `wordmark`, `libraryTitle`, `librarySubtitle`, `columnTitle`, `cardTitle`, `cardTitleWide`, `cardTitleNarrow`, `cardSummary`, `cardMeta`, `cardMetaNarrow`, `chip`, `progressTitle`, `statusLine`, `stageLabel`, `sidebarRow`, `sidebarRowSelected`, `sidebarCount`, `sidebarHeading`, `buttonSmall`, `button`, `buttonLarge`, `readingTitle`, `readingMeta`, `sectionHeading`, `body`, `outlineTime`, `resultStatement`, `bannerTitle`, `bannerBody`, `popoverTitle`, `popoverTimer`, `popoverBody`, `searchField`, `settingsGroup`, `settingsRowTitle`, `settingsRowDetail`, `settingsTab`, `settingsTabSelected`).

- [ ] **Step 1: Fetch the font and licence**

```bash
curl -fL -o "Resources/Fonts/GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf" \
  "https://raw.githubusercontent.com/google/fonts/main/ofl/googlesansflex/GoogleSansFlex%5BROND%2Copsz%2Cslnt%2Cwdth%2Cwght%5D.ttf"
curl -fL -o Resources/Fonts/OFL-GoogleSansFlex.txt \
  "https://raw.githubusercontent.com/google/fonts/main/ofl/googlesansflex/OFL.txt"
head -3 Resources/Fonts/OFL-GoogleSansFlex.txt
swift -e 'import CoreText; let u = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL; let d = (CTFontManagerCreateFontDescriptorsFromURL(u) as! [CTFontDescriptor])[0]; print(CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute)!, CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute)!)' "Resources/Fonts/GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf"
```

Expected: the OFL header line "Copyright 2015 The Google Sans Flex Authors", and a PostScript name and family name printed. Use the printed **family** name as `PastelFont.familyName`.

- [ ] **Step 2: Write the failing test**

```swift
import AppKit
import XCTest
@testable import MurmurCore

/// Google Sans Flex ships as one variable file; weight is chosen through the wght axis. These
/// measure the NSFont the type ramp wraps. SwiftUI rendering is checked by eye (Task 12).
final class GoogleSansFlexTests: XCTestCase {

    private static let registered: Bool = {
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Fonts")
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("GoogleSansFlex") }
        var ok = !files.isEmpty
        for file in files {
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) {
                let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
                if code != CTFontManagerError.alreadyRegistered.rawValue { ok = false }
            }
        }
        return ok
    }()

    private func width(_ text: String, _ font: NSFont) -> CGFloat {
        CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])), nil, nil, nil)
    }

    func testTheFaceRegistersAndIsFound() {
        XCTAssertTrue(Self.registered, "Resources/Fonts has no Google Sans Flex file, or it failed to register")
        XCTAssertTrue(PastelFont.isAvailable)
        XCTAssertEqual(PastelFont.nsFont(size: 17, weight: 400).familyName, PastelFont.familyName)
    }

    func testBoldIsWiderThanRegular() {
        XCTAssertTrue(Self.registered)
        let text = "Riemann sums"
        XCTAssertGreaterThan(width(text, PastelFont.nsFont(size: 38, weight: 700)), width(text, PastelFont.nsFont(size: 38, weight: 400)))
    }

    func testTabularDigitsAdvanceUniformly() {
        XCTAssertTrue(Self.registered)
        let font = PastelFont.nsFont(size: 40, weight: 500, monospacedDigits: true)
        let advances = ["0", "1", "4", "7"].map { width($0, font) }
        for advance in advances { XCTAssertEqual(advance, advances[0], accuracy: 0.01) }
    }

    func testMissingFaceFallsBackToTheSystemFontAtTheSameWeight() {
        let fallback = PastelFont.systemFallback(size: 15, weight: 700)
        XCTAssertEqual(fallback.fontDescriptor.symbolicTraits.contains(.bold), true)
    }
}
```

- [ ] **Step 3: Run test to verify it fails**

Run: `swift test --filter GoogleSansFlexTests`
Expected: FAIL to compile: "cannot find 'PastelFont' in scope".

- [ ] **Step 4: Write minimal implementation**

`Sources/MurmurCore/UI/PastelType.swift`:

```swift
import AppKit
import MurmurKit
import SwiftUI

/// Google Sans Flex, the one family Murmur draws in (SIL OFL 1.1, `Resources/Fonts/OFL-GoogleSansFlex.txt`).
///
/// A single variable file registered by `ATSApplicationFontsPath`. Weight is set on the `wght`
/// axis; optical size is left to Core Text so large titles get the display cut.
enum PastelFont {

    /// The family name the file declares (read in Task 9 Step 1).
    static let familyName = "Google Sans Flex"

    private static let wghtAxis = 0x77676874 // 'wght'

    static var isAvailable: Bool { NSFont(name: familyName, size: 12) != nil
        || NSFontManager.shared.font(withFamily: familyName, traits: [], weight: 5, size: 12) != nil }

    static func systemFallback(size: CGFloat, weight: CGFloat) -> NSFont {
        let mapped: NSFont.Weight = weight >= 700 ? .bold : weight >= 600 ? .semibold : weight >= 500 ? .medium : .regular
        return .systemFont(ofSize: size, weight: mapped)
    }

    static func nsFont(size: CGFloat, weight: CGFloat, monospacedDigits: Bool = false) -> NSFont {
        var attributes: [NSFontDescriptor.AttributeName: Any] = [
            .family: familyName,
            NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wghtAxis: weight],
        ]
        if monospacedDigits {
            attributes[.featureSettings] = [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]]
        }
        guard isAvailable, let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: attributes), size: size),
              font.familyName == familyName else {
            let fallback = systemFallback(size: size, weight: weight)
            return monospacedDigits ? .monospacedDigitSystemFont(ofSize: size, weight: .regular) : fallback
        }
        return font
    }

    static func font(size: CGFloat, weight: CGFloat, monospacedDigits: Bool = false) -> Font {
        Font(nsFont(size: size, weight: weight, monospacedDigits: monospacedDigits) as CTFont)
    }

    static func auditOnce() {
        guard !hasAudited else { return }
        hasAudited = true
        if isAvailable {
            murmurLog(.info, Log.ui, "ui", "Google Sans Flex registered")
        } else {
            murmurLog(.error, Log.ui, "ui", "Google Sans Flex missing — check Resources/Fonts and ATSApplicationFontsPath")
        }
    }

    nonisolated(unsafe) private static var hasAudited = false
}

struct PastelTextStyle {
    let size: CGFloat
    let lineHeight: CGFloat
    let weight: CGFloat
    /// em, as in design-tokens.json.
    let tracking: CGFloat
    let monospacedDigits: Bool

    init(_ size: CGFloat, _ lineHeight: CGFloat, weight: CGFloat = 400, tracking: CGFloat = 0, tabular: Bool = false) {
        self.size = size
        self.lineHeight = lineHeight
        self.weight = weight
        self.tracking = tracking
        self.monospacedDigits = tabular
    }

    var font: Font { PastelFont.font(size: size, weight: weight, monospacedDigits: monospacedDigits) }

    /// Leading added to the font's own line height; see the measured approach the old ramp used.
    var lineSpacing: CGFloat {
        let measured = PastelFont.nsFont(size: size, weight: weight)
        return max(0, lineHeight - (measured.ascender - measured.descender + measured.leading))
    }
}

extension View {
    func pastelText(_ style: PastelTextStyle) -> some View {
        font(style.font).tracking(style.tracking * style.size).lineSpacing(style.lineSpacing)
    }
}

/// Every Mac text role, transcribed from design-tokens.json › type.mac.
enum PastelType {
    static let wordmark = PastelTextStyle(22, 26, weight: 500)
    static let libraryTitle = PastelTextStyle(40, 44, tracking: -0.01)
    static let librarySubtitle = PastelTextStyle(15, 20)
    static let columnTitle = PastelTextStyle(28, 32)
    static let cardTitle = PastelTextStyle(21, 27)
    static let cardTitleWide = PastelTextStyle(27, 34)
    static let cardTitleNarrow = PastelTextStyle(17, 22)
    static let cardSummary = PastelTextStyle(15, 22)
    static let cardMeta = PastelTextStyle(13, 17, tabular: true)
    static let cardMetaNarrow = PastelTextStyle(12, 16, tabular: true)
    static let chip = PastelTextStyle(13, 17, weight: 500)
    static let progressTitle = PastelTextStyle(18, 24)
    static let statusLine = PastelTextStyle(13, 18)
    static let stageLabel = PastelTextStyle(11, 14)
    static let sidebarRow = PastelTextStyle(14, 18)
    static let sidebarRowSelected = PastelTextStyle(14, 18, weight: 500)
    static let sidebarCount = PastelTextStyle(13, 16, tabular: true)
    static let sidebarHeading = PastelTextStyle(13, 16, weight: 500)
    static let buttonSmall = PastelTextStyle(13, 16, weight: 500)
    static let button = PastelTextStyle(14, 18, weight: 500)
    static let buttonLarge = PastelTextStyle(15, 18, weight: 500)
    static let readingTitle = PastelTextStyle(38, 44, weight: 700, tracking: -0.01)
    static let readingMeta = PastelTextStyle(15, 20, tabular: true)
    static let sectionHeading = PastelTextStyle(17, 22, weight: 700)
    static let body = PastelTextStyle(17, 30)
    static let outlineTime = PastelTextStyle(14, 30, tabular: true)
    static let resultStatement = PastelTextStyle(26, 34)
    static let bannerTitle = PastelTextStyle(15, 20, weight: 700)
    static let bannerBody = PastelTextStyle(14, 21)
    static let popoverTitle = PastelTextStyle(22, 26)
    static let popoverTimer = PastelTextStyle(40, 42, weight: 500, tracking: -0.02, tabular: true)
    static let popoverBody = PastelTextStyle(13, 19)
    static let searchField = PastelTextStyle(22, 28)
    static let settingsGroup = PastelTextStyle(15, 18, weight: 500)
    static let settingsRowTitle = PastelTextStyle(13, 16, weight: 600)
    static let settingsRowDetail = PastelTextStyle(12, 17)
    static let settingsTab = PastelTextStyle(11, 14)
    static let settingsTabSelected = PastelTextStyle(11, 14, weight: 600)
}
```

If `kCTFontVariationAttribute` keyed by the integer tag is ignored on this macOS version, key the dictionary by `NSNumber(value: wghtAxis)`; `testBoldIsWiderThanRegular` is the arbiter. Update the `Scripts/bundle.sh` fonts comment to say it copies the Google Sans Flex variable face and its OFL licence.

- [ ] **Step 5: Run tests to verify they pass**

Run: `swift test --filter GoogleSansFlexTests && swift test`
Expected: PASS (the old `TabularFiguresTests` still passes; Figtree and Inter are removed in Task 21).

- [ ] **Step 6: Commit**

```bash
git add "Resources/Fonts/GoogleSansFlex[ROND,opsz,slnt,wdth,wght].ttf" Resources/Fonts/OFL-GoogleSansFlex.txt Sources/MurmurCore/UI/PastelType.swift Tests/MurmurTests/AppKit/GoogleSansFlexTests.swift Scripts/bundle.sh
git commit -m "feat(mac): bundle Google Sans Flex (OFL) and a Pastel Cards type ramp chosen by weight axis"
```

### Task 10: `PastelPalette` and the shared components

**Files:**
- Create: `Sources/MurmurCore/UI/PastelPalette.swift`
- Create: `Sources/MurmurCore/UI/Components/RoundedControl.swift`, `StateChip.swift`, `StageStripView.swift`, `LectureCardView.swift`, `Banner.swift`, `MasonryLayout.swift`, `SettingsRow.swift`
- Test: `Tests/MurmurTests/AppKit/PastelPaletteTests.swift`

**Interfaces:**
- Consumes: Tasks 1–5 tokens and logic; `PastelType` (Task 9).
- Produces:
  - `extension Color { init(_ token: HexColor) }` (sRGB, the only colour constructor in `UI/`)
  - `enum PastelPalette { static func fill(_ tint: FolderTint) -> Color; static func dateInk(_ tint: FolderTint) -> Color; static func stageCurrent(_ tint: FolderTint) -> Color; static let charcoal, sidebar, raised, control, hairline, stagePending, white: Color; static let textPrimary, textBody, textSecondary, textTertiary, textQuiet, textFaint, inkOnCard, inkOnCardSecondary: Color; static let recordingDot, recordingRing: Color }`
  - `struct RoundedControl<Label: View>: View` (40×40, r12, `#3B3B3B`, hover `#4A4A4A`, `.help(_:)` required), `struct StateChip: View { let text: String; let showsAlertGlyph: Bool }`, `struct RecordingChip: View`, `struct StageStripView: View { let strip: StageStrip; let tint: FolderTint; let showsLabels: Bool }`, `struct LectureCardView: View { let title: String; let meta: [String]; let summary: String?; let tint: FolderTint; let treatment: CardTreatment; let size: CardSize; let isSelected: Bool }` with `enum CardSize { case grid, wide, narrow, popover }`, `struct Banner<Actions: View>: View { let title: String; let message: String; let actions: Actions }`, `struct MasonryLayout: Layout { let columns: Int; let spacing: CGFloat; let featured: Set<Int> }`, `struct SettingsGroup<Content: View>`, `struct SettingsRow<Trailing: View>`.

- [ ] **Step 1: Write the failing test**

```swift
import SwiftUI
import XCTest
@testable import MurmurCore
import MurmurKit

/// The palette is a view over MurmurKit's tokens, so a token cannot reach a view by any other road.
final class PastelPaletteTests: XCTestCase {

    private func rgb(_ color: Color) -> UInt32 {
        let ns = NSColor(color).usingColorSpace(.sRGB)!
        func byte(_ v: CGFloat) -> UInt32 { UInt32((v * 255).rounded()) }
        return (byte(ns.redComponent) << 16) | (byte(ns.greenComponent) << 8) | byte(ns.blueComponent)
    }

    func testEveryFolderTintDrawsItsPastel() {
        for tint in FolderTint.allCases {
            XCTAssertEqual(rgb(PastelPalette.fill(tint)), tint.pastel.fill.rgb, "\(tint)")
            XCTAssertEqual(rgb(PastelPalette.dateInk(tint)), tint.pastel.dateInk.rgb, "\(tint)")
            XCTAssertEqual(rgb(PastelPalette.stageCurrent(tint)), tint.pastel.stageCurrent.rgb, "\(tint)")
        }
    }

    func testNeutralsAndRedComeFromTheTokens() {
        XCTAssertEqual(rgb(PastelPalette.charcoal), NeutralToken.charcoal.color.rgb)
        XCTAssertEqual(rgb(PastelPalette.control), NeutralToken.control.color.rgb)
        XCTAssertEqual(rgb(PastelPalette.textFaint), TextToken.faint.color.rgb)
        XCTAssertEqual(rgb(PastelPalette.recordingDot), RecordingToken.dot.rgb)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PastelPaletteTests`
Expected: FAIL to compile: "cannot find 'PastelPalette' in scope".

- [ ] **Step 3: Write the palette**

```swift
import MurmurKit
import SwiftUI

extension Color {
    /// The only way a colour enters `Sources/MurmurCore/UI`: from a MurmurKit token.
    init(_ token: HexColor) {
        self.init(.sRGB, red: token.red, green: token.green, blue: token.blue, opacity: 1)
    }
}

/// D · Pastel Cards, dark only. Every value is a MurmurKit token; DESIGN.md says where each goes.
enum PastelPalette {
    static func fill(_ tint: FolderTint) -> Color { Color(tint.pastel.fill) }
    static func dateInk(_ tint: FolderTint) -> Color { Color(tint.pastel.dateInk) }
    static func stageCurrent(_ tint: FolderTint) -> Color { Color(tint.pastel.stageCurrent) }

    static let charcoal = Color(NeutralToken.charcoal.color)
    static let sidebar = Color(NeutralToken.sidebar.color)
    static let raised = Color(NeutralToken.raised.color)
    static let control = Color(NeutralToken.control.color)
    static let hairline = Color(NeutralToken.hairline.color)
    static let stagePending = Color(NeutralToken.stagePending.color)
    static let white = Color(NeutralToken.white.color)

    static let textPrimary = Color(TextToken.primary.color)
    static let textBody = Color(TextToken.body.color)
    static let textSecondary = Color(TextToken.secondary.color)
    static let textTertiary = Color(TextToken.tertiary.color)
    static let textQuiet = Color(TextToken.quiet.color)
    /// Only on `charcoal` or `sidebar` (4.30:1 on raised fails).
    static let textFaint = Color(TextToken.faint.color)
    static let inkOnCard = Color(TextToken.onCard.color)
    static let inkOnCardSecondary = Color(TextToken.onCardSecondary.color)

    static let recordingDot = Color(RecordingToken.dot)
    static let recordingRing = Color(RecordingToken.ring)
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter PastelPaletteTests`
Expected: PASS.

- [ ] **Step 5: Write the components** to DESIGN.md › Components exactly, each with a `#Preview` that shows every state on `PastelPalette.charcoal`:
  - `LectureCardView`: switch on `treatment`. `.filled(chip)`: `fill(tint)` background, title in `inkOnCard`, meta lines in `dateInk(tint)`, optional `StateChip`. `.outline(strip)`: `charcoal` background, `RoundedRectangle(cornerRadius: 12).strokeBorder(fill(tint), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))`, title `textPrimary`, `StageStripView`, status words in `fill(tint)`. `.rimmed(chip, glyph)`: `raised` background, solid 2pt `fill(tint)` border, `StateChip`, meta in `textTertiary`. Padding by `size` from design-tokens.json › space.cardPadding*. Selected: `.overlay(RoundedRectangle(cornerRadius: 15).stroke(PastelPalette.white, lineWidth: 2).padding(-5))` over a 3pt charcoal gap. `.accessibilityElement(children: .combine)` with label "title, folder, date, duration, state words".
  - `StageStripView`: four `RoundedRectangle(cornerRadius: 3)` 5pt tall, 4pt gap, colours done = `fill`, current = `stageCurrent`, pending = `stagePending`, failed = `stagePending` with a 1pt `fill` border; optional labels row (`PastelType.stageLabel`, active white, others `textQuiet`); `.accessibilityElement()` + `.accessibilityLabel(strip.accessibilityLabel)`.
  - `StateChip`: `sidebar` fill, radius 8, 3×9 padding, `PastelType.chip`, white, alert-circle glyph when asked. `RecordingChip`: `sidebar` fill, 8pt `recordingDot` circle with `recordingRing` 1.5pt stroke only when placed on a pastel (parameter `onLight: Bool`), "Recording".
  - `RoundedControl`: `Button` with 40×40 frame, `control` fill, r12, white SF Symbol at 16pt, `.help(...)`, hover via `.onHover` to `stagePending`.
  - `Banner`: `control` fill, r12, 18×20 padding, `exclamationmark.triangle` 20pt white, `PastelType.bannerTitle`/`bannerBody` (`textSecondary`), actions row.
  - `MasonryLayout: Layout`: measure each subview at column width (`(width − (columns−1)·spacing)/columns`; featured indices measured at full width), call `MasonryPacking.place`, place subviews; `sizeThatFits` returns `MasonryPacking.totalHeight`.
  - `SettingsGroup` / `SettingsRow`: `raised` group r12, rows 12×16 padding, `#3A3A3A` divider is the `hairline` token, title `settingsRowTitle` white, detail `settingsRowDetail` `textTertiary`.

- [ ] **Step 6: Build and preview** [EYES-ON]

Run: `swift build`
Expected: builds. Open the previews in Xcode (`xed .`) and compare each against p-4-0 artboards "D · Pastel Cards — Library: home (dark)" and "… failed + writing up (dark)". Record mismatches in the task report.

- [ ] **Step 7: Commit**

```bash
git add Sources/MurmurCore/UI/PastelPalette.swift Sources/MurmurCore/UI/Components Tests/MurmurTests/AppKit/PastelPaletteTests.swift
git commit -m "feat(mac): the Pastel Cards palette and components, built only from MurmurKit tokens"
```

### Task 11: Pin every Murmur window to the dark appearance

**Files:**
- Modify: `Sources/MurmurCore/UI/WindowPresenter.swift:53,97,110,121,149`
- Modify: `Sources/MurmurCore/UI/Library/LectureList.swift:81`, `Sources/MurmurCore/UI/Library/LibraryWindow.swift:82` (comments that mention `pinsLightAppearance`)

**Interfaces:**
- Produces: `WindowPresenter` init parameter `pinnedAppearance: NSAppearance.Name = .darkAqua` replacing `pinsLightAppearance: Bool`; every presenter (Library, Settings, onboarding) passes nothing and gets `.darkAqua`; the window's `backgroundColor` is `NSColor(PastelPalette.charcoal)`.

- [ ] **Step 1:** Replace the `pinsLightAppearance` stored property and parameter with `pinnedAppearance: NSAppearance.Name`, default `.darkAqua`; at line 149 set `window.appearance = NSAppearance(named: pinnedAppearance)` and `window.backgroundColor = NSColor(PastelPalette.charcoal)`. Remove `pinsLightAppearance: true` at line 53. Update the two comments to say "pinned dark (D · Pastel Cards is dark-only)".
- [ ] **Step 2:** Run `swift build && swift test`. Expected: PASS.
- [ ] **Step 3:** [EYES-ON] `Scripts/bundle.sh debug && open build/Murmur.app`; with macOS in Light Mode, open Library, Settings and onboarding: all three draw dark chrome (titlebar, scrollers, focus rings).
- [ ] **Step 4: Commit**

```bash
git add Sources/MurmurCore/UI/WindowPresenter.swift Sources/MurmurCore/UI/Library/LectureList.swift Sources/MurmurCore/UI/Library/LibraryWindow.swift
git commit -m "feat(mac): pin Murmur's windows to the dark appearance"
```

### Task 12: Library window — sidebar and the two-layout shell [EYES-ON]

**Files:**
- Modify: `Sources/MurmurCore/UI/Library/LibraryWindow.swift`, `Sources/MurmurCore/UI/Library/FolderSidebar.swift`

**Interfaces:**
- Consumes: `LibraryModel` (`folders`, `captures`, `detail`, `selection`, `selectedCaptureId`, `select(captureId:)`), components (Task 10).
- Produces: `LibraryWindow` becomes a **two-column** `NavigationSplitView` (sidebar + detail). The detail is `HomeGrid` when `selectedCaptureId == nil`, else `HStack(spacing: 0) { CardColumn(width: 388); ReadingPane }`. `NavigationSplitView` keeps the native sidebar behaviour; the card column is not a split column.

- [ ] **Step 1:** Rebuild `FolderSidebar` to DESIGN.md › Layout › Mac: `sidebar` background, 232 ideal width (min 200, max 300), "Murmur" wordmark (`PastelType.wordmark`), rows 34pt tall with 18pt icon lane (All lectures glyph, 12pt r3 swatch `PastelPalette.fill(folder.displayTint)`, lilac for Unfiled), label `sidebarRow` in `textBody`, count `sidebarCount` in `textQuiet` right-aligned in a 36pt lane (fixes ledger row 26), selected row `control` r10 with `sidebarRowSelected` white; "Folders" heading `sidebarHeading` `textQuiet`; footer card (`raised`? no: `#2A2A2A` is not a token, use `raised`) with an 8pt swatch dot and "Ready" + `PrivacyCopy.statusLine(on: .mac)` in `textQuiet`. Error and empty states as in `docs/design/redesign-2026-11/desktop/states.md` › Library — sidebar.
- [ ] **Step 2:** Rebuild `LibraryWindow` as described in Interfaces; drop the third split column; the toolbar keeps Note | Transcript and Regenerate only when a lecture is open.
- [ ] **Step 3:** Run `swift build && swift test && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`. Expected: PASS (LibraryModel is untouched).
- [ ] **Step 4:** [EYES-ON] Bundle and open. Check against p-4-0 "D · Pastel Cards — Library: home (dark)": sidebar width, row height 34, swatch 12 r3, 4-digit count fits, selected row fill, footer text; Cmd-Tab and ⌘L still reach the window; VoiceOver reads each row with its count.
- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurCore/UI/Library/LibraryWindow.swift Sources/MurmurCore/UI/Library/FolderSidebar.swift
git commit -m "feat(mac): the Pastel Cards sidebar and a library that is a grid until a lecture opens"
```

### Task 13: Home grid, in-progress strip and narrow card column [EYES-ON]

**Files:**
- Modify: `Sources/MurmurCore/UI/Library/HomePane.swift` (becomes `HomeGrid`), `Sources/MurmurCore/UI/Library/LectureList.swift` (becomes `CardColumn`)

**Interfaces:**
- Consumes: `CardTreatment.of(_:)`, `CardTreatment.of(_:on:)`, `CardTreatment.featuredIndex(in:)`, `MasonryLayout`, `LectureCardView`, `HomePaneText` (headline, subhead), `AppState.waitingMeetings` (the Mac outbox items) for still-on-this-Mac cards.
- Produces: `struct HomeGrid: View { captures: [CaptureSummary]?; waiting: [QueuedCapture]; folderName: (String?) -> String?; onSelect: (String) -> Void; onSearch: () -> Void }`; `struct CardColumn: View { heading: ListHeading; captures: Load<[CaptureSummary]>; selectedCaptureId: Binding<String?>; onRetry: () -> Void }`.

- [ ] **Step 1:** `HomeGrid`: title "Lectures" (`libraryTitle`), the `HomePaneText` headline as the subtitle (`librarySubtitle`, `textTertiary`), a 40pt search `RoundedControl` top-right (`magnifyingglass`, help "Search ⌘F"), the in-progress strip (one `LectureCardView(size: .grid)` per outline treatment from both the outbox and the server list, side by side up to 3, each with "Read transcript" small button when a transcript exists), then `MasonryLayout(columns: 3, spacing: 12, featured: [featuredIndex])` of the remaining cards. Empty, loading and offline states per DESIGN.md › States (never "No lectures yet." unless the list loaded empty; keep the I2 rule from the WORKLOG).
- [ ] **Step 2:** `CardColumn`: 388 wide, folder title (`columnTitle`) + "14 lectures · notes shaped for maths" (`cardMeta`, `textTertiary`), `MasonryLayout(columns: 2, spacing: 10, featured: [])` of `LectureCardView(size: .narrow)`, selection ring on the selected card, 1pt `hairline` divider on its trailing edge. Keyboard: arrow keys move selection in DOM order, Return opens.
- [ ] **Step 3:** Run `swift build && swift test && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`. Expected: PASS.
- [ ] **Step 4:** [EYES-ON] Against p-4-0 "home (dark)" and "failed + writing up (dark)": card paddings 20/20/18 and 16/16/14, title sizes 21 and 17, date inks per pastel, dashed outline 2pt with four segments, transcript-only rim card, wide card with summary, selection ring; offline home shows no "No lectures yet."; long unbroken title wraps; VoiceOver reads one sentence per card.
- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurCore/UI/Library/HomePane.swift Sources/MurmurCore/UI/Library/LectureList.swift
git commit -m "feat(mac): lectures as pastel cards in a masonry grid, with an in-progress strip"
```

### Task 14: Reading pane, failure banner and toolbar [EYES-ON]

**Files:**
- Modify: `Sources/MurmurCore/UI/Library/NoteDetailPane.swift`, `Sources/MurmurCore/UI/Library/NoteSectionViews.swift`

**Interfaces:**
- Consumes: `LibraryModel.detail`, `regeneration`, `isShowingTranscript`; `Banner`; `PastelType`.
- Produces: unchanged public surface; visuals per DESIGN.md › Layout (reading pane) and Components (Banner).

- [ ] **Step 1:** Note header: title `readingTitle` white (wraps, max 3 lines before the 560pt rule), folder tag (pastel fill, ink 13pt, r8) + meta (`readingMeta`, `textFaint`) on one line. Body at 56pt side padding, max width 680, `sectionHeading` white, `body` in `textBody`, outline timestamps `outlineTime` `textFaint` in a 48pt lane, 16pt gap; key result callout = pastel panel r12, 20×22 padding, label in `dateInk`, statement `resultStatement` ink, conditions `cardSummary` `inkOnCardSecondary`.
- [ ] **Step 2:** Failure banner (new version failed) above the kept note, copy from the existing failure text: title "The new version of these notes didn't generate.", body = server reason + "These are the notes from {date}, and the transcript is safe.", actions Try again (primary) and Read the transcript (secondary on `charcoal`).
- [ ] **Step 3:** Toolbar: segmented Note | Transcript (`control` outer r12, white thumb r9, `buttonSmall`), Regenerate 40pt `control` button ("Already regenerating" disabled state keeps its help text).
- [ ] **Step 4:** Run `swift build && swift test`. Expected: PASS.
- [ ] **Step 5:** [EYES-ON] Against p-4-0 "failed + writing up (dark)" and "lecture note (dark)": 20-minute read comfortable at 17/30, section order unchanged, toolbar sits in the titlebar, transcript toggle keeps header in place, unknown section keys still render.
- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurCore/UI/Library/NoteDetailPane.swift Sources/MurmurCore/UI/Library/NoteSectionViews.swift
git commit -m "feat(mac): a dark reading pane with the failure banner above the kept note"
```

### Task 15: Popover content model, with manual Start recording

**Files:**
- Create: `Sources/MurmurCore/UI/PopoverContent.swift`
- Modify: `Scripts/run-tests.sh` (add the file to `SOURCES`)
- Test: `Tests/MurmurTests/PopoverContentTests.swift`

**Interfaces:**
- Consumes: `StageStrip`, `QueuedCapture`, `WaitingSectionText.Device`.
- Produces:

```swift
struct PopoverInputs: Equatable {
    var isRecordingMeeting: Bool
    var isDictating: Bool
    var isConnected: Bool
    var speechModelReady: Bool
    var waiting: [QueuedCapture]
    var serverWorking: [CaptureSummary]   // captures with an outline treatment
}

enum PopoverContent: Equatable {
    case recording
    case notConnected
    case speechModelMissing
    case writingUp([StageStrip])
    case idle

    static func of(_ inputs: PopoverInputs) -> PopoverContent
    /// "Ready", "Recording", "Writing up 3", "Not connected", "Speech model missing"
    var badge: String { get }
    /// Manual start (user decision). False while recording or dictating; true otherwise,
    /// including when not connected (recordings wait on this Mac).
    static func canStartRecording(_ inputs: PopoverInputs) -> Bool
}
```

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurCore
@testable import MurmurKit

final class PopoverContentTests: XCTestCase {

    private func inputs(
        recording: Bool = false, dictating: Bool = false, connected: Bool = true,
        modelReady: Bool = true, waiting: [QueuedCapture] = [], working: [CaptureSummary] = []
    ) -> PopoverInputs {
        PopoverInputs(isRecordingMeeting: recording, isDictating: dictating, isConnected: connected,
                      speechModelReady: modelReady, waiting: waiting, serverWorking: working)
    }

    private func queued() -> QueuedCapture {
        QueuedCapture(payload: CapturePayload(
            clientId: UUID(), type: .meeting, title: "Zoom call",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 2820, transcript: .notYetTranscribed
        ), needsTranscription: true)
    }

    func testRecordingWinsOverEverything() {
        XCTAssertEqual(PopoverContent.of(inputs(recording: true, connected: false, waiting: [queued()])), .recording)
        XCTAssertEqual(PopoverContent.recording.badge, "Recording")
    }

    func testIdleSaysReady() {
        XCTAssertEqual(PopoverContent.of(inputs()), .idle)
        XCTAssertEqual(PopoverContent.idle.badge, "Ready")
    }

    func testWorkInFlightCountsEveryClass() {
        let content = PopoverContent.of(inputs(waiting: [queued(), queued()]))
        guard case .writingUp(let strips) = content else { return XCTFail("\(content)") }
        XCTAssertEqual(strips.count, 2)
        XCTAssertEqual(content.badge, "Writing up 2")
    }

    func testNotConnectedAndMissingModelAreSaid() {
        XCTAssertEqual(PopoverContent.of(inputs(connected: false)), .notConnected)
        XCTAssertEqual(PopoverContent.of(inputs(modelReady: false)), .speechModelMissing)
    }

    func testManualStartIsOfferedWhenIdleAndNotWhileBusy() {
        XCTAssertTrue(PopoverContent.canStartRecording(inputs()))
        XCTAssertTrue(PopoverContent.canStartRecording(inputs(connected: false)))
        XCTAssertFalse(PopoverContent.canStartRecording(inputs(recording: true)))
        XCTAssertFalse(PopoverContent.canStartRecording(inputs(dictating: true)))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PopoverContentTests`
Expected: FAIL to compile: "cannot find 'PopoverInputs' in scope".

- [ ] **Step 3: Write minimal implementation**

```swift
import Foundation
import MurmurKit

/// What the menu-bar popover shows, decided without AppKit so both runners test it.
struct PopoverInputs: Equatable {
    var isRecordingMeeting: Bool
    var isDictating: Bool
    var isConnected: Bool
    var speechModelReady: Bool
    var waiting: [QueuedCapture]
    var serverWorking: [CaptureSummary]
}

enum PopoverContent: Equatable {
    case recording
    case notConnected
    case speechModelMissing
    case writingUp([StageStrip])
    case idle

    static func of(_ inputs: PopoverInputs) -> PopoverContent {
        if inputs.isRecordingMeeting { return .recording }
        let strips = inputs.waiting.map { StageStrip.of($0, on: .mac) }
            + inputs.serverWorking.compactMap(StageStrip.of)
        if !strips.isEmpty { return .writingUp(strips) }
        if !inputs.isConnected { return .notConnected }
        if !inputs.speechModelReady { return .speechModelMissing }
        return .idle
    }

    var badge: String {
        switch self {
        case .recording: return "Recording"
        case .notConnected: return "Not connected"
        case .speechModelMissing: return "Speech model missing"
        case .writingUp(let strips): return "Writing up \(strips.count)"
        case .idle: return "Ready"
        }
    }

    /// The manual start (user decision): so a call or lecture the detector misses is never lost.
    /// Still a click by the user; nothing here starts a recording.
    static func canStartRecording(_ inputs: PopoverInputs) -> Bool {
        !inputs.isRecordingMeeting && !inputs.isDictating
    }
}
```

Add `Sources/MurmurCore/UI/PopoverContent.swift` to the `SOURCES` array in `Scripts/run-tests.sh` (after `LibraryActivation.swift`).

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter PopoverContentTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurCore/UI/PopoverContent.swift Scripts/run-tests.sh Tests/MurmurTests/PopoverContentTests.swift
git commit -m "feat(mac): decide the popover's state, including when a manual Start is offered"
```

### Task 16: The popover window and manual Start recording [EYES-ON]

**Files:**
- Create: `Sources/MurmurCore/UI/PopoverView.swift`
- Delete: `Sources/MurmurCore/UI/MenuBarView.swift`
- Modify: `Sources/MurmurCore/MurmurApp.swift:17-22`, `Sources/MurmurCore/Core/AppState.swift:201` (and add the public entry point)
- Test: `Tests/MurmurTests/MeetingPromptTests.swift` (append, if `MeetingPromptController` paths change)

**Interfaces:**
- Consumes: `PopoverContent` (Task 15), components (Task 10), `AppState` (`isRecordingMeeting`, `meetingStartedAt`, `stopMeetingRecording()`, `waitingMeetings`, `engine.models.state`), `LibraryModel.captures` for recent and working cards.
- Produces: `public func startManualRecording()` on `AppState`, which calls the same path as the offer (`startMeetingRecording(bundleID: nil)`): Screen Recording permission request at the click, the disk check, then `meetingRecorder.start(captureMicrophone:)` honouring the "Include my microphone" setting. `MenuBarExtra { PopoverView(state:) } label: {…}.menuBarExtraStyle(.window)`.

- [ ] **Step 1:** Add `public func startManualRecording() { startMeetingRecording(bundleID: nil) }` to `AppState` beside `stopMeetingRecording()`, with a doc comment: "The popover's Start recording (user decision). A click, like the offer; never called by anything automatic." Update the comment in the deleted `MenuBarView` rationale ("Only a Stop…") into the new view: both entry points are clicks.
- [ ] **Step 2:** Build `PopoverView` to DESIGN.md › Menu-bar popover: 340 wide, `charcoal`, r16 (the `.window` style panel), header + badge; idle: dictation panel (`raised`) with the hotkey key-cap, offer sentence, **Start recording** primary button (disabled with help text when `canStartRecording` is false), two most recent cards (`LectureCardView(size: .popover)`), bottom row Open library ⌘L (`button`, hint in `textTertiary`), Settings and Quit `RoundedControl`s; recording: `RecordingChip`, pastel panel (lilac for unfiled; manual recordings are unfiled) with source, start time, inputs, `popoverTimer` via `TimelineView(.periodic(from:by: 1))`, ink level bars from the existing level meter (static under Reduce Motion), durability sentence, Stop and save; writing up: "Safe on this Mac from the moment you press Stop." + one dashed card per strip with labels and the one `WaitingSectionText.Action` button when `needsAttention`; not connected / model missing: `Banner` with "Connect this Mac…" / "Get the speech model". Keep the existing extra items (Open Log, Save Last Recording, Permissions & Setup) under a "More" `RoundedControl` menu so no capability is lost.
- [ ] **Step 3:** Run `swift build && swift test && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`. Expected: PASS.
- [ ] **Step 4:** [EYES-ON] Against p-4-0 "D · Pastel Cards — Menu bar popover": idle, recording, processing; press Start recording with no call running → system Screen Recording prompt on first use, then recording; Stop saves and the class appears as "Saved on this Mac · transcribing here…"; Start is disabled while dictating; the offer still appears for a Zoom call; nothing starts without a click.
- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurCore/UI/PopoverView.swift Sources/MurmurCore/MurmurApp.swift Sources/MurmurCore/Core/AppState.swift
git rm Sources/MurmurCore/UI/MenuBarView.swift
git commit -m "feat(mac): a Pastel Cards popover with a manual Start recording beside the call offer"
```

### Task 17: Meeting offer and recording HUD [EYES-ON]

**Files:**
- Modify: `Sources/MurmurCore/UI/MeetingPromptView.swift`, `Sources/MurmurCore/UI/HUDContentView.swift`, `Sources/MurmurCore/UI/RecordingHUD.swift`

- [ ] **Step 1:** Offer panel per DESIGN.md › Meeting offer: 320 wide, `charcoal`, r16, floating-panel shadow, title 17/22 white, body 14/19 `textSecondary`, Record (primary), Not now (secondary), Never for {App} (tertiary `textSecondary`), 3pt timeout rule `control` track with `#8A8A8A`… use `textQuiet` for the fill (non-text, 4.44:1 on control), shrinking over 30s; Reduce Motion: "Closes in 30 s" text. Problem states (no Screen Recording, not enough room, start failed, writes failing) use the same panel with a `Banner`-style body. Keep `MeetingPromptText` copy.
- [ ] **Step 2:** Recording HUD (dictation): `charcoal` capsule, `RecordingChip`-style red dot with ink ring only on light, level bars white; remove the terracotta.
- [ ] **Step 3:** Run `swift build && swift test`. Expected: PASS.
- [ ] **Step 4:** [EYES-ON] Offer never takes focus over a full-screen Zoom; timeout fades; dictation HUD appears where Settings puts it.
- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurCore/UI/MeetingPromptView.swift Sources/MurmurCore/UI/HUDContentView.swift Sources/MurmurCore/UI/RecordingHUD.swift
git commit -m "feat(mac): restyle the meeting offer and the dictation HUD in Pastel Cards"
```

### Task 18: Settings [EYES-ON] (blocked on Q9 for the approach; default (a) if unanswered)

**Files:**
- Modify: `Sources/MurmurCore/UI/SettingsView.swift`

- [ ] **Step 1:** Six tabs in this order with these names: General, Dictation, Recording (new), Speech model (renamed from Model), This Mac (renamed from Account), Advanced. Tab bar on `sidebar` with 76pt tabs, selected tab `control` r12 with `settingsTabSelected`.
- [ ] **Step 2:** Move "Meetings" and "Recording indicator" out of General into Recording: groups "When a call starts" (Offer to record toggle with "Murmur notices a call in Zoom, Teams or Meet and asks. It never starts recording on its own."; Never offered for list + Offer again), "What gets recorded" (Include my microphone; Recording indicator popup), "Where it goes" (lock glyph + `PrivacyCopy.whereItGoes(on: .mac)`). Use `SettingsGroup`/`SettingsRow` (option a) or a dark `Form` with `PastelType` fonts (option b) per Q9.
- [ ] **Step 3:** Run `swift build && swift test`. Expected: PASS.
- [ ] **Step 4:** [EYES-ON] Against p-4-0 "D · Pastel Cards — Settings: Recording (dark)"; every existing setting still reachable; toggles keyboard-operable; VoiceOver names each toggle.
- [ ] **Step 5: Commit**

```bash
git add Sources/MurmurCore/UI/SettingsView.swift
git commit -m "feat(mac): Pastel Cards settings with a Recording pane and plain words about where audio goes"
```

### Task 19: Onboarding [EYES-ON]

**Files:**
- Modify: `Sources/MurmurCore/UI/OnboardingView.swift`

- [ ] **Step 1:** Restyle every step on `charcoal` with `PastelType` (titles 28/32, body 15/22 `textSecondary`), primary white buttons r10, permission rows as `SettingsGroup`. Copy unchanged except any line containing a banned privacy phrase, which takes `PrivacyCopy`. Keep `SelfTest.clickOnboardingButtons()` working (button titles unchanged).
- [ ] **Step 2:** Run `swift build && swift test && MURMUR_SELFTEST_CLICK=1 open build/Murmur.app` after bundling. Expected: tests PASS; self-test clicks through.
- [ ] **Step 3:** [EYES-ON] `make reset-permissions`, relaunch, walk onboarding.
- [ ] **Step 4: Commit**

```bash
git add Sources/MurmurCore/UI/OnboardingView.swift
git commit -m "feat(mac): onboarding in Pastel Cards"
```

### Task 20: Library search on the Mac [EYES-ON] (server part needs Phase S deployed, Q10)

**Files:**
- Create: `Sources/MurmurCore/UI/Library/SearchPane.swift`, `Sources/MurmurCore/UI/Library/FindBar.swift`
- Modify: `Sources/MurmurCore/UI/Library/LibraryModel.swift` (search state), `Sources/MurmurCore/UI/Library/LibraryWindow.swift` (⌘F, Esc), `Sources/MurmurCore/UI/Library/NoteDetailPane.swift` (find bar, scroll to match)
- Test: `Tests/MurmurTests/LibraryModelTests.swift` (append)

**Interfaces:**
- Consumes: `LibrarySearch.local`, `LibrarySearch.merge`, `MurmurAPIClient.search` (S4) through the model's existing `LibraryReading` seam (add `search(_:in:)` to that protocol and its test double).
- Produces on `LibraryModel`: `public private(set) var search: SearchState` where `enum SearchState: Equatable { case inactive; case typing(query: String, local: [SearchHit]); case results(query: String, hits: [SearchHit], serverReached: Bool, truncated: Bool) }`; `public func updateSearch(_ query: String) async` (debounced 150ms by the view, not the model), `public func endSearch()`, `public func open(_ hit: SearchHit) async`, `public private(set) var findMatches: [Range<Int>]`, `public var findIndex: Int`.

- [ ] **Step 1: Write the failing tests** (append to `LibraryModelTests`; reuse the file's existing fake `LibraryReading` and fixtures, adding a `searchResult` property to the fake):

```swift
    func testSearchMergesLocalAndServerHits() async {
        reader.searchResult = .success(([SearchHit(group: .inTranscripts, captureId: "c2", folderId: nil, title: "Price elasticity", context: "34:12", snippet: "the history of petrol", matchRanges: [4..<11], timestampMs: 2_052_000, note: nil)], false))
        await model.load()
        await model.updateSearch("history")
        guard case .results(_, let hits, let reached, _) = model.search else { return XCTFail("\(model.search)") }
        XCTAssertTrue(reached)
        XCTAssertEqual(hits.last?.group, .inTranscripts)
    }

    func testSearchOfflineKeepsLocalHitsAndSaysSo() async {
        reader.searchResult = .failure(URLError(.notConnectedToInternet))
        await model.load()
        await model.updateSearch("history")
        guard case .results(_, _, let reached, _) = model.search else { return XCTFail("\(model.search)") }
        XCTAssertFalse(reached)
    }

    func testOneCharacterDoesNotCallTheServer() async {
        await model.load()
        await model.updateSearch("h")
        XCTAssertEqual(reader.searchCalls, 0)
    }
```

- [ ] **Step 2:** Run `swift test --filter LibraryModelTests`. Expected: FAIL to compile (`updateSearch` missing).
- [ ] **Step 3:** Implement the model API above: `updateSearch` computes `LibrarySearch.local` from `folders.value`, `captures.value` and the Mac outbox, sets `.typing`, then for ≥ 2 characters calls the reader's `search` and sets `.results` with `merge`; on error, `.results(…, serverReached: false, …)` with local hits. Drop a reply whose query no longer matches (same stale-write rule as I1). `endSearch()` → `.inactive`.
- [ ] **Step 4:** Run `swift test --filter LibraryModelTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`. Expected: PASS.
- [ ] **Step 5:** Views: ⌘F (also Edit › Find) focuses `SearchPane`'s 52pt field; results as `LectureCardView`s with a header line ("Lecture title", "In notes · Summary", "In transcript · 34:12") in date ink and the match semibold + 1pt underline; count line "N results across titles, folders, notes and transcripts"; offline `Banner` "Can't reach Murmur" with Try again; no results card "Nothing matches “…”." + Clear search. Opening a hit selects the lecture, switches to Transcript for transcript hits, scrolls to the match inside a pastel panel, and shows `FindBar` ("“history” · 1 of 2 in this note", up, down, Done). Esc clears.
- [ ] **Step 6:** [EYES-ON] Against p-4-0 D search boards (typing, result opened, entry/no results/offline).
- [ ] **Step 7: Commit**

```bash
git add Sources/MurmurCore/UI/Library/SearchPane.swift Sources/MurmurCore/UI/Library/FindBar.swift Sources/MurmurCore/UI/Library/LibraryModel.swift Sources/MurmurCore/UI/Library/LibraryWindow.swift Sources/MurmurCore/UI/Library/NoteDetailPane.swift Sources/MurmurKit/Sync/LibraryReading.swift Tests/MurmurTests/LibraryModelTests.swift
git commit -m "feat(mac): search titles, folders, notes and transcripts from the library"
```

(Adjust the `LibraryReading` path to wherever that protocol lives; `rg "protocol LibraryReading" Sources` finds it.)

### Task 21: Retire the warm palette, Figtree and Inter

**Files:**
- Delete: `Sources/MurmurCore/UI/MurmurPalette.swift`, `Sources/MurmurCore/UI/MurmurType.swift`, `Tests/MurmurTests/AppKit/TabularFiguresTests.swift`, `Resources/Fonts/Figtree-*.ttf`, `Resources/Fonts/Inter-*.ttf`, `Resources/Fonts/OFL-Figtree.txt`, `Resources/Fonts/OFL-Inter.txt`
- Test: `Tests/MurmurTests/AppKit/GoogleSansFlexTests.swift` (append the literal guard)

- [ ] **Step 1: Write the failing test**

```swift
    /// No view may write a colour literal; tokens arrive only through PastelPalette.
    func testNoColourLiteralInTheMacUI() throws {
        let ui = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MurmurCore/UI")
        let files = FileManager.default.enumerator(at: ui, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let pattern = try NSRegularExpression(pattern: "#[0-9A-Fa-f]{6}\\b|0x[0-9A-Fa-f]{6}\\b|Color\\.(red|blue|green|orange|yellow|purple|pink|gray)")
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let hits = pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
            XCTAssertEqual(hits, 0, file.lastPathComponent)
        }
    }
```

- [ ] **Step 2:** Run `swift test --filter GoogleSansFlexTests/testNoColourLiteralInTheMacUI`. Expected: FAIL naming `MurmurPalette.swift` (and any view still holding a literal).
- [ ] **Step 3:** Delete the files listed; fix every remaining reference (`rg "MurmurPalette|MurmurType|MurmurFontFace|murmurText" Sources Tests` must print nothing). Remove `auditOnce` callers of the old type and call `PastelFont.auditOnce()` from the Library's `onShow`.
- [ ] **Step 4:** Run `swift test && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh && Scripts/bundle.sh debug`. Expected: PASS; bundle prints one font face.
- [ ] **Step 5: Commit**

```bash
git rm Sources/MurmurCore/UI/MurmurPalette.swift Sources/MurmurCore/UI/MurmurType.swift Tests/MurmurTests/AppKit/TabularFiguresTests.swift Resources/Fonts/Figtree-ExtraBold.ttf Resources/Fonts/Figtree-Black.ttf Resources/Fonts/Inter-Regular.ttf Resources/Fonts/Inter-Medium.ttf Resources/Fonts/Inter-SemiBold.ttf Resources/Fonts/OFL-Figtree.txt Resources/Fonts/OFL-Inter.txt
git add Tests/MurmurTests/AppKit/GoogleSansFlexTests.swift Sources/MurmurCore/UI
git commit -m "chore(mac): retire the warm palette, Figtree and Inter; no colour literal left in the UI"
```

### Task 22: Developer ID signing, notarisation and the download artefact (needs Q1, Q3)

Today: `Scripts/bundle.sh` signs ad-hoc or with the self-made "Murmur Local Signing" identity, with `--timestamp=none`; its header calls ad-hoc signing "a locked decision", which the user's distribution decision reverses. `make zip` builds `build/Murmur.zip`. There is **no** Developer ID certificate on this machine, **no** notarisation, **no** DMG and **no** update mechanism.

**Files:**
- Modify: `Scripts/bundle.sh` (identity from `MURMUR_SIGN_IDENTITY`, secure timestamp when it is a Developer ID; header comment)
- Create: `Scripts/notarize.sh`, `Scripts/make-dmg.sh`
- Modify: `Makefile` (targets `release`, `notarize`, `dmg`)
- Modify: `README.md` (release section)

- [ ] **Step 1:** In `bundle.sh`, choose the identity in this order: `$MURMUR_SIGN_IDENTITY` if set, else "Murmur Local Signing" if present, else ad-hoc. When the identity begins with "Developer ID Application", sign nested code and the app with `--timestamp` (not `--timestamp=none`) and `--options runtime`. Rewrite the header's "locked decision" paragraph to: "Release builds are signed with a Developer ID and notarised (user decision 2026-11-14); development builds may stay ad-hoc or locally signed."
- [ ] **Step 2:** `Scripts/notarize.sh`: `ditto -c -k --keepParent build/Murmur.app build/Murmur-notarize.zip`; `xcrun notarytool submit build/Murmur-notarize.zip --keychain-profile "${MURMUR_NOTARY_PROFILE:-murmur-notary}" --wait`; `xcrun stapler staple build/Murmur.app`; `spctl --assess --type execute -vv build/Murmur.app`. Fail loudly on any non-zero exit.
- [ ] **Step 3:** `Scripts/make-dmg.sh` (if Q3 is a or c): `hdiutil create -volname Murmur -srcfolder build/Murmur.app -ov -format UDZO build/Murmur.dmg`, sign it with the same identity, notarise and staple it.
- [ ] **Step 4:** `Makefile`: `release: ## Developer ID bundle, notarised, plus the download artefact` running `MURMUR_SIGN_IDENTITY=... Scripts/bundle.sh release && Scripts/notarize.sh && Scripts/make-dmg.sh`.
- [ ] **Step 5:** Verify (needs the certificate and a notarytool keychain profile created once with `xcrun notarytool store-credentials murmur-notary`): `make release` ends with `spctl` printing "accepted · source=Notarized Developer ID". [EYES-ON] Download the DMG on a second Mac (or a fresh user), open it, first launch shows no "unidentified developer" block, and TCC permissions persist across a reinstall of the same signed build.
- [ ] **Step 6: Commit**

```bash
git add Scripts/bundle.sh Scripts/notarize.sh Scripts/make-dmg.sh Makefile README.md
git commit -m "build(mac): Developer ID signing, notarisation and a downloadable disk image"
```

### Task 23: Updates (needs Q2)

> **Status 2026-11-28:** built on `feature/mac-sparkle-updater` as Q2 (c). The notes below are the original plan. What shipped differs: Sparkle 2.10.1; XPC services left out; `Scripts/make-appcast.sh` with `sign_update` instead of `generate_appcast`; Check for Updates in the app menu and the menu-bar menu. See WORKLOG "Sparkle updater".

If Q2 is (a) or (c): add Sparkle 2 as a SwiftPM dependency of `MurmurCore` (`https://github.com/sparkle-project/Sparkle`, `.upToNextMajor(from: "2.6.0")`), copy `Sparkle.framework` into `Contents/Frameworks` in `bundle.sh` (the existing frameworks loop already does this for SwiftPM dynamic products; confirm), add `SUFeedURL` and `SUPublicEDKey` to `Resources/Info.plist`, add "Check for Updates…" to the popover's More menu and Settings › General, generate the EdDSA key once with Sparkle's `generate_keys` (private key stays in the keychain, never in the repo), and publish `appcast.xml` from `make release` with `generate_appcast build/`. Test: a pure `UpdateChannel` value is not worth a unit test; acceptance is [EYES-ON] — install version N, publish N+1 to the appcast, "Check for Updates…" offers and installs it, and the app relaunches signed and notarised. If Q2 is (b), skip this task and add the version and download link to the website download panel only.

```bash
git add Package.swift Package.resolved Scripts/bundle.sh Resources/Info.plist Sources/MurmurCore/UI/PopoverView.swift Sources/MurmurCore/UI/SettingsView.swift
git commit -m "feat(mac): check for updates with Sparkle against the website's appcast"
```

### Task 24: Manual verification of Phase 1 [EYES-ON]

Run against `build/Murmur.app` (release config, signed as Task 22 allows), not `swift run`. Record pass or fail per line in the task report and file follow-ups for failures.

1. Log says "Google Sans Flex registered"; titles render in Google Sans Flex at 400 and 700, not SF.
2. Every window is dark with macOS set to Light Mode.
3. Home grid matches p-4-0 "home (dark)": paddings, gaps, date inks, featured wide card.
4. Selecting a lecture narrows to the 388pt column; the reading pane reads for 20 minutes comfortably.
5. Writing-up card shows the right stage for: a recording owing a transcript, one waiting to upload, one making notes.
6. Notes-failed lecture: filled card + "New version failed" chip, banner above the kept note, Try again fires once.
7. Transcript-only and did-not-generate cards are rimmed with the right chip glyph.
8. Popover idle, recording, writing up, not connected, model missing all match p-4-0.
9. Start recording from the popover records a class with no call running; the offer still appears for a real call.
10. Search: typing, opened result with find bar, no results, offline banner, still-on-this-Mac title-only row.
11. Settings › Recording › Where it goes shows the new privacy sentence; no screen says "never leaves".
12. VoiceOver: a card is one sentence; a stage strip says "Step n of 4"; the recording chip says "Recording".
13. Keyboard: ⌘F, Esc, arrows through cards, Return, ⌘L, Tab reaches every control with a visible ring.
14. Reduce Motion: level bars static, offer shows "Closes in 30 s", no fades.
15. Carried from the WORKLOG manual list: Cmd-Tab, Dock passes, minimise + Dock click, unregistered Mac says not connected.

---

## Phase 2 — iPhone app (needs decision)

**What exists:** `ios/MurmurNotes.xcodeproj` with one app target `MurmurNotes` (iPhone, portrait, iOS 17.0, Swift 6, team `8G3H3PA9XJ`, bundle id `com.aariznanji.murmurnotes`), consuming MurmurKit as a local package. Its look lives in `ios/MurmurNotes/Design/` (`MurmurPalette.swift` with `warmDark`/`coldSlate`, `MurmurTheme.swift`, `MurmurTypography.swift` with Figtree/Inter via `UIAppFonts`) and `ios/MurmurNotes/Views/` (Library, Recording, Capture detail, Settings, Folders, sheets). There is **no** iOS test target, **no** widget or Live Activity extension, **no** App Intents beyond `Shortcuts/QuickActions.swift`, and `CFBundleDisplayName` is unset (the home-screen label derives from "MurmurNotes"). The privacy plist string is fixed in Task 8.

**Decide first:** Q4 (billing: App Store subscription needs StoreKit 2 and App Store Connect products), Q7 (App Group for the extension), Q8 (iOS 26 continued processing). Also confirm App Store distribution prerequisites: set `CFBundleDisplayName` to "Murmur", an App Store Connect record, privacy nutrition label answers consistent with `PrivacyCopy`, and export compliance (already declared exempt, commit `ee98533`).

**Feature sets, in order, once decided** (logic already in MurmurKit from Phase 0; views follow DESIGN.md › iPhone):

1. **Theme swap.** Replace `MurmurPalette.warmDark` with a D palette built from MurmurKit tokens (same `Color(HexColor)` constructor as the Mac), swap Figtree/Inter for Google Sans Flex in `UIAppFonts` with `OFL-GoogleSansFlex.txt` in the bundle, keep `MurmurTypography`'s Dynamic Type caps and remap every style to `design-tokens.json › type.ios`. Force dark (`.preferredColorScheme(.dark)` at the root). Add an iOS unit-test target first so view-model logic can be tested.
2. **Library.** Title row with Search and Settings 52pt controls, filter chips, in-progress card(s), two-column `MasonryPacking` grid of `CardTreatment` cards, changed-since-seen ink dot, Record FAB. Offline and server-unreachable bars.
3. **Processing and detail.** The four stage squares + step panel from `StageStrip` (A/C clarity, user ruling), Notes | Transcript | Marks segmented control, failure block with Try again and Read the transcript.
4. **Recording.** Pastel recording card, 92pt timer, Mark 88pt, Pause and Stop, marks as pastel tags; when `MurmurPreferences.asksForMarkWord` is on, an optional one-word field after the tap (mark saved first).
5. **Onboarding and Settings** (p-3-0 "D · Onboarding & Settings", 15 boards): Welcome → Microphone → Lock Screen & widgets (Private default) → Marks ("Just a tap" default) → Speech model; Connect this iPhone unchanged. Settings S1, S2 Privacy › Lock Screen & widgets (`showsLectureNameWhenLocked`), S3 Recording › Marks (`asksForMarkWord`), both with the live preview; "How Murmur handles your recordings" page using `PrivacyCopy.whereItGoes(on: .phone)` and the website's privacy page text.
6. **Search** (needs Phase S deployed): magnifier control, Recent, live results from two characters via `LibrarySearch.local` + `MurmurAPIClient.search`, opened lecture on the matching tab with "1 of 3 matches for “eigen”".
7. **Lock Screen recording and the Action Button** (p-3-0 "D · Lock Screen recording", 9 boards). Platform constraints:
   - Needs a Widget Extension target with ActivityKit (Live Activities are available from iOS 16.1, so iOS 17 is fine) and the App Group from Q7 for shared state.
   - **Start:** an `AudioRecordingIntent` on iOS 18+ starts recording from the Action Button without unlocking; on iOS 17 the Action Button shortcut opens Murmur already recording (Face ID).
   - **Live Activity:** red dot, elapsed time (system timer text), mark count, Mark button (App Intent appending to the running `RecordingSession`), no Stop. Private by default: neutral card, "Recording", folder as a colour swatch + "Folder"; named mode shows the lecture name and fills the card with the folder pastel. Text from `LockScreenText`.
   - **Folder choice:** a Live Activity button that cycles recent folders (`MurmurPreferences.recentFolderIds`) without unlocking; "Other folder…" opens the app; a start-of-recording notification with actions is only the fallback when Live Activities are turned off.
   - **Marks from the Action Button:** while recording, a press adds a mark.
   - **Device checks [EYES-ON, on a real iPhone]:** whether folder names stay hidden on the locked Lock Screen and appear after Face ID depends on the system's Live Activity redaction; verify on iOS 17, 18 and 26. Verify the Action Button on an iPhone 15 Pro or later.
   - **Q8:** no Dynamic Island transcription progress; if `BGContinuedProcessingTask` is adopted on iOS 26, its system progress bar conflicts with stages-only and needs the user's ruling.

## Phase 3 — Widgets (needs decision)

**What exists:** nothing. No widget extension, no App Group, no timeline provider.

**Decide first:** Q7 (extension and App Group), and whether widgets ship with the first App Store release or after. Widgets reuse the Phase 2 extension target.

**Scope once decided** (p-5-0 D boards, DESIGN.md › States and Hierarchy — widgets): Record (systemSmall, accessoryCircular, Control Center control 1×1 and 2×1 on iOS 18+, StandBy), Still being written up (systemSmall, accessoryRectangular, accessoryInline), Latest note (systemMedium), Revise a folder (systemLarge: two lecture cards + one practice question). Three App Intents only: Record, Mark (while recording), Try again (failed generation). No widget stops a recording. Every state from `CardTreatment` with the user's rulings (dashed for on-its-way, rim + chip for failed, no desaturation). Monochrome renderings (tinted, clear, Lock Screen, StandBy night) drop pastels, add the folder name to the date line when `showsLectureNameWhenLocked` is on, and say "Recording"/"Lecture" otherwise. Red dot with ink ring in full colour, ink in monochrome. [EYES-ON] every rendering on a device.

## Phase 4 — Website (needs decision)

**What exists:** nothing. `backend/` is a Next.js app with API routes only (`captures`, `devices`, `folders`, `health`, `jobs`, and `search` after Phase S); no pages, no marketing site, no domain decided.

**Decide first:** Q5 (where), Q6 (stack and hosting), Q3 (Mac artefact for the download button), Q4 (billing, which decides whether the "No account" card stays true and what the pricing section links to), plus a domain name.

**Scope once decided** (p-2-0 D artboards at 320/390/768/1024/1440/1920; `docs/design/redesign-2026-11/website/responsive-spec.md` governs; copy from `copy-murmur-website.md`, corrected below):
- Pages: `/` (hero, how it works, folder colours and subject shapes, Mac + iPhone pairing, privacy, **pricing**, download, footer), `/download`, `/privacy` ("How Murmur handles your recordings"), `/privacy/policy`.
- **Responsive:** mobile-first breakpoints and fluid type from the spec; art-directed hero sources (`hero-wide`, `hero-md`, `hero-sm`, `hero-xs`) via `<picture>`; no horizontal scroll at 320; the stays/leaves pair adjacent at every width; 44px touch targets; reduced motion; checklist in spec §7 at 320, 390, 768, 1024, 1280, 1440, 1920 and 200% zoom. [EYES-ON]
- **Downloads:** iPhone = Apple's official App Store badge, unaltered; Mac = "Download for Mac" linking the signed, notarised DMG/ZIP from Task 22 with size and requirements. Touch widths list iPhone first.
- **Pricing (user):** subscription, every figure a visibly marked placeholder; no invented prices.
- **NotebookLM (user):** one "Coming soon: export to NotebookLM" mention; never described as working.
- **Publisher (user):** "[Publisher name]" placeholder in the footer and policy.
- **Privacy copy:** replace the boards' "The audio never leaves your device" and "Never uploaded" with current-behaviour sentences from `PrivacyCopy` (for example hero line "Transcribed on your iPhone or Mac. The transcript, not the audio, is sent to write your notes."). The `/privacy` page states the data flow step by step, names the AI provider as configured today, states retention as current (no expiry) and what is undecided. **Legal review required before launch**, together with `/privacy/policy`.
- Font: self-hosted Google Sans Flex WOFF2 (subset from the OFL TTF), `font-display: swap`, size-adjusted fallback, `OFL.txt` served alongside.
- Headline colour `#1C1C1C` on peach (not `#000000`), card dates in per-pastel inks, secondary text on charcoal `#A3A3A3` or lighter.

---

## Self-review

- **Spec coverage:** tokens (Tasks 1–2), tint mapping (2), date inks (2, 10, 13), red dot (2, 10, 16, 17), states (3, 4, 13, 14), stage strip named-only (3, 15, 16), masonry (5, 13), Lock Screen and mark settings (6, Phase 2), search incl. server endpoint (7, S1–S4, 20, Phase 2), privacy strings (8), font + licence (9, 21), dark-only (11), popover with manual start (15, 16), offer/HUD (17), settings (18), onboarding (19), distribution (22, 23), website (Phase 4), widgets (Phase 3), iPhone Action Button / Live Activity (Phase 2), eyes-on list (24).
- **Interfaces:** `StageStrip.of(_:on:)` / `StageStrip.of(_:)`, `CardTreatment.of`, `LibrarySearch.local/merge`, `SearchHit`, `MurmurAPIClient.search(_:in:)`, `PastelPalette`, `PastelType`, `PopoverContent` are spelled the same in every task that uses them.
- **Open items an implementer must confirm in code, named where they occur:** `FolderFilter.queryValue` spelling for unfiled (S3), the section-heading function name in `SectionCatalogue` (S4), the `LibraryReading` file path (Task 20), the font's declared family name (Task 9 Step 1).
