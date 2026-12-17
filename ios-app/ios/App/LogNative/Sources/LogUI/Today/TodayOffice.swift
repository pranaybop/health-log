import SwiftUI
import LogCore

/// Read-only, Central time. Show loading and recovery in the same spot as the report.
struct TodayOfficeCard: View {
    @Environment(LogStore.self) private var store
    let now: Date

    var body: some View {
        LogCard("Office, home and gym") {
            if let error = store.officeError {
                Text(error).foregroundStyle(LogColor.ink2)
                Button("Retry visit report") {
                    Task { await store.refreshOffice() }
                }
                .frame(minHeight: 44)
            } else if store.office == nil {
                ProgressView("Loading visit times…")
            }
            if let report = store.office {
                PlaceSection(place: .office, visits: report.visits, now: now)
                    .id("place-office")
                Rectangle().fill(LogColor.hairline).frame(height: 1)
                PlaceSection(place: .home, visits: report.home, now: now)
                    .id("place-home")
                Rectangle().fill(LogColor.hairline).frame(height: 1)
                PlaceSection(place: .gym, visits: report.gym, now: now)
                    .id("place-gym")
                TodayCaption("Office target: 6 h each day you go in, so a week's target is 6 h × your office days. Home and the gym have no target. Central time; a visit past midnight is split between the two days.")
            }
        }
        .accessibilityIdentifier("today.office")
        .task(id: store.refreshRevision) {
            if !store.isRefreshing { await store.refreshOffice() }
        }
    }
}

private enum Place {
    case office, home, gym
    var title: String {
        switch self { case .office: return "Office"; case .home: return "Home"; case .gym: return "Gym" }
    }
    var empty: String {
        switch self { case .office: return "No office visits yet."; case .home: return "No home visits yet."; case .gym: return "No gym visits yet." }
    }
    var here: String {
        switch self { case .office: return "In since"; case .home: return "Home since"; case .gym: return "At the gym since" }
    }
    var notToday: String {
        switch self { case .office: return "Not in today"; case .home: return "Not home today"; case .gym: return "No gym today" }
    }
    var daysLabel: String {
        switch self { case .office: return "Office days"; case .home: return "Days home"; case .gym: return "Gym days" }
    }
    var hasTarget: Bool { self == .office }
}

private struct PlaceSection: View {
    let place: Place
    let visits: [OfficeVisit]
    let now: Date
    @State private var showVisits = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(place.title).font(.headline).foregroundStyle(LogColor.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                if let since = OfficeCalc.inSince(visits) {
                    Text("\(place.here) \(LogTime.time(since))")
                        .font(.footnote.weight(.semibold)).foregroundStyle(LogColor.goodInk)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(LogColor.goodSoft, in: Capsule())
                }
            }
            if visits.isEmpty {
                EmptyNote(place.empty)
            } else {
                let weeks = OfficeCalc.weeks(visits, now: now, count: 4)
                todayRow(OfficeCalc.today(visits, now: now))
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
                DisclosureGroup(isExpanded: $showVisits) {
                    VStack(spacing: 0) {
                        ForEach(Array(visits.enumerated()), id: \.offset) { i, v in
                            if i > 0 { Rectangle().fill(LogColor.hairline).frame(height: 1) }
                            visitRow(v)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("Every visit (\(visits.count))").font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.link)
                }
                .tint(LogColor.link)
            }
        }
    }

    private func todayRow(_ d: OfficeCalc.Day?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Today").font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
                Spacer()
                Text(todayText(d)).font(.subheadline)
                    .foregroundStyle(place.hasTarget && d?.metTarget == true ? LogColor.goodInk : LogColor.ink2)
            }
            if place.hasTarget, let d { bar(d.share, met: d.metTarget, height: 10) }
        }
        .accessibilityElement(children: .combine)
    }

    private func todayText(_ d: OfficeCalc.Day?) -> String {
        guard let d else { return place.notToday }
        return place.hasTarget ? "\(OfficeCalc.hm(d.minutes)) of 6 h" : "\(OfficeCalc.hm(d.minutes)) so far"
    }

    private func thisWeek(_ w: OfficeCalc.Week) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                StatTile(label: place.daysLabel, value: "\(w.officeDays)", detail: "this week")
                if place.hasTarget {
                    StatTile(label: "Hours", value: OfficeCalc.hm(w.minutes),
                             detail: "of \(Int(w.targetMinutes / 60)) h target",
                             detailColor: w.officeDays > 0 && w.minutes >= w.targetMinutes ? LogColor.goodInk : LogColor.ink2)
                    StatTile(label: "At 6 h", value: "\(w.daysMet) of \(w.officeDays)", detail: "days")
                } else {
                    StatTile(label: "Hours", value: OfficeCalc.hm(w.minutes), detail: "this week")
                    StatTile(label: "Per day", value: w.officeDays > 0 ? OfficeCalc.hm(w.minutes / Double(w.officeDays)) : "—",
                             detail: "average")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            ForEach(w.days) { d in
                HStack(spacing: 10) {
                    Text(LogTime.weekdayDate(LogTime.noon(d.key))).font(.footnote).foregroundStyle(LogColor.ink2)
                        .frame(width: 92, alignment: .leading)
                    if place.hasTarget {
                        bar(d.share, met: d.metTarget, height: 8)
                    } else {
                        // Home against a whole day; the gym against 2 hours.
                        bar(min(1, d.minutes / (place == .gym ? 120 : 1440)), met: false, height: 8)
                    }
                    Text(OfficeCalc.hm(d.minutes)).font(.footnote.monospacedDigit())
                        .foregroundStyle(place.hasTarget && d.metTarget ? LogColor.goodInk : LogColor.ink)
                        .frame(width: 64, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func weekText(_ w: OfficeCalc.Week) -> String {
        let base = "\(MLFmt.count(w.officeDays, "day")) · \(OfficeCalc.hm(w.minutes))"
        return place.hasTarget ? "\(base) of \(Int(w.targetMinutes / 60)) h" : base
    }

    private func visitRow(_ v: OfficeVisit) -> some View {
        let start = v.arrivedDate
        let end = v.leftDate
        let when = start.map { LogTime.weekdayDate($0) } ?? "—"
        let span = "\(start.map(LogTime.time) ?? "—") – \(v.isOpen ? "now" : end.map(LogTime.time) ?? "—")"
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(when).font(.footnote.weight(.semibold)).foregroundStyle(LogColor.ink)
                Text(span).font(.footnote).foregroundStyle(LogColor.ink2)
            }
            Spacer()
            Text(OfficeCalc.hm(OfficeCalc.minutes(v, now: now))).font(.footnote.monospacedDigit()).foregroundStyle(LogColor.ink)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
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
