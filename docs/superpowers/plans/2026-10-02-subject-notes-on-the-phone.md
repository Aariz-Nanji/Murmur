# Subject-Shaped Notes On The Phone — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the six subject-shaped note templates the backend already generates visible on the iPhone, by letting a folder carry a subject and letting the note screen draw sections it has never seen before.

**Architecture:** `FolderSubject` and a three-case `Subjecting` mirror the existing `FolderTint`/`Tinting` absent-vs-null contract. `NoteSections` keeps its six typed fields and gains a decoder that sweeps every other key into `[SubjectSection]`. A pure-data `SectionCatalogue` in MurmurKit supplies headings and field order; one SwiftUI view in the iOS app draws every section from it.

**Tech Stack:** Swift 6 strict concurrency, SwiftUI, XCTest. MurmurKit (platform-neutral, **may not import SwiftUI**) shared with macOS; iOS app target for views.

## Global Constraints

- Swift 6 strict concurrency. `swift build` must add no new warnings. One pre-existing warning at `RecordingHUD.swift:68` is known and out of scope — leave it.
- Both runners must pass: `swift test` AND `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`. Record the baseline count before starting and never finish below it.
- New files under `Sources/MurmurCore` must be added to the hand-maintained `SOURCES` allow-list in `Scripts/run-tests.sh`. MurmurKit is auto-discovered; MurmurCore is not. **This plan adds no MurmurCore files.**
- **MurmurKit may not import SwiftUI, AppKit, CoreGraphics, IOKit or ApplicationServices.** Views live in the iOS app target.
- New iOS files must be registered in `ios/MurmurNotes.xcodeproj/project.pbxproj` or the app target will not compile them — a file that exists but is not registered produces no error, only a missing symbol.
- Comments state *why*, not *what*, and must be accurate. A comment asserting a mechanism that does not hold is a defect.
- TDD: write the failing test, confirm it fails for the right reason, then implement. Report the actual failure message.
- Do not `git add -A`; stage exact paths.
- The 20 keys the generic renderer owns, verbatim: `algorithms`, `causeEffect`, `chronology`, `codeSnippets`, `complexity`, `diagrams`, `equations`, `essayAngles`, `figures`, `interpretations`, `misconceptions`, `quotations`, `realExamples`, `reasoningChains`, `results`, `techniques`, `themes`, `tradeOffs`, `watchOut`, `workedExamples`
- `definitions` and `examQuestions` are **already typed** on `NoteSections` and must never be swept into the generic path.
- The six subjects, verbatim (matching the Postgres `folder_subject` enum): `maths`, `science`, `history`, `english`, `economics`, `computer_science`

## File Structure

| File | Responsibility |
|---|---|
| `Sources/MurmurKit/Capture/FolderSubject.swift` (new) | The six-case enum and its display name. Pure values. |
| `Sources/MurmurKit/Capture/Folder.swift` (modify) | Carry `subject` on the model. |
| `Sources/MurmurKit/Capture/FolderUpdate.swift` (modify) | `Subjecting` three-case enum + encoding, mirroring `Tinting`. |
| `Sources/MurmurKit/Capture/CaptureDetail.swift` (modify) | `SubjectSection` and the sweep decoder on `NoteSections`. |
| `Sources/MurmurKit/Capture/SectionCatalogue.swift` (new) | Key → heading, field order, render position. Derived fallback. |
| `ios/MurmurNotes/Views/SubjectSectionView.swift` (new) | The one SwiftUI renderer for all 20. |
| `ios/MurmurNotes/Views/FolderEditSheet.swift` (modify) | Subject picker beside name and tint. |
| `ios/MurmurNotes/Views/CaptureDetailView.swift` (modify) | Render subject sections; restyle to `MurmurPalette`. |

---

### Task 1: `FolderSubject`, and a folder that can carry one

**Files:**
- Create: `Sources/MurmurKit/Capture/FolderSubject.swift`
- Modify: `Sources/MurmurKit/Capture/Folder.swift`
- Test: `Tests/MurmurTests/FolderSubjectTests.swift`

**Interfaces:**
- Produces: `public enum FolderSubject: String, CaseIterable, Sendable, Hashable` with cases `maths, science, history, english, economics, computerScience`; `public var displayName: String`; `Folder.subject: FolderSubject?`.

Note the Swift case is `computerScience` while the wire value is `computer_science`. Everything else is identical in both.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

final class FolderSubjectTests: XCTestCase {

    /// The wire values must match the Postgres `folder_subject` enum exactly. A value outside this
    /// set is rejected by the database, not merely by validation, so a typo here is a 500 rather
    /// than a wrong label.
    func testRawValuesMatchTheServerEnum() {
        XCTAssertEqual(
            Set(FolderSubject.allCases.map(\.rawValue)),
            ["maths", "science", "history", "english", "economics", "computer_science"]
        )
    }

    func testComputerScienceKeepsItsUnderscoreOnTheWire() {
        XCTAssertEqual(FolderSubject.computerScience.rawValue, "computer_science")
        XCTAssertEqual(FolderSubject(rawValue: "computer_science"), .computerScience)
    }

    /// Drawn in a picker, so every case needs words a person would use.
    func testEveryCaseHasADisplayName() {
        for subject in FolderSubject.allCases {
            XCTAssertFalse(subject.displayName.isEmpty, subject.rawValue)
            XCTAssertFalse(subject.displayName.contains("_"), subject.rawValue)
        }
        XCTAssertEqual(FolderSubject.computerScience.displayName, "Computer science")
    }

    /// Absent means "no subject", which is what every folder said before this shipped.
    func testAFolderWithoutASubjectDecodes() throws {
        let json = Data("""
        {"id":"f1","name":"Science","captureCount":0,
         "createdAt":"2026-10-02T09:00:00Z","updatedAt":"2026-10-02T09:00:00Z"}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folder = try decoder.decode(Folder.self, from: json)
        XCTAssertNil(folder.subject)
    }

    func testAFolderWithASubjectDecodesIt() throws {
        let json = Data("""
        {"id":"f1","name":"Science","subject":"science","captureCount":0,
         "createdAt":"2026-10-02T09:00:00Z","updatedAt":"2026-10-02T09:00:00Z"}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(Folder.self, from: json).subject, .science)
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter FolderSubjectTests`
Expected: FAIL — `cannot find 'FolderSubject' in scope`.

- [ ] **Step 3: Write `FolderSubject`**

```swift
import Foundation

/// What is taught in a folder, which decides the shape of the notes written for lectures filed in
/// it — see `noteSchemaFor` in `backend/src/notes/prompts.ts`.
///
/// **A property of the folder, not the lecture.** A subject is a term's worth of lectures, and
/// asking per recording would be asking the same question every week for the same answer.
///
/// Null is a real answer and the one every folder gave before this shipped: no subject means the
/// general template, which is what the app has always rendered.
public enum FolderSubject: String, CaseIterable, Sendable, Hashable {
    case maths
    case science
    case history
    case english
    case economics

    /// The one case whose Swift spelling and wire spelling differ. The raw value matches the
    /// Postgres enum, which Swift cannot spell as an identifier.
    case computerScience = "computer_science"

    /// Drawn in the picker, so it is words rather than an identifier.
    public var displayName: String {
        switch self {
        case .maths: return "Maths"
        case .science: return "Science"
        case .history: return "History"
        case .english: return "English"
        case .economics: return "Economics"
        case .computerScience: return "Computer science"
        }
    }
}
```

- [ ] **Step 4: Add `subject` to `Folder`**

In `Sources/MurmurKit/Capture/Folder.swift`, add the stored property beside `tint`, and add it to the memberwise `init` with a default of `nil` so existing call sites keep compiling:

```swift
    /// What is taught here, or nil for "no subject" — which is what every folder said until a user
    /// picked one. Decoding tolerates the key being absent for exactly that reason.
    public let subject: FolderSubject?
```

Give the `init` parameter `subject: FolderSubject? = nil`, placed after `tint`, and assign it. If `Folder` declares explicit `CodingKeys`, add `subject`; if it relies on the synthesised ones, nothing more is needed — an absent key decodes an `Optional` to nil.

- [ ] **Step 5: Run to verify it passes**

Run: `swift test --filter FolderSubjectTests`
Expected: PASS, 5 tests.

- [ ] **Step 6: Run both runners**

```bash
swift build && swift test
MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
```
Expected: both green, above the recorded baseline.

- [ ] **Step 7: Commit**

```bash
git add Sources/MurmurKit/Capture/FolderSubject.swift Sources/MurmurKit/Capture/Folder.swift Tests/MurmurTests/FolderSubjectTests.swift
git commit -m "feat(notes): a folder can say what is taught in it"
```

---

### Task 2: Changing a subject without resetting anything else

**Files:**
- Modify: `Sources/MurmurKit/Capture/FolderUpdate.swift`
- Test: `Tests/MurmurTests/FolderEditingTests.swift`

**Interfaces:**
- Consumes: `FolderSubject` (Task 1).
- Produces: `FolderUpdate.Subjecting` with cases `unchanged`, `cleared`, `subject(FolderSubject)`; `FolderUpdate.init(name:tinting:subjecting:)`; `FolderUpdate.edit(name:tinting:subjecting:)`.

This mirrors `Tinting` exactly, for the reason `FolderUpdate`'s own documentation gives: absent and null are two different requests, and an `Optional` cannot hold three states. Read that file's header comment before starting — it explains the trap and names the two one-character mistakes that reintroduce it.

- [ ] **Step 1: Write the failing test**

Append to `Tests/MurmurTests/FolderEditingTests.swift`:

```swift
    /// The assertion is **on the bytes**, not on what they decode to. A body carrying
    /// `"subject": null` decodes to the same `nil` a missing key does, so decoding cannot tell the
    /// two apart — and the server can: absent preserves the subject, null throws it away.
    func testARenameCarriesNoSubjectKeyAtAll() throws {
        let update = try FolderUpdate.rename(to: "Chemistry")
        let json = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        XCTAssertFalse(json.contains("subject"), json)
    }

    func testClearingASubjectWritesAnExplicitNull() throws {
        let update = FolderUpdate(name: nil, tinting: .unchanged, subjecting: .cleared)
        let json = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        XCTAssertTrue(json.contains("\"subject\":null"), json)
    }

    func testChoosingASubjectWritesItsWireValue() throws {
        let update = FolderUpdate(name: nil, tinting: .unchanged, subjecting: .subject(.computerScience))
        let json = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        XCTAssertTrue(json.contains("\"subject\":\"computer_science\""), json)
    }

    /// The whole point of three cases. Editing the name must not disturb the subject, and editing
    /// the subject must not disturb the colour.
    func testEditingTheNameLeavesSubjectAndTintUntouched() throws {
        let update = try FolderUpdate.edit(name: "Chem", tinting: .unchanged, subjecting: .unchanged)
        let json = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        XCTAssertFalse(json.contains("subject"), json)
        XCTAssertFalse(json.contains("tint"), json)
        XCTAssertTrue(json.contains("\"name\":\"Chem\""), json)
    }

    func testASubjectOnlyEditWritesNoName() throws {
        let update = FolderUpdate(name: nil, tinting: .unchanged, subjecting: .subject(.science))
        let json = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        XCTAssertFalse(json.contains("name"), json)
    }

    /// `.cleared` is an edit, not an empty body — it is how a user undoes a subject they picked.
    func testClearingCountsAsAChange() {
        let update = FolderUpdate(name: nil, tinting: .unchanged, subjecting: .cleared)
        XCTAssertTrue(update.changesSomething)
    }

    func testSayingNothingAtAllStillChangesNothing() {
        let update = FolderUpdate(name: nil, tinting: .unchanged, subjecting: .unchanged)
        XCTAssertFalse(update.changesSomething)
    }
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter FolderEditingTests`
Expected: FAIL — `extra argument 'subjecting' in call`.

- [ ] **Step 3: Add `Subjecting` and wire it through**

In `FolderUpdate`, beside `Tinting`:

```swift
    /// What should happen to the folder's subject — including the option of saying nothing.
    ///
    /// Three cases for the same reason `Tinting` has three: `unchanged` and `cleared` both look
    /// like "there is no subject here" to a `FolderSubject?`, and they are opposite instructions.
    /// A rename that sent `subject: null` would silently return a chemistry folder to generic
    /// notes, and nothing on screen would say so until the next lecture came back shaped wrong.
    public enum Subjecting: Equatable, Hashable, Sendable {
        /// Leave it alone. **No `subject` key is written.** What a rename sends.
        case unchanged
        /// `subject: null` — no subject, so the general note template. A real edit.
        case cleared
        /// `subject: "science"` — this is what is taught here.
        case subject(FolderSubject)
    }
```

Add the stored property, the `init` parameter (defaulted to `.unchanged` so existing call sites compile unchanged), `subject` to `CodingKeys`, and the encoding:

```swift
        switch subjecting {
        case .unchanged:
            // Nothing. The distinction this type exists for; see `Tinting.unchanged` above.
            break
        case .cleared:
            try container.encodeNil(forKey: .subject)
        case .subject(let subject):
            try container.encode(subject.rawValue, forKey: .subject)
        }
```

Extend `changesSomething` to `name != nil || tinting != .unchanged || subjecting != .unchanged`, and add `subjecting:` (defaulted `.unchanged`) to `edit(name:tinting:)`. Leave `rename(to:)` and `recolour(_:)` passing `.unchanged` — that is what makes the first test pass.

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter FolderEditingTests`
Expected: PASS, including the pre-existing tint tests, which must be untouched.

- [ ] **Step 5: Prove it discriminates**

Change the `.unchanged` branch of the subject switch from `break` to `try container.encodeNil(forKey: .subject)` and re-run.
Expected: `testARenameCarriesNoSubjectKeyAtAll` and `testEditingTheNameLeavesSubjectAndTintUntouched` both FAIL. Restore the `break`.

Report the failure output. A test that passes against the bug it names is worse than no test.

- [ ] **Step 6: Run both runners, then commit**

```bash
swift build && swift test && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
git add Sources/MurmurKit/Capture/FolderUpdate.swift Tests/MurmurTests/FolderEditingTests.swift
git commit -m "feat(notes): set a folder's subject without resetting its name or colour"
```

---

### Task 3: Notes carry sections the client has never heard of

**Files:**
- Modify: `Sources/MurmurKit/Capture/CaptureDetail.swift`
- Test: `Tests/MurmurTests/SubjectSectionDecodingTests.swift`

**Interfaces:**
- Produces: `public struct SubjectSection: Equatable, Sendable { public let key: String; public let items: [[SubjectField]] }` and `public struct SubjectField: Equatable, Sendable { public let label: String; public let value: String }`; `NoteSections.subjectSections: [SubjectSection]`.

The six existing typed fields keep their current decoding exactly. The sweep collects every key **except** those six.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

final class SubjectSectionDecodingTests: XCTestCase {

    private func sections(_ json: String) throws -> NoteSections {
        try JSONDecoder().decode(NoteSections.self, from: Data(json.utf8))
    }

    /// A science note. None of these four keys exist as typed fields, and before this they decoded
    /// to nothing at all — the lecture's equations were fetched, stored, and silently dropped.
    func testAScienceNoteKeepsItsSubjectSections() throws {
        let note = try sections("""
        {"summary":"Balancing equations.",
         "equations":[{"name":"Conservation of mass","equation":"mass in = mass out"}],
         "misconceptions":[{"belief":"Change subscripts to balance","correction":"Change coefficients"}]}
        """)
        XCTAssertEqual(note.summary, "Balancing equations.")
        XCTAssertEqual(note.subjectSections.map(\.key).sorted(), ["equations", "misconceptions"])

        let equations = try XCTUnwrap(note.subjectSections.first { $0.key == "equations" })
        XCTAssertEqual(equations.items.count, 1)
        XCTAssertEqual(equations.items[0].map(\.label), ["name", "equation"])
        XCTAssertEqual(equations.items[0].map(\.value), ["Conservation of mass", "mass in = mass out"])
    }

    /// The six typed fields must never also appear as generic sections, or a science note would
    /// draw its definitions twice — once typed, once generic.
    func testTypedFieldsAreNotSweptIntoTheGenericPath() throws {
        let note = try sections("""
        {"summary":"s","keyPoints":["a"],
         "definitions":[{"term":"Mole","definition":"6.022e23 particles"}],
         "examQuestions":[{"question":"q","answer":"a"}],
         "equations":[{"name":"n","equation":"e"}]}
        """)
        XCTAssertEqual(note.definitions?.count, 1)
        XCTAssertEqual(note.examQuestions?.count, 1)
        XCTAssertEqual(note.subjectSections.map(\.key), ["equations"])
    }

    /// Every note written before this shipped. Nothing about its decoding may change.
    func testAGenericNoteDecodesExactlyAsBefore() throws {
        let note = try sections("""
        {"summary":"s","keyPoints":["a","b"],
         "outline":[{"heading":"h","points":["p"],"startMs":0}],
         "actionItems":[{"text":"t","owner":null,"dueDate":null}]}
        """)
        XCTAssertEqual(note.keyPoints, ["a", "b"])
        XCTAssertEqual(note.outline?.count, 1)
        XCTAssertEqual(note.actionItems?.count, 1)
        XCTAssertTrue(note.subjectSections.isEmpty)
    }

    /// A seventh subject the server adds without a client release. It must arrive, not vanish.
    func testAnEntirelyUnknownSectionStillArrives() throws {
        let note = try sections("""
        {"summary":"s","sightReadingDrills":[{"piece":"Bach","bars":"1-8"}]}
        """)
        XCTAssertEqual(note.subjectSections.map(\.key), ["sightReadingDrills"])
    }

    /// Malformed shapes are skipped rather than crashing the whole note. A section the server got
    /// wrong must not cost the user the rest of their lecture.
    func testAMalformedSectionIsSkippedAndTheRestSurvives() throws {
        let note = try sections("""
        {"summary":"s","results":"not an array","equations":[{"name":"n","equation":"e"}]}
        """)
        XCTAssertEqual(note.subjectSections.map(\.key), ["equations"])
        XCTAssertEqual(note.summary, "s")
    }

    /// Numbers and booleans in a record are rendered as text rather than dropped.
    func testScalarValuesBecomeStrings() throws {
        let note = try sections("""
        {"summary":"s","complexity":[{"operation":"insert","worstCase":3,"amortised":true}]}
        """)
        let item = try XCTUnwrap(note.subjectSections.first?.items.first)
        XCTAssertEqual(item.first { $0.label == "worstCase" }?.value, "3")
        XCTAssertEqual(item.first { $0.label == "amortised" }?.value, "true")
    }

    /// An empty array is not a section. Drawing it would be a heading with nothing under it.
    func testAnEmptySectionIsDropped() throws {
        let note = try sections("""{"summary":"s","results":[]}""")
        XCTAssertTrue(note.subjectSections.isEmpty)
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter SubjectSectionDecodingTests`
Expected: FAIL — `value of type 'NoteSections' has no member 'subjectSections'`.

- [ ] **Step 3: Implement the sweep**

Add to `CaptureDetail.swift`:

```swift
/// One label and one value inside a subject section's record.
public struct SubjectField: Codable, Equatable, Sendable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// A note section the client has no typed shape for.
///
/// **Why this is generic rather than twenty named fields.** The six subject templates emit twenty
/// different keys between them, every one of them a list of records of labelled strings. Twenty
/// bespoke types would be twenty chances to miss one, and a seventh subject added on the server —
/// which it can be, in one file — would arrive at a client that drops it on the floor. Carrying
/// the shape instead of the name means an unknown section is rendered with a derived heading
/// rather than silently discarded.
public struct SubjectSection: Codable, Equatable, Sendable {
    /// The JSON key exactly as the server wrote it, e.g. `workedExamples`.
    public let key: String
    /// One entry per record, each a list of label/value pairs in the order the server wrote them.
    public let items: [[SubjectField]]

    public init(key: String, items: [[SubjectField]]) {
        self.key = key
        self.items = items
    }
}
```

Give `NoteSections` the property and a hand-written `init(from:)`. Keep the existing typed decoding verbatim; the sweep runs over a second, untyped pass of the same object:

```swift
    /// Sections with no typed shape here, in the order `SectionCatalogue` says to draw them.
    public let subjectSections: [SubjectSection]

    /// The keys decoded above. Anything else is swept into `subjectSections`, so these must never
    /// appear in both — a science note would otherwise draw its definitions twice.
    private static let typedKeys: Set<String> = [
        "summary", "keyPoints", "outline", "actionItems", "definitions", "examQuestions",
    ]

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        keyPoints = try container.decodeIfPresent([String].self, forKey: .keyPoints)
        outline = try container.decodeIfPresent([OutlineItem].self, forKey: .outline)
        actionItems = try container.decodeIfPresent([ActionItem].self, forKey: .actionItems)
        definitions = try container.decodeIfPresent([Definition].self, forKey: .definitions)
        examQuestions = try container.decodeIfPresent([ExamQuestion].self, forKey: .examQuestions)

        // The same object read again as plain JSON, so keys this build has never heard of
        // survive. `[String: AnyJSON](from: decoder)` rather than a second container off the same
        // decoder: `CodingKeys` can only name keys known at compile time, which is exactly what
        // these are not.
        let raw = (try? [String: AnyJSON](from: decoder)) ?? [:]
        subjectSections = SectionCatalogue.ordered(Self.sweep(raw, skipping: Self.typedKeys))
    }
```

Add the sweep and the untyped value. Every failure here is a skip rather than a throw: a section the
server shaped wrong must cost that section, never the rest of the lecture.

```swift
    private static func sweep(
        _ raw: [String: AnyJSON], skipping typed: Set<String>
    ) -> [SubjectSection] {
        raw.compactMap { key, value in
            guard !typed.contains(key), case .array(let rows) = value else { return nil }
            let order = SectionCatalogue.fieldOrder(for: key)
            let items: [[SubjectField]] = rows.compactMap { row in
                guard case .object(let record) = row else { return nil }
                let fields = record.compactMap { label, value -> SubjectField? in
                    guard let text = value.text else { return nil }
                    return SubjectField(label: label, value: text)
                }
                guard !fields.isEmpty else { return nil }
                // Catalogue order first, then anything it does not name, alphabetically — so a
                // record reads name-then-detail rather than in dictionary order, which is random.
                return fields.sorted { left, right in
                    let l = order.firstIndex(of: left.label) ?? Int.max
                    let r = order.firstIndex(of: right.label) ?? Int.max
                    return l == r ? left.label < right.label : l < r
                }
            }
            return items.isEmpty ? nil : SubjectSection(key: key, items: items)
        }
    }
```

```swift
/// A JSON value of a shape this build does not know ahead of time.
///
/// Deliberately minimal: the only question asked of it is "is this a list of records of things I
/// can render as text", so nested objects and nulls resolve to nil rather than being modelled.
enum AnyJSON: Decodable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([AnyJSON])
    case object([String: AnyJSON])
    case null

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([AnyJSON].self) { self = .array(value) }
        else if let value = try? container.decode([String: AnyJSON].self) { self = .object(value) }
        else { self = .null }
    }

    /// Numbers and booleans are rendered, not dropped — `complexity` legitimately carries both.
    /// A whole number prints without a trailing `.0`, because "3" is what the lecture said.
    var text: String? {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value ? "true" : "false"
        case .number(let value):
            return value == value.rounded() && abs(value) < 1e15
                ? String(Int(value)) : String(value)
        case .array, .object, .null: return nil
        }
    }
}
```

**Task 4 supplies `SectionCatalogue.fieldOrder(for:)` and `ordered(_:)`, which this task calls.** Implement Task 4 first, or stub both — `fieldOrder` returning `[]` and `ordered` returning its argument — and the only test that fails is the `["name", "equation"]` ordering assertion. Keep the two test files separate either way.

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter SubjectSectionDecodingTests`
Expected: PASS, 7 tests.

- [ ] **Step 5: Prove the typed-key guard discriminates**

Remove `"definitions"` from `typedKeys` and re-run.
Expected: `testTypedFieldsAreNotSweptIntoTheGenericPath` FAILS with `definitions` appearing in `subjectSections`. Restore it, and report the output.

- [ ] **Step 6: Run both runners, then commit**

```bash
swift build && swift test && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
git add Sources/MurmurKit/Capture/CaptureDetail.swift Tests/MurmurTests/SubjectSectionDecodingTests.swift
git commit -m "feat(notes): a note keeps sections the app has never seen"
```

---

### Task 4: The catalogue that names them

**Files:**
- Create: `Sources/MurmurKit/Capture/SectionCatalogue.swift`
- Test: `Tests/MurmurTests/SectionCatalogueTests.swift`

**Interfaces:**
- Consumes: `SubjectSection` (Task 3).
- Produces: `public enum SectionCatalogue` with `public static func heading(for key: String) -> String`, `public static func fieldOrder(for key: String) -> [String]`, and `public static func ordered(_ sections: [SubjectSection]) -> [SubjectSection]`.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

final class SectionCatalogueTests: XCTestCase {

    /// Exactly the keys the six subject templates emit, minus the two already typed on
    /// `NoteSections`. Checked in so server-side drift is a failing test here rather than a clumsy
    /// heading somebody notices months later. Source: `backend/src/notes/prompts.ts`.
    private static let serverKeys = [
        "algorithms", "causeEffect", "chronology", "codeSnippets", "complexity", "diagrams",
        "equations", "essayAngles", "figures", "interpretations", "misconceptions", "quotations",
        "realExamples", "reasoningChains", "results", "techniques", "themes", "tradeOffs",
        "watchOut", "workedExamples",
    ]

    func testEveryServerKeyHasAWrittenHeading() {
        for key in Self.serverKeys {
            let heading = SectionCatalogue.heading(for: key)
            XCTAssertFalse(heading.isEmpty, key)
            // A derived heading is the fallback for keys nobody has written words for. Every key
            // the server actually emits should have better than that.
            XCTAssertNotEqual(heading, SectionCatalogue.derivedHeading(for: key), key)
        }
    }

    func testHeadingsReadLikeWords() {
        XCTAssertEqual(SectionCatalogue.heading(for: "workedExamples"), "Worked examples")
        XCTAssertEqual(SectionCatalogue.heading(for: "tradeOffs"), "Trade-offs")
        XCTAssertEqual(SectionCatalogue.heading(for: "causeEffect"), "Cause and effect")
        XCTAssertEqual(SectionCatalogue.heading(for: "watchOut"), "Watch out for")
    }

    /// The property the whole design rests on: an unknown key degrades to a worse label, never to
    /// missing content.
    func testAnUnknownKeyGetsADerivedHeadingRatherThanNothing() {
        XCTAssertEqual(SectionCatalogue.heading(for: "sightReadingDrills"), "Sight reading drills")
        XCTAssertFalse(SectionCatalogue.heading(for: "zzz").isEmpty)
    }

    /// Records read in the order the lecture gave them: what it is called, then what it says.
    func testFieldOrderPutsTheNameFirst() {
        XCTAssertEqual(SectionCatalogue.fieldOrder(for: "equations").first, "name")
        XCTAssertEqual(SectionCatalogue.fieldOrder(for: "workedExamples").first, "problem")
    }

    func testOrderingIsStableAndPutsKnownSectionsFirst() {
        let sections = [
            SubjectSection(key: "zzzUnknown", items: [[SubjectField(label: "a", value: "b")]]),
            SubjectSection(key: "misconceptions", items: [[SubjectField(label: "a", value: "b")]]),
            SubjectSection(key: "equations", items: [[SubjectField(label: "a", value: "b")]]),
        ]
        XCTAssertEqual(
            SectionCatalogue.ordered(sections).map(\.key),
            ["equations", "misconceptions", "zzzUnknown"]
        )
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter SectionCatalogueTests`
Expected: FAIL — `cannot find 'SectionCatalogue' in scope`.

- [ ] **Step 3: Write the catalogue**

```swift
import Foundation

/// What to call each note section, and what order to read it in.
///
/// **Pure data, and in MurmurKit deliberately.** MurmurKit may not import SwiftUI, so the view that
/// draws these lives in each app. This is the half both platforms can share: the Mac's own
/// renderer in Phase 2 reads the same headings and field order rather than inventing a second set.
///
/// **An unknown key is not an error.** The server can add a seventh subject in one file, and a
/// client that dropped what it did not recognise would lose a lecture's content with nothing on
/// screen saying so. Everything here falls back rather than failing.
public enum SectionCatalogue {

    /// Written headings, and the order sections are drawn in. Order is the array's order.
    ///
    /// Keys match `backend/src/notes/prompts.ts` exactly; `SectionCatalogueTests` pins that.
    private static let known: [(key: String, heading: String, fields: [String])] = [
        ("results",         "Results",            ["name", "statement", "conditions"]),
        ("equations",       "Equations",          ["name", "equation", "symbols", "appliesWhen"]),
        ("definitions",     "Definitions",        ["term", "definition"]),
        ("workedExamples",  "Worked examples",    ["problem", "steps", "answer"]),
        ("algorithms",      "Algorithms",         ["name", "idea", "steps"]),
        ("codeSnippets",    "Code",               ["language", "code", "explanation"]),
        ("complexity",      "Complexity",         ["operation", "time", "space"]),
        ("tradeOffs",       "Trade-offs",         ["choice", "gains", "costs"]),
        ("chronology",      "Chronology",         ["date", "event", "significance"]),
        ("causeEffect",     "Cause and effect",   ["cause", "effect", "evidence"]),
        ("interpretations", "Interpretations",    ["historian", "argument", "evidence"]),
        ("figures",         "Figures",            ["name", "role"]),
        ("quotations",      "Quotations",         ["quotation", "source", "shows"]),
        ("themes",          "Themes",             ["theme", "development"]),
        ("techniques",      "Techniques",         ["technique", "example", "effect"]),
        ("essayAngles",     "Essay angles",       ["angle", "argument"]),
        ("diagrams",        "Diagrams",           ["title", "axes", "curves", "shifts"]),
        ("reasoningChains", "Reasoning chains",   ["premise", "steps", "conclusion"]),
        ("realExamples",    "Real examples",      ["example", "citedFor"]),
        ("misconceptions",  "Misconceptions",     ["belief", "correction"]),
        ("watchOut",        "Watch out for",      ["trap", "why"]),
        ("examQuestions",   "Exam questions",     ["question", "answer"]),
    ]

    private static let index: [String: (heading: String, fields: [String], position: Int)] = {
        var map: [String: (String, [String], Int)] = [:]
        for (offset, entry) in known.enumerated() {
            map[entry.key] = (entry.heading, entry.fields, offset)
        }
        return map
    }()

    public static func heading(for key: String) -> String {
        index[key]?.heading ?? derivedHeading(for: key)
    }

    public static func fieldOrder(for key: String) -> [String] {
        index[key]?.fields ?? []
    }

    /// `workedExamples` → `Worked examples`. The fallback, and visible when the server knows
    /// something this build does not.
    public static func derivedHeading(for key: String) -> String {
        var words = ""
        for character in key {
            if character.isUppercase && !words.isEmpty { words.append(" ") }
            words.append(character)
        }
        return words.prefix(1).uppercased() + words.dropFirst().lowercased()
    }

    /// Known sections in catalogue order, then anything unknown, alphabetically so the result is
    /// stable rather than dependent on dictionary iteration.
    public static func ordered(_ sections: [SubjectSection]) -> [SubjectSection] {
        sections.sorted { left, right in
            let l = index[left.key]?.position ?? Int.max
            let r = index[right.key]?.position ?? Int.max
            return l == r ? left.key < right.key : l < r
        }
    }
}
```

Then make Task 3's sweep order each record's fields by `SectionCatalogue.fieldOrder(for: key)`, appending any field the catalogue does not name, alphabetically.

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter SectionCatalogueTests && swift test --filter SubjectSectionDecodingTests`
Expected: both PASS.

- [ ] **Step 5: Run both runners, then commit**

```bash
swift build && swift test && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
git add Sources/MurmurKit/Capture/SectionCatalogue.swift Sources/MurmurKit/Capture/CaptureDetail.swift Tests/MurmurTests/SectionCatalogueTests.swift
git commit -m "feat(notes): name every section, and the ones nobody named"
```

---

### Task 5: The picker, and the sheet that carries it

**Files:**
- Modify: `ios/MurmurNotes/Views/FolderEditSheet.swift`
- Modify: `ios/MurmurNotes/Views/FoldersView.swift`
- Test: `Tests/MurmurTests/FolderEditingTests.swift`

**Interfaces:**
- Consumes: `FolderSubject` (Task 1), `FolderUpdate.Subjecting` (Task 2).
- Produces: `FolderEditIntent.subject: FolderSubject?` and `FolderEditIntent.subjecting(was:) -> FolderUpdate.Subjecting`.

Read `FolderEditSheet.tinting(was:)` first and mirror it. It compares against the **stored** value rather than the displayed one, for a reason its comment explains — the same reasoning applies here, minus the derivation.

- [ ] **Step 1: Write the failing test**

```swift
    /// Mirrors `tinting(was:)`. Picking the subject a folder already has is not an edit, and must
    /// write no key — otherwise opening the sheet and pressing Save would rewrite the subject
    /// every time.
    func testChoosingTheSubjectAFolderAlreadyHasIsNotAnEdit() {
        let folder = Folder.fixture(subject: .science)
        let intent = FolderEditIntent(folder: folder, name: folder.name, tint: .automatic, subject: .science)
        XCTAssertEqual(intent.subjecting(was: folder), .unchanged)
    }

    func testChoosingADifferentSubjectIsAnEdit() {
        let folder = Folder.fixture(subject: .science)
        let intent = FolderEditIntent(folder: folder, name: folder.name, tint: .automatic, subject: .maths)
        XCTAssertEqual(intent.subjecting(was: folder), .subject(.maths))
    }

    /// "No subject" has to be reachable, or a subject picked by mistake can never be undone.
    func testClearingASubjectIsAnEdit() {
        let folder = Folder.fixture(subject: .science)
        let intent = FolderEditIntent(folder: folder, name: folder.name, tint: .automatic, subject: nil)
        XCTAssertEqual(intent.subjecting(was: folder), .cleared)
    }

    /// A folder that never had one, left alone. No key, so no pointless write.
    func testLeavingAFolderWithoutASubjectAloneIsNotAnEdit() {
        let folder = Folder.fixture(subject: nil)
        let intent = FolderEditIntent(folder: folder, name: folder.name, tint: .automatic, subject: nil)
        XCTAssertEqual(intent.subjecting(was: folder), .unchanged)
    }
```

If `Folder.fixture(subject:)` does not exist, add it to the existing test helpers in this file with every other parameter defaulted.

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter FolderEditingTests`
Expected: FAIL — `extra argument 'subject' in call`.

- [ ] **Step 3: Add `subject` to the intent**

In `FolderEditSheet.swift`, add `let subject: FolderSubject?` to `FolderEditIntent` and:

```swift
    /// Mirrors `tinting(was:)`, compared against the **stored** subject. There is no derived
    /// subject, so this is the simpler half: equal means say nothing, nil means clear it.
    func subjecting(was folder: Folder) -> FolderUpdate.Subjecting {
        guard subject != folder.subject else { return .unchanged }
        guard let subject else { return .cleared }
        return .subject(subject)
    }
```

- [ ] **Step 4: Add the picker to the sheet**

Add `@State private var subject: FolderSubject?`, seeded from the folder being edited, and a picker below the colour picker:

```swift
    /// Below the colour, because it changes what the notes *say* rather than how the folder looks,
    /// and that is the heavier of the two decisions.
    private var subjectPicker: some View {
        Picker("Subject", selection: $subject) {
            // First, and a real choice rather than an empty state — this is how a subject picked
            // by mistake gets undone.
            Text("No subject").tag(FolderSubject?.none)
            ForEach(FolderSubject.allCases, id: \.self) { subject in
                Text(subject.displayName).tag(FolderSubject?.some(subject))
            }
        }
    }
```

Include `subjectPicker` in the body beside `colourPicker`, and pass `subject` into the `FolderEditIntent` the sheet builds in `save()`.

Add one line under the picker explaining what it does, because the effect is invisible until the next lecture:

```swift
    Text("Lectures recorded in this folder from now on get notes shaped for this subject. Nothing already recorded changes.")
```

- [ ] **Step 5: Carry it through `FoldersView.commit(_:)`**

Find where `commit(_:)` builds its `FolderUpdate` from the intent and pass `subjecting: intent.subjecting(was: folder)` into `FolderUpdate.edit(name:tinting:subjecting:)`. The create path takes no subject — a new folder is made, then edited, which is the same two-step the colour already uses.

- [ ] **Step 6: Register nothing, build the app**

No new files, so the pbxproj needs no change.

```bash
swift build && swift test --filter FolderEditingTests && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
xcodebuild -project ios/MurmurNotes.xcodeproj -scheme MurmurNotes -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath ios/build-check -allowProvisioningUpdates build
```
Expected: both runners green; `** BUILD SUCCEEDED **`. Then `rm -rf ios/build-check`.

- [ ] **Step 7: Commit**

```bash
git add ios/MurmurNotes/Views/FolderEditSheet.swift ios/MurmurNotes/Views/FoldersView.swift Tests/MurmurTests/FolderEditingTests.swift
git commit -m "feat(ios): say what a folder is for"
```

---

### Task 6: Drawing them, in the product's own colours

**Files:**
- Create: `ios/MurmurNotes/Views/SubjectSectionView.swift`
- Modify: `ios/MurmurNotes/Views/CaptureDetailView.swift`
- Modify: `ios/MurmurNotes.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `SubjectSection`, `SubjectField` (Task 3), `SectionCatalogue` (Task 4), `MurmurPalette`, `MurmurTypography`.

There is no unit test for a SwiftUI view here; the decoding and ordering this draws are covered by Tasks 3 and 4. Verification is the app building and a real note rendering.

- [ ] **Step 1: Write the view**

```swift
import MurmurKit
import SwiftUI

/// Draws any note section the app has no typed shape for — all twenty the six subject templates
/// emit, and anything a future subject adds.
///
/// One view rather than twenty, because every one of them is the same shape underneath: a list of
/// records, each a few labelled strings. Twenty hand-written views would be twenty places for a
/// new section to be forgotten, and the forgetting would be silent.
struct SubjectSectionView: View {
    let section: SubjectSection

    var body: some View {
        SwiftUI.Section(SectionCatalogue.heading(for: section.key)) {
            ForEach(section.items.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(section.items[index].indices, id: \.self) { field in
                        row(section.items[index][field], isFirst: field == 0)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// The first field of a record is its name — the equation's name, the quotation itself — so it
    /// carries the weight and the rest read as detail under it.
    @ViewBuilder
    private func row(_ field: SubjectField, isFirst: Bool) -> some View {
        if isFirst {
            Text(field.value)
                .font(MurmurTypography.bodyEmphasised)
                .foregroundStyle(MurmurPalette.ink)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // `derivedHeading`, not `heading`: these are field labels, not section keys, and
                // asking the catalogue for a section it does not have would work only by accident.
                Text(SectionCatalogue.derivedHeading(for: field.label))
                    .font(MurmurTypography.caption)
                    .foregroundStyle(MurmurPalette.inkMuted)
                Text(field.value)
                    .font(MurmurTypography.body)
                    .foregroundStyle(MurmurPalette.ink)
            }
        }
    }
}
```

Check the exact token names in `ios/MurmurNotes/Design/MurmurPalette.swift` and `MurmurTypography.swift` and use whatever is actually there — `ink`, `inkMuted`, `body`, `caption` are the expected spellings but the file is the authority.

- [ ] **Step 2: Render them in the detail view**

In `CaptureDetailView.notesView(_:)`, after the existing typed sections and before the closing brace of the `List`:

```swift
                ForEach(note.sections.subjectSections, id: \.key) { section in
                    SubjectSectionView(section: section)
                }
```

- [ ] **Step 3: Restyle the existing sections**

`CaptureDetailView` currently has zero `MurmurPalette` references. Apply the same tokens the library and recording screens use to the section headings, body text and backgrounds already in `notesView`. **Change no structure** — the same sections in the same order, only the colours and fonts. A restyle that also rearranges is a restyle nobody can review.

- [ ] **Step 4: Register the new file**

Add `ios/MurmurNotes/Views/SubjectSectionView.swift` to the `MurmurNotes` target in `ios/MurmurNotes.xcodeproj/project.pbxproj`. A Swift file that exists but is not registered produces no error — only a missing symbol at use site, which reads as a typo.

- [ ] **Step 5: Build and verify both runners**

```bash
swift build && swift test && MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
xcodebuild -project ios/MurmurNotes.xcodeproj -scheme MurmurNotes -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath ios/build-check -allowProvisioningUpdates build
rm -rf ios/build-check
```
Expected: both runners green and above baseline; `** BUILD SUCCEEDED **`.

- [ ] **Step 6: Commit**

```bash
git add ios/MurmurNotes/Views/SubjectSectionView.swift ios/MurmurNotes/Views/CaptureDetailView.swift ios/MurmurNotes.xcodeproj/project.pbxproj
git commit -m "feat(ios): draw subject-shaped notes, in the product's own colours"
```

---

## Manual verification

These cannot be unit-tested and must be done on the device before this is called done:

1. **Set the Science folder's subject to Science.** Reopen the sheet and confirm it is still Science — not reset, and not blank.
2. **Rename that folder.** Confirm the subject survives, and that its colour does too. This is the absent-vs-null contract, observed from the outside.
3. **Record a short lecture into it** and confirm the note comes back with `Equations`, `Definitions`, `Worked examples` or `Misconceptions` — not `Key points`.
4. **Open a lecture recorded before the subject was set.** It must look exactly as it did, with its key points intact.
5. **Clear the subject** and confirm the next lecture returns to generic notes.
6. **Check the note screen's colours** against the library screen. They should read as the same app.
