import SwiftUI
import LogCore
import LogHealth

public struct TodayScreen: View {
    #if DEBUG && targetEnvironment(simulator) && LOG_HOT_RELOAD
    @ObservedObject private var hotReload = HotReload.shared
    #endif
    @Environment(LogStore.self) private var store

    @State private var dayOffset = TodayDebug.dayOffset
    @State private var scrolledOffset: Int? = TodayDebug.dayOffset
    @State private var windowCenter = TodayDebug.dayOffset
    @State private var editTargets = TodayDebug.open == "targets"
    @State private var targetsMessage: MLMessage?
    @State private var effectOpen = TodayDebug.open == "effect"
    @State private var checkinDay: CheckinDay?
    @State private var monthOpen = false
    @State private var showAccount = false
    @State private var showSleep = false
    @State private var showWeighIn = false
    @State private var toast: ToastItem?
    @State private var busy = false
    @State private var saves = 0
    @State private var debugDone = false

    public init() {}

    private var now: Date { TodayDebug.now ?? Date() }

    public var body: some View {
        let model: TodayModel? = store.dashboard.map { TodayModelCache.model(for: $0, offset: dayOffset, now: now) }
        VStack(spacing: 0) {
            #if !os(macOS)
            TodayPinnedHeader(
                dayLabel: model.map { TrendsCalc.dayTitle($0.key, now: $0.now) } ?? "Today",
                dateText: model.map { LogTime.shortDate(key: $0.key) } ?? LogTime.shortDate(now),
                isToday: model?.isToday ?? true,
                statusBadge: headerStatusBadge,
                displayName: store.dashboard?.profile?.displayName,
                openMonth: { if model != nil { monthOpen = true } },
                jumpToday: { if let model { go(to: 0, model) } },
                openAccount: { showAccount = true }
            )
            #endif
            if let dashboard = store.dashboard, let model {
                #if os(macOS)
                dayPage(model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                #else
                dayPager(dashboard: dashboard, current: model)
                #endif
            } else {
                ScrollView {
                    loading
                        .padding(.horizontal, LogMetric.gutter)
                        .padding(.bottom, 24)
                }
                .refreshable { await store.refresh(syncHealth: true) }
            }
        }
        .background(LogColor.bg.ignoresSafeArea())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #else
        .navigationTitle(model.map { TrendsCalc.dayTitle($0.key, now: $0.now) } ?? "Today")
        .navigationSubtitle(macSubtitle(model))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                macDateControls(model: model)
            }
        }
        #endif
        .overlay(alignment: .top) { toastView.padding(.top, 52) }
        .task(id: store.dataTime) { await store.refreshOffice() }
        .sheet(isPresented: $showAccount) {
            AccountSheet()
                .environment(store)
                #if os(macOS)
                .macSheetSize(width: 540, height: 640)
                #endif
        }
        .sheet(item: $checkinDay) { day in
            checkinSheet(day)
                #if os(macOS)
                .macSheetSize(width: 480, height: 540)
                #endif
        }
        .sheet(isPresented: $showSleep) {
            SleepDetailSheet()
                .environment(store)
                #if os(macOS)
                .macSheetSize(width: 560, height: 620)
                #endif
        }
        .sheet(isPresented: $showWeighIn) {
            QuickWeighInSheet()
                .environment(store)
                #if os(macOS)
                .macSheetSize(width: 460, height: 420)
                #endif
        }
        .sheet(isPresented: $monthOpen) {
            if let model {
                TodayMonthPicker(key: model.key, earliest: model.earliest, today: model.today) { k in
                    go(to: LogTime.dayDiff(k, model.today), model)
                }
                #if os(macOS)
                .macSheetSize(width: 440, height: 460)
                #endif
            }
        }
        .sensoryFeedback(.selection, trigger: dayOffset)
        .sensoryFeedback(.success, trigger: saves)
        .onAppear { openCheckinReminder() }
        .onReceive(NotificationCenter.default.publisher(for: ReminderRouter.opened)) { _ in openCheckinReminder() }
    }

    #if os(macOS)
    private func macSubtitle(_ model: TodayModel?) -> String {
        var bits: [String] = []
        bits.append(model.map { LogTime.shortDate(key: $0.key) } ?? LogTime.shortDate(now))
        if let badge = headerStatusBadge {
            bits.append(badge.text)
        } else if let t = store.dataTime {
            bits.append("Updated \(LogTime.time(t))")
        }
        return bits.joined(separator: " · ")
    }

    @ViewBuilder
    private func macDateControls(model: TodayModel?) -> some View {
        let canPrev = model.map { $0.offset > $0.minOffset } ?? false
        let canNext = model.map { $0.offset < 0 } ?? false
        let isToday = model?.isToday ?? true
        let dateText = model.map { LogTime.shortDate(key: $0.key) } ?? LogTime.shortDate(now)

        HStack(spacing: 4) {
            Button {
                if let model { go(to: model.offset - 1, model) }
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!canPrev)
            .help("Previous day")

            Button {
                if model != nil { monthOpen = true }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                    Text(dateText)
                        .monospacedDigit()
                }
            }
            .help("Jump to date")

            Button {
                if let model { go(to: model.offset + 1, model) }
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!canNext)
            .help("Next day")

            if !isToday {
                Button("Today") {
                    if let model { go(to: 0, model) }
                }
                .help("Back to today")
            }
        }
    }
    #endif

    private var headerStatusBadge: TodayPinnedHeader.StatusBadge? {
        if store.refreshFailed {
            let waiting = store.pendingCount
            return .init(text: waiting > 0 ? "Offline · \(waiting) queued" : "Offline", isError: true)
        }
        if store.pendingCount > 0 { return .init(text: "\(store.pendingCount) queued", isError: false) }
        if store.isRefreshing { return .init(text: "Syncing", isError: false) }
        return nil
    }

    private func openCheckinReminder() {
        guard ReminderRouter.pending == "checkin" else { return }
        ReminderRouter.pending = nil
        let key = LogTime.today(now)
        checkinDay = CheckinDay(key: key, isToday: true)
    }

    // MARK: Layout

    private func dayPager(dashboard: Dashboard, current: TodayModel) -> some View {
        let range = TodayPagerWindow.range(minOffset: current.minOffset, selected: windowCenter)
        let offsets = Array(range)
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 16) {
                ForEach(offsets, id: \.self) { offset in
                    let pageModel = TodayModelCache.model(for: dashboard, offset: offset, now: now)
                    dayPage(pageModel)
                        .containerRelativeFrame(.horizontal)
                        .id(offset)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $scrolledOffset)
        .defaultScrollAnchor(TodayDebug.dayOffset == 0 ? .trailing : .center)
        .background(LogColor.bg)
        .onChange(of: scrolledOffset) { _, newValue in
            guard let newOffset = newValue else { return }
            let clamped = max(current.minOffset, min(0, newOffset))
            if clamped != dayOffset {
                dayOffset = clamped
                editTargets = false
                targetsMessage = nil
                toast = nil
            }
            if TodayPagerWindow.needsShift(current: range, minOffset: current.minOffset, selected: clamped) {
                windowCenter = clamped
            }
        }
        .accessibilityAction(named: "Previous day") { go(to: current.offset - 1, current) }
        .accessibilityAction(named: "Next day") { go(to: current.offset + 1, current) }
    }

    private func dayPage(_ m: TodayModel) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: LogMetric.stack) {
                    dayBody(m, scrollTo: { id in
                        withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo(id, anchor: .top) }
                    })
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                #if os(macOS)
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 28)
                #else
                .padding(.horizontal, LogMetric.gutter)
                .padding(.top, 4)
                .padding(.bottom, 16)
                #endif
            }
            .refreshable { await store.refresh(syncHealth: true) }
            .task(id: m.offset == dayOffset) {
                if m.offset == dayOffset {
                    await debugStart(proxy, m)
                }
            }
        }
    }

    private func dayBody(_ m: TodayModel, scrollTo: @escaping (String) -> Void) -> some View {
        let readiness = ReadinessCache.day(m.key, in: m.d, now: m.now)
        return VStack(alignment: .leading, spacing: LogMetric.stack) {
            if m.isToday {
                RejectedSavesNotice()
                #if os(macOS)
                HStack(alignment: .center, spacing: 10) {
                    Text(TodayHeroMetrics.makeGreeting(m))
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(LogColor.ink)
                    Spacer(minLength: 12)
                    MacQuickPillButton(title: "Weigh in", icon: "scalemass") {
                        showWeighIn = true
                    }
                    MacQuickPillButton(title: "Check in", icon: "checkmark.circle") {
                        checkinDay = CheckinDay(key: m.key, isToday: true)
                    }
                }
                #else
                LogQuickActions(weigh: { showWeighIn = true }, checkIn: {
                    checkinDay = CheckinDay(key: m.key, isToday: true)
                })
                #endif
            } else {
                #if os(macOS)
                Text(TodayHeroMetrics.makeGreeting(m))
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(LogColor.ink)
                #endif
            }
            TodayHeroRings(
                m: m,
                readiness: readiness,
                onTapCalories: { scrollTo("food") },
                onTapReadiness: {
                    #if os(macOS)
                    if let route = MacWorkspaceRouter.onOpenTrendsSection {
                        route("body", "readiness")
                    } else {
                        TrendsRouter.open("body", card: "readiness")
                    }
                    #else
                    TrendsRouter.open("body", card: "readiness")
                    #endif
                },
                onTapSleep: {
                    #if os(macOS)
                    if let route = MacWorkspaceRouter.onOpenSleep {
                        route()
                    } else {
                        showSleep = true
                    }
                    #else
                    showSleep = true
                    #endif
                },
                onTapDrug: {
                    if m.isToday {
                        #if os(macOS)
                        if let route = MacWorkspaceRouter.onOpenMeds {
                            route()
                        } else {
                            TodayTabs.select(1)
                        }
                        #else
                        TodayTabs.select(1)
                        #endif
                    } else {
                        scrollTo("meds")
                    }
                }
            )
            .id("rings")

            #if os(macOS)
            MacTwoColumn(breakpoint: 840) {
                TodaySectionHeader("Nutrition")
                TodayFoodCard(m: m, editing: $editTargets, message: $targetsMessage, save: { c, p in await saveTargets(c, p) })
                    .id("food")
                if m.isToday, let low = UnderEating.check(m.d, now: m.now) {
                    UnderEatingCard(low: low).id("undereating")
                }

                if m.isToday {
                    let showHabits = LogPreferences.shared.showTodayHabits
                    let showWhoop = TodayWhoopCard.shows(dashboard: m.d, dayKey: m.key)
                    let showOffice = LogPreferences.shared.showTodayOffice && store.office != nil
                    if showHabits || showWhoop || showOffice {
                        TodaySectionHeader("Office & Habits")
                        if showHabits {
                            TodayHabitsCard(m: m).id("habits")
                        }
                        if showWhoop {
                            TodayWhoopCard(dashboard: m.d, dayKey: m.key).id("whoop")
                        }
                        if showOffice, let office = store.office {
                            TodayOfficeCard(report: office, now: m.now).id("office")
                        }
                    }
                }
            } trailing: {
                TodaySectionHeader("Weight")
                TodayHero(m: m).id("hero")
                if m.isToday, let hold = GoalCoach.maintenance(m.d, points: m.points) {
                    TodayMaintenanceCard(hold: hold).id("maintenance")
                }
                if m.isToday {
                    TodayPhotoPrompt(d: m.d, now: m.now).id("photo")
                }

                if m.isToday {
                    ForEach(Analytics.regimenStatuses(store.medicationDashboard ?? m.d, now: m.now).filter { $0.dueToday && !$0.loggedToday }, id: \.self) { s in
                        RegimenCard(status: s, compact: true).id("regimen")
                    }
                }
                if TodayCheckinNudge.shows(m) {
                    TodayCheckinNudge(m: m) { checkinDay = CheckinDay(key: m.key, isToday: m.isToday) }.id("checkin")
                }
                if TodayFeelNow.shows(m) {
                    TodayFeelNow(m: m, effectOpen: $effectOpen, busy: busy, send: send).id("feel")
                }
                if m.isToday {
                    TodayRemindersPrompt().id("reminders")
                    TodaySectionHeader("Medication")
                    TodayMedSummary(m: m).id("meds")
                } else {
                    TodaySectionHeader("Medication")
                    Group {
                        if TodayDayMeds.shows(m) {
                            TodayDayMeds(m: m)
                        } else {
                            LogCard { EmptyNote("No medication records for this day.") }
                        }
                    }.id("meds")
                }
            }
            #else
            TodaySectionHeader("Nutrition")
            TodayFoodCard(m: m, editing: $editTargets, message: $targetsMessage, save: { c, p in await saveTargets(c, p) })
                .id("food")
            if m.isToday, let low = UnderEating.check(m.d, now: m.now) {
                UnderEatingCard(low: low).id("undereating")
            }

            TodaySectionHeader("Weight")
            TodayHero(m: m).id("hero")
            if m.isToday, let hold = GoalCoach.maintenance(m.d, points: m.points) {
                TodayMaintenanceCard(hold: hold).id("maintenance")
            }
            if m.isToday {
                TodayPhotoPrompt(d: m.d, now: m.now).id("photo")
            }

            if m.isToday {
                let showHabits = LogPreferences.shared.showTodayHabits
                let showWhoop = TodayWhoopCard.shows(dashboard: m.d, dayKey: m.key)
                let showOffice = LogPreferences.shared.showTodayOffice && store.office != nil
                if showHabits || showWhoop || showOffice {
                    TodaySectionHeader("Office & Habits")
                    if showHabits {
                        TodayHabitsCard(m: m).id("habits")
                    }
                    if showWhoop {
                        TodayWhoopCard(dashboard: m.d, dayKey: m.key).id("whoop")
                    }
                    if showOffice, let office = store.office {
                        TodayOfficeCard(report: office, now: m.now).id("office")
                    }
                }
            }

            Group {
                if m.isToday {
                    ForEach(Analytics.regimenStatuses(store.medicationDashboard ?? m.d, now: m.now).filter { $0.dueToday && !$0.loggedToday }, id: \.self) { s in
                        RegimenCard(status: s, compact: true).id("regimen")
                    }
                }
                if TodayCheckinNudge.shows(m) {
                    TodayCheckinNudge(m: m) { checkinDay = CheckinDay(key: m.key, isToday: m.isToday) }.id("checkin")
                }
                if TodayFeelNow.shows(m) {
                    TodayFeelNow(m: m, effectOpen: $effectOpen, busy: busy, send: send).id("feel")
                }
                if m.isToday {
                    TodayRemindersPrompt().id("reminders")
                    TodaySectionHeader("Medication")
                    TodayMedSummary(m: m).id("meds")
                } else {
                    TodaySectionHeader("Medication")
                    Group {
                        if TodayDayMeds.shows(m) {
                            TodayDayMeds(m: m)
                        } else {
                            LogCard { EmptyNote("No medication records for this day.") }
                        }
                    }.id("meds")
                }
            }
            #endif
        }
    }

    @ViewBuilder private var loading: some View {
        if let error = store.errorMessage {
            LogCard { EmptyNote(error) }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 48)
        }
    }

    // MARK: Moving between days

    /// Go to a day by its offset from today, kept between the first logged day and today.
    private func go(to offset: Int, _ m: TodayModel) {
        let next = max(m.minOffset, min(0, offset))
        guard next != dayOffset else { return }
        let currentRange = TodayPagerWindow.range(minOffset: m.minOffset, selected: windowCenter)
        let animate = currentRange.contains(next) && abs(next - dayOffset) <= 7
        editTargets = false
        targetsMessage = nil
        toast = nil
        if TodayPagerWindow.needsShift(current: currentRange, minOffset: m.minOffset, selected: next) {
            windowCenter = next
        }
        dayOffset = next
        if animate {
            withAnimation(.snappy(duration: 0.3)) { scrolledOffset = next }
        } else {
            scrolledOffset = next
        }
    }

    // MARK: Writes

    private func send(_ action: String, _ payload: [String: Any], _ success: String) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            let result = try await store.write(action, payload)
            if let ok = result["ok"] as? Bool, !ok { throw LogError.server((result["error"] as? String) ?? "write_failed") }
            show(MLMessage(ok: true, text: MLWrite.successText(success, action: action, result: result)))
            saves += 1
            return true
        } catch {
            show(MLMessage(ok: false, text: TodayText.writeError(error, action: action)))
            return false
        }
    }

    private func saveTargets(_ calories: Int?, _ protein: Int?) async -> Bool {
        targetsMessage = nil
        var jobs: [(String, Int)] = []
        if let calories { jobs.append(("calories", calories)) }
        if let protein { jobs.append(("protein", protein)) }
        var failed: String?
        for (kind, target) in jobs {
            do {
                let result = try await store.write("goal_set", ["kind": kind, "target": target])
                if let ok = result["ok"] as? Bool, !ok { throw LogError.server((result["error"] as? String) ?? "write_failed") }
            } catch {
                failed = TodayText.writeError(error)
                break
            }
        }
        if let failed {
            targetsMessage = MLMessage(ok: false, text: failed)
            return false
        } else {
            editTargets = false
            targetsMessage = MLMessage(ok: true, text: "Targets saved to your log.")
            saves += 1
            return true
        }
    }

    // MARK: Toast

    private struct ToastItem: Equatable {
        let id = UUID()
        let message: MLMessage
    }

    private func show(_ message: MLMessage) {
        let item = ToastItem(message: message)
        withAnimation(.snappy) { toast = item }
        AccessibilityNotification.Announcement(message.text).post()
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if toast?.id == item.id {
                withAnimation(.snappy) { toast = nil }
            }
        }
    }

    @ViewBuilder private var toastView: some View {
        if let t = toast {
            Text(t.message.text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(t.message.ok ? LogColor.goodInk : LogColor.critInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(t.message.ok ? LogColor.goodSoft : LogColor.critSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: Color.black.opacity(0.08), radius: 8, y: 2)
                .padding(.horizontal, LogMetric.gutter)
                .padding(.top, 8)
                .onTapGesture { withAnimation(.snappy) { toast = nil } }
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: Check-in sheet

    private struct CheckinDay: Identifiable {
        let key: String
        let isToday: Bool
        var id: String { key }
    }

    private func checkinSheet(_ day: CheckinDay) -> some View {
        NavigationStack {
            ScrollView {
                LogCard {
                    CheckinForm(day: day.key, onSaved: {
                        checkinDay = nil
                        show(MLMessage(ok: true, text: day.isToday ? "Saved today’s check-in." : "Saved the check-in for \(LogTime.shortDate(key: day.key))."))
                        saves += 1
                    })
                }
                .padding(LogMetric.gutter)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LogColor.bg.ignoresSafeArea())
            .navigationTitle(day.isToday ? "Today’s check-in" : "Check-in for \(LogTime.shortDate(key: day.key))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { checkinDay = nil }
                }
            }
        }
        .environment(store)
        .tint(LogColor.link)
    }

    // MARK: Debug launch arguments

    private func debugStart(_ proxy: ScrollViewProxy, _ m: TodayModel?) async {
        guard let m, !debugDone else { return }
        debugDone = true
        if TodayDebug.open == "checkin" { checkinDay = CheckinDay(key: m.key, isToday: m.isToday) }
        if TodayDebug.open == "month" { monthOpen = true }
        guard let id = TodayDebug.scrollTo else { return }
        if !TodayDebug.flag("-uiTest") { try? await Task.sleep(nanoseconds: 800_000_000) }
        proxy.scrollTo(id, anchor: .top)
    }
}

/// Readiness for the last 90 days, worked out once per payload rather than on every redraw.
@MainActor
enum ReadinessCache {
    private static var stamp = ""
    private static var byKey: [String: Readiness.Day] = [:]

    private static func fill(_ d: Dashboard, now: Date) {
        let today = LogTime.today(now)
        let points = d.healthMetrics.reduce(0) { $0 + $1.value.count }
        let s = "\(d.asOf ?? "")|\(d.dailyHealth.count)|\(d.workouts.count)|\(d.weights.count)|\(d.doses.count)|\(points)|\(today)"
        guard s != stamp else { return }
        stamp = s
        byKey = [:]
        for day in Readiness.history(d, now: LogTime.noon(today), days: 90) { byKey[day.key] = day }
    }

    static func day(_ key: String, in d: Dashboard, now: Date = Date()) -> Readiness.Day? {
        fill(d, now: now)
        return byKey[key]
    }
}

/// Caches payload-wide calculations once per dashboard snapshot and caches per-day TodayModels
/// by offset so adjacent day pages render side-by-side at 120 fps during horizontal swiping.
@MainActor
enum TodayModelCache {
    private static var stamp = ""
    private static var shared: TodayShared?
    private static var byOffset: [Int: TodayModel] = [:]

    static func model(for d: Dashboard, offset: Int, now: Date) -> TodayModel {
        let key = "\(d.asOf ?? "")|\(d.weights.count)|\(d.meals.count)|\(d.doses.count)|\(d.foodThoughts.count)|\(d.sideEffects.count)|\(d.checkins.count)|\(d.dailyTotals.count)|\(d.goals.count)|\(LogTime.today(now))|\(Int(now.timeIntervalSince1970 / 60))"
        if key != stamp {
            stamp = key
            shared = TodayShared(d, now: now)
            byOffset.removeAll(keepingCapacity: true)
        }
        let s = shared ?? TodayShared(d, now: now)
        let clamped = max(s.minOffset, min(0, offset))
        if let hit = byOffset[clamped] { return hit }
        if byOffset.count >= 48 { byOffset.removeAll(keepingCapacity: true) }
        let m = TodayModel(shared: s, offset: clamped)
        byOffset[clamped] = m
        return m
    }
}

/// Payload-wide Today metrics computed once per dashboard snapshot and reused across swiped days.
struct TodayShared {
    let d: Dashboard
    let now: Date
    let today: String
    let earliest: String
    let minOffset: Int
    let points: [WeightPoint]
    let journey: WeightJourney?
    let pace: WeightPace?
    let caloriePlan: CaloriePlan?
    let targets: TodayTargets

    init(_ d: Dashboard, now: Date) {
        self.d = d
        self.now = now
        let today = LogTime.today(now)
        self.today = today
        let earliest = Analytics.earliestDay(d, now: now)
        self.earliest = earliest
        self.minOffset = min(0, LogTime.dayDiff(earliest, today))
        let points = Analytics.smoothWeights(d)
        self.points = points
        self.journey = Analytics.journey(d, points: points)
        self.pace = Analytics.recentPace(points)
        self.caloriePlan = points.last.flatMap { CaloriePlan.make(d, currentLb: $0.lb, now: now) }
        self.targets = TodayTargets.current(d)
    }
}

/// What the Today cards need for the day showing, worked out once per payload/day.
struct TodayModel {
    let d: Dashboard
    let now: Date
    let today: String
    let key: String
    let earliest: String
    /// Offsets run from minOffset (the first logged day) to 0 (today).
    let minOffset: Int
    let offset: Int
    let points: [WeightPoint]
    let journey: WeightJourney?
    let pace: WeightPace?
    /// Food against maintenance and the suggested calorie target (nil without a goal or maintenance).
    let caloriePlan: CaloriePlan?
    let totals: DailyTotal?
    let meals: [Meal]
    let targets: TodayTargets
    let checkin: Checkin?
    let thoughts: [FoodThought]
    let effects: [SideEffect]

    var isToday: Bool { key == today }

    init(_ d: Dashboard, offset requested: Int, now: Date) {
        self.init(shared: TodayShared(d, now: now), offset: requested)
    }

    init(shared s: TodayShared, offset requested: Int) {
        self.d = s.d
        self.now = s.now
        self.today = s.today
        self.earliest = s.earliest
        self.minOffset = s.minOffset
        let offset = max(s.minOffset, min(0, requested))
        self.offset = offset
        let key = LogTime.shift(s.today, offset)
        self.key = key
        self.points = s.points
        self.journey = s.journey
        self.pace = s.pace
        self.caloriePlan = s.caloriePlan
        self.targets = s.targets
        // Today's food is the food day still going (a 1 AM snack before a 2 AM day start counts
        // for yesterday); other days are calendar days.
        let foodKey = key == s.today ? LogTime.foodDayKey(s.now) : key
        self.totals = Analytics.totals(on: foodKey, s.d)
        self.meals = Analytics.meals(on: foodKey, s.d)
        self.checkin = s.d.checkins.first { $0.day == key }
        self.thoughts = s.d.foodThoughts.filter { $0.thoughtDate.map(LogTime.dayKey) == key }
        self.effects = s.d.sideEffects.filter { $0.recordedOn == key }
    }
}
