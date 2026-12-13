import UIKit
import BackgroundTasks
import LogActivity
import LogCore
import LogUI
import LogHealth
import LogWhoop

enum LogTab: Int, CaseIterable {
    case today, meds, trends, log, sleep

    var id: String { ["today", "meds", "trends", "log", "sleep"][rawValue] }
    var title: String { ["Today", "Meds", "Trends", "Log", "Sleep"][rawValue] }
    var symbol: String {
        switch self {
        case .today: return "calendar"
        case .meds: return "syringe"
        case .trends: return "chart.xyaxis.line"
        case .log: return "plus.circle"
        case .sleep: return "bed.double.fill"
        }
    }
}

// MARK: - Tabs

final class ShellTabBarController: UITabBarController, UITabBarControllerDelegate {
    private var store: LogStore { LogStore.shared }
    private weak var lockScreen: UIViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        delegate = self

        let hosts: [UIViewController] = LogTab.allCases.map { tab in
            let host = NativeScreens.make(tab.id, store: store)!
            host.view.backgroundColor = .systemGroupedBackground
            let image = UIImage(systemName: tab.symbol) ?? UIImage(systemName: "circle")
            host.tabBarItem = UITabBarItem(title: tab.title, image: image, tag: tab.rawValue)
            return host
        }
        setViewControllers(hosts, animated: false)
        TodayTabs.onSelect = { [weak self] index in
            guard let self, let vcs = self.viewControllers, index >= 0, index < vcs.count else { return }
            self.selectedIndex = index
        }
        tabBar.tintColor = .systemBlue // matches LogColor.accent
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior = .onScrollDown
        }
        #endif

        store.healthSync = { days in
            async let apple = NativeHealthSync.shared.sync(days: days)
            async let whoop = WhoopClient.shared.catchUpOffloadIfNeeded()
            _ = await (apple, whoop)
        }
        store.onLockChange = { [weak self] locked in self?.nativeLockChanged(locked) }
        store.onDataChange = { [weak self] in self?.gateChanged() }
        ReminderProbe.install(on: view)
        ReminderScheduler.shared.bind()

        var start = 0
        #if DEBUG
        if let demo = store.demoTab, let tab = LogTab.allCases.first(where: { $0.id == demo }) { start = tab.rawValue }
        #endif
        selectedIndex = start

        Task { await store.start() }
        // Cover cached content on cold launch before viewDidAppear presents Face ID.
        if AppLock.enabled, !store.isLocked, !store.isDemo {
            showPrivacyCover()
        }
        // Refresh on foreground return, after writes, and every 5 minutes while open (ETag/304 skips unchanged data).
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    }

    // Tapping the tab you're on goes back to its main page, then to the top.
    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        if viewController === selectedViewController { TabReselect.handle(viewController) }
        return true
    }

    private var refreshTimer: Timer?
    private var leftAt: Date?
    private var appUnlockedOnce = false
    private weak var appLock: UIViewController?
    private var privacyCover: UIVisualEffectView?
    private var presentingLock = false

    @objc private func appWillEnterForeground() {
        Task { await store.refresh(syncHealth: true) }
        ReminderScheduler.shared.reschedule(store.dashboard)
        // Face ID after a minute away (Account > Require Face ID).
        if AppLock.enabled, !store.isLocked, !store.isDemo, let left = leftAt, Date().timeIntervalSince(left) > 60 {
            presentAppLock()
        }
    }

    private func presentAppLock() {
        guard appLock == nil else { return }
        let cover = NativeScreens.makeAppLock { [weak self] in
            self?.appUnlockedOnce = true
            WatchBridge.shared.unlocked = true
            self?.appLock?.dismiss(animated: true)
            self?.appLock = nil
            self?.removePrivacyCover()
        }
        appLock = cover
        var top: UIViewController = self
        while let presented = top.presentedViewController { top = presented }
        top.present(cover, animated: false)
    }

    private func showPrivacyCover() {
        guard privacyCover == nil, appLock == nil, AppLock.enabled, !store.isLocked, !store.isDemo else { return }
        let host: UIView = view.window ?? view
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        blur.frame = host.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(blur)
        privacyCover = blur
    }

    private func removePrivacyCover() {
        privacyCover?.removeFromSuperview()
        privacyCover = nil
    }

    @objc private func appDidBecomeActive() {
        WatchBridge.shared.unlocked = appLock == nil && appUnlockedOnce
        if appLock == nil && (appUnlockedOnce || !AppLock.enabled || store.isLocked || store.isDemo) {
            removePrivacyCover()
        }
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            Task { @MainActor in await LogStore.shared.refresh() }
        }
    }

    @objc private func appWillResignActive() {
        WatchBridge.shared.unlocked = false
        refreshTimer?.invalidate()
        refreshTimer = nil
        if appLock == nil { leftAt = Date() }
        showPrivacyCover()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        ReminderProbe.install(on: view)
        if store.isLocked || store.needsOnboarding {
            presentLock()
        } else if AppLock.enabled, !store.isDemo, !appUnlockedOnce {
            presentAppLock()
        }
    }

    /// New data: a new account shows first-run setup until it's done.
    private func gateChanged() {
        WatchBridge.shared.progressChanged()
        if store.isLocked || store.needsOnboarding { presentLock() } else { dismissLock() }
    }

    private func nativeLockChanged(_ locked: Bool) {
        WatchBridge.shared.unlocked = !locked
        WatchBridge.shared.invalidate()
        if locked {
            appUnlockedOnce = false
            removePrivacyCover()
            store.cancelWearableCatchUp()
            BGTaskScheduler.shared.cancelAllTaskRequests()
            HomeWidgets.clear()
            WhoopClient.shared.signOut()
            HealthSyncStatus.resetSaved()
            Task { await HungerActivity.endAll() }
            presentLock()
        } else {
            appUnlockedOnce = true
            dismissLock()
            Task { await store.start() }
        }
    }

    private func presentLock() {
        guard lockScreen == nil, !presentingLock, view.window != nil, store.isLocked || store.needsOnboarding else { return }
        let show = { [weak self] in
            guard let self else { return }
            self.presentingLock = false
            guard self.lockScreen == nil, self.view.window != nil,
                  self.store.isLocked || self.store.needsOnboarding else { return }
            let lock = NativeScreens.makeLockScreen(store: self.store)
            self.lockScreen = lock
            self.present(lock, animated: false)
        }
        if presentedViewController != nil {
            presentingLock = true
            dismiss(animated: false, completion: show)
        } else {
            show()
        }
    }

    private func dismissLock() {
        guard let lock = lockScreen, !store.needsOnboarding, !store.isLocked else { return }
        lock.dismiss(animated: true)
        lockScreen = nil
    }
}
