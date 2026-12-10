# Handoff — 2026-12-10

For the next agent picking up Murmur in a fresh clone. Read this, then `docs/WORKLOG.md` (the running log; keep it updated), `PRODUCT.md` and `DESIGN.md`.

The old checkout at `/Volumes/AarizSSD/Dev/AarizProjects/Murmur-App` and all its agent worktrees were deleted on 2026-12-10. Everything that mattered is on `main`. Agent memory was keyed to the old path, so the working rules are repeated below.

## What landed on `main` in this merge

1. **macOS in Design D · Pastel Cards, matched to the Paper boards** (was `integrate/mac-design-d-fidelity`): Library, menu-bar popover, record offer, HUD and Settings. Shared pieces: `PastelType.swift`, `StageStripView`, `RoundedControl`, `PastelButtonFace.swift`. `Scripts/bundle.sh debug` now adds `com.apple.security.cs.disable-library-validation` for ad-hoc builds (the bundle crashed at launch without it). New microphone permission string in `Resources/Info.plist`.
2. **iOS screen-off transcription fix** (was `verify/ios-locked-transcription`): the app was terminated about 5 s after background time expired mid-transcription. `BackgroundTimePolicy.mayBeginWork` now gates `NoteQueueNudger.nudge` and `BackgroundTranscription.resumeIfNeeded`.
3. **Design docs**: the D gap-fill board list in `docs/design/redesign-2026-11/desktop/states.md`.

Checked after the merge: `swift test --disable-keychain` ran 1178 tests, 19 skipped, 0 failures. The forced harness and the iOS build were last run before the final merge (1147 passing; build succeeded), not after it.

## Not verified

- The running Mac app with real data: opening a lecture, the toolbar near the top edge, the real popover from the menu bar, VoiceOver, onboarding with the new disabled button face. Only snapshot renders were checked.
- A real signed-in Google Drive export. Routes are live and configured in production; the deployed commit is unknown (no access to the Vercel team `zayan-builds`).
- Screen-off transcription on a real iPhone. The iOS 26 `BGContinuedProcessingTask` path cannot run in the simulator.

## Not built (desktop)

Search (no server endpoint), Drive export sheets and popover in D, popover offline / update-available / mic-lost states, class-recording indicator states, the "Offer to record" and "Include my microphone" switches, the offer's "Try again", stale cards under the offline banner.

## Decisions waiting on the user

1. **Red on Start recording.** The popover has a red dot (per the board); the Library first-run tile uses a white glyph. `DESIGN.md`'s One Red Rule was reworded to follow the boards. Pick one rule. Suggested: follow the boards.
2. **Disabled controls.** The Library toolbar and segmented control fade to 55% (`Sources/MurmurCore/UI/Library/LibraryComponents.swift`), while `PastelButton` uses readable solid faces. Suggested: make the Library match.
3. **"Recordings wait safely on this Mac."** The popover and Settings keep "safely"; the Library dropped it. Suggested: drop it everywhere. `PrivacyCopy` "The transcript, not the audio, is sent…" also reads like a promise.
4. **Transcription.** Fail the pass after a few consecutive skipped chunks (suggested yes; today a transcript with holes can upload and the audio is then deleted). Should an iOS 26 system cut-off resume by itself instead of waiting for a tap?
5. Small tokens: add neutrals `#2A2A2A` / `#333333`? Lilac current-stage `#765C7E` vs the board's `#7A6280`.

## Steps only the user can do

- One real Drive export from a signed-in Mac.
- Publish the Google OAuth consent screen to Production (in Testing, refresh tokens expire after 7 days), then reconnect once.
- Remove the temporary redirect URI `http://localhost:53682/callback` from the OAuth client.
- iPhone checks: record 3 min in airplane mode, Stop, lock; Stop from the Lock Screen or Action Button and wait 2 min; a 60–90 min lecture; force-quit mid-pass. Afterwards the log should have no "failed, skipping it" lines.
- Signing, notarising, TestFlight uploads.

## Working rules

- The main session coordinates: delegate investigation, edits and verification to background subagents, track who owns what, and keep agents off each other's files and Paper boards.
- Do not push, merge to `main`, open PRs, deploy, release or upload to TestFlight without the user's go-ahead.
- Never run `pnpm smoke:notes` (paid API calls) or `pnpm db:migrate` (writes production). Stay read-only toward production. The backend deploys by hand only.
- Never `git add -A`; stage exact paths. Never commit signing files or `.env*` files.
- Do not quit, replace or modify the installed `/Applications/Murmur.app`. Do not change system permissions, trigger the dictation hotkey, run `screencapture` or attach a debugger.
- Paper file "Murmur — Redesign" is read-only for agents.
- Privacy wording stays non-specific: never promise "audio never leaves this Mac" or "never uploaded".
- Product decisions already made: nothing starts recording by itself; manual "Start recording" in the Mac popover; older iOS is supported; the Lock Screen Live Activity has Mark and no Stop.

## Useful commands

- Tests: `swift test --disable-keychain`; `MURMUR_FORCE_HARNESS=1 Scripts/run-tests.sh`. Known flake: `NotesAPITests.testADriverWorksAgainAfterALoopHasFinished`.
- Library snapshots: `MURMUR_LIBRARY_SNAPSHOT_DIR=<dir> swift test --disable-keychain --filter LibrarySnapshotTests`.
- Menu-bar snapshots: `MURMUR_DEBUG_DESIGN_SNAPSHOTS=<dir> .build/debug/Murmur`.

## Not in git (gone with the old folder unless copied out)

`backend/.env.local`, `backend/.env.drive-vercel-draft`, `backend/.vercel/`, and in the repo root `developerID_application.cer` and `CertificateSigningRequest.certSigningRequest`. A fresh clone needs `backend/.env.local` recreated from `backend/.env.example`.
