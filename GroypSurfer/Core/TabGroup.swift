import SwiftUI

/// Chrome's tab group colors.
enum TabGroupColor: String, Codable, CaseIterable, Identifiable {
    case grey, blue, red, yellow, green, pink, purple, cyan, orange
    var id: String { rawValue }

    var label: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .grey: Color(red: 0.55, green: 0.57, blue: 0.60)
        case .blue: Color(red: 0.33, green: 0.56, blue: 0.96)
        case .red: Color(red: 0.92, green: 0.33, blue: 0.30)
        case .yellow: Color(red: 0.98, green: 0.74, blue: 0.18)
        case .green: Color(red: 0.24, green: 0.69, blue: 0.40)
        case .pink: Color(red: 0.95, green: 0.38, blue: 0.67)
        case .purple: Color(red: 0.67, green: 0.42, blue: 0.95)
        case .cyan: Color(red: 0.13, green: 0.73, blue: 0.82)
        case .orange: Color(red: 0.98, green: 0.55, blue: 0.22)
        }
    }

    /// The color after `used`, so new groups don't repeat until every color is taken.
    static func next(after used: [TabGroupColor]) -> TabGroupColor {
        allCases.first { !used.contains($0) } ?? allCases[used.count % allCases.count]
    }
}

/// A named, colored run of adjacent tabs in one window. Collapsed groups hide their tabs.
struct TabGroup: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var title: String = ""
    var color: TabGroupColor = .blue
    var collapsed = false
}

/// One thing in the tab strip: a group's header chip or a tab.
enum StripItem: Identifiable {
    case header(TabGroup)
    case tab(BrowserTab)

    var id: String {
        switch self {
        case .header(let group): "group-\(group.id)"
        case .tab(let tab): tab.id.uuidString
        }
    }
}
