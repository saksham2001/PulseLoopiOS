import SwiftUI

struct R08TouchPanel: View {
    @Environment(RingBLEClient.self) private var ble
    @Environment(\.scenePhase) private var phase
    private var touch: R08Touch { ble.r08Touch }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if ble.isTouchR08 {
                    SettingsGroup(header: "R08", footer: footer) {
                        FormToggleRow(title: String(localized: "Ring touch"), isOn: Binding(
                            get: { touch.enabled }, set: { touch.apply($0) }
                        ))
                        .disabled(touch.awaiting || touch.config?.supported != true ||
                                  (!touch.enabled && !touch.actions.contains(touch.selection)))
                        FormValueRow(title: String(localized: "Status")) {
                            if touch.awaiting {
                                ProgressView()
                            } else if let due = touch.due {
                                Text(due, style: .timer).monospacedDigit()
                            } else { Text(touch.summary).foregroundStyle(PulseColors.textMuted) }
                        }
                    }
                    if touch.failed || touch.config?.supported == false || touch.actions.isEmpty {
                        Text("Unable to confirm touch support or settings. Read again before use.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    SettingsGroup(header: String(localized: "Touch action"), footer: String(localized:
                        "Music was tested on R08. Other choices come from the ring. App support and gestures may vary."
                    )) {
                        ForEach(touch.actions) { action in
                            Button { touch.choose(action) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: action.icon).foregroundStyle(PulseColors.accent).frame(width: 24)
                                    Text(action.title).foregroundStyle(PulseColors.textPrimary)
                                    Spacer()
                                    if action != .music {
                                        Text(action == .video ? String(localized: "Unconfirmed") : String(localized: "Untested"))
                                            .font(.caption).foregroundStyle(PulseColors.textMuted)
                                    }
                                    if action == touch.selection {
                                        Image(systemName: "checkmark").foregroundStyle(PulseColors.accent)
                                    }
                                }
                                .padding(.horizontal, 16).frame(minHeight: 50).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(action == touch.selection ? .isSelected : [])
                        }
                    }
                    .disabled(touch.awaiting || touch.config?.supported != true)
                    SettingsGroup(header: String(localized: "Accidental touch protection"), footer: String(localized:
                        """
                        Tap the ring once, wait one second, then hold the ring for two seconds. Unlocks for 30 seconds. \
                        Keep Bluetooth connected. If iOS suspends or stops PulseLoop, unlocking or relocking may be delayed.
                        """
                    )) {
                        FormToggleRow(title: String(localized: "Unlock on the ring"), isOn: Binding(
                            get: { touch.guardEnabled }, set: { touch.protect($0) }
                        ))
                        .disabled(touch.awaiting || touch.config?.supported != true || !touch.actions.contains(touch.selection))
                        if touch.due != nil {
                            Button("Lock now") { touch.lock() }.disabled(touch.awaiting).padding()
                        }
                    }
                    if let tap = touch.lastTap, touch.guardEnabled {
                        TimelineView(.periodic(from: tap, by: 1)) { context in
                            if context.date.timeIntervalSince(tap) < 4 {
                                Text("Tap detected. Hold the ring now.").foregroundStyle(PulseColors.accent)
                            }
                        }
                    }
                    Button("Read touch settings", action: touch.refresh).disabled(touch.awaiting)
                } else {
                    Text("Connect your QRing R08 to change touch settings.")
                }
            }
            .padding()
        }
        .background(PulseColors.background)
        .pageChrome(String(localized: "Ring touch"))
        .onChange(of: phase) { _, value in
            if value == .active, let due = touch.due, due <= Date() { touch.lock() }
        }
    }

    private var footer: String {
        if touch.guardEnabled {
            return String(localized: "When enabled, the ring waits for a tap followed by a hold before sending controls.")
        }
        return String(localized: "The ring keeps the selected action after you leave this page. Its own idle sleep still applies.")
    }
}
