import SwiftUI

@main
@MainActor
struct LogWatchApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var link = WatchLink()

    var body: some Scene {
        WindowGroup {
            Group {
                if phase == .active {
                    WatchToday(link: link).privacySensitive()
                } else {
                    Label("Log", systemImage: "heart.fill").foregroundStyle(.mint)
                }
            }
            .onChange(of: phase, initial: true) { _, phase in
                link.setActive(phase == .active)
            }
        }
    }
}

private struct WatchToday: View {
    @ObservedObject var link: WatchLink
    @State private var editing: WatchSample.Kind?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if link.busy { ProgressView().frame(maxWidth: .infinity) }
                    if let text = link.message {
                        Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    }
                    if let retry = link.retry {
                        Button("Check same entry") { link.submit(retry) }
                            .disabled(link.busy)
                            .accessibilityHint("Retry using the same entry identifier.")
                    }
                    if let d = link.day {
                        Text("Food · " + d.foodDate).font(.caption).foregroundStyle(.secondary)
                        WatchMetric(title: "Calories", value: d.calories, goal: d.calorieGoal, unit: "kcal", color: .orange)
                        WatchMetric(title: "Protein", value: d.protein, goal: d.proteinGoal, unit: "g", color: .mint)
                        WatchMetric(title: "Water today", value: d.waterOz, goal: d.waterGoal, unit: "fl oz", color: .cyan)
                        if d.cached {
                            Text("Using saved phone data.").foregroundStyle(.secondary).font(.caption)
                        }
                        if link.retry == nil {
                            Button { editing = .water } label: {
                                Label("Add water", systemImage: "drop.fill")
                            }.tint(.cyan)
                            Button { editing = .weight } label: {
                                Label("Weigh in", systemImage: "scalemass")
                            }
                            if let lb = d.lastWeight {
                                Text("Last weight \(lb, specifier: "%.1f") lb")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if link.retry == nil {
                        Button("Refresh", systemImage: "arrow.clockwise") { link.refresh() }
                    }
                }
                .disabled(link.busy)
            }
            .navigationTitle("Today")
            .onChange(of: link.day?.lease) { _, _ in editing = nil }
            .sheet(item: $editing) { kind in
                if let day = link.day {
                    WatchEditor(day: day, kind: kind) { entry in
                        editing = nil
                        link.submit(entry)
                    }
                }
            }
        }
    }
}

private struct WatchMetric: View {
    let title: String
    let value: Double?
    let goal: Double?
    let unit: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(color)
            if let value {
                if let goal, goal > 0 {
                    Text("\(value, specifier: "%.0f") / \(goal, specifier: "%.0f") \(unit)")
                    ProgressView(value: min(max(value / goal, 0), 1)).tint(color)
                } else {
                    Text("\(value, specifier: "%.0f") \(unit)")
                }
            } else {
                Text("No entry").foregroundStyle(.secondary)
            }
        }
        .font(.headline.monospacedDigit())
        .accessibilityElement(children: .combine)
    }
}

private struct WatchEditor: View {
    let day: WatchDay
    let kind: WatchSample.Kind
    let confirm: (WatchSample) -> Void
    @State private var value: Double
    @State private var pending: WatchSample?
    @State private var reviewing = false
    @FocusState private var crown: Bool

    init(day: WatchDay, kind: WatchSample.Kind, confirm: @escaping (WatchSample) -> Void) {
        self.day = day
        self.kind = kind
        self.confirm = confirm
        let seed = kind == .water ? 8 : (day.lastWeight ?? 150)
        _value = State(initialValue: min(max(seed, kind.range.lowerBound), kind.range.upperBound))
    }

    private var step: Double { kind == .water ? 1 : 0.1 }
    private var amount: Double { (value / step).rounded() * step }
    private func label(_ value: Double) -> String {
        kind == .water ? String(format: "%.0f fl oz", value) : String(format: "%.1f lb", value)
    }

    var body: some View {
        VStack(spacing: 5) {
            Text(kind == .water ? "Water" : "Weight")
                .font(.caption).foregroundStyle(.secondary)
            Text(label(amount))
                .font(.title2.monospacedDigit().bold()).minimumScaleFactor(0.6).lineLimit(1)
                .focusable().focused($crown)
                .digitalCrownRotation($value, from: kind.range.lowerBound, through: kind.range.upperBound,
                                      by: step, sensitivity: .high, isContinuous: false)
            HStack {
                Button { value = max(kind.range.lowerBound, amount - step) } label: {
                    Image(systemName: "minus")
                }.accessibilityLabel("Decrease")
                Button { value = min(kind.range.upperBound, amount + step) } label: {
                    Image(systemName: "plus")
                }.accessibilityLabel("Increase")
            }
            Button("Review") {
                pending = WatchSample(lease: day.lease, timestamp: Date(), kind: kind, amount: amount)
                reviewing = true
            }.tint(.mint)
        }
        .onAppear { crown = true }
        .confirmationDialog("Log this entry?", isPresented: $reviewing, titleVisibility: .visible) {
            if let pending {
                Button("Log " + label(pending.amount)) { confirm(pending) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
