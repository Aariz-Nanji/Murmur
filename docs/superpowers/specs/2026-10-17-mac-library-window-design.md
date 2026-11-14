# A window to read lectures in, on the Mac

Written 2026-10-17.

## What this is

The Mac records lectures and then has nowhere to put them. Murmur on macOS is `LSUIElement: true` —
a menu bar icon, a dictation HUD, the offer that appears when a meeting starts, Settings, and
onboarding. That is the whole surface. A lecture recorded on this Mac uploads, gets transcribed,
gets notes written, and the only way to read any of it is to pick up the phone.

This is the three-pane Library window: folders on the left, that folder's lectures in the middle,
the selected lecture's note on the right.

## Why this is a small job

**The networking is already written.** `MurmurAPIClient` has every call this window makes, the Mac
already links MurmurKit, and nothing new goes near the server. This is a view-layer feature, and
that is the single most important fact in this document — if the work starts to look like it needs
an endpoint, something has gone wrong.

| Already there | What it gives this window |
|---|---|
| `MurmurAPIClient.listCaptures(in: FolderFilter)` | The middle pane. `.all`, `.unfiled`, `.folder(id)`. Each `CaptureSummary` carries `noteSummary`, so the line under a title costs no second call. |
| `MurmurAPIClient.fetchCapture(id:)` | The right pane: a `CaptureDetail` with notes, transcript, bookmarks. |
| `MurmurAPIClient.listFolders()` | The sidebar. `Folder` carries `name`, `displayTint` and `captureCount`. |
| `MurmurAPIClient.regenerateNotes(captureId:)` | The Regenerate button. Returns `RegenerationRequest`, including `alreadyRunning`. |
| `CaptureDetail.transcript` | A `TranscriptBody?` that arrives with `fetchCapture`, so the Transcript control has real data behind it rather than a second round trip. |
| `SectionCatalogue` + `NoteSections.inReadingOrder` | Section order, headings, field order, and the derived-heading fallback for keys the client has never heard of. No SwiftUI dependency, so all of it crosses to the Mac unchanged. |
| `CaptureCardText` | `TODAY · 09:05`, `16 SEP`, durations, status wording — already pure functions over a `CaptureSummary`, already tested. |
| `FolderTint.displayTint` | The tint dot, including the derive-from-id case that makes Physics sage without anyone having chosen anything. |
| `WindowPresenter` | Owns its `NSWindow` directly, which is the only thing that reliably opens a window from an accessory app's menu. |

What is missing is the drawing, a palette to draw it in, and a way to open it.
`Sources/MurmurCore/UI/` contains zero references to the product palette today — every Mac screen is
default SwiftUI chrome.

## The drawn design

Paper file **"Murmur Ui"**, id `01M353GQHX19G6Z7J57G3YEZC1`, page **"Desktop"** (`p-5-0`), artboard
**"Library window"** (`UC-0`). Read values from the artboard, not from a screenshot.

At the drawn width of 1440:

| Pane | Width | Surface |
|---|---|---|
| Folder sidebar | 248 | `paperRaised`, 1px `hairlineLight` right edge |
| Lecture list | 368 | `paper`, 1px `hairlineLight` right edge |
| Note detail | 824, grows | `paper` |

Type, as drawn:

| Element | Font |
|---|---|
| Wordmark | Figtree 800, 27/34, `-0.03em` |
| Note title | Figtree 800, 42/47, `-0.035em` |
| List pane heading | Figtree 700, 21/26, `-0.02em` |
| Lecture title | Figtree 600, 17/23, `-0.01em` |
| Note body | Inter 400, 17/29 |
| Eyebrow / stamp | Inter 600, 12/16, `+0.06em` – `+0.07em`, upper case |
| Row label, button | Inter 500–600, 13–14/16–18 |

Metrics worth copying exactly, because they are what make it read as the same product as the phone:
sidebar rows 36 high, radius 8, 10 inline padding, 11 gap, 9×9 tint square at radius 3; lecture
cards radius 11, 14 inline and 14/15 block padding, 7 gap, 6pt round tint dot; detail content inset
76 from the pane edge; the key-result callout radius 12, 22/26 padding, 3px `accent` left border.

## Seven pieces

### 1. `MurmurPalette` for the Mac

`Sources/MurmurCore/UI/MurmurPalette.swift`, modelled on `ios/MurmurNotes/Design/MurmurPalette.swift`:
roles rather than hues, one shipped value, `Color(hex:)` kept `fileprivate` so the ergonomic way to
write a colour does not exist outside this file.

**It is a second copy, deliberately, and that needs saying out loud.** MurmurKit may not import
SwiftUI, so `Color` cannot live there, and the macOS design already settled that views are written
natively per platform. What the two palettes share is not code — it is the token list in the Paper
file, which is the authority both are transcribed from. The tokens:

`paper #FFFFFF`, `paperRaised #F7F4F1`, `paperSunken #EFEAE4`, `inkDark #1C1917`,
`inkDarkMuted #6B635C`, `hairlineLight #E5DFD9`, `ground #2A2724`, `groundRaised #35312D`,
`groundSunken #211E1C`, `ink #F5F1EC`, `inkMuted #A8A099`, `hairline #443F3A`, `accent #C25B3E`,
`accentPressed #A54B32`, `accentInk #FFFFFF`, `recording #D8674A`. Folder tints sage `#B4BFAE`,
tan `#D6C2A4`, clay `#D2AE9E`, slate `#B2BDC6`, moss `#C6C4A8`, rose `#D3B4B4`, none `#4A4540`.
Fonts: Figtree for display, Inter for body.

The window is light-surface only in v1. The dark `ground` family is carried anyway, for the same
reason the iOS palette carried the light family before the note screen existed: a second theme
written in between would otherwise be missing exactly those properties.

Three colours in the artboard are not tokens — the selected sidebar row `#EAE3DB`, note body text
`#3D3832`, and secondary body text `#5C554E`. They are close to `paperSunken` and to `inkDark`
held back, but they are not equal to them. Rather than scatter three hex literals through the views,
each becomes a named role on the palette: `rowSelected`, `bodyInk`, `bodyInkSecondary`. A colour the
palette cannot reach is a colour no future theme can reach.

### 2. `LibraryModel`

`Sources/MurmurCore/UI/Library/LibraryModel.swift`. `@Observable @MainActor`. Holds the folder list,
the capture list, the selected detail, and a load state per pane:

```swift
enum Load<Value> { case idle, loading, loaded(Value), failed(String) }
```

Three independent load states, not one. A folder list that arrives while the capture list fails must
leave the sidebar usable — one spinner for the whole window turns a partial outage into a blank
screen.

**This file must not import SwiftUI**, and the reason is testability rather than taste.
`Scripts/run-tests.sh` compiles its `SOURCES` list into one flat module; a model whose state is
expressed in `Color` or in SwiftUI property wrappers is a model nothing checks, which is the same
argument that put `CaptureCardText` and `NoteSectionOrder` in MurmurKit. `@Observable` comes from
`Observation` and is fine.

Selection changes cancel the in-flight fetch. Clicking three lectures quickly must end on the third;
without cancellation the slowest response wins, which looks like the window picking a lecture at
random.

### 3. Opening it from the menu bar, and the Dock icon

A single `Lectures…` item in `MenuBarView`, above `Settings…`, with `Cmd-L`.

While the window is open the app calls `NSApp.setActivationPolicy(.regular)` — Dock icon, Cmd-Tab,
a real App menu. On close it returns to `.accessory`.

**This bends FR-6's menu-bar-only rule, on purpose.** FR-6 is about not putting a permanent
application in the user's Dock for something that is a hotkey and a HUD. A lecture note is different
in kind: it is a document you read for twenty minutes with a browser and a text editor open, and
switching back to it has to be Cmd-Tab. A window that cannot be reached from the keyboard is a
window the user loses behind Safari and assumes closed.

Two traps here, and both come from reading `WindowPresenter.swift`:

- Its windows are built with `styleMask: [.titled, .closable, .miniaturizable]` and the content is
  wrapped in a fixed `.frame(width:height:)`. The Library window must be **resizable**, so the
  presenter grows a resizable variant that does not pin its content's frame, plus
  `setFrameAutosaveName` so the window comes back the size it was left.
- The presenter has no close notification. Returning to `.accessory` needs one, so it gains an
  `NSWindowDelegate` hook on `windowWillClose`.

And the decision itself is not "the Library closed, go back to `.accessory`". Settings and
onboarding can be open at the same time, and dropping to `.accessory` under them takes their Dock
presence away mid-use. The rule is *accessory only when no Murmur window is open*. That rule lives
in `LibraryActivation.swift` as a pure function over the set of open windows — an addition to the
proposed file list, because it is the one piece of this that can strand a Dock icon and the one
piece that is cheap to test.

### 4. `NavigationSplitView`, not a hand-built `HSplitView`

`NavigationSplitView` gives the native sidebar material, draggable and remembered column widths,
full keyboard navigation between panes, and VoiceOver behaviour, all without being written. An
`HSplitView` with three hand-styled columns would match the artboard's flat `#F7F4F1` sidebar a
little more closely and would cost every one of those things. That is not a trade worth making for a
background colour.

Consequences to accept rather than fight: the sidebar is vibrant material, so it will not be exactly
`paperRaised`; and the window has a real titlebar where the mockup drew its own traffic lights and
put the wordmark 34pt below them. Both are fine. The titlebar is set transparent with the title
hidden so the sidebar's wordmark block sits where it was drawn, and the mockup's painted traffic
lights are simply what a mockup has to do to show a window.

The Transcript and Regenerate buttons were drawn at the top right of the detail pane, 20 from the
top — which is exactly the titlebar band. They become a `ToolbarItemGroup` in the detail pane's
toolbar, which lands them there natively.

Column widths: 248 ideal for the sidebar, 368 for the list, a floor around 560 for the detail so a
42pt title never wraps to three lines. SwiftUI persists column widths per window; because
`WindowPresenter` keeps the `NSWindow` alive (`isReleasedWhenClosed = false`), they survive closing
and reopening within a launch. Across launches is not promised, and the spec does not claim it.

### 5. `FolderSidebar`

Rows of tint square, name, count. `All lectures` pinned at the top, selected by default.

The count on a folder row is `folder.captureCount`, which the server computes — the `Folder`
doc comment is explicit that counting the captures on screen reports a 500-lecture folder as
however many made this page. `All lectures` therefore carries **no count**, because no call returns
one: summing `captureCount` across folders omits unfiled captures, and counting the loaded page is
the mistake that comment warns about. The mockup's `32 lectures` under the wordmark is dropped for
the same reason.

Tint comes from `displayTint`, never from the optional `tint`. A view that reaches for the optional
has to remember the fallback, and the one that forgets paints a coloured folder as unfiled.

### 6. `LectureList`

Stamp, duration, title, and the one-line summary under it, as drawn. Grouped as drawn too: a
tinted dot, `TODAY · 09:05` in tracked small caps, duration right-aligned, then the title.

**The summary arrives with the list.** `CaptureSummary.noteSummary` is the opening of the newest
note's summary, clipped server-side, and one `listCaptures` fills every row with it. The other way
to reach the same sentence is `NoteSections.summary` through `fetchCapture(id:)` — one call per
lecture, nine round trips and nine transcripts to draw nine lines of text, which is not a trade
this window makes. The clip is a bound on the response and sits far above what 368 points of pane
shows, so the truncation the reader sees is always the view's own tail.

`noteSummary` is nil whenever there is nothing to say: a lecture recorded four minutes ago, a note
whose template wrote no summary, a generation that failed. **Nil is not a blank line** — it falls
back to the status wording `CaptureCardText` already produces, so the row says *Making notes…* or
*Transcript only* rather than leaving a gap where a sentence is going to appear. That choice is one
expression and it lives in MurmurKit, as `CaptureCardText.subtitle(for:)`, next to the stamp and
duration functions and for the same two reasons: it is where a test can reach it, and it is what
stops the phone and the Mac from disagreeing about what a row with no summary says.

And the summary is server text like every other string here: `Text(verbatim:)`, for the reasons
piece 7 gives.

### 7. `NoteDetailPane` and `NoteSectionViews`

Header: eyebrow, then the 42pt title. The eyebrow is folder name, stamp and duration, as drawn,
**minus `RECORDED ON THIS MAC`** — `CaptureDetail` has `type` but not `source`. `CaptureSource`
exists, on the upload payload, not on anything the detail endpoint returns.

The body is `notes.first` drawn through `inReadingOrder`. `NoteSectionViews` switches over
`NoteSections.Section`: the six typed cases get the drawn treatments (the summary as 17/29 body, a
key result as the accent-bordered callout), and `.subject` gets one generic renderer — a heading
from `SectionCatalogue.heading(for:)`, then each record as labelled lines in the catalogue's field
order. An unknown key renders under its derived heading. It never vanishes; that is the load-bearing
property inherited from the phone and it must survive the port.

**Transcript is a toggle, not a sheet.** It swaps the body for `transcript.fullText` in the same
column, with the header and toolbar unchanged. A note and its transcript are two readings of one
thing, and a modal over the top makes comparing them a sequence of dismissals.

**Everything drawn from the server is untrusted text.** Transcript bodies, note sections, titles and
folder names are all rendered with `Text(verbatim:)`. Not `Text(_:)`, whose `LocalizedStringKey`
initialiser interprets markdown, and never `AttributedString(markdown:)`. A lecturer who says
"open bracket, click here" must not get a link, and a transcript is the one string in this product
that a stranger's voice can reach.

**Diagrams render as words.** The backend's `diagrams` section emits title, axes, curves and shift —
text, by design, so a diagram can be redrawn from the notes alone. It emits no geometry. It goes
through the generic renderer like the other twenty keys. The artboard's hand-drawn radian circle has
no data behind it and is not being built.

## Where the drawing and the data disagree

Collected, because an implementer will otherwise try to build each of these once:

| Drawn | Reality | Resolution |
|---|---|---|
| `HEARD UNCERTAINLY · 2 PLACES` footer | No structured uncertainty field exists on `CaptureDetail`. Uncertainty is inline marks in transcript text. | **Cut.** Building it means a server schema, not a view. |
| `RECORDED ON THIS MAC` | No source field on `CaptureDetail`. | Clause dropped from the eyebrow. |
| `32 lectures` total | No endpoint returns it; summing folders omits unfiled. | Dropped. |
| Radian circle diagram | `diagrams` emits words, no geometry. | Text, like every other section. |
| Flat `#F7F4F1` sidebar | `NavigationSplitView` sidebars are vibrant material. | Accepted; see piece 4. |
| Painted traffic lights | A real `NSWindow` draws its own. | Titlebar transparent, title hidden. |

## Three states the mockup does not show

1. **Loading.** Each pane shows its own. No disk cache in v1 — the window fetches on open, which is
   one well-understood round trip rather than a cache that can disagree with the server.
2. **Can't reach Murmur.** The Mac in a lecture hall is frequently offline, so this is the common
   path and not an edge case. The affected pane says so, names the reason from `APIError`, and
   offers Retry. The other panes keep whatever they already have. A window that blanks on a dropped
   connection throws away a note the user was mid-way through reading.
3. **A lecture whose notes failed.** `CaptureDetail.noteFailure` is non-nil and the notes may still
   be there from an earlier successful run. Both are shown: the failure as a banner above the body,
   the previous note below it. Not either/or — `noteFailure` being the *only* difference between
   before and after a failed regeneration is documented on the field itself, and a view that
   replaced the note with an error would destroy the thing the user came for.

## Read and regenerate, nothing else

Browse folders, read notes, read transcripts, press Regenerate. **No rename, no move between
folders, no delete, no creating a folder.** `updateCapture` and `deleteCapture` exist on the client
and stay unused here.

Two reasons, both concrete. There is no edit-conflict surface to design if only one device edits,
and organising is already a solved, pleasant thing on the phone. And the absent-versus-null folder
distinction has produced a bug in this codebase three times — `captures.folderId`, `folders.tint`,
`folders.subject`. A second client writing folder assignments is the fourth.

## Failure behaviour

- **`listFolders` fails, `listCaptures` succeeds** → sidebar shows the error with Retry; `All
  lectures` still works, because it needs no folder list.
- **A folder with no captures** → an empty-but-loaded list saying the folder is empty. Not a
  spinner, not an error.
- **`transcript` is nil** → the Transcript control is disabled with a reason attached, not hidden.
  A control that disappears says nothing about why.
- **`notes` is empty and `noteFailure` is nil** → "notes haven't been written yet", which is the
  normal state for a lecture recorded four minutes ago.
- **An unrecognised `status` string** → shown verbatim. The server owns that vocabulary and a new
  word must not stop the list rendering.
- **Regenerate returns `alreadyRunning: true`** → the button says a regeneration is already running
  rather than firing a second one.
- **A section with a malformed item shape** → skipped; the rest of the note still renders.

## Before any of it compiles: the harness allow-list

`Scripts/run-tests.sh` auto-discovers MurmurKit but hand-maintains a `SOURCES` array for MurmurCore.
A new MurmurCore file that is not added to it is simply not compiled under
`MURMUR_FORCE_HARNESS=1` — no error, no warning, and its tests appear to pass because they were
never built.

So this is a step of the work, not a footnote: add `Sources/MurmurCore/UI/Library/LibraryModel.swift`
and `Sources/MurmurCore/UI/Library/LibraryActivation.swift` to `SOURCES`. The SwiftUI view files are
deliberately *not* added — the harness flattens every source into one module, and a SwiftUI view is
not testable there regardless. That split is the reason pieces 2 and 3 keep their logic out of the
views.

## Testing

`MurmurCore` has no SwiftUI view tests and this work does not invent them. What is testable is the
model, the ordering, the state transitions, and the activation rule; the drawing is eyes-on. Being
straight about which is which is the point of this section.

The API client goes behind the existing `CaptureSyncing` seam so no test touches the network.

1. `.all` sends no `folderId` parameter at all; `.folder(id)` sends the id — the absent-versus-null
   trap, pinned at the list level this time.
2. Selecting lecture B while A's fetch is in flight ends with B's detail displayed. The stale-write
   race, which otherwise shows up as the window choosing a lecture at random under a slow network.
3. `listCaptures` failing leaves the folder list `.loaded`. One pane's outage cannot blank the
   window.
4. `listFolders` failing still lets `All lectures` load, because it does not depend on the folder
   list.
5. A folder with zero captures reaches `.loaded([])`, never `.failed` — "empty" and "broken" are
   different screens and this is the test that keeps them apart.
6. A detail with `noteFailure` non-nil **and** a non-empty `notes` array exposes both. Pins the
   either/or mistake described above.
7. `transcript == nil` leaves the Transcript control disabled with a reason, rather than absent.
8. A maths note's `inReadingOrder` on the Mac matches the catalogue's order — the same assertion the
   phone makes, so the two platforms cannot drift into reading the same note in different orders.
9. An unknown section key reaches the Mac renderer as `.subject` with a derived heading. Degradation
   to a worse label, never to missing content.
10. `regenerateNotes` answering `alreadyRunning: true` does not issue a second request.
11. `LibraryActivation` returns `.accessory` only when no Murmur window is open, and `.regular` when
    the Library is open, when Settings is also open, and when only Settings is left. The stranded
    Dock icon, and the Settings window that loses its Dock presence because the Library closed.
12. `CaptureCardText` stamps render with a fixed calendar, reusing the existing tests rather than
    writing Mac copies of them.
13. `subtitle(for:)` answers the summary when `noteSummary` is there and the status wording when it
    is nil. The row's only piece of logic, pinned where it lives — and the nil case is the common
    one for a lecture that finished a minute ago, so it is the line most rows draw first.

Eyes-on, and listed so nobody claims them as covered: palette and type fidelity against the
artboard, the sidebar's material next to `paperRaised`, column dragging and the minimum detail
width, the toolbar buttons landing in the titlebar band, and Cmd-Tab reaching the window while it is
open and not after it closes.

## Not building

- **The drawn diagrams.** `diagrams` emits words and no geometry. A rendered diagram needs a server
  schema and a renderer on two platforms, and nothing here depends on it.
- **The uncertainty footer.** No structured field exists. Inline transcript marks are not a
  "2 places" count, and inventing one on the client would be a guess presented as a measurement.
- **Editing of any kind** — rename, move, delete, folder creation. The phone organises.
- **Offline caching.** Fetch on open. A cache is worth designing once there is something to
  reconcile it against; today it would only add a way for the Mac to show a note that no longer
  exists.
- **Job polling after Regenerate.** One refetch, and the state is visible on the next open. Polling
  is a parameter later, not a redesign.
- **Dark mode.** The artboard is the light surface. The dark tokens ship in the palette unused.
- **Search.** Not drawn, not asked for.
- **Sharing SwiftUI code with iOS.** MurmurKit may not import SwiftUI, AppKit, CoreGraphics, IOKit
  or ApplicationServices — it is what the iPhone app compiles against. Views stay native per
  platform; the catalogue is what crosses.

## Success criteria

1. `Lectures…` in the menu bar opens a resizable three-pane window, and `Cmd-Tab` reaches it while
   it is open.
2. Closing it removes the Dock icon — unless Settings or onboarding is still open, in which case it
   stays.
3. Selecting a folder lists that folder's lectures, each row carrying the note's opening line
   where there is one and its status where there is not; selecting a lecture shows its note in the
   catalogue's reading order, identical to the order the phone draws for the same note.
4. A lecture with an unknown section key shows it under a derived heading on the Mac.
5. Transcript toggles the body to the transcript text and back, in the same column.
6. Regenerate fires once, reports when one is already running, and the pane reflects the result on
   the next fetch.
7. With the network off, the affected pane names the reason and offers Retry while the rest of the
   window keeps what it had.
8. A lecture whose note generation failed shows the failure and any previous note together.
9. `rg '#[0-9A-Fa-f]{6}' Sources/MurmurCore/UI/` matches only `MurmurPalette.swift`.
10. `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh` compiles the new model files and runs their tests
    — verified by making one fail on purpose, not by a green run.
