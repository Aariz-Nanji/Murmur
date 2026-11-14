# Murmur website: decision log

## 2026-11-14 · The website is a Persuade surface built for students first
- Decided by: website designer agent, default
- Why: PRODUCT.md names students as the first user and professionals as later.
- Rejected: a dual-audience page, which would dilute the subject-shaped-notes claim that only matters to students.
- Rests on: PRODUCT.md, "Users".

## 2026-11-14 · The privacy claim is "the audio never leaves your device", with the transcript's path stated beside it
- Decided by: website designer agent, default
- Why: it is today's data flow and matches the permission strings already shipped; the transcript does leave, so the site says so in the same section.
- Rejected: "Private by construction" or "nothing leaves your device" as a headline, which overclaim while transcripts go to a server and an AI provider.
- Rests on: PRODUCT.md, "Data flow today"; ios/MurmurNotes/Info.plist; Resources/Info.plist.

## 2026-11-14 · Three directions drawn: Voiceprint, Subject Covers, Question Paper
- Decided by: website designer agent, default
- Why: the brief asked for two or three genuinely distinct directions. Seven grounded candidates were ranked by resonance (exercise books, exam paper, highlighted handout, revision cards, campus timetable signage, lecture-hall chalkboard, sound spectrogram). The impeccable concept seed (seed:8072be9ef40aa8c8) assigned candidate 7, the spectrogram, as Voiceprint. Subject Covers is the top-ranked grounded candidate. Question Paper is the second-ranked, added because the brief asked for three.
- Rejected: highlighted handout (Paper cannot draw highlights behind text spans, and it overlaps Question Paper); chalkboard (a costume of the room); timetable signage (strong grid, weak link to subject-shaped notes); revision cards (same family as exercise books).
- Rests on: impeccable new-work, step 3; concept-seed output, 2026-11-14.

## 2026-11-14 · All six catalog challengers declined; three disciplines raised into Voiceprint
- Decided by: website designer agent, default
- Why: fused against the product, none beat the spectrogram on audience identification or product clarity. HyperCard stack, night-flight six-pack, elbow-panel console, labanotation score, luminescent understory and ikebana alcove each lost both axes.
- Raises kept: exact-duration placement (labanotation), one truth per instrument (night flight), brightest colour reserved for the focused action (understory).
- Rests on: concept-seed output, 2026-11-14.

## 2026-11-14 · No decision page was served
- Decided by: website designer agent, default
- Why: this run had no user to answer it; the directions are presented on the Paper page instead and the owner chooses there.
- Rejected: serving the impeccable decision page with no one to read it.
- Rests on: subagent brief, "You have no access to the user".

## 2026-11-14 · Recommend Subject Covers
- Decided by: website designer agent, default
- Why: it puts the product's unique claim into the page's structure (cover colour is subject, switching it switches the note), reads instantly to students, and folder tint already exists in the apps.
- Rejected: Voiceprint as the lead (most distinctive, slowest to read cold); Question Paper as the lead (clearest, but exam stress is a real cost to the audience).
- Rests on: brief-murmur-website.md, "Directions".

## 2026-11-14 · Question Paper numbers its sections
- Decided by: website designer agent, default
- Why: numbered questions with marks are the form's grammar, and the three steps of "How it works" are a real order (durable write before transcription).
- Rejected: unnumbered sections, which would lose the form.
- Rests on: impeccable craft floor, section numbers allowed when the sequence carries information.

## 2026-11-14 · No file-level tokens in Paper
- Decided by: website designer agent, default
- Why: two other designers share the file; file tokens would clobber theirs. Palettes and type scales live on the brief artboard and inline.
- Rejected: set_tokens and create_tokens.
- Rests on: redesign brief, Paper rules.

## 2026-11-14 · Design only; no build-phase, comps or DESIGN.md this round
- Decided by: website designer agent, default
- Why: the brief says design only and do not build the site in code. DESIGN.md is written from the built world after a direction is chosen.
- Rejected: running impeccable build-phase and the finish reviewer against a site that does not exist.
- Rests on: redesign brief, "Design only".

## 2026-11-14 · On mobile, "Get it on iPhone" is the primary action
- Decided by: website designer agent, default
- Why: a visitor on a 390-wide screen is on a phone; the Mac action stays one tap below.
- Rejected: keeping the desktop order (Mac first) on every width.
- Rests on: brief-murmur-website.md, "Audience" (students arrive on a phone between classes).

## 2026-11-14 · The privacy section names what leaves, in the same breath as what stays
- Decided by: website designer agent, default
- Why: every direction pairs "the audio stays" with "the transcript goes, as text, to an AI provider"; Question Paper makes it a rule ("Do not accept: nothing leaves the device").
- Rejected: a privacy section that lists only what stays on the device.
- Rests on: PRODUCT.md, "Data flow today".

## 2026-11-14 · Direction D · Pastel Cards added from user references
- Decided by: the user, via the coordinator; colour mapping is the website designer agent's default
- Why: four reference screenshots of a dark notes app on peach; the iOS, desktop and widgets designers share the theme.
- Rejected: white text on peach, which is 1.5:1 and fails; the references' translucent date ink, which fails 4.5:1 on lilac and pink.
- Rests on: the coordinator's theme notes; contrast computed with the WCAG 2.2 formula.

## 2026-11-14 · Direction D's subject-to-colour mapping
- Decided by: website designer agent, default
- Why: maths cyan, science lime, history salmon, english lilac, economics teal, computer science pink, no subject peach (the house colour). Every card also names its subject, so colour is never the only signal.
- Rejected: colour-only cards, which fail WCAG 1.4.1 (use of colour).
- Rests on: backend/README.md FOLDER_SUBJECTS; the coordinator's palette. The app designers' own mapping, if it differs, wins.

## 2026-11-14 · Direction D uses Google Sans Flex
- Decided by: website designer agent, default
- Why: it is available in Paper and matches the references' geometric sans; the Google Sans Flex family is what the coordinator named.
- Rejected: Outfit and Plus Jakarta Sans as fallbacks; they were not needed.
- Rests on: get_font_family_info, 2026-11-14.

## 2026-11-14 · D's sample colours use the canonical folder tints
- Decided by: website designer agent, aligning with the desktop designer's mapping
- Why: a card's colour is its folder's stored tint, so every sample must be expressible as a tint. Maths = slate → cyan #94DCE8; science = moss → lime #E7EB9F; history = clay → salmon #F2AB93; english = tan → peach #F6CD8F; economics = sage → teal #8FCDBF; computer science = rose → pink #E895B0; the careers talk is unfiled → lilac #C893D6.
- Rejected: english as lilac (lilac means unfiled); "A card's colour is its subject" as a heading, because colour is a stored tint the user chooses, not something the subject sets. It became "Every folder has its colour. Every subject has its shape." The "No subject" shape card is drawn in neutral #3B3B3B, because a template is not a folder and has no tint.
- Rests on: docs/design/redesign-2026-11/desktop/brief.md; backend/README.md (`tint` and `subject` are separate folder fields).

## 2026-11-14 · Responsive layout decisions that were not mechanical reflows
- Decided by: website designer agent, default
- Why:
  - B's vertical subject tabs become a wrapping 3 × 2 grid below 1024, never a sideways-scrolling rail, so 320 has no horizontal scroll.
  - At 1920, B's tabs anchor to the container edge but their colour bleeds to the viewport edge, because they belong to the book's edge.
  - D's tilted mockups are art-directed per breakpoint group (two phones, then one at −12°, then one at −8° at 320). At 768 the Mac pairing drops the phone and untilts the HUD; below 768 the Mac window is dropped and the HUD stays, because the offer is the behaviour that matters.
  - D's how-it-works steps become mockup-plus-text rows at 768.
  - Below 1024 every two-column note stacks its right column (worked example) first.
  - On touch widths, "Get it on iPhone" and the iPhone panel come first.
  - A's signal path turns vertical below 1024.
  - C's examiner margin comments move inline below 1024.
- Rejected: horizontal scroll rails, scaled-down desktop mockups, and keeping desktop action order on phones.
- Rests on: responsive-spec.md; WCAG 2.2 SC 1.4.10.
