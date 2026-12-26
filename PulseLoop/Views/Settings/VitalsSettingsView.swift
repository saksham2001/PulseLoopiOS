import SwiftUI
import SwiftData

/// Per-page metric visibility + chart-detail settings. The Today and Vitals pages each get their own
/// independent scope (`MetricScope`), so hiding a tile or coarsening a chart on one page never affects
/// the other. Only metrics the current device *supports* are offered — you can never "show" a vital
/// the hardware can't produce.
///
/// The two entry points below (`VitalsSettingsView`, `TodaySettingsView`) are thin wrappers that bind
/// this shared body to a scope and a scope-appropriate toggle list.
struct MetricPrefsSettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var store = MetricPrefsStore.shared

    let scope: MetricScope
    let navTitle: String
    /// Copy explaining what the visibility toggles affect on this page.
    let visibilityBlurb: String
    /// The toggles to offer, in display order. Each is shown only when the device supports it.
    let toggleable: [(metric: MetricKey, label: String, color: Color)]

    private var supported: [(metric: MetricKey, label: String, color: Color)] {
        toggleable.filter {
            // Nutrition is feature-gated (master toggle), not device-gated.
            if $0.metric == .nutrition { return NutritionPrefsStore.shared.prefs.masterEnabled }
            return MetricsService.supports($0.metric, context: modelContext)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SettingsGroup(header: String(localized: "Visible tiles"), footer: visibilityBlurb) {
                    ForEach(supported, id: \.metric) { item in
                        visibilityRow(item.metric, label: item.label, color: item.color)
                    }
                }

                SettingsGroup(
                    header: String(localized: "Chart detail"),
                    footer: String(localized:
                        "When the ring measures often, charts can look busy. Smoother levels average nearby points into a cleaner line — ")
                        + String(localized: "this only changes the display on this page, not your stored data.")
                ) {
                    resolutionCard
                }
            }
            .padding()
        }
        .background(PulseColors.background)
        .navigationTitle(navTitle)
    }

    private var resolutionCard: some View {
        FormField {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Resolution", selection: Binding(
                    get: { store.resolution(for: scope) },
                    set: { store.setResolution($0, for: scope) }
                )) {
                    ForEach(GraphResolution.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)

                Text(store.resolution(for: scope).blurb)
                    .font(.caption)
                    .foregroundStyle(PulseColors.textMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func visibilityRow(_ metric: MetricKey, label: String, color: Color) -> some View {
        FormField {
            Toggle(isOn: Binding(
                get: { !store.isHidden(metric, scope: scope) },
                set: { store.setHidden(metric, !$0, scope: scope) }
            )) {
                HStack(spacing: 10) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(label).font(PulseFont.subheadline).foregroundStyle(PulseColors.textPrimary)
                }
            }
            .tint(PulseColors.accent)
        }
    }
}

/// Vitals-page scope: which vitals appear on the Vitals screen + that page's chart detail.
struct VitalsSettingsView: View {
    var body: some View {
        MetricPrefsSettingsView(
            scope: .vitals,
            navTitle: String(localized: "Vitals"),
            visibilityBlurb: String(localized: """
                Hidden vitals are removed from the Vitals screen. This doesn't \
                stop the ring from collecting them — your data stays intact.
                """),
            toggleable: [
                (.heartRate, String(localized: "Heart rate"), PulseColors.heartRate),
                (.spo2, String(localized: "Blood oxygen"), PulseColors.spo2),
                (.calories, String(localized: "Calories"), PulseColors.calories),
                (.stress, String(localized: "Stress"), PulseColors.stress),
                (.hrv, "HRV", PulseColors.hrv),
                (.temperature, String(localized: "Skin temperature"), PulseColors.temperature),
                (.bloodPressureSystolic, String(localized: "Blood pressure"), PulseColors.bloodPressure),
                (.bloodSugar, String(localized: "Blood sugar"), PulseColors.bloodSugar),
                (.fatigue, String(localized: "Fatigue"), PulseColors.fatigue),
            ]
        )
    }
}

/// Today-page scope: which tiles appear on the Today screen + that page's chart detail. Steps,
/// distance, and calories are collapsed into a single "Activity" tile (keyed on `.steps`), so they
/// aren't offered individually here.
struct TodaySettingsView: View {
    var body: some View {
        MetricPrefsSettingsView(
            scope: .today,
            navTitle: String(localized: "Today"),
            visibilityBlurb: String(localized: """
                Choose which tiles appear on the Today screen. This only changes \
                the Today layout — your data and the Vitals screen are unaffected.
                """),
            toggleable: [
                (.steps, String(localized: "Activity"), PulseColors.steps),
                (.nutrition, String(localized: "Nutrition"), PulseColors.calories),
                (.sleep, String(localized: "Sleep"), PulseColors.sleep),
                (.heartRate, String(localized: "Heart rate"), PulseColors.heartRate),
                (.spo2, String(localized: "Blood oxygen"), PulseColors.spo2),
                (.hrv, "HRV", PulseColors.hrv),
                (.temperature, String(localized: "Skin temperature"), PulseColors.temperature),
                (.stress, String(localized: "Stress"), PulseColors.stress),
                (.fatigue, String(localized: "Fatigue"), PulseColors.fatigue),
                (.bloodPressureSystolic, String(localized: "Blood pressure"), PulseColors.bloodPressure),
                (.bloodSugar, String(localized: "Blood sugar"), PulseColors.bloodSugar),
            ]
        )
    }
}
