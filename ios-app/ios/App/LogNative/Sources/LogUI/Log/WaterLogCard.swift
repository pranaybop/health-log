import SwiftUI
import LogCore

struct WaterLogCard: View {
    @Environment(LogStore.self) private var store
    @Environment(\.dynamicTypeSize) private var size
    @State private var details = false
    @State private var error: String?
    private let journal = HydrationJournal.shared

    var body: some View {
        if let scope = store.diaryScope {
            TimelineView(.everyMinute) { context in
                let day = LogTime.today(TodayDebug.now ?? context.date)
                let value = journal.total(day: day, scope: scope)
                let goal = try? journal.goal(scope: scope)
                LogCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Button { details = true } label: {
                            HStack {
                                Label("Water", systemImage: "drop.fill").font(.headline)
                                Spacer()
                                if journal.available(scope: scope) {
                                    Text(waterAmount(value) + (goal.map { " / " + waterAmount($0) } ?? "") + " fl oz")
                                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                                } else { Text("Unavailable") }
                                Image(systemName: "chevron.right").font(.caption.bold())
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("water.details")
                        if let goal, goal > 0 {
                            ProgressView(value: min(1, value / goal)).tint(LogColor.accent)
                                .accessibilityLabel("Water goal")
                        }
                        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                        layout {
                            ForEach([8, 12, 16], id: \.self) { oz in
                                Button {
                                    guard store.diaryScope == scope else { return }
                                    do {
                                        try journal.log(ounces: Double(oz), at: TodayDebug.now ?? Date(), id: UUID(), scope: scope)
                                        error = nil
                                    } catch let issue { error = issue.localizedDescription }
                                } label: {
                                    Text("+\(oz) oz").frame(maxWidth: .infinity, minHeight: 36)
                                }
                                .accessibilityLabel("Add \(oz) fluid ounces of water")
                                .accessibilityIdentifier("water.add.\(oz)")
                            }
                            Button { details = true } label: {
                                Image(systemName: "slider.horizontal.3").frame(minWidth: 32, minHeight: 36)
                            }.accessibilityLabel("Custom drink, history and goal")
                        }.buttonStyle(.bordered)
                        if let error { Text(error).font(.caption).foregroundStyle(LogColor.critInk) }
                    }
                }
            }
            .sheet(isPresented: $details) {
                WaterDetails(scope: scope).environment(store).id(scope)
            }
            .onChange(of: store.diaryScope) { _, _ in details = false; error = nil }
        }
    }
}

private func waterAmount(_ oz: Double) -> String {
    oz.formatted(.number.precision(.fractionLength(0...1)))
}

private struct WaterDetails: View {
    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let scope: String
    private let journal = HydrationJournal.shared
    @State private var amount = ""
    @State private var metric = false
    @State private var target = ""
    @State private var error: String?
    @State private var dayOffset = 0
    @State private var removing: HydrationJournal.Drink?
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            Form {
                if store.diaryScope == scope {
                    let day = LogTime.shift(LogTime.today(TodayDebug.now ?? Date()), dayOffset)
                    let drinks = (try? journal.drinks(scope: scope))?.filter { $0.day == day }
                    let imported = store.dashboard.flatMap { Analytics.metric($0, "water_oz").last { $0.key == day }?.value }
                    Section {
                        HStack {
                            Button { dayOffset -= 1 } label: { Image(systemName: "chevron.left") }
                                .accessibilityLabel("Previous day").disabled(dayOffset <= -365)
                            Spacer()
                            Text(dayOffset == 0 ? "Today" : LogTime.shortDate(key: day)).font(.headline)
                            Spacer()
                            Button { dayOffset += 1 } label: { Image(systemName: "chevron.right") }
                                .accessibilityLabel("Next day").disabled(dayOffset >= 0)
                        }.buttonStyle(.borderless)
                        if let drinks {
                            LabeledContent("In Log", value: waterAmount(drinks.reduce(0) { $0 + $1.ounces }) + " fl oz")
                        } else { Text("The local water log is unavailable.").foregroundStyle(.secondary) }
                        if let imported { LabeledContent("Apple Health", value: waterAmount(imported) + " fl oz") }
                    } footer: {
                        Text("Drinks you add in Log are kept on this phone. Apple Health totals stay separate so a drink is never counted twice.")
                    }
                    if let error { Text(error).foregroundStyle(LogColor.critInk) }
                    if let notice { Text(notice).foregroundStyle(LogColor.goodInk) }
                    if dayOffset == 0 {
                        Section("Add a drink") {
                            Picker("Unit", selection: $metric) {
                                Text("fl oz").tag(false)
                                Text("mL").tag(true)
                            }.pickerStyle(.segmented).onChange(of: metric) { _, _ in amount = "" }
                            TextField(metric ? "Milliliters" : "Fluid ounces", text: $amount).keyboardType(.decimalPad)
                            Button("Add water") {
                                guard let number = parse(amount) else { return }
                                let ounces = metric ? number / 29.5735295625 : number
                                perform("Added \(waterAmount(ounces)) fl oz") {
                                    try journal.log(ounces: ounces, at: TodayDebug.now ?? Date(), id: UUID(), scope: scope)
                                    amount = ""
                                }
                            }.disabled(parse(amount) == nil)
                            Text("Up to 128 fl oz or 3,785 mL per entry.").font(.caption).foregroundStyle(.secondary)
                        }
                        Section("Optional daily goal") {
                            TextField("Goal in fl oz", text: $target).keyboardType(.decimalPad)
                            Button("Save goal") {
                                guard let value = parse(target) else { return }
                                perform("Goal saved") { try journal.setGoal(value, scope: scope) }
                            }.disabled(parse(target) == nil)
                            if (try? journal.goal(scope: scope)) != nil {
                                Button("Clear goal") {
                                    perform("Goal cleared") { try journal.setGoal(nil, scope: scope); target = "" }
                                }
                            }
                        }
                    }
                    Section("Drinks") {
                        if let drinks, drinks.isEmpty { Text("No drinks logged.").foregroundStyle(.secondary) }
                        ForEach(drinks ?? []) { drink in
                            HStack {
                                Text(LogTime.time(drink.at)).foregroundStyle(.secondary)
                                Spacer()
                                Text(waterAmount(drink.ounces) + " fl oz").monospacedDigit()
                                Button(role: .destructive) { removing = drink } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless).accessibilityLabel("Remove drink at \(LogTime.time(drink.at))")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Water")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { if let g = try? journal.goal(scope: scope) { target = waterAmount(g) } }
            .onChange(of: dayOffset) { _, _ in notice = nil; error = nil }
            .confirmationDialog("Remove this drink?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), presenting: removing) { item in
                Button("Remove \(waterAmount(item.ounces)) fl oz", role: .destructive) {
                    perform("Drink removed") { try journal.remove(id: item.id, scope: scope) }
                }
            }
        }
    }

    private func parse(_ input: String) -> Double? {
        guard let value = Double(input.replacingOccurrences(of: ",", with: ".")),
              value.isFinite, value > 0 else { return nil }
        return value
    }

    private func perform(_ message: String, _ action: () throws -> Void) {
        guard scope == store.diaryScope else { dismiss(); return }
        error = nil
        notice = nil
        do { try action(); notice = message }
        catch let issue { error = issue.localizedDescription }
    }
}
