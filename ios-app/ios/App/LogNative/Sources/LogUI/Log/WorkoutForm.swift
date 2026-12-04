import SwiftUI
import LogCore

/// Manual workout log (especially strength sessions on days Apple Watch wasn't worn).
/// Saved with source = "manual" so it counts toward weekly strength habits and shows on Trends › Training.
struct MLWorkoutForm: View {
    @Binding var open: Bool
    @Environment(LogStore.self) private var store

    @State private var activity = "Strength training"
    @State private var duration = "45"
    @State private var startedAt = Date()
    @State private var busy = false
    @State private var message: MLMessage?
    @State private var deleting: Workout?

    static let activities = [
        MLOption(value: "Strength training", label: "Strength training"),
        MLOption(value: "Functional strength training", label: "Functional strength"),
        MLOption(value: "Core training", label: "Core training"),
        MLOption(value: "Walking", label: "Walking"),
        MLOption(value: "Running", label: "Running"),
        MLOption(value: "Cycling", label: "Cycling"),
    ]

    private var recentManual: [Workout] {
        var top: [(Date, Workout)] = []
        for w in store.dashboard?.workouts ?? [] where w.source == "manual" && w.id != nil {
            let at = w.startedDate ?? .distantPast
            if top.count < 3 || at > top[top.count - 1].0 {
                let idx = top.firstIndex { at > $0.0 } ?? top.count
                top.insert((at, w), at: idx)
                if top.count > 3 { top.removeLast() }
            }
        }
        return top.map(\.1)
    }

    var body: some View {
        MLFold("Workout", hint: "Strength or cardio when Watch wasn’t worn", icon: "figure.strengthtraining.traditional", open: $open) {
            VStack(alignment: .leading, spacing: 16) {
                MLField("Activity") {
                    Picker("Activity", selection: $activity) {
                        ForEach(Self.activities, id: \.self) { o in Text(o.label).tag(o.value) }
                    }
                    .pickerStyle(.menu)
                    .tint(LogColor.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(MLInputStyle())
                }
                MLInput(label: "Duration (minutes)", text: $duration, placeholder: "45", keyboard: .numberPad)
                MLField("Started") {
                    DatePicker("Started", selection: $startedAt, in: ...Date(),
                               displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden()
                        .environment(\.timeZone, LogTime.zone)
                }
                MLSaveButton(title: "Save workout", busy: busy, action: save)
                MLMessageView(message: message)
                if !recentManual.isEmpty {
                    MLHairline()
                    VStack(spacing: 0) {
                        ForEach(recentManual, id: \.id) { w in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(w.activity ?? "Workout") · \(Fmt.num(w.durationMin, 0)) min")
                                        .font(.subheadline).foregroundStyle(LogColor.ink)
                                    if let at = w.startedDate {
                                        Text(MLFmt.day(at)).font(.caption).foregroundStyle(LogColor.ink2)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Button(role: .destructive) { deleting = w } label: {
                                    Image(systemName: "trash")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(LogColor.critInk)
                                        .frame(width: 36, height: 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(busy)
                                .accessibilityLabel("Delete \(w.activity ?? "workout")")
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }
            }
        }
        .confirmationDialog("Delete this workout?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let w = deleting, let id = w.id {
                Button("Delete", role: .destructive) {
                    deleting = nil
                    busy = true
                    Task {
                        let m = await MLWrite.send(store, "workout_delete", ["id": id], success: "Workout deleted.")
                        busy = false
                        withAnimation { message = m }
                    }
                }
            }
        }
        .modifier(MLAutoClear(message: $message))
    }

    private func save() {
        guard !busy else { return }
        let mins = MLNum.text(duration)
        guard let n = Double(mins), n >= 1, n <= 600 else {
            withAnimation { message = MLMessage(ok: false, text: "Enter duration in minutes (1 to 600).") }
            return
        }
        let payload: [String: Any] = [
            "activity": activity,
            "duration_min": mins,
            "started_at": MLTime.iso(min(startedAt, Date())),
        ]
        busy = true
        message = nil
        Task {
            let m = await MLWrite.send(store, "workout_log", payload, success: "Logged \(activity.lowercased()) (\(mins) min).")
            busy = false
            withAnimation { message = m }
            if m.ok { startedAt = Date() }
        }
    }
}
