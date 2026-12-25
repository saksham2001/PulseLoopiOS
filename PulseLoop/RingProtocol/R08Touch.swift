import Foundation
import UIKit

// QRing SDK §2.3.8–9. Values are firmware app types, not arbitrary iOS button assignments.
enum R08Action: UInt8, CaseIterable, Identifiable {
    case music = 1, video = 2, reading = 4, camera = 5, phone = 6, game = 7
    var id: UInt8 { rawValue }
    var bit: UInt8 {
        switch self {
        case .music: 1
        case .video: 2
        case .reading: 4
        case .camera: 8
        case .phone: 16
        case .game: 32
        }
    }
    var title: String {
        switch self {
        case .music: String(localized: "Music control")
        case .video: String(localized: "Short videos")
        case .reading: String(localized: "Page turning")
        case .camera: String(localized: "Camera shutter")
        case .phone: String(localized: "Call control")
        case .game: String(localized: "Game controls")
        }
    }
    var icon: String {
        switch self {
        case .music: "music.note"
        case .video: "play.rectangle"
        case .reading: "book"
        case .camera: "camera"
        case .phone: "phone"
        case .game: "gamecontroller"
        }
    }
}

struct R08TouchConfig: Equatable {
    let mode: UInt8
    let minutes: UInt8
    static let read = Data([0x3B, 1, 0])
    static let original = Self(mode: 0, minutes: 1)
    static let music = Self(mode: 1, minutes: 1)
    var command: Data { Data([0x3B, 2, 0, mode, minutes]) }
    var action: R08Action? { R08Action(rawValue: mode) }
    var supported: Bool { (mode == 0 || mode == 9 || action != nil) && (1...60).contains(minutes) }

    static func decode(_ frame: Data) -> Self? {
        guard let b = ColmiPacket(validating: frame)?.bytes, b.starts(with: read) else { return nil }
        return Self(mode: b[3], minutes: b[4])
    }
}

struct R08Gate {
    private var tap: TimeInterval?
    mutating func accept(_ event: UInt8, at now: TimeInterval) -> Bool {
        let previous = tap
        tap = event == 3 ? now : nil
        guard event == 4, let previous else { return false }
        return (0.45...4.0).contains(now - previous)
    }
}

@MainActor @Observable
final class R08Touch {
    private(set) var config: R08TouchConfig?
    private(set) var due: Date?
    private(set) var awaiting = false
    private(set) var failed = false
    private(set) var selection = R08Action.music
    private(set) var guardEnabled = false
    private(set) var capabilities: UInt8?
    private(set) var lastTap: Date?
    private var gate = R08Gate()
    private var key: String?
    private var watchdog: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid

    // Finish the bounded unlock/relock transaction if the user switches to a media app.
    // There is no keepalive loop. iOS may withdraw the grant before the requested deadline.
    private func beginWindow() {
        finishWindow()
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "R08 touch window") { [weak self] in
            guard let self else { return }
            if self.due != nil { self.lock() }
            self.finishWindow()
        }
    }

    private func finishWindow() {
        guard backgroundID != .invalid else { return }
        let id = backgroundID
        backgroundID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    private var target: R08TouchConfig?
    private weak var client: RingBLEClient?
    private let defaults = UserDefaults.standard

    var actions: [R08Action] {
        guard let capabilities else { return [] }
        return R08Action.allCases.filter { capabilities & $0.bit != 0 }
    }
    var enabled: Bool { (config?.mode ?? 0) != 0 }
    var summary: String {
        guard let config else { return String(localized: "Unknown") }
        if config.mode == 9 { return String(localized: "Waiting for gesture") }
        if config.mode == 0 { return String(localized: "Off") }
        return config.action?.title ?? String(localized: "Unknown")
    }

    func end() {
        finishWindow()
        timer?.cancel()
        watchdog?.cancel()
        client = nil
        key = nil
        due = nil
        config = nil
        target = nil
        awaiting = false
        failed = false
        capabilities = nil
        lastTap = nil
        gate = R08Gate()
    }

    func start(_ ble: RingBLEClient, id: UUID) {
        end()
        client = ble
        let prefix = "r08." + id.uuidString
        key = prefix
        selection = R08Action(rawValue: UInt8(clamping: defaults.integer(forKey: prefix + ".action"))) ?? .music
        guardEnabled = defaults.bool(forKey: prefix + ".guard")
        refresh()
    }

    func refresh() {
        guard let client, client.isTouchR08, !awaiting else { return }
        client.enqueueWrite(Data([0x3C]))
        request(nil)
    }

    func choose(_ action: R08Action) {
        guard let key, !awaiting, actions.contains(action) else { return }
        selection = action
        defaults.set(Int(action.rawValue), forKey: key + ".action")
        if enabled && config?.mode != 9 { apply(true) }
    }

    func protect(_ value: Bool) {
        guard let key, !awaiting else { return }
        guardEnabled = value
        defaults.set(value, forKey: key + ".guard")
        if enabled { apply(true) }
    }

    func apply(_ active: Bool) {
        guard let config, !awaiting, config.supported, !active || actions.contains(selection) else { return }
        clearTimer()
        finishWindow()
        write(active ? (guardEnabled ? 9 : selection.rawValue) : 0)
    }

    func lock() {
        guard guardEnabled, enabled, !awaiting else { return }
        clearTimer()
        write(9)
    }

    private func clearTimer() {
        timer?.cancel()
        due = nil
        gate = R08Gate()
        lastTap = nil
    }

    private func write(_ mode: UInt8) {
        guard let config, config.supported else { return }
        request(R08TouchConfig(mode: mode, minutes: config.minutes))
    }

    private func request(_ next: R08TouchConfig?) {
        guard let client, client.isTouchR08 else { return }
        watchdog?.cancel()
        target = next
        awaiting = true
        failed = false
        if let next { client.enqueueWrite(next.command) }
        client.enqueueWrite(R08TouchConfig.read)
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self else { return }
            self.finishWindow()
            self.failed = true
            self.awaiting = false
            self.config = nil
            self.target = nil
            if self.due != nil, self.guardEnabled {
                self.clearTimer()
                self.request(nil)
            }
        }
    }

    private func handleEvent(_ event: UInt8) {
        guard !awaiting, config?.mode == 9, guardEnabled, actions.contains(selection) else { return }
        lastTap = event == 3 ? Date() : nil
        guard gate.accept(event, at: ProcessInfo.processInfo.systemUptime) else { return }
        beginWindow()
        due = Date().addingTimeInterval(30)
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.lock()
        }
        write(selection.rawValue)
    }

    func receive(_ data: Data) {
        guard let key, let b = ColmiPacket(validating: data)?.bytes else { return }
        if b[0] == 0x3C, b[2] & 1 != 0 {
            capabilities = b[3]
            return
        }
        if b.starts(with: [0x73, 0x2D]) {
            handleEvent(b[2])
            return
        }
        guard awaiting, let value = R08TouchConfig.decode(data) else { return }
        watchdog?.cancel()
        awaiting = false
        config = value
        failed = target != nil && value != target
        target = nil
        guard value.supported else { return }
        let oldKey = "r08.restore." + String(key.dropFirst(4))
        if defaults.bool(forKey: oldKey) {
            if value.mode == 0 {
                defaults.removeObject(forKey: oldKey)
            } else if !failed && (value == .music || value.mode == 9) {
                write(0)
                return
            }
        }
        if value.mode == 0 || value.mode == 9 || due == nil {
            clearTimer()
            finishWindow()
        }
        if value.mode == 9 {
            guardEnabled = true
            defaults.set(true, forKey: key + ".guard")
        } else if let action = value.action {
            selection = action
            defaults.set(Int(action.rawValue), forKey: key + ".action")
            if guardEnabled && (due ?? .distantPast) <= Date() && !failed { lock() }
        }
    }
}
