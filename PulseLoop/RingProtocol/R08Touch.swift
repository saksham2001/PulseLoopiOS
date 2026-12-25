import Foundation

/// Touch settings only. R08 media actions may go to the OS over HID, outside this GATT stream.
/// Protocol notes: https://github.com/Anezium/R08-Access-Bridge/blob/main/plans/001-qring-ring-battery-and-sleep.md
struct R08TouchConfig: Equatable {
    let mode: UInt8
    let minutes: UInt8

    static let read = Data([0x3B, 1, 0])
    static let original = Self(mode: 0, minutes: 1)
    static let music = Self(mode: 1, minutes: 1)
    var command: Data { Data([0x3B, 2, 0, mode, minutes]) }

    static func decode(_ frame: Data) -> Self? {
        guard let b = ColmiPacket(validating: frame)?.bytes,
              b.starts(with: read) else { return nil }
        return Self(mode: b[3], minutes: b[4])
    }
}

/// One tap arms a single, time-limited hold. Use uptime so clock changes cannot extend the window.
struct R08Gate {
    private var tap: TimeInterval?
    mutating func arm(at now: TimeInterval) { tap = now }
    mutating func consume(at now: TimeInterval) -> Bool {
        defer { tap = nil }
        guard let tap else { return false }
        return (1.2...5.0).contains(now - tap)
    }
}

@MainActor @Observable
final class R08Touch {
    private(set) var config: R08TouchConfig?
    private(set) var due: Date?
    private(set) var awaiting = false
    private(set) var needsRestore = false
    private(set) var failed = false
    private var key: String?
    private var watchdog: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var target: R08TouchConfig?
    private weak var client: RingBLEClient?

    func end() {
        timer?.cancel()
        watchdog?.cancel()
        client = nil
        key = nil
        due = nil
        config = nil
        target = nil
        awaiting = false
        failed = false
        needsRestore = false
    }

    func start(_ ble: RingBLEClient, id: UUID) {
        end()
        client = ble
        key = "r08.restore." + id.uuidString
        if let key { needsRestore = UserDefaults.standard.bool(forKey: key) }
        refresh()
    }

    func refresh() {
        guard let client, client.isTouchR08, !awaiting else { return }
        request(nil)
    }

    func enable() {
        // Only the exact baseline observed on the tested R08 is eligible for a temporary override.
        guard let key, client?.isTouchR08 == true, !awaiting, !needsRestore, config == .original else { return }
        UserDefaults.standard.set(true, forKey: key)
        needsRestore = true
        due = Date().addingTimeInterval(30)
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.restore()
        }
        request(.music)
    }

    func restore() {
        guard needsRestore, client?.isTouchR08 == true, target != .original else { return }
        timer?.cancel()
        due = nil
        request(.original)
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
            self.failed = true
            self.awaiting = false
            self.config = nil
            self.target = nil
            if self.due != nil { self.restore() }
        }
    }

    func receive(_ data: Data) {
        guard awaiting, let value = R08TouchConfig.decode(data) else { return }
        watchdog?.cancel()
        awaiting = false
        config = value
        failed = target != nil && value != target
        target = nil
        if value == .original {
            timer?.cancel()
            due = nil
            needsRestore = false
            if let key { UserDefaults.standard.removeObject(forKey: key) }
        } else if needsRestore && due == nil && value == .music && !failed {
            restore()
        } else if value != .music {
            // Another controller changed the settings. Do not overwrite its choice.
            timer?.cancel()
            due = nil
            needsRestore = false
            if let key { UserDefaults.standard.removeObject(forKey: key) }
        }
    }
}
