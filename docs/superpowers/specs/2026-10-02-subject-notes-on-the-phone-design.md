# Subject-shaped notes, on the phone

Written 2026-10-02.

## What this is

The backend already writes subject-shaped notes. Six templates — maths, science, history, english,
economics, computer science — keyed off `folders.subject`, shipped and deployed.

None of it has ever reached a phone.

## Why not

Three gaps, each of which alone is enough to make the feature invisible:

1. **Nothing can set a folder's subject.** The API and database support it fully. Searching the
   whole iOS app for `subject` matches only font licence files. Every folder is `NULL`, so every
   note falls through to the generic template.
2. **The client would discard the content anyway.** `NoteSections` has exactly six fields —
   `summary`, `keyPoints`, `outline`, `actionItems`, `definitions`, `examQuestions`. A science
   note's `equations` and `misconceptions` decode to nothing.
3. **The note screen never got the design system.** `CaptureDetailView` contains zero
   `MurmurPalette` references, while the library and recording screens were restyled around it.

This is the same failure shape as the macOS Screen Recording flow and the macOS setup screen: a real
capability built on one side of a seam with no path to it from the other.

## What the server actually emits

Every note carries the spine: `summary`, `outline`.

A note **without** a subject adds `keyPoints`, `actionItems`, `definitions`, `examQuestions`.

A note **with** a subject replaces `keyPoints` with four subject sections:

| Subject | Sections |
|---|---|
| maths | `results`, `workedExamples`, `watchOut`, `examQuestions` |
| science | `equations`, `definitions`, `workedExamples`, `misconceptions` |
| history | `chronology`, `causeEffect`, `interpretations`, `figures` |
| english | `quotations`, `themes`, `techniques`, `essayAngles` |
| economics | `diagrams`, `definitions`, `reasoningChains`, `realExamples` |
| computer_science | `algorithms`, `codeSnippets`, `complexity`, `tradeOffs` |

**22 distinct keys** across all six. Each is a list of records; each record is a handful of labelled
strings.

**Two of the 22 are already typed on the client.** `definitions` and `examQuestions` exist on
`NoteSections` today, because the generic template emits them too. They keep their existing typed
decoding and their existing views — the sweep in piece 3 takes every key *except* the six already
named, so they are never handled twice. The remaining **20** keys are what the generic renderer
draws:

`algorithms`, `causeEffect`, `chronology`, `codeSnippets`, `complexity`, `diagrams`, `equations`,
`essayAngles`, `figures`, `interpretations`, `misconceptions`, `quotations`, `realExamples`,
`reasoningChains`, `results`, `techniques`, `themes`, `tradeOffs`, `watchOut`, `workedExamples`

That list is what the drift test in *Testing* checks the catalogue against.

## Six pieces

### 1. `FolderSubject` reaches the client

A six-case enum in MurmurKit mirroring the Postgres `folder_subject` enum, plus `subject` on the
folder model and on `FolderUpdate`.

**The PATCH must distinguish absent from null.** The API already reads it that way — "subject absent
means null, which means the general note template" — and this exact distinction has produced a bug
three times in this codebase: `captures.folderId`, `folders.tint`, and `folders.subject`. Absent
means "leave it alone"; explicit null means "clear it". It gets a test.

### 2. A subject picker

In the existing folder edit sheet, beside name and tint. "No subject" is a real, selectable option,
not an empty state — clearing a subject must be as reachable as setting one.

iOS only. The Mac has no folder UI until Phase 3.

### 3. `NoteSections` carries anything

Rather than 22 named optional fields, the existing six typed fields stay exactly as they are, and a
custom decoder sweeps every **other** key into:

```swift
struct SubjectSection {
    let key: String
    let items: [[ (label: String, value: String) ]]
}
```

Existing notes decode byte-identically. Nothing about today's rendering changes.

### 4. `SectionCatalogue`

Maps each key to a display heading, a field order, and a render position. Lives in MurmurKit, so
iOS and the Mac share one answer.

**An unknown key still renders**, with a heading derived from its camelCase name. The server can add
a seventh subject without a client release, and the worst outcome is a slightly clumsy heading.

This is the load-bearing property of the whole design: it degrades to *worse label*, never to
*content silently missing*. Four lectures were already lost to something being invisible rather than
absent; a section the client quietly drops is the same mistake in miniature.

### 5. One generic `SubjectSectionView`

Draws all 20: a heading, then each record as labelled lines.

**It lives in the iOS app, not MurmurKit.** MurmurKit may not import SwiftUI — that restriction is
the point of the target, since it is what the iPhone app compiles against — and the macOS design
already decided views are written natively per platform rather than shared. What crosses the seam is
piece 4: the catalogue is pure data, so the Mac's own view in Phase 2 reads the same headings and
field order without a second source of truth. One renderer per platform, one catalogue for both.

Bespoke views for the handful that would genuinely benefit — equations, code snippets — are a later
decision, taken against real notes rather than guessed at now.

### 6. `CaptureDetailView` gets the design system

Tokens for colour and type, matching the library and recording screens. No structural rewrite: the
same sections in the same order, drawn in the product's own palette.

## Existing notes are left alone

Setting a subject affects lectures recorded **from then on**. Nothing in the folder is regenerated,
automatically or by prompt.

Rejected: regenerating a folder's lectures on subject change. One tap on a picker would silently
spend money and replace notes the user may have already read and annotated. Regenerating a single
lecture by hand is already possible and is the honest way to get a better note for one that matters.

## Failure behaviour

- **A section whose items are not string records** → skipped, not a crash. The note still renders.
- **An unknown section key** → rendered with a derived heading.
- **An empty array** → section omitted entirely rather than drawn as an empty heading.
- **A note with both `keyPoints` and subject sections** (shouldn't happen, but the server could
  change) → both render. Nothing is dropped on the client's judgement.

## Testing

1. A science note JSON decodes to its four sections, in catalogue order.
2. A generic note decodes and renders exactly as today — pinned, so the restyle cannot regress it.
3. An **unknown** key renders with a derived heading rather than disappearing.
4. A section with a malformed item shape is skipped while the rest of the note still renders.
5. Folder PATCH distinguishes absent `subject` from explicit null.
6. The catalogue is asserted against the checked-in list of 20 generic-rendered keys above, so
   server-side drift is visible as a failing test rather than a clumsy heading noticed months later.
7. `definitions` on a **science** note renders through its existing typed view, not twice.

## Not in scope

- **Chemistry and elemental diagrams.** Own spec. They need a drawing format, a server schema and a
  renderer on two platforms, and none of this work depends on them.
- **Regenerating existing notes** on a subject change. See above.
- **The Mac folder picker.** No folder UI exists there yet.
- **Bespoke per-section views.** Decided later, against real notes.

## Success criteria

1. Setting the Science folder to `science` and recording a lecture produces a note with
   `equations`, `definitions`, `workedExamples` and `misconceptions` visible on the phone.
2. Lectures recorded before the subject was set are untouched and still render as they do today.
3. A section the client has never heard of appears with a derived heading rather than vanishing.
4. The note screen uses the same palette and type as the rest of the app.
5. Clearing a folder's subject returns it to generic notes for future lectures.
