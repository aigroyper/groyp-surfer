import Foundation

/// Third-party ad and tracker hosts for every site.
/// The list is compiled into the app. Turning the setting off removes it.
/// YouTube and Prime Video keep their own rules as well.
enum TrackerBlock {
    static let ruleIdentifier = "parallax.trackers"
    static var rulesJSON: String { WebAdBlock.rulesJSON }
}
