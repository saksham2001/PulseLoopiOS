import Foundation
import SwiftData
import UIKit
import XCTest
@testable import PulseLoop

private final class StubCoachAPIKeyStore: APIKeyStore {
    var key: String?
    init(initial: String? = nil) { self.key = initial }
    func readKey() throws -> String? { key }
    func saveKey(_ key: String) throws { self.key = key }
    func deleteKey() throws { self.key = nil }
}

private actor DelayedStubResponsesClient: ResponsesClient {
    let onSendStarted: @Sendable () -> Void
    let releaseGate: AsyncStream<Void>

    init(releaseGate: AsyncStream<Void>, onSendStarted: @escaping @Sendable () -> Void) {
        self.releaseGate = releaseGate
        self.onSendStarted = onSendStarted
    }

    func send(requestBody: Data) async throws -> OpenAIResponse {
        onSendStarted()
        for await _ in releaseGate {
            break
        }
        return OpenAIResponse(id: "delayed_resp", outputItems: [
            .message(text: "{\"response_type\":\"insight\",\"title\":\"Test\",\"summary\":\"Delayed reply\"}"),
        ])
    }
}

@MainActor
final class CoachHistoryTests: XCTestCase {

    private func makeTestImage() -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        return renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    func testHistoryRowsHidesEmptySortsNewestFirstAndDerivesTitles() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let emptyConvo = CoachConversation(title: "New chat")
        emptyConvo.updatedAt = now.addingTimeInterval(300)

        let olderConvo = CoachConversation(title: "New chat")
        olderConvo.updatedAt = now
        let olderMsg1 = CoachMessage(
            conversationId: olderConvo.id,
            role: "user",
            body: "  How   was\nmy sleep last night?  ",
            createdAt: now
        )
        let olderMsg2 = CoachMessage(
            conversationId: olderConvo.id,
            role: "assistant",
            body: "You slept 7h 20m.",
            createdAt: now.addingTimeInterval(5)
        )

        let newerConvo = CoachConversation(title: "Today check-in")
        newerConvo.updatedAt = now.addingTimeInterval(120)
        let photoRef = CoachAttachmentRef(file: "test.jpg", mime: "image/jpeg", width: 8, height: 8)
        let newerMsg = CoachMessage(
            conversationId: newerConvo.id,
            role: "user",
            body: "",
            attachmentsJSON: CoachAttachmentRef.encode([photoRef]),
            createdAt: now.addingTimeInterval(120)
        )

        let rows = CoachHistoryService.historyRows(
            conversations: [emptyConvo, olderConvo, newerConvo],
            messages: [olderMsg1, olderMsg2, newerMsg]
        )

        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].id, newerConvo.id)
        XCTAssertEqual(rows[0].title, "Photo")
        XCTAssertEqual(rows[0].messageCount, 1)

        XCTAssertEqual(rows[1].id, olderConvo.id)
        XCTAssertEqual(rows[1].title, "How was my sleep last night?")
        XCTAssertEqual(rows[1].messageCount, 2)
    }

    func testDeleteConversationAndDeleteAllCleanupMessagesToolCallsAndAttachments() throws {
        let container = try ModelContainerFactory.make(inMemory: true)
        let context = container.mainContext

        let ref1 = try XCTUnwrap(CoachAttachmentStore.save(makeTestImage()))
        let ref2 = try XCTUnwrap(CoachAttachmentStore.save(makeTestImage()))
        defer {
            CoachAttachmentStore.delete(ref1)
            CoachAttachmentStore.delete(ref2)
        }

        let convo1 = CoachConversation(title: "Thread 1")
        let convo2 = CoachConversation(title: "Thread 2")
        context.insert(convo1)
        context.insert(convo2)

        let msg1 = CoachMessage(
            conversationId: convo1.id,
            role: "user",
            body: "Check this",
            attachmentsJSON: CoachAttachmentRef.encode([ref1])
        )
        let msg2 = CoachMessage(
            conversationId: convo2.id,
            role: "user",
            body: "Keep this",
            attachmentsJSON: CoachAttachmentRef.encode([ref2])
        )
        context.insert(msg1)
        context.insert(msg2)

        context.insert(CoachToolCall(
            conversationId: convo1.id,
            messageId: msg1.id,
            toolName: "get_today_summary",
            inputJSON: "{}",
            outputJSON: "{}",
            label: "Today",
            statusRaw: "ok",
            sequence: 0
        ))
        context.insert(CoachToolCall(
            conversationId: convo2.id,
            messageId: msg2.id,
            toolName: "get_today_summary",
            inputJSON: "{}",
            outputJSON: "{}",
            label: "Today",
            statusRaw: "ok",
            sequence: 0
        ))
        try context.save()

        CoachHistoryService.deleteConversation(convo1.id, context: context)

        let remainingConvos = try context.fetch(FetchDescriptor<CoachConversation>())
        let remainingMsgs = try context.fetch(FetchDescriptor<CoachMessage>())
        let remainingCalls = try context.fetch(FetchDescriptor<CoachToolCall>())
        XCTAssertEqual(remainingConvos.map(\.id), [convo2.id])
        XCTAssertEqual(remainingMsgs.map(\.id), [msg2.id])
        XCTAssertEqual(remainingCalls.map(\.conversationId), [convo2.id])
        XCTAssertNil(CoachAttachmentStore.data(for: ref1))
        XCTAssertNotNil(CoachAttachmentStore.data(for: ref2))

        CoachHistoryService.deleteAllConversations(context: context)
        XCTAssertTrue(try context.fetch(FetchDescriptor<CoachConversation>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<CoachMessage>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<CoachToolCall>()).isEmpty)
        XCTAssertNil(CoachAttachmentStore.data(for: ref2))
    }

    func testMidTurnDeletionDropsReplyInsteadOfLeavingOrphans() async throws {
        let container = try ModelContainerFactory.make(inMemory: true)
        let context = container.mainContext

        let convo = CoachConversation(title: "In-flight thread")
        context.insert(convo)
        try context.save()

        var releaseContinuation: AsyncStream<Void>.Continuation?
        let releaseGate = AsyncStream<Void> { cont in
            releaseContinuation = cont
        }
        var startedContinuation: CheckedContinuation<Void, Never>?
        let client = DelayedStubResponsesClient(releaseGate: releaseGate) {
            startedContinuation?.resume()
            startedContinuation = nil
        }

        let suite = "CoachHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settingsStore = CoachSettingsStore(defaults: defaults)
        var settings = settingsStore.settings
        settings.coachMasterEnabled = true
        settings.providerMode = .userOpenAIKey
        settingsStore.settings = settings
        let keyStore = StubCoachAPIKeyStore(initial: "sk-test")
        let vm = CoachViewModel(
            keyStore: keyStore,
            geminiKeyStore: StubCoachAPIKeyStore(),
            openRouterKeyStore: StubCoachAPIKeyStore(),
            minimaxKeyStore: StubCoachAPIKeyStore(),
            settingsStore: settingsStore,
            clientFactory: { _ in client }
        )

        let sendTask = Task {
            await vm.send("How am I doing?", conversationId: convo.id, context: context)
        }
        await withCheckedContinuation { cont in
            startedContinuation = cont
        }

        // Delete the conversation while the LLM turn is in flight.
        CoachHistoryService.deleteConversation(convo.id, context: context)
        releaseContinuation?.yield()
        releaseContinuation?.finish()
        await sendTask.value

        let msgs = try context.fetch(FetchDescriptor<CoachMessage>())
        let calls = try context.fetch(FetchDescriptor<CoachToolCall>())
        XCTAssertTrue(msgs.isEmpty)
        XCTAssertTrue(calls.isEmpty)
    }

    func testDisplayTitleEdgeCasesAndNonExistentOrMalformedDelete() {
        let custom = CoachConversation(title: "Custom Marathon Plan")
        let customMsg = CoachMessage(conversationId: custom.id, role: "user", body: "Ignored")
        XCTAssertEqual(CoachHistoryService.displayTitle(for: custom, messages: [customMsg]), "Custom Marathon Plan")

        let longConvo = CoachConversation(title: "  New chat  ")
        let longText = String(repeating: "🏃", count: 70)
        let longMsg = CoachMessage(conversationId: longConvo.id, role: "user", body: longText)
        let truncated = CoachHistoryService.displayTitle(for: longConvo, messages: [longMsg])
        XCTAssertEqual(truncated.count, 60)
        XCTAssertTrue(truncated.hasSuffix("…"))

        let assistantOnly = CoachConversation(title: "Today check-in")
        let assistantMsg = CoachMessage(conversationId: assistantOnly.id, role: "assistant", body: "Good morning")
        XCTAssertEqual(CoachHistoryService.displayTitle(for: assistantOnly, messages: [assistantMsg]), "New chat")

        let whitespacePhoto = CoachConversation(title: "New chat")
        let photoRef = CoachAttachmentRef(file: "p.jpg", mime: "image/jpeg", width: 8, height: 8)
        let photoMsg = CoachMessage(
            conversationId: whitespacePhoto.id,
            role: "user",
            body: "  \n ",
            attachmentsJSON: CoachAttachmentRef.encode([photoRef])
        )
        XCTAssertEqual(CoachHistoryService.displayTitle(for: whitespacePhoto, messages: [photoMsg]), "Photo")

        // Non-existent UUID delete and malformed attachmentsJSON should be safe no-ops.
        let container = try! ModelContainerFactory.make(inMemory: true)
        let ctx = container.mainContext
        let badConvo = CoachConversation(title: "Bad JSON")
        ctx.insert(badConvo)
        ctx.insert(CoachMessage(conversationId: badConvo.id, role: "user", body: "hi", attachmentsJSON: "{not-json"))
        try! ctx.save()

        CoachHistoryService.deleteConversation(UUID(), context: ctx)
        CoachHistoryService.deleteConversation(badConvo.id, context: ctx)
        XCTAssertTrue((try? ctx.fetch(FetchDescriptor<CoachConversation>()))?.isEmpty == true)
        XCTAssertTrue((try? ctx.fetch(FetchDescriptor<CoachMessage>()))?.isEmpty == true)
    }

    func testCancelTurnIfActiveResetsStateAndDropsErrorReply() async throws {
        let container = try ModelContainerFactory.make(inMemory: true)
        let context = container.mainContext
        let convo = CoachConversation(title: "Cancel test")
        context.insert(convo)
        try context.save()

        var releaseContinuation: AsyncStream<Void>.Continuation?
        let releaseGate = AsyncStream<Void> { cont in releaseContinuation = cont }
        var startedContinuation: CheckedContinuation<Void, Never>?
        let client = DelayedStubResponsesClient(releaseGate: releaseGate) {
            startedContinuation?.resume()
            startedContinuation = nil
        }

        let suite = "CoachHistoryTests.cancel.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settingsStore = CoachSettingsStore(defaults: defaults)
        var settings = settingsStore.settings
        settings.coachMasterEnabled = true
        settings.providerMode = .userOpenAIKey
        settingsStore.settings = settings
        let vm = CoachViewModel(
            keyStore: StubCoachAPIKeyStore(initial: "sk-test"),
            geminiKeyStore: StubCoachAPIKeyStore(),
            openRouterKeyStore: StubCoachAPIKeyStore(),
            minimaxKeyStore: StubCoachAPIKeyStore(),
            settingsStore: settingsStore,
            clientFactory: { _ in client }
        )

        vm.startSend("Hi", conversationId: convo.id, context: context)
        await withCheckedContinuation { cont in startedContinuation = cont }
        XCTAssertTrue(vm.isSending)
        XCTAssertEqual(vm.sendingConversationId, convo.id)

        vm.cancelTurnIfActive(for: convo.id)
        XCTAssertFalse(vm.isSending)
        XCTAssertNil(vm.sendingConversationId)

        CoachHistoryService.deleteConversation(convo.id, context: context)
        releaseContinuation?.yield()
        releaseContinuation?.finish()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(try context.fetch(FetchDescriptor<CoachMessage>()).isEmpty)
    }
}
