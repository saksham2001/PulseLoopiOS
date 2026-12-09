import Foundation
import SwiftData

/// Row model for the Coach past-conversations sheet (Android PR #133 parity).
nonisolated struct CoachHistoryRow: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let updatedAt: Date
    let messageCount: Int
}

/// Pure helpers and SwiftData CRUD for the Coach conversation history sheet:
/// hides empty threads, derives display titles from the opening user turn, and
/// deletes conversations along with their messages, tool-call traces, and on-disk photos.
@MainActor
enum CoachHistoryService {

    static func isDefaultTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "New chat" || trimmed == "Today check-in"
    }

    static func displayTitle(for conversation: CoachConversation, messages: [CoachMessage]) -> String {
        let trimmedTitle = conversation.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isDefaultTitle(trimmedTitle) {
            return trimmedTitle
        }
        let sorted = messages.sorted { $0.createdAt < $1.createdAt }
        if let firstUser = sorted.first(where: { $0.role == "user" }) {
            let collapsed = firstUser.body
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !collapsed.isEmpty {
                return collapsed.count > 60
                    ? String(collapsed.prefix(59)) + "…"
                    : collapsed
            }
            if !CoachAttachmentRef.decode(fromJSON: firstUser.attachmentsJSON).isEmpty {
                return "Photo"
            }
        }
        return "New chat"
    }

    static func historyRows(
        conversations: [CoachConversation],
        messages: [CoachMessage]
    ) -> [CoachHistoryRow] {
        let grouped = Dictionary(grouping: messages, by: \.conversationId)
        return conversations
            .compactMap { convo -> CoachHistoryRow? in
                let threadMessages = grouped[convo.id] ?? []
                guard !threadMessages.isEmpty else { return nil }
                return CoachHistoryRow(
                    id: convo.id,
                    title: displayTitle(for: convo, messages: threadMessages),
                    updatedAt: convo.updatedAt,
                    messageCount: threadMessages.count
                )
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    static func deleteConversation(_ conversationId: UUID, context: ModelContext) {
        let msgPredicate = #Predicate<CoachMessage> { $0.conversationId == conversationId }
        if let messages = try? context.fetch(FetchDescriptor<CoachMessage>(predicate: msgPredicate)) {
            for msg in messages {
                for ref in CoachAttachmentRef.decode(fromJSON: msg.attachmentsJSON) {
                    CoachAttachmentStore.delete(ref)
                }
                context.delete(msg)
            }
        }

        let callPredicate = #Predicate<CoachToolCall> { $0.conversationId == conversationId }
        if let calls = try? context.fetch(FetchDescriptor<CoachToolCall>(predicate: callPredicate)) {
            for call in calls {
                context.delete(call)
            }
        }

        let convoPredicate = #Predicate<CoachConversation> { $0.id == conversationId }
        if let convos = try? context.fetch(FetchDescriptor<CoachConversation>(predicate: convoPredicate)) {
            for convo in convos {
                context.delete(convo)
            }
        }

        try? context.save()
    }

    static func deleteAllConversations(context: ModelContext) {
        if let messages = try? context.fetch(FetchDescriptor<CoachMessage>()) {
            for msg in messages {
                for ref in CoachAttachmentRef.decode(fromJSON: msg.attachmentsJSON) {
                    CoachAttachmentStore.delete(ref)
                }
                context.delete(msg)
            }
        }
        if let calls = try? context.fetch(FetchDescriptor<CoachToolCall>()) {
            for call in calls {
                context.delete(call)
            }
        }
        if let convos = try? context.fetch(FetchDescriptor<CoachConversation>()) {
            for convo in convos {
                context.delete(convo)
            }
        }
        try? context.save()
    }
}
