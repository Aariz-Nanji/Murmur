/// What a note screen draws, and in what order.
///
/// **Why this is in MurmurKit and not in the view.** A note has two kinds of section — six typed on
/// `NoteSections` with a bespoke view each, and everything else, swept into `subjectSections` and
/// drawn generically — and the order to read them in cuts across that split. The renderer that
/// simply drew all the typed ones and then all the generic ones put a maths note's practice
/// questions *above* the worked examples they test, and its definitions above the equations they
/// name. Interleaving them is `SectionCatalogue`'s whole purpose, and doing it here rather than in
/// the view is also the only way any of it is covered: there is no iOS test target, so logic in a
/// SwiftUI file is logic nothing checks.
extension NoteSections {

    /// One section of a note, carrying its contents.
    ///
    /// The contents travel with the case rather than the view reaching back into `NoteSections`
    /// for them, so a section cannot be ordered into the list and then drawn from the wrong
    /// field — and so the view has no optionals left to unwrap a second time. `switch` over this
    /// is exhaustive, which is what makes a seventh typed section impossible to forget to draw.
    public enum Section: Equatable, Sendable {
        case summary(String)
        case keyPoints([String])
        case outline([OutlineItem])
        case actionItems([ActionItem])
        case definitions([Definition])
        case examQuestions([ExamQuestion])

        /// A section with no typed shape here — twenty from the six subject templates, plus
        /// whatever a future subject adds.
        case subject(SubjectSection)

        /// The catalogue key this section was built from. Not the view's business; it exists so
        /// the ordering below has something to sort on.
        var key: String {
            switch self {
            case .summary: return "summary"
            case .keyPoints: return "keyPoints"
            case .outline: return "outline"
            case .actionItems: return "actionItems"
            case .definitions: return "definitions"
            case .examQuestions: return "examQuestions"
            case .subject(let section): return section.key
            }
        }
    }

    /// Every section this note actually has, in the order `SectionCatalogue` says to read them.
    ///
    /// Sections with nothing in them are left out rather than ordered and then skipped by the
    /// view, so a note's drawn sections and `isEmpty` are decided in one place by one rule.
    /// An empty-but-present `summary` counts as present: the server not writing a summary sends
    /// no key at all, so a summary that is there and blank is a thing to show rather than hide.
    public var inReadingOrder: [Section] {
        var sections: [Section] = []
        if let summary { sections.append(.summary(summary)) }
        if let keyPoints, !keyPoints.isEmpty { sections.append(.keyPoints(keyPoints)) }
        if let outline, !outline.isEmpty { sections.append(.outline(outline)) }
        if let actionItems, !actionItems.isEmpty { sections.append(.actionItems(actionItems)) }
        if let definitions, !definitions.isEmpty { sections.append(.definitions(definitions)) }
        if let examQuestions, !examQuestions.isEmpty {
            sections.append(.examQuestions(examQuestions))
        }
        sections += subjectSections.map(Section.subject)
        return SectionCatalogue.ordered(sections, by: \.key)
    }
}
