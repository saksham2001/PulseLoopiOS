import SwiftUI
import SwiftData

/// Top-level Settings: a hero ring-device card over five inset-grouped sections. Each row pushes a
/// focused detail screen via `AppRoute`; detail screens live under `Views/Settings/`.
struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(RingBLEClient.self) private var ble
    @State private var coachStore = CoachSettingsStore.shared
    /// Unlocked by tapping the version 7× in About; shows the Developer row.
    @AppStorage("developerUnlocked") private var developerUnlocked = false
    @Binding var path: NavigationPath

    /// Capabilities of the live device (preferred) or the last stored device, used to decide whether
    /// device-specific rows appear.
    private var capabilities: Set<WearableCapability> {
        MetricsService.activeCapabilities(context: modelContext, ble: ble)
    }

    /// Provider-aware AI Coach summary. Local modes identify where inference runs; hosted
    /// providers show the selected model so stale settings cannot mislabel them as "Balanced".
    private var coachTrailing: String {
        guard coachStore.settings.coachMasterEnabled else { return String(localized: "Off") }
        let settings = coachStore.settings
        switch settings.providerMode {
        case .offlineStub:
            return String(localized: "Offline")
        case .appleOnDevice:
            return String(localized: "Apple on-device")
        case .userOpenAIKey:
            return CoachModel(rawValue: settings.model)?.label ?? settings.model
        case .userGeminiKey:
            return GeminiModel(rawValue: settings.model)?.label ?? settings.model
        case .userOpenRouterKey:
            return OpenRouterModel(rawValue: settings.model)?.label ?? settings.openRouterModel
        case .userMiniMaxKey:
            return MiniMaxModel(rawValue: settings.model)?.label ?? settings.minimaxModel
        case .localOpenAICompat:
            // The model name is whatever the user's own server calls it, so there's no preset to
            // map. Blank is legitimate (llama.cpp ignores the field), hence the fallback.
            return settings.resolvedLocalModel.isEmpty ? String(localized: "Self-hosted") : settings.resolvedLocalModel
        case .backendProxy:
            return String(localized: "Backend proxy")
        }
    }

    private var notificationsTrailing: String {
        coachStore.settings.notificationsEnabled ? String(localized: "On") : String(localized: "Off")
    }

    var body: some View {
        let caps = capabilities // evaluate once (one device fetch) and share across sections
        ScrollView {
            VStack(spacing: 20) {
                DeviceHeroCard(path: $path)

                // Grouped glass sections share one container so their glass renders/
                // blends consistently (iOS-Settings inset-grouped look).
                VStack(spacing: 20) {
                    SettingsSection(title: String(localized: "General"), rows: generalRows(caps))
                    SettingsSection(title: String(localized: "Metrics"), rows: metricsRows)
                    SettingsSection(title: String(localized: "Resources"), rows: resourcesRows(caps))
                }
                .pulseGlassContainer(spacing: 20)
            }
            .padding()
        }
        .background(PulseColors.background)
        .pulseScrollEdges(.top) // content frosts/dissolves under the top as it scrolls
        .navigationTitle("Settings")
    }

    // MARK: - Rows

    /// User setup lives in one group: profile + physiology, then (for rings that support it) the
    /// measurement-interval control, then the AI Coach and its check-ins (the check-ins screen only
    /// configures coach alerts, so it's a coach sub-feature).
    private func generalRows(_ caps: Set<WearableCapability>) -> [SettingsRowItem] {
        var rows: [SettingsRowItem] = [
            SettingsRowItem(icon: "person.crop.circle", tint: PulseColors.accent, title: String(localized: "User Profile")) {
                path.append(AppRoute.settingsProfile)
            },
            SettingsRowItem(icon: "lungs", tint: PulseColors.hrv, title: String(localized: "Physiology")) {
                path.append(AppRoute.settingsPhysiology)
            }
        ]
        if ble.isTouchR08 || (ble.state != .connected && ble.lastKnownWearableModelID == WearableModel.colmiR08.id) {
            rows.append(SettingsRowItem(
                icon: "hand.tap", tint: PulseColors.accent,
                title: String(localized: "Ring touch"),
                trailingValue: ble.isTouchR08 ? ble.r08Touch.summary : String(localized: "Disconnected")
            ) { path.append(AppRoute.settingsRingTouch) })
        }
        // Measurement frequency configures the ring's sampling interval — shown only for rings that
        // declare `.measurementInterval` (Colmi's 0x16 pref, jring's 0x19 background-monitoring
        // cadence). Sits under Physiology, above the AI Coach.
        if caps.contains(.measurementInterval) {
            rows.append(SettingsRowItem(icon: "timer", tint: PulseColors.spo2, title: String(localized: "Measurement Frequency")) {
                path.append(AppRoute.settingsMeasurement)
            })
        }
        rows.append(SettingsRowItem(icon: "sparkles", tint: PulseColors.accent,
            title: String(localized: "AI Coach"), trailingValue: coachTrailing) {
            path.append(AppRoute.settingsCoach)
        })
        // Check-ins are a coach sub-feature — only show the row once the coach is on.
        if coachStore.settings.coachMasterEnabled {
            rows.append(SettingsRowItem(icon: "bell.badge", tint: PulseColors.warning,
                title: String(localized: "Coach Check-Ins"), trailingValue: notificationsTrailing) {
                path.append(AppRoute.settingsNotifications)
            })
        }
        return rows
    }

    private var metricsRows: [SettingsRowItem] {
        [
            SettingsRowItem(icon: "circle.circle", tint: PulseColors.accent, title: String(localized: "Today")) {
                path.append(AppRoute.settingsToday)
            },
            SettingsRowItem(icon: "heart.text.square", tint: PulseColors.heartRate, title: String(localized: "Vitals")) {
                path.append(AppRoute.settingsVitals)
            },
            SettingsRowItem(icon: "waveform.path.ecg", tint: PulseColors.heartRate, title: String(localized: "Heart Rate Zones")) {
                path.append(AppRoute.settingsHeartRateZones)
            },
            SettingsRowItem(icon: "figure.run", tint: PulseColors.success, title: String(localized: "Activity Tracking")) {
                path.append(AppRoute.settingsActivityTracking)
            },
            SettingsRowItem(icon: "target", tint: PulseColors.readiness, title: String(localized: "Goals")) {
                path.append(AppRoute.settingsGoals)
            },
            // The only discovery point for the (off-by-default) nutrition feature — every other
            // surface hides entirely while the master toggle is off.
            SettingsRowItem(
                icon: "fork.knife", tint: PulseColors.calories, title: String(localized: "Nutrition"),
                trailingValue: NutritionPrefsStore.shared.prefs.masterEnabled ? String(localized: "On") : String(localized: "Off")
            ) {
                path.append(AppRoute.settingsNutrition)
            }
        ]
    }

    private func resourcesRows(_ caps: Set<WearableCapability>) -> [SettingsRowItem] {
        var rows: [SettingsRowItem] = []
        // jring-only: only the 56ff jring measures BP / blood sugar, so Calibration hides otherwise.
        if caps.contains(.bloodPressure) || caps.contains(.bloodSugar) {
            rows.append(SettingsRowItem(icon: "slider.horizontal.3",
                tint: PulseColors.bloodPressure, title: String(localized: "Calibration")) {
                path.append(AppRoute.settingsCalibration)
            })
        }
        // Hidden until unlocked by tapping the version 7× in About (like Android's developer options).
        if developerUnlocked {
            rows.append(SettingsRowItem(icon: "ladybug", tint: PulseColors.danger, title: String(localized: "Developer")) {
                path.append(AppRoute.debug)
            })
        }
        rows.append(SettingsRowItem(icon: "heart.fill", tint: PulseColors.heartRate, title: String(localized: "Apple Health")) {
            path.append(AppRoute.settingsHealth)
        })
        rows.append(SettingsRowItem(icon: "figure.run", tint: Color(hex: "#FC4C02"), title: "Strava") {
            path.append(AppRoute.settingsStrava)
        })
        rows.append(SettingsRowItem(
            icon: "antenna.radiowaves.left.and.right",
            tint: PulseColors.info,
            title: "MQTT",
            trailingValue: MqttPrefsStore.shared.prefs.enabled ? String(localized: "On") : String(localized: "Off")
        ) {
            path.append(AppRoute.settingsMqtt)
        })
        rows.append(SettingsRowItem(icon: "lock.shield", tint: PulseColors.success, title: String(localized: "Privacy & Data")) {
            path.append(AppRoute.settingsPrivacyData)
        })
        rows.append(SettingsRowItem(icon: "info.circle", tint: PulseColors.textMuted, title: String(localized: "About PulseLoop")) {
            path.append(AppRoute.settingsAbout)
        })
        return rows
    }
}
