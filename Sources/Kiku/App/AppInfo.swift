import Foundation

/// Single source of truth for the version shown in the UI. Keep in sync with
/// Resources/Info.plist (build-app.sh checks this).
enum AppInfo {
    static let version = "0.10.3"
}
