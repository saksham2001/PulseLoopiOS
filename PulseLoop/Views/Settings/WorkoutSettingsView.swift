import SwiftUI

/// Activity Tracking detail screen: how workouts record — which sensors to capture, their poll cadence,
/// and GPS defaults. Backed by `WorkoutPrefsStore`; the recording services read these at use-time so
/// changes apply to the next workout.
struct WorkoutSettingsView: View {
    @State private var store = WorkoutPrefsStore.shared

    // Seconds. HR options span 15s spot cadence up to 5 min for the ring's background log.
    private let hrIntervals = [15, 30, 60, 120, 300]
    private let spo2Intervals = [120, 300, 600]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SettingsGroup(
                    header: String(localized: "Sensors during workouts"),
                    footer: String(localized: "Choose which sensors the ring reads while a workout is recording, and how often. ")
                        + String(localized: "More frequent reads give finer detail but use more battery.")
                ) {
                    FormToggleRow(title: String(localized: "Capture heart rate"), isOn: Binding(
                        get: { store.settings.captureHeartRate },
                        set: { store.settings.captureHeartRate = $0 }
                    ))
                    if store.settings.captureHeartRate {
                        FormValueRow(title: String(localized: "HR every")) {
                            Picker("HR interval", selection: Binding(
                                get: { store.settings.hrPollIntervalSeconds },
                                set: { store.settings.hrPollIntervalSeconds = $0 }
                            )) {
                                ForEach(hrIntervals, id: \.self) { Text(intervalLabel($0)).tag($0) }
                            }
                            .pickerStyle(.menu)
                            .tint(PulseColors.accent)
                        }
                    }

                    FormToggleRow(title: String(localized: "Capture blood oxygen (SpO₂)"), isOn: Binding(
                        get: { store.settings.captureSpO2 },
                        set: { store.settings.captureSpO2 = $0 }
                    ))
                    if store.settings.captureSpO2 {
                        FormValueRow(title: String(localized: "SpO₂ every")) {
                            Picker("SpO2 interval", selection: Binding(
                                get: { store.settings.spo2PollIntervalSeconds },
                                set: { store.settings.spo2PollIntervalSeconds = $0 }
                            )) {
                                ForEach(spo2Intervals, id: \.self) { Text(intervalLabel($0)).tag($0) }
                            }
                            .pickerStyle(.menu)
                            .tint(PulseColors.accent)
                        }
                    }
                }

                SettingsGroup(
                    header: String(localized: "Calories"),
                    footer: String(localized: "On: a personalized estimate from your heart rate (Keytel formula) and activity ")
                        + String(localized: "type (MET). Off: a flat 8 kcal/min based on duration.")
                ) {
                    FormToggleRow(title: String(localized: "Use advanced calories"), isOn: Binding(
                        get: { store.settings.useAdvancedCalories },
                        set: { store.settings.useAdvancedCalories = $0 }
                    ))
                }

                SettingsGroup(header: "GPS") {
                    FormToggleRow(title: String(localized: "Record GPS route by default"), isOn: Binding(
                        get: { store.settings.useGpsByDefault },
                        set: { store.settings.useGpsByDefault = $0 }
                    ))
                    FormField {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("GPS accuracy", selection: Binding(
                                get: { store.settings.gpsAccuracy },
                                set: { store.settings.gpsAccuracy = $0 }
                            )) {
                                ForEach(GpsAccuracy.allCases) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented)

                            Text(store.settings.gpsAccuracy.blurb)
                                .font(.caption)
                                .foregroundStyle(PulseColors.textMuted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding()
        }
        .background(PulseColors.background)
        .pageChrome(String(localized: "Activity Tracking"))
    }

    /// "45s", "1 min", "1.5 min", "5 min" — never truncates, so 90s reads "1.5 min" instead of
    /// colliding with 60s on "1 min".
    private func intervalLabel(_ seconds: Int) -> String {
        guard seconds >= 60 else { return String(localized: "\(seconds)s") }
        let minutes = Double(seconds) / 60
        return minutes == minutes.rounded()
            ? String(localized: "\(Int(minutes)) min")
            : String(format: String(localized: "%.1f min"), minutes)
    }
}
