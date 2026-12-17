import AppKit
import Observation
import SwiftUI
import LogActivity
import LogCore
import LogUI

/// AppKit-managed menu bar icon and popover.
///
/// Uses `NSStatusBar` + `NSPopover` directly rather than SwiftUI's `MenuBarExtra(isInserted:)`,
/// which can enter a `NSSceneStatusItem._setVisible` / `NSStatusBarButtonCell.setTitle:` infinite
/// RunLoop feedback loop on macOS 26/27 when bound to `@AppStorage` alongside other scenes.
@MainActor
final class MacStatusBarController: NSObject {
    static let shared = MacStatusBarController()
    static let preferenceKey = "log.mac.showMenuBar"

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var lastTitle: String?
    private var observing = false
    private let iconImage: NSImage?

    private override init() {
        let img = NSImage(systemSymbolName: "heart.text.clipboard", accessibilityDescription: "Log")
        img?.isTemplate = true
        self.iconImage = img
        super.init()
    }

    var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: Self.preferenceKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: Self.preferenceKey)
    }

    func start() {
        setEnabled(isEnabled)
        startObservingStore()
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.preferenceKey)
        if enabled {
            installStatusItemIfNeeded()
            refreshTitle()
        } else {
            removeStatusItem()
        }
    }

    func refreshTitle() {
        guard let button = statusItem?.button else { return }
        let title = Self.formattedTitle(for: LogStore.shared)
        guard title != lastTitle else { return }
        lastTitle = title
        button.title = title.isEmpty ? "" : " \(title)"
    }

    static func formattedTitle(for store: LogStore) -> String {
        guard !store.isLocked, let d = store.dashboard else { return "" }
        let snap = WidgetSnapshot.make(d)
        guard let target = snap.calorieTarget else { return "" }
        let left = Int((target - (snap.calories ?? 0)).rounded())
        return "\(left) kcal"
    }

    private func installStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = iconImage
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        statusItem = item
        lastTitle = nil
    }

    private func removeStatusItem() {
        popover?.performClose(nil)
        popover = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        lastTitle = nil
    }

    private func startObservingStore() {
        guard !observing else { return }
        observing = true
        observeNextChange()
    }

    private func observeNextChange() {
        guard observing else { return }
        let store = LogStore.shared
        withObservationTracking {
            _ = store.isLocked
            _ = store.dashboard
        } onChange: { [weak self] in
            // Always hop off the current mutation/layout cycle before touching AppKit.
            DispatchQueue.main.async {
                guard let self, self.observing else { return }
                self.refreshTitle()
                self.observeNextChange()
            }
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem?.button else { return }
        if let pop = popover, pop.isShown {
            pop.performClose(sender)
            return
        }
        let pop = popover ?? makePopover()
        popover = pop
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
    }

    private func makePopover() -> NSPopover {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        let root = MacMenuBarView(
            shell: MacShellState.shared,
            onDismiss: { [weak pop] in pop?.performClose(nil) }
        )
        .environment(LogStore.shared)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = .preferredContentSize
        pop.contentViewController = host
        return pop
    }
}

struct MacMenuBarView: View {
    var shell: MacShellState
    var onDismiss: () -> Void = {}
    @Environment(LogStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Log")
                    .font(.headline)
                Spacer()
                if store.isRefreshing {
                    ProgressView().controlSize(.small)
                }
            }

            if store.isLocked || store.needsOnboarding {
                Text("Open Log to sign in to your account.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let d = store.dashboard {
                let snap = WidgetSnapshot.make(d)
                snapshotCard(snap)
            } else {
                Text("Loading today's summary…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 8) {
                Button("Open Log") {
                    onDismiss()
                    shell.openMainWindow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if !store.isLocked && !store.needsOnboarding {
                    Button("Log Meal") {
                        onDismiss()
                        shell.openMainWindow()
                        shell.showMealSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer()

                Button {
                    shell.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh")

                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    @ViewBuilder
    private func snapshotCard(_ s: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let target = s.calorieTarget, target > 0 {
                let eaten = s.calories ?? 0
                let remain = target - eaten
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Calories left")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Fmt.num(remain)) kcal")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                    }
                    ProgressView(value: min(1, max(0, eaten / target)))
                        .tint(LogColor.ringCalories)
                }
            }

            if let pTarget = s.proteinTarget, pTarget > 0 {
                let protein = s.protein ?? 0
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Protein")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Fmt.num(protein)) / \(Fmt.num(pTarget)) g")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                    ProgressView(value: min(1, max(0, protein / pTarget)))
                        .tint(LogColor.macroProtein)
                }
            }

            HStack(spacing: 12) {
                if let trend = s.trend {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Weight")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("\(Fmt.num(trend, 1)) lb")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                    }
                }
                if let r = s.readiness {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Readiness")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("\(Fmt.num(r, 1)) · \(s.readinessBand ?? "")")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}
