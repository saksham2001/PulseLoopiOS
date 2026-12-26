import SwiftUI
import SwiftData

/// Settings → Nutrition: the master opt-in for calorie tracking plus its sub-settings.
///
/// Structure mirrors `AppleHealthSettingsView` 1:1 — the one master-toggle settings screen
/// proven artifact-free on iOS 26 devices. Every group is ALWAYS rendered and gated with
/// `.disabled/.opacity`; nothing is conditionally inserted or animated, because glass
/// surfaces that appear/disappear morph through capsule shapes on device (the "circles"
/// artifact two earlier revisions chased).
struct NutritionSettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var store = NutritionPrefsStore.shared
    @State private var healthStore = AppleHealthPrefsStore.shared

    private var prefs: Binding<NutritionPrefs> {
        Binding(get: { store.prefs }, set: { store.prefs = $0 })
    }

    private var masterOn: Bool { store.prefs.masterEnabled }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SettingsGroup(
                    footer: String(localized: "Meals are stored only on this device. Nothing is shared unless you turn it on below.")
                ) {
                    FormToggleRow(title: String(localized: "Track nutrition"), isOn: prefs.masterEnabled)
                }

                NutritionGoalsGroup()
                    .disabled(!masterOn)
                    .opacity(masterOn ? 1 : 0.5)

                integrationsGroup
                    .disabled(!masterOn)
                    .opacity(masterOn ? 1 : 0.5)

                SettingsGroup(header: String(localized: "Display")) {
                    FormToggleRow(title: String(localized: "Show on Today & widgets"), isOn: prefs.showOnToday)
                }
                .disabled(!masterOn)
                .opacity(masterOn ? 1 : 0.5)
            }
            .padding()
        }
        .background(PulseColors.background)
        .pageChrome(String(localized: "Nutrition"))
        .onChange(of: store.prefs.masterEnabled) { _, _ in
            // Tiles/cards/widgets gate on the master toggle — nudge dependents immediately.
            PulseDataChange.shared.notify()
        }
        .onChange(of: store.prefs.showOnToday) { _, _ in
            PulseDataChange.shared.notify()
        }
    }

    /// Static row set — the coach sub-rows are gated per-row (not conditionally inserted)
    /// so the glass-backed group never changes shape.
    private var integrationsGroup: some View {
        SettingsGroup(
            header: String(localized: "Integrations"),
            footer: String(localized: "Sharing with the coach adds your meals and goals to its context and check-ins. ")
                + String(localized: "Apple Health export writes dietary energy and macros (requires Apple Health sync to be on).")
        ) {
            FormToggleRow(title: String(localized: "Share meals with Coach"), isOn: prefs.shareWithCoach)
            FormToggleRow(title: String(localized: "Mention in check-ins"), isOn: prefs.includeInNotifications)
                .disabled(!store.prefs.shareWithCoach)
                .opacity(store.prefs.shareWithCoach ? 1 : 0.5)
            FormToggleRow(title: String(localized: "Allow meal photo analysis"), isOn: prefs.photoAnalysisEnabled)
                .disabled(!store.prefs.shareWithCoach)
                .opacity(store.prefs.shareWithCoach ? 1 : 0.5)
            FormToggleRow(
                title: String(localized: "Export to Apple Health"),
                isOn: Binding(
                    get: { healthStore.prefs.syncNutrition },
                    set: { healthStore.prefs.syncNutrition = $0 }
                )
            )
        }
    }
}

/// Daily intake targets (kcal + macro grams), stored on `UserGoal` — the same row the coach's
/// `set_goal` tool writes. Values save immediately on change. A live helper line shows the
/// kcal implied by the macro split and offers a one-tap 30/40/30 rebalance when they drift.
private struct NutritionGoalsGroup: View {
    @Environment(\.modelContext) private var modelContext
    @State private var loaded = false
    @State private var kcal: Double = 0        // 0 = not set
    @State private var protein: Double = 0
    @State private var carbs: Double = 0
    @State private var fat: Double = 0

    /// kcal implied by the macro grams (4/4/9).
    private var macroKcal: Double { protein * 4 + carbs * 4 + fat * 9 }
    private var macrosSet: Bool { protein > 0 || carbs > 0 || fat > 0 }
    private var drifted: Bool {
        kcal > 0 && macrosSet && abs(macroKcal - kcal) / kcal > 0.05
    }

    var body: some View {
        SettingsGroup(
            header: String(localized: "Daily targets"),
            footer: String(localized: "Set targets yourself, or ask the coach to suggest them from your profile and activity.")
        ) {
            FormField {
                stepperRow(String(localized: "Calories"), value: $kcal, range: 0...4500, step: 50,
                           format: { $0 == 0 ? String(localized: "Not set") : "\(Int($0).formatted()) kcal" })
            }
            FormField {
                stepperRow(String(localized: "Protein"), value: $protein, range: 0...300, step: 5,
                           format: { $0 == 0 ? String(localized: "Not set") : "\(Int($0)) g" })
            }
            FormField {
                stepperRow(String(localized: "Carbs"), value: $carbs, range: 0...500, step: 5,
                           format: { $0 == 0 ? String(localized: "Not set") : "\(Int($0)) g" })
            }
            FormField {
                stepperRow(String(localized: "Fat"), value: $fat, range: 0...200, step: 5,
                           format: { $0 == 0 ? String(localized: "Not set") : "\(Int($0)) g" })
            }
            // Always-present helper row (static glass tree — see the view doc comment);
            // only its text and the button's enabled state change.
            FormField(padding: 12) {
                HStack {
                    Text(helperText)
                        .font(PulseFont.caption.weight(.regular).monospacedDigit())
                        .foregroundStyle(drifted ? PulseColors.warning : PulseColors.textMuted)
                    Spacer()
                    Button("Balance macros") { rebalance() }
                        .font(PulseFont.caption)
                        .foregroundStyle(PulseColors.accent)
                        .disabled(kcal == 0 || (!drifted && macrosSet))
                        .opacity(kcal > 0 && (drifted || !macrosSet) ? 1 : 0.4)
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: kcal) { _, _ in save() }
        .onChange(of: protein) { _, _ in save() }
        .onChange(of: carbs) { _, _ in save() }
        .onChange(of: fat) { _, _ in save() }
    }

    private var helperText: String {
        guard kcal > 0 else { return String(localized: "Set a calorie goal to balance macros") }
        guard macrosSet else { return String(localized: "Macros not set") }
        return String(localized: "Macros = \(Int(macroKcal).formatted()) kcal")
    }

    /// Redistribute the calorie goal across macros at 30% protein / 40% carbs / 30% fat.
    private func rebalance() {
        guard kcal > 0 else { return }
        protein = (kcal * 0.30 / 4).rounded()
        carbs = (kcal * 0.40 / 4).rounded()
        fat = (kcal * 0.30 / 9).rounded()
    }

    private func stepperRow(_ label: String, value: Binding<Double>, range: ClosedRange<Double>,
                            step: Double, format: @escaping (Double) -> String) -> some View {
        Stepper(value: value, in: range, step: step) {
            HStack {
                Text(label).font(PulseFont.body).foregroundStyle(PulseColors.textPrimary)
                Spacer()
                Text(format(value.wrappedValue))
                    .font(PulseFont.subheadline.monospacedDigit())
                    .foregroundStyle(value.wrappedValue == 0 ? PulseColors.textMuted : PulseColors.textSecondary)
            }
        }
        .tint(PulseColors.accent)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let goal = MetricsRepository.goals(context: modelContext)
        kcal = Double(goal?.intakeCalories ?? 0)
        protein = Double(goal?.intakeProteinG ?? 0)
        carbs = Double(goal?.intakeCarbsG ?? 0)
        fat = Double(goal?.intakeFatG ?? 0)
    }

    private func save() {
        guard loaded else { return }
        let goal = MetricsRepository.goals(context: modelContext) ?? {
            let g = UserGoal()
            modelContext.insert(g)
            return g
        }()
        goal.intakeCalories = kcal > 0 ? Int(kcal) : nil
        goal.intakeProteinG = protein > 0 ? Int(protein) : nil
        goal.intakeCarbsG = carbs > 0 ? Int(carbs) : nil
        goal.intakeFatG = fat > 0 ? Int(fat) : nil
        goal.updatedAt = Date()
        try? modelContext.save()
        PulseDataChange.shared.notify()
    }
}
