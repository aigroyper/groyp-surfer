import AppKit
import SwiftUI

/// Every icon the app draws. Groyp Surfer uses Lucide (https://lucide.dev, ISC license) for all of its
/// icons, so they share one stroke style. Each case's raw value is the Lucide icon name. A `-fill`
/// suffix is the same outline with its shape filled, for "on" states such as a saved bookmark.
///
/// The SVGs are bundled in `Icons.xcassets/Lucide` as template vector images. To add an icon,
/// add a case here and run `scripts/import-lucide.py`, which copies the SVGs from a pinned
/// lucide-static release. `LucideTests` fails if a case has no asset.
enum Lucide: String, CaseIterable, Sendable {
    // Navigation and window
    case arrowLeft = "arrow-left"
    case arrowRight = "arrow-right"
    case arrowUp = "arrow-up"
    case arrowUpRight = "arrow-up-right"
    case chevronDown = "chevron-down"
    case chevronLeft = "chevron-left"
    case chevronRight = "chevron-right"
    case chevronUp = "chevron-up"
    case chevronsRight = "chevrons-right"
    case externalLink = "square-arrow-out-up-right"
    case maximize = "maximize-2"
    case appWindow = "app-window"
    case appWindowMac = "app-window-mac"
    case panelTop = "panel-top"
    case layers
    case layoutGrid = "layout-grid"
    case columns2 = "columns-2"
    case columns3 = "columns-3"
    case pictureInPicture = "picture-in-picture-2"

    // Actions
    case x
    case plus
    case minus
    case check
    case search
    case zoomIn = "zoom-in"
    case rotateCw = "rotate-cw"
    case refreshCw = "refresh-cw"
    case refreshCcwDot = "refresh-ccw-dot"
    case undo = "undo-2"
    case history
    case pencil
    case squarePen = "square-pen"
    case highlighter
    case underline
    case strikethrough
    case mousePointer = "mouse-pointer"
    case stickyNote = "sticky-note"
    case penLine = "pen-line"
    case eraser
    case redo = "redo-2"
    case monitorUp = "monitor-up"
    case importFile = "import"
    case trash = "trash-2"
    case copy
    case scissors
    case clipboardPaste = "clipboard-paste"
    case copyPlus = "copy-plus"
    case share
    case download
    case circleArrowDown = "circle-arrow-down"
    case circleArrowDownFill = "circle-arrow-down-fill"
    case link
    case linkPlus = "link-2"
    case ellipsis
    case ellipsisVertical = "ellipsis-vertical"
    case play
    case playFill = "play-fill"
    case pause
    case pauseFill = "pause-fill"
    case circlePause = "circle-pause"
    case square
    case squareFill = "square-fill"
    case printer
    case aArrowDown = "a-arrow-down"
    case aArrowUp = "a-arrow-up"

    // Status
    case info
    case circleHelp = "circle-help"
    case badgeHelp = "badge-help"
    case circleCheck = "circle-check"
    case circleX = "circle-x"
    case squareX = "square-x"
    case octagonX = "octagon-x"
    case octagonAlert = "octagon-alert"
    case triangleAlert = "triangle-alert"
    case clockAlert = "clock-alert"
    case circleDashed = "circle-dashed"
    case ban
    case wifiOff = "wifi-off"
    case unplug
    case shield
    case shieldCheck = "shield-check"
    case shieldAlert = "shield-alert"
    case shieldOff = "shield-off"
    case hand
    case bell
    case moon
    case gauge
    case mapPin = "map-pin"
    case lightbulb

    // Things
    case star
    case starFill = "star-fill"
    case bookmarkPlus = "bookmark-plus"
    case folder
    case folderFill = "folder-fill"
    case folderOpen = "folder-open"
    case file
    case fileText = "file-text"
    case fileX = "file-x"
    case bookOpenText = "book-open-text"
    case bookOpenCheck = "book-open-check"
    case textAlignStart = "text-align-start"
    case textSearch = "text-search"
    case list
    case listChecks = "list-checks"
    case listX = "list-x"
    case globe
    case network
    case cloud
    case server
    case laptop
    case cpu
    case memoryStick = "memory-stick"
    case command
    case terminal
    case code
    case hammer
    case wrench
    case settings
    case toggleRight = "toggle-right"
    case slidersHorizontal = "sliders-horizontal"
    case palette
    case package
    case puzzle
    case pin
    case pinOff = "pin-off"
    case folderPlus = "folder-plus"
    case notebookPen = "notebook-pen"
    case filePlus = "file-plus"
    case archive
    case image
    case video
    case tvPlay = "tv-minimal-play"
    case music
    case mic
    case volume = "volume-2"
    case volumeX = "volume-x"
    case lock
    case lockOpen = "lock-open"
    case key
    case keyRound = "key-round"
    case eye
    case eyeOff = "eye-off"
    case user
    case users
    case contact
    case clock
    case sparkles
    case messageSquare = "message-square"
    case messageSquareMore = "message-square-more"
    case panelLeft = "panel-left"
    case panelRight = "panel-right"
    case messageSquareText = "message-square-text"
    case messageCircleQuestion = "message-circle-question-mark"
    case paperclip
    case focus
    case asterisk

    /// A sized template image. Use it where SwiftUI hands the label to AppKit, such as a
    /// `Menu` label, which draws an image at its own size and ignores `.frame`.
    func image(size: CGFloat = 16) -> Image {
        nsImage(size: size).map { Image(nsImage: $0) } ?? Image(assetName)
    }

    /// The asset name inside `Icons.xcassets`.
    var assetName: String { "Lucide/\(rawValue)" }

    /// A template image for AppKit (menus, buttons). Tint it with `contentTintColor` or let the
    /// menu draw it in its text color.
    func nsImage(size: CGFloat = 16) -> NSImage? {
        guard let source = NSImage(named: assetName), let image = source.copy() as? NSImage else { return nil }
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        return image
    }
}

/// A Lucide icon, tinted by the foreground style like an SF Symbol. `size` is the side of the
/// 24-unit Lucide box; the drawn glyph is about 5/6 of it. Lucide strokes are 2 units, so a
/// 16-point icon draws a 1.33-point line.
struct Icon: View {
    let icon: Lucide
    var size: CGFloat

    init(_ icon: Lucide, size: CGFloat = 16) {
        self.icon = icon
        self.size = size
    }

    var body: some View {
        Image(icon.assetName)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension Label where Title == Text, Icon == Image {
    /// A label with a Lucide icon, for menus and buttons (in place of a system-image label). It uses a
    /// sized template image because a menu item can only draw an image, not a view.
    init(_ title: String, icon: Lucide, size: CGFloat = 16) {
        self.init {
            Text(title)
        } icon: {
            icon.image(size: size)
        }
    }
}
