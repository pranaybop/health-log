import Foundation

extension DiaryReport {
    /// A bounded, explicit export for the read-only OpenBot tools. The dashboard itself is never encoded.
    public func agentJSON() -> String? {
        let safe: [String: Any] = [
            "format": "log.daily.v1",
            "start": days.first ?? "",
            "end": days.last ?? "",
            "metrics": series.map { $0.metric.rawValue },
            "days": data
        ]
        guard JSONSerialization.isValidJSONObject(safe),
              let encoded = try? JSONSerialization.data(withJSONObject: safe, options: .sortedKeys)
        else { return nil }
        return String(data: encoded, encoding: .utf8)
    }
}
