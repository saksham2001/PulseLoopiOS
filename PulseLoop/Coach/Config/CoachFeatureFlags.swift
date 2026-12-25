import Foundation

/// Resolves "can the real coach run, and which tool classes are allowed" from
/// the user's settings plus whether a key is actually present. Mirrors the web
/// app's `settings.coach_enabled` gate, extended with per-class tool toggles.
struct CoachFeatureFlags {
    let settings: CoachSettings
    let hasAPIKey: Bool
    /// Snapshot of the nutrition feature's prefs, bridged in so tool/context gating
    /// composes with the coach gates. Defaulted so existing construction sites and
    /// tests keep compiling (default = feature off).
    var nutritionPrefs: NutritionPrefs = .default

    /// User-facing master switch — when off, the coach tab, summaries and
    /// notifications are all hidden. This is the gate the UI checks; the
    /// `coachEnabled` flag below additionally factors in provider/key state.
    var masterEnabled: Bool { settings.coachMasterEnabled }

    /// True when the real (LLM-backed) coach should run. Otherwise the
    /// orchestrator falls back to a deterministic scripted response.
    var coachEnabled: Bool {
        guard settings.coachMasterEnabled else { return false }
        switch settings.providerMode {
        case .offlineStub:
            return false
        case .appleOnDevice:
            // On-device only — ready when the local model is usable on this
            // device. Otherwise the coach degrades to scripted and on-device
            // failures surface as an error in chat.
            return AppleOnDeviceAvailability.current.isAvailable
        case .userOpenAIKey, .userGeminiKey, .userOpenRouterKey, .userMiniMaxKey:
            return hasAPIKey
        case .localOpenAICompat:
            // `hasAPIKey` carries the local provider's readiness sentinel, which is a *usable base
            // URL* rather than a key — the key is optional on every engine in scope.
            return hasAPIKey
        case .backendProxy:
            return false  // not implemented in v1
        }
    }

    var webSearchEnabled: Bool { settings.enableWebSearch }
    var writeToolsEnabled: Bool { settings.enableWriteTools }
    var liveMeasurementsEnabled: Bool { settings.enableLiveMeasurements }
    var imageInputEnabled: Bool { settings.enableImageInput }

    /// Nutrition data may reach the coach (context packet + read tools): the feature is on
    /// AND the user shares it with the coach.
    var nutritionContextEnabled: Bool { nutritionPrefs.masterEnabled && nutritionPrefs.shareWithCoach }
    /// The coach may log/edit meals: nutrition context is shared AND write tools are on.
    var nutritionWriteEnabled: Bool { nutritionContextEnabled && writeToolsEnabled }

    var maxToolCalls: Int { max(1, settings.maxToolCalls) }
    var maxRounds: Int { max(1, settings.maxRounds) }
    var model: String { settings.model }

    /// The model string actually sent for the active provider — the single place
    /// that resolves the per-provider naming (OpenRouter/MiniMax read their own
    /// slug fields; on-device has no external model name). Used to label and price
    /// a turn's usage. Mirrors `CoachClientResolver`'s per-provider `model` choice.
    var effectiveModel: String {
        switch settings.providerMode {
        case .appleOnDevice: return "apple-on-device"
        case .offlineStub: return "offline-stub"
        case .userOpenRouterKey: return settings.openRouterModel
        case .userMiniMaxKey: return settings.minimaxModel
        // Blank is legitimate: llama.cpp ignores the field unless started with --alias. Label it
        // rather than leave the usage row empty.
        case .localOpenAICompat:
            return settings.resolvedLocalModel.isEmpty ? "local-model" : settings.resolvedLocalModel
        case .userOpenAIKey, .userGeminiKey, .backendProxy: return settings.model
        }
    }

    /// One-line status for the Settings UI.
    var statusLine: String {
        if !settings.coachMasterEnabled { return String(localized: "Off — turn on AI Coach to enable.") }
        switch settings.providerMode {
        case .offlineStub:
            return String(localized: "Offline — scripted replies only.")
        case .appleOnDevice:
            return AppleOnDeviceAvailability.current.statusMessage
        case .userOpenAIKey:
            return hasAPIKey
                ? String(localized: "Ready · \(settings.model)")
                : String(localized: "Add an OpenAI key to enable.")
        case .userGeminiKey:
            return hasAPIKey
                ? String(localized: "Ready · \(settings.model)")
                : String(localized: "Add a Gemini key to enable.")
        case .userOpenRouterKey:
            return hasAPIKey
                ? String(localized: "Ready · \(settings.openRouterModel)")
                : String(localized: "Add an OpenRouter key to enable.")
        case .userMiniMaxKey:
            return hasAPIKey
                ? String(localized: "Ready · \(settings.minimaxModel)")
                : String(localized: "Add a MiniMax key to enable.")
        case .localOpenAICompat:
            guard hasAPIKey else { return String(localized: "Add your server's address to enable.") }
            let model = settings.resolvedLocalModel
            return model.isEmpty ? String(localized: "Ready · self-hosted") : String(localized: "Ready · \(model)")
        case .backendProxy:
            return String(localized: "Backend proxy not available yet.")
        }
    }
}
