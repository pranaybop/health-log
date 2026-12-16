import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import LogCore

/// Each section's numbers are worked out once per payload (TrendsCache), not on every render.
public struct TrendsScreen: View {
    #if DEBUG && targetEnvironment(simulator) && LOG_HOT_RELOAD
    @ObservedObject private var hotReload = HotReload.shared
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LogStore.self) var store
    @AppStorage("log.trendsSection") var savedSection: String = "weight"
    @State var picked: String? = nil
    @State var cache = TrendsCache()
    @State var didDebugScroll = false
    @State var pendingCard: String?
    @State var routeTick = 0
    #if os(macOS)
    private let fixedSection: String?
    private let customTitle: String?
    #endif

    public init() {
        #if os(macOS)
        self.fixedSection = nil
        self.customTitle = nil
        #endif
    }

    #if os(macOS)
    public init(fixedSection: String, title: String) {
        self.fixedSection = TrSection.normalize(fixedSection)
        self.customTitle = title
    }
    #endif

    var active: String {
        #if os(macOS)
        if let fixedSection { return fixedSection }
        #endif
        return TrSection.normalize(picked ?? store.demoSection ?? savedSection)
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScreenScaffold(scaffoldTitle) {
                #if os(macOS)
                if fixedSection == nil {
                    TrSectionPicker(active: active) { id in select(id, proxy: proxy) }
                        .id("trends-top")
                } else {
                    Color.clear.frame(height: 0).id("trends-top")
                }
                #else
                TrSectionPicker(active: active) { id in select(id, proxy: proxy) }
                    .id("trends-top")
                #endif
                if let d = store.dashboard {
                    if active == "weight", !d.hasTrendRecords {
                        ContentUnavailableView("No trends yet", systemImage: "chart.xyaxis.line",
                                               description: Text("Log a meal or weigh-in, or sync Apple Health, to start seeing trends."))
                    } else {
                        section(d)
                    }
                } else if let error = store.errorMessage {
                    ContentUnavailableView {
                        Label("Couldn’t load trends", systemImage: "arrow.clockwise.circle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try again") { Task { await store.refresh() } }
                            .disabled(store.isRefreshing)
                    }
                } else {
                    ProgressView("Loading trends…").frame(maxWidth: .infinity).padding()
                }
            }
            .task(id: store.dataTime) { await debugScroll(proxy) }
            .onAppear { openPending() }
            .onReceive(NotificationCenter.default.publisher(for: TrendsRouter.opened)) { _ in openPending() }
            .onChange(of: routeTick) { _, _ in
                guard let card = pendingCard else { return }
                pendingCard = nil
                DispatchQueue.main.async {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(card, anchor: .top) }
                }
            }
        }
    }

    /// `onChange` runs after the section is in the tree. The tick covers opening a card on the section already shown.
    func openPending() {
        guard let target = TrendsRouter.pending else { return }
        TrendsRouter.pending = nil
        picked = target.section
        savedSection = target.section
        pendingCard = target.card
        if target.card != nil { routeTick += 1 }
    }

    func select(_ id: String, proxy: ScrollViewProxy) {
        guard id != active else { return }
        picked = id
        savedSection = id
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo("trends-top", anchor: .top) }
    }

    private var scaffoldTitle: String {
        #if os(macOS)
        return customTitle ?? "Trends"
        #else
        return "Trends"
        #endif
    }

    @ViewBuilder
    func section(_ d: Dashboard) -> some View {
        let now = TodayDebug.now ?? Date()
        let stamp = "\(store.dataTime?.timeIntervalSince1970 ?? 0)|\(LogTime.today(now))|\(LogTime.foodDayKey(now))"
        let t = TrendsCalc.targets(d)
        let targets = TrTargets(calories: t.calories, protein: t.protein)
        let open: (String, String?) -> Void = { id, card in
            if id == "meds" {
                #if os(macOS)
                if let route = MacWorkspaceRouter.onOpenMeds { route() } else { TodayTabs.select(1) }
                #else
                TodayTabs.select(1)
                #endif
            } else {
                let normalized = TrSection.normalize(id)
                #if os(macOS)
                if let route = MacWorkspaceRouter.onOpenTrendsSection {
                    route(normalized, card)
                    return
                } else {
                    picked = normalized
                    savedSection = normalized
                }
                #else
                picked = normalized
                savedSection = normalized
                #endif
                pendingCard = card ?? "trends-top"
                routeTick += 1
            }
        }
        switch active {
        case "labs":
            TrLabsSectionView()
        case "food":
            TrFoodSectionView(m: cache.get("food", stamp: stamp) { TrFoodModel(d, now: now) })
        case "body":
            TrBodySectionView(m: cache.get("body", stamp: stamp) { TrBodyModel(d, now: now) }, canSync: !store.isDemo)
        case "training":
            TrTrainingSectionView(m: cache.get("training", stamp: stamp) { TrTrainingModel(d, now: now) })
        default:
            #if os(macOS)
            TrWeightSectionView(
                m: cache.get("weight", stamp: stamp) {
                    TrWeightSection(
                        tiles: TrendsCalc.summary(d, now: now, calorieTarget: targets.calories, proteinTarget: targets.protein),
                        weight: TrWeightModel(d, now: now),
                        stall: TrendsCalc.stallCheck(d, now: now),
                        body: TrendsCalc.bodyComp(d)
                    )
                },
                photos: d.progressPhotos,
                prediction: d.mlPrediction,
                open: open
            )
            #else
            TrForecastCard(prediction: d.mlPrediction)
            TrWeightSectionView(
                m: cache.get("weight", stamp: stamp) {
                    TrWeightSection(
                        tiles: TrendsCalc.summary(d, now: now, calorieTarget: targets.calories, proteinTarget: targets.protein),
                        weight: TrWeightModel(d, now: now),
                        stall: TrendsCalc.stallCheck(d, now: now),
                        body: TrendsCalc.bodyComp(d)
                    )
                },
                photos: d.progressPhotos,
                open: open
            )
            #endif
        }
    }

    /// Debug builds: `-scrollTo <card id>` scrolls to a card for the CI screenshots.
    func debugScroll(_ proxy: ScrollViewProxy) async {
        #if DEBUG
        guard !didDebugScroll, store.dashboard != nil, let target = TodayDebug.scrollTo else { return }
        didDebugScroll = true
        try? await Task.sleep(nanoseconds: 900_000_000)
        proxy.scrollTo(target, anchor: .top)
        #endif
    }
}

/// The section chips: a sideways-scrolling row that keeps the chosen one in view.
struct TrSectionPicker: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var active: String
    var onPick: (String) -> Void

    var body: some View {
        ScrollViewReader { p in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(TrSection.all) { s in
                        let on = s.id == active
                        Button { onPick(s.id) } label: {
                            Text(s.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(on ? Color.white : LogColor.ink)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(on ? LogColor.accent : LogColor.surface, in: Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(on ? Color.clear : LogColor.cardBorder.opacity(0.65), lineWidth: 0.75)
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id("chip-\(s.id)")
                        .accessibilityAddTraits(on ? [.isSelected] : [])
                    }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: active)
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
            .onAppear { p.scrollTo("chip-\(active)", anchor: .center) }
            .onChange(of: active) { _, v in withAnimation(reduceMotion ? nil : .default) { p.scrollTo("chip-\(v)", anchor: .center) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trends sections")
    }
}

/// Opens a Trends section (and optionally scrolls to a card) from another tab or a widget.
enum TrendsRouter {
    static let opened = Notification.Name("logTrendsOpened")

    struct Target {
        var section: String
        var card: String?
    }

    /// Section and card until TrendsScreen consumes them.
    static var pending: Target?

    @MainActor
    static func open(_ section: String, card: String? = nil) {
        if section == "meds" {
            TodayTabs.select(1)
            return
        }
        let target = TrSection.normalize(section)
        UserDefaults.standard.set(target, forKey: "log.trendsSection")
        pending = Target(section: target, card: card)
        TodayTabs.select(2)
        NotificationCenter.default.post(name: opened, object: nil)
    }
}

/// Links from the Home and Lock Screen widgets: pranaybop-log://today, pranaybop-log://trends/<section>.
public enum DeepLink {
    public static let scheme = "pranaybop-log"

    public static func handles(_ url: URL) -> Bool { url.scheme?.lowercased() == scheme }

    @MainActor
    public static func open(_ url: URL) {
        guard handles(url) else { return }
        switch url.host?.lowercased() {
        case "trends":
            let section = url.pathComponents.dropFirst().first ?? "weight"
            TrendsRouter.open(section, card: section == "body" ? "readiness" : nil)
        case "meds":
            TodayTabs.select(1)
        case "log":
            TodayTabs.select(3)
        default:
            TodayTabs.select(0)
        }
    }
}
