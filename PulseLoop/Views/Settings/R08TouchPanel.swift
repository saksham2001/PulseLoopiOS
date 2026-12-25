import SwiftUI

struct R08TouchPanel: View {
    let touch: R08Touch
    let syncing: Bool
    @Environment(\.scenePhase) private var phase
    @State private var gate = R08Gate()
    @State private var armed = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("R08 touch protection · Experimental", systemImage: "hand.raised.fill")
                .font(.headline)
            if let config = touch.config {
                Text("Mode \(Int(config.mode)) · Sleep after \(Int(config.minutes)) min")
                    .font(.subheadline.monospacedDigit())
            }
            if touch.failed {
                Text("Could not confirm the setting. Check the ring before relying on it.").foregroundStyle(.orange)
            }
            if touch.awaiting {
                ProgressView("Reading ring settings…")
            } else if touch.needsRestore {
                if let due = touch.due, touch.config == .music {
                    HStack {
                        Text("Music mode")
                        Spacer()
                        Text(due, style: .timer).monospacedDigit()
                    }
                }
                Button("Restore original mode", action: touch.restore).buttonStyle(.borderedProminent)
            } else if touch.config == .original {
                Text("Tap here, then hold here for 1.2 seconds to enable music control for 30 seconds. Stay on this page.")
                if armed {
                    Text("Hold to enable music")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(.orange.opacity(0.22), in: Capsule())
                        .contentShape(Capsule())
                        .onLongPressGesture(minimumDuration: 1.2, maximumDistance: 14) {
                            if gate.consume(at: now), !syncing, phase == .active { touch.enable() }
                            armed = false
                        }
                        .task {
                            do { try await Task.sleep(for: .seconds(5)) } catch { return }
                            armed = false
                        }
                } else {
                    Button {
                        gate.arm(at: now)
                        armed = true
                    } label: {
                        Label("Prepare music control", systemImage: "music.note")
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }.buttonStyle(.borderedProminent).disabled(syncing)
                }
            } else {
                Text("Only mode 0 with a 1-minute timeout can be changed here.")
            }
            if !touch.awaiting && !touch.needsRestore && !armed {
                Button("Read touch settings", action: touch.refresh).disabled(syncing)
            }
            Text("The gesture is on this screen. The ring may send keys directly to iOS. Reconnect if interrupted to restore mode 0.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .background(PulseColors.card, in: RoundedRectangle(cornerRadius: 20))
        .onDisappear { armed = false; touch.restore() }
        .onChange(of: phase) { _, value in
            if value != .active { armed = false; touch.restore() }
        }
    }
}
