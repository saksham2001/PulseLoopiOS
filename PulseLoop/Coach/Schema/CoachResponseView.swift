import SwiftUI

/// Renders a decoded `CoachResponse` as the assistant bubble's content:
/// title, summary, bullets, embedded chart, safety + data-quality notes,
/// sources, and tappable follow-up chips.
struct CoachResponseView: View {
    let response: CoachResponse
    var onChipTap: ((String) -> Void)?

    var body: some View {
        let notes = CoachResponseNotes(response)
        VStack(alignment: .leading, spacing: 10) {
            if !response.title.isEmpty, !notes.repeatsUrgent(response.title) {
                Text(coachMarkdown: response.title)
                    .font(PulseFont.subheadline.weight(.semibold))
                    .foregroundStyle(PulseColors.textPrimary)
            }

            if !response.summary.isEmpty, !notes.repeatsUrgent(response.summary) {
                CoachMarkdownContent(text: response.summary)
                    .font(PulseFont.subheadline.weight(.regular))
                    .lineSpacing(4)
                    .foregroundStyle(PulseColors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let urgent = notes.urgent {
                urgentNote(urgent)
            }

            bulletsSection(response.bullets.filter { !notes.repeatsUrgent($0) })
            referencesSection

            if let chart = response.chart {
                CoachChartView(chart: chart).padding(.top, 2)
            }

            if let safetyNote = notes.safety {
                inlineNote(safetyNote)
            }

            if let dataQuality = notes.dataQuality {
                inlineNote(dataQuality)
            }

            chipsSection
        }
        .tint(PulseColors.info)
    }

    @ViewBuilder
    private func bulletsSection(_ bullets: [String]) -> some View {
        if !bullets.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(bullets, id: \.self) { bullet in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•").foregroundStyle(PulseColors.accent)
                        CoachMarkdownContent(text: bullet).foregroundStyle(PulseColors.textSecondary)
                    }
                    .font(PulseFont.footnote.weight(.regular))
                }
            }
        }
    }

    @ViewBuilder
    private var referencesSection: some View {
        let inline = Set(([response.title, response.summary] + response.bullets).flatMap(CoachReference.markdownURLs))
        let references = CoachReference.unique(response.sources).filter { !inline.contains($0.url) }
        if !references.isEmpty {
            let publisherCounts = Dictionary(grouping: references, by: \.publisher).mapValues(\.count)
            let links = ForEach(references) { reference in
                sourceLink(reference, sharedPublisher: publisherCounts[reference.publisher, default: 0] > 1)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    links
                }
                .fixedSize(horizontal: true, vertical: false)

                VStack(alignment: .leading, spacing: 4) {
                    links
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("References")
        }
    }

    private func sourceLink(_ reference: CoachReference, sharedPublisher: Bool) -> some View {
        Link(destination: reference.url) {
            HStack(spacing: 4) {
                Text(sharedPublisher ? reference.title : reference.publisher ?? reference.title)
                    .lineLimit(1)
                Image(systemName: "arrow.up.right")
                    .font(PulseFont.micro.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(PulseFont.caption2.weight(.medium))
            .foregroundStyle(PulseColors.info)
            .padding(.vertical, 3)
        }
        .accessibilityLabel(reference.accessibilityLabel)
    }

    @ViewBuilder
    private var chipsSection: some View {
        if !response.followUpChips.isEmpty {
            // Full-width tappable rows (≤2). Wider than the old capsules so a
            // real follow-up question reads without truncation. `.prefix(2)`
            // clamps legacy messages and non-strict providers at render time.
            VStack(spacing: 6) {
                ForEach(Array(response.followUpChips.prefix(2)), id: \.self) { chip in
                    Button { onChipTap?(chip) } label: {
                        CoachFollowUpChipLabel(text: chip)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 2)
        }
    }

    private func inlineNote(_ text: String) -> some View {
        Text(coachMarkdown: text)
            .font(PulseFont.caption.weight(.regular))
            .foregroundStyle(PulseColors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func urgentNote(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(PulseFont.caption2.weight(.regular))
                .foregroundStyle(PulseColors.warning)
                .accessibilityHidden(true)
            Text(coachMarkdown: text)
                .font(PulseFont.footnote.weight(.medium))
                .foregroundStyle(PulseColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(PulseColors.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct CoachResponseNotes {
    let urgent: String?
    let safety: String?
    let dataQuality: String?

    init(_ response: CoachResponse) {
        let safetyNote = Self.note(response.safetyNote)
        let isUrgent = response.responseType == .safetyGuidance
        urgent = isUrgent ? (safetyNote ?? response.summary.trimmedCoachText) : nil

        var visible = Set(([response.title, response.summary] + response.bullets).map(Self.comparisonText))
        if let urgent { visible.insert(Self.comparisonText(urgent)) }
        safety = isUrgent ? nil : Self.unique(safetyNote, in: &visible)
        dataQuality = Self.unique(Self.note(response.dataQualityNote), in: &visible)
    }

    func repeatsUrgent(_ text: String) -> Bool {
        guard let urgent else { return false }
        return Self.comparisonText(urgent) == Self.comparisonText(text)
    }

    private static func note(_ raw: String?) -> String? {
        guard let text = raw?.trimmedCoachText, text.lowercased() != "null" else { return nil }
        return text
    }

    private static func unique(_ note: String?, in visible: inout Set<String>) -> String? {
        guard let note, visible.insert(comparisonText(note)).inserted else { return nil }
        return note
    }

    private static func comparisonText(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}

struct CoachReference: Identifiable {
    let url: URL
    let title: String
    let publisher: String?
    var id: URL { url }

    var accessibilityLabel: String {
        guard let publisher, title.caseInsensitiveCompare(publisher) != .orderedSame else { return title }
        return "\(title), \(publisher)"
    }

    static func unique(_ sources: [CoachSource]) -> [CoachReference] {
        var seen: Set<URL> = []
        return sources.compactMap { source in
            guard let url = webURL(source.url), seen.insert(url).inserted else { return nil }
            let publisher = source.publisher.trimmedCoachText
            let title = source.title.trimmedCoachText ?? publisher ?? url.host ?? url.absoluteString
            return CoachReference(url: url, title: title, publisher: publisher)
        }
    }

    static func webURL(_ input: String) -> URL? {
        guard let input = input.trimmedCoachText,
              var parts = URLComponents(string: input),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = scheme
        parts.host = host.lowercased()
        if parts.path.isEmpty { parts.path = "/" }
        return parts.url
    }

    static func markdownURLs(_ text: String) -> [URL] {
        markdown(text)?.runs.compactMap { run in
            run.link.flatMap { webURL($0.absoluteString) }
        } ?? []
    }

    static func markdown(_ text: String) -> AttributedString? {
        try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )
    }
}

private extension String {
    var trimmedCoachText: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Full-width follow-up chip row: wraps up to two lines of question text with a
/// trailing arrow glyph. Shared by the chat response view and the Today/Sleep
/// summary cards so both render the same wider treatment.
struct CoachFollowUpChipLabel: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text)
                .font(PulseFont.footnote.weight(.regular))
                .foregroundStyle(PulseColors.textSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Image(systemName: "arrow.up.right")
                .font(PulseFont.micro.weight(.semibold))
                .foregroundStyle(PulseColors.textMuted)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
        // Solid tile, not glass: this chip renders inside the assistant bubble's glass,
        // and glass can't sample glass (renders flat). A soft card fill + hairline keeps
        // the chip visible as a tappable affordance.
        .background(PulseColors.cardSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
        )
    }
}

extension Text {
    /// Renders inline Markdown (**bold**, *italic*, `code`, links) so model
    /// output like "**HR**" displays formatted instead of raw. Falls back to the
    /// literal string if parsing fails. `inlineOnlyPreservingWhitespace` keeps
    /// line breaks intact for multi-line summaries/bullets.
    init(coachMarkdown string: String) {
        if let attributed = CoachReference.markdown(string) {
            self.init(coachAttributed: attributed)
        } else {
            self.init(verbatim: string)
        }
    }

    init(coachAttributed value: AttributedString) {
        var attributed = value
        let unsupportedLinks = attributed.runs.filter { run in
            guard let link = run.link else { return false }
            return CoachReference.webURL(link.absoluteString) == nil
        }.map(\.range)
        for range in unsupportedLinks {
            attributed[range].link = nil
        }
        self.init(attributed)
    }
}
