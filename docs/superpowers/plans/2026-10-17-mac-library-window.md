# Mac Library Window Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give macOS a resizable three-pane Library window — folders, that folder's lectures, the selected lecture's note — so a lecture recorded on this Mac can be read on this Mac.

**Architecture:** No new server work and no new endpoint: `MurmurAPIClient` already answers every call this window makes, and it is put behind a new read-only `LibraryReading` seam in MurmurKit so the model's tests never touch the network. One `@Observable @MainActor LibraryModel` holds three independent `Load` states (folders, captures, detail) and cancels an in-flight detail fetch when the selection changes; the SwiftUI views above it hold no logic worth testing, and every string they draw is either a palette role, a catalogue heading, or a pure function in MurmurKit. The window is a `NavigationSplitView` inside an `NSWindow` that `WindowPresenter` owns, because an accessory app cannot reliably open a SwiftUI scene.

**Tech Stack:** Swift 6, SwiftUI + AppKit (MurmurCore, macOS 14), MurmurKit for everything platform-neutral, XCTest under two runners (`swift test` and the bundled harness), Figtree and Inter shipped in the app bundle.

## Global Constraints

- **MurmurKit purity:** MurmurKit may NOT import SwiftUI, AppKit, CoreGraphics, IOKit or ApplicationServices — it is what the iPhone app compiles against. Views are written natively per platform; never propose sharing SwiftUI code with iOS.
- **`LibraryModel` must not import SwiftUI.** `Scripts/run-tests.sh` flattens `SOURCES` into one module, so a model holding a `Color` or a SwiftUI property wrapper is a model nothing checks. `@Observable` comes from `Observation` and is fine — `Sources/MurmurCore/Meetings/MeetingWatcher.swift` is already in `SOURCES` and already uses it, so the macro is known to expand under the harness.
- **`Scripts/run-tests.sh` hand-maintains a `SOURCES` allow-list for MurmurCore**; MurmurKit is auto-discovered (deny-list). A new MurmurCore file that is not added to `SOURCES` is simply not compiled under `MURMUR_FORCE_HARNESS=1` — no error, no warning, and its tests appear to pass because they were never built. Only `Sources/MurmurCore/UI/Library/LibraryModel.swift` and `Sources/MurmurCore/UI/Library/LibraryActivation.swift` go in it. The SwiftUI view files deliberately do **not**. The allow-list edit is an explicit step of Tasks 7 and 8.
- **Two test runners, and each task says which it runs:** `swift test` (real XCTest, and the only runner that type-checks the SwiftUI view files, because `MurmurTests` depends on the `MurmurCore` target) and `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh` (the bundled harness, which compiles only `SOURCES` + MurmurKit).
- **`MurmurCore` has no SwiftUI view tests today and this work does not invent them.** Every task states what is machine-tested and what is eyes-on. The eyes-on half is collected in `## Manual verification` at the foot of this plan; nothing there may be claimed as covered by a test.
- **Degradation over discarding.** An unknown note section key renders under a derived heading from `SectionCatalogue.derivedHeading(for:)`; an unknown `status` string renders verbatim; an unknown `CaptureType` degrades to `.lecture`. Nothing vanishes.
- **Transcripts are untrusted input.** Every server-supplied string — transcript bodies, note sections, titles, folder names, summaries, failure sentences — is drawn with `Text(verbatim:)`. Never `Text(_:)`, whose `LocalizedStringKey` initialiser interprets markdown, and never `AttributedString(markdown:)`. A lecturer who says "open bracket, click here" must not get a link.
- **Only `Sources/MurmurCore/UI/MurmurPalette.swift` may contain hex literals**, mirroring the iOS rule. `Color(hex:)` is `fileprivate` there so the ergonomic way to write a colour does not exist elsewhere. Success criterion 9 is the grep.
- **No editing of any kind.** Browse, read, read the transcript, press Regenerate. `updateCapture` and `deleteCapture` exist on the client and stay unused: there is no edit-conflict surface to design while one device writes, and the absent-versus-null folder distinction has already produced three bugs in this codebase.
- Window widths at the drawn 1440: sidebar **248**, lecture list **368**, note detail **824 and grows**, detail minimum **560**.
- Never `git add -A` — stage exact paths.
- Agents must not run `pnpm smoke:notes` (real paid API calls) or `pnpm db:migrate` (writes production). Nothing in this plan needs either; nothing here goes near the backend.
- Comments state *why*, not *what*, and must be accurate. A comment asserting a mechanism that does not hold is a defect.
- TDD: write the failing test, confirm it fails for the right reason, report the actual failure text, then implement.

## The drawn design, and which artboard owns which surface

Paper file **"Murmur Ui"** (`01M353GQHX19G6Z7J57G3YEZC1`), page **"Desktop"** (`p-5-0`). Read values from the artboards with `get_jsx` / `get_computed_styles`, never from a screenshot.

| Artboard | id | Source of truth for |
|---|---|---|
| Library window | `UC-0` | The window: sidebar, lecture list, detail header, the key-result callout, the toolbar controls. |
| Note sections — Desktop | `11G-0` | **New since the spec, which does not describe it.** The note body: Outline, Definitions, Practice questions, Action items, and the generic labelled-record renderer (drawn as Diagrams). Tasks 11 and 12 take their numbers from here. |
| Home — detail pane | `13J-0` | **New since the spec, which does not describe it.** What fills the detail pane with nothing selected: the date eyebrow, the headline, "Still working", "Recent", the footer note. Tasks 3 and 13 take their numbers and their grouping from here. |

Every number in this plan is already transcribed from those artboards at 1x, so no task needs to re-read Paper to proceed. Re-read it only to check fidelity.

**The layout rule in `11G-0`, which is deliberate and easy to lose:** within a section, repeated rows share a **marker lane** — the outline's timestamp, the question's number, the action item's checkbox, the generic record's field label — so every row's body text starts on the same vertical line. Trailing values — an action item's due date, a progress percentage — sit in a **fixed-width slot that stays reserved when it is empty**, so they form a clean right-hand column instead of floating in from the text. Both artboards draw a row with an empty trailing slot on purpose (`11G-0`'s third action item, `13J-0`'s second working row). `gap` alone does not do this: the lane needs a width and `flexShrink: 0`, which in SwiftUI means `.frame(width:, alignment:)` on the lane view, applied whether or not it has content.

## Where the drawings and the data disagree

The spec collects six of these. The two new artboards add five more, and all eleven are resolved here so no implementer tries to build one of them twice.

| Drawn | Reality | Resolution |
|---|---|---|
| `HEARD UNCERTAINLY · 2 PLACES` footer (`UC-0`) | No structured uncertainty field on `CaptureDetail`. | **Cut.** Building it means a server schema, not a view. |
| `RECORDED ON THIS MAC` (`UC-0`) | No source field on `CaptureDetail`. `CaptureSource` is on the upload payload. | Clause dropped from the eyebrow. Task 2 pins the exact string. |
| `32 lectures` under the wordmark, and a count on `All lectures` (`UC-0`) | No endpoint returns it; summing `captureCount` omits unfiled captures; counting the loaded page is what `Folder`'s doc comment warns against. | Both dropped. A **folder** row keeps `folder.captureCount`, which the server computes. |
| Radian circle diagram (`UC-0`) | `diagrams` emits title, axes, curves, shift — words, no geometry. | Text, through the generic renderer, as `11G-0` draws it. |
| Flat `#F7F4F1` sidebar (`UC-0`) | `NavigationSplitView` sidebars are vibrant material. | Accepted. The trade buys native column dragging, keyboard navigation and VoiceOver. |
| Painted traffic lights (`UC-0`) | A real `NSWindow` draws its own. | Titlebar transparent, title hidden, `.fullSizeContentView` so the drawn top insets stay literal. |
| `TO DO` section heading (`11G-0`) | `SectionCatalogue` says `actionItems` → **"Action items"**, and the catalogue is kept word-for-word in step with the phone. | Heading comes from the catalogue, uppercased: `ACTION ITEMS`. The drawing loses, because two platforms disagreeing about a heading is worse than one wrong word. |
| A tickable checkbox on an action item (`11G-0`) | Nothing on `NoteSections.ActionItem` records completion, and v1 writes nothing. | The square is drawn as the row's **static marker** in the marker lane. A checkbox that cannot be ticked is a lie; a marker is not. |
| `ActionItem.owner` has nowhere to go (`11G-0`) | The field exists and carries content. | Drawn as a muted second line in the body column. Degradation over discarding: the trailing slot is the due date's, and dropping the owner would lose a lecture's content. |
| `62%` on a working row, and `Transcribing on this Mac` (`13J-0`) | No progress field and no source field on `CaptureSummary`. | The percentage is cut and its fixed-width trailing slot **stays reserved and empty** — which is what the artboard's own second row draws. `on this Mac` is dropped for the same reason as `RECORDED ON THIS MAC`. |
| `TUE · 09:05`, `Thu · 54m`, `Everything else from this week` (`UC-0`, `13J-0`) | `CaptureCardText.stamp` produces `TODAY`, `YESTERDAY`, `16 SEP`, `16 SEP 2025` — never a weekday name. Nothing here is week-scoped. | The existing stamp is used unchanged and the "from this week" clause is dropped. Teaching the Mac a weekday abbreviation would mean changing `CaptureCardText`, which the phone draws from, for a cosmetic difference on one screen. |

One more, and it is a disagreement inside the spec rather than with a drawing: piece 7 calls the accent-bordered **key-result callout** one of "the six typed cases", but `results` is not typed on `NoteSections` — it is a `SubjectSection` with fields `name`, `statement`, `conditions`. The six typed cases are `summary`, `keyPoints`, `outline`, `actionItems`, `definitions`, `examQuestions`. Resolved in Task 11: the callout is the renderer for the `results` key inside the generic path, one callout per record, eyebrow from `name` (falling back to `KEY RESULT`), body from `statement`, `conditions` as a muted line beneath. All three fields survive and the drawn treatment is kept.

## Human prerequisite — two font files, and not an agent's to fetch

`Resources/Fonts/` ends up holding five faces in Task 5, copied from `ios/MurmurNotes/Resources/Fonts/`: `Figtree-ExtraBold.ttf`, `Figtree-Black.ttf`, `Inter-Regular.ttf`, `Inter-Medium.ttf`, `Inter-SemiBold.ttf`.

The artboards also draw **Figtree 700** (the list pane heading) and **Figtree 600** (a lecture title). Neither face is in the repository — the iPhone app has the same gap and has never drawn those weights. So:

- Task 5's ramp maps both onto `Figtree-ExtraBold`, which is **heavier than drawn**, and `MurmurFontFace` carries a system-weight fallback so a missing file renders in San Francisco at a matching weight rather than crashing.
- Aariz drops `Figtree-SemiBold.ttf` and `Figtree-Bold.ttf` (SIL OFL, same family, same source as the two already committed) into `Resources/Fonts/` when he wants the drawn weights, and the two `case`s in `MurmurFontFace` are switched to them. Nothing else changes.

This is listed because it is the one thing in this plan an agent cannot finish, and because "the type is too heavy" is otherwise read as a bug in the ramp.

## File Structure

| File | Responsibility |
|---|---|
| `Sources/MurmurKit/Capture/CaptureDetail.swift` (modify) | One line in `CaptureSummary.init(from:)`: an unknown `CaptureType` costs the type, not the list. |
| `Sources/MurmurKit/Capture/CaptureCardText.swift` (modify) | `subtitle(for:)` — the one line under a lecture title. `eyebrow(folderName:stamp:durationSeconds:locale:)` — the line above a note title. |
| `Sources/MurmurKit/Capture/HomePaneText.swift` (new) | Every word and every grouping rule of the home pane: the date eyebrow, the headline, the subhead, which captures are "still working", which are "recent", a working row's line, the footer. |
| `Sources/MurmurKit/Sync/LibraryReading.swift` (new) | The read-only seam: `LibraryReading`, conformed by `MurmurAPIClient` with no new code. |
| `Resources/Fonts/` (new) | The five shipped typeface files and their licences. |
| `Resources/Info.plist` (modify) | `ATSApplicationFontsPath`, which is what registers them at launch. |
| `Scripts/bundle.sh` (modify) | Copies `Resources/Fonts` into `Murmur.app/Contents/Resources`. |
| `Sources/MurmurCore/UI/MurmurType.swift` (new) | The type ramp: `MurmurFontFace` (PostScript names + system fallback) and `MurmurTextStyle` with one named style per drawn element. |
| `Sources/MurmurCore/UI/MurmurPalette.swift` (new) | **The only file in `Sources/MurmurCore/UI/` allowed to contain a hex literal.** Every colour as a role, one shipped value. |
| `Sources/MurmurCore/UI/Library/LibraryModel.swift` (new, in `SOURCES`) | `Load`, `LibraryModel`, three independent load states, selection with cancellation, the sidebar rows, the list heading, transcript availability, regeneration. No SwiftUI. |
| `Sources/MurmurCore/UI/Library/LibraryActivation.swift` (new, in `SOURCES`) | `MurmurWindow`, `ActivationPolicy`, and the pure rule: accessory only when no Murmur window is open. No AppKit. |
| `Sources/MurmurCore/UI/Library/FolderSidebar.swift` (new) | The left pane: `All lectures` pinned, then folders, tint square, count. |
| `Sources/MurmurCore/UI/Library/LectureList.swift` (new) | The middle pane: heading, then one card per lecture — stamp, duration, title, subtitle. |
| `Sources/MurmurCore/UI/Library/NoteSectionViews.swift` (new) | One view per `NoteSections.Section`, the `results` callout, and the generic labelled-record renderer. Drawn from `11G-0`. |
| `Sources/MurmurCore/UI/Library/NoteDetailPane.swift` (new) | The right pane with a lecture selected: eyebrow, 42pt title, failure banner, note body or transcript. |
| `Sources/MurmurCore/UI/Library/HomePane.swift` (new) | The right pane with nothing selected. Drawn from `13J-0`. |
| `Sources/MurmurCore/UI/Library/LibraryWindow.swift` (new) | The `NavigationSplitView` root, the column widths, the toolbar group. |
| `Sources/MurmurCore/UI/WindowPresenter.swift` (modify) | A resizable variant that does not pin its content's frame, `setFrameAutosaveName`, an `NSWindowDelegate` close hook, `WindowPresenter.library`, and the activation-policy application. |
| `Sources/MurmurCore/UI/MenuBarView.swift` (modify) | `Lectures…` with `Cmd-L`, above `Settings…`. |
| `Sources/MurmurCore/Core/AppState.swift` (modify) | `libraryReader`, read live so a sign-out takes effect. |
| `Scripts/run-tests.sh` (modify) | Two lines in `SOURCES`. |
| `Tests/MurmurTests/MurmurAPIClientTests.swift` (modify) | The unknown-capture-type test, on raw JSON bytes, beside the other tolerance tests. |
| `Tests/MurmurTests/CaptureCardTextTests.swift` (modify) | `subtitle(for:)` and `eyebrow(...)`. |
| `Tests/MurmurTests/HomePaneTextTests.swift` (new) | The home pane's wording and grouping. |
| `Tests/MurmurTests/LibraryModelTests.swift` (new) | The ten model behaviours, against `FakeLibraryReader`. |
| `Tests/MurmurTests/LibraryActivationTests.swift` (new) | The stranded Dock icon, and Settings losing its Dock presence. |
| `Tests/MurmurTests/NoteSectionOrderTests.swift` (modify) | Reading-order parity, and an unknown key arriving as `.subject` with a derived heading. |

---

### Task 1: An unknown capture type must not empty the lecture list

**Files:**
- Modify: `Sources/MurmurKit/Capture/CaptureDetail.swift` — line 99, inside `CaptureSummary.init(from:)`
- Modify: `Tests/MurmurTests/MurmurAPIClientTests.swift` — append one test after `testASummaryOfAnUnexpectedShapeCostsTheLineAndNotTheList` (around line 356)

**Interfaces:**
- Consumes: nothing.
- Produces: no new names. `CaptureSummary.type` keeps its type `CaptureType` and now answers `.lecture` for a wire value this build has never heard of. `CaptureSummary.init(from:)` still throws when `type` is absent or is not a string.

Not in the spec, and it is the same bug class as the `subject` enum that would have emptied the folder list. `CaptureSummary.type` is decoded strictly, `listCaptures` decodes `[CaptureSummary]`, so **one unknown type string throws the array and the user's whole lecture list goes blank** — which is a worse outcome than the `Folder` case, because the library is the screen. The fix goes in `CaptureSummary.init(from:)`, which commit `99dc91a` already hand-wrote for exactly this family of reasons, and it follows the tolerant pattern `Folder.init(from:)` established.

**What it degrades to, and why that and not an `.unknown` case.** `.lecture`. `CaptureType` is also what `CapturePayload` *sends*, so an `.unknown` case would be a value a client could upload into an enum the database refuses — a decode fix that creates a write bug. `.lecture` costs nothing observable today: nothing in either app renders `type`, and a window whose whole purpose is reading lectures listing an unfamiliar capture as one loses no content and no column. The key being **absent** is still a throw, because a response without a `type` is a broken response rather than an old one — the same line `init(from:)` already draws between its seven strict fields and its three tolerant ones.

- [ ] **Step 1: Write the failing test**

Append to `Tests/MurmurTests/MurmurAPIClientTests.swift`, after `testASummaryOfAnUnexpectedShapeCostsTheLineAndNotTheList`:

```swift
    /// A capture type this build has never heard of costs that capture's *type* and nothing else.
    ///
    /// Pinned on the bytes, and on an array, because the array is the blast radius: `listCaptures`
    /// decodes `[CaptureSummary]`, so a strict `CaptureType` decode turns one unknown word on one
    /// capture into `unreadable capture list` — a blank library. This is the `Folder.subject` bug
    /// with the library on the line instead of the folder chips.
    ///
    /// `.lecture` rather than a new `.unknown` case: `CaptureType` is also what `CapturePayload`
    /// sends, and a case that exists on the way in is a case that can go out into an enum Postgres
    /// refuses.
    func testAnUnknownCaptureTypeCostsTheTypeAndNotTheList() async throws {
        let body = #"""
        {"items":[
          {"id":"cap_1","type":"seminar","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
           "durationSeconds":5400,"status":"ready","hasNotes":true},
          {"id":"cap_2","type":"meeting","title":"Standup","startedAt":"2026-08-17T09:00:00.000Z",
           "durationSeconds":600,"status":"ready","hasNotes":true}
        ]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        let items = try await client.listCaptures()

        // Both captures, in order — the unknown word is not allowed to take the known capture
        // with it, which is the whole assertion.
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.title, "Organic Chemistry")
        XCTAssertEqual(items.first?.type, .lecture)
        XCTAssertEqual(items.last?.type, .meeting)
    }

    /// The other half of the line: a response with no `type` at all is broken rather than old, and
    /// must still throw. Without this, the tolerance above would quietly accept any shape.
    func testACaptureWithNoTypeAtAllIsStillAFailedDecode() async throws {
        let body = #"""
        {"items":[
          {"id":"cap_1","title":"Organic Chemistry","startedAt":"2026-08-18T09:00:00.000Z",
           "durationSeconds":5400,"status":"ready","hasNotes":true}
        ]}
        """#.data(using: .utf8)!
        StubProtocol.handler = { _ in (200, body) }
        let client = MurmurAPIClient(baseURL: base, deviceKey: "mk_test", session: makeSession())

        do {
            _ = try await client.listCaptures()
            XCTFail("a capture with no type should not decode")
        } catch {
            XCTAssertEqual(error as? APIError, .rejected("unreadable capture list"))
        }
    }
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter MurmurAPIClientTests/testAnUnknownCaptureTypeCostsTheTypeAndNotTheList`
Expected: FAIL on the first assertion's line with `XCTAssertEqual failed` — no, it throws before it: the test fails with `error: ... APIError.rejected("unreadable capture list")` thrown out of `listCaptures`, reported as an unexpected thrown error from the test body. `testACaptureWithNoTypeAtAllIsStillAFailedDecode` passes already, which is correct — it is the regression guard, not the new behaviour.

- [ ] **Step 3: Make the type tolerant**

In `Sources/MurmurKit/Capture/CaptureDetail.swift`, replace the single line

```swift
        type = try container.decode(CaptureType.self, forKey: .type)
```

inside `CaptureSummary.init(from:)` with:

```swift
        // Tolerant, although it is not optional — which is exactly why it needs saying. `type`
        // mirrors the backend's closed `capture_type` enum, and a value added there after this
        // build shipped throws out of the synthesised `RawRepresentable` decode. `listCaptures`
        // decodes `[CaptureSummary]`, so that throw costs the **array**: one unknown word empties
        // the lecture list, which is `Folder.init(from:)`'s `subject` bug with a larger blast
        // radius and the library on the line.
        //
        // Degrades to `.lecture` rather than to a new `.unknown` case. `CaptureType` is also what
        // `CapturePayload` *sends*, so an `.unknown` case would be a value a client could upload
        // into an enum the database refuses — a decode fix that creates a write bug. Nothing in
        // either app renders `type`, so being wrong about it costs nothing on screen, and a
        // library for reading lectures listing an unfamiliar capture as a lecture loses no content.
        //
        // The *key* is still required. `try container.decode(String.self, ...)` and not
        // `decodeIfPresent`: a response with no type is a broken response rather than an old one,
        // which is the same line this initialiser already draws between its strict fields and its
        // three tolerant optionals.
        let rawType = try container.decode(String.self, forKey: .type)
        type = CaptureType(rawValue: rawType) ?? .lecture
```

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter MurmurAPIClientTests`
Expected: the whole suite in that file green, both new tests included.

- [ ] **Step 5: Run the other runner**

Run: `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: green. `CaptureDetail.swift` is MurmurKit, so the harness auto-discovers it — no `SOURCES` edit here.

- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurKit/Capture/CaptureDetail.swift Tests/MurmurTests/MurmurAPIClientTests.swift
git commit -m "fix(kit): an unknown capture type costs the type and not the lecture list" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 2: The two strings a row and a header are drawn from

**Files:**
- Modify: `Sources/MurmurKit/Capture/CaptureCardText.swift` — append both functions inside the `CaptureCardText` enum, after `footer(seconds:folderName:)` (around line 171)
- Modify: `Tests/MurmurTests/CaptureCardTextTests.swift` — append a `// MARK: - The line under a title` section

**Interfaces:**
- Consumes: `CaptureSummary` (`id`, `status`, `hasNotes`, `noteFailure`, `noteSummary`, `durationSeconds`), `CaptureBadge.of(_:queueNote:)`, `CaptureCardText.duration(seconds:)` — all existing.
- Produces:
  - `CaptureCardText.subtitle(for capture: CaptureSummary) -> String`
  - `CaptureCardText.eyebrow(folderName: String?, stamp: String, durationSeconds: Int, locale: Locale = .autoupdatingCurrent) -> String`

Both live in MurmurKit for the reason `CaptureCardText` exists at all: there is no iOS test target and `MurmurCore`'s views are not harness-compiled, so a `private var subtitle` inside a SwiftUI row is untested code that looks tested — and it is what stops the phone and the Mac from disagreeing about what a row with no summary says.

- [ ] **Step 1: Write the failing tests**

Append to `Tests/MurmurTests/CaptureCardTextTests.swift`:

```swift
    // MARK: - The line under a lecture title

    private static func capture(
        status: String, hasNotes: Bool, noteSummary: String? = nil, noteFailure: String? = nil
    ) -> CaptureSummary {
        CaptureSummary(
            id: "cap_1", type: .lecture, title: "Radians and the unit circle",
            startedAt: at(2026, 10, 17, 9, 5), durationSeconds: 5520,
            status: status, hasNotes: hasNotes, noteFailure: noteFailure,
            noteSummary: noteSummary, folderId: "f_math"
        )
    }

    /// The common case once a note exists: the note's own opening line, which arrived with the
    /// list and cost no second call.
    func testTheSummaryIsTheSubtitleWhenThereIsOne() {
        let subtitle = CaptureCardText.subtitle(for: Self.capture(
            status: "ready", hasNotes: true,
            noteSummary: "Arc length, the radian definition, and why 2π shows up everywhere."
        ))

        XCTAssertEqual(
            subtitle, "Arc length, the radian definition, and why 2π shows up everywhere."
        )
    }

    /// The common case for a lecture that finished a minute ago, and the line most rows draw
    /// first. **Nil is not a blank line** — a gap where a sentence is going to appear says
    /// nothing, where "Making notes…" says exactly what is happening.
    func testNoSummaryFallsBackToTheStatusWording() {
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(status: "generating", hasNotes: false)),
            "Making notes…"
        )
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(status: "transcribing", hasNotes: false)),
            "Transcribing"
        )
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(status: "transcript_only", hasNotes: false)),
            "Transcript only"
        )
    }

    /// A failed generation leads, because it is the only thing that changed. The row must not
    /// claim the capture is fine just because its status went back to `ready`.
    func testAFailureBeatsTheStatusInTheSubtitle() {
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(
                status: "ready", hasNotes: true,
                noteFailure: "Note generation did not succeed after several attempts."
            )),
            "New version failed"
        )
    }

    /// The server owns the status vocabulary. A word this build has never seen is shown verbatim
    /// rather than swallowed — a row with no sentence and no words is the one outcome that tells
    /// the reader nothing at all.
    func testAnUnrecognisedStatusWithNothingElseIsShownVerbatim() {
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(status: "archiving", hasNotes: false)),
            "archiving"
        )
    }

    /// Defensive, and cheap. The server promises nil rather than `""`, and if it ever breaks that
    /// promise the row must still say something.
    func testAnEmptySummaryIsTreatedAsNoSummary() {
        XCTAssertEqual(
            CaptureCardText.subtitle(for: Self.capture(
                status: "generating", hasNotes: false, noteSummary: ""
            )),
            "Making notes…"
        )
    }

    // MARK: - The line above a note title

    /// Folder, stamp, duration, upper case — and **no source clause**. The artboard drew
    /// `RECORDED ON THIS MAC`; `CaptureDetail` has `type` and no `source`, so the clause is
    /// dropped rather than guessed at. This test is where that stays dropped.
    func testTheEyebrowNamesTheFolderTheDayAndTheLength() {
        let eyebrow = CaptureCardText.eyebrow(
            folderName: "MATH 2010", stamp: "TODAY", durationSeconds: 5520, locale: Self.locale
        )

        XCTAssertEqual(eyebrow, "MATH 2010 · TODAY · 1H 32M")
    }

    /// Unfiled: the separator goes with the folder rather than leaving a leading `· `.
    func testTheEyebrowOfAnUnfiledLectureStartsAtTheDay() {
        XCTAssertEqual(
            CaptureCardText.eyebrow(
                folderName: nil, stamp: "16 SEP", durationSeconds: 3120, locale: Self.locale
            ),
            "16 SEP · 52 MIN"
        )
        // An empty name is the same situation as no name, and a server that sends one must not
        // produce a dangling separator.
        XCTAssertEqual(
            CaptureCardText.eyebrow(
                folderName: "", stamp: "16 SEP", durationSeconds: 3120, locale: Self.locale
            ),
            "16 SEP · 52 MIN"
        )
    }
```

`Self.at(...)` and `Self.locale` are the existing fixed-clock helpers at the foot of that file; `Self.capture(...)` is new and belongs with them.

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter CaptureCardTextTests`
Expected: FAIL to **build**, not to assert — `error: type 'CaptureCardText' has no member 'subtitle'` and `... has no member 'eyebrow'`. A build failure is the right failure here: the functions do not exist yet.

- [ ] **Step 3: Write `subtitle(for:)`**

Append inside `enum CaptureCardText`, after `footer(seconds:folderName:)`:

```swift
    /// The one line under a lecture title in the Mac library's list.
    ///
    /// **`noteSummary` first, because it arrived with the list.** It is the opening of the newest
    /// note's summary, clipped server-side, and one `listCaptures` fills every row with it. The
    /// other route to the same sentence is `NoteSections.summary` through `fetchCapture(id:)` —
    /// one call per row, nine round trips and nine transcripts to draw nine lines of text.
    ///
    /// **Nil is not a blank line.** Nil covers every "nothing to say" case the server has: a
    /// lecture recorded four minutes ago, a note whose template wrote no summary, a generation
    /// that failed. All three fall back to the words the badge already produces, so the row says
    /// *Making notes…* or *Transcript only* rather than leaving a gap where a sentence is about to
    /// appear. That also means a failure leads, because `CaptureBadge.of` puts it first — which is
    /// correct: after a failed regeneration the failure is the only thing that changed.
    ///
    /// The last resort is the raw `status`. The server owns that vocabulary and a word this build
    /// has never seen must not render as an empty row; see `CaptureBadge.of`'s `default` arm,
    /// which answers nil for an unknown status with no notes.
    ///
    /// Here rather than in the row for the reason this whole type is here: the iOS target is in no
    /// test runner and `MurmurCore`'s views are not harness-compiled, so this is the only place a
    /// test can reach it — and it is what stops the phone and the Mac from disagreeing about what
    /// a row with no summary says.
    public static func subtitle(for capture: CaptureSummary) -> String {
        if let summary = capture.noteSummary, !summary.isEmpty { return summary }
        return CaptureBadge.of(capture)?.label ?? capture.status
    }

    /// The tracked small-caps line above a note's 42pt title: `MATH 2010 · TODAY · 1H 32M`.
    ///
    /// **No source clause.** The artboard drew `RECORDED ON THIS MAC` as a fourth component and
    /// there is no field behind it: `CaptureDetail` carries `type`, and `CaptureSource` lives on
    /// the upload payload, not on anything the detail endpoint returns. Inventing it would be a
    /// guess presented as a fact about where a recording came from.
    ///
    /// `stamp` is passed in rather than computed, because computing it needs `now` and this
    /// function has no business reading the clock — see `stamp(for:now:style:)`, which is a
    /// parameter away from being untestable for the same reason.
    ///
    /// The separator travels with the folder name, so an unfiled lecture reads `TODAY · 1H 32M`
    /// and not `· TODAY · 1H 32M`. `locale` because `uppercased()` is a locale-sensitive operation
    /// and a no-op in scripts with no case.
    public static func eyebrow(
        folderName: String?,
        stamp: String,
        durationSeconds: Int,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        var parts: [String] = []
        if let folderName, !folderName.isEmpty { parts.append(folderName) }
        parts.append(stamp)
        parts.append(duration(seconds: durationSeconds))
        return parts.joined(separator: " · ").uppercased(with: locale)
    }
```

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter CaptureCardTextTests`
Expected: green, including the existing stamp and duration tests — which is spec test 12 discharged by **reusing** them rather than writing Mac copies.

- [ ] **Step 5: Run the other runner**

Run: `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: green. MurmurKit is auto-discovered.

- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurKit/Capture/CaptureCardText.swift Tests/MurmurTests/CaptureCardTextTests.swift
git commit -m "feat(kit): the words a lecture row and a note header are drawn from" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 3: `HomePaneText` — every word and every grouping rule of the home pane

**Files:**
- Create: `Sources/MurmurKit/Capture/HomePaneText.swift`
- Create: `Tests/MurmurTests/HomePaneTextTests.swift`

**Interfaces:**
- Consumes: `CaptureSummary`, `CaptureBadge.of(_:queueNote:)`, `CaptureBadge.Mark`, `CaptureCardText.duration(seconds:)` — all existing.
- Produces:
  - `HomePaneText.eyebrow(for now: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String`
  - `HomePaneText.isWorking(_ capture: CaptureSummary) -> Bool`
  - `HomePaneText.working(_ captures: [CaptureSummary]) -> [CaptureSummary]`
  - `HomePaneText.recent(_ captures: [CaptureSummary], limit: Int = 3) -> [CaptureSummary]`
  - `HomePaneText.headline(_ captures: [CaptureSummary]) -> String`
  - `HomePaneText.subhead(_ captures: [CaptureSummary]) -> String`
  - `HomePaneText.workingLine(for capture: CaptureSummary, folderName: String?) -> String`
  - `HomePaneText.footer: String`

This is the whole of artboard `13J-0` that is not drawing. **The spec does not describe that artboard at all** — it is the source of truth for this surface, and these are its words. It is in MurmurKit, not in the view, for the `CaptureCardText` reason: a headline assembled inside a SwiftUI `body` is a sentence with four branches that nothing checks.

"Still working" is defined as `CaptureBadge.of(capture)?.mark == .working` rather than as a list of status strings, deliberately — "the server is still working on this" already has one definition in this codebase and a second one here would drift the first time a status was added.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MurmurKit

/// The home pane's words: what fills the Mac library's detail pane with nothing selected.
///
/// Drawn in the Paper file as "Home — detail pane" (`13J-0`), which is newer than the design spec
/// and is the authority for this surface. The wording lives in MurmurKit rather than in the view
/// because a four-branch sentence assembled inside a SwiftUI `body` is a sentence nothing checks —
/// the same argument that moved `CaptureCardText` across the boundary.
///
/// Every clock here is fixed. `eyebrow` answers a question about today, and a test that read the
/// real clock would pass on the day it was written and fail at midnight.
final class HomePaneTextTests: XCTestCase {

    private static let locale = Locale(identifier: "en_GB")

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private static func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private static func capture(
        _ id: String, status: String, hasNotes: Bool, noteSummary: String? = nil,
        folderId: String? = "f_math"
    ) -> CaptureSummary {
        CaptureSummary(
            id: id, type: .lecture, title: "Lecture \(id)", startedAt: at(2026, 10, 17),
            durationSeconds: 5520, status: status, hasNotes: hasNotes,
            noteSummary: noteSummary, folderId: folderId
        )
    }

    // MARK: - The date eyebrow

    /// `FRIDAY · 17 OCTOBER`, as drawn. A template rather than a format string, so the field order
    /// and the month name come from the locale instead of being the British ones for ever.
    func testTheEyebrowNamesTheWeekdayAndTheDate() {
        XCTAssertEqual(
            HomePaneText.eyebrow(
                for: Self.at(2026, 10, 17), calendar: Self.calendar, locale: Self.locale
            ),
            "FRIDAY · 17 OCTOBER"
        )
    }

    // MARK: - Which captures are which

    /// "Still working" is whatever `CaptureBadge` already calls working. One definition, so a
    /// seventh status cannot be known to the badge and unknown to this pane.
    func testStillWorkingIsWhateverTheBadgeCallsWorking() {
        XCTAssertTrue(HomePaneText.isWorking(Self.capture("a", status: "transcribing", hasNotes: false)))
        XCTAssertTrue(HomePaneText.isWorking(Self.capture("b", status: "syncing", hasNotes: false)))
        XCTAssertTrue(HomePaneText.isWorking(Self.capture("c", status: "generating", hasNotes: false)))
        XCTAssertFalse(HomePaneText.isWorking(Self.capture("d", status: "ready", hasNotes: true)))
        XCTAssertFalse(HomePaneText.isWorking(Self.capture("e", status: "failed", hasNotes: false)))
        // Unknown status, nothing happening. Not working, and not an error either.
        XCTAssertFalse(HomePaneText.isWorking(Self.capture("f", status: "archiving", hasNotes: false)))
    }

    /// Recent is "everything else", newest first, three of them — and the order is the server's.
    /// Re-sorting here would be a second opinion about ordering, and the one the reader sees
    /// should be the one the server paginates by.
    func testRecentIsEverythingElseInTheOrderTheServerSentIt() {
        let captures = [
            Self.capture("1", status: "generating", hasNotes: false),
            Self.capture("2", status: "ready", hasNotes: true),
            Self.capture("3", status: "ready", hasNotes: true),
            Self.capture("4", status: "ready", hasNotes: true),
            Self.capture("5", status: "ready", hasNotes: true),
        ]

        XCTAssertEqual(HomePaneText.working(captures).map(\.id), ["1"])
        XCTAssertEqual(HomePaneText.recent(captures).map(\.id), ["2", "3", "4"])
    }

    // MARK: - The headline

    /// The drawn case, word for word.
    func testTwoLecturesStillBeingWrittenUp() {
        let captures = [
            Self.capture("1", status: "transcribing", hasNotes: false),
            Self.capture("2", status: "generating", hasNotes: false),
            Self.capture("3", status: "ready", hasNotes: true),
        ]

        XCTAssertEqual(HomePaneText.headline(captures), "Two lectures are still being written up.")
        XCTAssertEqual(HomePaneText.subhead(captures), "Everything else is ready to read.")
    }

    /// One is not "1 lectures", and it is not "1 lecture" either — the pane is a sentence.
    func testOneLectureIsSpelledAndSingular() {
        let captures = [
            Self.capture("1", status: "generating", hasNotes: false),
            Self.capture("2", status: "ready", hasNotes: true),
        ]

        XCTAssertEqual(HomePaneText.headline(captures), "One lecture is still being written up.")
    }

    /// Words run out. Ten is a number, and a number in a sentence is better than "Seventeen".
    func testPastNineTheCountIsADigit() {
        let captures = (1...12).map { Self.capture("\($0)", status: "generating", hasNotes: false) }

        XCTAssertEqual(HomePaneText.headline(captures), "12 lectures are still being written up.")
    }

    /// Nothing working, and something to read. The drawn subhead said "from this week"; nothing
    /// here is week-scoped, so the clause is dropped rather than asserted falsely.
    func testEverythingWrittenUp() {
        let captures = [Self.capture("1", status: "ready", hasNotes: true)]

        XCTAssertEqual(HomePaneText.headline(captures), "Everything is written up.")
        XCTAssertEqual(HomePaneText.subhead(captures), "Pick a lecture on the left to read it.")
    }

    /// An empty library is not "Everything is written up." — that reads as a claim about nothing.
    func testAnEmptyLibrarySaysSo() {
        XCTAssertEqual(HomePaneText.headline([]), "No lectures yet.")
        XCTAssertEqual(
            HomePaneText.subhead([]),
            "Record one on this Mac or on your phone and it will show up here."
        )
    }

    // MARK: - A working row's line

    /// Folder, then the badge's words. The artboard wrote `Transcribing on this Mac`; there is no
    /// source field on a `CaptureSummary`, so the clause goes and the vocabulary stays the badge's.
    func testAWorkingRowNamesItsFolderAndWhatIsHappening() {
        XCTAssertEqual(
            HomePaneText.workingLine(
                for: Self.capture("1", status: "transcribing", hasNotes: false),
                folderName: "MATH 2010"
            ),
            "MATH 2010 · Transcribing"
        )
    }

    /// Unfiled, and the separator goes with the folder rather than dangling.
    func testAnUnfiledWorkingRowIsJustTheStatus() {
        XCTAssertEqual(
            HomePaneText.workingLine(
                for: Self.capture("1", status: "generating", hasNotes: false, folderId: nil),
                folderName: nil
            ),
            "Making notes…"
        )
    }

    /// A capture that is working but whose badge has no words cannot leave the row empty.
    func testAWorkingRowWithNoBadgeWordsFallsBackToTheStatus() {
        // `isWorking` is false for this one, so the pane would not list it — but `workingLine` is
        // total anyway, because a half-total function is a crash waiting for a new status.
        XCTAssertEqual(
            HomePaneText.workingLine(
                for: Self.capture("1", status: "archiving", hasNotes: false), folderName: nil
            ),
            "archiving"
        )
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter HomePaneTextTests`
Expected: FAIL to build — `error: cannot find 'HomePaneText' in scope`.

- [ ] **Step 3: Write `HomePaneText`**

```swift
import Foundation

/// What the Mac library's detail pane says when no lecture is selected.
///
/// Drawn as "Home — detail pane" (`13J-0`) in the Paper file, which is **newer than the design
/// spec and is the authority for this surface** — the spec describes the three panes and does not
/// describe this one at all.
///
/// In MurmurKit rather than in the view for the reason `CaptureCardText` is: the headline has four
/// branches, a count that has to be spelled, and a singular, and all of that inside a SwiftUI
/// `body` is logic no runner compiles. Pure functions over `[CaptureSummary]` instead, which the
/// harness reaches.
///
/// Nothing here reads the clock or the list from anywhere — `now` and the captures are parameters,
/// which is what makes a sentence about today testable on any day.
public enum HomePaneText {

    // MARK: - The date eyebrow

    /// `FRIDAY · 17 OCTOBER`, in tracked small caps above the headline.
    ///
    /// Two templates and not one format string. `setLocalizedDateFormatFromTemplate` asks the
    /// locale which order the fields go in and which separator it uses; `"EEEE"` and `"d MMMM"`
    /// hardcode neither. The weekday and the date are formatted separately because the drawn
    /// separator is a middle dot, which no locale's combined pattern produces.
    ///
    /// Upper case is applied on top of whatever the locale produced, so it is a no-op in scripts
    /// that have no case.
    public static func eyebrow(
        for now: Date,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        func formatted(_ template: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            // From `calendar` and not from the formatter's default, which is the system's. In
            // production they are the same; the moment they are not, the weekday and the date get
            // computed against different clocks and the eyebrow names a Friday beside a Thursday's
            // date. `CaptureCardText.time(for:...)` has the same note for the same reason.
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter.string(from: now)
        }
        return "\(formatted("EEEE")) · \(formatted("dMMMM"))".uppercased(with: locale)
    }

    // MARK: - Which captures go in which group

    /// Whether the server is still working on this one.
    ///
    /// Asks `CaptureBadge` rather than matching status strings. "The server is still working on
    /// this" already has exactly one definition in this codebase, and a second list of strings
    /// here would drift the first time a status was added — the pane would keep a lecture in
    /// "Recent" while its row said "Transcribing".
    public static func isWorking(_ capture: CaptureSummary) -> Bool {
        CaptureBadge.of(capture)?.mark == .working
    }

    /// The "Still working" group, in the order the server sent them.
    public static func working(_ captures: [CaptureSummary]) -> [CaptureSummary] {
        captures.filter(isWorking)
    }

    /// The "Recent" group: everything else, at most `limit` of them.
    ///
    /// **Not re-sorted.** `listCaptures` returns newest first and the server does the ordering;
    /// two sources of truth about order eventually disagree, and the one the reader sees should be
    /// the one the server paginates by.
    public static func recent(
        _ captures: [CaptureSummary], limit: Int = 3
    ) -> [CaptureSummary] {
        Array(captures.filter { !isWorking($0) }.prefix(limit))
    }

    // MARK: - The headline and the line under it

    /// The large line at the top of the pane.
    ///
    /// Four cases, and the empty one is not a rounding of the others: "Everything is written up."
    /// over an empty library is a claim about nothing, and the reader's actual question is where
    /// lectures come from.
    public static func headline(_ captures: [CaptureSummary]) -> String {
        if captures.isEmpty { return "No lectures yet." }
        let count = working(captures).count
        switch count {
        case 0: return "Everything is written up."
        case 1: return "One lecture is still being written up."
        default: return "\(spelled(count)) lectures are still being written up."
        }
    }

    /// The muted line under the headline.
    ///
    /// The artboard's "Everything else from this week is ready to read." loses its clause: nothing
    /// in this window is week-scoped — `listCaptures` returns a page of a folder, not a week — and
    /// a sentence that asserts a filter the data does not have is worse than a shorter one.
    public static func subhead(_ captures: [CaptureSummary]) -> String {
        if captures.isEmpty {
            return "Record one on this Mac or on your phone and it will show up here."
        }
        return working(captures).isEmpty
            ? "Pick a lecture on the left to read it."
            : "Everything else is ready to read."
    }

    /// `Two`, up to nine; the digits after that.
    ///
    /// Words read as a sentence and digits read as a dashboard, which is why small counts are
    /// spelled — but "Seventeen lectures" is a word nobody scans, so the switch happens where
    /// English stops being short about it.
    private static func spelled(_ count: Int) -> String {
        switch count {
        case 2: return "Two"
        case 3: return "Three"
        case 4: return "Four"
        case 5: return "Five"
        case 6: return "Six"
        case 7: return "Seven"
        case 8: return "Eight"
        case 9: return "Nine"
        default: return String(count)
        }
    }

    // MARK: - A row in the "Still working" group

    /// `MATH 2010 · Transcribing` — the muted line under a working lecture's title.
    ///
    /// The artboard wrote `MATH 2010 · Transcribing on this Mac`. There is no source field on a
    /// `CaptureSummary`, so the clause is dropped for the same reason `RECORDED ON THIS MAC` is
    /// dropped from the note header — and the words come from `CaptureBadge` so this pane and the
    /// list cannot describe the same lecture differently.
    ///
    /// Total, including for a capture `isWorking` would reject: a function that is only defined on
    /// the inputs its one caller passes today is a crash waiting for a new status.
    public static func workingLine(
        for capture: CaptureSummary, folderName: String?
    ) -> String {
        let status = CaptureBadge.of(capture)?.label ?? capture.status
        guard let folderName, !folderName.isEmpty else { return status }
        return "\(folderName) · \(status)"
    }

    /// The line at the foot of the pane, above nothing.
    ///
    /// Static copy and deliberately so: it is the one place in the Mac app that says how a
    /// recording starts, and it is true of this build — the offer is the only way a class begins
    /// recording, and dictation is on the hotkey. Kept verbatim from the artboard.
    public static let footer =
        "Murmur offers to record when it hears a class start on this Mac. "
        + "Dictation is always on the hotkey."
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter HomePaneTextTests`
Expected: green, all twelve.

- [ ] **Step 5: Run the other runner**

Run: `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
Expected: green, and the registry count goes up by twelve. MurmurKit is auto-discovered, so there is no `SOURCES` edit — this is the last task for which that is true.

- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurKit/Capture/HomePaneText.swift Tests/MurmurTests/HomePaneTextTests.swift
git commit -m "feat(kit): the words the library says when no lecture is open" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 4: `LibraryReading` — the read-only seam the model is tested through

**Files:**
- Create: `Sources/MurmurKit/Sync/LibraryReading.swift`

**Interfaces:**
- Consumes: `Folder`, `FolderFilter`, `CaptureSummary`, `CaptureDetail`, `RegenerationRequest`, `MurmurAPIClient` — all existing, and the four method signatures are copied from `MurmurAPIClient` exactly.
- Produces: `protocol LibraryReading: Sendable` with
  - `func listFolders() async throws -> [Folder]`
  - `func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary]`
  - `func fetchCapture(id: String) async throws -> CaptureDetail`
  - `@discardableResult func regenerateNotes(captureId: String) async throws -> RegenerationRequest`
  - plus `extension MurmurAPIClient: LibraryReading {}`

**The spec is wrong about this and it is worth saying plainly.** Its Testing section says "The API client goes behind the existing `CaptureSyncing` seam so no test touches the network" — but `CaptureSyncing` declares `sync(_:)` and `updateCapture(id:_:)` and nothing else. It is the *write* seam, for the sync queue. None of the four calls this window makes are on it. So the seam has to be written, and this is it: a second, read-only protocol rather than four methods bolted onto `CaptureSyncing`, because a conformer of `CaptureSyncing` is a thing that uploads lectures and this window never uploads anything — `SyncQueue`'s three existing test doubles would each have to grow four methods they have no use for.

`MurmurAPIClient` needs no new code: the four methods already exist with these exact signatures, so the conformance is an empty extension. A default argument on `listCaptures(in:)` does not affect witness matching.

- [ ] **Step 1: Write the file**

There is no failing test for this step and inventing one would be theatre: a protocol with an empty conformance either compiles or does not, and Task 7's tests are what exercise it. The build is the check.

```swift
import Foundation

/// The reads a library screen makes, behind a protocol so its model's tests need no network.
///
/// **Not `CaptureSyncing`.** That is the *write* seam — `sync` and `updateCapture`, the two calls
/// `SyncQueue` owns — and a conformer of it is a thing that uploads lectures. Nothing on this
/// protocol writes a byte, and bolting these four onto that one would make `SyncQueue`'s three
/// existing test doubles implement four methods they have no use for.
///
/// Split along the same line `CaptureSyncing` itself was drawn on, and for the same reason given
/// there: the seam exists so that the assertions which matter can be made without a server, and a
/// protocol wide enough to cover both directions is a protocol every double has to lie about.
///
/// **Deliberately no default implementations.** A default would let a double silently answer
/// "here are no folders" without having been asked, and "which call did the model make, with which
/// filter" is the assertion this seam exists for — see `LibraryModelTests`.
///
/// `MurmurAPIClient` conforms with no new code: every signature below is copied from it.
public protocol LibraryReading: Sendable {

    /// The sidebar. `Folder` carries `name`, `displayTint` and the server-computed `captureCount`.
    func listFolders() async throws -> [Folder]

    /// The middle pane. The filter carries the absent-versus-null rule in
    /// `FolderFilter.queryValue`, which is the only thing that knows "everything" means omitting
    /// the parameter rather than sending it empty — `?folderId=` is `400 invalid_folder_id`.
    func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary]

    /// The right pane: notes, transcript and bookmarks in one response, so the Transcript control
    /// has real data behind it rather than a second round trip.
    func fetchCapture(id: String) async throws -> CaptureDetail

    /// The Regenerate button. The answer's `alreadyRunning` is what stops the window claiming
    /// credit for a job it did not queue.
    @discardableResult
    func regenerateNotes(captureId: String) async throws -> RegenerationRequest
}

/// Already satisfied, in full, by the client the Mac has linked since the meeting-capture work.
///
/// An empty extension is the whole point of this task: **no endpoint, no request, no new network
/// code**. If implementing this window ever appears to need a server change, something has gone
/// wrong — read the spec's "Why this is a small job" again.
extension MurmurAPIClient: LibraryReading {}
```

- [ ] **Step 2: Verify it compiles against the real client**

Run: `swift build`
Expected: clean. A failure here means a signature drifted from `MurmurAPIClient` — fix the protocol to match the client, never the client to match the protocol.

- [ ] **Step 3: Run both runners**

```bash
swift test
MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
```
Expected: both green at the existing count. Nothing new is tested yet, which is correct — this task adds a seam, not a behaviour.

- [ ] **Step 4: Commit**

```bash
git add Sources/MurmurKit/Sync/LibraryReading.swift
git commit -m "feat(kit): a read-only seam so a library model can be tested without a server" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 5: The two typefaces, in the Mac bundle, and the ramp that names them

**Files:**
- Create: `Resources/Fonts/` — five `.ttf` files and two licence files, copied from `ios/MurmurNotes/Resources/Fonts/`
- Modify: `Resources/Info.plist` — add `ATSApplicationFontsPath`, after `NSPrincipalClass`
- Modify: `Scripts/bundle.sh` — one `cp -R`, after the `.icns` copy (around line 68)
- Create: `Sources/MurmurCore/UI/MurmurType.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `enum MurmurFontFace: String` with cases `displayExtraBold`, `displayBlack`, `textRegular`, `textMedium`, `textSemiBold`, the aliases `displayBold` / `displaySemiBold`, and `func font(size: CGFloat) -> Font`
  - `struct MurmurTextStyle` with `face`, `size`, `lineHeight`, `tracking`, `monospacedDigits`, `font`, `lineSpacing`
  - `extension MurmurType` holding one `static let` per drawn element — the names later tasks use are listed in Step 4
  - `extension View { func murmurText(_ style: MurmurTextStyle) -> some View }`
  - `MurmurType.auditOnce()`

**Machine-tested: nothing.** A typeface either loads in a real, signed bundle or it does not, and neither runner builds one. This task is eyes-on, and `auditOnce()` exists so the eyes have something to read in the log rather than guessing whether San Francisco is a fallback or a choice. Manual checks 1 and 2.

The ramp is a file of its own rather than modifiers written at each call site, for the palette's reason inverted: a `.font(.custom("Figtree-ExtraBold", fixedSize: 42))` inside a view is a size no design change can reach, and the artboards specify a line height and a tracking for every one of them.

- [ ] **Step 1: Copy the faces and their licences**

```bash
mkdir -p Resources/Fonts
cp ios/MurmurNotes/Resources/Fonts/Figtree-ExtraBold.ttf \
   ios/MurmurNotes/Resources/Fonts/Figtree-Black.ttf \
   ios/MurmurNotes/Resources/Fonts/Inter-Regular.ttf \
   ios/MurmurNotes/Resources/Fonts/Inter-Medium.ttf \
   ios/MurmurNotes/Resources/Fonts/Inter-SemiBold.ttf \
   ios/MurmurNotes/Resources/Fonts/OFL-Figtree.txt \
   Resources/Fonts/
ls -1 ios/MurmurNotes/Resources/Fonts/
```

Copy every licence file that listing shows — both families are SIL OFL and the licence has to travel with the binary. Then confirm the PostScript names rather than trusting the filenames, which is the step the iOS ramp's comment says is how a font silently fails to load:

```bash
for f in Resources/Fonts/*.ttf; do
  printf '%s -> ' "$f"
  python3 -c "import sys;from fontTools.ttLib import TTFont;print(TTFont(sys.argv[1])['name'].getDebugName(6))" "$f" \
    2>/dev/null || mdls -name kMDItemFSName "$f"
done
```

If `fontTools` is not installed, read the names out with CoreText instead — `Scripts/make-icon.swift` is the precedent for a throwaway Swift script — or open the files in Font Book and read the PostScript name field. **Whatever the five names turn out to be is what goes in `MurmurFontFace`'s raw values**; the list in Step 4 is what the iOS ramp already declares and is the expected answer, not an assumption to skip the check for.

- [ ] **Step 2: Register them in the bundle**

In `Resources/Info.plist`, after the `NSPrincipalClass` pair:

```xml
	<!-- Registers everything in Contents/Resources/Fonts at launch, which is the macOS
	     equivalent of iOS's UIAppFonts. Load-bearing for the Library window and nothing else:
	     the menu bar, the HUD and Settings are system-font screens. Without it the window draws
	     in San Francisco and looks subtly wrong rather than broken, which is why
	     MurmurType.auditOnce() logs the missing faces by name. -->
	<key>ATSApplicationFontsPath</key>
	<string>Fonts</string>
```

In `Scripts/bundle.sh`, after the block that copies `build/${APP_NAME}.icns`:

```bash
# The two typefaces the Library window is drawn in, registered at launch by
# ATSApplicationFontsPath in Info.plist. Copied by hand rather than through SwiftPM resources
# because build.sh has a raw-swiftc fallback that produces no .bundle at all — a font that only
# exists on the SwiftPM path is a window that renders in San Francisco on the other one.
if [[ -d Resources/Fonts ]]; then
  echo "    fonts: $(ls -1 Resources/Fonts/*.ttf | wc -l | tr -d ' ') faces"
  cp -R Resources/Fonts "${APP}/Contents/Resources/"
fi
```

- [ ] **Step 3: Verify the bundle carries them**

```bash
Scripts/bundle.sh debug
ls build/Murmur.app/Contents/Resources/Fonts/
```
Expected: the five `.ttf` files and the licences. If `bundle.sh` fails for an unrelated reason (a toolchain problem, not this change), say so and stop — do not work around it.

- [ ] **Step 4: Write the ramp**

`Sources/MurmurCore/UI/MurmurType.swift`:

```swift
import AppKit
import SwiftUI

/// The two typefaces the Library window draws in, and what happens when they are not there.
///
/// Figtree for display, Inter for everything else — both SIL OFL, both shipped under
/// `Resources/Fonts` and registered at launch by `ATSApplicationFontsPath` in `Info.plist`. Static
/// instances rather than variable fonts: `NSFont(name:size:)` selects a face by PostScript name,
/// and a variable font's named instances are not reachable that way without a `CTFontDescriptor`
/// and a variation-axis dictionary.
///
/// The raw values are the names the shipped files actually declare, read out of the files rather
/// than guessed from the filenames — the two differ often enough (`Inter-Regular` against
/// `Inter_18pt-Regular`; Figtree's 800 is `ExtraBold`, not `Extrabold`) that guessing is how a
/// font silently fails to load. This mirrors `ios/MurmurNotes/Design/MurmurTypography.swift`,
/// which cannot be shared: MurmurKit may not import SwiftUI, and that file imports UIKit.
enum MurmurFontFace: String {

    /// Figtree 800. The wordmark, the 42pt note title.
    case displayExtraBold = "Figtree-ExtraBold"
    /// Figtree 900. Not drawn on this window; carried so the family is complete in one place.
    case displayBlack = "Figtree-Black"

    case textRegular = "Inter-Regular"
    case textMedium = "Inter-Medium"
    case textSemiBold = "Inter-SemiBold"

    /// The artboards draw Figtree **700** for the list pane heading and the home headline.
    ///
    /// That face is not in this repository and never has been — the iPhone app ships two Figtree
    /// weights and has never drawn a third. `ExtraBold` is the nearest shipped weight and is
    /// **heavier than drawn**. When `Figtree-Bold.ttf` lands in `Resources/Fonts`, change this one
    /// line; nothing else refers to the file.
    static let displayBold = MurmurFontFace.displayExtraBold

    /// The artboards draw Figtree **600** for a lecture title in the list. Same situation, same
    /// one-line fix, awaiting `Figtree-SemiBold.ttf`.
    static let displaySemiBold = MurmurFontFace.displayExtraBold

    /// What to draw in when the file is missing, matched by weight.
    ///
    /// Not a `!`. A missing resource must render the window in San Francisco at a comparable
    /// weight — a different typeface at the same hierarchy — rather than crash the one screen the
    /// user opened. `auditOnce()` is what makes that state visible instead of merely survivable.
    private var systemFallback: Font.Weight {
        switch self {
        case .displayBlack: return .black
        case .displayExtraBold: return .heavy
        case .textRegular: return .regular
        case .textMedium: return .medium
        case .textSemiBold: return .semibold
        }
    }

    /// Whether this face actually registered. Asked by `font(size:)` and by `auditOnce()`.
    ///
    /// `NSFont(name:size:)` answers nil for a name nothing registered, which is the only reliable
    /// test available: `Font.custom` does not — it falls back to the *system* font at the *default*
    /// weight and reports nothing, so a missing Figtree would silently flatten the hierarchy
    /// instead of keeping it in another typeface.
    var isAvailable: Bool { NSFont(name: rawValue, size: 12) != nil }

    /// The face at a literal point size. No Dynamic Type scaling: this is a desktop window with a
    /// real titlebar, and the artboard's sizes are the sizes.
    func font(size: CGFloat) -> Font {
        isAvailable ? .custom(rawValue, fixedSize: size) : .system(size: size, weight: systemFallback)
    }
}

/// One drawn text element: a face, a size, the line height the artboard specifies, and tracking.
///
/// A value rather than a `Font`, because a `Font` cannot carry the other three. Line height and
/// tracking are applied by `murmurText(_:)` below, so a view that sets the font and forgets the
/// leading is not a shape this ramp can take.
struct MurmurTextStyle {
    let face: MurmurFontFace
    let size: CGFloat
    /// As the artboard specifies it, in points.
    let lineHeight: CGFloat
    /// As the artboard specifies it, in **em**. Converted to points on application, because
    /// SwiftUI's `tracking` is absolute and the artboard's is relative.
    let tracking: CGFloat
    /// Tabular figures. On for anything that forms a column or changes in place — timestamps,
    /// durations, due dates, question numbers — because Inter's digits advance between 31.5 and
    /// 49.9 points at their default settings and a proportional column is not a column.
    let monospacedDigits: Bool

    init(
        _ face: MurmurFontFace, size: CGFloat, lineHeight: CGFloat,
        tracking: CGFloat = 0, monospacedDigits: Bool = false
    ) {
        self.face = face
        self.size = size
        self.lineHeight = lineHeight
        self.tracking = tracking
        self.monospacedDigits = monospacedDigits
    }

    var font: Font {
        let base = face.font(size: size)
        return monospacedDigits ? base.monospacedDigit() : base
    }

    /// What to pass to `lineSpacing`, derived rather than guessed.
    ///
    /// SwiftUI has no exact line-height setting for `Text`: `lineSpacing` is leading **added to**
    /// the font's own, so handing it `lineHeight - size` overshoots by the font's natural leading —
    /// at 17/29 that is 12 points asked for where 8.6 was wanted, and every paragraph on the note
    /// pane reads too airy. So the font's real line height is measured with CoreText and
    /// subtracted. The `* 1.2` branch is only reached when the face is missing, where the type is
    /// already wrong in a more visible way.
    var lineSpacing: CGFloat {
        guard let measured = NSFont(name: face.rawValue, size: size) else {
            return max(0, lineHeight - size * 1.2)
        }
        let natural = measured.ascender - measured.descender + measured.leading
        return max(0, lineHeight - natural)
    }
}

extension View {
    /// Apply a drawn text style: face, size, tracking and leading in one modifier.
    func murmurText(_ style: MurmurTextStyle) -> some View {
        self.font(style.font)
            .tracking(style.tracking * style.size)
            .lineSpacing(style.lineSpacing)
    }
}

/// Every text element the Library window draws, named for what it is rather than how big it is.
///
/// Transcribed from the Paper file: the window from "Library window" (`UC-0`), the note body from
/// "Note sections — Desktop" (`11G-0`), the home pane from "Home — detail pane" (`13J-0`). The
/// three artboards agree on the ramp; where a size appears twice it is one entry here.
enum MurmurType {

    // MARK: - The window chrome

    /// `Murmur`, in the sidebar. Figtree 800, 27/34, -0.03em.
    static let wordmark = MurmurTextStyle(.displayExtraBold, size: 27, lineHeight: 34, tracking: -0.03)
    /// A sidebar row's name, unselected. Inter 500, 14/18.
    static let rowLabel = MurmurTextStyle(.textMedium, size: 14, lineHeight: 18)
    /// A sidebar row's name, selected. Inter 600, 14/18.
    static let rowLabelSelected = MurmurTextStyle(.textSemiBold, size: 14, lineHeight: 18)
    /// A folder's capture count, and the list pane's `9 lectures`. Inter 400, 13/16.
    static let rowCount = MurmurTextStyle(.textRegular, size: 13, lineHeight: 16, monospacedDigits: true)
    /// The list pane's heading. Figtree 700 (see `displayBold`), 21/26, -0.02em.
    static let listHeading = MurmurTextStyle(.displayBold, size: 21, lineHeight: 26, tracking: -0.02)
    /// A toolbar control's label. Inter 500, 13/16.
    static let button = MurmurTextStyle(.textMedium, size: 13, lineHeight: 16)

    // MARK: - A lecture card in the list

    /// `TODAY · 09:05`. Inter 600, 12/16, +0.06em, upper case at the call site.
    static let stamp = MurmurTextStyle(.textSemiBold, size: 12, lineHeight: 16, tracking: 0.06, monospacedDigits: true)
    /// `1h 32m`, right-aligned beside the stamp. Inter 500, 12/16.
    static let cardDuration = MurmurTextStyle(.textMedium, size: 12, lineHeight: 16, monospacedDigits: true)
    /// A lecture's title in the list. Figtree 600 (see `displaySemiBold`), 17/23, -0.01em.
    static let lectureTitle = MurmurTextStyle(.displaySemiBold, size: 17, lineHeight: 23, tracking: -0.01)
    /// The one line under it — the note's opening, or its status. Inter 400, 13/19.
    static let cardSubtitle = MurmurTextStyle(.textRegular, size: 13, lineHeight: 19)

    // MARK: - The note header and body

    /// `MATH 2010 · TODAY · 1H 32M`, and every section eyebrow. Inter 600, 12/16, +0.07em.
    static let eyebrow = MurmurTextStyle(.textSemiBold, size: 12, lineHeight: 16, tracking: 0.07)
    /// The note's title. Figtree 800, 42/47, -0.035em.
    static let noteTitle = MurmurTextStyle(.displayExtraBold, size: 42, lineHeight: 47, tracking: -0.035)
    /// The summary, and the transcript. Inter 400, 17/29.
    static let noteBody = MurmurTextStyle(.textRegular, size: 17, lineHeight: 29)
    /// A key result's statement, in the callout. Inter 500, 21/30.
    static let calloutStatement = MurmurTextStyle(.textMedium, size: 21, lineHeight: 30)
    /// An outline heading, a definition's term, a generic record's first line, a diagram's title.
    /// Inter 600, 17/26.
    static let itemTitle = MurmurTextStyle(.textSemiBold, size: 17, lineHeight: 26)
    /// A practice question. Inter 500, 17/26.
    static let questionText = MurmurTextStyle(.textMedium, size: 17, lineHeight: 26)
    /// Body text inside a section — outline points, definitions, action items. Inter 400, 16/27.
    static let itemBody = MurmurTextStyle(.textRegular, size: 16, lineHeight: 27)
    /// A generic record's field value, which sits on a slightly tighter line than `itemBody`
    /// because it shares a lane with a label. Inter 400, 16/26.
    static let fieldValue = MurmurTextStyle(.textRegular, size: 16, lineHeight: 26)
    /// A field label in the marker lane — `AXES`, `CURVES`. Inter 600, 12/26, +0.04em.
    static let fieldLabel = MurmurTextStyle(.textSemiBold, size: 12, lineHeight: 26, tracking: 0.04)
    /// An outline item's timestamp in the marker lane. Inter 500, 13/26, tabular.
    static let marker = MurmurTextStyle(.textMedium, size: 13, lineHeight: 26, monospacedDigits: true)
    /// A practice question's number in the marker lane, drawn in `accent`. Inter 600, 13/26.
    static let markerNumber = MurmurTextStyle(.textSemiBold, size: 13, lineHeight: 26, monospacedDigits: true)
    /// A trailing value in the reserved slot — an action item's due date. Inter 500, 13/27, tabular.
    static let trailingValue = MurmurTextStyle(.textMedium, size: 13, lineHeight: 27, monospacedDigits: true)

    // MARK: - The home pane

    /// `FRIDAY · 17 OCTOBER`. Inter 600, 12/16, +0.09em — looser than `eyebrow`, as drawn.
    static let homeEyebrow = MurmurTextStyle(.textSemiBold, size: 12, lineHeight: 16, tracking: 0.09)
    /// The headline. Figtree 700 (see `displayBold`), 40/48, -0.02em.
    static let homeHeadline = MurmurTextStyle(.displayBold, size: 40, lineHeight: 48, tracking: -0.02)
    /// The line under it. Inter 400, 17/28.
    static let homeSubhead = MurmurTextStyle(.textRegular, size: 17, lineHeight: 28)
    /// A working row's title. Inter 600, 16/24.
    static let homeWorkingTitle = MurmurTextStyle(.textSemiBold, size: 16, lineHeight: 24)
    /// A working row's `MATH 2010 · Transcribing`. Inter 400, 13/20.
    static let homeWorkingDetail = MurmurTextStyle(.textRegular, size: 13, lineHeight: 20)
    /// A recent row's title. Inter 600, 17/26.
    static let homeRecentTitle = MurmurTextStyle(.textSemiBold, size: 17, lineHeight: 26)
    /// A recent row's summary. Inter 400, 15/24.
    static let homeRecentSummary = MurmurTextStyle(.textRegular, size: 15, lineHeight: 24)
    /// A recent row's trailing `Today · 1h 32m`. Inter 500, 13/26, tabular.
    static let homeRecentTrailing = MurmurTextStyle(.textMedium, size: 13, lineHeight: 26, monospacedDigits: true)
    /// The note at the foot of the pane. Inter 400, 14/23.
    static let homeFooter = MurmurTextStyle(.textRegular, size: 14, lineHeight: 23)

    // MARK: - Saying so when a face did not load

    /// Log any face that failed to register, once per launch.
    ///
    /// Called from `WindowPresenter.library.show()` — the only place these fonts are drawn, and
    /// therefore the only place the answer matters. Without it a missing file is a window that
    /// looks *slightly* wrong, which is the hardest kind of wrong to notice and the hardest to
    /// attribute: `Font.custom` reports nothing at all when it falls back.
    static func auditOnce() {
        guard !hasAudited else { return }
        hasAudited = true
        let missing = [
            MurmurFontFace.displayExtraBold, .displayBlack, .textRegular, .textMedium, .textSemiBold,
        ].filter { !$0.isAvailable }
        if missing.isEmpty {
            murmurLog(.info, Log.ui, "ui", "library fonts registered")
        } else {
            murmurLog(.error, Log.ui, "ui",
                      "library fonts missing: \(missing.map(\.rawValue).joined(separator: ", ")) — "
                      + "check Resources/Fonts and ATSApplicationFontsPath")
        }
    }

    nonisolated(unsafe) private static var hasAudited = false
}
```

`murmurLog` and `Log.ui` are MurmurKit's, already used throughout `MurmurCore/UI`. `nonisolated(unsafe)` on the flag because `auditOnce()` is only ever called from the main actor and a lock for a launch-time log line is noise — if a future caller is off the main actor, give it a `@MainActor` instead.

- [ ] **Step 5: Verify it compiles**

Run: `swift test`
Expected: green at the existing count. This file is not in `SOURCES` and must not be — it imports AppKit and SwiftUI and has nothing a harness test could ask. `swift test` type-checks it because `MurmurTests` depends on the `MurmurCore` target, and that is the only check this task gets from a runner.

- [ ] **Step 6: Commit**

```bash
git add Resources/Fonts Resources/Info.plist Scripts/bundle.sh Sources/MurmurCore/UI/MurmurType.swift
git commit -m "build(mac): ship Figtree and Inter, and name every size the window draws" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 6: `MurmurPalette` for the Mac

**Files:**
- Create: `Sources/MurmurCore/UI/MurmurPalette.swift`

**Interfaces:**
- Consumes: `FolderTint` (MurmurKit).
- Produces: `struct MurmurPalette` with the stored roles `paper`, `paperRaised`, `paperSunken`, `inkDark`, `inkDarkMuted`, `hairlineLight`, `ground`, `groundRaised`, `groundSunken`, `ink`, `inkMuted`, `hairline`, `accent`, `accentPressed`, `accentInk`, `recording`, `rowSelected`, `bodyInk`, `bodyInkSecondary`, `sage`, `tan`, `clay`, `slate`, `moss`, `rose`, `folderNone`; the methods `fill(for:)` and `dot(for:)`; and the single shipped value `MurmurPalette.warm`.

**It is a second copy of the iOS palette, deliberately, and that needs saying out loud.** MurmurKit may not import SwiftUI, so `Color` cannot live there, and the macOS design already settled that views are written natively per platform. What the two palettes share is not code — it is the token list in the Paper file, which is the authority both are transcribed from.

Three colours in `UC-0` and `11G-0` are not tokens: the selected sidebar row `#EAE3DB`, note body text `#3D3832`, and secondary body text `#5C554E`. Each becomes a named role — `rowSelected`, `bodyInk`, `bodyInkSecondary` — rather than three hex literals scattered through the views. A colour the palette cannot reach is a colour no future theme can reach.

**Machine-tested: nothing.** Eyes-on, plus the grep in Task 15 that proves no other view file carries a literal. The iOS file's own honesty note applies: Swift cannot ban `Color.red` in one file and allow it in another, so the guard is `Color(hex:)` being `fileprivate` here plus `rg '#[0-9A-Fa-f]{6}' Sources/MurmurCore/UI/` returning only this file.

- [ ] **Step 1: Write the palette**

```swift
import SwiftUI
import MurmurKit

/// Every colour the Library window is allowed to draw, as one value.
///
/// **This file is the only place in `Sources/MurmurCore/UI/` where a colour literal may appear.**
/// Not a style preference — it is what makes a second theme a value rather than a rewrite. A
/// single `Color.red` or `#hex` written inside a view is a colour no theme can reach, and it is
/// invisible until somebody switches themes and finds one row still beige.
///
/// The guard is greppable rather than compiler-enforced, and that is the honest position: Swift
/// has no way to ban `Color.red` in one file and allow it in another. What it has is `Color(hex:)`
/// being `fileprivate` here, so the *ergonomic* way to write a colour does not exist anywhere
/// else, and `rg '#[0-9A-Fa-f]{6}' Sources/MurmurCore/UI/` matching only this file.
///
/// ### Why this is a second copy of the iPhone's palette
///
/// `MurmurKit` may not import SwiftUI — see `Package.swift` — so `Color` cannot live in the shared
/// target, and the macOS design settled that views are written natively per platform. What the
/// two palettes share is **not code**: it is the token list in the Paper file "Murmur Ui", which
/// is the authority both are transcribed from. `ios/MurmurNotes/Design/MurmurPalette.swift` is the
/// other transcription; neither is derived from the other, and a token changing means editing
/// both, which is the cost of the purity rule and is cheaper than it sounds — these are the first
/// colours `Sources/MurmurCore/UI/` has ever contained.
///
/// ### Roles, not hues
///
/// The stored properties name what a colour *does* ("the surface a card sits on"), not what it
/// looks like ("warm charcoal"). A theme that is blue still has a `ground`. The six folder tints
/// keep their colour names because those six are a set the user chooses between rather than a role
/// anything plays.
struct MurmurPalette: Equatable {

    // MARK: - The light surface this window sits on

    let paper: Color
    /// Lifted off `paper` — the sidebar's intended fill, a selected lecture card, a practice
    /// question's answer block, a diagram card, a toolbar control.
    let paperRaised: Color
    /// Pressed into `paper`. Not drawn on this window; carried for the reason given below.
    let paperSunken: Color

    /// Primary text on a light surface. Titles, terms, headings.
    let inkDark: Color
    /// Secondary text on `paper` — eyebrows, stamps, counts, durations, field labels.
    let inkDarkMuted: Color
    /// Separators: the pane edges, the rule under a definition, the rule above the home footer.
    /// A hairline is decoration. Nothing that has to be *identified* may be drawn in it alone.
    let hairlineLight: Color

    // MARK: - The dark surface, carried and unused

    // The window is light-surface only in v1. These ship anyway, for exactly the reason the iOS
    // palette carried the light family before the note screen existed: a second theme written in
    // between would otherwise be missing precisely these properties, and the omission would only
    // surface on the day somebody tried to write one.

    let ground: Color
    let groundRaised: Color
    let groundSunken: Color
    let ink: Color
    let inkMuted: Color
    let hairline: Color

    // MARK: - Action

    /// The one saturated colour: the callout's left border, a question number, the home pane's
    /// footer dot.
    let accent: Color
    let accentPressed: Color
    /// Text and glyphs on top of `accent`.
    let accentInk: Color
    /// Live recording, and a lecture the Mac is still transcribing. Distinct from `accent` so
    /// "armed" and "running" are not the same colour.
    let recording: Color

    // MARK: - The three roles the artboard drew outside the token set

    /// The selected sidebar row, `#EAE3DB` as drawn.
    ///
    /// Close to `paperSunken` and not equal to it, and a named role rather than a literal in
    /// `FolderSidebar` because selection is a thing a theme has an opinion about. Under
    /// `NavigationSplitView`'s own selection this may well go unused on the shipped window — it is
    /// kept because the artboard specifies it and because the sidebar's material is the one
    /// deviation this design accepted, so the drawn value has to be reachable to compare against.
    let rowSelected: Color

    /// Note body text, `#3D3832` as drawn.
    ///
    /// `inkDark` held back would be close but is not equal, and "close" is how a design file and a
    /// build quietly diverge. Long-form reading text is its own role: it is the only text in this
    /// product measured in paragraphs, and a theme may well want it softer than a title without
    /// softening the title.
    let bodyInk: Color

    /// Secondary body text, `#5C554E` as drawn — a practice question's answer, a recent lecture's
    /// summary, the subhead under the home headline.
    ///
    /// Between `bodyInk` and `inkDarkMuted`, and distinct from both: `inkDarkMuted` is for
    /// twelve-point eyebrows and would be too light under sixteen-point prose.
    let bodyInkSecondary: Color

    // MARK: - Folder tints

    // Muted on purpose. The point of these is to group lectures at a glance, not to label them.

    let sage: Color
    let tan: Color
    let clay: Color
    let slate: Color
    let moss: Color
    let rose: Color
    /// Unfiled. A dark neutral rather than a seventh tint, because "no folder" is an absence.
    let folderNone: Color

    // MARK: - Reading a tint

    /// The colour for a folder tint.
    ///
    /// A `switch` over stored properties rather than a `[FolderTint: Color]` dictionary, and the
    /// difference matters the day a seventh tint is added: the switch fails to compile in every
    /// palette that has not been updated, while the dictionary compiles, returns nil, and the call
    /// site gets whatever the `??` said.
    func fill(for tint: FolderTint) -> Color {
        switch tint {
        case .sage: return sage
        case .tan: return tan
        case .clay: return clay
        case .slate: return slate
        case .moss: return moss
        case .rose: return rose
        case .none: return folderNone
        }
    }

    /// The 9×9 square beside a sidebar row, and the 6pt dot on a lecture card.
    ///
    /// The same colour as the fill today. A separate entry point because the two are different
    /// questions — `folderNone` measures 1.57:1 against a light ground and is correct as a fill
    /// while being invisible as a dot — and a theme that pulls them apart should not have to edit
    /// every call site to do it.
    func dot(for tint: FolderTint) -> Color {
        fill(for: tint)
    }
}

// MARK: - The shipped palette

extension MurmurPalette {

    /// The one shipped value. Warm, minimal; the light surface the artboards draw.
    ///
    /// Every hex below is a token from the Paper file "Murmur Ui", page "Desktop", plus the three
    /// roles the artboard drew outside that set. Nothing here is derived or eyeballed: a nudged
    /// hex is a quiet disagreement with the design file.
    static let warm = MurmurPalette(
        paper: Color(hex: 0xFFFFFF),
        paperRaised: Color(hex: 0xF7F4F1),
        paperSunken: Color(hex: 0xEFEAE4),

        inkDark: Color(hex: 0x1C1917),
        inkDarkMuted: Color(hex: 0x6B635C),
        hairlineLight: Color(hex: 0xE5DFD9),

        ground: Color(hex: 0x2A2724),
        groundRaised: Color(hex: 0x35312D),
        groundSunken: Color(hex: 0x211E1C),
        ink: Color(hex: 0xF5F1EC),
        inkMuted: Color(hex: 0xA8A099),
        hairline: Color(hex: 0x443F3A),

        accent: Color(hex: 0xC25B3E),
        accentPressed: Color(hex: 0xA54B32),
        accentInk: Color(hex: 0xFFFFFF),
        recording: Color(hex: 0xD8674A),

        rowSelected: Color(hex: 0xEAE3DB),
        bodyInk: Color(hex: 0x3D3832),
        bodyInkSecondary: Color(hex: 0x5C554E),

        sage: Color(hex: 0xB4BFAE),
        tan: Color(hex: 0xD6C2A4),
        clay: Color(hex: 0xD2AE9E),
        slate: Color(hex: 0xB2BDC6),
        moss: Color(hex: 0xC6C4A8),
        rose: Color(hex: 0xD3B4B4),
        folderNone: Color(hex: 0x4A4540)
    )
}

private extension Color {
    /// `0xRRGGBB`. **`fileprivate`-by-`private`-extension on purpose**: this is the ergonomic way
    /// to write a colour, and it exists nowhere outside this file so that no view can.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
```

- [ ] **Step 2: Verify it compiles, and that the grep is already true**

```bash
swift test
rg '#[0-9A-Fa-f]{6}' Sources/MurmurCore/UI/
```
Expected: `swift test` green at the existing count; the grep matching **only** `MurmurPalette.swift`. If it matches `MurmurType.swift` or anything else, that is a defect introduced earlier in this plan — fix it now rather than at Task 15, where the same grep is a success criterion.

- [ ] **Step 3: Commit**

```bash
git add Sources/MurmurCore/UI/MurmurPalette.swift
git commit -m "feat(mac): the product palette reaches the Mac, as roles rather than hues" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 7: `LibraryModel` — three load states, one selection, and no SwiftUI

**Files:**
- Create: `Sources/MurmurCore/UI/Library/LibraryModel.swift`
- Modify: `Scripts/run-tests.sh` — one line in `SOURCES`, after `Sources/MurmurCore/Sync/MeetingTranscriptionPipeline.swift`
- Create: `Tests/MurmurTests/LibraryModelTests.swift`

**Interfaces:**
- Consumes: `LibraryReading` (Task 4), `Folder`, `FolderFilter`, `FolderTint`, `CaptureSummary`, `CaptureDetail`, `RegenerationRequest`, `APIError` — MurmurKit.
- Produces:
  - `enum Load<Value: Equatable & Sendable>: Equatable, Sendable` — `.idle`, `.loading`, `.loaded(Value)`, `.failed(String)`, plus `value`, `isLoaded`, `failure`
  - `enum LibrarySelection: Equatable, Hashable, Sendable` — `.all`, `.folder(String)`, plus `filter: FolderFilter`
  - `enum TranscriptAvailability: Equatable, Sendable` — `.available`, `.unavailable(String)`
  - `enum Regeneration: Equatable, Sendable` — `.idle`, `.requesting`, `.queued(String)`, `.alreadyRunning(String)`, `.failed(String)`, plus `note: String?`
  - `struct SidebarRow: Equatable, Sendable, Identifiable` — `id`, `title`, `tint: FolderTint?`, `count: Int?`, `selection: LibrarySelection`
  - `struct ListHeading: Equatable, Sendable` — `title`, `count: Int?`
  - `@Observable @MainActor final class LibraryModel` — `init(reader: @escaping @MainActor () -> (any LibraryReading)?)`; `folders`, `captures`, `detail`, `selection`, `selectedCaptureId`, `regeneration` (all `private(set)`); `isShowingTranscript` (settable); `load()`, `reloadFolders()`, `reloadCaptures()`, `select(_:)`, `select(captureId:)`, `regenerate()`, `folderName(for:)`, `sidebarRows`, `listHeading`, `transcript`, `canRegenerate`, `LibraryModel.notConnected`

**Machine-tested:** everything in this task, by eleven tests — the three independent load states, the stale-write race, the empty folder, the note failure that is not a load failure, the disabled transcript control, the regenerate that fires once, the two filters, and the unregistered Mac. **Eyes-on:** nothing. This is the task the spec's whole "keep the logic out of the views" argument exists to make possible.

**No SwiftUI, and the reason is testability rather than taste.** `Scripts/run-tests.sh` compiles its `SOURCES` into one flat module; a model whose state is expressed in `Color` or in SwiftUI property wrappers is a model nothing checks. `@Observable` comes from `Observation`, and `Sources/MurmurCore/Meetings/MeetingWatcher.swift` already proves the macro expands under the harness.

**The reader is a closure, not a stored client.** `MurmurAPIClient` needs a device key, and the key arrives at enrolment and disappears at sign-out. A stored client built once would memoise whichever answer the Keychain gave the first time the window opened — which is the bug `AppState.meetingSync`'s comment describes at length ("one read before enrolment would memoise `nil` for the life of the process"). A closure asked per call answers correctly after an enrolment and after a sign-out, and a test hands it a fake in one line.

- [ ] **Step 1: Write the failing tests**

`Tests/MurmurTests/LibraryModelTests.swift`:

```swift
import XCTest
@testable import MurmurCore
@testable import MurmurKit

/// A fake library reader: the four reads, what they answer, and what was asked of them.
///
/// An `actor` for the reason `SyncQueueTests.FakeClient` is one — it is mutated from inside tasks
/// the model owns and read from the test body — and it records calls because *which call was made,
/// with which filter* is most of what there is to assert about a model whose job is fetching.
///
/// `park(_:)` / `waitForArrival()` / `release()` exist for one test: selecting a second lecture
/// while the first is still in flight. Without a gate that test is a sleep, and a sleep is a test
/// that passes on a fast machine.
private actor FakeLibraryReader: LibraryReading {

    var folders: [Folder] = []
    var folderError: (any Error)?
    var captures: [CaptureSummary] = []
    var captureError: (any Error)?
    var details: [String: CaptureDetail] = [:]
    var regeneration = RegenerationRequest(model: "premium", alreadyRunning: false)
    var regenerationError: (any Error)?

    private(set) var requestedFilters: [FolderFilter] = []
    private(set) var fetchedIds: [String] = []
    private(set) var regenerateCalls: [String] = []

    private var parkedId: String?
    private var parked: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?
    private var hasArrived = false

    func seed(
        folders: [Folder] = [], captures: [CaptureSummary] = [], details: [CaptureDetail] = []
    ) {
        self.folders = folders
        self.captures = captures
        self.details = Dictionary(uniqueKeysWithValues: details.map { ($0.id, $0) })
    }

    func fail(folders error: any Error) { folderError = error }
    func fail(captures error: any Error) { captureError = error }
    func answer(_ request: RegenerationRequest) { regeneration = request }

    /// Hold the fetch for `id` until `release()`.
    func park(_ id: String) { parkedId = id }

    /// Return once the parked fetch has actually begun, so the test never races the task it just
    /// started.
    func waitForArrival() async {
        if hasArrived { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func release() {
        parkedId = nil
        parked?.resume()
        parked = nil
    }

    // MARK: - LibraryReading

    func listFolders() async throws -> [Folder] {
        if let folderError { throw folderError }
        return folders
    }

    func listCaptures(in filter: FolderFilter) async throws -> [CaptureSummary] {
        requestedFilters.append(filter)
        if let captureError { throw captureError }
        return captures
    }

    func fetchCapture(id: String) async throws -> CaptureDetail {
        fetchedIds.append(id)
        if parkedId == id {
            hasArrived = true
            arrival?.resume()
            arrival = nil
            await withCheckedContinuation { parked = $0 }
        }
        guard let detail = details[id] else { throw APIError.rejected("no such capture") }
        return detail
    }

    func regenerateNotes(captureId: String) async throws -> RegenerationRequest {
        regenerateCalls.append(captureId)
        if let regenerationError { throw regenerationError }
        return regeneration
    }
}

/// The Mac library's model: what it fetches, what it keeps when a fetch fails, and which lecture
/// it ends up showing when the user clicks faster than the network answers.
///
/// `@MainActor` because the model is, and the bundled harness constructs a `@MainActor` suite's
/// instance on the actor — see `runTestCase(onMainActor:)` in `Tests/Harness/XCTest.swift`.
@MainActor
final class LibraryModelTests: XCTestCase {

    // MARK: - Fixtures

    private static let mathFolder = Folder(
        id: "f_math", name: "MATH 2010", tint: .clay, captureCount: 9,
        createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0)
    )

    private static let physicsFolder = Folder(
        id: "f_phys", name: "PHYS 1401", captureCount: 7,
        createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0)
    )

    private static func summary(_ id: String, folderId: String? = "f_math") -> CaptureSummary {
        CaptureSummary(
            id: id, type: .lecture, title: "Lecture \(id)",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 5520,
            status: "ready", hasNotes: true, noteSummary: "An opening line.", folderId: folderId
        )
    }

    private static func sections(_ json: String) throws -> NoteSections {
        try JSONDecoder().decode(NoteSections.self, from: Data(json.utf8))
    }

    private static func detail(
        _ id: String,
        status: String = "ready",
        noteFailure: String? = nil,
        transcript: CaptureDetail.TranscriptBody? = CaptureDetail.TranscriptBody(
            fullText: "A radian is defined by arc length.", segments: [], engine: "parakeet-tdt-v3"
        ),
        notes: [NoteVersion] = []
    ) -> CaptureDetail {
        CaptureDetail(
            id: id, type: .lecture, title: "Radians and the unit circle",
            startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 5520,
            status: status, hasNotes: !notes.isEmpty, noteFailure: noteFailure,
            folderId: "f_math", transcript: transcript, bookmarks: [], notes: notes
        )
    }

    // MARK: - Which slice of the library is asked for

    /// `.all` is passed through as `.all`, which is the only value that omits the query parameter:
    /// `FolderFilter.queryValue` answers nil for it, and `?folderId=` is `400 invalid_folder_id`
    /// rather than "everything". The *wire* half of this is already pinned on the URL by
    /// `CaptureEditingTests` and by `FolderFilter` itself; what this adds is that the model does
    /// not helpfully substitute something else on the way through — which is where the
    /// absent-versus-null trap has been sprung three times in this codebase.
    func testAllLecturesAsksForAllAndAFolderAsksForItsId() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder], captures: [Self.summary("cap_1")])
        let model = LibraryModel(reader: { fake })

        await model.load()
        // Hoisted out of the assertion: `XCTAssertEqual`'s arguments are non-async autoclosures,
        // so an `await` written inside one does not compile. Every actor read in this file is
        // bound to a `let` first, which is also how `SyncQueueTests` reads its fake.
        let afterLoad = await fake.requestedFilters
        XCTAssertEqual(afterLoad, [.all])

        await model.select(.folder("f_math"))
        let afterSelect = await fake.requestedFilters
        XCTAssertEqual(afterSelect, [.all, .folder("f_math")])
    }

    // MARK: - One pane's outage cannot blank the window

    /// The lecture list fails; the sidebar stays usable. One spinner for the whole window turns a
    /// partial outage into a blank screen, which is why there are three load states and not one.
    func testTheCaptureListFailingLeavesTheFolderListLoaded() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder, Self.physicsFolder])
        await fake.fail(captures: APIError.transport("The Internet connection appears to be offline."))
        let model = LibraryModel(reader: { fake })

        await model.load()

        XCTAssertEqual(model.folders.value?.count, 2)
        XCTAssertNotNil(model.captures.failure)
        // The reason is named, not generalised — "Could not reach the server" is the sentence the
        // user needs in a lecture hall, and Retry is the button beside it.
        XCTAssertEqual(
            model.captures.failure,
            "Could not reach the server: The Internet connection appears to be offline."
        )
    }

    /// The folder list fails; `All lectures` still works, because it does not depend on it.
    func testTheFolderListFailingStillLetsAllLecturesLoad() async {
        let fake = FakeLibraryReader()
        await fake.seed(captures: [Self.summary("cap_1"), Self.summary("cap_2")])
        await fake.fail(folders: APIError.server(503))
        let model = LibraryModel(reader: { fake })

        await model.load()

        XCTAssertNotNil(model.folders.failure)
        XCTAssertEqual(model.captures.value?.count, 2)
        // And the sidebar is not empty: `All lectures` is a row the model synthesises, not a row
        // the server sends, so the one view that always works keeps working.
        XCTAssertEqual(model.sidebarRows.map(\.id), ["all"])
    }

    /// "Empty" and "broken" are different screens, and this is the test that keeps them apart. A
    /// folder with nothing in it reaches `.loaded([])` and the pane says the folder is empty —
    /// not a spinner, not an error.
    func testAFolderWithNoCapturesIsLoadedAndEmpty() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder], captures: [])
        let model = LibraryModel(reader: { fake })

        await model.load()
        await model.select(.folder("f_math"))

        XCTAssertEqual(model.captures, .loaded([]))
        XCTAssertNil(model.captures.failure)
    }

    // MARK: - The sidebar

    /// `All lectures` carries **no count**, and that is a decision rather than an omission: no call
    /// returns one. Summing `captureCount` across folders omits unfiled captures, and counting the
    /// loaded page is exactly the mistake `Folder`'s doc comment warns about — it would report a
    /// 500-lecture library as however many made this page.
    ///
    /// A folder's tint comes from `displayTint` and never from the optional `tint`: a view that
    /// reaches for the optional has to remember the fallback, and the one that forgets paints a
    /// coloured folder as unfiled. `physicsFolder` has a nil `tint` on purpose, so a derived
    /// colour is what this asserts.
    func testTheSidebarPinsAllLecturesWithNoCountAndDerivesEveryTint() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder, Self.physicsFolder])
        let model = LibraryModel(reader: { fake })

        await model.load()

        XCTAssertEqual(model.sidebarRows.map(\.id), ["all", "f_math", "f_phys"])
        XCTAssertEqual(model.sidebarRows.first?.title, "All lectures")
        XCTAssertNil(model.sidebarRows.first?.count)
        XCTAssertNil(model.sidebarRows.first?.tint)
        XCTAssertEqual(model.sidebarRows[1].count, 9)
        XCTAssertEqual(model.sidebarRows[1].tint, .clay)
        XCTAssertEqual(model.sidebarRows[2].tint, FolderTint.derived(from: "f_phys"))
        XCTAssertNotEqual(model.sidebarRows[2].tint, FolderTint.none)
    }

    /// The list pane's heading, which *can* carry a count because a folder's is server-computed.
    func testTheListHeadingNamesTheFolderAndCountsOnlyWhenItCan() async {
        let fake = FakeLibraryReader()
        await fake.seed(folders: [Self.mathFolder])
        let model = LibraryModel(reader: { fake })

        await model.load()
        XCTAssertEqual(model.listHeading, ListHeading(title: "All lectures", count: nil))

        await model.select(.folder("f_math"))
        XCTAssertEqual(model.listHeading, ListHeading(title: "MATH 2010", count: 9))
    }

    // MARK: - Clicking faster than the network answers

    /// Selecting B while A's fetch is in flight ends with **B** displayed.
    ///
    /// Without the guard the slowest response wins, and the symptom is a window that appears to
    /// pick a lecture at random under a slow connection — the single most confusing failure this
    /// screen can have, because nothing is broken and nothing says so.
    func testSelectingASecondLectureWhileTheFirstIsInFlightEndsOnTheSecond() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a"), Self.detail("cap_b")])
        await fake.park("cap_a")
        let model = LibraryModel(reader: { fake })

        let first = Task { await model.select(captureId: "cap_a") }
        await fake.waitForArrival()

        await model.select(captureId: "cap_b")
        XCTAssertEqual(model.detail.value?.id, "cap_b")

        // Let A's response arrive late. It must be dropped rather than overwrite B.
        await fake.release()
        await first.value

        XCTAssertEqual(model.detail.value?.id, "cap_b")
        let fetched = await fake.fetchedIds
        XCTAssertEqual(fetched, ["cap_a", "cap_b"])
    }

    /// Changing folder closes the open lecture. Leaving it open would show a MATH note under a
    /// PHYS heading, which is a window lying about what the user is looking at.
    func testChangingFolderClearsTheOpenLecture() async {
        let fake = FakeLibraryReader()
        await fake.seed(
            folders: [Self.mathFolder, Self.physicsFolder],
            captures: [Self.summary("cap_a")], details: [Self.detail("cap_a")]
        )
        let model = LibraryModel(reader: { fake })

        await model.load()
        await model.select(captureId: "cap_a")
        XCTAssertEqual(model.detail.value?.id, "cap_a")

        await model.select(.folder("f_phys"))

        XCTAssertNil(model.selectedCaptureId)
        XCTAssertEqual(model.detail, .idle)
    }

    // MARK: - A lecture whose notes failed

    /// `noteFailure` non-nil **and** a non-empty `notes` array exposes both, and the detail is
    /// `.loaded` rather than `.failed`.
    ///
    /// `noteFailure` being the only difference between the screen before a failed regeneration and
    /// after one is documented on the field itself. A view that replaced the note with an error
    /// would destroy the thing the user came for, and a model that reported the fetch as failed
    /// would make that view the only possible one.
    func testANoteFailureIsNotALoadFailureAndKeepsThePreviousNote() async throws {
        let notes = [NoteVersion(
            id: "note_1",
            sections: try Self.sections(#"{"summary":"A radian is defined by arc length."}"#),
            model: "premium", generatedAt: Date(timeIntervalSince1970: 0)
        )]
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail(
            "cap_a",
            noteFailure: "Note generation did not succeed after several attempts.",
            notes: notes
        )])
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")

        XCTAssertTrue(model.detail.isLoaded)
        XCTAssertNotNil(model.detail.value?.noteFailure)
        XCTAssertEqual(model.detail.value?.notes.count, 1)
        XCTAssertEqual(model.detail.value?.latestNotes?.sections.summary,
                       "A radian is defined by arc length.")
    }

    // MARK: - The Transcript control

    /// `transcript == nil` leaves the control **disabled with a reason**, not absent. A control
    /// that disappears says nothing about why, and the two nil cases are different sentences.
    func testNoTranscriptDisablesTheControlWithAReasonRatherThanHidingIt() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [
            Self.detail("cap_ready", transcript: nil),
            Self.detail("cap_syncing", status: "syncing", transcript: nil),
            Self.detail("cap_whole"),
        ])
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_whole")
        XCTAssertEqual(model.transcript, .available)

        await model.select(captureId: "cap_syncing")
        XCTAssertEqual(
            model.transcript,
            .unavailable("The transcript has not arrived from this lecture yet.")
        )

        await model.select(captureId: "cap_ready")
        XCTAssertEqual(model.transcript, .unavailable("This lecture has no transcript."))
    }

    // MARK: - Regenerate

    /// `alreadyRunning: true` does **not** issue a second request.
    ///
    /// The server leaves an unfinished job alone, so a second press would cost a round trip and
    /// change nothing while the button claimed credit for a job it did not queue.
    func testRegenerateDoesNotFireTwiceWhenOneIsAlreadyRunning() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a")])
        await fake.answer(RegenerationRequest(model: nil, alreadyRunning: true))
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")
        await model.regenerate()
        await model.regenerate()

        let calls = await fake.regenerateCalls
        XCTAssertEqual(calls, ["cap_a"])
        XCTAssertEqual(model.regeneration, .alreadyRunning("A new version is already on the way."))
        XCTAssertFalse(model.canRegenerate)
    }

    /// The ordinary case: one request, the model the server named, and one refetch — no polling.
    func testRegenerateSaysWhichModelAndRefetchesOnce() async {
        let fake = FakeLibraryReader()
        await fake.seed(details: [Self.detail("cap_a")])
        let model = LibraryModel(reader: { fake })

        await model.select(captureId: "cap_a")
        await model.regenerate()

        let calls = await fake.regenerateCalls
        XCTAssertEqual(calls, ["cap_a"])
        XCTAssertEqual(model.regeneration, .queued("A new version is coming, on premium."))
        // Two fetches: the selection, then the single refetch. A third would be polling, which
        // this window deliberately does not do.
        let fetched = await fake.fetchedIds
        XCTAssertEqual(fetched, ["cap_a", "cap_a"])
    }

    // MARK: - A Mac that was never registered

    /// No device key means no reader, and that is a named state rather than an empty window. The
    /// closure is asked per call precisely so this answer can change without relaunching.
    func testAnUnregisteredMacSaysSoInBothPanes() async {
        let model = LibraryModel(reader: { nil })

        await model.load()

        XCTAssertEqual(model.folders.failure, LibraryModel.notConnected)
        XCTAssertEqual(model.captures.failure, LibraryModel.notConnected)
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter LibraryModelTests`
Expected: FAIL to build — `error: cannot find 'LibraryModel' in scope`, and the same for `Load`, `LibrarySelection`, `SidebarRow` and `ListHeading`.

- [ ] **Step 3: Write the model**

`Sources/MurmurCore/UI/Library/LibraryModel.swift`:

```swift
import Foundation
import MurmurKit
import Observation

/// What one pane knows, and whether it knows it yet.
///
/// Four cases and not an optional with a flag beside it: `.idle` and `.loading` are different
/// screens, and `.loaded([])` and `.failed` are *very* different screens — "this folder is empty"
/// against "something is broken" — which is the distinction a `[Folder]?` cannot carry.
public enum Load<Value: Equatable & Sendable>: Equatable, Sendable {
    case idle
    case loading
    case loaded(Value)
    case failed(String)

    public var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }

    public var isLoaded: Bool {
        if case .loaded = self { return true }
        return false
    }

    /// The reason, in a sentence meant to be shown, or nil when nothing is wrong.
    public var failure: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

/// Which slice of the library the window is showing.
///
/// Two cases, not three: `FolderFilter` offers `.unfiled` and the artboard does not draw a row for
/// it. Unfiled lectures are still reachable through `All lectures`, and a sidebar row that most
/// users would never have anything in is a row that only has to be explained.
public enum LibrarySelection: Equatable, Hashable, Sendable {
    case all
    case folder(String)

    /// The wire filter. `.all` maps to `.all`, whose `queryValue` is **nil** — the parameter is
    /// omitted entirely. An empty `?folderId=` is `400 invalid_folder_id`, which is why this goes
    /// through `FolderFilter` rather than through a `String?`.
    public var filter: FolderFilter {
        switch self {
        case .all: return .all
        case .folder(let id): return .folder(id)
        }
    }
}

/// Whether the Transcript control can be pressed, and what to say when it cannot.
///
/// The reason travels with the unavailability because the control is **disabled rather than
/// hidden**: a control that disappears says nothing about why, and "still syncing" and "there
/// isn't one" are different answers to the same click.
public enum TranscriptAvailability: Equatable, Sendable {
    case available
    case unavailable(String)

    public var isAvailable: Bool { self == .available }

    public var reason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

/// What has happened to the Regenerate button.
///
/// `alreadyRunning` is its own case rather than a flag on `.queued`, because it is the one answer
/// that must **latch**: with a job already in flight the button has to stop offering, or the next
/// press costs another round trip to be told the same thing.
public enum Regeneration: Equatable, Sendable {
    case idle
    case requesting
    case queued(String)
    case alreadyRunning(String)
    case failed(String)

    /// The sentence to show beside the button, or nil when there is nothing to say.
    public var note: String? {
        switch self {
        case .idle: return nil
        case .requesting: return "Asking for a new version…"
        case .queued(let note), .alreadyRunning(let note), .failed(let note): return note
        }
    }
}

/// One row of the folder sidebar.
///
/// A flat value rather than a `Folder?`, so the pinned `All lectures` row and a real folder are
/// the same shape to the view — which is what stops the sidebar from being an `if` around two
/// nearly identical row bodies. `tint` nil and `count` nil are both specific to that first row and
/// both deliberate; see `LibraryModel.sidebarRows`.
public struct SidebarRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    /// The colour of the 9×9 square. Nil for `All lectures`, which the artboard draws as a muted
    /// neutral square rather than in any folder's colour — it is a view of the library, not a
    /// seventh folder.
    public let tint: FolderTint?
    /// The server-computed `captureCount`. Nil for `All lectures`, for which no call returns one.
    public let count: Int?
    public let selection: LibrarySelection
}

/// The lecture list's heading: a name, and a count when there honestly is one.
public struct ListHeading: Equatable, Sendable {
    public let title: String
    public let count: Int?

    public init(title: String, count: Int?) {
        self.title = title
        self.count = count
    }
}

/// Everything the Library window knows, and the only place in it that can be tested.
///
/// **This file must not import SwiftUI**, and the reason is testability rather than taste.
/// `Scripts/run-tests.sh` compiles its `SOURCES` list into one flat module; a model whose state is
/// expressed in `Color` or in SwiftUI property wrappers is a model nothing checks, which is the
/// same argument that put `CaptureCardText` and `NoteSectionOrder` in MurmurKit. `@Observable`
/// comes from `Observation` and is fine — `MeetingWatcher` is already in `SOURCES` and already
/// uses it.
///
/// ### Three load states, not one
///
/// A folder list that arrives while the capture list fails must leave the sidebar usable. One
/// spinner for the whole window turns a partial outage into a blank screen, and the Mac in a
/// lecture hall is frequently offline — so this is the common path rather than an edge case.
///
/// ### No cache
///
/// The window fetches on open. That is one well-understood round trip rather than a cache that can
/// disagree with the server; a cache is worth designing once there is something to reconcile it
/// against, and today it would only add a way for the Mac to show a note that no longer exists.
@Observable
@MainActor
public final class LibraryModel {

    /// What to say when this Mac has never been registered.
    ///
    /// A `static` so the test and the model cannot disagree about the wording, and so the sentence
    /// names the one thing the user can do about it.
    public static let notConnected = "This Mac is not connected to Murmur. Register it in Settings."

    public private(set) var folders: Load<[Folder]> = .idle
    public private(set) var captures: Load<[CaptureSummary]> = .idle
    public private(set) var detail: Load<CaptureDetail> = .idle

    public private(set) var selection: LibrarySelection = .all
    public private(set) var selectedCaptureId: String?
    public private(set) var regeneration: Regeneration = .idle

    /// Whether the detail pane is showing the transcript instead of the note.
    ///
    /// **A toggle, not a sheet.** It swaps the body in the same column with the header and toolbar
    /// unchanged: a note and its transcript are two readings of one thing, and a modal over the top
    /// makes comparing them a sequence of dismissals. Reset by every selection change, because
    /// "show me the transcript" is a question about the lecture the user was reading.
    public var isShowingTranscript = false

    /// Asked per call rather than stored, so enrolling and signing out both take effect at once.
    ///
    /// A client built once at init would memoise whichever answer the Keychain gave the first time
    /// the window opened — `nil` for ever if that was before enrolment. `AppState.meetingSync`
    /// carries the long version of this argument; the symptom there was lectures with nowhere
    /// durable to go, and here it is a window that is permanently not connected.
    private let reader: @MainActor () -> (any LibraryReading)?

    /// The in-flight detail fetch, so the next selection can cancel it.
    ///
    /// `@ObservationIgnored` because nothing on screen depends on *which* task this is, and a
    /// stored property `@Observable` is watching must not be written while a view is being drawn.
    @ObservationIgnored private var detailTask: Task<Void, Never>?

    public init(reader: @escaping @MainActor () -> (any LibraryReading)?) {
        self.reader = reader
    }

    // MARK: - Fetching

    /// Both lists, at once and independently.
    ///
    /// Two tasks rather than `async let` or two sequential awaits: a throw from one must not touch
    /// the other, and a slow folder list must not delay the lectures. That independence is the
    /// whole point of the three load states, so it is built in here rather than relied upon.
    public func load() async {
        let folders = Task { @MainActor [weak self] in await self?.reloadFolders() }
        let captures = Task { @MainActor [weak self] in await self?.reloadCaptures() }
        // `_ =` because a weak-self task's value is `Void?`, not `Void`.
        _ = await folders.value
        _ = await captures.value
    }

    /// The sidebar. What Retry calls when the sidebar is the pane that failed.
    public func reloadFolders() async {
        guard let reader = reader() else {
            folders = .failed(Self.notConnected)
            return
        }
        folders = .loading
        do {
            folders = .loaded(try await reader.listFolders())
        } catch {
            folders = .failed(Self.message(for: error))
        }
    }

    /// The lecture list for whatever is selected. What Retry calls when the list is the pane that
    /// failed.
    ///
    /// Guarded against a stale write for the same reason the detail fetch is: a slow response for
    /// MATH must not land in a window that has moved to PHYS.
    public func reloadCaptures() async {
        guard let reader = reader() else {
            captures = .failed(Self.notConnected)
            return
        }
        let requested = selection
        captures = .loading
        do {
            let items = try await reader.listCaptures(in: requested.filter)
            guard requested == selection else { return }
            captures = .loaded(items)
        } catch {
            guard requested == selection else { return }
            captures = .failed(Self.message(for: error))
        }
    }

    // MARK: - Selection

    /// Show a different folder, or everything.
    ///
    /// Clears the open lecture first. Keeping it would draw a MATH note under a PHYS heading —
    /// a window lying about what is on screen — and the lecture is not in the new list anyway.
    public func select(_ selection: LibrarySelection) async {
        guard selection != self.selection else { return }
        self.selection = selection
        await select(captureId: nil)
        await reloadCaptures()
    }

    /// Open a lecture, or close the one that is open.
    ///
    /// **Cancels the in-flight fetch, and then checks again on arrival.** Two guards rather than
    /// one, because they catch different things: the cancellation stops work that has not started,
    /// and the `selectedCaptureId` check drops a response that was already on the wire. Clicking
    /// three lectures quickly must end on the third; without this the slowest response wins, which
    /// looks like the window picking a lecture at random.
    public func select(captureId: String?) async {
        detailTask?.cancel()
        detailTask = nil
        selectedCaptureId = captureId
        isShowingTranscript = false
        regeneration = .idle

        guard let captureId else {
            detail = .idle
            return
        }
        guard let reader = reader() else {
            detail = .failed(Self.notConnected)
            return
        }

        detail = .loading
        let task = Task { @MainActor [weak self] in
            do {
                let fetched = try await reader.fetchCapture(id: captureId)
                guard let self, self.selectedCaptureId == captureId else { return }
                self.detail = .loaded(fetched)
            } catch {
                guard let self, self.selectedCaptureId == captureId else { return }
                self.detail = .failed(Self.message(for: error))
            }
        }
        detailTask = task
        await task.value
    }

    // MARK: - Regenerate

    /// Whether the button can be pressed.
    ///
    /// False for every state in which a job is or may be in flight, which is what makes
    /// `.alreadyRunning` latch.
    public var canRegenerate: Bool {
        guard detail.isLoaded else { return false }
        switch regeneration {
        case .idle, .failed: return true
        case .requesting, .queued, .alreadyRunning: return false
        }
    }

    /// Ask for a new set of notes, once.
    ///
    /// **One refetch, and no polling.** Generation takes minutes; the result is visible on the next
    /// fetch or the next open. Polling is a parameter later, not a redesign, and a spinner that
    /// runs for four minutes is not a better answer than a sentence.
    public func regenerate() async {
        guard canRegenerate, let captureId = selectedCaptureId else { return }
        guard let reader = reader() else {
            regeneration = .failed(Self.notConnected)
            return
        }

        regeneration = .requesting
        do {
            let request = try await reader.regenerateNotes(captureId: captureId)
            if request.alreadyRunning {
                regeneration = .alreadyRunning("A new version is already on the way.")
            } else if let model = request.model {
                regeneration = .queued("A new version is coming, on \(model).")
            } else {
                // A deployment older than the field answers 202 with neither. Queued, model
                // unknown — which is what the phone assumed before the field existed.
                regeneration = .queued("A new version is coming.")
            }
            await refreshDetail()
        } catch {
            regeneration = .failed(Self.message(for: error))
        }
    }

    /// Re-read the open lecture without disturbing the selection or the regeneration note.
    ///
    /// Not `select(captureId:)`, which resets both — calling it here would wipe the sentence the
    /// user is being shown by the button they just pressed.
    ///
    /// The empty `catch` is deliberate and is the only one in this file: the regenerate itself
    /// succeeded, so reporting a failed refetch as a failure would tell the user their press did
    /// not work when it did. The pane keeps the note they are reading and the next open shows the
    /// new version.
    private func refreshDetail() async {
        guard let captureId = selectedCaptureId, let reader = reader() else { return }
        do {
            let fetched = try await reader.fetchCapture(id: captureId)
            guard selectedCaptureId == captureId else { return }
            detail = .loaded(fetched)
        } catch {
            // Intentionally ignored. See above.
        }
    }

    // MARK: - What the panes draw

    /// `All lectures`, then every folder.
    ///
    /// **`All lectures` carries no count.** No call returns one: summing `captureCount` across
    /// folders omits unfiled captures, and counting the loaded page is the mistake `Folder`'s doc
    /// comment warns about — a 500-lecture library reported as however many made this page. The
    /// artboard's `32` under the wordmark and `32` on the row are both dropped for that reason.
    ///
    /// Tint comes from `displayTint`, **never** from the optional `tint`. A view that reaches for
    /// the optional has to remember the fallback, and the one that forgets paints a coloured folder
    /// as unfiled.
    public var sidebarRows: [SidebarRow] {
        var rows = [SidebarRow(
            id: "all", title: "All lectures", tint: nil, count: nil, selection: .all
        )]
        rows += (folders.value ?? []).map { folder in
            SidebarRow(
                id: folder.id, title: folder.name, tint: folder.displayTint,
                count: folder.captureCount, selection: .folder(folder.id)
            )
        }
        return rows
    }

    /// The lecture list's heading.
    ///
    /// A folder's count is the server's `captureCount` and is honest; `All lectures` has none, for
    /// the reason above. The `"Lectures"` fallback covers a selected folder the sidebar cannot
    /// name because the folder list failed — unreachable through the UI today, since a failed
    /// sidebar has no folder rows to click.
    public var listHeading: ListHeading {
        switch selection {
        case .all:
            return ListHeading(title: "All lectures", count: nil)
        case .folder(let id):
            let folder = folders.value?.first { $0.id == id }
            return ListHeading(title: folder?.name ?? "Lectures", count: folder?.captureCount)
        }
    }

    /// Whether the Transcript control can be pressed, and what to say when it cannot.
    ///
    /// `CaptureDetail.transcript` is null while a capture is still syncing *and* for a capture
    /// whose transcript never arrived, so the status is what separates "on its way" from "there
    /// isn't one". Both are shown as a disabled control with a reason, never as a missing one.
    public var transcript: TranscriptAvailability {
        guard let detail = detail.value else {
            return .unavailable("Open a lecture to read its transcript.")
        }
        if detail.transcript != nil { return .available }
        switch detail.status {
        case "syncing", "transcribing":
            return .unavailable("The transcript has not arrived from this lecture yet.")
        default:
            return .unavailable("This lecture has no transcript.")
        }
    }

    /// The name of the folder a capture is filed in, or nil for unfiled — and nil, too, while the
    /// folder list has not arrived, which is why every caller treats a missing name as "unfiled"
    /// and draws one component fewer rather than a placeholder.
    public func folderName(for folderId: String?) -> String? {
        guard let folderId else { return nil }
        return folders.value?.first { $0.id == folderId }?.name
    }

    /// A sentence to show, from an error.
    ///
    /// `APIError.errorDescription` where there is one, because those sentences name the reason and
    /// say whether it will retry — which is the whole content of a Retry pane.
    private static func message(for error: any Error) -> String {
        (error as? APIError)?.errorDescription ?? error.localizedDescription
    }
}
```

- [ ] **Step 4: Add it to the harness allow-list**

**This is a step of the work and not a footnote.** `Scripts/run-tests.sh` auto-discovers MurmurKit but hand-maintains `SOURCES` for MurmurCore; a file that is not listed is not compiled under `MURMUR_FORCE_HARNESS=1`, and its tests appear to pass because they were never built.

In `Scripts/run-tests.sh`, add one line to `SOURCES` after `Sources/MurmurCore/Sync/MeetingTranscriptionPipeline.swift`:

```bash
  Sources/MurmurCore/UI/Library/LibraryModel.swift
```

The SwiftUI view files are deliberately **not** added — the harness flattens every source into one module and a SwiftUI view is not testable there regardless, which is the reason this model and `LibraryActivation` keep their logic out of the views.

- [ ] **Step 5: Run to verify it passes, on both runners**

```bash
swift test --filter LibraryModelTests
MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
```
Expected: green on both, and the harness's `==> Generated registry with N tests` line up by eleven.

- [ ] **Step 6: Prove the harness is really compiling it**

Success criterion 10 is explicit that a green run is not evidence. Break one assertion on purpose and watch the harness fail:

```bash
sed -i '' 's/XCTAssertEqual(model.sidebarRows.first?.title, "All lectures")/XCTAssertEqual(model.sidebarRows.first?.title, "WRONG")/' Tests/MurmurTests/LibraryModelTests.swift
MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh; echo "exit: $?"
```
Expected: a **failure** naming `testTheSidebarPinsAllLecturesWithNoCountAndDerivesEveryTint` and a non-zero exit. If it passes, `LibraryModel.swift` is not in `SOURCES` — fix Step 4 before continuing. Then put it back:

```bash
sed -i '' 's/XCTAssertEqual(model.sidebarRows.first?.title, "WRONG")/XCTAssertEqual(model.sidebarRows.first?.title, "All lectures")/' Tests/MurmurTests/LibraryModelTests.swift
MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
```
Expected: green again. Report both outputs — the deliberate failure is the evidence.

- [ ] **Step 7: Commit**

```bash
git add Sources/MurmurCore/UI/Library/LibraryModel.swift Scripts/run-tests.sh \
  Tests/MurmurTests/LibraryModelTests.swift
git commit -m "feat(mac): a library model with one load state per pane and no stale writes" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 8: `LibraryActivation` — the Dock icon, and the one rule that can strand it

**Files:**
- Create: `Sources/MurmurCore/UI/Library/LibraryActivation.swift`
- Modify: `Scripts/run-tests.sh` — one more line in `SOURCES`
- Create: `Tests/MurmurTests/LibraryActivationTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `enum MurmurWindow: String, CaseIterable, Sendable, Hashable` — `.library`, `.settings`, `.onboarding`
  - `enum ActivationPolicy: Equatable, Sendable` — `.regular`, `.accessory`
  - `enum LibraryActivation` — `static func policy(forOpen open: Set<MurmurWindow>) -> ActivationPolicy`

**Machine-tested:** the rule, exhaustively. **Eyes-on:** that the Dock icon and Cmd-Tab actually follow it — manual checks 3 and 4.

**No AppKit in this file**, although `MurmurCore` is allowed it. The rule returns its own two-case enum and `WindowPresenter` maps it to `NSApplication.ActivationPolicy`, so what a test reads is `.accessory` rather than a bridged integer — and the file stays something the harness compiles without an AppKit dependency on the decision itself.

**This bends FR-6's menu-bar-only rule on purpose.** FR-6 is about not putting a permanent application in the Dock for something that is a hotkey and a HUD. A lecture note is different in kind: it is a document you read for twenty minutes with a browser and a text editor open, and switching back to it has to be Cmd-Tab. A window that cannot be reached from the keyboard is a window the user loses behind Safari and assumes closed.

And the decision is **not** "the Library closed, go back to `.accessory`". Settings and onboarding can be open at the same time, and dropping to `.accessory` under them takes their Dock presence away mid-use.

- [ ] **Step 1: Write the failing test**

`Tests/MurmurTests/LibraryActivationTests.swift`:

```swift
import XCTest
@testable import MurmurCore

/// When Murmur has a Dock icon.
///
/// The rule is one line and it guards two failures that are both invisible until they happen: a
/// Dock icon left behind after every window is closed, and a Settings window that loses its Dock
/// presence — and its place in Cmd-Tab — because the *Library* closed on top of it.
///
/// Pure, so both runners cover it. What neither covers is whether the policy is actually applied
/// at the right moments; that is `WindowPresenter`'s job and it is eyes-on.
final class LibraryActivationTests: XCTestCase {

    /// The whole point of FR-6: with nothing open, Murmur is a menu bar icon and nothing else.
    func testNothingOpenIsAccessory() {
        XCTAssertEqual(LibraryActivation.policy(forOpen: []), .accessory)
    }

    /// The Library is a document you read for twenty minutes. It needs Cmd-Tab, which needs
    /// `.regular`.
    func testTheLibraryOpenIsRegular() {
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.library]), .regular)
    }

    /// Both open: still regular, obviously — and this is the case the naive rule gets right by
    /// accident.
    func testTheLibraryAndSettingsTogetherAreRegular() {
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.library, .settings]), .regular)
    }

    /// **The case a "did the Library close?" rule gets wrong.** Closing the Library while Settings
    /// is still open must leave the app regular, or Settings loses its Dock icon and its place in
    /// Cmd-Tab while the user is in the middle of using it.
    func testSettingsLeftOpenKeepsTheDockIcon() {
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.settings]), .regular)
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.onboarding]), .regular)
        XCTAssertEqual(LibraryActivation.policy(forOpen: [.settings, .onboarding]), .regular)
    }

    /// Stated as the rule rather than as four examples, so a fourth window added later cannot be
    /// forgotten here: any non-empty set is regular, and only the empty set is not.
    func testAnyOpenWindowMeansRegularAndOnlyAnEmptySetDoesNot() {
        for count in 1...MurmurWindow.allCases.count {
            for combination in combinations(of: MurmurWindow.allCases, taking: count) {
                XCTAssertEqual(
                    LibraryActivation.policy(forOpen: Set(combination)), .regular,
                    "\(combination.map(\.rawValue))"
                )
            }
        }
        XCTAssertEqual(LibraryActivation.policy(forOpen: Set()), .accessory)
    }

    private func combinations<T>(of items: [T], taking count: Int) -> [[T]] {
        guard count > 0 else { return [[]] }
        guard let first = items.first else { return [] }
        let rest = Array(items.dropFirst())
        return combinations(of: rest, taking: count - 1).map { [first] + $0 }
            + combinations(of: rest, taking: count)
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter LibraryActivationTests`
Expected: FAIL to build — `error: cannot find 'LibraryActivation' in scope`, and the same for `MurmurWindow`.

- [ ] **Step 3: Write the rule**

`Sources/MurmurCore/UI/Library/LibraryActivation.swift`:

```swift
/// One of Murmur's windows.
///
/// Named rather than counted, because the rule below is asked about a *set* and a count cannot say
/// which window is closing — and `WindowPresenter` has to exclude the one that is about to close,
/// since a window still reports itself visible inside `windowWillClose`.
public enum MurmurWindow: String, CaseIterable, Sendable, Hashable {
    case library
    case settings
    case onboarding
}

/// Whether Murmur has a Dock icon and a place in Cmd-Tab.
///
/// Murmur's own two cases rather than `NSApplication.ActivationPolicy`, so that the decision is a
/// value a test can read and this file needs no AppKit. `WindowPresenter` does the mapping.
public enum ActivationPolicy: Equatable, Sendable {
    /// Dock icon, Cmd-Tab, a real App menu.
    case regular
    /// Menu bar only — FR-6's normal state.
    case accessory
}

/// When Murmur is an accessory app and when it is a regular one.
///
/// **Accessory only when no Murmur window is open.** Not "the Library closed, go back to
/// accessory": Settings and onboarding can be open at the same time, and dropping to `.accessory`
/// underneath them takes their Dock presence — and their place in Cmd-Tab — away mid-use.
///
/// A pure function over the set of open windows, and in its own file, because it is the one piece
/// of this feature that can **strand a Dock icon** and the one piece that is cheap to test. Both
/// halves of that matter: a stranded icon is a menu-bar app that looks like it is still running
/// something, and it is invisible to anyone who does not go looking for it.
///
/// Note what this does *not* decide: **when** to ask. The policy is applied when the Library opens
/// and whenever any Murmur window closes, which is why opening Settings on its own still behaves
/// exactly as it did before this window existed — see `WindowPresenter.applyActivationPolicy`.
public enum LibraryActivation {
    public static func policy(forOpen open: Set<MurmurWindow>) -> ActivationPolicy {
        open.isEmpty ? .accessory : .regular
    }
}
```

- [ ] **Step 4: Add it to the harness allow-list**

In `Scripts/run-tests.sh`, add one line to `SOURCES` immediately before the `LibraryModel.swift` line added in Task 7, keeping the directory's files together and alphabetical:

```bash
  Sources/MurmurCore/UI/Library/LibraryActivation.swift
```

- [ ] **Step 5: Run to verify it passes, on both runners**

```bash
swift test --filter LibraryActivationTests
MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
```
Expected: green on both; the registry count up by five.

- [ ] **Step 6: Commit**

```bash
git add Sources/MurmurCore/UI/Library/LibraryActivation.swift Scripts/run-tests.sh \
  Tests/MurmurTests/LibraryActivationTests.swift
git commit -m "feat(mac): a Dock icon while any Murmur window is open, and none after" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 9: `FolderSidebar`

**Files:**
- Create: `Sources/MurmurCore/UI/Library/FolderSidebar.swift`

**Interfaces:**
- Consumes: `SidebarRow`, `LibrarySelection`, `Load` (Task 7); `MurmurPalette.warm`, `fill(for:)`, `dot(for:)` (Task 6); `MurmurType.wordmark`, `.rowLabel`, `.rowLabelSelected`, `.rowCount`, `.homeWorkingDetail`, `murmurText(_:)` (Task 5).
- Produces: `struct FolderSidebar: View`, reached through its synthesised memberwise initialiser `FolderSidebar(rows: [SidebarRow], state: Load<[Folder]>, selection: Binding<LibrarySelection?>, onRetry: () -> Void)`.

Drawn in `UC-0`: sidebar 248 wide; wordmark block 34 above, 18 below, 20 inline; rows 36 high, radius 8, 10 inline padding, 11 gap, a 9×9 tint square at radius 3; row container 12 inline, 1 between rows.

**Machine-tested:** nothing in this file. The rows themselves, including `All lectures` carrying no count and every tint coming from `displayTint`, are pinned by `testTheSidebarPinsAllLecturesWithNoCountAndDerivesEveryTint` in Task 7 — which is the point of `sidebarRows` being on the model. **Eyes-on:** manual checks 5 and 6.

A `List` with `.listStyle(.sidebar)` rather than a hand-built `VStack`, for piece 4's reason: it brings the native sidebar material, keyboard navigation between rows and panes, and VoiceOver behaviour, none of which is worth rewriting for a background colour. The accepted cost is that the material is vibrant and so will not be exactly `paperRaised`.

- [ ] **Step 1: Write the view**

There is no failing test to write first. `MurmurCore` has no SwiftUI view tests, this task does not invent them, and a test asserting that a `VStack` contains an `HStack` would be a test of SwiftUI rather than of this window. The checks are `swift test` type-checking the file and manual checks 5 and 6.

```swift
import MurmurKit
import SwiftUI

/// The left pane: the wordmark, then `All lectures`, then every folder.
///
/// A `List` with `.listStyle(.sidebar)` and not a hand-styled `VStack`, which is the trade piece 4
/// of the design makes explicitly: the native sidebar brings draggable and remembered column
/// widths, full keyboard navigation between rows and panes, and VoiceOver behaviour, and an
/// `HStack` of hand-drawn columns would cost every one of those to match a flat background colour.
/// The sidebar is therefore **vibrant material rather than `paperRaised`**, and that is accepted
/// rather than fought.
///
/// Every string here comes from the server and is drawn with `Text(verbatim:)`. A folder is named
/// by a person, and `Text(_:)` would run that name through `LocalizedStringKey`, which interprets
/// markdown.
struct FolderSidebar: View {

    let rows: [SidebarRow]
    /// Only for its `.loading` and `.failed` cases — the rows themselves arrive already built, so
    /// this view never reaches into a `[Folder]`.
    let state: Load<[Folder]>
    @Binding var selection: LibrarySelection?
    let onRetry: () -> Void

    /// Not `private`, and that is a compiler requirement rather than a preference: the synthesised
    /// memberwise initialiser takes the lowest access level of any stored property, so a
    /// `private let palette` would make `init` private to this file and unreachable from
    /// `LibraryWindow.swift`. Defaulted, so no caller passes it.
    let palette = MurmurPalette.warm

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            wordmark
            content
        }
        .frame(minWidth: 200)
    }

    /// 34 above and 18 below, as drawn — the gap the artboard left between the traffic lights and
    /// the wordmark, which survives because the titlebar is transparent and the content runs under
    /// it. The artboard's `32 lectures` beneath is **dropped**: no call returns that number, and
    /// summing folders would omit unfiled lectures.
    private var wordmark: some View {
        Text(verbatim: "Murmur")
            .murmurText(.wordmark)
            .foregroundStyle(palette.inkDark)
            .padding(.top, 34)
            .padding(.bottom, 18)
            .padding(.horizontal, 20)
    }

    @ViewBuilder
    private var content: some View {
        // `All lectures` is a row this app synthesises rather than one the server sends, so it is
        // listed even while the folder list is loading or has failed — which is what makes the
        // one view that always works keep working. The spinner and the error go *under* it.
        List(selection: $selection) {
            ForEach(rows) { row in
                sidebarRow(row).tag(row.selection)
            }
            if case .loading = state {
                ProgressView().controlSize(.small).padding(.vertical, 6)
            }
            if let failure = state.failure {
                folderListFailure(failure)
            }
        }
        .listStyle(.sidebar)
        .environment(\.defaultMinListRowHeight, 36)
    }

    private func sidebarRow(_ row: SidebarRow) -> some View {
        HStack(spacing: 11) {
            // 9×9 at radius 3. `All lectures` has no tint and takes a muted neutral square, as
            // drawn: it is a view of the library rather than a seventh folder, and painting it in
            // a folder colour would say otherwise.
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(row.tint.map { palette.dot(for: $0) } ?? palette.inkDarkMuted)
                .frame(width: 9, height: 9)

            Text(verbatim: row.title)
                .murmurText(row.selection == selection ? .rowLabelSelected : .rowLabel)
                .foregroundStyle(palette.inkDark)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            // The server-computed `captureCount`, and **nothing at all** for `All lectures`. The
            // label above grows, so the count sits on the pane's right edge; tabular figures are
            // what keep two-digit and one-digit counts in the same column.
            if let count = row.count {
                Text(verbatim: String(count))
                    .murmurText(.rowCount)
                    .foregroundStyle(palette.inkDarkMuted)
            }
        }
        .frame(height: 36)
        .padding(.horizontal, 10)
    }

    /// Named, with a Retry — not a silent empty sidebar.
    ///
    /// The Mac in a lecture hall is frequently offline, so this is the common path. `All lectures`
    /// above still works, because it needs no folder list to load.
    private func folderListFailure(_ failure: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: failure)
                .murmurText(.homeWorkingDetail)
                .foregroundStyle(palette.inkDarkMuted)
                .fixedSize(horizontal: false, vertical: true)
            Button("Retry", action: onRetry)
                .buttonStyle(.link)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .selectionDisabled()
    }
}
```

- [ ] **Step 2: Verify it compiles**

Run: `swift test`
Expected: green at the existing count. The file is not in `SOURCES` and must not be.

- [ ] **Step 3: Commit**

```bash
git add Sources/MurmurCore/UI/Library/FolderSidebar.swift
git commit -m "feat(mac): the folder sidebar, with all lectures pinned above it" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 10: `LectureList`

**Files:**
- Create: `Sources/MurmurCore/UI/Library/LectureList.swift`

**Interfaces:**
- Consumes: `ListHeading`, `Load` (Task 7); `CaptureCardText.stamp(for:now:style:)`, `.duration(seconds:)`, `.subtitle(for:)` (Task 2), `CaptureSummary`, `FolderTint`, `FolderTint.forFolder(id:)`; `MurmurPalette.warm`; `MurmurType.listHeading`, `.rowCount`, `.stamp`, `.cardDuration`, `.lectureTitle`, `.cardSubtitle`, `.homeWorkingDetail`.
- Produces: `struct LectureList: View`, reached through its synthesised memberwise initialiser `LectureList(heading: ListHeading, captures: Load<[CaptureSummary]>, selectedCaptureId: Binding<String?>, onRetry: () -> Void)`.

Drawn in `UC-0`: pane 368 wide, `paper`, 1px `hairlineLight` right edge; heading 74 above and 20 below, 24 inline, with the count on the same baseline at the right; cards in a 12-inline container, 2 apart, radius 11, 14 inline, 14 above and 15 below, 7 between lines; a 6pt round tint dot, 8 from the stamp.

**Machine-tested:** every string a card draws — `CaptureCardText.stamp`, `.duration` and `.subtitle` are pinned in Tasks 2 and 12 with a fixed clock, which is spec tests 12 and 13. **Eyes-on:** manual checks 5 and 7.

**The summary arrives with the list.** `CaptureSummary.noteSummary` is the opening of the newest note's summary, clipped server-side, and one `listCaptures` fills every row with it. The other route to the same sentence is `fetchCapture(id:)` per row — nine round trips and nine transcripts to draw nine lines of text. Nil is not a blank line: `CaptureCardText.subtitle(for:)` answers the status wording instead.

- [ ] **Step 1: Write the view**

No failing test first, for Task 9's reason. The card's words are already covered; what is left is layout.

```swift
import MurmurKit
import SwiftUI

/// The middle pane: one card per lecture in the selected folder.
///
/// Every string is `Text(verbatim:)`. A lecture's title is whatever the server stored, which on a
/// Mac recording is derived from the app that was in front — untrusted enough that markdown
/// interpretation is not something to leave switched on.
struct LectureList: View {

    let heading: ListHeading
    let captures: Load<[CaptureSummary]>
    @Binding var selectedCaptureId: String?
    let onRetry: () -> Void

    /// Not `private`, and that is a compiler requirement rather than a preference: the synthesised
    /// memberwise initialiser takes the lowest access level of any stored property, so a
    /// `private let palette` would make `init` private to this file and unreachable from
    /// `LibraryWindow.swift`. Defaulted, so no caller passes it.
    let palette = MurmurPalette.warm

    /// Read once per rebuild rather than per row, so every stamp in one pass of the list is
    /// relative to the same instant — otherwise a list drawn across midnight could say `TODAY` on
    /// one card and `YESTERDAY` on the one above it for the same lecture.
    let now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headingRow
            content
        }
        .background(palette.paper)
    }

    /// 74 above, which is the drawn inset from the window's top edge — the titlebar is transparent
    /// and the content runs under it, so the number is literal rather than measured from below the
    /// chrome.
    private var headingRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: heading.title)
                .murmurText(.listHeading)
                .foregroundStyle(palette.inkDark)
            Spacer(minLength: 8)
            // Only when there honestly is one: a folder's count is the server's `captureCount`,
            // and `All lectures` has none.
            if let count = heading.count {
                Text(verbatim: count == 1 ? "1 lecture" : "\(count) lectures")
                    .murmurText(.rowCount)
                    .foregroundStyle(palette.inkDarkMuted)
            }
        }
        .padding(.top, 74)
        .padding(.bottom, 20)
        .padding(.horizontal, 24)
    }

    @ViewBuilder
    private var content: some View {
        switch captures {
        case .idle, .loading:
            centred { ProgressView().controlSize(.small) }
        case .failed(let failure):
            centred {
                VStack(spacing: 10) {
                    Text(verbatim: failure)
                        .murmurText(.homeWorkingDetail)
                        .foregroundStyle(palette.inkDarkMuted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Retry", action: onRetry)
                }
                .padding(.horizontal, 24)
            }
        case .loaded(let items) where items.isEmpty:
            // Loaded and empty. **Not a spinner and not an error** — "this folder is empty" is a
            // screen of its own, and the model's `.loaded([])` is what keeps it distinguishable.
            centred {
                Text(verbatim: "No lectures in here yet.")
                    .murmurText(.homeWorkingDetail)
                    .foregroundStyle(palette.inkDarkMuted)
            }
        case .loaded(let items):
            List(selection: $selectedCaptureId) {
                ForEach(items) { capture in
                    card(capture)
                        .tag(capture.id)
                        .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 12))
                        .listRowSeparator(.hidden)
                        // The drawn selected fill, on the drawn radius, rather than the system's
                        // rectangle. A `List` is still what draws the rows, for the keyboard
                        // navigation and VoiceOver that piece 4 is unwilling to rewrite.
                        .listRowBackground(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(capture.id == selectedCaptureId ? palette.paperRaised : .clear)
                                .padding(.horizontal, 12)
                        )
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func card(_ capture: CaptureSummary) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                // `forFolder(id:)` and not `derived(from:)`: a capture may genuinely be unfiled,
                // and `.none` is the answer for that — which is the distinction `Folder`'s own
                // `displayTint` deliberately does not have.
                Circle()
                    .fill(palette.dot(for: FolderTint.forFolder(id: capture.folderId)))
                    .frame(width: 6, height: 6)

                Text(verbatim: CaptureCardText.stamp(for: capture.startedAt, now: now, style: .full))
                    .murmurText(.stamp)
                    .foregroundStyle(palette.inkDarkMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: CaptureCardText.duration(seconds: capture.durationSeconds))
                    .murmurText(.cardDuration)
                    .foregroundStyle(palette.inkDarkMuted)
            }

            Text(verbatim: capture.title)
                .murmurText(.lectureTitle)
                .foregroundStyle(palette.inkDark)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            // The note's opening line where there is one, and what is happening to the lecture
            // where there is not. Two lines at 368 points wide, so the truncation a reader sees is
            // this view's own tail rather than the server's clip.
            Text(verbatim: CaptureCardText.subtitle(for: capture))
                .murmurText(.cardSubtitle)
                .foregroundStyle(palette.inkDarkMuted)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 15)
    }

    private func centred<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack { Spacer(); content(); Spacer() }
            .frame(maxWidth: .infinity)
    }
}
```

- [ ] **Step 2: Verify it compiles**

Run: `swift test`
Expected: green at the existing count.

- [ ] **Step 3: Commit**

```bash
git add Sources/MurmurCore/UI/Library/LectureList.swift
git commit -m "feat(mac): the lecture list, each row carrying its note's opening line" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 11: `NoteSectionViews` — the note body, from `11G-0`

**Files:**
- Modify: `Sources/MurmurKit/Capture/CaptureCardText.swift` — one more function
- Modify: `Tests/MurmurTests/CaptureCardTextTests.swift` — its tests
- Modify: `Tests/MurmurTests/NoteSectionOrderTests.swift` — one test, for the Mac renderer's contract
- Create: `Sources/MurmurCore/UI/Library/NoteSectionViews.swift`

**Interfaces:**
- Consumes: `NoteSections.Section`, `.OutlineItem`, `.ActionItem`, `.Definition`, `.ExamQuestion`, `SubjectSection`, `SubjectItem`, `SubjectField`, `SectionCatalogue.heading(for:)`, `SectionCatalogue.fieldOrder(for:)`; `MurmurPalette.warm`; `MurmurType.eyebrow`, `.noteBody`, `.itemTitle`, `.itemBody`, `.questionText`, `.fieldLabel`, `.fieldValue`, `.marker`, `.markerNumber`, `.trailingValue`, `.calloutStatement`, `.homeWorkingDetail` (the action item's owner line).
- Produces:
  - `CaptureCardText.timestamp(ms: Int) -> String`
  - `struct NoteSectionView: View` with `init(_ section: NoteSections.Section)`

**`11G-0` is the source of truth for this surface and the spec does not describe it.** Numbers, transcribed: artboard 824 wide, 44 block and 76 inline padding, 38 between sections; within a section 18 between the heading and each row. Eyebrow 12/16 Inter 600 +0.07em `inkDarkMuted`, upper case. Outline: 12 gap, timestamp lane, 7 between heading and points. Definitions: 6 between term and body, 18 bottom padding, 1px `hairlineLight` rule under all but the last. Practice questions: 18 gap, 26pt number lane in `accent`, 10 between question and answer, answer block radius 10 with 14/18 padding on `paperRaised`. Action items: 29 gap, a 15×15 marker at radius 4 with a 1.5px `hairlineLight` border offset 6 down, an 88pt trailing slot. Generic record card: `paperRaised`, radius 12, 22 block and 26 inline padding, 14 between rows, a 62pt label lane with 18 gap.

**The marker lane and the reserved trailing slot are the layout rule, and they are easy to lose.** Every repeated row in a section puts its marker in a lane of a fixed width so that body text starts on one vertical line, and puts any trailing value in a slot that **keeps its width when it is empty**. The artboard draws the empty case on purpose — its third action item has no due date and its slot is still there. In SwiftUI that means `.frame(width:, alignment:)` on the lane and on the slot, applied unconditionally, with the content inside being what is conditional. A `Spacer()` and a `gap` will not do it: the column drifts with the length of the text beside it.

**Machine-tested:** `CaptureCardText.timestamp(ms:)`; the reading order and the derived heading for an unknown key, in `NoteSectionOrderTests`. **Eyes-on:** every lane and every inset — manual checks 8, 9 and 10.

- [ ] **Step 1: Write the failing tests for the timestamp and the renderer's contract**

Append to `Tests/MurmurTests/CaptureCardTextTests.swift`:

```swift
    // MARK: - An outline item's timestamp

    /// `mm:ss`, zero-padded, so a column of them lines up — the outline's marker lane.
    func testATimestampIsMinutesAndSeconds() {
        XCTAssertEqual(CaptureCardText.timestamp(ms: 250_000), "04:10")
        XCTAssertEqual(CaptureCardText.timestamp(ms: 0), "00:00")
        XCTAssertEqual(CaptureCardText.timestamp(ms: 2_822_000), "47:02")
    }

    /// Past an hour it grows a field rather than reporting `91:05`, which is a number the reader
    /// has to divide — the same argument `duration(seconds:)` makes.
    func testATimestampPastAnHourGrowsAField() {
        XCTAssertEqual(CaptureCardText.timestamp(ms: 3_661_000), "1:01:01")
    }

    /// Guarded rather than trusted, exactly as `duration(seconds:)` is: a negative `startMs` would
    /// otherwise print `-1:-10` once the format string got hold of it.
    func testANegativeTimestampIsZero() {
        XCTAssertEqual(CaptureCardText.timestamp(ms: -5_000), "00:00")
    }
```

Append to `Tests/MurmurTests/NoteSectionOrderTests.swift`:

```swift
    /// What the Mac's renderer is handed for a key this build has never heard of: a `.subject`
    /// case, carrying its records, under a **derived** heading.
    ///
    /// Spec test 9. `testAnUnknownSectionReadsLastRatherThanNotAtAll` above already pins the
    /// *order*; this pins the *shape and the words*, which is what the renderer switches on — a
    /// generic case and a heading, never a drop. `isKnown` is asked as well because a derived
    /// heading can legitimately equal a written one, so equality alone would not prove the
    /// fallback ran.
    ///
    /// There is no Mac-specific assertion to make about reading order (spec test 8):
    /// `NoteSections` is platform-neutral, so there is exactly one order and
    /// `testAMathsNotePutsItsQuestionsAfterTheMaterialTheyTest` is it. Writing a Mac copy would
    /// create a second expectation that could drift from the first.
    func testAnUnknownKeyReachesTheRendererAsASubjectSectionWithADerivedHeading() throws {
        let sections = try JSONDecoder().decode(NoteSections.self, from: Data("""
        {"practicalWriteUps":[{"apparatus":"Bunsen burner","method":"Heat gently"}]}
        """.utf8))

        guard case .subject(let section) = try XCTUnwrap(sections.inReadingOrder.first) else {
            return XCTFail("an unknown key must arrive as .subject, not be dropped")
        }
        XCTAssertEqual(section.key, "practicalWriteUps")
        XCTAssertEqual(section.items.count, 1)
        XCTAssertFalse(SectionCatalogue.isKnown("practicalWriteUps"))
        XCTAssertEqual(SectionCatalogue.heading(for: "practicalWriteUps"), "Practical write ups")
    }
```

- [ ] **Step 2: Run to verify they fail**

```bash
swift test --filter CaptureCardTextTests
swift test --filter NoteSectionOrderTests
```
Expected: the first fails to build with `error: type 'CaptureCardText' has no member 'timestamp'`. The second **passes already** — `NoteSections` has carried this behaviour since the phone's note screen, and the test is being added because the Mac now depends on it and nothing was asserting the case shape. Say so in the report rather than presenting it as a fix.

- [ ] **Step 3: Write the timestamp**

Append inside `enum CaptureCardText`, after `eyebrow(...)`:

```swift
    /// `04:10` — where in the recording an outline item begins.
    ///
    /// Zero-padded minutes so a column of these lines up in the outline's marker lane; tabular
    /// figures do the rest. Past an hour it grows a field rather than reporting `91:05`, which is
    /// a number the reader has to divide — the same argument `duration(seconds:)` makes about
    /// `80 min`.
    ///
    /// Guarded, for `duration(seconds:)`'s reason: `OutlineItem.startMs` is optional and
    /// server-supplied, and a negative value would otherwise print `-1:-10`.
    public static func timestamp(ms: Int) -> String {
        let total = max(0, ms) / 1000
        let minutes = total / 60
        let seconds = total % 60
        if minutes < 60 { return String(format: "%02d:%02d", minutes, seconds) }
        return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds)
    }
```

- [ ] **Step 4: Run to verify they pass**

```bash
swift test --filter CaptureCardTextTests
MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
```
Expected: green on both.

- [ ] **Step 5: Write the section views**

`Sources/MurmurCore/UI/Library/NoteSectionViews.swift`:

```swift
import MurmurKit
import SwiftUI

/// One section of a note, drawn.
///
/// Switches over `NoteSections.Section`, which is exhaustive — a seventh typed section becomes a
/// compile error here rather than a section that silently stops being drawn. The order the
/// sections arrive in is `inReadingOrder`'s and is **not** this view's business.
///
/// Drawn from the Paper artboard "Note sections — Desktop" (`11G-0`), which is newer than the
/// design spec and is the authority for every number below. The spec describes the detail pane's
/// header and its summary; it does not describe this.
///
/// ### The layout rule, which is deliberate
///
/// Within a section, repeated rows share a **marker lane** of a fixed width — the outline's
/// timestamp, the question's number, the action item's square, the generic record's field label —
/// so every row's body text starts on one vertical line. Any trailing value sits in a slot that
/// **keeps its width when it is empty**, so the due dates form a column. Both are
/// `.frame(width:alignment:)` applied unconditionally with the content inside being what is
/// conditional; a `Spacer()` and a gap would let the column drift with the length of the text
/// beside it. The artboard draws an empty trailing slot on purpose, on its third action item.
///
/// ### Everything here is untrusted text
///
/// `Text(verbatim:)` throughout. These strings are a model's output over a transcript of a
/// stranger's voice, and `Text(_:)`'s `LocalizedStringKey` initialiser interprets markdown: a
/// lecturer who says "open bracket, click here" must not get a link.
struct NoteSectionView: View {

    let section: NoteSections.Section

    private let palette = MurmurPalette.warm

    init(_ section: NoteSections.Section) {
        self.section = section
    }

    var body: some View {
        switch section {
        case .summary(let text):
            // No heading. The summary is the note's opening paragraph and `UC-0` draws it as one —
            // an eyebrow reading `SUMMARY` above the first thing on the page says nothing. Every
            // other section gets its catalogue heading.
            Text(verbatim: text)
                .murmurText(.noteBody)
                .foregroundStyle(palette.bodyInk)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

        case .keyPoints(let points):
            // The one section with no drawn treatment on any artboard. Built from the same lane
            // rule as the rest: a 7pt accent dot in a fixed lane, body text beside it — the mark
            // the home pane's footer uses, at the size it uses.
            shell("keyPoints") {
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    HStack(alignment: .top, spacing: 14) {
                        lane(width: 9) {
                            Circle().fill(palette.accent).frame(width: 7, height: 7)
                                .padding(.top, 9)
                        }
                        bodyText(point)
                    }
                }
            }

        case .outline(let items):
            shell("outline") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 12) {
                        // The lane is reserved whether or not the server sent a `startMs`, which
                        // is what keeps the headings of a mixed outline on one line.
                        lane(width: 46, alignment: .leading) {
                            if let startMs = item.startMs {
                                Text(verbatim: CaptureCardText.timestamp(ms: startMs))
                                    .murmurText(.marker)
                                    .foregroundStyle(palette.inkDarkMuted)
                            }
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            Text(verbatim: item.heading)
                                .murmurText(.itemTitle)
                                .foregroundStyle(palette.inkDark)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(Array(item.points.enumerated()), id: \.offset) { _, point in
                                bodyText(point)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .definitions(let definitions):
            shell("definitions") {
                ForEach(Array(definitions.enumerated()), id: \.offset) { index, definition in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: definition.term)
                            .murmurText(.itemTitle)
                            .foregroundStyle(palette.inkDark)
                        bodyText(definition.definition)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // The rule goes under every definition but the last, as drawn: a trailing
                    // hairline above the next section's heading would read as that heading's.
                    .padding(.bottom, index == definitions.count - 1 ? 0 : 18)
                    .overlay(alignment: .bottom) {
                        if index != definitions.count - 1 {
                            Rectangle().fill(palette.hairlineLight).frame(height: 1)
                        }
                    }
                }
            }

        case .examQuestions(let questions):
            shell("examQuestions") {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    HStack(alignment: .top, spacing: 18) {
                        lane(width: 26, alignment: .leading) {
                            Text(verbatim: String(format: "%02d", index + 1))
                                .murmurText(.markerNumber)
                                .foregroundStyle(palette.accent)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Text(verbatim: question.question)
                                .murmurText(.questionText)
                                .foregroundStyle(palette.inkDark)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(verbatim: question.answer)
                                .murmurText(.itemBody)
                                .foregroundStyle(palette.bodyInkSecondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 14)
                                .padding(.horizontal, 18)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(palette.paperRaised)
                                )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .actionItems(let items):
            shell("actionItems") {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 29) {
                        // A **static marker**, not a checkbox. Nothing on `ActionItem` records
                        // completion and this window writes nothing, so a square that could be
                        // clicked and would forget is worse than a square that is a bullet.
                        lane(width: 15) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(palette.hairlineLight, lineWidth: 1.5)
                                .frame(width: 15, height: 15)
                                .padding(.top, 6)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            bodyText(item.text)
                            // The artboard has no slot for an owner, and the field carries content.
                            // Degradation over discarding: a muted second line rather than a drop.
                            if let owner = item.owner, !owner.isEmpty {
                                Text(verbatim: owner)
                                    .murmurText(.homeWorkingDetail)
                                    .foregroundStyle(palette.inkDarkMuted)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Reserved whether or not there is a date. This is the column.
                        lane(width: 88, alignment: .trailing) {
                            if let dueDate = item.dueDate, !dueDate.isEmpty {
                                Text(verbatim: dueDate)
                                    .murmurText(.trailingValue)
                                    .foregroundStyle(palette.inkDarkMuted)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
            }

        case .subject(let subject):
            SubjectSectionView(subject)
        }
    }

    // MARK: - Pieces

    /// A section's heading and its rows.
    ///
    /// The heading is `SectionCatalogue.heading(for:)`, upper-cased — **not** a string written
    /// here. That is what makes the Mac and the phone agree, and it is why `actionItems` draws
    /// `ACTION ITEMS` where the artboard wrote `TO DO`: two platforms disagreeing about a heading
    /// is a worse outcome than one wrong word, and the catalogue is the single place to change it.
    /// An unknown key arrives here with a derived heading and is drawn like any other.
    @ViewBuilder
    private func shell<Content: View>(
        _ key: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(verbatim: SectionCatalogue.heading(for: key).uppercased())
                .murmurText(.eyebrow)
                .foregroundStyle(palette.inkDarkMuted)
            content()
        }
    }

    /// Body text at the section's reading size.
    ///
    /// Not named `body`: `View`'s requirement is a property of that name, and a method beside it
    /// is a needless question for the next reader even where the compiler allows it.
    private func bodyText(_ text: String) -> some View {
        Text(verbatim: text)
            .murmurText(.itemBody)
            .foregroundStyle(palette.bodyInk)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A fixed-width lane or trailing slot. **Applied whether or not it has content**, which is
    /// the whole mechanism — see the layout rule above.
    private func lane<Content: View>(
        width: CGFloat, alignment: Alignment = .center, @ViewBuilder content: () -> Content
    ) -> some View {
        content().frame(width: width, alignment: alignment)
    }
}

/// A section with no typed shape here: twenty keys from the six subject templates, plus whatever a
/// future subject adds.
///
/// One generic renderer rather than twenty views, for `SubjectSection`'s own reason: twenty bespoke
/// types would be twenty chances to miss one, and a key this build has never heard of must still
/// reach the reader.
private struct SubjectSectionView: View {

    let subject: SubjectSection

    private let palette = MurmurPalette.warm

    init(_ subject: SubjectSection) {
        self.subject = subject
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(verbatim: SectionCatalogue.heading(for: subject.key).uppercased())
                .murmurText(.eyebrow)
                .foregroundStyle(palette.inkDarkMuted)

            ForEach(Array(subject.items.enumerated()), id: \.offset) { _, item in
                switch item {
                case .text(let text):
                    // `themes` and `watchOut` arrive as lists of bare strings. The enum is why
                    // this case cannot be forgotten.
                    Text(verbatim: text)
                        .murmurText(.itemBody)
                        .foregroundStyle(palette.bodyInk)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .record(let fields) where subject.key == "results":
                    keyResult(fields)
                case .record(let fields):
                    record(fields)
                }
            }
        }
    }

    /// The accent-bordered callout `UC-0` draws.
    ///
    /// **This is the resolution of a contradiction in the spec**, which calls the key result one of
    /// "the six typed cases". It is not: `results` is a `SubjectSection` with the catalogue fields
    /// `name`, `statement`, `conditions`, so the drawn treatment has to live on this side of the
    /// switch. Keyed on `subject.key == "results"` and nothing else, so the twenty other keys are
    /// unaffected.
    ///
    /// All three fields survive. `name` becomes the eyebrow and falls back to `KEY RESULT` — the
    /// artboard's own words — when the record has no name; `statement` is the body, falling back to
    /// the first field that is not the name so a malformed record still shows something; anything
    /// else is drawn beneath as a labelled muted line rather than dropped.
    private func keyResult(_ fields: [SubjectField]) -> some View {
        let name = value("name", in: fields)
        let statement = value("statement", in: fields)
            ?? fields.first { $0.label != "name" }?.value
        let rest = fields.filter { $0.label != "name" && $0.label != "statement" }

        return VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: (name ?? "Key result").uppercased())
                .murmurText(.eyebrow)
                .foregroundStyle(palette.accent)
            if let statement {
                Text(verbatim: statement)
                    .murmurText(.calloutStatement)
                    .foregroundStyle(palette.inkDark)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(rest.enumerated()), id: \.offset) { _, field in
                Text(verbatim: field.value)
                    .murmurText(.fieldValue)
                    .foregroundStyle(palette.bodyInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.paperRaised)
        )
        .overlay(alignment: .leading) {
            // 3px, as drawn. `clipShape` so the border follows the card's radius rather than
            // sticking out past its corners.
            Rectangle().fill(palette.accent).frame(width: 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// One labelled record, drawn as `11G-0`'s Diagrams card.
    ///
    /// The first field in catalogue order is the record's title and loses its label — `title`,
    /// `name`, `term`, `question`, `problem`, `choice` all read as headings rather than as values.
    /// Every remaining field keeps its label, in the 62pt lane, upper-cased. The fields arrive
    /// already in catalogue order from `NoteSections.sweep`, so this view does no sorting; it is
    /// also why a record whose fields were all unrenderable never reaches here at all — `sweep`
    /// skips it, which is the spec's "a section with a malformed item shape is skipped".
    ///
    /// **This is also the diagrams renderer.** The backend's `diagrams` emits title, axes, curves
    /// and shift as *words*, by design, so a diagram can be redrawn from the notes alone. It emits
    /// no geometry, and the artboard's hand-drawn radian circle has no data behind it.
    private func record(_ fields: [SubjectField]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title = fields.first {
                Text(verbatim: title.value)
                    .murmurText(.itemTitle)
                    .foregroundStyle(palette.inkDark)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Array(fields.dropFirst().enumerated()), id: \.offset) { _, field in
                HStack(alignment: .top, spacing: 18) {
                    Text(verbatim: SectionCatalogue.derivedHeading(for: field.label).uppercased())
                        .murmurText(.fieldLabel)
                        .foregroundStyle(palette.inkDarkMuted)
                        .frame(width: 62, alignment: .leading)
                    Text(verbatim: field.value)
                        .murmurText(.fieldValue)
                        .foregroundStyle(palette.bodyInk)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 26)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.paperRaised)
        )
    }

    private func value(_ label: String, in fields: [SubjectField]) -> String? {
        fields.first { $0.label == label }?.value
    }
}
```

`SectionCatalogue.derivedHeading(for:)` is reused for a *field* label — `appliesWhen` becomes `APPLIES WHEN` — which is the same camel-case-to-words problem the catalogue already solved. Do not write a second one.

- [ ] **Step 6: Verify it compiles and the suites pass**

```bash
swift test
MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
```
Expected: green on both; `swift test`'s count up by five.

- [ ] **Step 7: Commit**

```bash
git add Sources/MurmurKit/Capture/CaptureCardText.swift Sources/MurmurCore/UI/Library/NoteSectionViews.swift \
  Tests/MurmurTests/CaptureCardTextTests.swift Tests/MurmurTests/NoteSectionOrderTests.swift
git commit -m "feat(mac): draw a note's sections, with an unknown key under a derived heading" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 12: `NoteDetailPane`

**Files:**
- Create: `Sources/MurmurCore/UI/Library/NoteDetailPane.swift`

**Interfaces:**
- Consumes: `CaptureDetail`, `NoteSections.inReadingOrder`, `CaptureCardText.eyebrow(folderName:stamp:durationSeconds:locale:)` and `.stamp(for:now:style:)` (Task 2), `FolderTint.forFolder(id:)`; `NoteSectionView(_:)` (Task 11); `MurmurPalette.warm`; `MurmurType.eyebrow`, `.noteTitle`, `.noteBody`, `.itemBody`, `.homeWorkingDetail`.
- Produces: `struct NoteDetailPane: View`, reached through its synthesised memberwise initialiser `NoteDetailPane(detail: CaptureDetail, folderName: String?, isShowingTranscript: Bool, regenerationNote: String?)`.

Drawn in `UC-0`: header 34 from the top with a 14 gap and 76 inline; eyebrow row 9 gap with a 7×7 round tint dot; title 42/47 at -0.035em; body 34 below the header, 26 between sections, 76 inline.

**Machine-tested:** the eyebrow's words (Task 2), the reading order and the unknown key (Task 11), the transcript control's availability and the note-failure-is-not-a-load-failure rule (Task 7). **Eyes-on:** the insets, the 42pt title not wrapping to three lines at the 560 minimum — manual checks 8 and 11.

**Transcript is a toggle, not a sheet.** It swaps the body in the same column with the header and the toolbar unchanged. A note and its transcript are two readings of one thing, and a modal over the top makes comparing them a sequence of dismissals.

**A failure and a note are shown together, not either/or.** `noteFailure` non-nil with `notes` still populated is a *regeneration* that failed, and `noteFailure` is documented as the only difference between the screen before that press and after it. A view that replaced the note with an error would destroy the thing the user came for.

- [ ] **Step 1: Write the view**

```swift
import MurmurKit
import SwiftUI

/// The right pane with a lecture open: its eyebrow, its title, and either its note or its
/// transcript.
///
/// Everything drawn here is server text and uses `Text(verbatim:)`. The transcript especially: it
/// is the one string in this product that a stranger's voice can reach, and `Text(_:)` runs its
/// argument through `LocalizedStringKey`, which interprets markdown.
struct NoteDetailPane: View {

    let detail: CaptureDetail
    /// Nil for an unfiled lecture, and nil while the folder list has not arrived — both draw one
    /// eyebrow component fewer rather than a placeholder.
    let folderName: String?
    let isShowingTranscript: Bool
    /// What the Regenerate button has to say, if anything. Drawn under the title rather than in
    /// the toolbar, because it is a sentence and a toolbar is not where sentences go.
    let regenerationNote: String?

    /// Not `private`, and that is a compiler requirement rather than a preference: the synthesised
    /// memberwise initialiser takes the lowest access level of any stored property, so a
    /// `private let palette` would make `init` private to this file and unreachable from
    /// `LibraryWindow.swift`. Defaulted, so no caller passes it.
    let palette = MurmurPalette.warm
    let now = Date()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if let failure = detail.noteFailure, !failure.isEmpty {
                    failureBanner(failure).padding(.top, 26).padding(.horizontal, 76)
                }
                noteOrTranscript(for: detail).padding(.top, 34).padding(.horizontal, 76)
            }
            .padding(.bottom, 56)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.paper)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Circle()
                    .fill(palette.dot(for: FolderTint.forFolder(id: detail.folderId)))
                    .frame(width: 7, height: 7)
                // Folder, day, length. **No `RECORDED ON THIS MAC`** — `CaptureDetail` has `type`
                // and no `source`, and the clause is dropped rather than guessed. See
                // `CaptureCardText.eyebrow`, which is where that stays dropped.
                Text(verbatim: CaptureCardText.eyebrow(
                    folderName: folderName,
                    stamp: CaptureCardText.stamp(for: detail.startedAt, now: now, style: .compact),
                    durationSeconds: detail.durationSeconds
                ))
                .murmurText(.eyebrow)
                .foregroundStyle(palette.inkDarkMuted)
            }

            Text(verbatim: detail.title)
                .murmurText(.noteTitle)
                .foregroundStyle(palette.inkDark)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let regenerationNote {
                Text(verbatim: regenerationNote)
                    .murmurText(.homeWorkingDetail)
                    .foregroundStyle(palette.accent)
            }
        }
        .padding(.top, 34)
        .padding(.horizontal, 76)
    }

    /// Why the last attempt to write notes gave up, above whatever notes are already there.
    ///
    /// No artboard draws this, so it is built from the key-result callout's construction — the same
    /// radius, padding and 3px left border — in `recording`, which is this product's one warm
    /// alarm colour. Building it as a new shape would have made the one unplanned state on the
    /// screen the one that looks like it came from somewhere else.
    ///
    /// The sentence is safe to render: the server derives it from a closed set in
    /// `notes/failure.ts` and it is never `note_jobs.last_error`, which is operator-facing text
    /// assembled from provider SDK messages.
    private func failureBanner(_ failure: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: detail.hasNotes ? "NEW VERSION FAILED" : "NOTES DID NOT GENERATE")
                .murmurText(.eyebrow)
                .foregroundStyle(palette.recording)
            Text(verbatim: failure)
                .murmurText(.itemBody)
                .foregroundStyle(palette.bodyInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.paperRaised)
        )
        .overlay(alignment: .leading) { Rectangle().fill(palette.recording).frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Body

    /// Not named `body`, for `NoteSectionViews`' reason: `View`'s requirement is the property of
    /// that name.
    @ViewBuilder
    private func noteOrTranscript(for detail: CaptureDetail) -> some View {
        if isShowingTranscript {
            // Same column, same header, same toolbar. The toggle is owned by the model so the
            // toolbar button and this view cannot disagree about which is showing.
            Text(verbatim: detail.transcript?.fullText ?? "")
                .murmurText(.noteBody)
                .foregroundStyle(palette.bodyInk)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let sections = detail.latestNotes?.sections, !sections.isEmpty {
            VStack(alignment: .leading, spacing: 26) {
                // `inReadingOrder` interleaves the typed and the generic sections through
                // `SectionCatalogue`, which is why a maths note's practice questions come after
                // the worked examples they test. The order is **not** this view's business, and
                // `NoteSectionOrderTests` is where it is pinned — for both platforms at once,
                // since the type is platform-neutral.
                ForEach(Array(sections.inReadingOrder.enumerated()), id: \.offset) { _, section in
                    NoteSectionView(section)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // The normal state for a lecture recorded four minutes ago. Not an error, and this
            // branch is also what a note whose every section was malformed falls into — which is
            // correct: `NoteSections` skips a bad item rather than failing the note, so "nothing
            // to show" and "nothing yet" are the same screen.
            Text(verbatim: "The notes for this lecture haven't been written yet.")
                .murmurText(.itemBody)
                .foregroundStyle(palette.inkDarkMuted)
        }
    }
}
```

- [ ] **Step 2: Verify it compiles**

Run: `swift test`
Expected: green at the existing count.

- [ ] **Step 3: Commit**

```bash
git add Sources/MurmurCore/UI/Library/NoteDetailPane.swift
git commit -m "feat(mac): the note pane, with a failed generation shown above the note it kept" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 13: `HomePane` — the detail pane with nothing selected, from `13J-0`

**Files:**
- Create: `Sources/MurmurCore/UI/Library/HomePane.swift`

**Interfaces:**
- Consumes: `HomePaneText` (Task 3) — `eyebrow(for:calendar:locale:)`, `working(_:)`, `recent(_:limit:)`, `headline(_:)`, `subhead(_:)`, `workingLine(for:folderName:)`, `footer`; `CaptureCardText.subtitle(for:)`, `.stamp(for:now:style:)`, `.duration(seconds:)`; `FolderTint.forFolder(id:)`; `MurmurPalette.warm`; `MurmurType.homeEyebrow`, `.homeHeadline`, `.homeSubhead`, `.eyebrow`, `.homeWorkingTitle`, `.homeWorkingDetail`, `.homeRecentTitle`, `.homeRecentSummary`, `.homeRecentTrailing`, `.homeFooter`.
- Produces: `struct HomePane: View`, reached through its synthesised memberwise initialiser `HomePane(captures: [CaptureSummary], folderName: (String?) -> String?, onSelect: (String) -> Void)`.

**`13J-0` is the source of truth for this surface and the spec does not describe it.** Numbers, transcribed: artboard 824 wide, 72 above and 56 below, 76 inline, 46 between groups; the greeting block 16 between its three lines, headline capped at 600 wide and the subhead at 560. "Still working" is a `paperRaised` card at radius 12 with 8 block padding and 2 between rows; each row 14 block and 22 inline, 14 gap, a 9pt round dot 8 down, 3 between its two lines, and a **44pt trailing slot**. "Recent" rows are 20-deep with a 1px `hairlineLight` rule under all but the last, 14 gap, a 9pt dot, 4 between title and summary, and a trailing value that shrinks to its content. The footer sits above a 1px top rule with 26 of padding, a 7pt `accent` dot, 12 gap, and text capped at 520.

**The two reserved slots are the layout rule again, and the artboard draws the empty case itself:** its second working row has nothing in the 44pt trailing slot, because the `62%` drawn on the first row has no field behind it — `CaptureSummary` carries no progress. The slot stays, so the rows keep a right-hand column the moment anything ever fills it.

**Machine-tested:** every word and every grouping decision, by `HomePaneTextTests` (Task 3) and `CaptureCardTextTests` (Task 2). **Eyes-on:** the lanes and the insets — manual check 12.

- [ ] **Step 1: Write the view**

```swift
import MurmurKit
import SwiftUI

/// What fills the detail pane when no lecture is selected.
///
/// Drawn as "Home — detail pane" (`13J-0`) in the Paper file, which is **newer than the design
/// spec and is the authority for this surface**. Every word and every grouping rule is
/// `HomePaneText`'s, in MurmurKit, where a test can reach it; this file is the drawing.
///
/// Built from the lecture list the window already has, so it costs no extra call. With nothing
/// loaded it draws its greeting over an empty library, which `HomePaneText.headline([])` has words
/// for.
struct HomePane: View {

    let captures: [CaptureSummary]
    /// Resolved by the model from the folder list; nil for an unfiled lecture and nil while the
    /// folder list has not arrived.
    let folderName: (String?) -> String?
    let onSelect: (String) -> Void

    /// Not `private`, and that is a compiler requirement rather than a preference: the synthesised
    /// memberwise initialiser takes the lowest access level of any stored property, so a
    /// `private let palette` would make `init` private to this file and unreachable from
    /// `LibraryWindow.swift`. Defaulted, so no caller passes it.
    let palette = MurmurPalette.warm
    let now = Date()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 46) {
                greeting
                if !HomePaneText.working(captures).isEmpty { stillWorking }
                if !HomePaneText.recent(captures).isEmpty { recent }
                footer
            }
            .padding(.top, 72)
            .padding(.bottom, 56)
            .padding(.horizontal, 76)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.paper)
    }

    // MARK: - Greeting

    private var greeting: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: HomePaneText.eyebrow(for: now))
                .murmurText(.homeEyebrow)
                .foregroundStyle(palette.inkDarkMuted)
            Text(verbatim: HomePaneText.headline(captures))
                .murmurText(.homeHeadline)
                .foregroundStyle(palette.inkDark)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 600, alignment: .leading)
            Text(verbatim: HomePaneText.subhead(captures))
                .murmurText(.homeSubhead)
                .foregroundStyle(palette.bodyInkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560, alignment: .leading)
        }
    }

    // MARK: - Still working

    private var stillWorking: some View {
        VStack(alignment: .leading, spacing: 16) {
            groupEyebrow("STILL WORKING")
            VStack(spacing: 2) {
                ForEach(HomePaneText.working(captures)) { capture in
                    workingRow(capture)
                }
            }
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.paperRaised)
            )
        }
    }

    private func workingRow(_ capture: CaptureSummary) -> some View {
        Button {
            onSelect(capture.id)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                dot(for: capture, transcribing: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: capture.title)
                        .murmurText(.homeWorkingTitle)
                        .foregroundStyle(palette.inkDark)
                        .lineLimit(1)
                    Text(verbatim: HomePaneText.workingLine(
                        for: capture, folderName: folderName(capture.folderId)
                    ))
                    .murmurText(.homeWorkingDetail)
                    .foregroundStyle(palette.inkDarkMuted)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // **Reserved and empty.** The artboard drew `62%` here and there is no progress
                // field on a `CaptureSummary`, so nothing goes in it — but the slot keeps its
                // width, which is what makes this a column rather than text that drifts. The
                // artboard's own second row draws it empty for the same reason.
                Color.clear.frame(width: 44, height: 1)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Recent

    private var recent: some View {
        VStack(alignment: .leading, spacing: 16) {
            groupEyebrow("RECENT")
            let rows = HomePaneText.recent(captures)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, capture in
                recentRow(capture, isLast: index == rows.count - 1)
            }
        }
    }

    private func recentRow(_ capture: CaptureSummary, isLast: Bool) -> some View {
        Button {
            onSelect(capture.id)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                dot(for: capture, transcribing: false)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: capture.title)
                        .murmurText(.homeRecentTitle)
                        .foregroundStyle(palette.inkDark)
                        .fixedSize(horizontal: false, vertical: true)
                    // The same one line the list draws, from the same function, so a lecture does
                    // not describe itself differently two panes apart.
                    Text(verbatim: CaptureCardText.subtitle(for: capture))
                        .murmurText(.homeRecentSummary)
                        .foregroundStyle(palette.bodyInkSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // `Today · 1h 32m`. The artboard wrote `Thu · 54m`; `CaptureCardText.stamp`
                // produces no weekday names and teaching it one would change what the phone draws
                // for a cosmetic difference on one pane.
                Text(verbatim: "\(CaptureCardText.stamp(for: capture.startedAt, now: now, style: .compact).capitalized) · \(CaptureCardText.duration(seconds: capture.durationSeconds))")
                    .murmurText(.homeRecentTrailing)
                    .foregroundStyle(palette.inkDarkMuted)
                    .fixedSize()
            }
            .padding(.bottom, isLast ? 0 : 20)
            .overlay(alignment: .bottom) {
                if !isLast { Rectangle().fill(palette.hairlineLight).frame(height: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Pieces

    private func groupEyebrow(_ text: String) -> some View {
        Text(verbatim: text)
            .murmurText(.eyebrow)
            .foregroundStyle(palette.inkDarkMuted)
    }

    /// The 9pt dot, 8 down so it sits on the first line's cap height.
    ///
    /// `recording` for a lecture the server is still working on, and the folder's own tint for one
    /// that is finished. Two colours rather than one because "running" and "filed" are different
    /// facts, and `recording` is already this product's colour for the first.
    private func dot(for capture: CaptureSummary, transcribing: Bool) -> some View {
        Circle()
            .fill(transcribing ? palette.recording : palette.dot(for: FolderTint.forFolder(id: capture.folderId)))
            .frame(width: 9, height: 9)
            .padding(.top, 8)
    }

    private var footer: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(palette.accent).frame(width: 7, height: 7).padding(.top, 8)
            Text(verbatim: HomePaneText.footer)
                .murmurText(.homeFooter)
                .foregroundStyle(palette.inkDarkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520, alignment: .leading)
        }
        .padding(.top, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(palette.hairlineLight).frame(height: 1) }
    }
}
```

- [ ] **Step 2: Verify it compiles**

Run: `swift test`
Expected: green at the existing count.

- [ ] **Step 3: Commit**

```bash
git add Sources/MurmurCore/UI/Library/HomePane.swift
git commit -m "feat(mac): a home pane that says what is still being written up" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 14: `LibraryWindow` — three columns and two toolbar controls

**Files:**
- Create: `Sources/MurmurCore/UI/Library/LibraryWindow.swift`

**Interfaces:**
- Consumes: `LibraryModel`, `LibrarySelection`, `Load`, `Regeneration` and `TranscriptAvailability` (Task 7); `FolderSidebar` (9); `LectureList` (10); `NoteDetailPane` (12); `HomePane` (13); `MurmurPalette.warm`. **Not** `MurmurType`: the two toolbar controls are plain `Button`s in native chrome, and `MurmurType.button` is the drawn 13/16 label for the fallback this task describes — moving them into the pane body if the titlebar bridge does not take.
- Produces: `struct LibraryWindow: View` with `public init(model: LibraryModel)`.

Column widths: **248** ideal for the sidebar, **368** for the list, and a floor of **560** for the detail so a 42pt title never wraps to three lines. SwiftUI persists column widths per window, and because `WindowPresenter` keeps the `NSWindow` alive (`isReleasedWhenClosed = false`) they survive closing and reopening within a launch. Across launches is not promised and this does not claim it.

**Machine-tested:** nothing new. **Eyes-on:** manual checks 5, 9, 11 and 13.

The Transcript and Regenerate buttons were drawn at the top right of the detail pane, 20 from the top — which is exactly the titlebar band. They become a `ToolbarItemGroup`, which lands them there natively. **This is the one mechanism in the plan that was not verified against a running app**: a SwiftUI `.toolbar` reaching an `NSWindow`'s titlebar depends on the window's content being installed as an `NSHostingController` rather than a bare `NSHostingView`, which is why Task 15 does that. If the controls do not appear in the titlebar, move them into the detail pane's own body at the drawn 20 top / 30 inline inset and say so in the commit — the spec's resolution for them was "lands them there natively", which is a convenience rather than a requirement.

- [ ] **Step 1: Write the view**

```swift
import MurmurKit
import SwiftUI

/// The Library window: folders, that folder's lectures, the selected lecture's note.
///
/// A `NavigationSplitView` and not a hand-built `HSplitView`, which is piece 4 of the design: it
/// gives the native sidebar material, draggable and remembered column widths, keyboard navigation
/// between panes and VoiceOver behaviour, none of it written. An `HSplitView` of three hand-styled
/// columns would match the artboard's flat `#F7F4F1` sidebar slightly better and would cost every
/// one of those things.
///
/// `public` because `WindowPresenter` builds it, and the presenter is `public` so the app target
/// can reach it.
public struct LibraryWindow: View {

    private let model: LibraryModel
    private let palette = MurmurPalette.warm

    public init(model: LibraryModel) {
        self.model = model
    }

    public var body: some View {
        NavigationSplitView {
            FolderSidebar(
                rows: model.sidebarRows,
                state: model.folders,
                selection: sidebarSelection,
                onRetry: { Task { await model.reloadFolders() } }
            )
            .navigationSplitViewColumnWidth(min: 200, ideal: 248, max: 320)
        } content: {
            LectureList(
                heading: model.listHeading,
                captures: model.captures,
                selectedCaptureId: captureSelection,
                onRetry: { Task { await model.reloadCaptures() } }
            )
            .navigationSplitViewColumnWidth(min: 300, ideal: 368, max: 460)
        } detail: {
            detailPane
                // 560 so a 42pt title never wraps to three lines, which is what makes the note
                // header read as a header rather than as a paragraph.
                .navigationSplitViewColumnWidth(min: 560, ideal: 824)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar { toolbar }
    }

    @ViewBuilder
    private var detailPane: some View {
        switch model.detail {
        case .idle:
            // Nothing selected. The home pane, drawn from the lecture list the window already has
            // — so it costs no call and says something true the moment the list arrives.
            HomePane(
                captures: model.captures.value ?? [],
                folderName: { model.folderName(for: $0) },
                onSelect: { id in Task { await model.select(captureId: id) } }
            )
        case .loading:
            centred { ProgressView().controlSize(.small) }
        case .failed(let failure):
            centred {
                VStack(spacing: 12) {
                    Text(verbatim: failure)
                        .foregroundStyle(palette.inkDarkMuted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    // Retries the one pane that failed. The sidebar and the list keep whatever
                    // they have, which is the point of three load states: a window that blanks on
                    // a dropped connection throws away a note the user was mid-way through.
                    Button("Retry") {
                        Task { await model.select(captureId: model.selectedCaptureId) }
                    }
                }
            }
        case .loaded(let detail):
            NoteDetailPane(
                detail: detail,
                folderName: model.folderName(for: detail.folderId),
                isShowingTranscript: model.isShowingTranscript,
                regenerationNote: model.regeneration.note
            )
        }
    }

    /// The two controls the artboard drew 20 from the top of the detail pane — which is the
    /// titlebar band, so they belong to the toolbar rather than to the pane's body.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            // **Disabled with a reason, never hidden.** A control that disappears says nothing
            // about why, and "still syncing" and "there isn't one" are different answers to the
            // same click — which is what `LibraryModel.transcript` carries.
            Button(model.isShowingTranscript ? "Note" : "Transcript") {
                model.isShowingTranscript.toggle()
            }
            .disabled(!model.transcript.isAvailable)
            .help(model.transcript.reason ?? "Read the transcript instead of the note")

            Button("Regenerate") {
                Task { await model.regenerate() }
            }
            .disabled(!model.canRegenerate)
            .help(model.regeneration.note ?? "Ask for a new set of notes")
        }
    }

    // MARK: - Bindings into an async model

    /// `List(selection:)` wants a `Binding`; the model's setters are `async`. Built by hand rather
    /// than with `@Bindable` because each set has to start a task, and because the optional a
    /// sidebar hands back on deselection must be ignored: there is always a selected slice of the
    /// library, and `All lectures` is it.
    private var sidebarSelection: Binding<LibrarySelection?> {
        Binding(
            get: { model.selection },
            set: { newValue in
                guard let newValue else { return }
                Task { await model.select(newValue) }
            }
        )
    }

    /// Here the nil **is** meaningful: deselecting a lecture closes it and shows the home pane.
    private var captureSelection: Binding<String?> {
        Binding(
            get: { model.selectedCaptureId },
            set: { newValue in Task { await model.select(captureId: newValue) } }
        )
    }

    private func centred<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack { Spacer(); content(); Spacer() }
            .frame(maxWidth: .infinity)
            .background(palette.paper)
    }
}
```

Note what this view does **not** do: it has no `.task { await model.load() }`. `WindowPresenter` keeps the `NSWindow` and its hosting controller alive across closes, so a `.task` would fire once per launch and never again — and the spec's promise is that the window **fetches on open**. The load is triggered from `WindowPresenter.library.show()` in Task 15 instead, which is the one place that knows an open has happened.

- [ ] **Step 2: Verify it compiles**

Run: `swift test`
Expected: green at the existing count. Nothing yet opens this window.

- [ ] **Step 3: Commit**

```bash
git add Sources/MurmurCore/UI/Library/LibraryWindow.swift
git commit -m "feat(mac): assemble the three panes into one resizable split view" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 15: Open it from the menu bar, and the Dock icon that follows

**Files:**
- Modify: `Sources/MurmurCore/UI/WindowPresenter.swift` — the whole file; see Step 2
- Modify: `Sources/MurmurCore/Core/AppState.swift` — one computed property, after `meetingSync` (around line 89)
- Modify: `Sources/MurmurCore/UI/MenuBarView.swift` — one button, above `Settings…` (around line 60)

**Interfaces:**
- Consumes: `LibraryWindow(model:)` (Task 14), `LibraryModel` (7), `LibraryActivation.policy(forOpen:)`, `MurmurWindow`, `ActivationPolicy` (8), `MurmurType.auditOnce()` (5), `LibraryReading` (4), `MacEnrolment.deviceKey`, `MacEnrolment.baseURL`, `MurmurAPIClient`.
- Produces: `WindowPresenter.library`; `WindowPresenter.applyActivationPolicy(excluding:)`; `AppState.libraryReader`.

**Machine-tested:** the activation rule itself (Task 8). **Eyes-on:** that it is applied at the right moments, that `Cmd-L` opens the window, that the toolbar lands in the titlebar, and that the window comes back the size it was left — manual checks 3, 4, 13 and 14.

**Two traps, and both come from reading `WindowPresenter.swift`:**

1. Its windows are built with `styleMask: [.titled, .closable, .miniaturizable]` and the content is wrapped in a fixed `.frame(width:height:)`. The Library window must be **resizable**, so the presenter grows a resizable variant that does not pin its content's frame, plus `setFrameAutosaveName` so the window comes back the size it was left.
2. The presenter has no close notification. Returning to `.accessory` needs one, so it gains an `NSWindowDelegate` hook on `windowWillClose` — and inside that callback **the closing window still reports `isVisible == true`**, which is why `applyActivationPolicy` takes the window to exclude. Without the exclusion the app would never return to `.accessory` and the Dock icon would be stranded for the rest of the launch.

A third, from `LibraryWindow`: the presenter keeps the `NSWindow` and its hosting controller alive across closes, so a `.task` on the view fires once per launch. **`show()` is what triggers the fetch**, which is also what makes "fetch on open" true on the second open.

- [ ] **Step 1: Give `AppState` a reader**

In `Sources/MurmurCore/Core/AppState.swift`, after the `meetingSync` property:

```swift
    /// A reader for the Library window, or nil until this Mac has been registered.
    ///
    /// Built per call rather than cached, and the difference is the bug `meetingSync` above spends
    /// a paragraph on: one read before enrolment would memoise `nil` for the life of the process,
    /// and the window would be permanently "not connected" to a Mac that registered a minute
    /// later. `MurmurAPIClient` is a value type whose doc comment says call sites construct it
    /// freely — the `URLSession` is a shared static, so there is nothing per-client to leak.
    ///
    /// No cache object here, unlike `meetingSync`: that one wraps a `SyncQueue` with files on disk
    /// and a lifetime, and this is four stateless reads.
    public var libraryReader: (any LibraryReading)? {
        MacEnrolment.deviceKey.map {
            MurmurAPIClient(baseURL: MacEnrolment.baseURL, deviceKey: $0)
        }
    }
```

- [ ] **Step 2: Grow the presenter**

Replace `Sources/MurmurCore/UI/WindowPresenter.swift` entirely. The existing doc comment is kept verbatim because its reasoning has not changed; everything below `private init` is new or moved.

```swift
import AppKit
import MurmurKit
import SwiftUI

/// Opens Murmur's windows.
///
/// Murmur is an accessory app (`LSUIElement`), and accessory apps cannot reliably open SwiftUI
/// scenes: `SettingsLink` and `openWindow` both depend on the app being activatable in ways an
/// agent process isn't. The symptom is a menu item that appears to do nothing at all.
///
/// Owning the `NSWindow` directly sidesteps that entirely — one code path that works from a
/// menu item, from first launch, and from a Dock or Finder re-open.
///
/// `NSObject` and `NSWindowDelegate` since the Library window arrived: the app has to know when a
/// window closes, because that is when it decides whether it still deserves a Dock icon.
@MainActor
public final class WindowPresenter: NSObject, NSWindowDelegate {

    public static let onboarding = WindowPresenter(
        title: "Welcome to Murmur",
        size: CGSize(width: 620, height: 560),
        identity: .onboarding
    ) { OnboardingView(state: AppState.shared) }

    public static let settings = WindowPresenter(
        title: "Murmur Settings",
        size: CGSize(width: 560, height: 560),
        identity: .settings
    ) { SettingsView(state: AppState.shared) }

    /// The Library window's model, for the life of the process.
    ///
    /// One instance and not one per open, because the window itself is one instance: the presenter
    /// keeps the `NSWindow` alive (`isReleasedWhenClosed = false`), so reopening shows the same
    /// view over the same model, with its selection and its column widths where they were left.
    /// Its reader closure is asked per call, so enrolling or signing out takes effect without this
    /// being rebuilt.
    private static let libraryModel = LibraryModel(reader: { AppState.shared.libraryReader })

    /// The three-pane window for reading lectures on this Mac.
    public static let library = WindowPresenter(
        title: "Lectures",
        // The drawn size. Resizable, and `autosaveName` means this is only ever the first-run
        // size.
        size: CGSize(width: 1440, height: 900),
        identity: .library,
        isResizable: true,
        // 560 of detail plus the two other columns at their minimums, and enough height for a
        // note header and some body. Below this the window stops being a reading surface.
        minSize: CGSize(width: 1080, height: 640),
        autosaveName: "MurmurLibraryWindow",
        activatesDock: true,
        onShow: {
            // Fetch on open — every open, which a `.task` on the view could not do: the view stays
            // mounted while the window is hidden, so its `task` would run once per launch.
            // No disk cache in v1; this is one well-understood round trip rather than a cache that
            // can disagree with the server.
            MurmurType.auditOnce()
            Task { await WindowPresenter.libraryModel.load() }
        }
    ) { LibraryWindow(model: WindowPresenter.libraryModel) }

    private let title: String
    private let size: CGSize
    /// Which window this is, for the activation rule — which has to be able to exclude the one
    /// that is closing.
    private let identity: MurmurWindow
    private let isResizable: Bool
    private let minSize: CGSize?
    private let autosaveName: String?
    /// Whether opening this window should give Murmur a Dock icon.
    ///
    /// True only for the Library, and that is what keeps FR-6 intact for everything else: opening
    /// Settings on its own behaves exactly as it did before this window existed. The *rule* in
    /// `LibraryActivation` is total over the set of open windows — so Settings left open keeps the
    /// icon — but nothing asks it until the Library has opened once or some window has closed.
    private let activatesDock: Bool
    private let onShow: (@MainActor () -> Void)?
    private let content: @MainActor () -> AnyView
    private var window: NSWindow?

    private init<Content: View>(
        title: String,
        size: CGSize,
        identity: MurmurWindow,
        isResizable: Bool = false,
        minSize: CGSize? = nil,
        autosaveName: String? = nil,
        activatesDock: Bool = false,
        onShow: (@MainActor () -> Void)? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) {
        self.title = title
        self.size = size
        self.identity = identity
        self.isResizable = isResizable
        self.minSize = minSize
        self.autosaveName = autosaveName
        self.activatesDock = activatesDock
        self.onShow = onShow
        self.content = { AnyView(content()) }
        super.init()
    }

    public func show() {
        // Before the window appears, not after: switching activation policy with a window already
        // on screen can leave it behind the app that was in front, which reads as "the menu item
        // did nothing" — the exact failure this whole class exists to avoid.
        if activatesDock { Self.applyActivationPolicy(excluding: nil) }

        if let window {
            activateAndShow(window)
            onShow?()
            return
        }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self

        if isResizable {
            // The artboard drew its own traffic lights and put the wordmark 34 below them. A real
            // NSWindow draws real ones, so the titlebar is made transparent with its title hidden
            // and `.fullSizeContentView` lets the content run underneath — which is what keeps the
            // drawn top insets (34 for the wordmark, 74 for the list heading) literal instead of
            // measured from below the chrome.
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            if let minSize { window.minSize = minSize }

            // `contentViewController`, deliberately, where the fixed windows use `contentView`.
            // SwiftUI bridges a `.toolbar` into the window's `NSToolbar` through the hosting
            // *controller*; a bare `NSHostingView` has no window-level anything to install it on,
            // and the Transcript and Regenerate controls would silently not appear.
            //
            // The content is **not** wrapped in `.frame(width:height:)` — that wrapper is what
            // makes the other two windows unresizable in practice even though the mask allows it.
            window.contentViewController = NSHostingController(rootView: content())

            if let autosaveName {
                // Restore first, then register: `setFrameAutosaveName` saves the frame the window
                // currently has, so registering before restoring overwrites the saved one with the
                // default size on the first show of every launch.
                if !window.setFrameUsingName(autosaveName) { window.center() }
                window.setFrameAutosaveName(autosaveName)
            } else {
                window.center()
            }
        } else {
            window.center()
            window.contentView = NSHostingView(
                rootView: content().frame(width: size.width, height: size.height)
            )
        }

        self.window = window
        activateAndShow(window)
        onShow?()
    }

    private var styleMask: NSWindow.StyleMask {
        var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if isResizable { mask.formUnion([.resizable, .fullSizeContentView]) }
        return mask
    }

    private func activateAndShow(_ window: NSWindow) {
        // An accessory app has to activate itself first, or its window opens behind whatever
        // the user was already looking at — which reads as "the menu item did nothing".
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    public func close() {
        window?.close()
    }

    public var isVisible: Bool {
        window?.isVisible ?? false
    }

    // MARK: - NSWindowDelegate

    /// Decide the activation policy as a window goes away.
    ///
    /// `windowWillClose` and not `windowDidBecomeKey` or a timer: this is the one moment the app
    /// learns that a window is leaving, and leaving is the only event that can **strand a Dock
    /// icon** — an app that is a menu bar item again but still shows in the Dock and Cmd-Tab,
    /// looking like it is running something.
    public func windowWillClose(_ notification: Notification) {
        Self.applyActivationPolicy(excluding: identity)
    }

    /// Apply `LibraryActivation`'s rule to the windows that are actually open.
    ///
    /// **`excluding` is load-bearing.** Inside `windowWillClose` the closing window still reports
    /// `isVisible == true`, so without removing it the set is never empty, the rule always answers
    /// `.regular`, and the Dock icon stays for the rest of the launch. Passing nil is the "a
    /// window just opened" case, where nothing needs excluding.
    static func applyActivationPolicy(excluding closing: MurmurWindow?) {
        var open: Set<MurmurWindow> = []
        if library.isVisible { open.insert(.library) }
        if settings.isVisible { open.insert(.settings) }
        if onboarding.isVisible { open.insert(.onboarding) }
        if let closing { open.remove(closing) }

        switch LibraryActivation.policy(forOpen: open) {
        case .regular:
            NSApp.setActivationPolicy(.regular)
        case .accessory:
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
```

- [ ] **Step 3: Put it in the menu**

In `Sources/MurmurCore/UI/MenuBarView.swift`, immediately above the `Settings…` button:

```swift
        Button("Lectures…") {
            WindowPresenter.library.show()
        }
        .keyboardShortcut("l", modifiers: .command)
```

One item, above Settings, as the spec says. No submenu and no second entry point: the window is where folders are browsed, and a menu that offered to open a particular folder would be a second navigation surface to keep in step with the first.

- [ ] **Step 4: Verify it builds and both runners are green**

```bash
swift build
swift test
MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh
```
Expected: all green. `swift test` is what type-checks every view file written in Tasks 9–14; the harness compiles only the model and the activation rule, which is the split the design intends.

- [ ] **Step 5: Walk the success criteria that a command can check**

```bash
# 9: only the palette may contain a hex literal.
rg '#[0-9A-Fa-f]{6}' Sources/MurmurCore/UI/

# And the companion the iOS rule also greps for, since a named SwiftUI colour is just as
# unreachable by a theme as a hex is.
rg 'Color\.(red|blue|green|orange|yellow|purple|pink|gray|black|white)' Sources/MurmurCore/UI/Library/

# Nothing in the window may interpret server text as markup.
rg 'AttributedString\(markdown' Sources/MurmurCore/UI/
rg 'Text\("' Sources/MurmurCore/UI/Library/

# MurmurKit purity, which this work must not have dented.
rg '^import (SwiftUI|AppKit|CoreGraphics|IOKit|ApplicationServices)' Sources/MurmurKit/

# The model's own rule.
rg '^import SwiftUI' Sources/MurmurCore/UI/Library/LibraryModel.swift
```
Expected: the first matches **only** `Sources/MurmurCore/UI/MurmurPalette.swift`. The second, third, fifth and sixth match nothing. The fourth (`Text("`) matches only the `Button` titles and fixed English sentences this plan writes — read every hit and confirm none of them is a server string; a server string there is the markdown defect.

Criterion 10 — that the harness really compiles the new model files — was discharged in Task 7, Step 6 by making a test fail on purpose. Do not re-report a green run as evidence for it.

- [ ] **Step 6: Build the app and open the window**

```bash
Scripts/bundle.sh debug
open build/Murmur.app
```
Then work through `## Manual verification` below. **Do not commit before that walk**: this is the first step at which the window has ever been on screen, and the commit message should be able to claim it opens.

- [ ] **Step 7: Commit**

```bash
git add Sources/MurmurCore/UI/WindowPresenter.swift Sources/MurmurCore/UI/MenuBarView.swift \
  Sources/MurmurCore/Core/AppState.swift
git commit -m "feat(mac): open the lecture library from the menu bar, with a Dock icon while it is up" \
           -m "Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

## Manual verification

`MurmurCore` has no SwiftUI view tests and this work did not invent them. Everything below is eyes-on, and **none of it may be claimed as covered by a test**. Run it against `build/Murmur.app`, not against `swift run` — a bare executable gets no Dock behaviour, no TCC grants and no `ATSApplicationFontsPath`.

1. **The typefaces loaded.** Open the Library window and check the log (`Open Log` in the menu) for `library fonts registered`. If it says `library fonts missing:`, the names in `MurmurFontFace` disagree with what the files declare, or `Resources/Fonts` did not reach `Contents/Resources` — check both before judging any of the type.
2. **The display weights.** The list pane heading and the home headline are drawn in Figtree ExtraBold where the artboard specifies 700, and a lecture title where it specifies 600. They will read **heavier than the artboard** until `Figtree-Bold.ttf` and `Figtree-SemiBold.ttf` are added; see the prerequisite section. Confirm that is what you are looking at rather than a bug in the ramp.
3. **`Cmd-Tab` reaches the window while it is open.** Open the Library, switch to Safari, press Cmd-Tab. Murmur must be in the switcher, with a Dock icon, and must come back to the Library. Check the App menu exists too — switching an `LSUIElement` app to `.regular` gives it one from SwiftUI's own scaffolding, and if it is missing, say so rather than working around it.
4. **Closing it removes the Dock icon — unless something else is open.** Three passes, because the middle one is the bug: (a) open the Library, close it → the Dock icon goes. (b) Open the Library, open Settings from the menu bar, close the **Library** → the Dock icon **stays** and Settings keeps its place in Cmd-Tab. (c) Close Settings too → the Dock icon goes. If (a) leaves an icon behind, `applyActivationPolicy`'s `excluding` is not working.
5. **The three panes, against `UC-0`.** Side by side with the artboard: sidebar 248, list 368, note 824. Check the sidebar row height (36), its tint squares (9×9 at radius 3) and `All lectures` drawn with a muted neutral square and **no count**; the list cards' radius (11) and the 6pt dot; the detail content 76 from the pane edge. Expect the sidebar to be vibrant material rather than flat `#F7F4F1` — that is piece 4's accepted trade, not a defect.
6. **Column dragging and the minimum detail width.** Drag both dividers; the detail pane must refuse to go under 560 and the 42pt note title must never wrap to three lines. Close the window and reopen it: the widths come back. Quit and relaunch: they may not, and the spec does not promise it.
7. **A folder with nothing in it.** Select an empty folder. The pane must say the folder is empty — not spin, not show an error.
8. **A note, against `11G-0`.** Open a lecture with outline, definitions, action items and practice questions. Trace a vertical line down each section: every row's body text must start on the same line, and the action items' due dates must form a right-hand column **including past the row that has no date**. Then check the key-result callout against `UC-0`: radius 12, 22/26 padding, a 3px `accent` left border.
9. **An unknown section key.** Find or force a note carrying a key this build does not know. It must appear under a derived heading — `practicalWriteUps` as `PRACTICAL WRITE UPS` — at the end of the note, with its records intact. **It must never vanish.** This is the load-bearing property inherited from the phone.
10. **The same note on both devices.** Open one lecture on the Mac and on the iPhone and compare the section order top to bottom. They must match; if they do not, the catalogue is being bypassed somewhere.
11. **Transcript toggles in the same column.** Press Transcript: the body swaps and the header and toolbar do not move. Press it again to come back. Then open a lecture that is still syncing — the control must be **disabled with a reason in its tooltip**, never missing.
12. **The home pane, against `13J-0`.** Close the open lecture (deselect in the list). Check the date eyebrow, the headline's count and its singular, the "Still working" card and the "Recent" rows. The working rows' 44pt trailing slot is **empty on every row**, because no progress field exists; confirm the rows still align as a column. Click a row — it must open that lecture.
13. **The toolbar is in the titlebar.** Transcript and Regenerate must sit in the window's titlebar band at the top right, where the artboard drew them 20 from the top. If they are in the pane body instead, the `NSHostingController` bridge did not take — move them into the detail pane at the drawn inset and record that in the commit, as Task 14 says.
14. **Regenerate fires once.** Press it. The note pane says a new version is coming and the button disables. Press it again — nothing is sent. Press it on a lecture that already has a job running: it must say so rather than queueing a second.
15. **With the network off.** Turn off Wi-Fi with the window open and a note on screen, then select a different folder. The list pane must name the reason and offer Retry **while the note you were reading stays on screen**. Turn Wi-Fi back on and press Retry. Then close and reopen the window with the network still off: each pane that failed says so, individually.
16. **A lecture whose notes failed.** Open one whose `noteFailure` is set and which still has an earlier note. **Both** must be visible: the failure banner above, the previous note below. A pane that shows only the error is the defect this check exists for.
17. **An unregistered Mac.** On a Mac that has never been registered (or after `Forget this device`), open the window. Both panes must say the Mac is not connected and point at Settings — not spin, and not show an empty library.
18. **Dark Mode on.** Switch the system to Dark Mode and open the Library. The window must draw identically to light: the sidebar material, its wordmark, folder names and counts, the titlebar's Transcript and Regenerate buttons, every spinner and the list selection all light. Anything drawn dark means the window's pinned appearance (`WindowPresenter`'s `pinsLightAppearance`) is not taking.
19. **Minimise, then the Dock and Settings.** (a) Minimise the Library and click Murmur's Dock icon: the Library must come back, and onboarding must **not** appear. (b) Minimise the Library, open Settings from the menu bar, close Settings: the Dock icon must **stay**, with the minimised Library still in the Dock.
20. **The home pane before the list arrives.** With the network off and no lecture open, open the window: the home pane shows the date and the footer only — never "No lectures yet." — while the list names the reason and offers Retry. The same on an unregistered Mac.
