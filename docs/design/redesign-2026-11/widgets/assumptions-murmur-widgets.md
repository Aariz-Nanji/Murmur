# Murmur widgets — assumptions and decisions

## 2026-11-14 · One widget set per iPhone direction, not new directions
- Decided by: widgets design agent, default
- Why: the iPhone page already holds three directions (Concourse, Highlighter, Spectrum); widgets that borrow them belong to the app they open.
- Rejected: two widget-only directions (would split the identity across surfaces).
- Rests on: Paper page "iOS — iPhone"; ios/brief-murmur-ios.md, Directions.

## 2026-11-14 · Concourse gets the most depth
- Decided by: the coordinating agent's instruction, matching the iPhone page's recommendation
- Why: Concourse is the recommended world; its strip map answers "what is still being written up" at widget size better than the others.
- Rejected: equal depth for all three (Concourse alone has a tinted Home Screen board and a full Control Center board).
- Rests on: ios/assumptions-murmur-ios.md, "Recommended: A · Concourse".

## 2026-11-14 · Four widgets and one control
- Decided by: widgets design agent, default (no widget is specified anywhere in docs/)
- Why: each maps to a moment in the student's day from the iPhone journeys: start in the room, walk between rooms, read on the bus, revise before an exam.
- Rejected: a folder-browser widget (needs scrolling); a dictation widget (dictation is Mac-only); a meetings widget (out of scope for the phone).
- Rests on: ios/brief-murmur-ios.md (Users, The phone's role); ios/journeys-murmur-ios.md.

## 2026-11-14 · A tap on Record starts the recording
- Decided by: widgets design agent, default
- Why: Brand Commitment 2 requires a tap by the user; a button labelled Record is that tap. iOS 18 and later can start capture in place with an audio-recording App Intent; iOS 17 opens the app already recording.
- Rejected: opening a recording screen that waits for a second tap (slower in the moment the widget exists for); recording from the Lock Screen without unlock (pocket risk).
- Rests on: PRODUCT.md, Brand Commitments 2 and Principle 3; iOS deployment target 17.0.

## 2026-11-14 · No widget, control or Action Button press stops a recording
- Decided by: widgets design agent, default, matching the iPhone page
- Why: a stray tap must never end a lecture; the iPhone Live Activity already leaves Stop off for the same reason.
- Rejected: Stop as a widget button.
- Rests on: ios/assumptions-murmur-ios.md, "A recording Live Activity exists and offers Mark only".

## 2026-11-14 · Mark is the only button while recording
- Decided by: widgets design agent, default
- Why: marking is the cheapest useful action in the room and an App Intent can append a bookmark to the running RecordingSession.
- Rejected: Pause from a widget (the iPhone page warns that a paused recorder can be shut down by iOS).
- Rests on: RecordingSession.swift `addBookmark`; ios/states-murmur-ios.md, Recording.

## 2026-11-14 · Lock Screen accessories deep-link; only Home Screen, StandBy and controls carry buttons
- Decided by: widgets design agent, default
- Why: a Lock Screen tap asks for unlock first, so a Record accessory opens Murmur on the recording screen after Face ID; this keeps "nothing starts in a pocket".
- Rejected: an interactive Lock Screen Record accessory.
- Rests on: PRODUCT.md Brand Commitment 2.

## 2026-11-14 · Lecture titles and marked passages show on the Home Screen, Lock Screen and StandBy
- Decided by: widgets design agent, default
- Why: the screen-off spec already accepts the lecture name on the Lock Screen; lecture content is low-sensitivity for the first user.
- Rejected: neutral "Lecture" titles everywhere (loses the glance value).
- Rests on: specs/2026-10-02-transcribing-with-the-screen-off-design.md ("The name is shown even though the lock screen is visible"); iPhone open question 3 is still open.

## 2026-11-14 · Copy says "this phone", not "this iPhone"
- Decided by: MurmurKit
- Why: `WaitingSectionText.Device.noun` is "this phone"; the widgets and the app must say the same thing.
- Rejected: "this iPhone".
- Rests on: Sources/MurmurKit/Capture/WaitingSectionText.swift.

## 2026-11-14 · "Audio stays on this phone" appears on recording widgets
- Decided by: widgets design agent, default
- Why: Info.plist already promises "Audio stays on the device"; the recording moment is where the promise matters.
- Rejected: no privacy line.
- Rests on: ios/MurmurNotes/Info.plist; PRODUCT.md Open decisions (privacy as commitment is undecided — the line goes if audio ever leaves the phone).

## 2026-11-14 · Revise shows one practice question from the newest note
- Decided by: widgets design agent, default
- Why: `examQuestions` ("Practice questions") is a shipped section key, and one question is the most useful revision prompt that fits without scrolling. It does not rotate on a timer, so it is not a slot machine.
- Rejected: a rotating question feed (engagement pattern); flashcard flipping (needs interaction widgets do not allow).
- Rests on: Sources/MurmurKit/Capture/SectionCatalogue.swift.

## 2026-11-14 · Highlighter's Action Button marks while recording; Concourse's opens the recording screen
- Decided by: widgets design agent, default
- Why: Highlighter's world is built on Mark, and the Action Button is press-and-hold, which guards against pocket presses; Concourse stays conservative.
- Rejected: Stop on any press.
- Rests on: ios/brief-murmur-ios.md, B · Highlighter.

## 2026-11-14 · Controls and audio-recording intents assume iOS 18 on the device, behind availability checks
- Decided by: widgets design agent, default
- Why: the app targets iOS 17.0; Control Center controls and the Action Button control are iOS 18 APIs, tinted rendering is iOS 18, clear is iOS 26. Each degrades to the iOS 17 widget.
- Rejected: raising the deployment target for widgets alone.
- Rests on: PRODUCT.md, Targets; specs/2026-10-02-transcribing-with-the-screen-off-design.md (iOS 26 question).

## 2026-11-14 · Device sizes drawn at 393 × 852
- Decided by: the request
- Why: iPhone 15 Pro / 16 point sizes; widget sizes follow Apple's table for that screen.
- Rejected: —
- Rests on: Apple HIG, Widgets, sizes.

## 2026-11-14 · Mock content is synthetic
- Decided by: widgets design agent, default
- Why: no real lecture may be shown; titles, folders and the eigenvalue passage reuse the iPhone page's sample content so the two pages agree.
- Rejected: —
- Rests on: Paper page "iOS — iPhone", 02 Library.

## 2026-11-14 · A fourth widget set, D · Pastel Cards
- Decided by: the user, through the coordinating agent (four inspiration screenshots)
- Why: the iPhone page added direction D; widgets follow every iPhone direction.
- Rejected: —
- Rests on: Paper "iOS — iPhone", D · Pastel Cards 00 presentation board and 02 Library.

## 2026-11-14 · D's tint mapping, inks and states are the iPhone page's
- Decided by: iOS design agent (D presentation board); adopted unchanged
- Why: one folder must be one colour on every surface.
- Rejected: the widgets agent's first mapping (Thermodynamics lime, a single rgba muted ink, an ink outline for failure), replaced on reading the iPhone board.
- Rests on: D presentation board: clay→salmon, tan→peach, moss→lime, slate→cyan, sage→teal, rose→pink, none→lilac; per-pastel muted inks; outline = being written up, dashed = only on this phone, desaturated + chip = failed.

## 2026-11-14 · D's Record uses the microphone glyph, white on #3B3B3B
- Decided by: widgets design agent, matching the iPhone D Record pill
- Why: the theme's controls are rounded squares with white icons; a red record disc would be the only non-pastel hue.
- Rejected: red record disc.
- Rests on: D · Pastel Cards 02 Library (Record pill).

## 2026-11-14 · D's recording dot is red #FF6B5E wherever colour renders
- Decided by: the user (red recording dot approved as the one exception to "no new hues", across Murmur)
- Why: recording must read at a glance; the same red is used by the iPhone D recording screen.
- Rejected: an ink dot everywhere (the widgets agent's first default).
- Rests on: Paper "iOS — iPhone", D · Pastel Cards 03 Recording (#FF6B5E). The dot carries a 1.5 pt ink ring so it holds on every pastel, and falls back to ink in tinted, clear, Lock Screen and StandBy night, where the system strips colour; the word "Recording" always carries the state.

## 2026-11-14 · D's large widget shows two lecture cards, not three
- Decided by: widgets design agent, default
- Why: three cards across 338 pt break lecture titles mid-word at the card type size; two cards plus a practice-question card keep titles whole.
- Rejected: three narrow cards; a smaller card title (below the iPhone page's 20 pt card title by too much).
- Rests on: Paper board D · 02, first render.

## 2026-11-14 · D's StandBy keeps the card background
- Decided by: widgets design agent, default
- Why: the card colour is the content in D; removing the background would remove the subject.
- Rejected: removable background (the default).
- Rests on: WidgetKit containerBackgroundRemovable.

## Open questions for the owner

1. iOS 17: should a widget's Record open Murmur already recording, or open the recording screen and wait for a second tap?
2. Can lecture titles and marked passages appear on the Home Screen, StandBy and Lock Screen?
3. While recording, should the Action Button mark (B, C) or open the recording screen (A, D)?
