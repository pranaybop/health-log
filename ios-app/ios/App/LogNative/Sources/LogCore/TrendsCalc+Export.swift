import Foundation

// MARK: - Export (prescriber CSV, JSON, print views)

extension Analytics.Trends {
    static func csvEscape(_ v: String?) -> String {
        guard let v else { return "" }
        if v.contains("\"") || v.contains(",") || v.contains("\n") { return "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return v
    }

    static func raw(_ v: Double?) -> String? {
        guard let v, v.isFinite else { return nil }
        if v == v.rounded() && abs(v) < 1e15 { return String(Int64(v)) }
        return String(v)
    }

    static func rawBool(_ v: Bool?) -> String? { v.map { $0 ? "true" : "false" } }

    static func csv(_ header: [String], _ rows: [[String?]]) -> String {
        let lines = [header.map { csvEscape($0) }.joined(separator: ",")] + rows.map { $0.map { csvEscape($0) }.joined(separator: ",") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// prescriberCSV: meals, weights, doses, check-ins, side effects and measurements.
    public static func prescriberCSV(_ d: Dashboard) -> String {
        var parts: [String] = ["MEALS"]
        parts.append(csv(["eaten_at", "meal_type", "item", "quantity", "calories", "protein_g", "carbs_g", "fat_g", "fiber_g", "notes"],
                         d.meals.map { m -> [String?] in [m.eatenAt, m.mealType, m.item, m.quantity, raw(m.calories), raw(m.proteinG), raw(m.carbsG), raw(m.fatG), raw(m.fiberG), m.notes] }))
        parts += ["", "WEIGHTS"]
        parts.append(csv(["measured_at", "weight_lb", "notes"], d.weights.map { w -> [String?] in [w.measuredAt, raw(w.weightLb), w.notes] }))
        parts += ["", "DOSES"]
        parts.append(csv(["taken_at", "compound", "dose_mg", "units", "site", "skipped", "notes"],
                         d.doses.map { x -> [String?] in [x.takenAt, x.compound, raw(x.doseMg), raw(x.units), x.site, rawBool(x.skipped), x.notes] }))
        parts += ["", "CHECKINS"]
        parts.append(csv(["day", "ate_vs_usual", "moved_vs_usual", "dose_feel", "mood", "food_noise", "energy", "sleep_quality", "sleep_hours",
                          "exercise_minutes", "steps", "resting_hr", "active_calories", "earned", "notes"],
                         d.checkins.map { c -> [String?] in
                             [c.day, c.ateVsUsual, c.movedVsUsual, c.doseFeel, raw(c.mood), raw(c.foodNoise), raw(c.energy), raw(c.sleepQuality), raw(c.sleepHours),
                              raw(c.exerciseMinutes), raw(c.steps), raw(c.restingHr), raw(c.activeCalories), rawBool(c.earned), c.notes]
                         }))
        parts += ["", "SIDE EFFECTS"]
        parts.append(csv(["recorded_on", "recorded_at", "effect", "severity", "notes"],
                         d.sideEffects.map { e -> [String?] in [e.recordedOn, e.recordedAt, e.effect, raw(e.severity), e.notes] }))
        parts += ["", "MEASUREMENTS"]
        parts.append(csv(["measured_at", "metric", "value", "unit", "notes"],
                         d.measurements.map { r -> [String?] in [r.measuredAt, r.metric, raw(r.value), r.unit, r.notes] }))
        return parts.joined(separator: "\n")
    }

    /// The whole payload as JSON with the payload's own snake_case keys.
    public static func exportJSON(_ d: Dashboard) -> Data {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return (try? e.encode(d)) ?? Data("{}".utf8)
    }

    static func html(_ text: String?) -> String {
        (text ?? "").replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// prescriberPrint: the one-page report for the print sheet.
    public static func prescriberHTML(_ d: Dashboard, now: Date) -> String {
        let j = journey(d)
        func row(_ k: String, _ v: String) -> String { "<tr><th>\(k)</th><td>\(v)</td></tr>" }
        let meals = d.meals.map { m in
            "<tr><td>\(m.eatenDate.map(dateTime) ?? "")</td><td>\(html(m.mealType))</td><td>\(html(m.item))</td><td>\(raw(m.calories) ?? "")</td><td>\(raw(m.proteinG) ?? "")</td></tr>"
        }.joined()
        let doses = d.doses.map { x in
            "<tr><td>\(x.takenDate.map(LogTime.weekdayDate) ?? "")</td><td>\(html(x.compound))</td><td>\(x.skipped == true ? "skipped" : raw(x.doseMg) ?? "")</td><td>\(html(x.site))</td></tr>"
        }.joined()
        let summary = [
            row("Verdict", verdictLabel(d, now: now)),
            row("Current weight", j.map { "\(num($0.current.lb, 1)) lb" } ?? "—"),
            row("Start weight", j.map { "\(num($0.startLb, 1)) lb" } ?? "—"),
            row("Goal", j?.goalLb.map { "\(num($0, 1)) lb" } ?? "—"),
            row("Change since start", j.map { "\(num($0.changeStart, 1)) lb" } ?? "—"),
            row("Change since tirzepatide", j.map { "\(num($0.changeTirz, 1)) lb" } ?? "—"),
        ].joined()
        return """
        <!DOCTYPE html><html><head><title>Log prescriber report</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; color: #111; padding: 24px; }
          h1 { margin: 0 0 4px; }
          .muted { color: #555; }
          table { border-collapse: collapse; width: 100%; margin: 16px 0; }
          th, td { text-align: left; padding: 6px 8px; border-bottom: 1px solid #ddd; vertical-align: top; }
          th { width: 30%; color: #555; font-weight: 600; }
        </style></head><body>
        <h1>Health log</h1>
        <p class="muted">Prescriber report · generated \(dateTime(now)) · times in \(LogTime.zone.identifier)</p>
        <h2>Summary</h2>
        <table>\(summary)</table>
        <h2>Doses</h2>
        <table><tr><th>Date</th><th>Compound</th><th>Dose</th><th>Site</th></tr>\(doses.isEmpty ? "<tr><td colspan=4>None</td></tr>" : doses)</table>
        <h2>Meals</h2>
        <table><tr><th>When</th><th>Type</th><th>Item</th><th>Cal</th><th>Protein</th></tr>\(meals.isEmpty ? "<tr><td colspan=5>None</td></tr>" : meals)</table>
        <p class="muted">Drug level is an estimate from half-life, not a lab measurement. Meal macros may be estimates.</p>
        </body></html>
        """
    }

    /// coachPackWindow: the last 28 days on one page, for a doctor.
    public static func coachPackHTML(_ d: Dashboard, now: Date, proteinTarget: Double?) -> String {
        let toKey = LogTime.today(now)
        let fromKey = LogTime.shift(toKey, -27)
        func inWin(_ k: String?) -> Bool { guard let k else { return false }; return k >= fromKey && k <= toKey }
        let j = journey(d)
        let weights = Analytics.smoothWeights(d).filter { inWin($0.day) }
        let foodDays = d.dailyTotals.filter { inWin($0.date) && $0.proteinG != nil }
        let hits = proteinTarget.map { t in foodDays.filter { ($0.proteinG ?? 0) >= t }.count }
        let avgPro = Analytics.mean(foodDays.compactMap { $0.proteinG })
        let thoughts = d.foodThoughts.filter { inWin($0.thoughtDate.map(LogTime.dayKey)) }
        let strong = thoughts.filter { ($0.strength ?? 0) >= 2 }.count
        let effects = d.sideEffects.filter { inWin($0.recordedOn) }
        let doses = d.doses.filter { inWin($0.takenDate.map(LogTime.dayKey)) }
        func row(_ k: String, _ v: String) -> String { "<tr><th>\(k)</th><td>\(v)</td></tr>" }
        var weightText = "No weigh-ins in this window"
        if let a = weights.first?.lb, let b = weights.last?.lb {
            weightText = "\(num(a, 1)) → \(num(b, 1)) lb (\(signed(b - a)) lb, \(weights.count) weigh-ins)"
        }
        var proteinText = "No food logged"
        if let hits, let t = proteinTarget { proteinText = "\(hits) of \(foodDays.count) logged days at \(num(t)) g or more" }
        else if !foodDays.isEmpty { proteinText = "Average \(num(avgPro)) g; no protein target set" }
        let summary = [
            row("Current weight", j.map { "\(num($0.current.lb, 1)) lb" } ?? "—"),
            row("Weight in this window", weightText),
            row("Protein hit rate", proteinText),
            row("Food thoughts", thoughts.isEmpty ? "None logged" : "\(thoughts.count) logged, \(strong) strong pull or craving"),
            row("Side effects", effects.isEmpty ? "None logged" : "\(effects.count) logged"),
            row("Doses", doses.isEmpty ? "None logged" : "\(doses.count) in this window"),
        ].joined()
        let doseRows = doses.map { x in
            "<tr><td>\(x.takenDate.map(LogTime.weekdayDate) ?? "")</td><td>\(html(x.compound))</td><td>\(x.skipped == true ? "skipped" : raw(x.doseMg) ?? raw(x.units) ?? "")</td><td>\(html(x.site))</td></tr>"
        }.joined()
        let effectRows = effects.map { e in
            "<tr><td>\(short(e.recordedOn))</td><td>\(html(e.effect))</td><td>\(raw(e.severity) ?? "")</td><td>\(html(e.notes))</td></tr>"
        }.joined()
        let none = "<tr><td colspan=4>None in this window</td></tr>"
        return """
        <!DOCTYPE html><html><head><title>Log 4-week coach pack</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; color: #111; padding: 24px; max-width: 740px; }
          h1 { margin: 0 0 4px; font-size: 24px; }
          h2 { margin: 22px 0 6px; font-size: 16px; }
          .muted { color: #555; margin: 0 0 16px; }
          table { border-collapse: collapse; width: 100%; margin: 8px 0 0; }
          th, td { text-align: left; padding: 6px 8px; border-bottom: 1px solid #ddd; vertical-align: top; font-size: 13px; }
          table.kv th { width: 40%; color: #555; font-weight: 600; }
        </style></head><body>
        <h1>4-week coach pack</h1>
        <p class="muted">\(short(fromKey)) to \(short(toKey)) · generated \(dateTime(now)) · \(LogTime.zone.identifier)</p>
        <h2>Summary</h2>
        <table class="kv">\(summary)</table>
        <h2>Doses</h2>
        <table><tr><th>Date</th><th>Compound</th><th>Dose</th><th>Site</th></tr>\(doseRows.isEmpty ? none : doseRows)</table>
        <h2>Side effects</h2>
        <table><tr><th>Date</th><th>Effect</th><th>Severity</th><th>Notes</th></tr>\(effectRows.isEmpty ? none : effectRows)</table>
        <p class="muted">Meal macros may be estimates. Drug level is not included. This pack covers the last 28 days only.</p>
        </body></html>
        """
    }
}
