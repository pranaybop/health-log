import SwiftUI
import LogCore

struct MLNextDoseHero: View {
    @Environment(LogStore.self) private var store
    let data: Dashboard
    @State private var busy = false
    @State private var message: MLMessage?
    @State private var selectedSite: String?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let now = TodayDebug.now ?? Date()
        let today = Analytics.dosesToday(data, now: now)
        let next = Analytics.nextPlanned(data, now: now)
        VStack(alignment: .leading, spacing: 12) {
            if let next, let compound = next.compound {
                upcoming(next, compound: compound, now: now)
            } else if today.isEmpty {
                LogCard { Label("No upcoming dose in your plan", systemImage: "calendar").font(.headline) }
            }
            ForEach(today, id: \.self) { dose in receipt(dose) }
            if next == nil, let last = today.first(where: { $0.skipped != true }),
               let compound = last.compound, let site = Analytics.nextSite(data, compound: compound) {
                Label("Next site · \(MLFmt.site(site))", systemImage: "scope")
                    .font(.subheadline).foregroundStyle(LogColor.ink2)
                    .accessibilityIdentifier("meds.nextSite")
            }
            if let message {
                Text(message.text).font(.footnote).foregroundStyle(message.ok ? LogColor.goodInk : LogColor.critInk)
                    .accessibilityIdentifier("meds.saveResult")
            }
        }
        .onChange(of: next) { _, _ in selectedSite = nil }
        .modifier(MLAutoClear(message: $message))
    }

    private func receipt(_ dose: Dose) -> some View {
        let skipped = dose.skipped == true
        let site = Analytics.siteLabel(dose)
        let time = dose.takenDate.map(LogTime.time)
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: skipped ? "minus" : "checkmark")
                .font(.body.weight(.bold))
                .foregroundStyle(skipped ? LogColor.ink2 : LogColor.goodInk)
                .frame(width: 36, height: 36)
                .background(skipped ? LogColor.surface2 : LogColor.goodSoft, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { receiptHeading(skipped); Spacer(); receiptTime(time) }
                    VStack(alignment: .leading, spacing: 3) { receiptHeading(skipped); receiptTime(time) }
                }
                Text(amount(dose.compound, mg: skipped ? nil : dose.doseMg))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(LogColor.ink)
                if !skipped && site != "—" {
                    Text(site).font(.footnote).foregroundStyle(LogColor.ink2)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .background(LogColor.surface, in: RoundedRectangle(cornerRadius: 19))
    }

    private func receiptHeading(_ skipped: Bool) -> some View {
        Text(skipped ? "Skipped today" : "Taken today")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(skipped ? LogColor.ink2 : LogColor.goodInk)
            .accessibilityIdentifier("meds.today.status")
    }

    @ViewBuilder private func receiptTime(_ time: String?) -> some View {
        if let time { Text(time).font(.caption.monospacedDigit()).foregroundStyle(LogColor.ink2) }
    }

    private func upcoming(_ row: DosePlanRow, compound: String, now: Date) -> some View {
        let isToday = row.plannedOn == LogTime.today(now)
        let due = isToday && Analytics.loggingSlot(data, compound: compound, at: now) == row
        let suggested = Analytics.nextSite(data, compound: compound)
        let site = due ? (selectedSite ?? suggested) : suggested
        return VStack(alignment: .leading, spacing: 14) {
            let date = LogTime.weekdayDate(row.slotStart ?? LogTime.noon(row.plannedOn))
            let header = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout())
            header {
                Label("Next dose", systemImage: "calendar")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.82))
                if !typeSize.isAccessibilitySize { Spacer() }
                Text(date).font(.subheadline.weight(.semibold)).accessibilityIdentifier("dose.when")
            }
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(MLFmt.compound(compound)).font(.title3.weight(.semibold))
                    if let mg = row.doseMg {
                        (Text(DosePlanRow.amount(mg)).font(.largeTitle.weight(.bold)) +
                         Text(" mg").font(.title3.weight(.medium)))
                            .monospacedDigit()
                    }
                    if let units = row.units {
                        Text("\(DosePlanRow.amount(units)) units").font(.subheadline)
                    }
                    if let start = row.slotStart {
                        let end = row.slotEnd.map { "–" + LogTime.time($0) } ?? ""
                        Text("\(LogTime.time(start))\(end) \(LogTime.zoneName)").font(.footnote)
                            .foregroundStyle(.white.opacity(0.78))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                Spacer(minLength: 4)
                if let site, MLSiteMap.positions[site] != nil, !typeSize.isAccessibilitySize {
                    MedsSitePreview(site: site)
                        .frame(width: 108)
                        .accessibilityHidden(true)
                }
            }
            if let site {
                Divider().overlay(.white.opacity(0.18))
                if due {
                    Menu {
                        ForEach(Dose.isGLP1(compound) ? Sites.all : MLDoseForm.belly, id: \.self) { option in
                            Button(MLFmt.site(option)) { selectedSite = option }
                        }
                    } label: {
                        HStack {
                            siteLine(site, title: "Injection site")
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down").font(.caption)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("meds.chooseSite")
                    Button(busy ? "Saving…" : "Record as taken") { log(row, site: site) }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(LogColor.accent)
                        .disabled(busy)
                } else {
                    siteLine(site, title: "Next site")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Next site · \(MLFmt.site(site))")
                        .accessibilityAddTraits(.isStaticText)
                        .accessibilityIdentifier("meds.nextSite")
                }
            }
        }
        .padding(20)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color(red: 0.065, green: 0.13, blue: 0.24),
                                             Color(red: 0.12, green: 0.25, blue: 0.45)],
                                   startPoint: .bottomLeading, endPoint: .topTrailing),
                    in: RoundedRectangle(cornerRadius: LogMetric.cardRadius))
    }

    private func siteLine(_ site: String, title: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Label(title, systemImage: "scope").foregroundStyle(.white.opacity(0.76))
                Text(MLFmt.site(site)).fontWeight(.semibold)
            }
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: "scope")
                Text(MLFmt.site(site)).fontWeight(.semibold)
            }
        }
        .font(.subheadline)
    }

    private func amount(_ compound: String?, mg: Double?) -> String {
        guard let mg else { return MLFmt.compound(compound) }
        return "\(MLFmt.compound(compound)) \(DosePlanRow.amount(mg)) mg"
    }

    private func log(_ row: DosePlanRow, site: String) {
        guard !busy, let compound = row.compound, let current = store.medicationDashboard,
              Analytics.loggingSlot(current, compound: compound, at: TodayDebug.now ?? Date()) == row else { return }
        var payload: [String: Any] = ["compound": compound, "skipped": false, "site": site]
        if let mg = row.doseMg { payload["dose_mg"] = MLNum.plain(mg) }
        if let u = row.units { payload["units"] = MLNum.plain(u) }
        busy = true
        message = nil
        Task {
            message = await MLWrite.send(store, "dose_log", payload, success: "Saved with \(MLFmt.site(site)).")
            busy = false
        }
    }
}

/// Uses the same front-view landmarks and coordinates as the full injection-site map.
private struct MedsSitePreview: View {
    let site: String

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 240, y: size.width / 240)
            let rect = CGRect(x: 0, y: 0, width: 240, height: 200)
            let outline = MLTorsoShape().path(in: rect)
            context.fill(outline, with: .color(.white.opacity(0.07)))
            // Leave the top and bottom open to show that this is a cropped front view.
            for side: CGFloat in [1, -1] {
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 120 + side * (x - 120), y: y) }
                var edge = Path()
                edge.move(to: point(58, 6))
                edge.addCurve(to: point(60, 104), control1: point(50, 39), control2: point(54, 75))
                edge.addCurve(to: point(44, 198), control1: point(68, 136), control2: point(50, 166))
                context.stroke(edge, with: .color(.white.opacity(0.56)), lineWidth: 2)
                var landmarks = Path()
                landmarks.move(to: point(70, 37))
                landmarks.addQuadCurve(to: point(112, 50), control: point(88, 62))
                landmarks.move(to: point(54, 156))
                landmarks.addQuadCurve(to: point(114, 191), control: point(87, 164))
                context.stroke(landmarks, with: .color(.white.opacity(0.26)), lineWidth: 2)
            }
            context.fill(Path(ellipseIn: CGRect(x: 117.5, y: 108, width: 5, height: 8)),
                         with: .color(.white.opacity(0.54)))
            for (key, center) in MLSiteMap.positions {
                func dot(_ radius: CGFloat) -> Path {
                    Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                }
                if key == site {
                    context.fill(dot(19), with: .color(.blue.opacity(0.35)))
                    context.stroke(dot(13), with: .color(.white), lineWidth: 2)
                    context.fill(dot(6), with: .color(.white))
                } else {
                    context.fill(dot(4), with: .color(.white.opacity(0.38)))
                }
            }
            for (label, x) in [("R", 31), ("L", 209)] {
                context.draw(Text(label).font(.system(size: 15, weight: .semibold)).foregroundColor(.white.opacity(0.75)),
                             at: CGPoint(x: x, y: 106))
            }
        }
        .aspectRatio(240.0 / 200, contentMode: .fit)
    }
}
