import Foundation
import Combine
@preconcurrency import WatchConnectivity

/// A watch is a live remote for one phone. Nothing is written to watch storage.
/// A retry must use both the same operation ID and the original, short-lived lease.
@MainActor
final class WatchLink: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var day: WatchDay?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var retry: WatchSample?
    private var foreground = false
    private var operation: UUID?
    private var expiration: Task<Void, Never>?

    func setActive(_ active: Bool) {
        foreground = active
        if !active {
            clear()
            return
        }
        let session = WCSession.default
        session.delegate = self
        if session.activationState == .activated { refresh() } else { session.activate() }
    }

    private func clear() {
        expiration?.cancel()
        day = nil
        retry = nil
        message = nil
        operation = nil
        busy = false
    }

    func refresh() {
        guard foreground, !busy else { return }
        send(.today)
    }

    func submit(_ sample: WatchSample) {
        guard !busy, foreground, let day, sample.lease == day.lease, day.isCurrent(at: Date()),
              retry == nil || retry == sample else { return }
        message = nil
        send(.save(sample))
    }

    private func send(_ request: WatchRequest) {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable,
              let data = try? JSONEncoder().encode(request) else {
            disconnected(request)
            return
        }
        busy = true
        let id = UUID()
        operation = id
        session.sendMessageData(data, replyHandler: { [weak self] data in
            Task { @MainActor in
                guard let self, self.operation == id else { return }
                self.operation = nil
                self.busy = false
                guard let reply = try? JSONDecoder().decode(WatchReply.self, from: data) else {
                    self.disconnected(request)
                    return
                }
                self.receive(reply, for: request)
            }
        }, errorHandler: { [weak self] _ in
            Task { @MainActor in
                guard let self, self.operation == id else { return }
                self.disconnected(request)
            }
        })
    }

    private func disconnected(_ request: WatchRequest) {
        operation = nil
        busy = false
        switch request {
        case .today:
            day = nil
            retry = nil
            message = "Bring your iPhone nearby, unlock it and open Log."
        case .save(let sample):
            retry = sample
            message = "No reply. Check on iPhone or retry the same entry."
        }
    }

    private func receive(_ reply: WatchReply, for request: WatchRequest) {
        switch (reply, request) {
        case (.today(let snapshot), .today) where snapshot.isCurrent(at: Date()):
            expiration?.cancel()
            if let previous = day, previous.lease != snapshot.lease { clear() }
            if day == nil { message = nil }
            day = snapshot
            expiration = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(240)) } catch { return }
                guard let self else { return }
                let check = self.retry != nil || self.busy
                self.clear()
                self.message = check ? "Check the last entry on iPhone." : "Refresh your progress."
            }
        case (.result(.locked), _):
            clear()
            message = "Open Log on iPhone. Turn on Apple Watch in Account and unlock Log."
        case (.result(.expired), _):
            clear()
            message = "Session changed. Check on iPhone before logging again."
        case (.result(.pending), .save(let sample)):
            retry = sample
            message = "Still saving. Check again in a moment."
        case (.result(let outcome), .save(let sample)) where outcome == .saved || outcome == .queued:
            retry = nil
            if outcome == .queued { message = "Saved on iPhone. Sync pending." }
            else { message = sample.kind == .water ? "Water logged." : "Weight logged." }
            refresh()
        default:
            retry = nil
            message = "Couldn’t confirm. Check Log on iPhone."
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            if !WCSession.default.isReachable {
                self.clear()
                self.message = "Check Log on iPhone."
            } else if self.day == nil { self.refresh() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        let revoke = context["invalidate"] != nil
        Task { @MainActor in
            if revoke { self.clear() }
            if self.retry == nil { self.refresh() }
        }
    }
}
