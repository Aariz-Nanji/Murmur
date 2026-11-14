# Murmur website

## Problem

A student who records lectures has two ways to lose what was said: the recording never gets written up, or it gets written up as the same generic bullets whatever the subject. The website has to make one claim believable in a few seconds: Murmur records the lecture, transcribes it on the device, and writes notes in the shape the subject is taught in. It has to state precisely what leaves the device and what does not.

## Audience

**First: students.** They record in-person lectures on an iPhone, often with no signal, and pocket the phone. They record online classes through Teams or Zoom on a Mac. They file lectures into one folder per subject and revise later. They arrive on the site from a link a friend sent or from searching for a lecture recorder, usually on a phone between classes, sometimes at a desk in the evening.

What they need to leave knowing:

1. It works in a lecture hall with no signal, and the recording survives a locked phone.
2. A maths lecture comes back as results, worked examples and exam questions, not a summary paragraph.
3. The audio stays on the device. The transcript goes to a server to write the notes.
4. Which devices it runs on, and how to get it.

**Later: professionals.** Meetings already have their own note shape (owners, commitments). The site names meetings once and does not market to professionals yet.

## Positioning

For students who record lectures and revise from notes, Murmur is a lecture recorder for iPhone and Mac that writes notes shaped to the subject. The recording is transcribed on the device and the audio never leaves it. A maths folder gets worked examples and exam questions; a history folder gets a chronology and cause and effect.

Two claims, held as equals:

- **Notes shaped to the subject.** Six subjects: maths, science, history, english, economics, computer science. Each replaces generic key points with four sections of its own. A folder with no subject gets the general template. A subject shapes lectures only. [backend/README.md, "Per-subject note templates"]
- **Private by construction, stated exactly.** Transcription runs on the Neural Engine. Recording works offline. Only the transcript syncs, never the audio. The transcript is sent to Murmur's server, which sends it to an AI provider to write the notes. [PRODUCT.md, "Data flow today"]

Supporting proof, in order of weight:

1. The recording is saved at Stop, before anything that can fail. A failed note never costs the transcript. [platform spec, section 3; PRODUCT.md, "Product Principles"]
2. Every section comes only from what was said. An empty section is a correct answer. [backend/README.md, "Guarding against over-fitting"]
3. On the Mac, the class audio and your own microphone are mixed, so your questions are in the transcript. Murmur notices a call and offers to record; it never starts by itself. [macOS meeting capture spec]
4. Dictation on the Mac runs with no network and no account, into any app, and never types into password fields. [PRODUCT.md, "Dictation"]

Out of scope for the site: NotebookLM and Google Docs export (designed, not built), the web library (not built), audio backup (not built), pricing (none exists), Android (none).

## Mode and success

Persuade. A first-time visitor knows what Murmur is, why the notes are different, and where the audio goes within one viewport, and can reach the download for their device from the first viewport.

Success signals that respect the visitor: download clicks per platform, time to first recorded lecture (in-app, later), and privacy page reads. No dark patterns, no countdowns, no fabricated proof, no tracking beyond what the privacy page states.

## Directions

Four visual directions, each drawn in Paper on the "Website" page of "Murmur — Redesign": a desktop landing (1440), a mobile landing (390), and one secondary page.

### A · Voiceprint

**Thesis.** The site is a sound spectrogram printout of a 90-minute lecture. Time runs left to right across the page; the student's bookmarks and the note's outline sit at their true timestamps. It refuses the category default of a headline over a phone mockup.

**Own world.** White paper, graphite spectrogram burns in five greys, a hairline time axis, and one cobalt for the student's own marks: bookmarks, links and the primary action. Anybody condensed black for display, Atkinson Hyperlegible Next for reading, JetBrains Mono only for timestamps and axis values.

**First viewport.** A condensed headline top left at 128px, "The lecture, written up as maths."; the two download actions under it; a full-bleed spectrogram band across the lower half with four cobalt bookmark flags labelled with the outline at 00:04, 00:17, 00:31 and 00:44.

**Raises, from the declined challengers.** From the labanotation score: every marker sits at its exact timestamp, the scale is honest. From the night-flight panel: each privacy instrument owns one truth (what stays, what leaves, where it goes). From the alien understory: solid cobalt only on what the visitor acts on, and cobalt hairlines only on the student's own bookmarks.

**Honest risk.** Spectrograms are unfamiliar to most students; the band has to read as "the lecture" without a caption doing the work. It also foregrounds audio, which is exactly the thing the product keeps on the device, so the privacy section must land.

**Secondary page.** Privacy, drawn as a signal path: spectrogram on the device side of a cobalt boundary, transcript text on the server side.

### B · Subject Covers

**Thesis.** The site is a subject exercise book. The cover is drenched in the folder's colour with a printed label panel; scrolling opens it to ruled pages where the note is written. Six cover colours are the six subjects. It refuses the generic note-taker page where every subject looks the same.

**Own world.** Six saturated cover colours (maths cobalt, science green, history red, english violet, economics yellow, computer science orange), a white label panel with printed rules, feint-ruled interior pages with a margin line. Archivo at expanded width and black weight for display, Archivo for reading, one hand-filled field in Caveat.

**First viewport.** The whole viewport is the maths cover. The label panel holds the headline as printed fields, Subject filled in by hand, and the two download actions. Six cover-colour tabs along the right edge switch the subject. Inside pages are feint-ruled with a margin line; the back cover carries privacy as a printed table, like the times tables on a real exercise book. The Download page uses the science-green cover, so each page shows the system's range.

**Honest risk.** Exercise books read as school rather than university to some students; the system needs restraint in copy so it does not tip into childish.

**Secondary page.** Download.

### C · Question Paper

**Thesis.** The site is an exam paper. The cover sheet carries the instructions; each section is a numbered question with its marks in the right margin; the sample note is a model answer marked in green pen. It refuses the decorative landing page: every element is in the form students already read under pressure.

**Own world.** Pure white, black ink, pale blue answer rules, an examiner-green pen for annotations. Public Sans in bold and black for headings and instructions, Source Serif 4 for the answer text, Caveat for the green-pen margin notes only.

**First viewport.** The cover sheet: a large title, the two download actions labelled with their requirements, a boxed instruction panel whose three bullets are the pitch, one green-pen tick beside the audio claim, an information panel, and "Turn over" bottom right. Each section below is a numbered question whose marks equal its parts; privacy is a mark scheme that says "Do not accept: nothing leaves the device".

**Honest risk.** Exams carry stress; a student revising may not want the site to look like a paper. The tone of the copy has to stay warm, and the form has to feel like recognition, not threat.

**Secondary page.** Privacy, as a mark scheme.

### D · Pastel Cards

Added on request from four user-supplied reference screenshots, which show a dark notes app on a peach backdrop. The iOS, desktop and widgets designers work from the same theme notes.

**Thesis.** The site is a product shot: charcoal phones and a charcoal Mac window, some tilted, on a peach backdrop. Lectures are pastel cards in a masonry grid, coloured by their folder's tint, and every subject folder also has its note shape. The idea of colour standing for the subject is carried over from Subject Covers, kept honest: colour is the folder's tint and shape is the subject. It refuses the white SaaS page with a phone in the corner.

**Own world.** The peach backdrop #F6CD8F is the signature surface and also marks lectures with no subject. Charcoal #252525 is used for devices and app surfaces, and flat sections alternate peach and charcoal. Controls are 52 × 52 rounded squares, radius 14, filled #3B3B3B with white icons. Cards have radius 12 and gaps of 12. The record control is a dark circular FAB. Type is Google Sans Flex: 700 for headlines, 400 for body and card text.

**Folder colours.** A card's colour is its folder's stored tint, using the canonical mapping (docs/design/redesign-2026-11/desktop/brief.md). The samples: maths slate → cyan #94DCE8, science moss → lime #E7EB9F, history clay → salmon #F2AB93, english tan → peach #F6CD8F, economics sage → teal #8FCDBF, computer science rose → pink #E895B0, unfiled → lilac #C893D6. The subject sets the note's shape, not the colour. Every card also names its subject in text, so colour is never the only signal.

**Contrast.** White on peach is 1.5:1 and fails, so all text on peach is near-black #1C1C1C (11.4:1) or muted ink #5A4A2E (5.7:1). Card text is #1C1C1C, at least 7:1 on every pastel. Card dates are #3F3A35, at least 4.6:1 on every pastel; the references' translucent date ink fails on lilac and pink. Secondary text on charcoal is #A3A3A3 (6.1:1) or lighter.

**First viewport.** On peach, a near-black headline at 84px, "Lecture notes, shaped by subject."; the two download actions as charcoal rounded rectangles; the audio line. On the right, two phones tilted 14°: the lecture library as pastel masonry with the record FAB, and a maths note in the reading view.

**Visitor path.** Hero (peach), then "Every folder has its colour. Every subject has its shape." (charcoal, the seven shapes as a masonry grid), then how it works (peach, with the recording, transcribing and notes-ready states), then the Mac and iPhone pairing (charcoal: a tilted Mac window with a History note, the meeting offer showing Record, Not now and Never for Teams, and a phone), then privacy (peach), then download and footer (charcoal).

**Honest risk.** It reads as a polished product shot more than a world. Many note apps could wear this palette; only the folder-colour and subject-shape pairing makes it Murmur's. It shows the apps' theme, so it only holds if the apps ship it.

**Secondary page.** Download: a tilted Mac and iPhone pair on peach, the two platform panels, the permissions with their reasons, and a FAB link to the privacy page.

**Against B.** D is easier to love at first sight and sells the apps directly, because the screenshots are the product. B makes the subject idea structural (the whole page is one subject's book), while D shows it inside the screens. D depends on the apps adopting this theme; B does not. If the four designers converge on Pastel Cards, D becomes the right site, and B's exercise-book cover is the stronger idea to borrow for a campaign page.

### Recommendation

Build **B · Subject Covers**. It carries the product's unique claim, notes shaped to the subject, in its structure: the colour of the cover is the subject, and changing it changes the note. It reads instantly to the first audience and extends to the apps, where folder tint is already a product concept. **C** is the strongest alternate for clarity and has the best privacy page. **A** is the most distinctive and the hardest to read cold.

## Responsive behaviour

See responsive-spec.md. B and D are drawn at 768, 1024 and 1920, and D at 320, on the Paper "Website" page.

## Open questions

1. Is "audio stays on the device" a product commitment the site may promise, or only today's architecture?
2. How will the apps be distributed: TestFlight, the App Store, a direct Mac download, or source only?
3. Is there a price, and does the notes service stay free while it runs on the owner's AI account?
4. Who is the publisher named in the footer and the privacy policy?
5. Should the site mention NotebookLM export before it is built?
