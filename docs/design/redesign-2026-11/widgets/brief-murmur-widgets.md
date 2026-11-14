# Murmur widgets for iPhone — redesign 2026-11

Paper: file "Murmur — Redesign" (`01M7DSP4VVWBK402732GMAY3TC`), page "iOS — Widgets".

## Users and moments

The student from the iPhone brief [ios/brief-murmur-ios.md, Users]: records in-person lectures,
pockets the phone, marks moments, reads and revises on the move. Each widget serves one moment
in that day.

| Moment | Job | Widget | Families |
|---|---|---|---|
| 09:00, class is starting | Start a lecture into the right folder in one tap | **Record** | systemSmall, accessoryCircular, Control Center control (1×1 and 2×1), Action Button, StandBy |
| 11:55, walking to the next room | Know which step each lecture is on, and whether anything needs a person | **Still being written up** | systemSmall, accessoryRectangular, accessoryInline |
| 17:20, on the bus home | See today's newest note without opening the app | **Latest note** | systemMedium |
| The week before an exam | Revisit one folder: its newest lectures, and one practice question | **Revise a folder** | systemLarge |

Every widget switches to **recording** while a lecture records (timer and Mark) and to **needs
you** when something blocks the next step.

## Content priority

The same order in every size; a lower item never displaces a higher one.

1. **Something needs you.** Notes did not generate; microphone off; speech model not on this
   phone. Shown in the app's own words [CaptureCardText.swift `CaptureBadge.of`,
   WaitingSectionText.swift, ios/states-murmur-ios.md].
2. **Recording now.** Live timer, mark count, Mark.
3. **Still being written up.** The step, in words. Headline is the Mac home pane's sentence:
   "One lecture is still being written up." / "Two lectures are still being written up."
   [HomePaneText.swift `headline`].
4. **The latest note.** Title, folder, time, the first line of its summary or its marked
   passage, marks.
5. **Record.** Reachable on small, medium, circular, StandBy and the control.

## Interaction

- **No scrolling.** Large shows three lectures and one question at most.
- **Buttons are App Intents, and there are three:** Record, Mark (only while recording), Try
  again (only on a failed generation). Everything else is a deep link.
- **Record.** iOS 18 and later: an audio-recording intent starts the lecture in place, and the
  Live Activity and Dynamic Island on the iPhone page take over. iOS 17: the tap opens Murmur on
  the recording screen, already recording. If the microphone has never been asked, the tap opens
  Murmur on the first-run microphone step instead.
- **No widget, control or button stops a recording.** Stop stays on the full-screen recording
  view.
- **Deep links:** `murmur://lecture/<id>`, `murmur://lecture/<id>#practice`,
  `murmur://lecture/<id>#transcript`, `murmur://record`, `murmur://settings/speech-model`; the
  microphone setting opens the system Settings page for Murmur.
- **Configuration:** Record, Revise and the control each take a folder (AppIntentConfiguration).
  Unconfigured, Record files into "no folder", the same as the app's default.
- **Refresh:** the timer is a system timer text and ticks without reloads. Status changes
  reload the timeline from the app and the sync queue; a recording strip (Spectrum) advances
  only at timeline reloads.

## Sizes (iPhone 15 Pro / 16, 393 × 852 pt)

systemSmall 158 × 158 · systemMedium 338 × 158 · systemLarge 338 × 354 · accessoryCircular
72 × 72 · accessoryRectangular 160 × 72 · accessoryInline one line. Content margin 16 pt. Text
floor 11 pt. Buttons at least 44 pt tall.

## Renderings

- **Full colour, light and dark.** Each direction's own palette.
- **Tinted (iOS 18).** Backgrounds become the system material; content goes white. Accentable,
  per direction: A, the record disc, folder line and current station; B, the highlighter swipe
  and record disc; C, the mark time and record disc; D, nothing (cards become white tiles).
- **Clear (iOS 26).** Glass background, white content; marks keep their shape (A disc, B
  underline, C doubled line) so they read without colour.
- **StandBy.** systemSmall pairs on the charger, backgrounds removed; night mode is red only.
- **Lock Screen.** Vibrant monochrome on the accessory background.

## Directions

All four borrow the iPhone page's directions unchanged [ios/brief-murmur-ios.md, Directions;
Paper "iOS — iPhone", D · Pastel Cards 00 presentation board]. In A, B and C, SF Pro (Inter on
the boards) carries every glance line and the direction's display face appears in titles of
15 pt and up; D uses Google Sans Flex throughout.

### A · Concourse (recommended, as on the iPhone page)

The strip map in miniature. Four stations, Saved, Transcribed, Uploaded, Notes, in the
folder's line colour; the current step is the yellow disc with a navy ring; pending steps are
hollow on a dashed line. Yellow appears nowhere else on a widget. Record lives on navy
signage. Large (Revise) runs the folder's line down the lecture rows like a route. Palette:
white, signage navy #0B1F3A, ink 2 #47566B, now yellow #FFC72C, record #D92D20, midnight
#061226, folder lines #1F5FD6 #138A4B #D7262E #C98500 #00808A #C2307A. Type: Overpass 800.

### B · Highlighter

What you marked comes back highlighted. Latest note quotes the passage a Mark caught, under a
yellow swipe; Revise lists the folder's newest marked passages; StandBy shows the last marked
line large. Folders are index flags. Pipeline state is deliberately quiet: words and a small
ring. Mark is the Live Activity's yellow pill with an ink edge. On the Action Button, a press
while recording is Mark. Palette: white, ink #141414, ink 2 #55575C, mark #F2FF4D (marks only),
record #E5251B, dark #111214, flags #9BE6FF #93F7B3 #FF9BE0 #FFC27A #D2BFFF #FFAD9E. Type:
Bricolage Grotesque 700–800.

### C · Spectrum

Each lecture is drawn to its own length: loudness as grey bars, sections as folder hairlines,
marks as doubled sodium lines, times in Geist Mono. State is line form: solid done, dashed
working, struck with a cross failed, always with words beside it. Dark-first; light is the day
plate. Palette: charcoal #121314, bone #ECE7DC, ash #A29E94, sodium #FFC93C (#8A5E00 on light
grounds), recording #FF5555, day plate #F5F5F4. Type: Geist 600, Geist Mono.

### D · Pastel Cards

The widget is the lecture's card. Small "still being written up" and medium "recording" are a
single card in the folder's colour; Record, medium "latest note" and large "Revise" are a
charcoal tray (#252525) holding cards and rounded-square controls (#3B3B3B, white glyphs; Record
uses the microphone glyph, as on the iPhone's Record pill). States follow the iPhone page and
add no hue: ready is a filled card; being written up is an outline in the folder's colour that
names the step with four pips; only on this phone is a dashed outline; failed is the card
desaturated with a dark "Notes did not generate" chip. Large shows two lecture cards and a
raised practice-question card (three cards do not fit 338 pt without breaking titles mid-word).
Folder tint slot → card: clay salmon #F2AB93, tan peach #F6CD8F, moss lime #E7EB9F, slate cyan
#94DCE8, sage teal #8FCDBF, rose pink #E895B0, unfiled lilac #C893D6. Ink #1A1A1A; dates use each
pastel's own muted ink (salmon #5B463E, peach #655742, lime #66674B, cyan #435C60, teal #3E514D,
pink #503A41, lilac #423645). Grey on charcoal no lighter than #8F8F8F. Type: Google Sans Flex
throughout. Presentation boards sit on peach #F6CD8F.

**Monochrome.** Tinted, clear, the Lock Screen and StandBy night remove every pastel. Cards
survive as tiles (translucent white fill or outline), and the date line gains the folder name
because the colour that named the folder is gone. StandBy keeps the card background
(not removable) in day mode.

## Accessibility

WCAG 2.2 AA: body text 4.5:1, large text 3:1, on every rendering's darkest and lightest
wallpaper. No state by colour alone: A pairs the disc with "step 4 of 4", B pairs the swipe
with "Marked at 27:41", C pairs every line form with words. Dynamic Type: at accessibility
sizes the summary or quote line drops first, then the stations or strip; titles never shrink
below Headline. VoiceOver reads each widget as one sentence, for example "Thermodynamics 4 —
Entropy. Making notes. Step 4 of 4." and "Recording, 23 minutes 14 seconds, 2 marks." Reduce
Motion: no widget animates.

## Out of scope

The Live Activity, Dynamic Island and the app's own Lock Screen recording treatment (iPhone
page). Meetings and dictation. Mac widgets. Search.

## Open questions

1. Should a widget be able to start a recording on iOS 17, by opening the app already
   recording, or should iOS 17 open the recording screen and wait for a second tap?
2. Are lecture titles and marked transcript passages acceptable on the Home Screen, StandBy and
   Lock Screen, where others can see them, or should those surfaces show a neutral title?
3. Should the Action Button's second press while recording be Mark (B and C) or open the
   recording screen (A and D)?
