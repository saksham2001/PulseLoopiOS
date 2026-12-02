import Foundation

/// USD-per-1M-token rates for one model. `cachedInputPer1M` is the (cheaper)
/// prompt-cache-hit rate; `nil` means the model isn't cache-priced, so cached
/// input bills at the normal input rate.
struct CoachModelPrice: Equatable {
    let inputPer1M: Double
    let cachedInputPer1M: Double?
    let outputPer1M: Double
}

/// Estimates a turn's USD cost from token usage when the provider doesn't bill it
/// back (only OpenRouter reports exact cost). Keys are the provider model strings
/// from the `CoachSettings` enums; lookup is normalized (lowercase, strip the
/// OpenRouter `:online` web-search suffix), tries an exact match first, then the
/// longest matching key prefix, so a Custom slug like `openai/gpt-5.5-preview`
/// still prices off `openai/gpt-5.5`.
///
/// On-device / offline models are free ($0). An unknown free-form model returns
/// `nil` so the UI can show "cost unavailable" rather than a wrong number.
enum CoachPricingCatalog {
    /// Normalized-key → published list price, standard (non-batch) tier, as of
    /// December 2026. Sources: platform OpenAI/Google/DeepSeek/MiniMax pricing pages,
    /// platform.claude.com pricing docs, and openrouter.ai model pages. Estimates
    /// only — OpenRouter's API-reported exact cost always takes precedence. Models
    /// that dropped out of the pickers keep their entry so a stored or Custom
    /// choice still prices.
    private static let table: [String: CoachModelPrice] = [
        // OpenAI (native) — CoachModel enum. GPT-6 bills the whole request at 2x
        // input / 1.5x output above 272k input tokens.
        "gpt-6-luna": CoachModelPrice(inputPer1M: 0.10, cachedInputPer1M: 0.01, outputPer1M: 0.50),
        "gpt-6.1-terra": CoachModelPrice(inputPer1M: 1.00, cachedInputPer1M: 0.05, outputPer1M: 5.00),
        "gpt-6.2-sol": CoachModelPrice(inputPer1M: 2.00, cachedInputPer1M: 0.10, outputPer1M: 10.00),
        "gpt-6.2-astra": CoachModelPrice(inputPer1M: 8.00, cachedInputPer1M: 0.40, outputPer1M: 40.00),
        "gpt-6.1-sol": CoachModelPrice(inputPer1M: 2.00, cachedInputPer1M: 0.10, outputPer1M: 10.00),
        "gpt-6-astra": CoachModelPrice(inputPer1M: 10.00, cachedInputPer1M: 1.00, outputPer1M: 50.00),
        "gpt-5.4-mini": CoachModelPrice(inputPer1M: 0.75, cachedInputPer1M: 0.075, outputPer1M: 4.50),
        "gpt-5.4": CoachModelPrice(inputPer1M: 2.50, cachedInputPer1M: 0.25, outputPer1M: 15.00),
        "gpt-5.5": CoachModelPrice(inputPer1M: 5.00, cachedInputPer1M: 0.50, outputPer1M: 30.00),
        // Gemini (native) — GeminiModel enum. gemini-2.0-flash was shut down
        // June 1 2026 and has no published price; it intentionally has no entry
        // so the UI reports "cost unavailable". Google doubles 3.8 Flash's rates
        // on Jan 1 2027.
        "gemini-3.8-flash": CoachModelPrice(inputPer1M: 0.75, cachedInputPer1M: 0.075, outputPer1M: 3.75),
        "gemini-3.5-flash-lite": CoachModelPrice(inputPer1M: 0.30, cachedInputPer1M: 0.03, outputPer1M: 2.50),
        "gemini-4-argon": CoachModelPrice(inputPer1M: 4.00, cachedInputPer1M: 0.20, outputPer1M: 20.00),
        "gemini-4-hydrogen": CoachModelPrice(inputPer1M: 1.50, cachedInputPer1M: 0.075, outputPer1M: 7.50),
        "gemini-4-neon": CoachModelPrice(inputPer1M: 3.00, cachedInputPer1M: 0.15, outputPer1M: 15.00),
        "gemini-4-carbon": CoachModelPrice(inputPer1M: 4.00, cachedInputPer1M: 0.20, outputPer1M: 20.00),
        "gemini-2.5-flash": CoachModelPrice(inputPer1M: 0.30, cachedInputPer1M: 0.03, outputPer1M: 2.50),
        "gemini-2.5-pro": CoachModelPrice(inputPer1M: 1.25, cachedInputPer1M: 0.125, outputPer1M: 10.00), // ≤200k-token tier; >200k bills 2x
        // OpenRouter — OpenRouterModel enum (vendor/model slugs). List prices
        // match the vendors'; cached rates use the vendor cache-read price.
        "anthropic/claude-sonnet-5.5": CoachModelPrice(inputPer1M: 2.00, cachedInputPer1M: 0.10, outputPer1M: 10.00),
        "anthropic/claude-opus-5.5": CoachModelPrice(inputPer1M: 4.00, cachedInputPer1M: 0.20, outputPer1M: 20.00),
        "anthropic/claude-haiku-5.5": CoachModelPrice(inputPer1M: 0.10, cachedInputPer1M: 0.01, outputPer1M: 0.50), // ≤100k-token tier
        "anthropic/claude-fable-5.2": CoachModelPrice(inputPer1M: 8.00, cachedInputPer1M: 0.20, outputPer1M: 40.00),
        "openai/gpt-6.2-astra": CoachModelPrice(inputPer1M: 8.00, cachedInputPer1M: 0.40, outputPer1M: 40.00),
        "openai/gpt-6.2-sol": CoachModelPrice(inputPer1M: 2.00, cachedInputPer1M: 0.10, outputPer1M: 10.00),
        "openai/gpt-6.1-sol": CoachModelPrice(inputPer1M: 2.00, cachedInputPer1M: 0.10, outputPer1M: 10.00),
        "openai/gpt-6-luna": CoachModelPrice(inputPer1M: 0.10, cachedInputPer1M: 0.01, outputPer1M: 0.50),
        "google/gemini-4-argon": CoachModelPrice(inputPer1M: 4.00, cachedInputPer1M: 0.20, outputPer1M: 20.00),
        "google/gemini-4-neon": CoachModelPrice(inputPer1M: 3.00, cachedInputPer1M: 0.15, outputPer1M: 15.00),
        "google/gemini-3.8-flash": CoachModelPrice(inputPer1M: 0.825, cachedInputPer1M: 0.0825, outputPer1M: 4.125),
        "google/gemini-3.5-flash-lite": CoachModelPrice(inputPer1M: 0.30, cachedInputPer1M: 0.03, outputPer1M: 2.50),
        "deepseek/deepseek-v4.1-flash-1017": CoachModelPrice(inputPer1M: 0.02, cachedInputPer1M: 0.001, outputPer1M: 0.20),
        "deepseek/deepseek-v4.1-flash": CoachModelPrice(inputPer1M: 0.051, cachedInputPer1M: 0.018, outputPer1M: 0.567),
        "anthropic/claude-sonnet-4.6": CoachModelPrice(inputPer1M: 3.00, cachedInputPer1M: 0.30, outputPer1M: 15.00),
        "anthropic/claude-opus-4.7": CoachModelPrice(inputPer1M: 5.00, cachedInputPer1M: 0.50, outputPer1M: 25.00),
        "openai/gpt-5.5": CoachModelPrice(inputPer1M: 5.00, cachedInputPer1M: 0.50, outputPer1M: 30.00),
        "openai/gpt-5.4-mini": CoachModelPrice(inputPer1M: 0.75, cachedInputPer1M: 0.075, outputPer1M: 4.50),
        "google/gemini-2.5-flash": CoachModelPrice(inputPer1M: 0.30, cachedInputPer1M: 0.03, outputPer1M: 2.50),
        "google/gemini-2.5-pro": CoachModelPrice(inputPer1M: 1.25, cachedInputPer1M: 0.125, outputPer1M: 10.00),
        "deepseek/deepseek-v4-flash": CoachModelPrice(inputPer1M: 0.09, cachedInputPer1M: nil, outputPer1M: 0.18), // OpenRouter routes below DeepSeek's direct $0.14/$0.28
        // MiniMax — MiniMaxModel enum. M2-era rates are kept for historical usage.
        "minimax-m3.1-flash": CoachModelPrice(inputPer1M: 0.15, cachedInputPer1M: 0.015, outputPer1M: 0.60),
        "minimax-m3": CoachModelPrice(inputPer1M: 0.30, cachedInputPer1M: 0.06, outputPer1M: 1.20), // ≤512k-token tier; >512k bills 2x
        "minimax-m2.7": CoachModelPrice(inputPer1M: 0.30, cachedInputPer1M: 0.06, outputPer1M: 1.20),
        "minimax-m2.7-highspeed": CoachModelPrice(inputPer1M: 0.60, cachedInputPer1M: 0.06, outputPer1M: 2.40),
        "minimax-m2.5": CoachModelPrice(inputPer1M: 0.30, cachedInputPer1M: 0.03, outputPer1M: 1.20),
        "minimax-m2.5-highspeed": CoachModelPrice(inputPer1M: 0.60, cachedInputPer1M: 0.03, outputPer1M: 2.40),
        "minimax-m2.1": CoachModelPrice(inputPer1M: 0.30, cachedInputPer1M: 0.03, outputPer1M: 1.20),
        "minimax-m2.1-highspeed": CoachModelPrice(inputPer1M: 0.60, cachedInputPer1M: 0.03, outputPer1M: 2.40),
        "minimax-m2": CoachModelPrice(inputPer1M: 0.30, cachedInputPer1M: 0.03, outputPer1M: 1.20),
    ]

    /// The `effectiveModel` strings that always cost $0 (local / scripted).
    private static let freeModels: Set<String> = ["apple-on-device", "offline-stub"]

    /// The estimated USD cost of `usage` for `model`. Returns 0 for on-device /
    /// offline models, `nil` for an unrecognized model, else the priced estimate.
    static func cost(model: String, usage: CoachTokenUsage) -> Double? {
        guard let price = price(for: model) else { return nil }
        let cachedRate = price.cachedInputPer1M ?? price.inputPer1M
        let uncachedInput = max(0, usage.inputTokens - usage.cachedInputTokens)
        let dollars = (Double(uncachedInput) * price.inputPer1M
            + Double(usage.cachedInputTokens) * cachedRate
            + Double(usage.outputTokens) * price.outputPer1M) / 1_000_000
        return dollars
    }

    /// Resolves a model string to its price. Free models resolve to an all-zero
    /// price; unknown models return `nil`.
    static func price(for model: String) -> CoachModelPrice? {
        let key = normalize(model)
        if freeModels.contains(key) { return CoachModelPrice(inputPer1M: 0, cachedInputPer1M: 0, outputPer1M: 0) }
        if let exact = table[key] { return exact }
        // Longest-prefix fallback: a Custom slug like `openai/gpt-5.5-preview`
        // prices off the longest catalog key that it starts with.
        return table
            .filter { key.hasPrefix($0.key) }
            .max(by: { $0.key.count < $1.key.count })?
            .value
    }

    /// Lowercases and strips the OpenRouter `:online` web-search suffix so both the
    /// web-search and plain variants of a slug price the same.
    private static func normalize(_ model: String) -> String {
        var key = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if key.hasSuffix(":online") { key.removeLast(":online".count) }
        return key
    }
}
