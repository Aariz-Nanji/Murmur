import SwiftUI
import MurmurKit

/// Search, as drawn on p-3-0 "S1 Search entry" and "S2 Search typing, live results".
///
/// ### What it searches today, said on the screen
///
/// Lecture titles, folder names and each lecture's summary line — everything the phone already
/// holds. Note text and transcripts need the server search endpoint (the redesign plan's Phase S,
/// `GET /api/search`), which does not exist yet, so this screen does not offer them and says so
/// rather than implying it looked. When that endpoint ships, its results join these as "In notes"
/// and "In transcripts" groups under the same field.
///
/// Matching is case- and accent-insensitive, from the second character, after a 150ms pause in
/// typing (design-tokens.json › motion.searchDebounce). Nothing animates as results change.
struct SearchView: View {

    let folders: [Folder]
    /// What the library already has on screen, searched immediately.
    let localCaptures: [CaptureSummary]
    /// How much of `CaptureMutations` `localCaptures` reflects (`LibraryView.contentsReadTo`), so
    /// Search can apply the rest. Nil when the rows are not the Library's (the debug gallery).
    var localReadTo: CaptureMutations.Cursor? = nil
    /// Recordings still on this phone: matched by title only, and labelled so.
    let waiting: [QueuedCapture]
    let isOffline: Bool
    /// The whole library (the library may be showing one folder), or nil when the server cannot
    /// be reached. See `SearchSnapshot`.
    let loadAll: () async -> [CaptureSummary]?
    /// Pre-filled text, for the debug gallery's results page. Nil in the app.
    var initialQuery: String? = nil

    @Environment(\.murmurTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var query = ""
    /// The query results are computed for, 150ms behind `query`.
    @State private var settled = ""
    @State private var scope: Folder?
    /// The whole library, refetched while Search is open; see `SearchSnapshot`.
    @State private var everything = SearchSnapshot<CaptureSummary>()
    /// The enrolment this screen was made in; see `AccountFence`.
    @State private var fence = AccountFence()
    @State private var recent: [String] = RecentSearches.load()
    /// The lecture a result opened. A button sets it, not a link, so the search is saved by the
    /// result's own action: a tap, VoiceOver and Switch Control all go through it.
    @State private var opened: OpenedLecture?
    @FocusState private var isFieldFocused: Bool

    /// Hashable by id and query, for `navigationDestination(item:)`.
    private struct OpenedLecture: Hashable {
        let capture: CaptureSummary
        let query: String
        static func == (a: Self, b: Self) -> Bool { a.capture.id == b.capture.id && a.query == b.query }
        func hash(into hasher: inout Hasher) {
            hasher.combine(capture.id)
            hasher.combine(query)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                FrostedBackdrop()

                VStack(alignment: .leading, spacing: 0) {
                    fieldRow
                        .padding(.horizontal, PastelMetrics.screenMargin)
                        .padding(.top, 12)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if isOffline {
                                OfflineBar(message: "You’re offline. Searching what is on this phone: titles, folders and summaries.")
                                    .padding(.top, 12)
                            }
                            switch SearchFlow.mode(settledQuery: settled, hasScope: scope != nil) {
                            case .entry: entry
                            case .folderContents: folderContents
                            case .results: results
                            }
                        }
                        .padding(.horizontal, PastelMetrics.screenMargin)
                        .padding(.bottom, 40)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .scrollIndicators(.hidden)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $opened) { lecture in
                CaptureDetailView(summary: lecture.capture, searchQuery: lecture.query)
                    // Opening a lecture from Search clears its New dot, as opening it from the
                    // Library does (`CaptureCard`'s `onOpen`).
                    .onAppear { NewNotes.shared.markSeen(lecture.capture) }
            }
        }
        // The first fetch, then one whenever a lecture changed (renamed, moved, deleted, new
        // notes) while Search is open or its detail screen closed, so Search does not offer what
        // is no longer there. The fetch is not awaited here: an event that arrives while one is
        // running must be recorded at once, or that fetch's answer is taken as current.
        .task {
            let events = await SyncActivity.shared.events()
            lookAgain()
            for await _ in events { lookAgain() }
        }
        .onChange(of: opened) { _, now in
            if now == nil { lookAgain() }
        }
        .task(id: query) {
            // Debounce: results follow the typing 150ms behind, so a fast typist is not shown a
            // flicker of intermediate result sets.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            settled = query.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .onAppear {
            if let initialQuery { query = initialQuery }
            isFieldFocused = true
        }
    }

    /// What lecture screens confirmed since Search last read `CaptureMutations`.
    private func absorbMutations() {
        everything.catchUp(with: .shared) { $0.applying($1) }
    }

    /// Something changed: fetch the whole library again, unless a fetch is running (it will find
    /// its answer outdated and ask again itself).
    private func lookAgain() {
        guard fence.holds else { return }
        absorbMutations()
        guard let ticket = everything.invalidate() else { return }
        Task { await refetch(ticket) }
    }

    /// A failed fetch leaves the last good rows; an answer a change overtook is asked for again.
    private func refetch(_ first: SearchSnapshot<CaptureSummary>.Ticket) async {
        var ticket = first
        while true {
            let fetched = await loadAll()
            guard fence.holds else { return }
            absorbMutations()
            guard everything.publish(fetched, for: ticket) == .outdated else { return }
            ticket = everything.beginFetch()
        }
    }

    // MARK: - The field

    private var fieldRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(theme.palette.ink)
                    .accessibilityHidden(true)

                if let scope {
                    Button {
                        self.scope = nil
                    } label: {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3).fill(theme.palette.fill(for: scope.displayTint))
                                .frame(width: 10, height: 10)
                            Text(scope.name).murmurText(.stateChip).lineLimit(1)
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(theme.palette.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(theme.palette.chipFill, in: RoundedRectangle(cornerRadius: 8))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Searching in \(scope.name). Remove")
                }

                TextField(
                    "",
                    text: $query,
                    prompt: Text("Titles, folders, summaries").foregroundStyle(theme.palette.inkMuted)
                )
                .murmurText(.row)
                .foregroundStyle(theme.palette.ink)
                .tint(theme.palette.ink)
                .focused($isFieldFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { recent = SearchFlow.remembering(query, in: recent); RecentSearches.save(recent) }
                .accessibilityLabel("Search lectures")

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(theme.palette.inkMuted)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, query.isEmpty ? 16 : 4)
            .frame(minHeight: PastelMetrics.controlSize)
            .background(
                theme.palette.control,
                in: RoundedRectangle(cornerRadius: PastelMetrics.controlRadius, style: .continuous)
            )

            Button("Cancel") { dismiss() }
                .murmurText(.row)
                .foregroundStyle(theme.palette.ink)
                .frame(minHeight: 44)
        }
    }

    // MARK: - Before typing

    @ViewBuilder
    private var entry: some View {
        Text("Titles, folders and summaries.")
            .murmurText(.footnote)
            .foregroundStyle(theme.palette.inkQuiet)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)

        if !recent.isEmpty {
            HStack {
                Text("Recent")
                    .murmurText(.sectionHeading)
                    .foregroundStyle(theme.palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Clear") {
                    recent = []
                    RecentSearches.save([])
                }
                .murmurText(.captionMuted)
                .foregroundStyle(theme.palette.ink)
                .frame(minHeight: 44)
            }
            .padding(.top, 22)

            ForEach(recent, id: \.self) { term in
                Button {
                    query = term
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "clock")
                            .font(.system(size: 15))
                            .foregroundStyle(theme.palette.inkQuiet)
                        Text(term)
                            .murmurText(.row)
                            .foregroundStyle(theme.palette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPress())
                .overlay(alignment: .bottom) {
                    Rectangle().fill(theme.palette.hairline).frame(height: 1)
                }
                .accessibilityLabel("Recent search, \(term)")
            }
        }

        if !folders.isEmpty {
            Text("Search in a folder")
                .murmurText(.sectionHeading)
                .foregroundStyle(theme.palette.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 26)
                .padding(.bottom, 4)

            FlowLayout(spacing: 8) {
                ForEach(folders) { folder in
                    FilterChip(
                        title: folder.name,
                        tint: folder.displayTint,
                        isSelected: scope?.id == folder.id
                    ) {
                        scope = scope?.id == folder.id ? nil : folder
                        isFieldFocused = true
                    }
                }
            }
        }
    }

    // MARK: - Results

    private var pool: [CaptureSummary] {
        let all = everything.pool(
            fallback: localCaptures, reflecting: localReadTo, log: .shared, edit: { $0.applying($1) }
        )
        guard let scope else { return all }
        return all.filter { $0.folderId == scope.id }
    }

    private var titleMatches: [CaptureSummary] {
        pool.filter { matches($0.title) }
    }

    private var summaryMatches: [CaptureSummary] {
        pool.filter { !matches($0.title) && matches($0.noteSummary ?? "") }
    }

    private var folderMatches: [Folder] {
        scope == nil ? folders.filter { matches($0.name) } : []
    }

    private var waitingMatches: [QueuedCapture] {
        waiting.filter { item in
            guard matches(item.payload.title) else { return false }
            if let scope { return item.filing == .folder(scope.id) }
            return true
        }
    }

    @ViewBuilder
    private var results: some View {
        let lectures = Set(titleMatches.map(\.id)).union(summaryMatches.map(\.id)).count
            + waitingMatches.count
        let lectureHits = titleMatches.count + summaryMatches.count + waitingMatches.count
        let total = lectureHits + folderMatches.count

        if total == 0 {
            noResults
        } else {
            Text(resultCountSummary(folders: folderMatches.count, matches: lectureHits, lectures: lectures))
                .murmurText(.footnote)
                .foregroundStyle(theme.palette.inkQuiet)
                .padding(.top, 12)
                .padding(.bottom, 4)

            if !folderMatches.isEmpty {
                groupHeading("Folders")
                ForEach(folderMatches) { folder in
                    Button {
                        activate(.folder(id: folder.id))
                    } label: {
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 3).fill(theme.palette.fill(for: folder.displayTint))
                                .frame(width: 12, height: 12)
                            highlighted(folder.name, style: .row, emphasis: theme.palette.fill(for: folder.displayTint))
                                .foregroundStyle(theme.palette.ink)
                            Spacer(minLength: 8)
                            Text("\(folder.captureCount)")
                                .murmurText(.cardMeta)
                                .foregroundStyle(theme.palette.inkQuiet)
                        }
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowPress())
                    .accessibilityLabel("Folder \(folder.name), \(folder.captureCount) lectures. Show its lectures")
                }
            }

            if !titleMatches.isEmpty {
                if !folderMatches.isEmpty {
                    groupHeading("Lectures")
                }
                VStack(spacing: PastelMetrics.cardGap) {
                    ForEach(titleMatches) { capture in
                        lectureButton(capture) { titleResult(capture) }
                    }
                }
                .padding(.top, folderMatches.isEmpty ? 12 : 0)
            }

            if !summaryMatches.isEmpty {
                groupHeading("In summaries")
                ForEach(summaryMatches) { capture in
                    Button {
                        activate(.lecture(id: capture.id))
                    } label: {
                        snippetResult(capture)
                    }
                    .buttonStyle(RowPress())
                }
            }

            if !waitingMatches.isEmpty {
                groupHeading("On this phone")
                ForEach(waitingMatches, id: \.payload.clientId) { item in
                    waitingRow(item)
                }
            }

            if !isOffline {
                Text("Note text and transcripts weren’t searched. That needs Murmur’s server search, which isn’t available yet.")
                    .murmurText(.footnote)
                    .foregroundStyle(theme.palette.inkQuiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 24)
            }
        }
    }

    // MARK: - A folder, nothing typed

    /// The folder chosen from a result or a chip: its lectures, newest first, before any typing.
    @ViewBuilder
    private var folderContents: some View {
        let lectures = pool.sorted { $0.startedAt > $1.startedAt }
        let onPhone = waiting.filter { item in scope.map { item.filing == .folder($0.id) } ?? false }
        let count = lectures.count + onPhone.count

        Text("\(count) \(count == 1 ? "lecture" : "lectures") in \(scope?.name ?? "this folder"). Type to search them.")
            .murmurText(.footnote)
            .foregroundStyle(theme.palette.inkQuiet)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
            .padding(.bottom, 12)

        if count == 0 {
            Text("No lectures in this folder yet.")
                .murmurText(.captionMuted)
                .foregroundStyle(theme.palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        if !lectures.isEmpty {
            VStack(spacing: PastelMetrics.cardGap) {
                ForEach(lectures) { capture in
                    lectureButton(capture) { titleResult(capture) }
                }
            }
        }

        if !onPhone.isEmpty {
            groupHeading("On this phone")
            ForEach(onPhone, id: \.payload.clientId) { item in
                waitingRow(item)
            }
        }
    }

    private func lectureButton<Label: View>(_ capture: CaptureSummary, @ViewBuilder label: () -> Label) -> some View {
        Button {
            activate(.lecture(id: capture.id))
        } label: {
            label()
        }
        .buttonStyle(PressedFill())
    }

    private func waitingRow(_ item: QueuedCapture) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            highlighted(item.payload.title, style: .row, emphasis: theme.palette.ink)
                .foregroundStyle(theme.palette.ink)
            Text("Saved on this phone · title only")
                .murmurText(.footnote)
                .foregroundStyle(theme.palette.inkQuiet)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    /// Every result's action: save the search that found it, then open the lecture or show the
    /// folder's lectures.
    private func activate(_ activation: SearchFlow.Activation) {
        let outcome = SearchFlow.activate(activation, settledQuery: settled, recents: recent)
        recent = outcome.recents
        RecentSearches.save(recent)
        if let folderId = outcome.scopeFolderId, let folder = folders.first(where: { $0.id == folderId }) {
            scope = folder
            query = outcome.query ?? ""
            settled = ""
        }
        if let id = outcome.openLectureId,
           let capture = everything.pool(
            fallback: localCaptures, reflecting: localReadTo, log: .shared, edit: { $0.applying($1) }
        ).first(where: { $0.id == id }) {
            opened = OpenedLecture(capture: capture, query: outcome.openQuery ?? "")
        }
    }

    private func resultCountSummary(folders: Int, matches: Int, lectures: Int) -> String {
        let folderPart = "\(folders) \(folders == 1 ? "folder" : "folders")"
        let lecturePart = "\(matches) \(matches == 1 ? "match" : "matches") in \(lectures) \(lectures == 1 ? "lecture" : "lectures")"
        if folders > 0 && lectures > 0 { return "\(folderPart) · \(lecturePart)" }
        if folders > 0 { return folderPart }
        return lecturePart
    }

    private var noResults: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No lectures match “\(settled)”.")
                .murmurText(.cardTitleWide)
                .foregroundStyle(theme.palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("Searched the titles, folders and summaries of \(pool.count) \(pool.count == 1 ? "lecture" : "lectures"). Note text and transcripts aren’t searched yet.")
                .murmurText(.captionMuted)
                .foregroundStyle(theme.palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Check the spelling, or try a word from the lecture’s title.")
                .murmurText(.captionMuted)
                .foregroundStyle(theme.palette.inkQuiet)
                .fixedSize(horizontal: false, vertical: true)

            if scope != nil {
                PastelButton(title: "Search all folders", kind: .secondary) {
                    scope = nil
                }
                .padding(.top, 4)
            }

            if !recent.isEmpty {
                Text("Recent")
                    .murmurText(.sectionHeading)
                    .foregroundStyle(theme.palette.ink)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 14)

                FlowLayout(spacing: 8) {
                    ForEach(recent, id: \.self) { term in
                        FilterChip(title: term, tint: nil, isSelected: false) {
                            query = term
                        }
                    }
                }
            }
        }
        .padding(.top, 28)
    }

    private func groupHeading(_ title: String) -> some View {
        Text(title)
            .murmurText(.sectionHeading)
            .foregroundStyle(theme.palette.ink)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 22)
            .padding(.bottom, 8)
    }

    /// A title match following the card-state rule: filled pastel when ready, dashed outline while
    /// on its way, rimmed raised card when failed or transcript-only.
    private func titleResult(_ capture: CaptureSummary) -> some View {
        let palette = theme.palette
        let tint = theme.tint(forFolder: capture.folderId, in: folders)
        let folder = folders.first { $0.id == capture.folderId }?.name ?? "No folder"
        let treatment = CardTreatment.of(capture)
        let shape = RoundedRectangle(cornerRadius: PastelMetrics.cardRadius, style: .continuous)
        let isFilled: Bool = {
            if case .filled = treatment { return true }
            return false
        }()
        let titleColor = isFilled ? palette.inkOnCard : palette.ink
        let emphasisColor = isFilled ? palette.inkOnCard : palette.fill(for: tint)
        let metaColor: Color = {
            switch treatment {
            case .filled: return palette.mutedInk(on: tint)
            case .outline: return palette.inkFaint
            case .rimmed: return palette.inkQuiet
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                highlighted(capture.title, style: .cardTitleGrid, emphasis: emphasisColor, underline: true)
                    .foregroundStyle(titleColor)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(folder) · \(CardMetaText.stamp(for: capture.startedAt))")
                    .murmurText(.cardMeta)
                    .foregroundStyle(metaColor)
            }

            switch treatment {
            case .filled(let chip):
                if let chip { DarkChip(text: chip) }
            case .outline(let strip):
                StageStripRow(strip: strip, tint: tint)
            case .rimmed(let chip, let glyph):
                DarkChip(text: chip, showsAlertGlyph: glyph)
            }
        }
        .padding(PastelMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            switch treatment {
            case .filled: shape.fill(palette.fill(for: tint))
            case .outline: shape.fill(palette.ground)
            case .rimmed: shape.fill(palette.groundRaised)
            }
        }
        .overlay {
            switch treatment {
            case .filled:
                EmptyView()
            case .outline:
                shape.strokeBorder(
                    palette.fill(for: tint),
                    style: StrokeStyle(lineWidth: PastelMetrics.outlineWidth, dash: PastelMetrics.dash)
                )
            case .rimmed:
                shape.strokeBorder(palette.fill(for: tint), lineWidth: PastelMetrics.rimWidth)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// A summary match: the lecture and section in `quiet`, then the line with the matched word
    /// semibold in the folder's pastel.
    private func snippetResult(_ capture: CaptureSummary) -> some View {
        let tint = theme.tint(forFolder: capture.folderId, in: folders)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3).fill(theme.palette.fill(for: tint))
                    .frame(width: 10, height: 10)
                Text("\(capture.title) · Summary")
                    .murmurText(.footnote)
                    .foregroundStyle(theme.palette.inkQuiet)
                    .lineLimit(1)
            }
            highlighted(capture.noteSummary ?? "", style: .captionMuted, emphasis: theme.palette.fill(for: tint))
                .foregroundStyle(theme.palette.inkBody)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.palette.hairline).frame(height: 1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    // MARK: - Matching

    private func matches(_ text: String) -> Bool {
        guard settled.count >= 2 else { return false }
        return text.range(of: settled, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// `text` with every occurrence of the query semibold (and underlined on a card), sized for the
    /// current Dynamic Type setting so the emphasis scales with the rest of the line.
    private func highlighted(
        _ text: String, style: MurmurTextStyle, emphasis: Color, underline: Bool = false
    ) -> some View {
        var attributed = AttributedString(text)
        let size = style.scaledSize(for: typeSize)
        let bold = Font(MurmurFontFace.semibold.uiFont(fixedSize: size))
        var searchStart = text.startIndex
        while settled.count >= 2,
              let range = text.range(
                of: settled, options: [.caseInsensitive, .diacriticInsensitive],
                range: searchStart..<text.endIndex
              ) {
            if let lower = AttributedString.Index(range.lowerBound, within: attributed),
               let upper = AttributedString.Index(range.upperBound, within: attributed) {
                attributed[lower..<upper].font = bold
                attributed[lower..<upper].foregroundColor = emphasis
                if underline { attributed[lower..<upper].underlineStyle = .single }
            }
            searchStart = range.upperBound
        }
        return Text(attributed).murmurText(style)
    }

}

/// The last three searches, on this phone only.
private enum RecentSearches {
    private static let key = "murmur.search.recent"

    static func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func save(_ terms: [String]) {
        UserDefaults.standard.set(terms, forKey: key)
    }
}

/// Chips that wrap onto as many lines as they need.
struct FlowLayout: Layout {

    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return arrange(width: width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged = arrange(width: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            let point = arranged.origins[index]
            subview.place(
                at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                proposal: ProposedViewSize(arranged.sizes[index])
            )
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint], sizes: [CGSize]) {
        var origins: [CGPoint] = []
        var sizes: [CGSize] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            sizes.append(size)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + lineHeight), origins, sizes)
    }
}

extension CaptureSummary {
    /// This row as a change confirmed on this phone leaves it. A removal leaves nothing to show
    /// and is the caller's to drop.
    func applying(_ mutation: CaptureMutation) -> CaptureSummary {
        var title = title, folderId = folderId
        switch mutation {
        case .renamed(_, let renamed): title = renamed
        case .moved(_, let destination): folderId = destination
        case .folderRemoved(let gone): if folderId == gone { folderId = nil }
        case .removed: break
        }
        return CaptureSummary(
            id: id, type: type, title: title, startedAt: startedAt,
            durationSeconds: durationSeconds, status: status, hasNotes: hasNotes,
            noteFailure: noteFailure, noteSummary: noteSummary, folderId: folderId
        )
    }
}
