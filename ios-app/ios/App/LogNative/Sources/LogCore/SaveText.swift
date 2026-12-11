import Foundation

/// Plain words for what happened to a save. The log answers with short codes such as
/// "out_of_range" or "rate_limited"; people should never see those.
public enum SaveText {
    /// Every queued save, not just doses, so nobody thinks it already reached the log.
    public static let queued = "Saved on this iPhone. It will send when you’re back online."
    /// Shown for a rejected sign-in, whether it was a passcode or an account.
    public static let signedOut = "You were signed out. Sign in again, then save."

    /// Why a save failed, in plain words. `action` is the log-write action, when known, so a
    /// range error can name the thing that looks wrong.
    public static func failure(_ error: Error, action: String? = nil) -> String {
        switch error {
        case let e as LogError:
            switch e {
            case .unauthorized: return signedOut
            case .forbidden: return "This account can’t change that."
            case .server(let code), .transientServer(let code): return failure(code: code, action: action)
            case .network, .decoding: return e.message
            }
        case is CancellationError:
            return "The save was cancelled. Try again."
        default:
            return "Couldn’t save. Try again."
        }
    }

    /// A log-write error code as a sentence. Text that is already a sentence passes through.
    public static func failure(code: String, field: String? = nil, action: String? = nil) -> String {
        let c = code.trimmingCharacters(in: .whitespaces)
        guard isCode(c) else { return c.isEmpty ? "Couldn’t save. Try again." : c }
        switch c {
        case "out_of_range", "invalid_number":
            return outOfRange(field: field, action: action, notANumber: c == "invalid_number")
        case "required":
            return "Something required is missing. Fill it in and try again."
        case "invalid_enum", "invalid_list", "invalid_entry", "invalid_text", "too_long", "too_many", "validation_failed":
            return "Something in this entry isn’t valid. Check it and try again."
        case "invalid_date", "invalid_timestamp", "date_out_of_range":
            return "That date or time can’t be saved. Pick another and try again."
        case "invalid_id", "not_found":
            return "That entry is no longer in your log. Pull down to refresh."
        case "rate_limited":
            return "Too many saves in a row. Wait a minute and try again."
        case "unauthorized":
            return signedOut
        case "forbidden":
            return "This account can’t change that."
        case "sign_failed":
            return "The photo upload couldn’t start. Try again."
        case "invalid_action", "invalid_json":
            return "This version of the app sent something the log didn’t understand. Update the app and try again."
        default:
            // write_failed, save_failed, delete_failed, query_failed, server_error, empty_result…
            return "Your log couldn’t save this right now. Try again in a moment."
        }
    }

    private static func outOfRange(field: String?, action: String?, notANumber: Bool) -> String {
        let f = field ?? ""
        let a = action ?? ""
        if f.contains("weight_lb") || (f.isEmpty && ["weigh_in", "weight_update"].contains(a)) {
            return "That weight looks off. Enter a number from 50 to 600 lb."
        }
        if f == "dose_mg" || (f.isEmpty && ["dose_log", "dose_update"].contains(a)) {
            return "That dose looks off. Enter a number from 0.05 to 50 mg."
        }
        if a == "measurement" {
            return "That measurement looks off. Check the number and try again."
        }
        return notANumber
            ? "Enter a number and try again."
            : "A number is outside the allowed range. Check it and try again."
    }

    /// Server codes are lowercase words joined by underscores; sentences have spaces.
    private static func isCode(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { $0 == "_" || ("a"..."z").contains($0) }
    }
}
