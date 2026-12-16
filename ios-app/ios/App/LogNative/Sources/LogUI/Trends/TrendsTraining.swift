import SwiftUI
import LogCore


struct TrTrainingSectionView: View {
    @Environment(LogStore.self) private var store
    var m: TrTrainingModel

    var body: some View {
        let scope: String? = if store.isDemo || store.isLocked { nil }
        else if store.hasAccount { SessionStore.read()?.userId }
        else { "owner" }
        TrTrainingContent(m: m, scope: scope)
            .id(scope)
    }
}

private struct TrTrainingContent: View {
    let m: TrTrainingModel
    let scope: String?
    @State private var hevy = [HevyWorkout]()

    var body: some View {
        VStack(alignment: .leading, spacing: LogMetric.stack) {
            #if os(macOS)
            let sessions = recentSessions
            if m.steps == nil && m.workouts.isEmpty && scope == nil {
                LogCard("Training") {
                    EmptyNote("No steps or workouts imported yet. Connect Apple Health to see training trends.")
                }
            } else {
                MacTwoColumn(breakpoint: 860) {
                    if let s = m.steps {
                        LogCard("Steps") {
                            TrColumnChart(columns: s.days, color: LogColor.s4, height: 150,
                                          fmtY: { $0 >= 1000 ? "\(TrendsCalc.num($0 / 1000))K" : TrendsCalc.num($0) },
                                          main: "\(TrendsCalc.num(s.average)) a day", sub: "Average over \(s.count) days with data",
                                          scrub: { c in (c.value.map { "\(TrendsCalc.num($0)) steps" } ?? "No data", TrendsCalc.short(c.key)) },
                                          aria: "Steps, last 30 days")
                            Caption("From Apple Health imports, last 30 days.")
                        }
                        .id("steps")
                    }
                    if !sessions.isEmpty { TrWorkoutsCard(sessions: sessions).id("workouts") }
                } trailing: {
                    if let scope {
                        TrStrengthCard(scope: scope, workouts: m.workouts, hevy: $hevy)
                    } else if m.steps == nil && sessions.isEmpty {
                        LogCard("Training") {
                            EmptyNote("No steps or workouts imported yet. Connect Apple Health to see training trends.")
                        }
                    }
                }
            }
            #else
            if m.steps == nil && m.workouts.isEmpty {
                LogCard("Training") {
                    EmptyNote("No steps or workouts imported yet. Connect Apple Health to see training trends.")
                }
            }
            if let s = m.steps {
                LogCard("Steps") {
                    TrColumnChart(columns: s.days, color: LogColor.s4, height: 150,
                                  fmtY: { $0 >= 1000 ? "\(TrendsCalc.num($0 / 1000))K" : TrendsCalc.num($0) },
                                  main: "\(TrendsCalc.num(s.average)) a day", sub: "Average over \(s.count) days with data",
                                  scrub: { c in (c.value.map { "\(TrendsCalc.num($0)) steps" } ?? "No data", TrendsCalc.short(c.key)) },
                                  aria: "Steps, last 30 days")
                    Caption("From Apple Health imports, last 30 days.")
                }
                .id("steps")
            }
            if let scope {
                TrStrengthCard(scope: scope, workouts: m.workouts, hevy: $hevy)
            }
            let sessions = recentSessions
            if !sessions.isEmpty { TrWorkoutsCard(sessions: sessions).id("workouts") }
            #endif
        }
    }

    private var recentSessions: [TrWorkoutRow] {
        let appleOrManual = HevyHistory.unmatchedWorkouts(m.workouts, hevy: hevy).map(TrWorkoutRow.init)
        let imported = hevy.compactMap(TrWorkoutRow.init)
        return Array((appleOrManual + imported).sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }.prefix(8))
    }
}

private struct TrWorkoutRow {
    let date: Date?
    let title: String
    let detail: String
    let minutes: Double?
    let heartRate: Double?

    init(_ workout: Workout) {
        date = workout.startedDate
        title = TrendsCalc.capitalize(workout.activity ?? "Workout")
        let source = switch workout.source?.lowercased() {
        case "apple_health": "Apple Health"
        case "manual": "Manual"
        case "hevy": "Hevy"
        default: workout.source ?? ""
        }
        detail = [source, workout.distanceMi.map { "\(TrendsCalc.num($0, 2)) mi" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        minutes = workout.durationMin
        heartRate = workout.avgHr
    }

    init?(_ workout: HevyWorkout) {
        guard let start = workout.start else { return nil }
        date = start
        title = workout.title
        detail = "Hevy"
        minutes = workout.end.map { max(0, $0.timeIntervalSince(start) / 60) }
        heartRate = nil
    }
}

private struct TrWorkoutsCard: View {
    let sessions: [TrWorkoutRow]

    var body: some View {
        LogCard("Recent workouts") {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    head("When")
                    head("Activity")
                    head("Min").gridColumnAlignment(.trailing)
                    head("Avg HR").gridColumnAlignment(.trailing)
                }
                Divider().overlay(LogColor.hairline)
                ForEach(sessions.indices, id: \.self) { i in
                    row(sessions[i])
                }
            }
        }
    }

    func head(_ t: String) -> some View {
        Text(t).font(.caption.weight(.semibold)).foregroundStyle(LogColor.ink2)
    }

    func row(_ w: TrWorkoutRow) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(w.date.map { LogTime.weekdayDate($0) } ?? "—").font(.footnote).foregroundStyle(LogColor.ink)
            VStack(alignment: .leading, spacing: 1) {
                Text(w.title).font(.footnote).foregroundStyle(LogColor.ink).fixedSize(horizontal: false, vertical: true)
                if !w.detail.isEmpty { Text(w.detail).font(.caption2).foregroundStyle(LogColor.ink2) }
            }
            Text(TrendsCalc.num(w.minutes)).font(.logNumber(14, weight: .medium)).foregroundStyle(LogColor.ink)
            Text(w.heartRate.map { TrendsCalc.num($0) } ?? "—").font(.logNumber(14, weight: .medium)).foregroundStyle(LogColor.ink)
        }
    }
}
