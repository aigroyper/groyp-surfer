import Foundation

/// A default folder whose name changed with the app's: ~/Documents/Parallax Notes became
/// ~/Documents/Groyp Surfer Notes, and ~/Downloads/Parallax Recordings became
/// ~/Downloads/Groyp Surfer Recordings.
///
/// The old folder is renamed to the new name in place: one move inside the same parent, nothing
/// copied and nothing deleted. A folder the person picked themselves is never touched. If both
/// folders exist, neither is moved.
enum RenamedFolder {
    enum Plan: Equatable {
        /// The person chose a folder of their own: leave the old default where it is.
        case leaveAlone
        /// Use the new folder: it exists already, or there is no old folder to bring along.
        case useCurrent
        /// Rename the old folder to the new name, then use it.
        case moveLegacy
        /// Keep using the old folder under its old name: the new one exists but is empty while the
        /// old one has files, so it can't be renamed without deleting the empty one first.
        case useLegacy
    }

    static func plan(legacy: URL, current: URL, customFolderChosen: Bool,
                     fileManager fm: FileManager = .default) -> Plan {
        if customFolderChosen { return .leaveAlone }
        guard isDirectory(legacy, fm) else { return .useCurrent }
        guard fm.fileExists(atPath: current.path) else { return .moveLegacy }
        if isDirectory(current, fm), isEmpty(current, fm), !isEmpty(legacy, fm) { return .useLegacy }
        return .useCurrent
    }

    /// The folder to use as the default, after renaming the old one if the plan says so and `allowMove`
    /// is true. If the rename isn't allowed or fails, the old folder stays in use, so its files don't
    /// seem to disappear.
    static func resolve(legacy: URL, current: URL, customFolderChosen: Bool = false, allowMove: Bool,
                        fileManager fm: FileManager = .default) -> URL {
        switch plan(legacy: legacy, current: current, customFolderChosen: customFolderChosen, fileManager: fm) {
        case .leaveAlone, .useCurrent:
            return current
        case .useLegacy:
            return legacy
        case .moveLegacy:
            guard allowMove else { return legacy }
            do {
                try fm.moveItem(at: legacy, to: current)
                return current
            } catch {
                return legacy
            }
        }
    }

    /// Whether this process may rename the person's real folders. Not under XCTest (the test host is the
    /// app itself) and not in scripted `-NGAutomation` runs: those use the old folder if it is there.
    static var mayMoveRealFolders: Bool {
        let info = ProcessInfo.processInfo
        if info.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil { return false }
        return !info.arguments.contains("-NGAutomation")
    }

    private static func isDirectory(_ url: URL, _ fm: FileManager) -> Bool {
        var dir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }

    /// No entries other than hidden files such as .DS_Store.
    private static func isEmpty(_ url: URL, _ fm: FileManager) -> Bool {
        let items = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.isEmpty
    }
}
