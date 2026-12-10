# Murmur WORKLOG

One file to resume from, in any session. Newest facts win. Mark decisions Claude made alone as "Claude, unconfirmed".
Last updated: 2026-11-20. Branch `main`, HEAD is the latest commit on `main` (pushed; see `git log`). GitHub default branch is `main`.

---

## 1. Pick up here

### Current state
- Mac Library window (plan tasks 1-15) is built and committed. The final whole-branch review found 1 Critical, 4 Important and several Minor items. All 11 must-fix items are fixed (`e8c1327`..`401f4b6`). The re-review says all addressed, no new Critical/Important.
- Tests at HEAD: `swift test` 776/0, harness 773.
- NOT done: the eyes-on walk of the 20 manual checks (section 8). Nobody has looked at the window since the fix wave, except one Dark Mode screenshot.
- Integrated: `backend-skeleton` was merged into `main` as `277397f` (--no-ff, no conflicts). Tests were 776 before and 773 (harness) after the merge. `git push origin main` created `origin/main`; the remote had no main branch before.
- The remote's default branch is now `main` (switched 2026-11-14; `origin/HEAD` points at `origin/main`). The `gh` active account is `aariz-nanji`.
- The local `backend-skeleton` was kept: `git branch -d` refused because `origin/backend-skeleton` is stale at `6f7ccdd`. The local branch is fully merged into `main`. New work branches from `main`.
- The SDD scratch folder `.superpowers/sdd/2026-10-17-mac-library-window` was deleted after the merge.
- Redesign: every requested design deliverable is complete in Paper ("Murmur — Redesign") across website, iOS, desktop and widgets. **Direction D (Pastel Cards) is chosen for all surfaces and will be built**, borrowing A/C's stage strip for processing clarity. D ships dark-only for now.
- 2026-11-20: the Paper file now holds **only D**. 81 A/B/C boards were deleted after 1x exports to `docs/design/redesign-2026-11/archive-abc/` (see its README). The four brief boards were kept and trimmed to the shared rules plus D. New D boards: iOS row "D · Folders & states" (F1–F6, `p-3-0` y 10250) and two Mac boards (popover/offer states; Library transcript while notes are written, `p-4-0` y 8400). Consistency fixes across existing D boards: banned privacy phrases, per-pastel date ink on Mac cards, Google Sans Flex on Mac (and website) boards, one recording red, manual Start recording in the Mac popover.
- `PRODUCT.md`, this file and `docs/design/redesign-2026-11/` are approved for commit (see Decisions log).

### Next steps
1. The D design system and build plan (in progress): `DESIGN.md` and `docs/superpowers/plans/2026-11-14-pastel-cards-redesign.md`.
2. iOS onboarding, Settings and the Lock Screen recording designs are drawn (24 boards on `p-3-0`, see section 5). Next: build them, and work through the follow-ups in section 6.
3. Run the manual checks by eye (section 8): start with 18, 19, 20, then 3, 4, 13; step 15 needs rewording first (plan defect).
4. Update the library spec for search plus the new server search endpoint (search overrides the spec's exclusion; note text and transcripts need backend work).
5. Optional: clear SHOULD/DEFER items in section 7; drop `Figtree-SemiBold.ttf` and `Figtree-Bold.ttf` into `Resources/Fonts/` and switch the two `MurmurFontFace` cases.

---

## 2. Where things live

| Thing | Location |
|---|---|
| Plan (Mac Library window) | `docs/superpowers/plans/2026-10-17-mac-library-window.md` |
| Spec | `docs/superpowers/specs/2026-10-17-mac-library-window-design.md` |
| Product doc | `PRODUCT.md` |
| Design docs | `docs/design/redesign-2026-11/{desktop,ios,website,widgets}/` (briefs, assumptions, states, journeys; website also has copy, sitemap, decisions, assets/) |
| SDD ledger (scratch, deleted after merge) | `.superpowers/sdd/2026-10-17-mac-library-window/` (progress.md, final-review.md, final-rereview.md, final-fix-report.md). Everything durable is copied into this file. |
| Inspiration screenshots | `/Users/AarizWork/Documents/Screenshots/Screenshot 2026-11-14 at 3.21.{16,20,23,27} pm.png` |

### Paper
- Current file: **"Murmur — Redesign"**, fileId `01M7DSP4VVWBK402732GMAY3TC`. Pages:
  - Website `p-2-0`
  - iOS — iPhone `p-3-0`
  - Desktop — macOS `p-4-0`
  - iOS — Widgets `p-5-0`
  - "Page 1" (empty)
- Archived old file: **"Murmur Ui"**, id `01M353GQHX19G6Z7J57G3YEZC1`. 5 pages: Main app ui, Note format, Icon, Light mode, Desktop. The Icon page held 8 icon artboards. Palette was terracotta #C25B3E with Figtree/Inter. Restore with Paper `unarchive_resources` or the Archive page.
- Note: the Mac Library plan reads its numbers from the old "Murmur Ui" Desktop page (`p-5-0`, artboards `UC-0`, `11G-0`, `13J-0`). Unarchive it if you need to re-check fidelity.

### Commands and rules
- `swift test`
- `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`
- `Scripts/bundle.sh debug` then `open build/Murmur.app`
- Never `git add -A`; stage exact paths.
- Never run `pnpm smoke:notes` (paid API calls) or `pnpm db:migrate` (writes production).
- Pre-existing flake, not from this work: `NotesAPITests.testADriverWorksAgainAfterALoopHasFinished` failed once (3 != 2), passed on rerun. File separately.

---

## 3. Decisions log

| Date | Decision | Why | Decided by |
|---|---|---|---|
| 2026-11-14 | Tasks 11-13 had been committed in an earlier session without review; reviewed retroactively, all clean | Process gap; reviews saved as task-11/12/13-review.md | Claude |
| 2026-11-14 | Activation policy has one authority: `LibraryActivation.policy` decides, `AppState` is the only caller of `NSApp.setActivationPolicy`. "Show in Dock" is a floor: `.regular` if showInDock OR any window open (minimised counts) | Two authorities over one NSApp state would drop a user's explicit Dock preference when the last window closed | Claude, unconfirmed |
| 2026-11-14 | Library window pinned to light appearance (`window.appearance = .aqua`, Library-only `pinsLightAppearance` flag) | Spec: "light-surface only in v1"; sidebar was dark-on-dark in system Dark Mode | Claude, per spec |
| 2026-11-14 | Retry buttons drawn as an accent pill | System style was invisible on the paper background. Now optional to revert (re-review) | Claude |
| 2026-11-14 | A Regenerate reply is dropped if the user switched lecture | Stale-write race (I1) | Claude, from final review |
| 2026-11-14 | Home pane says "No lectures yet." only when the list has loaded empty; otherwise date eyebrow and footer only | Offline/loading must not read as empty (I2) | Claude, from final review |
| 2026-11-14 | Reopening the window refreshes an open note without resetting transcript toggle or regeneration note | Spec's recovery path for Regenerate (I3) | Claude, from final review |
| 2026-11-14 | Dock click restores a minimised Library, then Settings, then onboarding | Dock icon now exists whenever Library is open (I4) | Claude, from final review |
| 2026-11-14 | Full UI redesign from scratch. Old Paper work archived, not deleted | User request | **user** |
| 2026-11-14 | Designers use the intent and impeccable skills, one agent per surface: website, iOS, desktop, plus iPhone widgets | User request | **user** |
| 2026-11-14 | No file-level Paper tokens; each page keeps its own palette | Parallel agents would clobber each other | Claude, unconfirmed |
| 2026-11-14 | Each surface gets 2-3 directions plus new **D · Pastel Cards** from the user's inspiration. Spec: charcoal ~#252525; rounded-square controls ~#3B3B3B, white icons; pastels salmon #F2AB93, peach #F6CD8F, lime #E7EB9F, cyan #94DCE8, lilac #C893D6, pink #E895B0, teal #8FCDBF; 2-column masonry, radius ~10-12; geometric sans in the Google Sans family; dark FAB; peach #F6CD8F presentation backdrop. Card colour = folder/subject, mapped from stored tints sage, tan, clay, slate, moss, rose. States use the card language, no new hues | User supplied the references (4 screenshots); spec written by Claude from them | **user** (direction), Claude (spec details) |
| 2026-11-14 | Website must be responsive at every size; responsive spec and 768/1024/1920 artboards requested | User request | **user** |
| 2026-11-14 | Website copy never claims "nothing leaves the device". Says audio stays on the device; transcript goes as text to Murmur's server then an AI provider (OpenAI by default) | Accuracy of the privacy claim | design agent (website), unconfirmed |
| 2026-11-14 | Canonical D tint mapping: sage→teal, tan→peach, clay→salmon, slate→cyan, moss→lime, rose→pink, unfiled→lilac. Website and widgets adopted it | Needed one shared mapping | Claude / design agent, unconfirmed |
| 2026-11-14 | D red recording dot is the one exception to "no new hues" on desktop; widgets use an ink dot instead | Recording must read at a glance on the Mac | design agent, unconfirmed; superseded by the user's approval above; widgets now red too |
| 2026-11-14 | Search is in scope on desktop and iOS. Overrides the library spec's exclusion; the spec must be updated before search is built. Desktop designs search for directions C and D, iOS for A and D. Widgets unaffected | User decision | **user** |
| 2026-11-14 | Red recording dot approved as the one exception to "no new hues" across Murmur. Widgets D switches its ink dot to red wherever colour renders | User decision | **user** |
| 2026-11-14 | Desktop search scope: titles, folders, every note section, transcripts. Note text and transcripts need a new server search endpoint | Design agent assumption; backend work is outside the library spec | design agent (desktop), unconfirmed |
| 2026-11-14 | Website responsive spec governs over artboards; breakpoints 320-1920+, 1312 max width; B tabs wrap below 1024; D mockups art-directed per width | Responsive requirement from user | design agent (website), unconfirmed |
| 2026-11-14 | Website English subject moved from lilac to tan (peach) | Lilac means unfiled in the canonical mapping | design agent (website), unconfirmed |
| 2026-11-14 | Widgets D recording dot is red #FF6B5E with 1.5pt ink ring (ink dot kept in tinted/clear/Lock Screen/StandBy night) | Implements the user's red-dot approval | design agent (widgets) |
| 2026-11-14 | Light-mode Library only; dark mode not built in v1 | Spec "Not building" | Claude, per spec |
| 2026-11-14 | Mac model lives for the process lifetime (not per window) | Task 15 lifetime decision; makes I3 refresh necessary | Claude, unconfirmed |
| 2026-11-14 | Direction D (Pastel Cards) is chosen for all surfaces and will be built. Borrow A/C's stage strip for processing clarity | User pick | **user** |
| 2026-11-14 | Date ink on cards is a muted ink per pastel, not a single #333333 | Resolves the desktop/iOS divergence | **user** |
| 2026-11-14 | D ships dark-only for now | Scope | **user** |
| 2026-11-14 | Commit `PRODUCT.md`, WORKLOG and the design docs | User approval | **user** |
| 2026-11-14 | Audio wording describes current behaviour only, makes no permanent promise, and is deliberately non-specific because of possible legal complications, including recording minors' voices. User's view: the actual audio doesn't need to go to the cloud | Legal caution | **user** |
| 2026-11-14 | Marketing copy can stay general, but the privacy policy must still accurately disclose what is sent and to whom (transcript text goes to Murmur's server and an AI provider), especially where minors may be recorded | Accuracy of disclosure | Claude note — needs legal review |
| 2026-11-14 | The iOS app keeps supporting older iOS. No Dynamic Island transcription progress, only state | Scope; avoids `BGContinuedProcessingTask` / iOS 26 target | **user** |
| 2026-11-14 | Lock Screen Live Activity has no Stop button, only Mark | Safer against accidental stop | **user** |
| 2026-11-14 | Showing the lecture name on the Lock Screen while recording becomes a setting chosen in onboarding, default hidden. The same setting governs what widgets show on the Home Screen, Lock Screen and StandBy | Privacy | **user** (setting); default and widget scope are Claude's choice, unconfirmed |
| 2026-11-14 | Mark labels become a setting chosen in onboarding: "just a tap" or "tap, then optional word". Default is just a tap | Keeps marking fast | **user** (setting); default is Claude's choice, unconfirmed |
| 2026-11-14 | On iOS 17, tapping Record on a widget opens the app already recording | Fewer taps | **user** |
| 2026-11-14 | While recording, the Action Button adds a mark | Consistent with Mark | **user** |
| 2026-11-14 | A lecture can't override its folder's subject; the folder decides, so move the lecture instead | Simpler model | **user** |
| 2026-11-14 | The Mac menu-bar popover gets a manual "Start recording" for calls and lectures the detector misses, alongside the detection offer | Detector misses some calls | **user** |
| 2026-11-14 | Search covers titles, folders, every note section and transcripts. A server search endpoint is required | Confirms the design agents' assumed scope | **user** |
| 2026-11-14 | Murmur is paid, by subscription. Price comes later; the website shows placeholder pricing | Business model | **user** |
| 2026-11-14 | The website mentions NotebookLM export as "coming soon" | Marketing | **user** |
| 2026-11-14 | (17) iOS ships via the App Store. The Mac ships as a direct download from the website, signed and notarised. Download buttons become an App Store badge and a Mac download | Distribution | **user** |
| 2026-11-14 | (18) The publisher name stays a placeholder for now | Not decided yet | **user** |
| 2026-11-14 | (19) Processing shows named stages only (Saved → Transcribed → Uploaded → Notes), with no percentage, on Mac and iOS | No field carries progress today | **user** |
| 2026-11-14 | (20) User approved switching the GitHub default branch to main. **Done**: default branch is now `main`; `gh` active account switched to `aariz-nanji`; `git remote set-head origin -a` run | Default branch was `backend-skeleton` | **user** (approval); applied |
| 2026-11-14 | (21) New iOS feature: pressing the Action Button starts a recording, with an active Lock Screen Live Activity. On iOS 18+ this uses AudioRecordingIntent; on iOS 17 it opens the app already recording. A notification or Live Activity lets you choose the folder. While recording, a Mark button in the Live Activity bookmarks from the Lock Screen, and the Action Button also marks | Fast capture from the Lock Screen | **user** |
| 2026-11-14 | (22) iOS has no dropdown in notifications or Live Activities. Folder choice uses App Intent buttons (cycle through recent folders, or a few recent folders plus "Choose…" which opens the app). The designer is drawing it | Platform limit | Claude note, unconfirmed |
| 2026-11-14 | (23) "Do the six stored tint names map one-to-one?" is answered by the canonical tint mapping. Resolved | See canonical mapping above | Claude |
| 2026-11-24 | (24) Action Button gesture: **one activation starts recording, the recording keeps going after the button is released, the next activation stops and saves it** (normal save path: outbox, then transcription). Supersedes "while recording, the Action Button adds a mark"; Mark lives on the Live Activity. The activation is the system press-and-hold, which fires the intent once; there is no release-event API, so Murmur does not implement "record only while held" and nothing stops on release | Explicit gesture spec | **user** |
| 2026-11-24 | (25) The recording intents (Start or Stop, Start, Stop, Mark) are `LiveActivityIntent`s as well as `AudioRecordingIntent`s (iOS 18+). Without `LiveActivityIntent` the background Live Activity request was refused ("Requester is not foreground") and the background microphone then recorded nothing | Root cause of the simulator mic freeze | Claude, verified in the iOS 27.2 simulator |
| 2026-11-24 | (26) A toggle within 1.5 s of a start or a stop is ignored (debounce). After a crash or kill mid-recording, the next toggle saves the recording from disk and takes the stale Live Activity down instead of starting a new one | Double-fire safety; the Lock Screen still says "Recording" | Claude, unconfirmed |
| 2026-11-28 | (27) App icon is Icon 4 "Four Stages" on iPhone and Mac. **Default = Original** (tile `#E895B0`, bars `#1C1C1C`); the other seven colourways on the Paper board "08 Four Stages · colour options" are alternates in Settings › App icon, with Default first | The user chose Icon 4 but no final colourway. Original is the board's baseline ("Concept 04 as chosen"), so it ships until the user picks. The board's own recommendation (Rose Ink) is one tap away. Changing the default later is a one-line change to `AppIconVariant.default` plus `Scripts/make-icon.sh` | **user** (Icon 4); Claude, unconfirmed (Original as default) |
| 2026-11-28 | (29) Mac updates (plan Q2): **Sparkle 2 with GitHub Releases as the host** (Q2 option c). Sparkle 2.10.1 via SwiftPM; XPC services left out because Murmur is not sandboxed; daily automatic checks on by default; the feed URL is one build-time setting, `MURMUR_APPCAST_URL`. **Hosting is still undecided**: (a) make `Murmur-App` public, or (b) a separate public releases-only repo. The default URL is (a)'s and returns 404 while the repo is private | Direct-download Mac build needs updates; the source repo is private | Claude, per brief (hosting pending the user) |
| 2026-11-28 | (28) The Mac swaps its icon only through `NSApp.applicationIconImage` while it runs, never `NSWorkspace.setIcon` on the bundle. Finder, Launchpad and the Dock show Default (Original) whenever Murmur is not running; Settings says so | Writing into Murmur.app breaks the Developer ID signature, notarization and the TCC grants tied to it | Claude, per brief |

---

## 4. Change log

Range base `66b633f` (Task 13). Branch HEAD was `401f4b6`; `main` is now `277397f`. Commits below are all 2026-11-14.

### Integration
| SHA | Subject |
|---|---|
| `277397f` | Merge branch 'backend-skeleton' (pushed; created origin/main) |
| `1053110` | docs: product context, work log, and the redesign's design docs (directions A–D) (pushed) |

### Earlier session (Nov 11), reviewed retroactively 2026-11-14
Tasks 11-13: `9fd3622` (Task 11 kit, Oct 19) feat(kit): an outline item's timestamp, and the shape the Mac's renderer is handed; `978d91a` (Task 11 NoteSectionViews), `c48672d` (Task 12), `66b633f` feat(mac): a home pane that says what is still being written up (Task 13).

### Task 14
| SHA | Subject |
|---|---|
| `3557c16` | feat(mac): assemble the three panes into one resizable split view |

### Task 15
| SHA | Subject |
|---|---|
| `d9e663b` | feat(mac): open the lecture library from the menu bar, with a Dock icon while it is up |

### Task 15 fix round 1
| SHA | Subject |
|---|---|
| `8b23e9f` | fix(mac): count the window being opened when deciding the activation policy |
| `f24001f` | fix(mac): give the Library's Retry buttons an explicit style that reads on the paper |

### Final-review fix wave (`f24001f`..`401f4b6`)
| SHA | Subject | Finding |
|---|---|---|
| `e8c1327` | fix(mac): pin the Library window to the light appearance | C1 |
| `7d13f6f` | fix(mac): drop a Regenerate answer that arrives after the lecture changed | I1 |
| `1b926c1` | fix(mac): the home pane makes no claim about a library it has not loaded | I2 |
| `61aa6ec` | fix(mac): re-read the open note when the Library is shown again | I3 |
| `0c24dca` | fix(mac): count a minimised Library as open, and bring it back on a Dock click | I4 |
| `401f4b6` | chore(mac): correct inaccurate library comments, and make the tabular-figure tests fail rather than skip | I5, queued a/b/e/f, comment fixes |

Earlier in the plan (tasks 1-13) the range `7380128..66b633f` includes the out-of-plan tabular-figures fix `5b29993` (Font.monospacedDigit was a no-op on custom fonts; ported the iOS NSFontDescriptor fix).

Tests: `swift test` 776/0. Harness 773.

### Google Drive export (2026-11-24, branch `feature/drive-export`, W1–W6)
- **What was built.** This follows the spec `docs/superpowers/specs/2026-11-20-drive-export-design.md` and the plan `docs/superpowers/plans/2026-11-20-drive-export.md`. The user approved every recommended decision (1–17) on 2026-11-24.
  - Backend: `users` and `devices.user_id` (migration `0007_opposite_captain_flint.sql`, which creates a default user called "Owner"); server-side Google OAuth limited to `drive.file`, with encrypted refresh tokens; Drive folders and pairings; an export runner (mirror, map, single) with idempotent Doc upload.
  - MurmurKit: models, `DriveExportText`, the API client and `ExportProgressDriver`.
  - iOS: a Settings group, export and progress sheets, single-lecture export and folder pairing.
  - Mac: a Drive Settings tab, Library export, sidebar pairing and a menu command.
- **W6 review fixes.**
  - A paused run now keeps `nextPollMs`, so the apps notice a reconnect.
  - The driver restarts draining by itself when a paused run resumes, and the Mac model's workaround is gone.
  - The Mac resumes active exports at launch.
  - The apps' Drive strings moved into `DriveExportText`.
  - The forced harness compiles `DriveSettingsModel`.
  - One drain-scheduling log is now redacted.
- **Tests at merge.** Backend 751 passed, typecheck 0 errors. `swift test` 896/0. Forced harness 893. The iOS simulator build (iPhone 18 Pro) and `Scripts/bundle.sh debug` both succeed.
- **Owner steps; no agent has done any of these.**
  - Google Cloud setup.
  - `pnpm db:migrate` (migration 0007).
  - Run `backend/scripts/check-drive-export.ts` once (W1-0) and paste its answers into the plan. Every Google REST shape is UNVERIFIED until then.
  - The plan's manual verification checklist.
  - The order is in `backend/README.md`, "Google Drive export → Owner setup, in order".
- **Proposed follow-ups.** Not built; each needs an API change.
  - A bulk-export `folderId`, so "Export folder" is one run instead of one single run per lecture.
  - A per-folder "don't export" in map mode. Today `unmapped` is one choice per run.

### Sparkle updater (2026-11-28, branch `feature/mac-sparkle-updater`, not merged)
- **What.** `Package.swift` adds Sparkle (`upToNextMajor(from: "2.10.1")`) to MurmurCore. `Sources/MurmurCore/Update/AppUpdater.swift` wraps `SPUStandardUpdaterController`. It runs only when Info.plist has both `SUFeedURL` and `SUPublicEDKey`, so `make run` builds have no updater. `UpdateSettingsSection.swift` adds Settings › General › Updates ("Automatically check for updates", the version and a Check button) and the `CheckForUpdatesButton` used in the app menu (after About) and the menu-bar menu (after Settings…). The hunks in `MurmurApp.swift`, `MenuBarView.swift` and `SettingsView.swift` are two lines each, or fewer.
- **Info.plist.** Default version is 0.1.1 (2). `SUEnableAutomaticChecks` is true and `SUScheduledCheckInterval` is 86400. `bundle.sh` injects `MURMUR_VERSION`, `MURMUR_BUILD`, `SUFeedURL` (`MURMUR_APPCAST_URL`, default `https://github.com/aariz-nanji-vizible/Murmur-App/releases/latest/download/appcast.xml`) and `SUPublicEDKey` (`MURMUR_SPARKLE_PUBLIC_KEY` or `Resources/SparklePublicKey.txt`).
- **Signing order** (`bundle.sh`): Sparkle's `Installer.xpc` and `Downloader.xpc` when present (removed here, because the app is unsandboxed), then `Versions/B/Autoupdate`, `Versions/B/Updater.app`, `Sparkle.framework`, any other nested code deepest first (the `find` now covers `*.app` and `*.xpc`), and the app last. Every step uses the same identity, `--options runtime` and `--timestamp`, and never `--deep`. `release-mac.sh` checks each Sparkle piece for the Developer ID authority, the runtime flag and a timestamp. It refuses a build with no `SUPublicEDKey`, and its last step runs `Scripts/make-appcast.sh` on the stapled DMG.
- **Appcast** (`Scripts/make-appcast.sh`, `make appcast DMG=…`). Reads the version, build and minimum macOS from the app inside the DMG. Signs with `sign_update` (keychain account `murmur`, or `MURMUR_SPARKLE_KEY_FILE`), then checks the signature against the app's own `SUPublicEDKey` with OpenSSL. Writes a one-item `appcast.xml` with `sparkle:version`, `shortVersionString`, `minimumSystemVersion`, `releaseNotesLink`, and the enclosure URL, length and `edSignature`.
- **Verified end to end (local feed, throwaway key from OpenSSL in the scratchpad, never in the keychain).** vA 0.1.1 (2) and vB 0.1.2 (3) were built with `release-mac.sh` (arm64), Developer ID with the hardened runtime. **Both were notarized**: four `murmur-notary` submissions accepted, `spctl` reports "Notarized Developer ID". vA was installed at `~/Applications/MurmurUpdateTest`, launched with `MURMUR_DEBUG_UPDATE=check`, and fetched the appcast and DMG from `127.0.0.1:8765`. Sparkle verified and installed vB and relaunched it in about 1 s. Afterwards: the bundle is 0.1.2 (3); Identifier `com.aariznanji.murmur` and TeamIdentifier 8G3H3PA9XJ; the designated requirement is byte-identical to vA's and to the installed 0.1.0's; `codesign --verify --strict --deep` passes; `spctl -a -t exec` accepts it as Notarized Developer ID; the stapler ticket validates. Application Support (minus Logs) was identical by manifest (sha256). The defaults domain gained only Sparkle's own `SU*` keys, which were removed after the run. Microphone status was `notDetermined` before and after: this Mac has no grant for the bundle id right now, because a parallel agent was resetting TCC, so the grant itself could not be exercised.
- **Rejections.** Tampered DMG (one byte in a sealed resource): rejected, "EdDSA signature does not match". Intact notarized vB with an EdDSA signature from another key: rejected. Ad-hoc-signed vB with a foreign key: rejected. **Ad-hoc-signed vB with our valid EdDSA signature: accepted and installed.** That is Sparkle's documented key-rotation policy (EdDSA *or* Apple code signing must pass). There is no setting to require both, so the EdDSA private key is as sensitive as the Developer ID certificate. Such an update would lose TCC grants, because its designated requirement differs. The ad-hoc variants used a stub executable, so a differently signed Murmur never ran against the login keychain.
- **Notes.** 0.1.0 has no updater, so its users install 0.1.1+ by hand once. `swift package resolve` blocked on a login-keychain read while downloading the Sparkle binary; `--disable-keychain` avoided it. `swift test` 945/0.

### iOS: transcribing with the screen off (2026-11-30, branch `feature/ios-locked-transcription`, not merged)
- Spec: `docs/superpowers/specs/2026-10-02-transcribing-with-the-screen-off-design.md`. Built on it; deviations below.
- **MurmurKit.** `CaptureFinisher.finish` is now durable write → `ContinuedTranscriptionHost.submit` → inline only if refused (returns `FinishRoute`). `resumeUnfinished` loops: re-reads the outbox after each recording, tracks attempted ids (terminates on parked failures), works oldest first, reports position/total (`TranscriptionRunStatus`, 1000 units per recording, total only grows). `startResume` gives "Finish transcribing" the same route as Stop. Cancellations carry a reason through `TranscriptionStopSignal`.
- **Chunk checkpoints** (`TranscriptCheckpoint`): segments plus a resume cursor, written after every 30 s chunk to `Documents/SyncQueue/Checkpoints/<id>.json` with `DurableFile` (temp file, fsync, rename). Owned by `SyncQueue`: deleted on `remove` (discard) and when the transcript lands; never written for a missing entry. `ChunkedTranscriber.transcribe(_:context:)` skips finished chunks and restarts from zero if the checkpoint does not match (sample count, stride, engine, id). An interruption now costs at most the chunk in flight.
- **New reason `.interrupted`**: iOS took the time back, or a recording pre-empted the pass. Row: "Transcribing paused · picks up where it left off" (not attention). Resumes by itself; `.transcriptionFailed` (system-UI Stop, engine failure) waits for "Finish transcribing".
- **App target.** `BackgroundTranscription` (`ios/MurmurNotes/Sync/`): iOS 26 `BGContinuedProcessingTask` (strategy `.fail`, title = lecture, "Transcribing · 1 of 3", progress per chunk, `updateTitle` per recording, expiration → `.transcriptionFailed` + `setTaskCompleted(false)`); otherwise inline under `beginBackgroundTask` (expiry → `.interrupted`, schedule resume); `BGProcessingTask` `resume-transcription` (no network, no external power) for interrupted passes; resume on every library refresh (launch, foreground). A recording starting cancels the pass as `.interrupted`; the "busy transcribing" refusal is gone. Pacing between chunks: a live recording holds, thermal `.critical` holds 30 s, `.serious` rests 10 s, Low Power rests 2 s.
- **Live Activity after Stop**: the recording's activity is kept and becomes "Your recording" + "Saved · Transcribing on this iPhone" → "Writing notes" → "Notes ready" (ends 30 min later), plus "Saved · Waiting to upload", "Saved · Transcribing paused", "Saved · Transcribing did not finish", "Saved · Needs the speech model". No progress bar. An after-Stop card left by a dead process is ended at launch and is not counted as an orphaned recording.
- **Data protection**: outbox entries, checkpoints (and their directories), recordings and models get `completeUntilFirstUserAuthentication`, stated per kind in `MurmurFileKind` and applied at launch and on every durable write. The app has no Data Protection entitlement, so this was already iOS's default; it is now a decision rather than a default.
- **Info.plist**: `UIBackgroundModes` audio + processing; `BGTaskSchedulerPermittedIdentifiers` `com.aariznanji.murmurnotes.transcribe.*` and `com.aariznanji.murmurnotes.resume-transcription`. `NSSupportsLiveActivities` kept.
- **Spec deviations** (Claude, unconfirmed):
  1. *Deployment target stays iOS 17.* The spec raised the app to 26 and dropped older iOS. The redesign states doc (2026-11, newer) still has iOS 17 Action Button states and build 4 ships to 17, so iOS 26 is `#available`-gated and iOS 17–25 get `beginBackgroundTask` + `BGProcessingTask` + resume on foreground.
  2. *Wildcard identifier.* The iOS 26 SDK header says continued-processing identifiers "ought to use wildcard notation" (`<bundle>.<context>.*`) and a handler is registered per submission (registering one id twice kills the app). So `transcribe.*` with a UUID suffix per submission; "one run at a time" is still enforced by `CaptureFinisher`, not the scheduler.
  3. *No `.gpu` resource.* It needs the `com.apple.developer.background-tasks.continued-processing.gpu` entitlement. Instead nothing uses the GPU: Parakeet is CPU + Neural Engine (FluidAudio default), and WhisperKit's mel front end is pinned to the CPU on iOS (Mac unchanged).
  4. *Chunk-level checkpointing built* (spec "Not building") because the task asked for no restart from zero.
  5. *Automatic resume built* (spec "Not building") but only for `nil`/`.interrupted` entries and only when the speech model is already on the phone, which removes the spec's reason (an automatic resume can never start the 600 MB download).
  6. *iOS 26 expiration and the system-UI Stop both read as "Transcribing did not finish"*: the API does not say which one happened, and the design names the row for the user's Stop.
- Tests: `swift test` 1002/0 (972 + 30 in `LockedTranscriptionTests`); forced harness 999 passed; `MurmurNotesTests` 27/0 (20 `RecordingToggleTests` + 7 `BackgroundTranscriptionConfigTests`); iOS build on iPhone 18 Pro simulator clean, no warnings in touched files.
- Simulator (iPhone 18 Pro, iOS 27.2, models already on the "Murmur ActionButton" sim, local-only fake key + `127.0.0.1:9` server, not committed): `BGTaskScheduler` reports "not available on this platform", so every run took the inline fallback, as designed. Verified: orphan adopted and auto-resumed; killed at checkpoint 3/8 → entry kept with no reason → relaunch "resuming at chunk 4/8" and finished (8 segments) with the app backgrounded; offline the transcript waits in the outbox (not re-transcribed, not parked); preemption (`preemptForRecording`) → `.interrupted` at 3/29, row "Transcribing paused · picks up where it left off", resume at 4/29; background-time expiry after ~27 s → `.interrupted` at 11/29, resume task requested, foreground → "resuming at chunk 12/29" → all 29 segments, checkpoint deleted. Not possible in the simulator: a real recording (no audio input device on this Mac), the continued-processing system UI, BG task launch/expiry simulation, lock-screen Data Protection. Those are in section 8.

### App icon: Icon 4 "Four Stages" (2026-11-28, branch `feature/icon4-app-icons`, not merged)
- **One source for every icon.** `AppIconVariant` (MurmurKit) holds the eight colourways and the bar geometry read from the Paper board's SVG (bars x 13/33/53/73, w 14, heights 44/72/56/30; the board's small cut, w 17, below 40 px). `AppIconArtwork` (MurmurCore, CoreGraphics only) draws them. `Scripts/make-icon.sh` compiles both into `build/icon-art` and writes `build/Murmur.icns` (default), the iOS icon sets (`make-icon.sh ios`) and SVG masters (`docs/design/app-icon/`). Replaces `Scripts/make-icon.swift` and the terracotta waveform-M icon on both platforms.
- **iOS.** `AppIcon` is Original; seven alternate sets `AppIcon-<Name>` via `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES` (actool writes `CFBundleAlternateIcons`). Settings › App icon (`AppIconSettingsGroup`) calls `setAlternateIconName`, nil for Default. Single-size 1024 sets, not an Icon Composer `.icon`: the target is iOS 17, the art is flat, and generated sets stay byte-reproducible. **The alternate names are persistent: iOS keeps the chosen name across updates, so never rename one.**
- **Mac.** `.icns` on the macOS grid. Settings › General › App icon stores `appIcon` in UserDefaults and `AppIconDock` sets `NSApp.applicationIconImage` at launch and whenever Murmur gains a Dock tile. Limitation in decision 28.
- **Verified.** `swift test` 933/0; iOS simulator build; `RecordingToggleTests` 20/20; `make bundle` with `codesign --verify --strict`. Simulator: fresh install shows Original; switching to Rose Ink, Teal Glow and back to Default changes the Home Screen and `alternateIconName`; the choice survives a reboot, a same-build reinstall and an update to build 5; installing over the pre-icon `main` build shows Icon 4 and launches. Mac Dock image, persistence across relaunch and Default checked in a bundled harness (not the full app: a second, differently signed Murmur would raise a Keychain prompt and drain the shared outbox).
- **Not verified by eye.** The Mac Settings section and the real Dock tile (no screen capture was taken); the iOS picker by tap (the change was driven through the same code path by a DEBUG launch argument, `-MurmurAppIcon <variant>`).

### Menu-bar icon: Icon 4 template (2026-11-30, branch `feature/menubar-icon4`, not merged)
- **What.** The status item is Icon 4 drawn as a monochrome template `NSImage` (18 x 18 pt, black and alpha only), replacing the state-dependent SF Symbols. `MenuBarIcon.swift` holds the state (`MenuBarIconState.resolve`), labels, motion (`MenuBarIconAnimation`) and drawing (`MenuBarIconArt`); `MenuBarIconDriver.swift` follows `AppState` through Observation and runs a 10 Hz timer only while something moves.
- **Geometry.** Derived from `AppIconGeometry.small` at 0.2 pt per board unit, rounded to whole points (heights to even points so each bar is centred on the 18 pt canvas): bars 3 pt wide on a 4 pt pitch (1 pt gaps), heights 10/16/12/6, corner radius 1.5. Mark origin 1.5 pt, snapped down per scale (1 pt at 1x, 3 px at 2x), so every bar edge is on a pixel.
- **States (most urgent first).** Recording dictation and recording a class: three bars follow the last three input levels (silence about half height) and a 4.5 pt solid dot replaces the fourth bar. Processing (dictation transcribing or inserting, or "Finish transcribing" running): stages fill 1-2-3-4 at 0.4 s each, faint bars at 35% alpha. Error: the fourth bar becomes "!". Quiet ("didn't catch that"): four 4 pt pills. Preparing (model downloading, loading, warming): all bars faint. Model missing (failed or never loaded) and not connected: a hollow ring replaces the fourth bar, the D design's "not set up" badge. Otherwise ready (the plain mark). Reduce Motion: recording holds the mark plus dot, processing holds at 2 of 4. The desktop design names no red dot for the menu-bar icon (its red dot is the popover chip), so every state stays template.
- **Accessibility.** Each state has its own label ("Murmur, recording a class", …). `MenuBarExtra` ignores the label view's accessibility label (AXTitle stayed "Murmur"), so the driver sets the title on the `NSStatusBarWindow` content view, matched by class name; it does nothing if a later macOS renames the class.
- **`AppState.isMacConnected`.** A stored copy of `MacEnrolment.isEnrolled` (a Keychain read), read in `start()` and updated by `connectedToServer()` and `disconnectFromServer()`.
- **`MURMUR_DEBUG_MENUBAR_ONLY=1`.** Launches only the status item: no hotkeys, meeting watcher, model, outbox drain or Keychain read. Lets a worktree build run beside the installed copy without a Keychain prompt or a second drain of the shared outbox.
- **Verified.** `swift test` 991/0, forced harness 988 (`MenuBarIconTests`, 19 tests). Contact sheets rendered offscreen (aqua and darkAqua, highlighted, tinted backgrounds, 1x and 2x, magnified). A copy of the `make bundle` build ran with `MURMUR_DEBUG_MENUBAR_ONLY=1`; System Events, by pid, read an `AXMenuExtra` titled "Murmur, speech model missing" at 36 x 24 pt. Not verified: the live tint in a real menu bar (no screen capture), and the recording and processing motion live (no hotkey pressed).
- **Found, not fixed.** On `main`, a plain ad-hoc `make bundle` will not launch: under the hardened runtime, dyld refuses the ad-hoc Sparkle.framework ("different Team IDs"). The check above used a scratch copy re-signed ad-hoc without the hardened runtime. Needs `com.apple.security.cs.disable-library-validation` for ad-hoc builds, or a real identity.

---

## 5. Design status

Paper file "Murmur — Redesign". Docs in `docs/design/redesign-2026-11/`.

| Surface | Directions (one-line pitch) | Designer's recommendation |
|---|---|---|
| iOS | **A Concourse**: campus wayfinding; a lecture is a line with 4 stations (Saved, Transcribed, Uploaded, Notes), navy + "now" yellow, Overpass. **B Highlighter**: revision desk; a Mark becomes a yellow swipe, white + ink, Bricolage Grotesque. **C Spectrum**: lecture as a spectrum strip; charcoal + sodium, Geist/Geist Mono | **A** (keep B's mark-to-note payoff; C's dark recording screen for dim theatres) |
| Desktop | **A Catalogue**: reading room; green rail, violet date stamps, Literata. **B Highlighter**: white, six swipe colours, Geist. **C Line**: transit diagram; enamel rail, one coloured line per folder, stations as status, Atkinson Hyperlegible Next | **C** (A if the library window is the product centre; B if build speed matters) |
| Website | **A Voiceprint**: page is a spectrogram printout with cobalt bookmarks. **B Subject Covers**: exercise-book covers, colour = subject. **C Question Paper**: exam paper numbered sections | **B** (C strongest alternate, best privacy page) |
| Widgets | One set per iOS direction (A Concourse, B Highlighter, C Spectrum, D) | **A** |
| All four | **D · Pastel Cards**: charcoal, rounded controls, pastel card per folder, Google Sans family | Done on all four surfaces; iOS designer recommends A over D. Desktop doc says: warmer and closer to notes apps students use; B is the stronger campaign idea if D wins |

#### Direction D · Pastel Cards, per surface (done on all four)
- **Desktop (done)**: 7 artboards on `p-4-0` (page now 26). Google Sans Flex. Home is a masonry grid under an "in progress" strip; opening a lecture narrows it to a 2-column card column beside a dark reading pane. States: writing-up = dashed outline + 4 stage bars; failed = filled card, dark chip, banner; transcript-only = charcoal card with pastel rim. Red recording dot is the one exception to "no new hues". Dates #333333, reading-view date #929292. Light mode works, dark should be default. Designer's view: lead with C, D as the friendlier alternative. Caveat: the brief artboard was moved up 500pt by estimate; check the gap above row A (y 2400).
- **Canonical tint mapping (design agent, unconfirmed)**: sage→teal #8FCDBF, tan→peach #F6CD8F, clay→salmon #F2AB93, slate→cyan #94DCE8, moss→lime #E7EB9F, rose→pink #E895B0, unfiled→lilac #C893D6.
- **Website (done)**: 3 artboards on `p-2-0` (1440 landing, 390 landing, Download; page now 13). Google Sans Flex 700/400. Peach sections: hero, how-it-works, privacy. Charcoal: subject grid, Mac+iPhone pairing, download, footer. Text on peach #1C1C1C or #5A4A2E; dates #3F3A35. Sample subjects use the canonical tints. Designer's view: D sells the apps, B is more ownable; if all surfaces settle on D, D becomes the site and B's cover idea becomes a campaign page. Responsive spec plus 768/1024/1920 artboards for B and D in progress.
- **Widgets (done)**: `p-5-0` now has 22 artboards (brief, 6 for A, 5 each for B, C, D). Each widget is the lecture's card, or a charcoal tray of cards, in Google Sans Flex, matching iOS D tints and states. States: ready = filled card; being written up = outline in folder colour naming the step; only on this phone = dashed outline; failed = desaturated card with dark "Notes did not generate" chip. Tinted/clear/Lock Screen/StandBy night = white tiles with folder name added to the date line. Large widget = 2 lecture cards + a practice-question card (3 cards broke titles). Recording dot is ink, not red. No widget can stop a recording.
- **Widgets D update**: recording dot is now red #FF6B5E (from iOS D) with a 1.5pt ink ring so it shows on every pastel. Used on the Home Screen dark recording widget, small and medium recording states, and the Control Center bullet. Tinted, clear, Lock Screen and StandBy night keep the ink dot.
- **Desktop search (C and D)**: 6 artboards on `p-4-0` (now 32), 3 per direction: typing with live grouped results; a result opened at the matched passage with a "1 of 2" find bar; ⌘F entry + no results + offline/still-on-this-Mac. Highlight: C bold underline in the folder's line colour; D semibold near-black underline on the pastel. Assumed scope (design agent, unconfirmed): titles, folders, every note section, transcripts. Titles, folders, summaries come from local data; note text and transcripts need a NEW server search endpoint (backend work outside the library spec). A lecture still on the Mac matches by title only; while notes are being written up only the transcript is searchable; offline only titles, folders and summaries, with a banner. The brief-artboard gap on `p-4-0` checked out (~415pt). iOS search scope matches desktop (see iOS search).
- **Website responsive (done)**: spec at `docs/design/redesign-2026-11/website/responsive-spec.md`; where an artboard and the spec disagree, the spec wins. Breakpoints 320 to 1920+, 1312 max content width centred, clamp() type/spacing. 7 artboards: B at 768, 1024, 1920; D at 768, 1024, 1920, 320 (`p-2-0` now 20). B's subject tabs wrap 3x2 below 1024 (no horizontal scroll). D's tilted mockups are art-directed per width (two phones on desktop, one at -12deg on phones, one at -8deg at 320; below 768 the Mac window is dropped, only the meeting offer stays). Sample notes stack the worked example first below 1024. Touch widths lead with "Get it on iPhone". Every clamp() step keeps max/min <= 2.5 with a rem term (WCAG 1.4.4). Known mismatch: the 390 B and D artboards still show a sideways-scrolling tab row; spec says it wraps. Website colours now follow the canonical tint mapping: English moved from lilac to tan (peach), because lilac means unfiled. D's heading is now "Every folder has its colour. Every subject has its shape."
- **iOS search (done)**: 10 boards on `p-3-0` (now 49). A and D each have S1 entry, S2 live results ("eigen"), S3 opened result with "1 of 3" find bar, S4 no results, S5 offline while notes are being written up. Highlight: A bold navy with yellow underline; D semibold pastel on charcoal, or underlined ink on a card. D's Library has a magnifier control. Scope matches desktop (titles, folders, note sections, transcripts; note text and transcripts need the new server endpoint). Offline: titles, folders, summaries with a banner. A recording still on the phone matches by title only. While notes are being written, transcript matches but notes don't. Audio is never searched. On the teal Live Activity the red dot #FF6B5E sits in an ink chip.
- **iOS (done)**: 11 artboards; `p-3-0` now 39. Google Sans Flex; tint mapping identical to desktop. States: being written up = dashed outline, step named, 4 stage bars; notes did not generate / transcript only = charcoal card, pastel rim, dark chip; new version failed = filled card, dark chip; detail screens repeat the 4 stages. Recording = big pastel card; Live Activity = teal card with ink Mark button; recording dot #FF6B5E. Grey on charcoal #929292. Card dates use each pastel's own muted ink (e.g. lilac #423645), not desktop's single #333333, because #333333 is too close to titles. Light mode works only as a fallback. Designer's view: recommends A over D (D weaker after Stop); if D is chosen, model its processing screen on A's. Search designs for A and D: see iOS search.
- **iOS D · Onboarding & Settings (done)**: 15 boards on `p-3-0`, all dark. O1 Welcome, O2 Microphone, O3 Lock Screen & widgets (live preview, "Private" by default), O4 Marks (live preview, "Just a tap" by default), O5 Speech model. Settings: S1 root, S2 Lock Screen & widgets, S3 Marks. U1-U5 show the private and named Lock Screen, the Dynamic Island, a mark with an optional word, and a note with marks.
- **iOS D · Lock Screen recording (done)**: 9 boards on `p-3-0`, all dark. A is the Face ID table. L1-L4: iOS 18 Action Button start, locked and Private; cycle folder after Face ID; marked. L5-L8: Action Button mark; iOS 17 opens the app already recording; folder sheet; notification fallback.
  - The folder chooser is a Live Activity button that cycles recent folders. The full list opens the app (needs Face ID). A notification is used only when Live Activities are off.
  - In Private mode the card is neutral and the folder shows only as a colour swatch until Face ID.
  - Old D 01/06 now use the non-specific privacy wording. D 04/05 are marked superseded.
- **Platform limits (these shaped the designs)**: no picker on the Lock Screen; Live Activity height is capped at 160pt, so the named mode drops the level meter; notifications can't run a timer; on iOS 17 the Action Button must open the app.

- Recommendations diverge: iOS A, desktop C, website B. A convergence pass into one shared system is pending your pick.
- D depends on all apps adopting the theme; website B does not.
- D adds light variant, contrast fixes (card dates #333333; reading date #929292), no-new-hues state rule.
- Website per-direction dark mode artboards come in the next round. Publisher name in footer is a placeholder.

---

## 6. Open questions for the user

None for the user.

### Follow-ups (not user questions)
- (a) Info.plist on iPhone and Mac still promises "audio stays on the device". It must change to the non-specific wording. This is a code task, since it's a permission string.
- (b) On iOS 26, `BGContinuedProcessingTask` always draws a progress bar, which clashes with the stages-only decision (19). Decide later.
- (c) Revealing folder names after Face ID relies on the system's Live Activity redaction. Check on a device.
- (d) The "How Murmur handles your recordings" privacy page doesn't exist yet.
- (e) **Mac update hosting (user decision needed before the first updater release):** (a) make `aariz-nanji-vizible/Murmur-App` public, or (b) a public releases-only repo such as `aariz-nanji-vizible/murmur-releases`. Then generate the production EdDSA key (`generate_keys --account murmur`) and commit its public key as `Resources/SparklePublicKey.txt`. See README › Updates.

Total: 0 open questions. (Answered 2026-11-14 and moved to section 3: distribution, publisher placeholder, transcription progress, tint mapping, direction choice, date ink, dark mode, commit docs, audio wording, iOS target, Live Activity Stop, Lock Screen lecture name and widget titles, mark labels, iOS 17 widget Record, Action Button, subject override, and merge/PR/keep.)

---

## 7. Deferred / parked items

Triage key (from final-review.md): **FIX** must fix before merge, **SHOULD** cheap and worth doing, **DEFER** merge as is, track. Status: done = fixed in the fix wave (`e8c1327`..`401f4b6`).

| # | Task | Item | Triage | Status |
|---|---|---|---|---|
| 1 | T1 | Unknown-type test asserts only title+type; other fields could regress unseen | DEFER | open |
| 2 | T1 | "tolerant" / "six fields" wording around `CaptureSummary.init(from:)` | DEFER | open |
| 3 | T2 | `NotesAPITests` flake (3 != 2), pre-existing | DEFER, file separately | open |
| 4 | T2 | `CaptureCardText.swift:~180` says `uppercased()` is locale-sensitive; it is not | FIX | done |
| 5 | T2 | eyebrow `locale` defaults to `.autoupdatingCurrent` (Turkish: PHYSİCS); view callers decide | DEFER (with M8) | open |
| 6 | T2 | Uppercase test weak (inputs already uppercase) | DEFER | open |
| 7 | T2 | Untested: `ready` + hasNotes + nil summary -> "Notes ready" | DEFER | open |
| 8 | T2 | New tests/`capture(...)` under Fixtures MARK | DEFER | open |
| 9 | T3 | Auckland eyebrow test passes without timeZone line at UTC+2 or later | DEFER | open |
| 10 | T3 | No non-English locale test | DEFER | open |
| 11 | T3 | `capture()` fixture defaults startedAt to one date | DEFER | open |
| 12 | T5 | `MurmurType.swift` ~150-char comment lines (:48, :154; also `TabularFiguresTests.swift:11`) | SHOULD | open |
| 13 | T5 | `MurmurType.swift:10` variable-font rationale unverified | DEFER | open |
| 14 | T5 | `auditOnce()` had no caller | resolved | called from `onShow` |
| 15 | T5 | Eyes-on: font registration in launched signed bundle; lineSpacing; fallback at runtime | manual list | open |
| 16 | T7 | Model-lifetime carry-forward (stale "cancelled" error) | resolved | process-lifetime model |
| 17 | T7 | `reloadCaptures` ABA (.all -> MATH -> .all) lets stale response through | DEFER | open |
| 18 | T7 | `load()` comment "unstructured/detached" loose | FIX (M3) | done |
| 19 | T7 | `.failed` message reused as transcript reason | DEFER | open |
| 20 | T7 | Duplicate status vocabulary list (`LibraryModel.swift:~426` vs `HomePaneText`); needs a MurmurKit predicate. Most likely to become a bug | DEFER, track | open |
| 21 | T7 | Untested: folderName(for:), transcript reset-on-select, "Lectures" fallback, `.queued` path | DEFER | open |
| 22 | T8 | LibraryActivationTests comment "four examples" (five tests) | SHOULD | open |
| 23 | T8 | `LibraryActivation.swift:36-37` described unbuilt wiring | resolved | accurate now (M1 nuance) |
| 24 | T8 | showInDock design conflict | resolved | floor implemented |
| 25 | T9 | Column widths carry-forward | resolved | `LibraryWindow.swift:31/39/44` |
| 26 | T9 | `countLane` 32pt too narrow for 4 digits; comment false | SHOULD | open (widen to 36) |
| 27 | T9 | `FolderSidebar.swift:~14` "Every string here comes from the server" | FIX | done |
| 28 | T9 | Palette access-level comment copied into 4 files | DEFER | open (soften all four) |
| 29 | T9 | Redundant double `.frame` on marker | DEFER | open |
| 30 | T9 | Eyes-on: long folder name, 4-digit count, "All lectures" x-position, VoiceOver/keyboard on spinner/error rows, selected weight jump | manual list | open |
| 31 | T10 | `LectureList.swift` 6pt dot lane redundant, comment misleading | SHOULD | open |
| 32 | T10 | `LectureList.swift:~6` "Every string is Text(verbatim:)" (Retry is not) | FIX | done |
| 33 | T10 | Stamp Text has no `.lineLimit(1)` | SHOULD | open |
| 34 | T10 | Hairline overlay not `.allowsHitTesting(false)` | SHOULD | open |
| 35 | T10 | No combined accessibility element on cards (also T13 rows) | DEFER, track | open |
| 36 | T10 | `now` fixed at parent build; stale TODAY past midnight (also T12, T13) | DEFER | open |
| 37 | T10 | Eyes-on: long unbroken title, long folder heading, VoiceOver order, selected-row fill vs system accent highlight | manual list | open |
| 38 | T11 | eyebrow/shell structure duplicated (NoteSectionView.shell vs SubjectSectionView) | DEFER | open |
| 39 | T11 | bodyText duplicated in SubjectSectionView | DEFER | open |
| 40 | T11 | `.textSelection` inconsistent | DEFER | open |
| 41 | T11 | "Key result" fallback hardcoded | DEFER | open |
| 42 | T11 | `subject.key == "results"` stringly typed | DEFER | open |
| 43 | T11 | Stray blank line | DEFER | open |
| 44 | T11 | Plan said +5 tests, 4 added | DEFER | open |
| 45 | T12 | Failure banner keys on hasNotes, body on non-empty sections; can disagree | DEFER | open |
| 46 | T12 | nil transcript with toggle on draws blank body | DEFER | open |
| 47 | T12 | ForEach uses `\.offset` as id | DEFER | open |
| 48 | T13 | "STILL WORKING" / "RECENT" literals not in HomePaneText | DEFER | open |
| 49 | T13 | Recent row spacing ambiguous (20 above rule + 16 stack) | DEFER | open |
| 50 | T13 | Trailing stamp `.capitalized`, built inline in view | DEFER | open |
| 51 | T14 | Failed-state comment overstates ("throws away a note") | DEFER | open |
| 52 | T14 | Regenerate `.help` gives no reason when disabled with no note | DEFER | open |
| 53 | T14 | ProgressView lacks accessibility label | DEFER | open |
| 54 | T14 | Commit trailer drift across briefs | N/A | n/a |
| 55 | T15 | `showInDock` defaults to false in `policy`; remove default, update six test calls | SHOULD | open |
| 56 | T15 | Minimised Library `isVisible` false | FIX (I4) | done |
| 57 | T15 | `onShow` refetch every show; loaded note not refreshed | FIX (I3); M5 SHOULD | I3 done; M5 open |
| 58 | T15 | `LibraryWindow.swift:9` hex trips criterion 9 | FIX (I5) | done |
| 59 | T15 | White accentInk on accent #C25B3E ~4.3:1, below AA for small text; brand token shared with iOS | DEFER (M6) | open, decide with design |
| 60 | T15 | `opening:` call site untested (AppKit) | accept | n/a |
| 61 | Queued a | `MurmurType.swift:~100` unverified CTFont claim stated as fact | FIX | done |
| 62 | Queued b | `XCTSkipUnless` turns font-registration failure into a skip | FIX | done |
| 63 | Queued c | Fallback test never calls `nsFont`; needs a name seam | DEFER | open |
| 64 | Queued d | Hardcoded seven-style list; add `MurmurType.all` | DEFER | open |
| 65 | Queued e | Debug `print("MEASURED ...")` | FIX | done |
| 66 | Queued f | `MurmurType.swift:59` stale "Asked by font(size:)" | FIX | done |

### Final-review Minor findings still open
| ID | Item | Triage |
|---|---|---|
| M1 | Turning "Show in Dock" off in Settings does not remove the icon until Settings closes; comments claim "behaves exactly as before" (true only of opening) | SHOULD |
| M2 | `results` record with no `statement` draws first non-name field twice (`NoteSectionViews.swift:~293`) | SHOULD |
| M4 | `openWindows(excluding:)` dead parameter (`WindowPresenter.swift:~227`) | SHOULD |
| M5 | Every `show()` wipes loaded data (flash, scroll loss); keep `.loaded` until replaced, or skip `onShow` when already visible | SHOULD |
| M6 | Accent contrast ~4.3:1 (see row 59) | DEFER |
| M7 | Plan manual step 15 cannot pass (see section 8) | plan defect |
| M8 | Inconsistent uppercasing (`uppercased(with:)` vs `uppercased()`) | pick one rule |
| M9 | First-run frame 1440x900 even on a smaller screen; clamp to `visibleFrame` | open |
| - | Retry pills keep bespoke styling, now unnecessary; sidebar "Retry" renders system blue (cosmetic) | optional |

Total: 66 ledger/queued rows (of which 17 marked FIX, all done or resolved) plus 9 final-review Minor rows.

---

## 8. Manual checks still to do by eye

Run against `build/Murmur.app`, not `swift run`. Full wording is in the plan's `## Manual verification` (plan line ~4387). None are covered by tests.

| # | Check |
|---|---|
| 1 | Typefaces loaded: log says `library fonts registered` |
| 2 | Display weights read heavier than the artboard (Figtree ExtraBold stand-in), not a ramp bug |
| 3 | **Cmd-Tab (and Cmd-L)** reaches the open Library; Dock icon; App menu exists |
| 4 | **Dock passes**: (a) open + close -> icon goes; (b) Library + Settings, close Library -> icon stays; (c) close Settings -> icon goes |
| 5 | Three panes vs `UC-0`: sidebar 248, list 368, note 824, row height 36, tint squares 9x9 r3, card radius 11, 6pt dot |
| 6 | **Column widths**: drag both dividers; detail refuses under 560; 42pt title never wraps to 3 lines; widths return on reopen |
| 7 | Empty folder says it is empty, not spin or error |
| 8 | Note vs `11G-0`: shared marker lanes, due-date column through the empty row, key-result callout (r12, 22/26 padding, 3px accent border) |
| 9 | Unknown section key renders under a derived heading, never vanishes |
| 10 | Same note on Mac and iPhone: section order matches |
| 11 | Transcript toggle keeps header/toolbar in place; disabled with tooltip reason when syncing |
| 12 | Home pane vs `13J-0`; 44pt trailing slots empty but aligned; row click opens lecture |
| 13 | **Toolbar sits in the titlebar** at top right with a note open (not in the pane body) |
| 14 | Regenerate fires once; second press sends nothing; running job says so |
| 15 | Network off: list names reason + Retry; per-pane failure on reopen. **Cannot pass as written**: step says the note stays on screen after selecting a different folder, but `LibraryModel.select(_:)` deliberately clears the open lecture on a folder change (`LibraryModel.swift:244-251`, tested at `LibraryModelTests.swift:458`). Reword to "with a note open, press Retry on the failed list" or "with a note open, lose the network and reopen". |
| 16 | Notes-failed lecture shows banner above the previous note |
| 17 | Unregistered Mac: both panes say not connected, point at Settings |
| 18 | **Dark Mode on**: window draws identically to light (sidebar, toolbar buttons, spinners, selection) |
| 19 | **Minimise + Dock click**: (a) Library returns, no onboarding; (b) minimise, open then close Settings: Dock icon stays, minimised Library stays in Dock |
| 20 | **Home pane offline**: with no lecture open and network off, shows date + footer only, never "No lectures yet." Same on unregistered Mac |

Extra eyes-on carried from the ledger (rows 15, 30, 37): font registration in a signed bundle; long folder names; 4-digit counts; VoiceOver order; selected-row fill vs system accent; whether `Font(CTFont)` carries tabular figures into SwiftUI (only NSFont is measured).

### iOS Action Button: device-only checks (iPhone 15 Pro or later, iOS 18+)

The simulator run on 2026-11-24 covered the rest (see section 9). These need a real phone:

| # | Check |
|---|---|
| A1 | Settings › Action Button › Shortcut › Murmur › Start or Stop Recording. Press and hold the physical button: recording starts once; let go and it keeps recording |
| A2 | Phone locked with a passcode (not just asleep): press, then speak for a minute. The audio has your voice in it (the simulator mic proves only that bytes are written) |
| A3 | Locked: the Lock Screen shows the Live Activity (red dot, "Recording", timer, Mark) with no lecture or folder name |
| A4 | Second press while locked stops and saves: the Live Activity goes, and the lecture appears in the library as saved / transcribing |
| A5 | Dynamic Island: compact red dot + timer; minimal red dot (with another activity running); long-press expands to "Recording", timer, Mark. Mark adds a mark |
| A6 | Settings › Action Button › Controls › Murmur "Start or Stop Recording" control behaves the same as the shortcut |
| A7 | Live Activities switched off for Murmur: a locked press says to turn them on, and records nothing silently |
| A8 | Force-quit Murmur mid-recording from the app switcher, then press: the recording is saved and the stale Live Activity goes |
| A9 | iOS 17 device (no Action Button control): the Shortcut opens Murmur and starts recording there |

---

### iOS screen-off transcription: device-only checks (iOS 26+ phone, plus one iOS 17/18 phone if available)
1. Settings › General › Background App Refresh on for Murmur. Airplane mode on. Record 2–3 min, Stop, lock immediately. Expect the system progress UI (Dynamic Island / Lock Screen) titled with the lecture, "Transcribing", bar advancing with the screen off; Live Activity "Your recording · Saved · Transcribing on this iPhone".
2. Unlock after it finishes: transcript present with no tap; card "Waiting to upload"; Live Activity "Saved · Waiting to upload". Airplane mode off, open the app: uploads, card goes, Live Activity "Writing notes" then "Notes ready".
3. Stop the task from the system UI mid-pass: row "Transcribing did not finish" + "Finish transcribing"; tap it and lock: resumes from the checkpoint (log line `resuming at chunk N/M` in `Application Support/Murmur/Logs`), does not restart.
4. Mid-pass, start a new recording with the Action Button while locked: system UI disappears, recording works; Stop it: one run finishes the older lecture first (from its checkpoint), then the new one ("1 of 2", "2 of 2").
5. Force-quit mid-pass: row "Not transcribed yet"; reopen: resumes automatically from the checkpoint.
6. Forced suspension: `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateExpirationForTaskWithIdentifier:@"<the submitted transcribe.<uuid> id from the log>"]` in Xcode's debugger → row "Transcribing did not finish", checkpoint kept. For the resume task: background the app with a paused pass, then `_simulateLaunchForTaskWithIdentifier:@"com.aariznanji.murmurnotes.resume-transcription"` → completes from the checkpoint.
7. A 90-minute lecture with the screen off to completion (the spec's success condition), and watch for jetsam (memory) and the system expiring the task during thermal holds.
8. iOS 17/18 phone: Stop then lock → ~30 s of work, then paused ("Transcribing paused…"); reopen → resumes from the checkpoint; overnight on charge → `resume-transcription` may finish it.
9. Model not downloaded: Stop → card "Not transcribed — the speech model is not on this phone"; Live Activity "Saved · Needs the speech model"; no automatic retries.

## 9. Session history (append only)

### 2026-11-14
- Reviewed Mac Library plan tasks 11-13 retroactively (committed unreviewed earlier); all clean.
- Built Task 14 (split view, `3557c16`) and Task 15 (menu-bar open + Dock icon, `d9e663b`); Task 15 got one fix round (`8b23e9f`, `f24001f`).
- Final whole-branch review: Critical C1 (dark mode), Important I1-I5. Ledger triaged into FIX/SHOULD/DEFER.
- Fix wave of 6 commits (`e8c1327`..`401f4b6`) addressed all 11 must-fix items; re-review found no new Critical/Important. Tests 776/0, harness 773.
- Added plan manual steps 18-20; step 15 found impossible as written (plan defect).
- Started full UI redesign: old Paper file "Murmur Ui" archived; new "Murmur — Redesign" with 4 surface pages.
- Four designer agents (website, iOS, desktop, widgets) each produced 3 directions with briefs, assumptions and states under `docs/design/redesign-2026-11/`; recommendations diverge.
- Added direction D · Pastel Cards from the user's four screenshots (done on all four); asked for website responsive artboards (768/1024/1920).
- Later: widgets D red dot done; desktop search (C, D) designed; website responsive spec + 7 artboards done.
- iOS search (A, D) done; all requested design deliverables complete. Pick-up-here rewritten.
- User decided: search is in scope on desktop (C, D) and iOS (A, D), overriding the spec exclusion (spec needs updating first); red recording dot approved as the one "no new hues" exception, widgets D switching to red.
- Created this WORKLOG and the standing memory rule to keep it updated.
- Merged `backend-skeleton` into `main` (`277397f`, --no-ff, no conflicts; tests 776 before, 773 after) and pushed, which created `origin/main`. origin/HEAD still points at `backend-skeleton`. Local `backend-skeleton` kept (`git branch -d` refused; origin copy stale at `6f7ccdd`). SDD scratch folder deleted.
- User decided: D (Pastel Cards) for all surfaces, per-pastel muted date ink, dark-only, commit the docs, non-specific audio wording (Claude note: privacy policy still needs accurate disclosure, needs legal review), older iOS kept, no Stop on the Live Activity, lecture-name privacy setting and mark-label setting in onboarding, iOS 17 widget Record opens recording, Action Button marks, no per-lecture subject override. Also: manual Start in the Mac popover, search scope confirmed (server endpoint required), paid subscription with placeholder pricing, NotebookLM export "coming soon". Open questions cut from 21 to 4.
- User then answered the last four: iOS via App Store and Mac direct download (signed, notarised), publisher stays a placeholder, named processing stages with no percentage, and the new Action Button recording feature with Lock Screen Live Activity and Mark. Open questions now 0. Approved switching GitHub's default branch to `main`, but `gh` (account Aariz-Nanji) can't resolve aariz-nanji-vizible/Murmur-App, so it is pending. Logged decisions 17-23.
- Switched `gh` to `aariz-nanji`, changed the GitHub default branch to `main` (decision 20 done), ran `git remote set-head origin -a`. Designed iOS onboarding, Settings (24 boards on `p-3-0`: "D · Onboarding & Settings" 15, "D · Lock Screen recording" 9); follow-ups (a)-(d) logged in section 6.

### 2026-11-20
- Inventoried "Murmur — Redesign": 146 boards (iOS 72, desktop 32, website 20, widgets 22). Kept every D board, including the light-variant and "superseded" D boards, which are labelled as such.
- Dependency check before deletion: no D board uses an image asset or clone from an A/B/C board (the 7 image fills are all A/C website spectrograms). The briefs hold shared rules D relies on, so they were trimmed, not deleted.
- Exported all 81 A/B/C boards (60 PNG + one 21-page desktop PDF) to `docs/design/redesign-2026-11/archive-abc/`, then deleted them in Paper.
- Fixed in existing D boards: 27 texts with banned privacy phrases ("Audio never leaves this Mac", "Never uploaded", "The audio never leaves your device"); 45 Mac card dates from `#333333` to each pastel's ink; ~190 Mac text nodes from system-ui to Google Sans Flex (a background agent did the same on the website D boards); recording red `#D93A3A` → `#FF6B5E` with ink ring; Mac idle popover gained "Start recording".
- New boards: iOS F1 Settings › Folders, F2 New folder (subject chips + note-shape preview from `noteSchemaFor`), F3 empty first-run library, F4 transcript with "New version coming", F5 recording paused by a call, F6 microphone denied/restricted, plus a row label. Mac: popover/offer states (not connected, speech model failed, disk failing, no Screen Recording permission) and Library transcript while notes are written.
- Intent and Impeccable skills were not available in this session; their rules were applied by hand from `PRODUCT.md` (impeccable schema) and the design docs. Contrast checked with a WCAG script: all per-pastel inks ≥ 4.6:1; `#929292` on `#2F2F2F` is 4.30 (fails), so new boards use `#A3A3A3` there.

### 2026-11-24
- Fixed the iPhone Action Button recording on `feature/ios-action-button`, then merged it into `release/ios-0.1-design-d`. Gesture spec and root cause in decisions 24-26.
- Root cause: the intents were only `AudioRecordingIntent`s. Run from Shortcuts or the Action Button with Murmur in the background, ActivityKit refused the Live Activity ("Requester is not targeted by an activity request assertion … Requester is not foreground"). With no Live Activity the background microphone opened but nothing was written: the CAF stayed at its 4 KB header, which is the "frozen" mic. Adding `LiveActivityIntent` gives the request assertion; the activity now starts inside `perform()` before the mic opens. A second bug was also fixed: the old leftover-cleanup ended *every* activity from a detached task, which could take down the one just started.
- Also: the toggle reads the real recorder every press; 1.5 s debounce after start and stop; a press after a crash or kill saves the orphaned recording and ends its stale Live Activity; Mark button on the Live Activity (`MarkRecordingIntent`) with a mark count; `os.Logger` lines under subsystem `com.aariznanji.murmurnotes`, categories `ActionButton` and `LiveActivity`.
- Simulator (iPhone 18 Pro, iOS 27.2), driven from a scratch XCUITest runner pressing `XCUIDevice.Button.action` after setting Settings › Action Button to the Murmur shortcut: start and stop from a cold launch, unlocked and locked; the outbox entry is written at stop and transcription begins; the Lock Screen and Dynamic Island (compact, expanded) Live Activity; Mark from the island; kill mid-recording, then a press recovers it; app in front, both presses route through the library's own Record and Stop. Unit tests: 20/20 `RecordingToggleTests`.
- Device-only checks are listed in section 8 ("iOS Action Button").

### 2026-11-28
- Fixed Mac onboarding getting stuck on step 2 (Microphone) on `fix/mac-onboarding-mic-recheck`. Not merged.
- Root cause, two bugs, both seen on this Mac:
  - **Allowed in the prompt.** The view's `onChange(of: flow.microphone)` called `AudioRecorder.prewarm()`, and that called `AVAudioEngine.prepare()` on an engine with no nodes yet. That raises an Objective-C exception ("inputNode != nullptr || outputNode != nullptr"). The installed 0.1.0 logged it at 10:10:25 today, 1 ms after "microphone prompt answered -> granted". AppKit swallowed it partway through SwiftUI's update, and the step never moved on. Fix: `prewarm` touches `inputNode` first and prepares only a usable input format. The view runs the side effects in a `Task`, outside the update. Continue is no longer disabled by a stale `isAskingForMicrophone`.
  - **Denied, then turned on in System Settings.** `AVCaptureDevice.authorizationStatus` stays `.denied` in the running process. `AVAudioApplication.recordPermission` does see the change, but it misses the process's own prompt answer (still `undetermined` after "Don't Allow"). New `MicrophoneAuthorization.current()` combines the two. Onboarding, `PermissionsManager` and `AudioRecorder` all read it, so dictation does not refuse a microphone that has been allowed either.
- Rechecks: app active, window key, and the 1 Hz permissions poll. Real app (debug build): prompt Allow, prompt Don't Allow (Open System Settings twice, no re-prompt), Settings on with Murmur in the background (updated within the poll, no relaunch, engine prepared at 44.1 kHz), Settings off then on, granted at launch, and restricted via `MURMUR_DEBUG_MICROPHONE`. The keyboard walk passed. Tests: `OnboardingFlowTests` 23 → 35; `swift test` 931/0.
- Forced harness (`MURMUR_FORCE_HARNESS=1`) does not compile `OnboardingFlowTests`: the onboarding sources were never added to its source list (dates from `0673f7d`, not this fix).
- Merged `release/ios-0.1-design-d` into `main` (`7915e7c`, --no-ff; `project.pbxproj` resolved to the release side, which already held every main-side change) and pushed. `swift test` 923/0, iOS build, `RecordingToggleTests` 20/20.
- App icon: Icon 4 on both platforms with a colourway picker, on `feature/icon4-app-icons` (change log, decisions 27-28).
- Fixed Murmur missing from the Mac Dock on `fix/mac-dock-visibility` (from `integrate/mac-next` `a61f121`). Not merged.
  - Root cause: `LSUIElement` launches Murmur as `.accessory`, and only the Library's `WindowPresenter` (`activatesDock: true`) ever asked for `.regular`. Onboarding and Settings opened with no Dock icon and no ⌘-Tab entry. At launch `AppState.start()` set the policy before deciding onboarding, so first launch settled `.accessory` under the onboarding window.
  - Rule (journeys J2, "the Dock icon goes unless Settings or onboarding is open"): `.regular` while any normal window (onboarding, Library, Settings, minimised included) is open or "Show Murmur in the Dock" is on; `.accessory` otherwise. The HUD and meeting offer panels never count (`MurmurSurface.countsForDock`). `NSApp` is touched only when the policy actually changes; `show()` activates after the switch. A Dock click with nothing open opens the Library (onboarding if unfinished).
  - Verified on a `make bundle` build via `lsappinfo`, `NSRunningApplication.activationPolicy` and System Events Dock tiles: onboarding at first launch, Library, all closed, Settings only, toggle on/off, Dock reopen. HUD not exercised live (the hotkey would also drive the installed copy). `swift test` 949/0. Forced harness fails to compile `AppIconVariantTests` (pre-existing).
- Mac "Take me there" on `feature/mac-take-me-there` (from `integrate/mac-next` `a61f121`). Not merged. Every permission that needs a manual trip now has a button labelled "Take me there" that opens its exact System Settings pane, in onboarding (Microphone denied, Accessibility, Input Monitoring, Recording classes) and in a new Settings › Permissions tab (status Allowed / Not allowed / Needs restart per row). Only the four permissions Murmur uses: Microphone, Accessibility, Input Monitoring, Screen Recording.
  - URLs live in `SystemSettingsLink` (`Permissions/SystemSettingsLink.swift`): `x-apple.systempreferences:com.apple.preference.security?Privacy_{Microphone,Accessibility,ListenEvent,ScreenCapture}` first, then the `com.apple.settings.PrivacySecurity.extension?…` form, then Privacy & Security itself. On macOS 27.0 both forms land on the same pane. Accessibility opens a pane titled "Device Control and Data Access" on 27. An unknown anchor lands on Privacy & Security rather than failing. A sheet left open in System Settings (for example "Quit & Reopen") stops every deep link from navigating.
  - Return: the app-active, window-key and 1 Hz poll rechecks now refresh all four permissions (`rechecksPermissionsOnReturn`), and polling is reference-counted so Settings and onboarding can both be open. Screen Recording granted mid-session reads "Needs restart" with "Quit & Reopen Murmur". `relaunch()` now waits for the old process to exit before opening the new copy, and gives up after 30 s.
  - Fixed along the way: `PastelButton`s had no accessibility label (the focus ring's `.focusable()` hid it), so VoiceOver and System Events read every onboarding button as "button".
  - Verified on macOS 27.0 (26A425) with a `make bundle CONFIG=debug` copy from the worktree, driven by pid through the AX API. System Events cannot tell two copies with the same bundle ID apart, and it silently addressed the installed copy. Each "Take me there" opened the right pane (title read through System Events). Returning logged a recheck of all four. Quit & Reopen replaced the worktree copy and left `/Applications/Murmur.app` running. No permission was flipped live: turning on Accessibility, Input Monitoring or Screen Recording asks for an admin password, and the worktree copy's ad-hoc signature does not match the installed copy's TCC entry. Tests: `PermissionLinksTests` 23; `swift test` 968/0.
- Sparkle 2 updater for the direct-download Mac build on `feature/mac-sparkle-updater`. Not merged. Change log "Sparkle updater", decision 29, follow-up (e). An update from notarized 0.1.1 (2) to notarized 0.1.2 (3) was verified end to end against a local feed; identity, DR and data were unchanged. Tampered and foreign-key updates were rejected; an ad-hoc update with a valid EdDSA signature was accepted, which is Sparkle's policy. Hosting is pending the user.
- Merged the Mac branches into `main` for 0.1.1 (--no-ff, in order): `integrate/mac-next` (mic-recheck fix, Icon 4), `fix/mac-dock-visibility`, `feature/mac-take-me-there`, `feature/mac-sparkle-updater`. Only `WORKLOG.md` conflicted (both sides kept); `SettingsView`, `MurmurApp.swift`, `MenuBarView` and `Info.plist` merged cleanly with every side present.
  - Update hosting is option (b): the public releases-only repo `Aariz-Nanji/murmur-releases` (README only, no source). `bundle.sh`, `release-mac.sh` and `make-appcast.sh` default to it (`MURMUR_RELEASES_REPO`); `release-mac.sh` fails if the built `SUFeedURL` differs from the expected feed. `Scripts/sparkle-bin.sh` finds Sparkle's tools in `MURMUR_SPARKLE_BIN`, `.build/artifacts`, then `~/Developer/SparkleTools`.
  - Forced harness compiles again and passes: the onboarding, permissions, `Settings` (`AppSettings`), `AudioRecorder`, `HotkeyConfig` and `TextInjector` sources are listed; the registry now handles `@MainActor` on a single test method; `OnboardingFlowTests` finds the repo root by walking up to `Package.swift`. `PermissionsManager(log:)` takes a log sink, and `PermissionLinksTests` passes `.silent`, so tests no longer write a "state:" line to the real Murmur log.
  - Drive in 0.1.1: production has the Drive routes (unauthenticated probes answer 401, an unknown route 404). As of 2026-12-08 Google is configured on production and migration 0007 is applied, so an enrolled Mac no longer gets `503 not_configured` (the state this line first described, in which Settings › Drive, the export popover and the Export All sheet say "Google Drive export isn't set up on this server yet."). A live signed-in export is still unproven.

### 2026-11-30
- iOS screen-off transcription on `feature/ios-locked-transcription` (change log "iOS: transcribing with the screen off"; device checks in section 8). Not merged.

### 2026-12-08
- Mac menu-bar surfaces in Design D on `feature/mac-menubar-design-d` (from `main` plus `feature/menubar-icon4`). Not merged, not pushed. The Library window is a separate branch (`feature/mac-library-design-d`).
  - Built: the popover (a 340pt window instead of a menu: idle, recording, writing up with the four named stages, not connected, speech model missing or downloading, a failing disk, no Screen Recording permission), the meeting offer card (3pt rule over 30 s, "Closes in 30 s" under Reduce Motion), the dictation indicator, and Settings at 760pt (General, Dictation, Recording, Speech model, Permissions, This Mac, Drive, Advanced). Behaviour is unchanged apart from the manual start below.
  - Manual "Start recording" in the popover (user decision). It goes through the offer's own path (`MeetingPromptController.startManually()`), so the permission, disk-room and not-connected messages are the same ones. Nothing starts by itself.
  - Kit, with tests: `PrivacyCopy`, `StageStrip` (Saved, Transcribed, Uploaded, Notes; no percentage), `MenuBarPopover` (state, badge, when Start is refused, recent cards).
  - Mac microphone permission string changed (`Resources/Info.plist`): "Murmur uses the microphone while you hold your dictation key, and for a class you choose to record after you click Record or Start recording, so your own questions are in the transcript. Speech is transcribed on this Mac."
  - Shared files touched: `AppState.swift` (two properties readable, `startManualRecording()`, one callback), `MurmurApp.swift` (`.menuBarExtraStyle(.window)`, debug snapshot hook), `WindowPresenter.swift` (Settings 760 by 640), `MeetingPromptController.swift`, `MeetingPromptText.swift` ("Settings → This Mac"). New: `UI/PastelChrome.swift`, `UI/PastelMenu.swift`, `UI/DesignSnapshots.swift`. `PastelCards.swift` and `MurmurPalette.swift` were not edited.
  - Paper could not be read: every node read answered "Edit access is required to use MCP for this file". The work follows `DESIGN.md`, `design-tokens.json` and the desktop `states.md` and `journeys.md`, not the boards themselves.
  - Decisions (Claude, unconfirmed): Start recording is a plain primary button with no red dot (One Red Rule over the board note); a manual start while an offer is up answers that offer; the indicator is a radius-16 charcoal panel, not a capsule, with no pulse; the offer keeps the shipped title "Zoom meeting started"; a new Recording tab holds controls moved from General; Model is renamed Speech model and Account This Mac; D tokens for these surfaces live in `PastelChrome` so the Library branch does not collide; permission status is white or grey words with a glyph instead of green and orange.
  - Not built, because each is new behaviour and not a re-skin: an "Offer to record" switch, an "Include my microphone" switch, a class-recording indicator (paused, Mac audio only, disk nearly full), popover states for offline, update available and microphone unavailable, "Start failed, Try again" on the offer. The Drive export sheets sit on the Library window and are still system-styled. Google Sans Flex is not bundled, so text falls back to the system font unless the font is installed.
  - Verified: `swift test` 1060/0; forced harness 1057/0. Screens are drawn by the app itself from fixtures (`MURMUR_DEBUG_DESIGN_SNAPSHOTS=<dir>` on a debug build, 31 PNGs), not captured from the screen. Not verified: the popover opened from the real status item, a real recording, the hotkey and indicator live, the Drive tab when connected, VoiceOver. A screen capture attempt raised a macOS screen-recording prompt for the terminal app; it was left unanswered and no further captures were taken.
- Mac Library window rebuilt in Design D · Pastel Cards on `feature/mac-library-design-d` (from `origin/main`). Local only: not pushed, not merged, no PR.
  - Home is a masonry grid of pastel lecture cards under a "Still being written up" strip. Opening a lecture narrows the grid to a 388pt two-column card column beside a dark reading pane with a Note | Transcript control, Regenerate, Export and Close. The sidebar is flat `#1C1C1C` at 232pt with All lectures, Unfiled and the folders.
  - States drawn in the card language: being written up (dashed outline, the four stages Saved, Transcribed, Uploaded, Notes, no percentage), notes failed, new version failed with the old notes kept, transcript only, loading (skeleton cards), empty folder, first run, offline, can't reach Murmur, Mac not connected, lecture couldn't open.
  - Platform-neutral pieces are in MurmurKit with tests: `PastelTokens` (the D palette and the canonical tint mapping), `StageStrip`, `CardTreatment` / `CardMetaText`, `MasonryPacking`, `LibraryStateText`. `LibraryModel` gained `LibrarySelection.unfiled`, `unfiledRow`, `folderTint(for:)`, `isNotConnected(_:)` and `isWritingNotes`; its race guards, activation policy and refresh-on-reopen are unchanged.
  - Shared files touched: `WindowPresenter.swift` (Library entry only: 1280 x 800, minimum 1160 x 600, no light pin, `LibraryFont.auditOnce()`), `Resources/Fonts` (Google Sans Flex and its licence, copied from the iOS target).
  - `StageStrip.swift` and `StageStripTests.swift` are byte-identical to the copies on `feature/mac-menubar-design-d`, so the two branches merge without an add/add conflict there.
  - Verification: `swift test` 1115 tests, 0 failures (19 of them are `LibrarySnapshotTests`, skipped unless `MURMUR_LIBRARY_SNAPSHOT_DIR` is set); forced harness 1087 passed. Every state above was drawn from fixtures by `LibrarySnapshotTests`. The debug bundle was launched and showed the not-connected Library; nothing else was reachable live because that copy is not enrolled.
  - Paper boards could not be read (every node read answered "Edit access is required to use MCP for this file"), so the build follows `DESIGN.md`, `design-tokens.json` and the design docs, and has not been compared with the boards.
  - Not built: search (no search route in `backend/src/app/api`), the light variants, the sidebar privacy card, "Note: not synced yet" as its own pane, and opening a recording that is still on this Mac.
  - Found while launching: with the content installed through `contentViewController` under a transparent full-size titlebar, the hosting view sat in front of the titlebar on macOS 27 and hid the traffic lights. `LibraryWindow` now re-sorts the frame's subviews so the titlebar is on top.
  - Decisions, **Claude, unconfirmed**:
    - A plain `HStack` of hand-drawn panes replaces `NavigationSplitView`: the sidebar is a fixed 232pt and is no longer resizable, and the toolbar is a 64pt row inside the reading pane, not an `NSToolbar`.
    - The grid's column count follows the window width (minimum column 228pt: four columns at 1280, five at 1600), and the newest lecture with a summary is drawn two columns wide.
    - Recordings still on this Mac show as lilac outline cards in All lectures and Unfiled; they cannot be opened.
    - Unfiled has no count in the sidebar. Offline is recognised from the transport error's wording.
    - Clicking the sidebar row that is already selected closes the open lecture and returns to Home. Escape does the same.
    - The minimum window width went from 1080 to 1160 so the reading pane's toolbar never wraps.
    - Marks are listed under the note as times and labels. Card times use the system's 12/24-hour setting.
    - The debug bundle signed ad-hoc with the hardened runtime does not launch (library validation rejects the bundled Sparkle). For the screenshot the copy in `build/` was re-signed ad-hoc without the hardened runtime; `Scripts/bundle.sh` was not changed.
- Integrated the two Design D branches on `integrate/mac-design-d` (from `origin/main` `f8b0cd0`). Local only: not pushed, not merged into `main`, no PR, no release.
  - Merges, both `--no-ff`: `feature/mac-menubar-design-d`, then `feature/mac-library-design-d`. Only this file conflicted (both entries above kept). `StageStrip.swift` and its tests were identical on both sides; `WindowPresenter.swift` merged cleanly.
  - One type ramp: `UI/PastelType.swift` holds `PastelFont` (the bundled Google Sans Flex, weight through the `wght` axis), `PastelTextStyle` and `PastelType`. It is the Library's `LibraryFont` / `LibraryType` renamed and extended with the popover, stage-label and Settings roles from `design-tokens.json › type.mac`; `PastelTypeTests` compares every entry with the JSON. The popover, offer, HUD and Settings read `PastelType.<role>.font`, and `PastelCards.font` resolves through `PastelFont`, so onboarding draws the same face. `PastelFont.auditOnce()` runs at launch as well as when the Library opens. `PastelChrome` no longer has type entries.
  - One stage strip: `StageStripView(strip:tint:showsLabels:)` in `PastelChrome.swift`. The Library's `LectureStageStrip` is gone, and the reading pane's hand-built row of stage names is the strip's own labels (11 / 14, the `stageLabel` token, where it had drawn them at 12).
  - One rounded control: `RoundedControl(systemImage:label:action:)`. The Library's `LibraryIconButton` is gone; the shared control keeps the popover's pressed state and gains the Library's focus ring. The popover's gear is still a `PastelMenuButton` with the same face, because it opens a menu.
  - `PastelChrome`'s pastels, recording red and stage grey now come from MurmurKit's `PastelTint` / `PastelToken`, as `LibraryPalette` does. `settingsDivider` (`#3A3A3A`) and `timeoutRule` (`#8A8A8A`) stay literals in `PastelChrome`: the kit has no token for them.
  - Left separate, on purpose: `PastelBanner` (popover: `#2F2F2F`, optional 2pt rim, free-form actions) and `LibraryBanner` (`#3B3B3B`, no rim, up to two fixed actions). DESIGN.md gives the two fills as different on purpose. `LibraryPalette` and `PastelChrome` are still two colour namespaces over the same kit tokens.
  - Library sidebar privacy card: a lock glyph and `PrivacyCopy.statusLine(on: .mac)` ("Transcribed on this Mac.") at the foot of the sidebar; the tooltip and VoiceOver read `PrivacyCopy.whereItGoes(on: .mac)`. **Claude, unconfirmed**: the short line on the card and the full data flow in the tooltip, rather than the full sentence on the card.
  - iOS: `xcodebuild build` of scheme `MurmurNotes` for an iPhone 18 Pro simulator succeeded with no source change. No name clash; version and build numbers untouched.
  - `Scripts/bundle.sh`: confirmed that an ad-hoc bundle died in dyld (library validation refused the bundled Sparkle: "different Team IDs"). When `MURMUR_SIGN_IDENTITY` is unset, the app is now signed with a copy of the entitlements that adds `com.apple.security.cs.disable-library-validation` (`build/Murmur-development.entitlements`); the hardened runtime stays on. Developer ID signing is unchanged. Not exercised: a "Murmur Local Signing" identity (none on this Mac) and a Developer ID build.
  - Fixed after looking at the drawn screens: a popover recent card lost its duration to an ellipsis (date and length are two lines now, `PopoverRecent.metaLines`); "Stop and keep what was saved" wrapped inside its button on the offer (actions stack when they do not fit side by side); Settings tabs widened from 76 to 84pt so "Speech model" and "Permissions" clear the selection.
  - Verified: `swift test --disable-keychain` 1163 tests, 19 skipped (the snapshot tests), 0 failures; forced harness 1134 passed. Both snapshot sets redrawn into `build/design-d-all/{menubar,library}` (31 and 19 PNGs) and every one looked at; all text is Google Sans Flex.
  - Live, on the debug bundle launched by path with `MURMUR_DEBUG_MENUBAR_ONLY=1` (no hotkeys, watcher, outbox or Keychain) and driven by pid through the accessibility API: the Library opened by a reopen event, the log said "design font registered", the three traffic lights were present, enabled and returned by an accessibility hit-test at their own centres, and pressing Unfiled changed the heading. Not covered: the pixels (no screen capture was taken, so "visible" rests on the hit-test), a real mouse click, the reading pane's toolbar under the titlebar (this Mac is not enrolled, so no lecture opens; `LibrarySnapshotTests.testTheTrafficLightsAreInFront…` checks that with AppKit's hit-testing over fixtures, but a test-built window never showed the covered-lights bug), and the popover, which an accessibility press on the status item did not open.
  - Seen and left alone: the disabled "Start recording" and "Connect this Mac" buttons are low-contrast (55% opacity); Settings › This Mac says the setup key "is never stored" (true of the key, and not one of `PrivacyCopy.bannedPhrases`, but it reads like the promises the privacy rule avoids); Settings › Drive on a Mac that is not connected says "Register it in Settings", while already in Settings.
  - Correction to the 2026-11-24 Drive note: production no longer answers `503 not_configured` for Drive. Probed on 2026-12-08: Google is configured and migration 0007 is applied; the Drive routes answer 401 unauthenticated. A live signed-in export is still unproven.
- Fidelity pass for the Mac menu-bar surfaces on `fidelity/mac-menubar` (from `integrate/mac-design-d`). Local only: not pushed, not merged, no PR.
  - Paper was still unreadable. `get_basic_info` listed the 38 artboards on "Desktop — macOS", but `get_tree_summary`, `get_children`, `get_jsx`, `get_computed_styles` and `get_screenshot` each answered "Edit access is required to use MCP for this file". No surface was compared with a board, and nothing that depends on a board's contents was changed: the red dot on Start recording, the indicator's shape, the offer title, widths, radii, spacing and type are as they were.
  - Board names only: the Settings boards are titled General, Recording, Permissions, This Mac, Drive, Dictation, Speech model and Advanced, the same eight names the build uses. Not confirmed inside the boards.
  - Fixed, Settings › Drive on a Mac that is not connected: "This Mac is not connected to Murmur. Connect it in the This Mac tab." (`DriveExportText.macNotConnectedInSettings`). It said "Register it in Settings" while already in Settings. The Library, the export sheets and the export popover keep `LibraryModel.notConnected`, where "in Settings" is right.
  - Fixed, disabled buttons: a disabled `PastelButton` was the enabled face at 55% opacity, and its label measured about 2.5:1 on its fill in the drawn screens ("Start recording" while dictating, "Connect this Mac" with no setup key). Disabled is now a pair of solid colours from `PastelButtonFace` (MurmurKit, with `PastelButtonFaceTests`): primary `#A3A3A3` with the ink label (6.83:1), secondary `#3B3B3B` with `#B5B5B5` (5.47:1), tertiary `#A3A3A3` with no fill (5.31:1 on `#2F2F2F`). Enabled buttons are unchanged. **Claude, unconfirmed**: these three pairs; no board was read for them.
  - Shared file touched: `UI/Onboarding/PastelCards.swift` (`PastelButtonBody` only: the opacity line removed, fill and label read from `PastelButtonFace`), so onboarding and the Library's buttons get the same disabled face. `DESIGN.md › Buttons` gained the disabled line. `design-tokens.json` is unchanged: every colour used is an existing token.
  - Left alone: the disabled toggle (`PastelToggleStyle`, 55% opacity) and the disabled rounded control (`#A3A3A3` glyph on `#3B3B3B`, 4.44:1), which carry no text; disabled menu entries, which the system draws.
  - Verified: `swift test --disable-keychain` 1168 tests, 19 skipped, 0 failures; forced harness 1139 passed. The 31 menu-bar snapshots were redrawn into `build/menubar-shots` and the three affected ones looked at (`popover-idle-while-dictating`, `settings-thisMac-not-connected`, `settings-drive`). The snapshot bitmaps are not colour-exact (charcoal `#252525` reads back as 49, not 37), so the ratios above are computed from the token values; the disabled label read back at 7.2:1.
- Fidelity pass, second part: Paper became readable, and the menu-bar surfaces were compared with their boards and corrected. Same branch, local only.
  - Boards read (exact values from `get_jsx`): the two D boards for the popover and offer, the Settings › Recording board, and gap-fill 01 to 04 and 16 to 22. Nothing was written to Paper.
  - Open points, as the boards settle them:
    - Start recording carries a 10pt red dot. It is an outlined 40pt control (1.5pt `#3B3B3B`, radius 12) with "Mac audio + mic" at the trailing edge, not a white primary button. Built so; the dot goes grey when the control cannot be pressed.
    - The indicator is a radius-16 charcoal panel, 56pt tall, not a capsule. The builder's shape was right; its contents were not (see below).
    - The offer title stays "Zoom meeting started": gap-fill 03 says so in a note and replaces the earlier board's "Zoom call started".
    - Settings has the eight tabs the build has, in a different order: Permissions comes before Speech model. Reordered.
    - Disabled buttons: no board draws one, so the three pairs from the first part stand, still unconfirmed.
  - Popover, fixed: the badge (radius 10, 5 × 10; teal dot on Ready, no mark on Writing up, hollow ring on Getting the speech model); the dictation panel's type (15 / 20 regular, 13pt key); the explanation gains "Missed one? Start it yourself." and the line under the button is gone unless there is something to say; recent cards lose the "Recent" heading and the duration (radius 10, one date line); Open library is centred; the recording card is laid out as drawn (name over "Started 09:05 · Mac audio and your mic", timer at the trailing edge, 5pt bars in a row beneath); a failing disk is an ink inset inside the card; a class that needs a person has a solid neutral rim with its action inside the card, and the status words sit beside the title when they fit; not connected is a dashed neutral outline with a full-width button; speech model missing is a rimmed panel with full-width buttons. The popover's `PastelBanner` is gone.
  - Popover, words: "Recordings and dictation work now. Recordings wait safely on this Mac and upload for notes once it's connected." (the board's; also on Settings › This Mac) and "Mac audio and your mic". The board's "in Zoom, Teams or Meet" was not taken: the detector also knows Webex and browsers.
  - Offer, fixed: no rim on a plain offer and no glyph on a message; title 17 / 22 regular, body 14 / 20; Record, Not now and Never for Zoom share one row when they fit.
  - Indicator, fixed: red dot, 3pt bars and the elapsed time in both modes, "tap to stop" beside it; no word "Recording" (VoiceOver still says it); 15 / 20 500 type; a still progress ring for Transcribing; "Didn't catch that" in `#D6D6D6`; a neutral rim on an error; no hairline. The panel now hugs its words in a 340 × 84 window (was a fixed 240 × 56 with the panel drawn 40pt tall).
  - Settings, fixed: tab order and tab height (49pt, 3pt gap); status is the dark state chip, rimmed when something is still needed; the toggle knob is 18pt; Permissions opens with its sentence, has no group title, and offers a quiet "Take me there" on rows that are already allowed (the same action as before, one more place to reach it); This Mac not connected is "Connect this Mac" in a rimmed group with full-width fields, the button at the trailing edge under the footnote and a failure in its own `#3B3B3B` box; This Mac connected has Disconnect as a button under "Where it goes".
  - Kept against the boards, on purpose: the dark recording chip (DESIGN.md ruling 7; the boards' is white); `#D6D6D6` and `#B5B5B5` where the boards have `#C9C9C9` and `#A3A3A3` (ruling 9); Saved, Transcribed, Uploaded, Notes under every strip (user decision 10; the first board says "Transcribing", "Upload"); Start recording while writing up and under a message, and the gear and Quit in every state (user decision 14; the boards drop them while recording); 84pt tabs.
  - **Claude, unconfirmed**: DESIGN.md's One Red Rule now admits the Start recording dot and the indicator's dot, because the boards draw both; before, it allowed red only beside the word "Recording" or on Stop. The indicator dropped the word "Recording". A grey dot on a refused Start. "Take me there" on allowed permission rows. Disconnect is one click with no confirmation, so its label has no ellipsis.
  - Not built, each needs behaviour the app does not have: popover offline (no reachability state in the popover's inputs), update available (Sparkle's found-version state is not surfaced), microphone unavailable and "Mac audio only" (the recorder does not report a lost microphone), model download as bytes with a bar (the model manager reports files, not bytes), "Last saved at" on a failing disk; the class-recording indicator and its paused, Mac-audio-only and disk-nearly-full states (the HUD is dictation's and takes no clicks; the 40pt Stop needs a clickable panel); "Offer to record" and "Include my microphone" switches and a top-right indicator position; "Start failed · Try again" and "Later" / "Connect this Mac…" on the offer (no such `Action`); the "Download failed" chip; General's app icons as a four-across grid; Drive and the other panes were checked for structure only.
  - Shared files touched: `PastelChrome.swift` (badge, `SettingsStatus` as a chip, `SettingsGroup(needsYou:)`, toggle knob, two colours and a radius added, `PastelBanner` removed); `PastelType.swift` (`popoverCardTitle` and `offerTitle` to regular weight, six unnamed roles added; no named token role changed). `design-tokens.json` is unchanged.
  - Verified: `swift test --disable-keychain` 1171 tests, 19 skipped, 1 failure; forced harness 1142 passed. The failure is `LibrarySnapshotTests.testTheTrafficLightsAreInFront…` ("Close this lecture" hit-test returns nil). It fails the same way on `cafb4c4`, which passed 1168/0 earlier the same day, so it is not from this work: a second display of 1087 × 802 is attached now, and the test's 1280pt titled window is constrained to a screen. The test is the Library's and was left alone. All 31 snapshots redrawn into `build/menubar-shots` and looked at beside the boards' values. Not verified live: the real popover, a real recording, the indicator over another app, VoiceOver.
- Library window compared with its Paper boards on `fidelity/mac-library` (from `integrate/mac-design-d`). Local only: not pushed, not merged, no PR. Paper was read, never written.
  - Boards read (page "Desktop — macOS"): Library home, lecture note, failed + writing up, transcript while notes are written, and gap fills 05 to 15 (card states, first run, empty folder, loading, offline, can't reach Murmur, Mac not connected, new version coming, marks + Export, not synced yet, couldn't open). Search boards and light variants were left out.
  - Confirmed by the board: four columns at 1280, the wide card two columns wide and placed by the ordinary shortest-column packing, sidebar 232, card column 388, reading measure 680. Five columns at 1600 has no board.
  - Changed to match: sidebar measures and the `All lectures` glyph; the status card at the sidebar's foot ("Ready" / "Offline" / "Not connected" / "Can't reach Murmur"); the in-progress strip (two half-width cards to a row, no label, folder and time at the end of the title row, "Read transcript"); card anatomy for rimmed, chip, unknown-status and narrow cards; Home spacing; first run, empty folder, loading, and the centred panel for a server that did not answer or a Mac that is not connected; the reading pane's toolbar (controls together at the trailing end, 36pt segmented control, 40pt Export and Regenerate), folder tag, pending card, "A new version is coming." card, marks as rows, timed transcript passages, and the centred "Couldn't open" page.
  - Wording moved to the boards' in `LibraryStateText`, with tests: the not-connected and unreachable panels, offline, "Retry" where the boards say it, the folder list's failure card, the pending cards.
  - Decisions, **Claude, unconfirmed**:
    - The first-run tile for "Start recording" has a white record glyph, not the board's red dot (red is only a running recording).
    - "Recordings wait safely on this Mac" is printed without "safely", and the offline banner drops "Lectures you've opened this session can still be read": the first reads as a promise and the second is not true of this build.
    - A recording still on this Mac takes the board's neutral dashed outline and grey meta on its strip card; its segments stay lilac.
    - The reading pane keeps a Close button the boards do not draw.
    - The pending card's title is 15/20 bold on every board's card, where the "transcript while notes are written" board alone draws 16/21 semibold.
    - An odd strip card keeps its half width instead of stretching across the row.
  - Still different, and why: Unfiled has no count (no call returns one); offline shows no stale cards (the model keeps no list after a failed load); the sidebar status card and the rimmed card use the existing `#2F2F2F` and `#333333` where the boards have `#2A2A2A`; lilac's current-stage colour is the token's `#765C7E`, the board's `#7A6280`; "notes shaped for maths" and "recorded on iPhone" need data the app does not have; marks have no "Transcript ›" jump; the search button; the Drive export popover and sheets are still system-styled.
  - No token value changed. `DESIGN.md › Layout › Mac` now describes the board's Home, card column, toolbar and sidebar.
  - `LibrarySnapshotTests` draws in a window that ignores the attached displays. With a 1087 × 802 second display, AppKit fitted the 1280pt titled window to that screen, every state was drawn 1160 wide, and the toolbar hit-test probed a point outside the window. The test window now overrides `constrainFrameRect`; what the test checks is unchanged apart from probing Regenerate instead of the segmented control, which moved.
  - Verified: `swift test --disable-keychain` 1168 tests, 19 skipped, 0 failures; forced harness 1139 passed; all 19 states redrawn into `build/library-shots` and looked at beside their boards. Not verified: the running app.
- Integrated the two fidelity branches on `integrate/mac-design-d-fidelity` (from `integrate/mac-design-d` `f303a07`). Local only: not pushed, not merged into `main`, no PR, app not launched.
  - Merges, both `--no-ff`: `fidelity/mac-menubar`, then `fidelity/mac-library`. Only this file conflicted (both entries above kept, menu-bar first). `DESIGN.md` merged by itself: the menu-bar side edited Buttons, the popover, indicator, offer and rulings; the Library side edited Layout › Mac. No source change was needed: the Library references nothing the menu-bar branch removed (`PastelBanner`) or reshaped (`SettingsStatus`, the badge, the toggle).
  - Verified: `swift test --disable-keychain` 1176 tests, 19 skipped, 0 failures, with `LibrarySnapshotTests.testTheTrafficLightsAreInFront…` passing (the menu-bar branch alone failed it; the Library branch's `constrainFrameRect` override is the fix). Forced harness 1147 passed. iOS: `xcodebuild build`, scheme `MurmurNotes`, iPhone 18 Pro simulator, succeeded.
  - Both snapshot sets redrawn into `build/design-d-final/{library,menubar}` (19 and 31 PNGs, drawn at 1x this time) and every one looked at. Each has the same size in points as its branch's own render. Nothing clipped or overlapping, all text in Google Sans Flex, nothing changed after looking.
  - Not drawn: onboarding. Its snapshot driver runs inside the launched app, which this pass did not launch, so the new disabled `PastelButton` face was seen only in the popover and Settings › This Mac.
  - Left for the user, both sides as their branches built them:
    - Start recording has a red dot in the popover (per the board) and a white record glyph on the Library's first-run tile.
    - Disabled buttons: `PastelButton` is a solid pair at 4.5:1 or better (menu-bar branch, `DESIGN.md › Buttons`), while the Library's own toolbar button and segmented control dim to 55% as the Library boards draw them ("Already writing notes", and Regenerate while a note loads).
    - Not connected: the popover and Settings › This Mac print the board's "Recordings wait safely on this Mac"; the Library panel prints it without "safely".

- Verified iOS screen-off transcription (merged as `5109f50`) on branch `verify/ios-locked-transcription` (local, not pushed, not merged). Verdict: works with caveats; the iOS 26 continued-processing path and real lock behaviour are still unproven without a phone.
- **Bug found and fixed** (`5f02c15` kit, `62d1472` ios): when the inline pass's background time ran out (~30 s after lock; every iOS before 26, and iOS 26 when the continued task is refused), the pass paused correctly, then the run's tidy-up nudged the note queue, which began a new `beginBackgroundTask` after the expiration handlers had fired. Nothing ended it and runningboardd terminated the app about 5 s later (`0x2182BAD2`, "Timed-out waiting for process to invalidate assertion"). Nothing was lost (entry and checkpoint on disk; the next launch resumed), but the app was killed on every such pass. The 2026-11-30 run shows the same cold start after expiry and did not notice. Fix: `BackgroundTimePolicy.mayBeginWork` (MurmurKit; in the background, only with 8 s or more left) gates `NoteQueueNudger.nudge` and `BackgroundTranscription.resumeIfNeeded`; `resumeIfNeeded` also waits for a cancelled pass that is still unwinding.
- Tests: `swift test` 1004/0 (was 1002; 2 new in `LockedTranscriptionTests`); `MurmurNotesTests` 27/0; iOS app builds.
- Simulator (clone of "Murmur ActionButton", iOS 27.2, deleted afterwards; keychain reset; uncommitted local patch pointing the app at `http://127.0.0.1:9` with a fake key, so nothing reached production; scratch XCUITest runner outside the repo; speech synthesised with `say`, 17.75 min = 36 chunks). `BGTaskScheduler` is unavailable in the simulator, so every run used the inline fallback.
  - Lock mid-pass: paused as `.interrupted` at 5/36 after ~27 s, "background time is up (3.8 s left); not starting new background work", same pid suspended; unlock → "resuming at chunk 6/36" → 36/36 segments, checkpoint deleted.
  - Kill at 4/36 → entry kept, no reason → relaunch "resuming at chunk 5/36" → 36/36, same text as the other runs (no duplicate or missing chunk).
  - Real Record (135 s, silent: no microphone input) → Stop → entry on disk at once → lock immediately → 5/5 chunks done while locked in ~15 s, "Stop handled: transcribedInline".
  - Record during a pass: paused at 4/36; Stop → the new recording transcribed, then the older one resumed at 5/36 and finished. Inline order is new-then-old, not oldest first.
  - Offline: transcripts wait in the outbox, not re-transcribed, audio kept.
- **Open risks, not changed** (Claude, unconfirmed):
  1. iOS 26: a system expiry of the continued task reads as "Transcribing did not finish" and waits for a tap (spec deviation 6). On a 90-minute lecture that may be common; consider `.interrupted` for expiries.
  2. `ChunkedTranscriber` skips a chunk whose engine call throws, and the checkpoint records the skip. If inference ever fails repeatedly with the phone locked, the transcript uploads with holes (or empty) and the audio is deleted after sync. Predates this feature. Suggest failing the pass after a few consecutive failures. Device check: no "failed, skipping it" lines in the log after a locked pass.
  3. At the end of a successful iOS 26 background run the nudge may be skipped (if `backgroundTimeRemaining` is under 8 s there), so notes can wait for the next open. Unknown until tried on a phone.
  4. `BackgroundTranscription.finish` replaces `inlineTask` without checking for one still unwinding; only reachable with a recording shorter than a chunk's inference or a pass stuck in model load.
  5. Stop from the Lock Screen with a full disk: the enqueue error is not shown anywhere; the audio stays and is adopted on a later refresh.

### 2026-12-10
- Merged the Mac Design D work, the iOS screen-off transcription fix and the D gap-fill docs into `main` and pushed. The old checkout and its worktrees were deleted; see `docs/HANDOFF.md` for open decisions, unverified items and working rules.
