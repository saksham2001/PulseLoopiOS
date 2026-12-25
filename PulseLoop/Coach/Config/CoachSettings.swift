import Foundation

/// Where the coach's "brain" runs. v1 ships `offlineStub` + `userOpenAIKey`;
/// `backendProxy` is reserved for a future public build (iOS → server → OpenAI)
/// and is treated as disabled until implemented.
enum CoachProviderMode: String, Codable, CaseIterable, Identifiable {
    case offlineStub
    case appleOnDevice
    case userOpenAIKey
    case userGeminiKey
    case userOpenRouterKey
    case userMiniMaxKey
    /// Any OpenAI-Chat-Completions-compatible server the user runs themselves: Ollama, llama.cpp,
    /// vLLM, SGLang, LM Studio. Declared after the keyed providers so inserting it doesn't disturb
    /// anyone's stored `rawValue`.
    case localOpenAICompat
    case backendProxy

    var id: String { rawValue }

    var label: String {
        switch self {
        case .offlineStub: return String(localized: "Offline")
        case .appleOnDevice: return String(localized: "On-device (Apple)")
        case .userOpenAIKey: return "OpenAI"
        case .userGeminiKey: return "Gemini"
        case .userOpenRouterKey: return "OpenRouter"
        case .userMiniMaxKey: return "MiniMax"
        case .localOpenAICompat: return String(localized: "Local / self-hosted")
        case .backendProxy: return String(localized: "Backend proxy")
        }
    }
}

/// How hard to constrain a local model's output shape — see `docs/local-llm-coach.md` §5.
///
/// `.off` is the default because it's the only mode implemented by every backend: the coach's
/// shape is carried by `CoachResponseSchema.promptInstruction` in the system message, with the
/// orchestrator's JSON-repair loop as the backstop. The other two are opt-in because the support
/// matrix is genuinely uneven — LM Studio implements `json_schema` but not `json_object`, and some
/// llama.cpp builds error when `json_schema` collides with a server-side `grammar`.
enum LocalStructuredOutput: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case jsonObject
    case jsonSchema

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return String(localized: "Prompt only")
        case .jsonObject: return String(localized: "JSON mode")
        case .jsonSchema: return String(localized: "Strict schema")
        }
    }

    var blurb: String {
        switch self {
        case .off: return String(localized: "Works everywhere (default)")
        case .jsonObject: return String(localized: "response_format: json_object — not on LM Studio")
        case .jsonSchema: return String(localized: "response_format: json_schema — best when supported")
        }
    }
}

/// A `reasoning.effort` level. Which levels a model accepts varies — GPT-6 Sol/Astra
/// reject `none`, DeepSeek has no `medium`, Gemini stops at `high` — and an
/// unsupported level is an HTTP 400 on OpenAI, so each preset lists its own. On
/// Gemini the level is sent as `thinkingConfig.thinkingLevel`.
enum ReasoningEffort: String, CaseIterable, Identifiable {
    case none, minimal, low, medium, high, xhigh, max

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return String(localized: "None")
        case .minimal: return String(localized: "Minimal")
        case .low: return String(localized: "Low")
        case .medium: return String(localized: "Medium")
        case .high: return String(localized: "High")
        case .xhigh: return String(localized: "Extra high")
        case .max: return String(localized: "Max")
        }
    }

    /// Levels every reasoning-capable model accepts — offered for a Custom slug.
    static let common: [ReasoningEffort] = [.low, .medium, .high]
    static let lowToMax: [ReasoningEffort] = [.low, .medium, .high, .xhigh, .max]
}

/// Preset MiniMax model choices surfaced in Settings. MiniMax's catalog is small
/// and fixed (unlike OpenRouter), so these are exact API model names rather than a
/// free-text field. The stored `CoachSettings.model` stays a string.
enum MiniMaxModel: String, CaseIterable, Identifiable {
    case m31Flash = "MiniMax-M3.1-Flash"
    case m3       = "MiniMax-M3"

    var id: String { rawValue }

    var label: String { rawValue }

    var blurb: String {
        switch self {
        case .m31Flash: return String(localized: "Fast & lower cost (default)")
        case .m3:       return String(localized: "Multimodal reasoning & tool use")
        }
    }

    var reasoningEfforts: [ReasoningEffort] {
        self == .m31Flash ? ReasoningEffort.lowToMax : []
    }

    static let `default` = MiniMaxModel.m31Flash
}

/// Preset Gemini model choices surfaced in Settings.
enum GeminiModel: String, CaseIterable, Identifiable {
    case flash38    = "gemini-3.8-flash"
    case flashLite  = "gemini-3.5-flash-lite"
    case argon      = "gemini-4-argon"
    case hydrogen   = "gemini-4-hydrogen"
    case neon       = "gemini-4-neon"
    case carbon     = "gemini-4-carbon"

    var id: String { rawValue }

    var label: String { rawValue }

    var blurb: String {
        switch self {
        case .flash38:   return String(localized: "Fast & capable (default)")
        case .flashLite: return String(localized: "Lowest cost & latency")
        case .argon:     return String(localized: "Deep reasoning")
        case .hydrogen:  return String(localized: "Fast Gemini 4 reasoning")
        case .neon:      return String(localized: "Balanced Gemini 4 reasoning")
        case .carbon:    return String(localized: "Best Gemini 4 reasoning")
        }
    }

    /// Accepted `thinkingConfig.thinkingLevel` values.
    var reasoningEfforts: [ReasoningEffort] {
        switch self {
        case .flashLite: return [.minimal, .low, .medium, .high]
        case .flash38, .argon, .carbon: return [.low, .medium, .high]
        case .hydrogen, .neon: return [.low, .medium, .high, .xhigh]
        }
    }

    static let `default` = GeminiModel.flash38
}

/// Preset OpenRouter model slugs surfaced in Settings. OpenRouter routes a
/// `vendor/model` slug to the underlying provider, and its catalog is large and
/// changes often — so the stored `CoachSettings.model` stays a free string and
/// Settings also exposes a "Custom…" text field where the user can type any
/// current slug from openrouter.ai/models. These are just the curated picks.
enum OpenRouterModel: String, CaseIterable, Identifiable {
    case claudeSonnet = "anthropic/claude-sonnet-5.5"
    case claudeOpus   = "anthropic/claude-opus-5.5"
    case claudeHaiku  = "anthropic/claude-haiku-5.5"
    case claudeFable  = "anthropic/claude-fable-5.2"
    case gptAstra     = "openai/gpt-6.2-astra"
    case gptSol       = "openai/gpt-6.2-sol"
    case gptSol61     = "openai/gpt-6.1-sol"
    case gptLuna      = "openai/gpt-6-luna"
    case geminiPro    = "google/gemini-4-argon"
    case geminiFlash  = "google/gemini-3.8-flash"
    case geminiNeon   = "google/gemini-4-neon"
    case geminiLite   = "google/gemini-3.5-flash-lite"
    case deepseek     = "deepseek/deepseek-v4.1-flash-1017"
    case deepseek910  = "deepseek/deepseek-v4.1-flash"

    var id: String { rawValue }

    var label: String { rawValue }

    var blurb: String {
        switch self {
        case .claudeSonnet: return String(localized: "Balanced, great for coaching (default)")
        case .claudeOpus:   return String(localized: "Advanced reasoning")
        case .claudeHaiku:  return String(localized: "Fastest, lowest-cost Claude")
        case .claudeFable:  return String(localized: "Most capable Claude")
        case .gptAstra:     return String(localized: "Best OpenAI reasoning")
        case .gptSol:       return String(localized: "OpenAI balanced flagship")
        case .gptSol61:     return String(localized: "Previous-generation Sol")
        case .gptLuna:      return String(localized: "Lower cost & latency")
        case .geminiPro:    return String(localized: "Deep reasoning")
        case .geminiFlash:  return String(localized: "Fast & capable")
        case .geminiNeon:   return String(localized: "Balanced Gemini 4 reasoning")
        case .geminiLite:   return String(localized: "Lowest-cost Gemini")
        case .deepseek:     return String(localized: "Strong open reasoning, low cost")
        case .deepseek910:  return String(localized: "Previous DeepSeek V4.1 Flash snapshot")
        }
    }

    /// Effort levels the model lists in OpenRouter's `reasoning.supported_efforts`.
    var reasoningEfforts: [ReasoningEffort] {
        switch self {
        case .claudeSonnet, .claudeOpus, .claudeFable, .gptAstra, .gptSol, .gptSol61:
            return ReasoningEffort.lowToMax
        case .claudeHaiku, .gptLuna:   return [.none] + ReasoningEffort.lowToMax
        case .geminiPro, .geminiFlash: return [.low, .medium, .high]
        case .geminiNeon:              return [.low, .medium, .high, .xhigh]
        case .geminiLite:              return [.minimal, .low, .medium, .high]
        case .deepseek, .deepseek910:  return [.none, .low, .high, .max]
        }
    }

    /// Sensible default when switching to OpenRouter (strong instruction-following
    /// and structured-output support via OpenRouter).
    static let `default` = OpenRouterModel.claudeSonnet
}

/// Preset OpenAI model choices. The stored `CoachSettings.model` is a free
/// string (so a new model can be typed/served without a code change); these are
/// just the curated picks surfaced in Settings.
enum CoachModel: String, CaseIterable, Identifiable {
    case luna = "gpt-6-luna"
    case terra = "gpt-6.1-terra"
    case sol = "gpt-6.2-sol"
    case astra = "gpt-6.2-astra"
    case sol61 = "gpt-6.1-sol"
    case astra60 = "gpt-6-astra"

    var id: String { rawValue }

    var label: String { rawValue }

    var blurb: String {
        switch self {
        case .luna: return String(localized: "Lower cost & latency")
        case .terra: return String(localized: "Efficient reasoning")
        case .sol: return String(localized: "Balanced (default)")
        case .astra: return String(localized: "Best reasoning")
        case .sol61: return String(localized: "Previous-generation Sol")
        case .astra60: return String(localized: "Previous-generation Astra")
        }
    }

    /// Accepted `reasoning.effort` levels — Sol and Astra reject `none` (HTTP 400).
    var reasoningEfforts: [ReasoningEffort] {
        switch self {
        case .luna, .terra: return [.none] + ReasoningEffort.lowToMax
        case .sol, .astra, .sol61, .astra60: return ReasoningEffort.lowToMax
        }
    }

    static let `default` = CoachModel.sol
}

/// User-tunable coach configuration, persisted as JSON in `UserDefaults`.
struct CoachSettings: Codable, Equatable {
    /// Master switch for all AI Coach features (tab, summaries, notifications).
    /// Off by default — users who only want metrics get a coach-free app.
    var coachMasterEnabled: Bool = false
    /// Default to Apple's on-device foundation model: it needs no API key and runs locally, so the
    /// coach works out of the box for everyone. Users who want a more powerful hosted model can switch
    /// provider and plug in their own key. (Only applies to fresh installs / unset settings; a user's
    /// saved choice is preserved via the tolerant decode below.)
    var providerMode: CoachProviderMode = .appleOnDevice
    /// Fallback model string used when the user switches to a keyed provider; user-configurable
    /// (never hard-coded in the client). Unused while on the Apple on-device model.
    var model: String = CoachModel.default.rawValue
    /// Optional reasoning effort hint (a `ReasoningEffort` raw value). Sent via
    /// `resolvedReasoningEffort`, which drops a level the current model doesn't accept.
    var reasoningEffort: String? = nil
    var enableWebSearch: Bool = false
    /// OpenRouter-only: when true, route only through providers that don't log or
    /// train on prompts (sends `provider.data_collection = "deny"`). Ignored by
    /// the native OpenAI/Gemini clients.
    var orEnablePrivacyRouting: Bool = false
    /// OpenRouter-only: provider selection bias ("price" | "throughput" |
    /// "latency"). nil = OpenRouter's default routing. Ignored by other providers.
    var orProviderSort: String? = nil
    /// Milestone A is read-only: write/action and live-measurement tools stay off
    /// until Milestone B wires confirmation gates.
    var enableWriteTools: Bool = false
    var enableLiveMeasurements: Bool = false
    /// When true, the coach composer shows a camera/photo button so the user can
    /// attach an image to a message (multimodal input). Off by default.
    var enableImageInput: Bool = false
    var maxToolCalls: Int = 8
    var maxRounds: Int = 4
    // Milestone D — automated daily check-in notifications.
    var notificationsEnabled: Bool = false
    var morningHour: Int = 8
    var middayHour: Int = 13
    var eveningHour: Int = 19
    /// Proactive, event-driven anomaly alerts (resting-HR drift, low SpO₂, poor
    /// sleep). On-device only — free/unlimited local inference makes "watch the
    /// stream and speak up when something looks off" practical. Off by default.
    var proactiveAlertsEnabled: Bool = false
    /// Opt-in: share the user's city name + current weather with the coach so it
    /// can ground practical advice (outdoor vs indoor, hydration, rain). City-level
    /// only — never the precise location. Off by default.
    var enableEnvironmentContext: Bool = false
    /// Local-only: base URL of the self-hosted server, as typed (`http://192.168.1.50:11434`).
    /// A URL that `LocalEndpoint.validate` accepts — not the key — is what gates readiness.
    var localBaseURL: String = ""
    /// Local-only: model name the server expects. Free-form; `/v1/models` populates the picker.
    var localModel: String = ""
    /// Local-only: send `tools`. Off for a server started without tool-call support (vLLM without
    /// `--enable-auto-tool-choice` returns HTTP 400) or a model that can't call them.
    var localToolCalling: Bool = true
    /// Local-only: how hard to constrain the output shape. Default off — the only mode every
    /// backend supports.
    var localStructuredOutput: LocalStructuredOutput = .off
    /// Local-only: `max_tokens`; 0 = omit and let the server decide.
    var localMaxTokens: Int = 0
    /// Local-only: read timeout in seconds. Long, because CPU inference is slow.
    var localTimeoutSeconds: Int = LocalOpenAICompatClient.defaultReadTimeoutSeconds

    /// The local base URL with surrounding whitespace gone; blank when unconfigured. There's no
    /// default to fall back to — every engine listens on a different port.
    var resolvedLocalBaseURL: String {
        localBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The local model name. Blank is sent as-is rather than substituted: llama.cpp ignores the
    /// field entirely, so an empty value is legitimate there, and inventing a slug would turn a
    /// working setup into a 404 on the servers that do read it.
    var resolvedLocalModel: String {
        localModel.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The OpenRouter model slug to use. Free-form (the user may type any slug);
    /// falls back to the default only when the stored `model` is blank.
    var openRouterModel: String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? OpenRouterModel.default.rawValue : trimmed
    }

    /// The MiniMax model name to use. Falls back to the default only when the
    /// stored `model` is blank.
    var minimaxModel: String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? MiniMaxModel.default.rawValue : trimmed
    }

    /// The effort levels the selected preset accepts; `nil` when unknown (a Custom
    /// slug, a non-preset stored model) or when the provider takes no effort hint.
    var knownReasoningEfforts: [ReasoningEffort]? {
        switch providerMode {
        case .userOpenAIKey: return CoachModel(rawValue: model)?.reasoningEfforts
        case .userOpenRouterKey:
            let slug = openRouterModel
            let base = slug.hasSuffix(":online") ? String(slug.dropLast(":online".count)) : slug
            return OpenRouterModel(rawValue: base)?.reasoningEfforts
        // Older Gemini models can reject `thinkingLevel`.
        case .userGeminiKey: return GeminiModel(rawValue: model)?.reasoningEfforts ?? []
        case .userMiniMaxKey: return MiniMaxModel(rawValue: minimaxModel)?.reasoningEfforts ?? []
        default: return nil
        }
    }

    /// The levels the Reasoning picker offers: the preset's own list, or the common
    /// subset for a Custom/legacy OpenAI or OpenRouter model. Empty hides the picker.
    var reasoningEffortOptions: [ReasoningEffort] {
        if let known = knownReasoningEfforts { return known }
        switch providerMode {
        case .userOpenAIKey, .userOpenRouterKey: return ReasoningEffort.common
        default: return []
        }
    }

    /// The effort to send: the stored hint, dropped back to the model's default when
    /// the selected preset doesn't accept it (e.g. `none` left over after switching
    /// from Luna to Sol). Unknown models pass the hint through unchanged.
    var resolvedReasoningEffort: String? {
        guard let effort = reasoningEffort, let supported = knownReasoningEfforts else { return reasoningEffort }
        return supported.contains { $0.rawValue == effort } ? effort : nil
    }

    static let `default` = CoachSettings()

    init() {}

    /// Replace only known retired IDs for the saved provider. Stored message IDs
    /// and usage prices are separate from these settings.
    private static func migrateRetiredModel(_ model: String, provider: CoachProviderMode) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        switch provider {
        case .userGeminiKey:
            switch trimmed {
            case "gemini-2.0-flash", "gemini-2.0-flash-001", "gemini-2.5-pro": return GeminiModel.flash38.rawValue
            case "gemini-2.5-flash": return GeminiModel.flashLite.rawValue
            default: return model
            }
        case .userOpenRouterKey:
            switch trimmed {
            case "google/gemini-2.5-pro": return OpenRouterModel.geminiFlash.rawValue
            case "google/gemini-2.5-pro:online": return OpenRouterModel.geminiFlash.rawValue + ":online"
            case "google/gemini-2.5-flash": return OpenRouterModel.geminiLite.rawValue
            case "google/gemini-2.5-flash:online": return OpenRouterModel.geminiLite.rawValue + ":online"
            default: return model
            }
        case .userMiniMaxKey:
            switch trimmed.lowercased() {
            case "minimax-m2", "minimax-m2.1", "minimax-m2.1-highspeed",
                 "minimax-m2.5", "minimax-m2.5-highspeed", "minimax-m2.7", "minimax-m2.7-highspeed":
                return MiniMaxModel.default.rawValue
            default: return model
            }
        default: return model
        }
    }

    /// Tolerant decode: missing keys (older stored settings, new fields) fall back
    /// to defaults instead of failing the whole decode.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CoachSettings.default
        coachMasterEnabled = try c.decodeIfPresent(Bool.self, forKey: .coachMasterEnabled) ?? d.coachMasterEnabled
        providerMode = try c.decodeIfPresent(CoachProviderMode.self, forKey: .providerMode) ?? d.providerMode
        let storedModel = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        model = Self.migrateRetiredModel(storedModel, provider: providerMode)
        reasoningEffort = try c.decodeIfPresent(String.self, forKey: .reasoningEffort)
        enableWebSearch = try c.decodeIfPresent(Bool.self, forKey: .enableWebSearch) ?? d.enableWebSearch
        orEnablePrivacyRouting = try c.decodeIfPresent(Bool.self, forKey: .orEnablePrivacyRouting) ?? d.orEnablePrivacyRouting
        orProviderSort = try c.decodeIfPresent(String.self, forKey: .orProviderSort)
        enableWriteTools = try c.decodeIfPresent(Bool.self, forKey: .enableWriteTools) ?? d.enableWriteTools
        enableLiveMeasurements = try c.decodeIfPresent(Bool.self, forKey: .enableLiveMeasurements) ?? d.enableLiveMeasurements
        enableImageInput = try c.decodeIfPresent(Bool.self, forKey: .enableImageInput) ?? d.enableImageInput
        maxToolCalls = try c.decodeIfPresent(Int.self, forKey: .maxToolCalls) ?? d.maxToolCalls
        maxRounds = try c.decodeIfPresent(Int.self, forKey: .maxRounds) ?? d.maxRounds
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? d.notificationsEnabled
        morningHour = try c.decodeIfPresent(Int.self, forKey: .morningHour) ?? d.morningHour
        middayHour = try c.decodeIfPresent(Int.self, forKey: .middayHour) ?? d.middayHour
        eveningHour = try c.decodeIfPresent(Int.self, forKey: .eveningHour) ?? d.eveningHour
        proactiveAlertsEnabled = try c.decodeIfPresent(Bool.self, forKey: .proactiveAlertsEnabled) ?? d.proactiveAlertsEnabled
        enableEnvironmentContext = try c.decodeIfPresent(Bool.self, forKey: .enableEnvironmentContext) ?? d.enableEnvironmentContext
        localBaseURL = try c.decodeIfPresent(String.self, forKey: .localBaseURL) ?? d.localBaseURL
        localModel = try c.decodeIfPresent(String.self, forKey: .localModel) ?? d.localModel
        localToolCalling = try c.decodeIfPresent(Bool.self, forKey: .localToolCalling) ?? d.localToolCalling
        localStructuredOutput = try c.decodeIfPresent(LocalStructuredOutput.self, forKey: .localStructuredOutput) ?? d.localStructuredOutput
        localMaxTokens = try c.decodeIfPresent(Int.self, forKey: .localMaxTokens) ?? d.localMaxTokens
        localTimeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .localTimeoutSeconds) ?? d.localTimeoutSeconds
    }
}

/// Observable, UserDefaults-backed store for `CoachSettings`. Mutating `settings`
/// persists immediately. A shared instance keeps Settings and the coach in sync.
@MainActor
@Observable
final class CoachSettingsStore {
    static let shared = CoachSettingsStore()

    nonisolated deinit {}   // skip the main-actor isolated-deinit hop (crashes on older sim runtimes)

    private static let storageKey = "pulseloop.coach.settings.v1"
    private let defaults: UserDefaults

    var settings: CoachSettings {
        didSet { persist() }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode(CoachSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = .default
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
