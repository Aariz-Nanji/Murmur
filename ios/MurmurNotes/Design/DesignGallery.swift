#if DEBUG
import SwiftUI
import MurmurKit

/// The D · Pastel Cards component gallery, and sample screens to check the real views against the
/// Paper boards. **Debug builds only** — the whole file is compiled out of Release.
///
/// Opened by launching with `-MurmurGallery` (the list) or `-MurmurGallery <page>` (one page full
/// screen), e.g. `xcrun simctl launch booted com.aariznanji.murmurnotes -MurmurGallery library`.
/// The sample screens are the real `LibraryView`, `RecordingView`, `SearchView` and sheets, fed
/// sample data through their debug-only preview inputs; nothing on them touches the network, the
/// microphone, the outbox or the Keychain.
enum GalleryPage: String, CaseIterable, Identifiable {
    case components
    case contrast
    case library
    case libraryOffline
    case libraryEmpty
    case recording
    case recordingInterrupted
    case search
    case searchResults
    case moveSheet
    case folderEdit
    case enrolment
    case detailNotes
    case detailTranscript
    case detailMarks
    case detailProcessing
    case detailFailed
    case settings
    case settingsLockScreen
    case settingsMarks
    case settingsPrivacy
    case settingsAppIcon
    case folders

    var id: String { rawValue }

    var title: String {
        switch self {
        case .components: return "Components"
        case .contrast: return "Contrast"
        case .library: return "Library"
        case .libraryOffline: return "Library · offline + failed"
        case .libraryEmpty: return "Library · first run"
        case .recording: return "Recording"
        case .recordingInterrupted: return "Recording · interrupted"
        case .search: return "Search · entry"
        case .searchResults: return "Search · results"
        case .moveSheet: return "Move to folder"
        case .folderEdit: return "New folder"
        case .enrolment: return "Connect this iPhone"
        case .detailNotes: return "Lecture · notes"
        case .detailTranscript: return "Lecture · transcript, new version coming"
        case .detailMarks: return "Lecture · marks"
        case .detailProcessing: return "Lecture · writing notes"
        case .detailFailed: return "Lecture · notes did not generate, offline"
        case .settings: return "Settings"
        case .settingsLockScreen: return "Settings · Lock Screen & widgets"
        case .settingsMarks: return "Settings · Marks"
        case .settingsPrivacy: return "Settings · Your recordings"
        case .settingsAppIcon: return "Settings · App icon"
        case .folders: return "Settings · Folders"
        }
    }

    /// The page named on the command line, if any. `-MurmurGallery` alone opens the list.
    static var launchRequest: (requested: Bool, page: GalleryPage?) {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-MurmurGallery") else { return (false, nil) }
        let next = args.indices.contains(index + 1) ? args[index + 1] : nil
        return (true, next.flatMap(GalleryPage.init(rawValue:)))
    }
}

/// Sample contents for `LibraryView(preview:)`.
struct LibraryPreview {
    var waiting: [QueuedCapture] = []
    var captures: [CaptureSummary] = []
    var folders: [Folder] = []
    var filter: FolderFilter = .all
    var isOffline = false
}

struct DesignGallery: View {

    var page: GalleryPage?

    var body: some View {
        Group {
            if let page {
                GalleryPageView(page: page)
            } else {
                NavigationStack {
                    List(GalleryPage.allCases) { page in
                        NavigationLink(page.title) { GalleryPageView(page: page) }
                    }
                    .navigationTitle("Design D")
                }
            }
        }
        .environment(\.murmurTheme, .pastelCards)
    }
}

private struct GalleryPageView: View {

    let page: GalleryPage

    var body: some View {
        switch page {
        case .components: ComponentsPage()
        case .contrast: ContrastPage()
        case .library: LibraryView(preview: Samples.library)
        case .libraryOffline: LibraryView(preview: Samples.libraryOffline)
        case .libraryEmpty: LibraryView(preview: LibraryPreview())
        case .recording: Samples.recording(state: .recording)
        case .recordingInterrupted: Samples.recording(state: .interrupted)
        case .search: Samples.search(query: nil)
        case .searchResults: Samples.search(query: "eigen")
        case .moveSheet:
            MoveToFolderSheet(
                captureTitle: "Thermodynamics 4 — Entropy",
                currentFolderId: "f_thermo",
                folders: Samples.folders,
                onPick: { _ in },
                onNewFolder: {}
            )
        case .folderEdit:
            FolderEditSheet(folder: nil, onCommit: { _ in })
        case .enrolment:
            EnrolmentView(onEnrolled: {}, showsGalleryShortcut: false)
        case .detailNotes: Samples.detail(.notes)
        case .detailTranscript: Samples.detail(.transcript)
        case .detailMarks: Samples.detail(.marks)
        case .detailProcessing: Samples.detail(.processing)
        case .detailFailed: Samples.detail(.failed)
        case .settings: NavigationStack { SettingsView(folders: Samples.folders) }
        case .settingsLockScreen: NavigationStack { SettingsView(folders: Samples.folders, initialPage: .lockScreen) }
        case .settingsMarks: NavigationStack { SettingsView(folders: Samples.folders, initialPage: .marks) }
        case .settingsPrivacy: NavigationStack { SettingsView(folders: Samples.folders, initialPage: .privacy) }
        case .settingsAppIcon:
            ScrollView { AppIconSettingsGroup().padding(.vertical, 24) }
                .background(MurmurTheme.pastelCards.palette.ground.ignoresSafeArea())
        case .folders:
            NavigationStack { FoldersView(folders: Samples.subjectFolders, presentation: .pushed, settle: { _ in }) }
        }
    }
}

// MARK: - Sample lectures for the note screen

@MainActor
private enum DetailSample {
    case notes, transcript, marks, processing, failed
}

@MainActor
private extension Samples {

    static var subjectFolders: [Folder] {
        let subjects: [FolderSubject?] = [.maths, .science, .history, .economics, nil]
        return zip(folders, subjects).map { folder, subject in
            Folder(id: folder.id, name: folder.name, tint: folder.tint, subject: subject,
                   captureCount: folder.captureCount, createdAt: now, updatedAt: now)
        }
    }

    static func detail(_ sample: DetailSample) -> some View {
        let (json, summary, section, offline): (String, CaptureSummary, CaptureDetailView.Section, Bool)
        switch sample {
        case .notes, .transcript, .marks:
            json = eigenJSON(status: sample == .transcript ? "generating" : "ready")
            summary = captures[1]
            section = sample == .notes ? .notes : sample == .transcript ? .transcript : .marks
            offline = false
        case .processing:
            json = thermoJSON
            summary = captures[0]
            section = .notes
            offline = false
        case .failed:
            json = externalitiesJSON
            summary = captures[3]
            section = .notes
            offline = true
        }
        // The real decoder, so the samples are the wire shape the server sends.
        let detail = try! CapturePayload.decoder.decode(CaptureDetail.self, from: Data(json.utf8))
        let drive = sample == .notes
            ? [CaptureExportLocation(
                folder: nil, driveFolderId: "d1",
                docUrl: URL(string: "https://docs.google.com/document/d/sample")!, exportedAt: now)]
            : []
        return NavigationStack {
            CaptureDetailView(
                summary: summary,
                preview: DetailPreview(
                    detail: detail, folders: subjectFolders, driveLocations: drive,
                    isOffline: offline, section: section
                )
            )
        }
    }

    static var iso: String { now.formatted(.iso8601) }

    static let segmentsJSON = """
    [
      {"text": "Right, last time we left the second law as a statement about heat.", "startMs": 0, "endMs": 9000},
      {"text": "If you only learn one method from today, learn the characteristic polynomial.", "startMs": 723000, "endMs": 740000},
      {"text": "So the characteristic polynomial here is lambda squared minus four lambda plus three.", "startMs": 1618000, "endMs": 1650000},
      {"text": "This exact question, a two by two with a repeated root, has been on the paper three years running. Write that down.", "startMs": 1661000, "endMs": 1690000},
      {"text": "Right. If lambda is one, then A minus I is the matrix of all ones, and its null space…", "startMs": 1700000, "endMs": 1730000}
    ]
    """

    static func eigenJSON(status: String) -> String {
        """
        {"id": "c2", "type": "lecture", "title": "Eigenvalues and eigenvectors",
         "startedAt": "\(iso)", "durationSeconds": 2880, "status": "\(status)", "hasNotes": true,
         "noteFailure": null, "folderId": "f_linalg",
         "transcript": {"fullText": "…", "engine": "parakeet", "segments": \(segmentsJSON)},
         "bookmarks": [{"atMs": 723000, "label": "exam"}, {"atMs": 1661000, "label": null}],
         "notes": [{"id": "n1", "model": "claude-sonnet", "generatedAt": "\(iso)", "sections": {
            "summary": "An eigenvector of A is a non-zero vector that A only stretches; its eigenvalue λ is the stretch factor. You find the eigenvalues as the roots of det(A − λI) = 0.",
            "outline": [{"heading": "The characteristic equation", "points": ["Set up det(A − λI) = 0", "Solve the polynomial"], "startMs": 1618000}],
            "actionItems": [{"text": "Problem sheet 6, questions 1–4", "owner": null, "dueDate": null}],
            "results": [
              {"name": "Characteristic equation", "statement": "λ is an eigenvalue of A exactly when det(A − λI) = 0.", "conditions": "A must be square."},
              {"name": "Trace and determinant", "statement": "The eigenvalues add up to tr(A) and multiply to det(A).", "conditions": ""}
            ],
            "workedExamples": [{"problem": "Find the eigenvalues of A = [2 1; 1 2].", "steps": "det(A − λI) = (2 − λ)² − 1 = λ² − 4λ + 3", "answer": "λ = 1 and λ = 3"}],
            "watchOut": ["An eigenvector is never the zero vector."],
            "examQuestions": [{"question": "Show that a 2×2 matrix with trace 4 and determinant 4 has a repeated eigenvalue.", "answer": "λ² − 4λ + 4 = (λ − 2)², so λ = 2 twice."}]
         }}]}
        """
    }

    static var thermoJSON: String {
        """
        {"id": "c1", "type": "lecture", "title": "Thermodynamics 4 — Entropy",
         "startedAt": "\(iso)", "durationSeconds": 3120, "status": "generating", "hasNotes": false,
         "noteFailure": null, "folderId": "f_thermo",
         "transcript": {"fullText": "…", "engine": "parakeet", "segments": \(segmentsJSON)},
         "bookmarks": [], "notes": []}
        """
    }

    static var externalitiesJSON: String {
        """
        {"id": "c4", "type": "lecture", "title": "Externalities and market failure",
         "startedAt": "\(iso)", "durationSeconds": 3000, "status": "transcript_only", "hasNotes": false,
         "noteFailure": "The server tried three times and did not get notes back. Your transcript is complete.",
         "folderId": "f_micro",
         "transcript": {"fullText": "…", "engine": "parakeet", "segments": \(segmentsJSON)},
         "bookmarks": [], "notes": []}
        """
    }
}

// MARK: - Sample data

@MainActor
private enum Samples {

    static let now = Date()

    static func ago(days: Double, hour: Int? = nil) -> Date {
        let base = now.addingTimeInterval(-days * 86_400)
        guard let hour else { return base }
        return Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: base) ?? base
    }

    static let folders: [Folder] = [
        Folder(id: "f_linalg", name: "Linear Algebra", tint: .slate, subject: nil, captureCount: 6, createdAt: now, updatedAt: now),
        Folder(id: "f_thermo", name: "Thermodynamics", tint: .sage, subject: nil, captureCount: 4, createdAt: now, updatedAt: now),
        Folder(id: "f_history", name: "Modern History", tint: .clay, subject: nil, captureCount: 5, createdAt: now, updatedAt: now),
        Folder(id: "f_micro", name: "Microeconomics", tint: .tan, subject: nil, captureCount: 3, createdAt: now, updatedAt: now),
        Folder(id: "f_chem", name: "Organic Chemistry", tint: .moss, subject: nil, captureCount: 2, createdAt: now, updatedAt: now),
    ]

    static func capture(
        _ id: String, _ title: String, folder: String?, days: Double, hour: Int? = nil,
        minutes: Int = 52, status: String = "ready", hasNotes: Bool = true,
        failure: String? = nil, summary: String? = nil
    ) -> CaptureSummary {
        CaptureSummary(
            id: id, type: .lecture, title: title, startedAt: ago(days: days, hour: hour),
            durationSeconds: minutes * 60, status: status, hasNotes: hasNotes,
            noteFailure: failure, noteSummary: summary, folderId: folder
        )
    }

    static let captures: [CaptureSummary] = [
        capture("c1", "Thermodynamics 4 — Entropy", folder: "f_thermo", days: 0, hour: 11, status: "generating", hasNotes: false),
        capture("c2", "Eigenvalues and eigenvectors", folder: "f_linalg", days: 0, hour: 9,
                summary: "λ is an eigenvalue of A exactly when det(A − λI) = 0."),
        capture("c3", "The July Crisis, 1914", folder: "f_history", days: 1, hour: 14, minutes: 48),
        capture("c4", "Externalities and market failure", folder: "f_micro", days: 13, minutes: 50,
                hasNotes: false, failure: "The notes model did not answer."),
        capture("c5", "Study skills: exam technique", folder: nil, days: 12, minutes: 35),
        capture("c6", "Determinants", folder: "f_linalg", days: 14, minutes: 55,
                summary: "…and next week we use them to find eigenvalues."),
        capture("c7", "Chirality and mirror images", folder: "f_chem", days: 14, minutes: 47),
        capture("c8", "The Congress of Vienna", folder: "f_history", days: 16, minutes: 51, status: "transcript_only", hasNotes: false),
    ]

    static var library: LibraryPreview {
        LibraryPreview(captures: captures, folders: folders)
    }

    static var libraryOffline: LibraryPreview {
        let payload = CapturePayload(
            clientId: UUID(), type: .lecture, title: "Seminar — Pigouvian taxes",
            startedAt: ago(days: 0, hour: 15), durationSeconds: 46 * 60,
            transcript: TranscriptPayload(fullText: "…", segments: [], engine: "parakeet")
        )
        return LibraryPreview(
            waiting: [QueuedCapture(payload: payload, filing: .folder("f_micro"))],
            captures: captures, folders: folders, isOffline: true
        )
    }

    static func recording(state: RecordingSession.State) -> some View {
        RecordingPreviewHost(state: state)
    }

    static func search(query: String?) -> some View {
        SearchPreviewHost(query: query)
    }
}

private struct RecordingPreviewHost: View {
    let state: RecordingSession.State
    @State private var recorder: AudioRecorderService?
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        Group {
            if let recorder {
                RecordingView(
                    recorder: recorder,
                    onStop: {}, onMinimise: {}, onDiscard: {},
                    title: "Thermodynamics 4 — Entropy",
                    folderName: "Thermodynamics",
                    folderTint: .sage,
                    isNaming: $naming, proposedName: $name, onName: { _ in }
                )
            } else {
                Color.clear
            }
        }
        .onAppear {
            let marks: [TimeInterval] = [723, 1308]
            recorder = AudioRecorderService.preview(elapsed: 1394, marksAt: marks, state: state)
        }
    }
}

private struct SearchPreviewHost: View {
    let query: String?

    var body: some View {
        SearchView(
            folders: Samples.folders,
            localCaptures: Samples.captures,
            waiting: [],
            isOffline: false,
            loadAll: { Samples.captures },
            initialQuery: query
        )
    }
}

// MARK: - Components

private struct ComponentsPage: View {

    @Environment(\.murmurTheme) private var theme

    private let strips: [(String, StageStrip)] = [
        ("Saved", StageStrip(stages: [.done, .current, .pending, .pending], words: "Transcribing on this phone…", needsAttention: false)),
        ("Uploaded", StageStrip(stages: [.done, .done, .current, .pending], words: "Waiting to upload", needsAttention: false)),
        ("Notes", StageStrip(stages: [.done, .done, .done, .current], words: "Making notes…", needsAttention: false)),
        ("Failed", StageStrip(stages: [.done, .done, .done, .failed], words: "Notes did not generate", needsAttention: true)),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                cards
                stages
                chips
                recordingPieces
                controls
                bars
                buttons
                settings
            }
            .padding(PastelMetrics.screenMargin)
        }
        .background(theme.palette.ground)
    }

    @ViewBuilder
    private var cards: some View {
        heading("Lecture cards · ready, in progress, failed")
        MasonryLayout {
            LectureCard(title: "Eigenvalues and eigenvectors", meta: ["Today, 09:00", "1 mark"], tint: .slate, treatment: .filled(chip: nil), isChanged: true)
            LectureCard(title: "The July Crisis, 1914", meta: ["Yesterday"], tint: .clay, treatment: .filled(chip: nil))
            LectureCard(title: "Externalities and market failure", meta: ["11 Nov · 50 min"], tint: .tan, treatment: .rimmed(chip: "Notes did not generate", showsAlertGlyph: true))
            LectureCard(title: "Study skills: exam technique", meta: ["12 Nov · No folder"], tint: .none, treatment: .filled(chip: nil))
            LectureCard(title: "The Congress of Vienna", meta: ["9 Nov · 51 min"], tint: .rose, treatment: .rimmed(chip: "Transcript only", showsAlertGlyph: false))
            LectureCard(title: "Chirality and mirror images", meta: ["10 Nov"], tint: .moss, treatment: .filled(chip: "New version failed"))
        }
        LectureCard(
            title: "Thermodynamics 4 — Entropy", meta: ["Today, 11:00 · 52 min"], tint: .sage,
            treatment: .outline(strips[2].1), size: .wide
        )
        LectureCard(
            title: "Determinants", meta: ["10 Nov · 55 min"],
            summary: "…and next week we use them to find eigenvalues.", tint: .slate,
            treatment: .filled(chip: nil), size: .wide
        )

    }

    @ViewBuilder
    private var stages: some View {
        heading("Stage bars, every stage, every pastel")
        ForEach(strips, id: \.0) { _, strip in
            StageStripRow(strip: strip, tint: .sage)
        }
        FlowLayout(spacing: 12) {
            ForEach(FolderTint.allCases, id: \.self) { tint in
                StageBars(strip: strips[1].1, tint: tint)
            }
        }
        StageSquares(strip: strips[3].1, tint: .tan)
        StageSquares(strip: strips[2].1, tint: .sage)

    }

    @ViewBuilder
    private var chips: some View {
        heading("Chips")
        FlowLayout(spacing: 8) {
            DarkChip(text: "Notes did not generate", showsAlertGlyph: true)
            DarkChip(text: "Transcript only")
            DarkChip(text: "New version failed")
        }
        FlowLayout(spacing: 8) {
            FilterChip(title: "All", tint: nil, isSelected: true) {}
            FilterChip(title: "Linear Algebra", tint: .slate, isSelected: false) {}
            FilterChip(title: "Thermodynamics", tint: .sage, isSelected: false) {}
        }
        FlowLayout(spacing: 8) {
            MarkTag(time: "12:03", tint: .sage)
            MarkTag(time: "21:48", word: "exam", tint: .sage)
        }

    }

    @ViewBuilder
    private var recordingPieces: some View {
        heading("Recording dot · charcoal, chip, pastel (ringed), white (ringed)")
        FlowLayout(spacing: 16) {
            RecordingDot(size: 12)
            RecordingChip()
            RecordingChip(text: "Paused by a call", isLive: false)
        }
        HStack(spacing: 16) {
            ForEach([FolderTint.sage, .tan, .none], id: \.self) { tint in
                RecordingDot(onLight: true, size: 12)
                    .padding(10)
                    .background(theme.palette.fill(for: tint), in: RoundedRectangle(cornerRadius: 8))
            }
            RecordingDot(onLight: true, size: 12)
                .padding(10)
                .background(theme.palette.accent, in: RoundedRectangle(cornerRadius: 8))
        }

    }

    @ViewBuilder
    private var controls: some View {
        heading("Round icon controls")
        HStack(spacing: 10) {
            RoundIconControl(systemImage: "magnifyingglass", accessibilityLabel: "Search") {}
            RoundIconControl(systemImage: "gearshape", accessibilityLabel: "Settings") {}
            RoundIconControl(systemImage: "ellipsis", accessibilityLabel: "More") {}
            RoundIconControl(systemImage: "pause.fill", accessibilityLabel: "Pause") {}
            RoundIconControl(systemImage: "chevron.left", accessibilityLabel: "Back", isEnabled: false) {}
        }

    }

    @ViewBuilder
    private var bars: some View {
        heading("Offline bar")
        OfflineBar(message: "You’re offline. Uploads and new notes wait until you’re back.")

    }

    @ViewBuilder
    private var buttons: some View {
        heading("Buttons")
        HStack(spacing: 10) {
            PastelButton(title: "Read the transcript") {}
            PastelButton(title: "Try again", systemImage: "arrow.clockwise", kind: .secondary) {}
        }
        WideAccentButton(title: "Continue", systemImage: "arrow.right") {}
        OutlinedDestructiveButton(title: "Forget this device", systemImage: "key.slash") {}
        HStack {
            Spacer()
            RecordFAB(accessibilityLabel: "Record a lecture") {}
        }
        HStack {
            Spacer()
            ReturnToRecordingButton(isPaused: false) {}
        }

    }

    @ViewBuilder
    private var settings: some View {
        heading("Settings furniture")
        GroupLabel("On this phone")
            .padding(.horizontal, -PastelMetrics.screenMargin)
        GroupSurface {
            Text("Speech model")
                .murmurText(.row)
                .foregroundStyle(theme.palette.ink)
                .padding(16)
        }
        .padding(.horizontal, -PastelMetrics.screenMargin)
        GroupFootnote("Recordings are transcribed on this iPhone. The transcript, not the audio, is sent to your Murmur server to write the notes.")
            .padding(.horizontal, -PastelMetrics.screenMargin)
        HStack(spacing: 12) {
            ForEach(FolderTint.assignable, id: \.self) { tint in
                TintSwatch(tint: tint, isSelected: tint == .slate, size: 40)
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .murmurText(.sectionHeading)
            .foregroundStyle(theme.palette.ink)
            .padding(.top, 10)
    }
}

// MARK: - Contrast

/// Every text pair the iPhone draws, measured with the WCAG 2.x formula from the tokens.
private struct ContrastPage: View {

    @Environment(\.murmurTheme) private var theme

    private struct Pair: Identifiable {
        let name: String
        let fg: TokenColor
        let bg: TokenColor
        let floor: Double
        var id: String { name }
        var ratio: Double { fg.contrast(against: bg) }
    }

    private var pairs: [Pair] {
        var list: [Pair] = []
        for pastel in Pastel.allCases {
            list.append(Pair(name: "ink on \(pastel.name)", fg: PastelText.onCard, bg: pastel.fillToken, floor: 6.5))
            list.append(Pair(name: "date ink on \(pastel.name)", fg: pastel.dateInkToken, bg: pastel.fillToken, floor: 4.5))
            list.append(Pair(name: "summary ink on \(pastel.name)", fg: PastelText.onCardSecondary, bg: pastel.fillToken, floor: 4.5))
            list.append(Pair(name: "\(pastel.name) words on charcoal", fg: pastel.fillToken, bg: PastelNeutral.charcoal, floor: 4.5))
        }
        let surfaces: [(String, TokenColor)] = [
            ("charcoal", PastelNeutral.charcoal), ("sidebar", PastelNeutral.sidebar),
            ("raised", PastelNeutral.raised), ("control", PastelNeutral.control),
        ]
        let greys: [(String, TokenColor)] = [
            ("primary", PastelText.primary), ("body", PastelText.body), ("secondary", PastelText.secondary),
            ("tertiary", PastelText.tertiary), ("quiet", PastelText.quiet), ("faint", PastelText.faint),
        ]
        for (surface, bg) in surfaces {
            for (grey, fg) in greys {
                list.append(Pair(name: "\(grey) on \(surface)", fg: fg, bg: bg, floor: 4.5))
            }
        }
        list.append(Pair(name: "ink on white button", fg: PastelText.onControlInverse, bg: PastelNeutral.white, floor: 4.5))
        list.append(Pair(name: "white on FAB", fg: PastelText.primary, bg: PastelNeutral.fab, floor: 4.5))
        list.append(Pair(name: "red dot on charcoal", fg: PastelRecording.dot, bg: PastelNeutral.charcoal, floor: 3))
        list.append(Pair(name: "red dot on dark chip", fg: PastelRecording.dot, bg: PastelNeutral.sidebar, floor: 3))
        return list
    }

    var body: some View {
        List(pairs) { pair in
            HStack {
                Text(pair.name).murmurText(.captionMuted)
                Spacer()
                Text(String(format: "%.2f:1", pair.ratio))
                    .murmurText(.cardMeta)
                Text(pair.ratio >= pair.floor ? "pass" : "avoid")
                    .murmurText(.stateChip)
                    .frame(width: 48, alignment: .trailing)
            }
            .foregroundStyle(theme.palette.ink)
            .listRowBackground(theme.palette.groundRaised)
        }
        .scrollContentBackground(.hidden)
        .background(theme.palette.ground)
    }
}
#endif
