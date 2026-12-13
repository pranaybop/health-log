import UIKit
import LogCore
import LogUI
@preconcurrency import WatchConnectivity

/// Receive only live, interactive requests from the paired watch. Application
/// context carries an invalidation signal, never health data or credentials.
@MainActor
final class WatchBridge: NSObject, WCSessionDelegate {
    static let shared = WatchBridge()
    private var gate = WatchGate()
    var unlocked = false {
        didSet { if oldValue && !unlocked && AppLock.enabled { invalidate() } }
    }

    func activate() {
        guard WCSession.isSupported(), !LogStore.shared.isDemo else { return }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(invalidate), name: WatchSharing.changed, object: nil)
        center.addObserver(self, selector: #selector(progressChanged), name: .logHydrationChanged, object: nil)
        center.addObserver(self, selector: #selector(invalidate), name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    @objc func invalidate() {
        gate.invalidate()
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.activationState == .activated, session.isPaired, session.isWatchAppInstalled {
            try? session.updateApplicationContext(["invalidate": UUID().uuidString])
        }
    }

    @objc func progressChanged() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        guard currentScope != nil else { invalidate(); return }
        try? WCSession.default.updateApplicationContext(["changed": UUID().uuidString])
    }

    private var currentScope: String? {
        let app = UIApplication.shared
        let store = LogStore.shared
        guard !store.isDemo, !store.isLocked, !store.needsOnboarding,
              app.isProtectedDataAvailable,
              !AppLock.enabled || (unlocked && app.applicationState == .active),
              WCSession.default.activationState == .activated,
              WCSession.default.isPaired, WCSession.default.isWatchAppInstalled,
              WatchSharing.allowed(scope: store.diaryScope)
        else { return nil }
        return store.diaryScope
    }

    private func receive(_ data: Data) async -> WatchReply {
        guard data.count <= 1024, let request = try? JSONDecoder().decode(WatchRequest.self, from: data)
        else { return .result(.invalid) }
        guard let scope = currentScope else {
            gate.invalidate()
            return .result(.locked)
        }
        let now = Date()
        let store = LogStore.shared
        switch request {
        case .today:
            let foodKey = LogTime.foodDayKey(now)
            let totals = store.dashboard.flatMap { Analytics.totals(on: foodKey, $0) }
            let targets = store.dashboard.map { Analytics.targets($0) }
            let previous = store.dashboard.flatMap { Analytics.smoothWeights($0).last?.lb }
            let water = try? HydrationJournal.shared.drinks(scope: scope)
                .filter { $0.day == LogTime.dayKey(now) }.reduce(0.0) { $0 + $1.ounces }
            return .today(WatchDay(
                lease: gate.begin(scope: scope, now: now), reading: now,
                foodDate: LogTime.shortDate(key: foodKey),
                calories: totals?.calories, calorieGoal: targets?.calories,
                protein: totals?.proteinG, proteinGoal: targets?.protein,
                waterOz: water, waterGoal: try? HydrationJournal.shared.goal(scope: scope), lastWeight: previous,
                cached: store.fromCache || store.refreshFailed || store.dashboard == nil
            ))
        case .save(let sample):
            if case .reply(let outcome) = gate.admit(sample, scope: scope, now: now) {
                return .result(outcome)
            }
            let result: WatchOutcome
            do {
                switch sample.kind {
                case .water:
                    try HydrationJournal.shared.log(ounces: sample.amount, at: sample.timestamp, id: sample.id, scope: scope)
                    result = .saved
                case .weight:
                    let response = try await store.write("weigh_in", [
                        "request_id": sample.id.uuidString,
                        "measured_at": ISO8601DateFormatter().string(from: sample.timestamp),
                        "weight_lb": sample.amount
                    ])
                    if response["queued"] as? Bool == true { result = .queued }
                    else { result = response["ok"] as? Bool == true ? .saved : .unconfirmed }
                }
            } catch {
                // A transport error may follow a successful write. Do not silently submit it again.
                result = .unconfirmed
            }
            guard currentScope == scope else { return .result(.locked) }
            gate.finish(sample, outcome: result)
            return .result(result)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        Task { @MainActor in
            let reply = await self.receive(data)
            replyHandler((try? JSONEncoder().encode(reply)) ?? Data())
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in self.invalidate() }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in
            self.invalidate()
            WCSession.default.activate()
        }
    }
}
