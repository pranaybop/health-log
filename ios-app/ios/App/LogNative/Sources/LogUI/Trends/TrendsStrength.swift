import Charts
import SwiftUI
import LogCore

struct TrStrengthCard: View {
    @Environment(LogStore.self) private var store
    let scope: String
    let workouts: [Workout]
    @Binding var hevy: [HevyWorkout]
    @State private var keyDraft = ""
    @State private var message: String?
    @State private var connected = false
    @State private var busy = false
    @State private var confirmingDisconnect = false
    @State private var selectedLift: String?
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        LogCard("Strength training") {
            VStack(alignment: .leading, spacing: 12) {
                if connected {
                    overview
                    HStack {
                        Button("Refresh Hevy") { readSavedKey() }
                            .disabled(busy)
                        Spacer()
                        Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
                            .disabled(busy)
                    }
                    .font(.subheadline)
                } else {
                    Caption("Connect Hevy Pro to see the weight and reps you logged there.")
                    SecureField("Hevy API key", text: $keyDraft)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Connect Hevy") { connect() }.buttonStyle(.bordered)
                            .disabled(busy || keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Spacer()
                        if let help = URL(string: "https://hevy.com/settings?developer") {
                            Link("Find your API key", destination: help)
                        }
                    }
                    .font(.subheadline)
                }
                if busy {
                    ProgressView("Reading Hevy workouts…")
                }
                if let message { EmptyNote(message) }
            }
        }
        .id("strength")
        .onAppear {
            connected = HevyHistory.key(scope: scope) != nil
            if connected && hevy.isEmpty { readSavedKey() }
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
            busy = false
        }
        .confirmationDialog("Disconnect Hevy from Log?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                HevyHistory.disconnect(scope: scope)
                hevy = []
                connected = false
                selectedLift = nil
                message = nil
            }
        }
    }

    @ViewBuilder private var overview: some View {
        let now = TodayDebug.now ?? Date()
        let week = LogTime.calendar.dateInterval(of: .weekOfYear, for: now)
        let otherStrength = HevyHistory.unmatchedWorkouts(workouts, hevy: hevy).filter(GoalCoach.isStrength)
        let count = (hevy.filter(\.hasStrengthSets).compactMap(\.start) + otherStrength.compactMap(\.startedDate)).filter {
            guard let week else { return false }
            return $0 >= week.start && $0 <= now
        }.count
        Text("\(count) strength \(count == 1 ? "session" : "sessions") this week")
            .font(.headline)

        let points = store.dashboard.map { Analytics.smoothWeights($0) } ?? []
        if let cut = StrengthOnCut.make(hevy, weights: points, now: now) {
            StrengthOnCutView(s: cut)
        }

        let lifts = HevyHistory.lifts(hevy)
        if let lift = lifts.first(where: { $0.id == selectedLift }) ?? lifts.first {
            Picker("Exercise", selection: Binding(get: { lift.id }, set: { selectedLift = $0 })) {
                ForEach(lifts) { option in Text(option.title).tag(option.id) }
            }
            .pickerStyle(.menu)
            Chart(lift.sets) { set in
                LineMark(x: .value("Date", set.date), y: .value("Weight (lb)", set.weightLb))
                PointMark(x: .value("Date", set.date), y: .value("Weight (lb)", set.weightLb))
                    .accessibilityLabel(LogTime.shortDate(set.date))
                    .accessibilityValue("\(Fmt.num(set.weightLb, 1)) lb, \(set.reps) reps")
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4))
            }
            .frame(height: 132)
            .accessibilityLabel("\(lift.title) weight over time")
            ForEach(Array(lift.sets.prefix(3))) { set in
                HStack {
                    Text(LogTime.weekdayDate(set.date)).foregroundStyle(LogColor.ink2)
                    Spacer()
                    Text("\(Fmt.num(set.weightLb, 1)) lb · \(set.reps) reps").monospacedDigit()
                }
                .font(.footnote)
            }
            Caption("Heaviest recorded working set per workout, from the latest 100 Hevy workouts.")
        } else if !busy, message == nil {
            EmptyNote("No weighted sets with reps in your recent Hevy workouts.")
        }
    }

    private func connect() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        keyDraft = ""
        guard !key.isEmpty else { return }
        read(key: key, save: true)
    }

    private func readSavedKey() {
        guard let key = HevyHistory.key(scope: scope) else { connected = false; return }
        read(key: key, save: false)
    }

    private func read(key: String, save: Bool) {
        guard !busy else { return }
        busy = true
        message = nil
        loadTask = Task {
            do {
                let result = try await HevyHistory.fetch(key: key)
                try Task.checkCancellation()
                if save && !HevyHistory.saveKey(key, scope: scope) {
                    message = "Couldn’t save the Hevy key on this device."
                } else {
                    hevy = result
                    connected = true
                }
            } catch {
                guard !Task.isCancelled else { return }
                message = (error as? HevyHistory.HevyError)?.errorDescription ?? "Couldn’t read Hevy. Check your connection and try again."
            }
            busy = false
        }
    }
}
