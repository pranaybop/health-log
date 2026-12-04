import UIKit
import LogActivity
import LogCore
import LogUI
import LogHealth

enum LogTab: Int, CaseIterable {
    case today, meds, trends, log

    var id: String { ["today", "meds", "trends", "log"][rawValue] }
    var title: String { ["Today", "Meds", "Trends", "Log"][rawValue] }
    var symbol: String {
        switch self {
        case .today: return "calendar"
        case .meds: return "syringe"
        case .trends: return "chart.xyaxis.line"
        case .log: return "plus.circle"
        }
    }
}

// MARK: - Tabs

final class ShellTabBarController: UITabBarController {
    private var store: LogStore { LogStore.shared }
    private weak var lockScreen: UIViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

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

        store.healthSync = { days in _ = await NativeHealthSync.shared.sync(days: days) }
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
        // Refresh on foreground return and every 5 minutes while open (ETag/304 skips unchanged data).
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    }

    private var refreshTimer: Timer?
    private var leftAt: Date?
    private var appUnlockedOnce = false
    private weak var appLock: UIViewController?
    private var privacyCover: UIVisualEffectView?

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
            self?.removePrivacyCover()
            // Sign-in is presented on this cover. Dismissing the cover dismisses it too.
            if let cover = self?.appLock, self?.lockScreen?.presentingViewController === cover { return }
            self?.appLock?.dismiss(animated: true)
            self?.appLock = nil
        }
        appLock = cover
        var top: UIViewController = self
        while let presented = top.presentedViewController { top = presented }
        top.present(cover, animated: false)
    }

    private func showPrivacyCover() {
        guard privacyCover == nil, appLock == nil, AppLock.enabled, !store.isLocked, !store.isDemo,
              let window = view.window else { return }
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        blur.frame = window.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(blur)
        privacyCover = blur
    }

    private func removePrivacyCover() {
        privacyCover?.removeFromSuperview()
        privacyCover = nil
    }

    @objc private func appDidBecomeActive() {
        removePrivacyCover()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            Task { @MainActor in await LogStore.shared.refresh() }
        }
    }

    @objc private func appWillResignActive() {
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
        if store.isLocked || store.needsOnboarding { presentLock() } else { dismissLock() }
    }

    private func nativeLockChanged(_ locked: Bool) {
        if locked {
            appUnlockedOnce = false
            removePrivacyCover()
            HomeWidgets.clear()
            Task { await HungerActivity.endAll() }
            presentLock()
        } else {
            appUnlockedOnce = true
            dismissLock()
            Task { await store.start() }
        }
    }

    private func presentLock() {
        guard lockScreen == nil, view.window != nil else { return }
        let lock = NativeScreens.makeLockScreen(store: store)
        var top: UIViewController = self
        while let presented = top.presentedViewController { top = presented }
        top.present(lock, animated: false)
        if lock.presentingViewController != nil { lockScreen = lock }
    }

    private func dismissLock() {
        guard let lock = lockScreen, !store.needsOnboarding, !store.isLocked else { return }
        if let cover = appLock, lock.presentingViewController === cover {
            appLock = nil
            cover.dismiss(animated: true)
        } else {
            lock.dismiss(animated: true)
        }
        lockScreen = nil
    }
}
