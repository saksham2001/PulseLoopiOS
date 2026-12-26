import SwiftUI
import SwiftData

/// MQTT & Home Assistant Auto-Discovery settings screen.
struct MqttSettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(LiveWorkoutManager.self) private var liveWorkout
    @State private var store = MqttPrefsStore.shared

    @State private var host: String = ""
    @State private var portText: String = "1883"
    @State private var useTls: Bool = false
    @State private var transport: MqttTransport = .tcp
    @State private var wsPath: String = "/mqtt"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var discoveryPrefix: String = "homeassistant"
    @State private var baseTopic: String = "pulseloop"
    @State private var deviceNameOverride: String = ""
    @State private var syncIntervalMinutes: Int = 30
    @State private var liveStreamingEnabled: Bool = true

    @State private var loaded = false
    @State private var isTesting = false
    @State private var isPublishing = false
    @State private var isClearing = false
    @State private var showClearConfirm = false
    @State private var actionFeedback: (message: String, isError: Bool)? = nil

    private static let intervalOptions = [15, 30, 60, 120, 360, 720]

    private var stateTopicPreview: String {
        let draft = buildDraftPrefs()
        if let device = DeviceRepository.current(context: modelContext),
           device.name != "Demo Ring" && device.advertisedName != "Demo Ring" {
            let info = MqttExporter.deviceInfo(from: device)
            let identity = MqttDiscovery.resolveDeviceIdentity(device: info, prefs: draft)
            return MqttDiscovery.stateTopic(baseTopic: draft.normalizedBaseTopic, identity: identity)
        }
        let fallback = deviceNameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = MqttDiscovery.sanitizeSlug(fallback.isEmpty ? "ring" : fallback)
        return "\(draft.normalizedBaseTopic)/\(slug)/state"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                StatusCopy(title: status.title, body: status.body)

                masterGroup
                brokerGroup
                topicsGroup
                syncGroup
                actionsGroup
                dangerGroup
            }
            .padding()
        }
        .background(PulseColors.background)
        .pageChrome("MQTT")
        .onAppear {
            if !loaded {
                loadFromStore()
                loaded = true
            }
        }
        .onDisappear {
            saveForm()
        }
        .confirmationDialog(
            "Clear Retained Topics?",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear Retained Topics", role: .destructive) {
                runClearRetained()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Publishes empty retained payloads to all discovered Home Assistant config and state topics for this ring.")
        }
    }

    // MARK: - Sections

    @ViewBuilder private var masterGroup: some View {
        SettingsGroup(
            footer: String(localized:
                "Publishes your ring's vitals, sleep, steps, and live workout status to an MQTT broker with Home Assistant auto-discovery."
            )
        ) {
            FormToggleRow(title: String(localized: "Enable MQTT"), isOn: Binding(
                get: { store.prefs.enabled },
                set: { enabled in
                    saveForm()
                    store.update { $0.enabled = enabled }
                    if !enabled { MqttSyncPublisher.resetPool() }
                }
            ))
        }
    }

    @ViewBuilder private var brokerGroup: some View {
        SettingsGroup(header: String(localized: "Broker")) {
            FormMenuRow(title: String(localized: "Transport"), value: transport.label) {
                Picker("Transport", selection: Binding(
                    get: { transport },
                    set: { next in
                        let oldDefault = String(transport.defaultPort(useTls: useTls))
                        transport = next
                        if portText.trimmingCharacters(in: .whitespaces) == oldDefault || portText.isEmpty {
                            portText = String(next.defaultPort(useTls: useTls))
                        }
                        saveForm()
                    }
                )) {
                    ForEach(MqttTransport.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }
            }

            textFieldRow(title: String(localized: "Host"), placeholder: "broker.example.com", text: $host, keyboard: .URL)
            textFieldRow(
                title: String(localized: "Port"),
                placeholder: String(transport.defaultPort(useTls: useTls)),
                text: $portText, keyboard: .numberPad
            )

            FormToggleRow(title: String(localized: "Use TLS"), isOn: Binding(
                get: { useTls },
                set: { next in
                    let oldDefault = String(transport.defaultPort(useTls: useTls))
                    useTls = next
                    if portText.trimmingCharacters(in: .whitespaces) == oldDefault || portText.isEmpty {
                        portText = String(transport.defaultPort(useTls: next))
                    }
                    saveForm()
                }
            ))

            if transport == .websocket {
                textFieldRow(title: String(localized: "WebSocket Path"), placeholder: "/mqtt", text: $wsPath, keyboard: .URL)
            }

            textFieldRow(
                title: String(localized: "Username"),
                placeholder: String(localized: "Optional"),
                text: $username, keyboard: .asciiCapable
            )
            secureFieldRow(title: String(localized: "Password"), placeholder: String(localized: "Optional"), text: $password)
        }
    }

    @ViewBuilder private var topicsGroup: some View {
        SettingsGroup(
            header: String(localized: "Home Assistant & Topics"),
            footer: String(localized: "State topic: \(stateTopicPreview)")
        ) {
            textFieldRow(
                title: String(localized: "Discovery Prefix"),
                placeholder: "homeassistant",
                text: $discoveryPrefix, keyboard: .asciiCapable
            )
            textFieldRow(title: String(localized: "Base Topic"), placeholder: "pulseloop", text: $baseTopic, keyboard: .asciiCapable)
            textFieldRow(
                title: String(localized: "Device Name"),
                placeholder: String(localized: "Optional override"),
                text: $deviceNameOverride, keyboard: .default
            )
        }
    }

    @ViewBuilder private var syncGroup: some View {
        SettingsGroup(
            header: String(localized: "Sync & Live Streaming"),
            footer: String(localized:
                "Live streaming keeps a reusable broker session during workouts and syncs, throttled to every 5 seconds."
            )
        ) {
            FormMenuRow(title: String(localized: "Sync Interval"), value: intervalLabel(syncIntervalMinutes)) {
                Picker("Sync Interval", selection: Binding(
                    get: { syncIntervalMinutes },
                    set: { next in
                        syncIntervalMinutes = next
                        saveForm()
                    }
                )) {
                    ForEach(Self.intervalOptions, id: \.self) { mins in
                        Text(intervalLabel(mins)).tag(mins)
                    }
                }
            }

            FormToggleRow(title: String(localized: "Live Streaming"), isOn: Binding(
                get: { liveStreamingEnabled },
                set: { next in
                    liveStreamingEnabled = next
                    saveForm()
                    if !next { MqttSyncPublisher.resetPool() }
                }
            ))
        }
    }

    @ViewBuilder private var actionsGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsGroup {
                actionRow(
                    title: String(localized: "Test Connection"),
                    busy: isTesting,
                    disabled: isTesting || isPublishing || isClearing
                ) {
                    runTestConnection()
                }
                actionRow(
                    title: String(localized: "Publish Now"),
                    busy: isPublishing,
                    disabled: isTesting || isPublishing || isClearing
                ) {
                    runPublishNow()
                }
            }

            if let feedback = actionFeedback {
                Text(feedback.message)
                    .font(.caption)
                    .foregroundStyle(feedback.isError ? PulseColors.danger : PulseColors.success)
                    .padding(.horizontal, 4)
            }
        }
    }

    @ViewBuilder private var dangerGroup: some View {
        SettingsGroup(footer: String(localized: "Removes retained Home Assistant discovery configs and the state topic from the broker.")) {
            Button {
                showClearConfirm = true
            } label: {
                HStack {
                    Text("Clear Retained Topics")
                        .font(PulseFont.body)
                        .foregroundStyle(PulseColors.danger)
                    Spacer()
                    if isClearing {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isTesting || isPublishing || isClearing)
        }
    }

    // MARK: - Row helpers

    @ViewBuilder
    private func textFieldRow(
        title: String,
        placeholder: String,
        text: Binding<String>,
        keyboard: UIKeyboardType
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(PulseFont.body)
                .foregroundStyle(PulseColors.textPrimary)
            Spacer(minLength: 8)
            TextField(placeholder, text: text)
                .font(PulseFont.body)
                .foregroundStyle(PulseColors.textSecondary)
                .multilineTextAlignment(.trailing)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { saveForm() }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
    }

    @ViewBuilder
    private func secureFieldRow(
        title: String,
        placeholder: String,
        text: Binding<String>
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(PulseFont.body)
                .foregroundStyle(PulseColors.textPrimary)
            Spacer(minLength: 8)
            SecureField(placeholder, text: text)
                .font(PulseFont.body)
                .foregroundStyle(PulseColors.textSecondary)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { saveForm() }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
    }

    @ViewBuilder
    private func actionRow(
        title: String,
        busy: Bool,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(PulseFont.body)
                    .foregroundStyle(PulseColors.accent)
                Spacer()
                if busy {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: - Actions & state

    private func loadFromStore() {
        let p = store.prefs
        host = p.host
        portText = String(p.port)
        useTls = p.useTls
        transport = p.transport
        wsPath = p.wsPath
        username = p.username
        password = store.getPassword()
        discoveryPrefix = p.discoveryPrefix
        baseTopic = p.baseTopic
        deviceNameOverride = p.deviceNameOverride
        syncIntervalMinutes = p.effectiveSyncIntervalMinutes
        liveStreamingEnabled = p.liveStreamingEnabled
    }

    private func buildDraftPrefs(from current: MqttPrefs? = nil) -> MqttPrefs {
        var next = current ?? store.prefs
        next.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)), (1...65535).contains(parsed) {
            next.port = parsed
        } else {
            next.port = transport.defaultPort(useTls: useTls)
        }
        next.useTls = useTls
        next.transport = transport
        next.wsPath = MqttPrefs.normalizeWsPath(wsPath)
        next.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        next.discoveryPrefix = discoveryPrefix.trimmingCharacters(in: .whitespacesAndNewlines).ifEmpty("homeassistant")
        next.baseTopic = baseTopic.trimmingCharacters(in: .whitespacesAndNewlines).ifEmpty("pulseloop")
        next.deviceNameOverride = deviceNameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        next.syncIntervalMinutes = min(720, max(15, syncIntervalMinutes))
        next.liveStreamingEnabled = liveStreamingEnabled
        return next
    }

    private func saveForm() {
        guard loaded else { return }
        let prev = store.prefs
        let next = buildDraftPrefs(from: prev)
        let passwordChanged = store.getPassword() != password
        let connectionChanged = prev.host != next.host ||
            prev.port != next.port ||
            prev.useTls != next.useTls ||
            prev.transport != next.transport ||
            prev.wsPath != next.wsPath ||
            prev.username != next.username ||
            passwordChanged

        store.update { $0 = next }
        if passwordChanged {
            store.setPassword(password)
        }
        if connectionChanged {
            MqttSyncPublisher.resetPool()
        }
    }

    private func runTestConnection() {
        saveForm()
        isTesting = true
        actionFeedback = nil
        Task {
            let result = await MqttExporter.testConnection(context: modelContext)
            isTesting = false
            switch result {
            case .success:
                actionFeedback = (String(localized: "Connection succeeded"), false)
            case .failure(let reason):
                actionFeedback = (reason, true)
            case .skipped:
                actionFeedback = (String(localized: "Skipped"), true)
            }
        }
    }

    private func runPublishNow() {
        saveForm()
        isPublishing = true
        actionFeedback = nil
        Task {
            let result = await MqttExporter.publishNow(context: modelContext, liveWorkout: liveWorkout)
            isPublishing = false
            switch result {
            case .success(let msgs, let sensors, _):
                actionFeedback = (String(localized: "Published \(msgs) message(s) for \(sensors) sensor(s)"), false)
            case .failure(let reason):
                actionFeedback = (reason, true)
            case .skipped:
                actionFeedback = (String(localized: "Skipped — enable MQTT or pair a ring first"), true)
            }
        }
    }

    private func runClearRetained() {
        saveForm()
        isClearing = true
        actionFeedback = nil
        Task {
            let result = await MqttExporter.clearRetainedTopics(context: modelContext)
            isClearing = false
            switch result {
            case .success(let msgs, _, _):
                actionFeedback = (String(localized: "Cleared \(msgs) retained topic(s)"), false)
            case .failure(let reason):
                actionFeedback = (reason, true)
            case .skipped:
                actionFeedback = (String(localized: "Skipped"), true)
            }
        }
    }

    private var status: (title: String, body: String) {
        let p = store.prefs
        if !p.enabled {
            return (String(localized: "Off"),
                String(localized: "Enable MQTT and configure your broker to stream ring data to Home Assistant."))
        }
        if let err = p.lastError, !err.isEmpty {
            return (String(localized: "Error"), err)
        }
        if let at = p.lastPublishAt, let summary = p.lastPublishSummary {
            let rel = RelativeDateTimeFormatter().localizedString(for: at, relativeTo: Date())
            return (String(localized: "Active"), String(localized: "Last published \(rel): \(summary)"))
        }
        return p.isConfigured
            ? (String(localized: "Ready"), String(localized: "Configured for \(p.host):\(p.port) (\(p.transport.label))."))
            : (String(localized: "Incomplete"), String(localized: "Enter your broker host and port to start publishing."))
    }

    private func intervalLabel(_ minutes: Int) -> String {
        if minutes < 60 { return String(localized: "\(minutes) min") }
        let hours = minutes / 60
        return hours == 1 ? String(localized: "1 hour") : String(localized: "\(hours) hours")
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}
