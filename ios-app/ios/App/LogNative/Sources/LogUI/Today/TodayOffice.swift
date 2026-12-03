import SwiftUI
import LogCore

/// Time at the office (office-report), against 6 hours for each office day. Read-only; shown
/// only to the owner, once the report has loaded. Days and weeks are in Central time.
struct TodayOfficeCard: View {
    let report: OfficeReport
    let now: Date

    var body: some View {
        let today = OfficeCalc.today(report, now: now)
        let weeks = OfficeCalc.weeks(report, now: now, count: 4)
        LogCard("Office") {
            if let since = OfficeCalc.inSince(report) {
                Text("In since \(LogTime.time(since))")
                    .font(.footnote.weight(.semibold)).foregroundStyle(LogColor.goodInk)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(LogColor.goodSoft, in: Capsule())
            }
        } content: {
            if report.visits.isEmpty {
                EmptyNote("No office visits yet.")
            } else {
                todayRow(today)
                if let week = weeks.first { thisWeek(week) }
                let earlier = weeks.dropFirst().filter { $0.officeDays > 0 }
                if !earlier.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(earlier.enumerated()), id: \.element.id) { i, w in
                            if i > 0 { Rectangle().fill(LogColor.hairline).frame(height: 1) }
                            PropRow("Week of \(LogTime.shortDate(key: w.monday))", weekText(w))
                        }
                    }
                }
                TodayCaption("Target: 6 h each day you go in. A week's target is 6 h × your office days. Central time.")
            }
        }
        .accessibilityIdentifier("today.office")
    }

    private func todayRow(_ d: OfficeCalc.Day?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Today").font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
                Spacer()
                Text(d.map { "\(OfficeCalc.hm($0.minutes)) of 6 h" } ?? "Not in today")
                    .font(.subheadline).foregroundStyle(d?.metTarget == true ? LogColor.goodInk : LogColor.ink2)
            }
            if let d { bar(d.share, met: d.metTarget, height: 10) }
        }
        .accessibilityElement(children: .combine)
    }

    private func thisWeek(_ w: OfficeCalc.Week) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                StatTile(label: "Office days", value: "\(w.officeDays)", detail: "this week")
                StatTile(label: "Hours", value: OfficeCalc.hm(w.minutes),
                         detail: "of \(Int(w.targetMinutes / 60)) h target",
                         detailColor: w.officeDays > 0 && w.minutes >= w.targetMinutes ? LogColor.goodInk : LogColor.ink2)
                StatTile(label: "At 6 h", value: "\(w.daysMet) of \(w.officeDays)", detail: "days")
            }
            .fixedSize(horizontal: false, vertical: true)
            ForEach(w.days) { d in
                HStack(spacing: 10) {
                    Text(LogTime.weekdayDate(LogTime.noon(d.key))).font(.footnote).foregroundStyle(LogColor.ink2)
                        .frame(width: 92, alignment: .leading)
                    bar(d.share, met: d.metTarget, height: 8)
                    Text(OfficeCalc.hm(d.minutes)).font(.footnote.monospacedDigit())
                        .foregroundStyle(d.metTarget ? LogColor.goodInk : LogColor.ink)
                        .frame(width: 64, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func weekText(_ w: OfficeCalc.Week) -> String {
        "\(MLFmt.count(w.officeDays, "day")) · \(OfficeCalc.hm(w.minutes)) of \(Int(w.targetMinutes / 60)) h"
    }

    private func bar(_ share: Double, met: Bool, height: CGFloat) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(LogColor.surface2)
                Capsule().fill(met ? LogColor.good : LogColor.accent).frame(width: max(height, geo.size.width * share))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
