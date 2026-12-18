import Defaults
import Foundation

enum LampFailure {
    case notConfigured
    case client(LampError)
}

@MainActor
final class LampStore: ObservableObject {
    static let shared = LampStore()
    static let lengths = [15, 25, 45, 50]

    @Published var day: LampDay?
    @Published var error: LampFailure?
    @Published var busy = false
    @Published private(set) var remaining: TimeInterval?

    private let outbox = LampFocusOutbox()
    private var refreshTimer: Timer?
    private var focusTimer: Timer?

    var isFocusing: Bool { remaining != nil }
    var remainingText: String {
        let s = Int((remaining ?? 0).rounded(.up))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    private init() {
        tickFocus()
        Task { await flushOutbox() }
    }

    private func makeClient() -> LampClient? {
        guard let token = LampKeychain.read(), !token.isEmpty,
              let url = URL(string: Defaults[.lampBaseURL]), url.scheme?.hasPrefix("http") == true, url.host != nil
        else { return nil }
        return LampClient(baseURL: url, token: token)
    }

    // MARK: Day

    func refresh() async {
        guard let client = makeClient() else { error = .notConfigured; return }
        busy = true
        defer { busy = false }
        do {
            day = try await client.today()
            error = nil
            await flushOutbox()
        } catch let e as LampError { error = .client(e) } catch {}
    }

    private func send(_ op: LampOp) async {
        guard let client = makeClient() else { error = .notConfigured; return }
        busy = true
        defer { busy = false }
        do {
            day = try await client.send(op)
            error = nil
        } catch let e as LampError { error = .client(e) } catch {}
    }

    func toggleTask(_ id: Int) async { await send(.toggleTask(id: id)) }
    func togglePractice(_ id: Int) async { await send(.togglePractice(id: id)) }

    /// Returns true on success so the caller can clear its field.
    func addTask(_ title: String) async -> Bool {
        await send(.addTask(title: title))
        return error == nil
    }

    func startVisible() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in await LampStore.shared.refresh() }
        }
        Task { await refresh() }
    }

    func stopVisible() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    // MARK: Focus

    private var length: TimeInterval { TimeInterval(Defaults[.lampFocusMinutes]) * 60 }

    func startFocus() {
        Defaults[.lampFocusStartedAt] = Date()
        tickFocus()
    }

    func stopFocus() {
        Defaults[.lampFocusStartedAt] = nil
        tickFocus()
    }

    private func tickFocus() {
        guard let start = Defaults[.lampFocusStartedAt] else {
            remaining = nil
            focusTimer?.invalidate()
            focusTimer = nil
            return
        }
        let end = start.addingTimeInterval(length)
        if Date() >= end {
            Defaults[.lampFocusStartedAt] = nil
            remaining = nil
            focusTimer?.invalidate()
            focusTimer = nil
            // Persist first; the flush may fail and the block stays queued.
            Task {
                try? await outbox.add(start: start, end: end)
                await flushOutbox()
            }
            return
        }
        remaining = end.timeIntervalSinceNow
        if focusTimer == nil {
            focusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                Task { @MainActor in LampStore.shared.tickFocus() }
            }
        }
    }

    private func flushOutbox() async {
        guard let client = makeClient() else { return }
        await outbox.flush { op in _ = try await client.send(op) }
    }
}
