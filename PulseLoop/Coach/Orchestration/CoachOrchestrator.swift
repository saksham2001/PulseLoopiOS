import Foundation

/// The coach agent loop: context → model → tools → structured final. Ports
/// `_run_openai` from the web orchestrator, with the same caps, per-tool
/// arg-retry guard, JSON repair, and graceful fallbacks. Runs on the main actor
/// (tools read SwiftData); the network awaits hop off-main inside the client.
@MainActor
struct CoachOrchestrator {
    let client: ResponsesClient
    let registry: ToolRegistry
    let flags: CoachFeatureFlags
    let toolContext: ToolExecutionContext

    private let maxFinalAttempts = 3
    private let maxToolArgRetries = 2

    struct TurnResult {
        let assistant: CoachResponse
        let trace: [CoachToolCallTrace]
        var pendingActions: [PendingAction] = []
        /// Activity sessions created/edited during this turn (immediate writes).
        /// Drives the in-chat workout card.
        var loggedActivityIds: [UUID] = []
        /// Meal entries created/edited during this turn. Drives the in-chat meal card.
        var loggedMealIds: [UUID] = []
        /// Summed token usage across every model call in the turn (initial send +
        /// tool-loop rounds + JSON-repair sends). `nil` when no call reported usage
        /// (e.g. Apple on-device) or the turn never reached the client.
        var usage: CoachTokenUsage? = nil
        /// Set when the turn failed; surfaced as a red error bubble instead of the
        /// `assistant` fallback. `nil` on success.
        var error: CoachTurnError? = nil
    }

    /// Reference accumulator so a single instance sums usage across every `send`
    /// in a turn regardless of which code path (initial / tool-loop / repair) made
    /// the call. `nil` stays `nil` until at least one call reports usage.
    private final class UsageTally {
        var total: CoachTokenUsage?
        func add(_ usage: CoachTokenUsage?) {
            guard let usage else { return }
            if total == nil { total = usage } else { total?.add(usage) }
        }
    }

    struct PriorMessage { let role: String; let text: String; var images: [CoachImagePayload] = [] }

    /// Substituted as the user prompt when an image is sent with no text, so the
    /// schema/tool loop still has a non-empty user turn to anchor on.
    private static let imageOnlyPrompt = "Please look at the attached image."

    func runTurn(
        userText: String,
        packet: CoachContextPacket,
        recentMessages: [PriorMessage],
        userImages: [CoachImagePayload] = [],
        onTrace: @escaping (CoachTraceEvent) -> Void = { _ in }
    ) async -> TurnResult {
        guard flags.coachEnabled else {
            return TurnResult(assistant: CoachFallbacks.scripted(packet: packet), trace: [])
        }
        do {
            return try await runOpenAI(userText: userText, packet: packet, recentMessages: recentMessages, userImages: userImages, onTrace: onTrace)
        } catch {
            onTrace(CoachTraceEvent(label: "Something went wrong", status: .failedTool))
            return TurnResult(assistant: CoachFallbacks.fallback(), trace: [], error: CoachTurnError(error))
        }
    }

    private func runOpenAI(
        userText: String,
        packet: CoachContextPacket,
        recentMessages: [PriorMessage],
        userImages: [CoachImagePayload],
        onTrace: @escaping (CoachTraceEvent) -> Void
    ) async throws -> TurnResult {
        let toolSpecs = registry.toolSpecs
        let textFormat = CoachResponseSchema.textFormat
        let tally = UsageTally()

        // Initial input: system + developer + recent turns + the new user message.
        // Images only ever ride on user turns (system/developer/assistant stay text).
        let budget = flags.contextBudget
        let toolsAvailable = !toolSpecs.isEmpty
        let systemPrompt = budget == .compact || !toolsAvailable
            ? CoachPromptBuilder.systemPromptCompact : CoachPromptBuilder.systemPrompt
        var input: [[String: Any]] = [
            OpenAIRequestBuilder.message(role: "system", content: systemPrompt),
            OpenAIRequestBuilder.message(role: "developer", content: CoachPromptBuilder.developerMessage(
                packet: packet, budget: budget, toolsAvailable: toolsAvailable)),
        ]
        for m in recentMessages {
            let isUser = m.role == "user"
            input.append(OpenAIRequestBuilder.message(
                role: isUser ? "user" : "assistant",
                content: m.text,
                images: isUser ? m.images : []))
        }
        let userContent = userText.isEmpty && !userImages.isEmpty ? Self.imageOnlyPrompt : userText
        input.append(OpenAIRequestBuilder.message(role: "user", content: userContent, images: userImages))

        onTrace(CoachTraceEvent(label: "Thinking about your question…", status: .thinking))

        var response = try await send(input: input, tools: toolSpecs, textFormat: textFormat, previousResponseId: nil, tally: tally)
        noteWebSearch(response, onTrace: onTrace)

        var trace: [CoachToolCallTrace] = []
        var toolCalls = 0
        var rounds = 0
        var argFailures: [String: Int] = [:]
        var preparedCharts: [CoachChart] = []

        while rounds < flags.maxRounds {
            let functionCalls = response.functionCalls
            if functionCalls.isEmpty { break }

            var outputs: [[String: Any]] = []
            for fc in functionCalls {
                if toolCalls >= flags.maxToolCalls {
                    outputs.append(OpenAIRequestBuilder.functionCallOutput(
                        callID: fc.callID, output: "{\"error\":\"tool-call budget exceeded\"}"))
                    continue
                }
                if (argFailures[fc.name] ?? 0) > maxToolArgRetries {
                    outputs.append(OpenAIRequestBuilder.functionCallOutput(
                        callID: fc.callID, output: "{\"error\":\"stop calling \(fc.name); arguments kept failing\"}"))
                    continue
                }
                toolCalls += 1
                let label = registry.tool(named: fc.name)?.publicLabel ?? "Working"
                onTrace(CoachTraceEvent(label: label, status: .runningTool, toolName: fc.name))

                let startedAt = Date()
                let result = await ToolCallExecutor.execute(fc, registry: registry, context: toolContext)
                let finishedAt = Date()
                if fc.name == "prepare_chart",
                   !result.isError,
                   let prepared = try? JSONDecoder().decode(
                       ChartTools.PreparedChart.self, from: Data(result.jsonString.utf8)
                   ), !prepared.chart.data.isEmpty {
                    preparedCharts.append(prepared.chart)
                }

                if result.isError, result.jsonString.contains("invalid arguments") {
                    argFailures[fc.name, default: 0] += 1
                }
                onTrace(CoachTraceEvent(
                    label: label, status: result.isError ? .failedTool : .completedTool, toolName: fc.name))
                trace.append(CoachToolCallTrace(
                    toolName: fc.name, label: label,
                    status: result.isError ? "error" : "success",
                    argsRedacted: ToolCallExecutor.redactArgs(fc.arguments),
                    resultSummary: result.summary,
                    startedAt: startedAt, finishedAt: finishedAt))
                outputs.append(OpenAIRequestBuilder.functionCallOutput(callID: fc.callID, output: result.jsonString))
            }

            rounds += 1
            onTrace(CoachTraceEvent(label: "Putting it together…", status: .writingAnswer))
            do {
                response = try await send(
                    input: outputs, tools: toolSpecs, textFormat: textFormat,
                    previousResponseId: response.id, tally: tally)
            } catch {
                // Tool execution already happened locally. Preserve its trace (and any ids it
                // wrote) when the follow-up model request times out or loses its connection;
                // otherwise the error bubble hides the only evidence of what failed or succeeded.
                onTrace(CoachTraceEvent(label: "Couldn't finish the answer", status: .failedTool))
                return failedTurn(error, trace: trace, tally: tally)
            }
            noteWebSearch(response, onTrace: onTrace)
        }

        do {
            var assistant = try await parseFinal(response, textFormat: textFormat, tally: tally)
            if let chart = assistant.chart, !preparedCharts.contains(chart) {
                assistant.chart = nil
            }
            if assistant.responseType == .insightWithChart, assistant.chart == nil {
                assistant.responseType = .insight
                if assistant.dataQualityNote == nil {
                    assistant.dataQualityNote = "I couldn’t display a chart for this reply."
                }
            }
            onTrace(CoachTraceEvent(label: "", status: .done))
            return TurnResult(
                assistant: assistant, trace: trace, pendingActions: toolContext.pendingActions,
                loggedActivityIds: toolContext.loggedActivityIds,
                loggedMealIds: toolContext.loggedMealIds, usage: tally.total)
        } catch let parseError as ParseExhausted {
            // The model never produced valid coach_response JSON. Surface it as an
            // error bubble, but keep the trace from the tools that did run.
            onTrace(CoachTraceEvent(label: "Couldn't format the answer", status: .failedTool))
            return TurnResult(
                assistant: CoachFallbacks.fallback(), trace: trace, usage: tally.total,
                error: CoachTurnError(code: "Bad response", reason: parseError.reason))
        } catch {
            // A schema-repair request can fail after one or more tools already ran. Keep those
            // calls attached to the resulting error message just like a parse exhaustion does.
            onTrace(CoachTraceEvent(label: "Couldn't finish the answer", status: .failedTool))
            return failedTurn(error, trace: trace, tally: tally)
        }
    }

    private func failedTurn(
        _ error: Error, trace: [CoachToolCallTrace], tally: UsageTally
    ) -> TurnResult {
        TurnResult(
            assistant: CoachFallbacks.fallback(), trace: trace,
            pendingActions: toolContext.pendingActions,
            loggedActivityIds: toolContext.loggedActivityIds,
            loggedMealIds: toolContext.loggedMealIds,
            usage: tally.total, error: CoachTurnError(error))
    }

    /// Thrown by `parseFinal` when the model never returns valid coach_response
    /// JSON after the repair attempts.
    private struct ParseExhausted: Error { let reason: String }

    // MARK: - Final parse + repair

    private func parseFinal(_ response: OpenAIResponse, textFormat: [String: Any], tally: UsageTally) async throws -> CoachResponse {
        var current = response
        var attempts = 1
        while true {
            if let parsed = CoachResponseParser.parse(current.outputText) { return parsed }
            attempts += 1
            if attempts > maxFinalAttempts {
                let full = current.outputText.trimmingCharacters(in: .whitespacesAndNewlines)
                let snippet = full.count > 400 ? full.prefix(400) + "…" : full
                throw ParseExhausted(reason: "The model didn't return a valid structured answer after \(maxFinalAttempts) attempts."
                    + (snippet.isEmpty ? "" : " It replied: “\(snippet)”"))
            }
            let repair = OpenAIRequestBuilder.message(
                role: "user",
                content: "Your previous output did not match the required coach_response JSON schema. Return only valid JSON for that schema now.")
            current = try await send(input: [repair], tools: [], textFormat: textFormat, previousResponseId: current.id, tally: tally)
        }
    }

    // MARK: - Helpers

    private func send(
        input: [[String: Any]], tools: [[String: Any]], textFormat: [String: Any], previousResponseId: String?, tally: UsageTally
    ) async throws -> OpenAIResponse {
        let body = try OpenAIRequestBuilder.data(
            model: flags.model, input: input, tools: tools, textFormat: textFormat,
            previousResponseId: previousResponseId, reasoningEffort: flags.settings.resolvedReasoningEffort)
        let response = try await client.send(requestBody: body)
        tally.add(response.usage)
        return response
    }

    private func noteWebSearch(_ response: OpenAIResponse, onTrace: (CoachTraceEvent) -> Void) {
        if !response.webSearchCallIDs.isEmpty {
            onTrace(CoachTraceEvent(label: "Searching reliable sources", status: .completedTool, toolName: "web_search"))
        }
    }
}
