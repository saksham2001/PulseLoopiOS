import Foundation
import SwiftUI
import XCTest
@testable import PulseLoop

final class CoachPresentationTests: XCTestCase {
    func testMealTablePreservesSurroundingProse() {
        let source = """
        Here’s the available meal data.
        | Nov 30 | Total |
        |---|---:|
        | Calories logged | Not available |
        No meal log was found for that day.
        """

        let blocks = CoachMarkdownBlock.split(source)
        guard blocks.count == 3,
              case .text(let intro) = blocks[0],
              case .table(let table) = blocks[1],
              case .text(let outro) = blocks[2] else {
            return XCTFail("Expected a table between two text blocks")
        }
        XCTAssertEqual(intro, "Here’s the available meal data.")
        XCTAssertEqual(outro, "No meal log was found for that day.")
        XCTAssertEqual(table.rows.map { $0.map { String($0.characters) } }, [
            ["Nov 30", "Total"],
            ["Calories logged", "Not available"],
        ])
        XCTAssertEqual(table.alignments, [.left, .right])
    }

    func testTablePreservesBlankCellsAndRowsWithCRLF() {
        let source = "| Day | Total |\r\n|:---|---:|\r\n| Nov 28 | |\r\n| | |"
        let blocks = CoachMarkdownBlock.split(source)
        guard blocks.count == 1, case .table(let table) = blocks[0] else {
            return XCTFail("Expected one table")
        }
        XCTAssertEqual(table.rows.map { $0.map { String($0.characters) } }, [
            ["Day", "Total"],
            ["Nov 28", ""],
            ["", ""],
        ])
    }

    func testTablePreservesInlineFormattingAndEscapedDelimiter() {
        let source = #"""
        | Reading | Reference |
        | --- | --- |
        | **A \| B** | [Evidence](https://example.test/evidence) |
        """#
        let blocks = CoachMarkdownBlock.split(source)
        guard blocks.count == 1, case .table(let table) = blocks[0], table.rows.count == 2 else {
            return XCTFail("Expected two rows")
        }
        XCTAssertEqual(String(table.rows[1][0].characters), "A | B")
        XCTAssertEqual(table.rows[1][0].runs.first?.inlinePresentationIntent, .stronglyEmphasized)
        XCTAssertEqual(table.rows[1][1].runs.first?.link, URL(string: "https://example.test/evidence"))
    }

    func testMalformedAndFencedTablesRemainLiteral() {
        let malformed = "| A | B |\n| --- | --- |\n| One | Two | Extra |"
        let fenced = "```markdown\n| A | B |\n| --- | --- |\n| One | Two |\n```"
        for source in [malformed, fenced] {
            let blocks = CoachMarkdownBlock.split(source)
            guard blocks.count == 1, case .text(let text) = blocks[0] else {
                return XCTFail("Expected the original text to remain intact")
            }
            XCTAssertEqual(text, source)
        }
    }

    func testRoutineNotesDropNullAndRepeatedText() {
        var response = CoachResponse(
            responseType: .insight, title: "Today", summary: "No overnight sample.",
            bullets: ["Sync for more data."], safetyNote: " null ", dataQualityNote: " No overnight   sample. "
        )
        XCTAssertNil(CoachResponseNotes(response).safety)
        XCTAssertNil(CoachResponseNotes(response).dataQuality)

        response.safetyNote = "Sync for more data."
        response.dataQualityNote = "today"
        XCTAssertNil(CoachResponseNotes(response).safety)
        XCTAssertNil(CoachResponseNotes(response).dataQuality)

        response.safetyNote = "Take a break if you feel unwell."
        response.dataQualityNote = response.safetyNote
        XCTAssertEqual(CoachResponseNotes(response).safety, "Take a break if you feel unwell.")
        XCTAssertNil(CoachResponseNotes(response).dataQuality)
    }

    func testUrgentNoteRetainsProminenceWithoutDuplicatingSummary() {
        var response = CoachResponse(
            responseType: .safetyGuidance, title: "Get help", summary: "Call emergency services now.",
            safetyNote: "Call emergency services now."
        )
        let notes = CoachResponseNotes(response)
        XCTAssertEqual(notes.urgent, "Call emergency services now.")
        XCTAssertTrue(notes.repeatsUrgent(response.summary))
        XCTAssertNil(notes.safety)

        response.safetyNote = "null"
        XCTAssertEqual(CoachResponseNotes(response).urgent, response.summary)
    }

    @MainActor
    func testRendersMealRecapTable() async throws {
        let response = CoachResponse(responseType: .insight, title: "Meal totals for Nov 30", summary: """
        | Nov 30 | Total |
        |---|---:|
        | Calories logged | Not available |
        """)
        let view = CoachResponseView(response: response)
            .padding(16)
            .frame(width: 340, alignment: .leading)
            .background(PulseColors.cardSoft)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertEqual(image.size.width, 340)
        XCTAssertGreaterThan(image.size.height, 60)

        let attachment = XCTAttachment(image: image)
        attachment.name = "Coach meal recap table"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
