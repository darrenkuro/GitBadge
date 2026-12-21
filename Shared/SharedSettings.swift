import Foundation

// Settings the app writes to the app group and the extension reads.
enum SharedSettings {
    // Posted by the app after each write; the extension then reads everything again.
    static let changed = Notification.Name("com.darrenkuro.GitBadge.settingsChanged")

    static let includes = "includes"    // [String], absolute folder paths
    static let bookmarks = "bookmarks"  // [String: Data], a plain bookmark per include
    static let excludes = "excludes"    // [String], absolute paths and folder-name globs
    static let limit = "limit"          // Int, the crowded-folder threshold
    static let git = "git"              // String, the git the app found, symlinks resolved; absent if none

    // The app group's defaults; its ID comes from the GitBadgeAppGroup Info.plist key.
    static let defaults: UserDefaults? = (Bundle.main.object(forInfoDictionaryKey: "GitBadgeAppGroup")
        as? String).flatMap(UserDefaults.init(suiteName:))
}
