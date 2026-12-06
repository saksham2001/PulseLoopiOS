import Foundation
import os
import Security

/// Network transport used to reach the MQTT broker.
nonisolated enum MqttTransport: String, Codable, CaseIterable, Sendable {
    case tcp
    case websocket

    var label: String {
        switch self {
        case .tcp: return "TCP"
        case .websocket: return "WebSocket"
        }
    }

    func defaultPort(useTls: Bool) -> Int {
        switch self {
        case .tcp: return useTls ? 8883 : 1883
        case .websocket: return useTls ? 8084 : 8083
        }
    }
}

/// Serializable MQTT integration preferences for PulseLoop.
nonisolated struct MqttPrefs: Codable, Equatable, Sendable {
    var enabled: Bool = false
    var host: String = ""
    var port: Int = 1883
    var useTls: Bool = false
    var transport: MqttTransport = .tcp
    var wsPath: String = "/mqtt"
    var username: String = ""
    var discoveryPrefix: String = "homeassistant"
    var baseTopic: String = "pulseloop"
    var deviceNameOverride: String = ""
    var syncIntervalMinutes: Int = 30
    var liveStreamingEnabled: Bool = true
    var lastPublishAt: Date? = nil
    var lastPublishSummary: String? = nil
    var lastError: String? = nil
    var discoveredSensorKeys: Set<String> = []
    var lastDiscoveredDeviceSlug: String? = nil

    var normalizedDiscoveryPrefix: String {
        let trimmed = discoveryPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? "homeassistant" : trimmed
    }

    var normalizedBaseTopic: String {
        let trimmed = baseTopic.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? "pulseloop" : trimmed
    }

    var normalizedWsPath: String {
        Self.normalizeWsPath(wsPath)
    }

    var isConfigured: Bool {
        enabled && !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (1...65535).contains(port)
    }

    var effectiveSyncIntervalMinutes: Int {
        min(720, max(15, syncIntervalMinutes))
    }

    static func normalizeWsPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "/mqtt" }
        return trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
    }
}

/// Abstraction over broker password storage so unit tests can substitute an in-memory store.
nonisolated protocol MqttPasswordStoring: Sendable {
    func read() -> String
    func save(_ password: String)
}

/// Stores the MQTT broker password as a generic-password item in the iOS Keychain.
/// Never writes passwords to UserDefaults.
nonisolated struct MqttKeychainPasswordStore: MqttPasswordStoring {
    private static let logger = Logger(subsystem: "com.pulseloop", category: "MqttKeychain")
    private let service: String
    private let account: String

    init(service: String = "com.pulseloop.mqtt", account: String = "broker_password") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read() -> String {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8)
        else { return "" }
        return text
    }

    func save(_ password: String) {
        if password.isEmpty {
            let status = SecItemDelete(baseQuery as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                Self.logger.warning("Keychain delete failed with OSStatus \(status)")
            }
            return
        }
        guard let data = password.data(using: .utf8) else { return }
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus == errSecItemNotFound {
            var insert = baseQuery
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(insert as CFDictionary, nil)
            if addStatus != errSecSuccess {
                Self.logger.warning("Keychain add failed with OSStatus \(addStatus)")
            }
            return
        }
        Self.logger.warning("Keychain update failed with OSStatus \(updateStatus)")
    }
}

/// Persists `MqttPrefs` in UserDefaults and the broker password in Keychain.
@MainActor
@Observable
final class MqttPrefsStore {
    // Skip the actor-isolated deinit hop, which crashes on older simulator runtimes.
    nonisolated deinit {}

    static let shared = MqttPrefsStore()

    nonisolated static let prefsKey = "pulseloop.mqtt.v1"

    private let defaults: UserDefaults
    private let passwordStore: MqttPasswordStoring
    private(set) var prefs: MqttPrefs

    init(
        defaults: UserDefaults = .standard,
        passwordStore: MqttPasswordStoring = MqttKeychainPasswordStore()
    ) {
        self.defaults = defaults
        self.passwordStore = passwordStore
        self.prefs = Self.load(from: defaults)
    }

    @discardableResult
    func update(_ transform: (inout MqttPrefs) -> Void) -> MqttPrefs {
        var next = prefs
        transform(&next)
        prefs = next
        save(next)
        return next
    }

    func reload() -> MqttPrefs {
        let loaded = Self.load(from: defaults)
        prefs = loaded
        return loaded
    }

    func getPassword() -> String {
        passwordStore.read()
    }

    func setPassword(_ password: String) {
        passwordStore.save(password)
    }

    func hasPassword() -> Bool {
        !passwordStore.read().isEmpty
    }

    private func save(_ value: MqttPrefs) {
        guard let data = try? Self.encoder.encode(value) else { return }
        defaults.set(data, forKey: Self.prefsKey)
    }

    private static func load(from defaults: UserDefaults) -> MqttPrefs {
        guard let data = defaults.data(forKey: prefsKey),
              let decoded = try? decoder.decode(MqttPrefs.self, from: data)
        else { return MqttPrefs() }
        return decoded
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
}
