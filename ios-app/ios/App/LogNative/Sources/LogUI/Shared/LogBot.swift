import Foundation

/// Meal logging opens the Log bot in the OpenBot app.
/// The address lives here only.
enum LogBot {
    static let urlString = "openbot://live-activity?server=6fc3f869-f52d-45cc-874e-864f2fb16ff0&agent=agent-6277acbd-6817-4357-9545-ed423e6662de"

    static var url: URL? { URL(string: urlString) }

    /// Shown when the system can't open the link, usually because OpenBot isn't installed.
    static let unavailableMessage = "OpenBot isn’t installed."
}
