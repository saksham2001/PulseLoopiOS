import Foundation
import SwiftData
import XCTest
@testable import PulseLoop

@MainActor
final class LocalizationTests: XCTestCase {

    func testRussianBundleIsPresentAndResolvesTranslations() throws {
        XCTAssertTrue(Bundle.main.localizations.contains("ru"), "Expected 'ru' in Bundle.main.localizations")

        let ruPath = try XCTUnwrap(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        let ruBundle = try XCTUnwrap(Bundle(path: ruPath))

        XCTAssertEqual(ruBundle.localizedString(forKey: "Settings", value: nil, table: nil), "Настройки")
        XCTAssertEqual(ruBundle.localizedString(forKey: "Today", value: nil, table: nil), "Сегодня")
        XCTAssertEqual(ruBundle.localizedString(forKey: "Sleep", value: nil, table: nil), "Сон")
        XCTAssertEqual(ruBundle.localizedString(forKey: "coach_language", value: nil, table: nil), "Russian")
        XCTAssertEqual(CoachLanguage.languageName(bundle: ruBundle), "Russian")

        // English / fallback bundle returns nil so prompts stay in English.
        let enPath = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let enBundle = try XCTUnwrap(Bundle(path: enPath))
        XCTAssertNil(CoachLanguage.languageName(bundle: enBundle))
    }

    func testCoachLanguageOutputInstruction() {
        XCTAssertEqual(CoachLanguage.outputLanguageInstruction(language: nil), "")
        XCTAssertEqual(CoachLanguage.outputLanguageInstruction(language: ""), "")

        let ruInstruction = CoachLanguage.outputLanguageInstruction(language: "Russian")
        XCTAssertTrue(ruInstruction.contains("Russian"))
        XCTAssertTrue(ruInstruction.contains("Keep JSON keys, enum values, and tool arguments in English."))
    }

    func testCoachPromptBuildersIncludeLanguageInstructionWhenSet() throws {
        let container = try ModelContainerFactory.make(inMemory: true)
        let packet = CoachContextBuilder.build(context: container.mainContext, budget: .compact, environment: nil)

        let englishPrompt = CoachPromptBuilder.developerMessage(packet: packet, language: nil)
        XCTAssertFalse(englishPrompt.contains("user's app language"))

        let russianPrompt = CoachPromptBuilder.developerMessage(packet: packet, language: "Russian")
        XCTAssertTrue(russianPrompt.contains("Write every user-visible field of your response in Russian"))

        let summaryRu = CoachSummaryPromptBuilder.developerMessage(contextJSON: "{}", language: "Russian")
        XCTAssertTrue(summaryRu.contains("Write the card's title, body, and chips in Russian"))

        let notifPacket = NotificationContextBuilder.build(slot: .morning, context: container.mainContext)
        let notifRu = NotificationPromptBuilder.developerMessage(packet: notifPacket, language: "Russian")
        XCTAssertTrue(notifRu.contains("Write the notification's title, body, tip, and followUp in Russian"))
    }
}
