import Charts
import SwiftUI
import UniformTypeIdentifiers
import LogCore

struct DiaryReportButton: View {
    @Environment(LogStore.self) private var store
    @State private var open = false

    var body: some View {
        if let scope = store.diaryScope, store.dashboard != nil {
            Button { open = true } label: {
                HStack {
                    Label("Custom report", systemImage: "chart.bar.doc.horizontal")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold())
                }.font(.subheadline.weight(.semibold)).padding(.horizontal, 14)
                    .frame(minHeight: 44).background(LogColor.surface, in: RoundedRectangle(cornerRadius: 14))
            }
            .accessibilityIdentifier("trends.report")
            .sheet(isPresented: $open) {
                DiaryReportView(scope: scope).environment(store).id(scope)
            }
            .onChange(of: store.diaryScope) { _, _ in open = false }
        }
    }
}

private struct ReportCSV: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    let data: Data
    init(_ report: DiaryReport) { data = Data(report.csv.utf8) }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct DiaryReportView: View {
    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let scope: String
    @State private var range = 7
    @State private var end = TodayDebug.now ?? Date()
    @State private var start = LogTime.noon(LogTime.shift(LogTime.today(TodayDebug.now ?? Date()), -6))
    @State private var selection: Set<DiaryReport.Metric> = [.calories, .protein, .weight]
    @State private var report: DiaryReport?
    @State private var error: String?
    @State private var export = false
    @State private var file: ReportCSV?
    @State private var showingReport = false

    private var dateCount: Int { LogTime.dayDiff(LogTime.dayKey(end), LogTime.dayKey(start)) + 1 }

    var body: some View {
        NavigationStack {
            Form {
                Section("Dates") {
                    Picker("Date range", selection: $range) {
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                        Text("90 days").tag(90)
                        Text("Custom").tag(0)
                    }.pickerStyle(.segmented)
                    .onChange(of: range) { _, length in
                        guard length > 0 else { return }
                        end = TodayDebug.now ?? Date()
                        start = LogTime.noon(LogTime.shift(LogTime.dayKey(end), 1 - length))
                    }
                    if range == 0 {
                        DatePicker("From", selection: $start, in: ...end, displayedComponents: .date)
                        DatePicker("Through", selection: $end, in: start...(TodayDebug.now ?? Date()), displayedComponents: .date)
                    } else {
                        Text("\(LogTime.shortDate(start)) – \(LogTime.shortDate(end))").foregroundStyle(.secondary)
                    }
                    if dateCount > 365 { Text("Choose up to 365 days.").foregroundStyle(LogColor.critInk) }
                }.environment(\.timeZone, LogTime.zone)
                Section {
                    ForEach(DiaryReport.Metric.allCases) { metric in
                        Toggle(metric.title, isOn: Binding(
                            get: { selection.contains(metric) },
                            set: { if $0 { selection.insert(metric) } else { selection.remove(metric) } }
                        ))
                    }
                } header: { Text("Include in report") } footer: {
                    Text("Averages use recorded days. Weight uses the last reading of each day. The two water sources stay separate.")
                }
                if let error { Text(error).foregroundStyle(LogColor.critInk) }
            }
            .navigationTitle("Custom report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Button { generate() } label: {
                    Text("View report").frame(maxWidth: .infinity).frame(minHeight: 32).font(.headline)
                }.buttonStyle(.borderedProminent).padding().background(.regularMaterial)
                    .accessibilityIdentifier("report.view")
                    .disabled(selection.isEmpty || !(1...365).contains(dateCount))
            }
            .navigationDestination(isPresented: $showingReport) {
                if let report, store.diaryScope == scope {
                    results(report)
                }
            }
            .fileExporter(isPresented: $export, document: file, contentType: .commaSeparatedText,
                          defaultFilename: "Log-\(LogTime.dayKey(start))-\(LogTime.dayKey(end))") { outcome in
                if case .failure(let issue) = outcome { error = issue.localizedDescription }
                file = nil
            }
        }
    }

    private func generate() {
        guard let d = store.dashboard, store.diaryScope == scope else { dismiss(); return }
        error = nil
        do {
            let water = selection.contains(.water) ? try HydrationJournal.shared.drinks(scope: scope) : []
            report = DiaryReport(dashboard: d, from: LogTime.dayKey(start), through: LogTime.dayKey(end),
                                 metrics: selection, water: water)
            showingReport = report != nil
            if report == nil { error = "Check the dates and metrics." }
        } catch let issue { error = issue.localizedDescription }
    }

    private func results(_ report: DiaryReport) -> some View {
        List {
            Section {
                Text("\(LogTime.dayKey(start)) – \(LogTime.dayKey(end))").font(.headline)
                Text("Daily averages compared with \(report.previousStart) – \(report.previousEnd).")
                    .font(.footnote).foregroundStyle(.secondary)
                if store.refreshFailed || store.fromCache {
                    Label("Using the last available data", systemImage: "wifi.slash").font(.caption)
                }
            }
            ForEach(report.series) { item in
                Section(item.metric.title) {
                    MetricReportRow(item: item, days: report.days)
                }
            }
            Section {
                Button {
                    file = ReportCSV(report)
                    export = true
                } label: { Label("Export CSV", systemImage: "square.and.arrow.up") }
                .accessibilityIdentifier("report.csv")
                NavigationLink {
                    LogReportSharing(report: report)
                } label: {
                    Label("Prepare for OpenBot", systemImage: "text.bubble")
                }
                .accessibilityIdentifier("report.agent")
                if let error { Text(error).foregroundStyle(LogColor.critInk) }
            } footer: { Text("Exports include only the dates and metrics you selected. Blank values mean no reading.") }
        }
        .navigationTitle("Your report")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MetricReportRow: View {
    let item: DiaryReport.Series
    let days: [String]
    private func label(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1))) + " " + item.metric.unit
    }

    var body: some View {
        if let average = item.average {
            VStack(alignment: .leading, spacing: 10) {
                Text(label(average)).font(.title2.bold()).monospacedDigit()
                Text("\(item.points.count) of \(days.count) days recorded").font(.caption).foregroundStyle(.secondary)
                if let previous = item.previousMean {
                    let delta = average - previous
                    Text("Previous average \(label(previous)) on \(item.previousCount) days (\(delta > 0 ? "+" : "")\(label(delta)))")
                        .font(.footnote)
                } else { Text("No earlier readings to compare").font(.footnote) }
                Chart(item.points) { point in
                    let date = LogTime.noon(point.day)
                    LineMark(x: .value("Day", date), y: .value(item.metric.title, point.value),
                             series: .value("Group", point.segment))
                    PointMark(x: .value("Day", date), y: .value(item.metric.title, point.value))
                        .symbolSize(days.count > 60 ? 6 : 20)
                        .accessibilityLabel(point.day)
                        .accessibilityValue(label(point.value))
                }
                .chartXScale(domain: LogTime.startOfDay(days[0])...LogTime.startOfDay(LogTime.shift(days[days.count-1], 1)))
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
                .frame(height: 114)
                .environment(\.timeZone, LogTime.zone)
                DisclosureGroup("Daily values") {
                    ForEach(item.points) { point in LabeledContent(point.day, value: label(point.value)) }
                }.font(.subheadline)
            }
        } else { Text("No readings in this range").foregroundStyle(.secondary) }
    }
}
