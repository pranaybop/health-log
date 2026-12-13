import SwiftUI
import LogCore

struct TodayMonthPicker: View {
    let key: String
    let earliest: String
    let today: String
    let pick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()
    @State private var ready = false

    init(key: String, earliest: String, today: String, pick: @escaping (String) -> Void) {
        self.key = key
        self.earliest = earliest
        self.today = today
        self.pick = pick
    }

    var body: some View {
        NavigationStack {
            DatePicker("Day", selection: $date, in: LogTime.noon(min(earliest, today))...LogTime.noon(today), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .tint(LogColor.accent)
                .padding(.horizontal)
                .environment(\.timeZone, LogTime.zone)
                .environment(\.calendar, LogTime.calendar)
                .frame(maxHeight: .infinity, alignment: .top)
                .navigationTitle("Jump to a day")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                .onAppear {
                    date = LogTime.noon(key)
                    ready = true
                }
                .onChange(of: date) { _, value in
                    let k = LogTime.dayKey(value)
                    guard ready, k != key else { return }
                    pick(k)
                    dismiss()
                }
        }
        .presentationDetents([.medium, .large])
    }
}
