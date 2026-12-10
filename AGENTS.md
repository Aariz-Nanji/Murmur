# Murmur — AI notetaker for students
iPhone app is the main product; also a Mac menu-bar app and a backend.
Read README.md, PRODUCT.md and DESIGN.md before changing behaviour or UI.

## Layout
- ios/MurmurNotes.xcodeproj  → iPhone app (scheme: MurmurNotes), widgets, tests
- Sources/, Tests/, Package.swift → MurmurKit + Mac app (SwiftPM, Swift 6)
- backend/ → Next.js on Vercel (pnpm), writes notes from transcripts
- design-tokens.json, DESIGN.md → design system; use tokens, don't hard-code colours

## Commands
- iPhone tests: xcodebuild -project ios/MurmurNotes.xcodeproj -scheme MurmurNotesTests \
    -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
  (always name a simulator; "any simulator" fails because a dependency is arm64-only)
- MurmurKit + Mac tests: swift test   (or: make test)
- Mac app: make build / make run
- Backend: cd backend && pnpm test / pnpm build / pnpm dev
- Design gallery: launch debug build with -MurmurGallery (or -MurmurGallery library|recording)

## Swift rules
- Swift 6 strict concurrency. async/await and actors; no completion handlers in new code.
- @Observable (iOS 17+), not ObservableObject. NavigationStack, not NavigationView.
- Transcription stays on-device. Never send audio to the backend; only transcripts sync.
- Run the relevant tests before saying a task is done.

## Debugging (for Fable/hard bugs)
- Reproduce first, write a failing test, then fix.
- Explain the root cause in the commit message.

## Subagents (default way of working)
- Do the work through subagents, not in the main thread. The main agent plans, splits,
  briefs, and reviews; subagents do the hands-on work.
- One subagent per independent piece: e.g. a UI task with 6 screens = 6 subagents,
  one per screen. Same for N endpoints, N bug fixes, N test files.
- Give each subagent a self-contained brief: the one piece it owns, the files it may
  touch, shared rules (design tokens, components, AGENTS.md), and "done" = builds/tests pass.
- Only parallelise pieces that do not edit the same files. Shared work (design tokens,
  shared components, models, navigation, project files) is done FIRST by one subagent,
  then the per-screen/per-piece subagents build on it.
- Cap at ~6 parallel subagents; batch larger jobs.
- When they finish, the main agent integrates, runs the full build + tests once, and
  fixes conflicts before reporting back.
- Small tasks (one file, a quick fix) are done directly; no subagents needed.

## Git
- Small commits on your branch. Never push to main or run `make release` without asking.
- Never deploy the backend to production without asking.
