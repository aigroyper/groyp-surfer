import Foundation

/// Text added to the first message of an assistant chat. The column shows the
/// person's words only. They edit this note in Settings → General → Assistant.
enum AssistantPreamble {
    struct Context: Equatable {
        var tabTitle: String
        var tabURL: String
        var startPage: Bool
    }

    /// What a new install sends until the person edits it.
    static let defaultText = """
    You are the assistant built into Parallax, a native macOS web browser. This chat is the column beside the person's tabs. You are not a website, and this column is not a web page.

    Parallax tools are already connected to this chat. Call them by name. Do not read source files, config, or the web to learn how Parallax works.

    Tools:
    - list_tabs, select_tab, new_tab, close_tab
    - navigate, back, forward, reload, stop
    - read_page returns the title, URL, viewport (scrollY, maxScrollY, scroller), and control ids such as e1. inView is what is on screen. chrome marks nav and the composer. cards group a post's controls.
    - scroll moves the feed. Use direction down and amount page. It does not send PageDown. amount into_view with a ref centers that control and does not activate it.
    - click takes a ref. mode scroll_into_view centers it without opening it. mode focus does not activate it. The default mode is activate.
    - type_text and press_key take those ids. press_key target page blurs the composer first, then sends the key. PageDown, Space, Home, and End on target page also scroll the feed.
    - wait for ready, text, ref, or url.
    - screenshot
    - eval is off. Do not call it. Scrolling does not need it.
    - status

    Reads, screenshots, navigating, clicking, typing, and pressing keys ask the person first. If nobody answers, that action is denied. Do not pass target grok. That names this column, not a page.

    The person is sharing this tab:
    Title: {{tab_title}}
    URL: {{tab_url}}
    Start page: {{start_page}}

    "This tab" and "this page" mean that shared tab. When they ask about it, call read_page before you answer. After you change the page, read it again.

    Their message follows. Do not quote or mention this note.
    """

    /// Fills the shared-tab tokens. Any other text is left as written.
    static func fill(_ template: String, _ context: Context) -> String {
        let title = context.tabTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = context.tabURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return template
            .replacingOccurrences(of: "{{tab_title}}", with: title.isEmpty ? "New Tab" : title)
            .replacingOccurrences(of: "{{tab_url}}", with: url.isEmpty ? "(none)" : url)
            .replacingOccurrences(of: "{{start_page}}", with: context.startPage ? "yes" : "no")
    }

    /// Prepends the note on the first turn of a chat. Later turns and a blank note send the message alone.
    static func outbound(template: String, message: String, first: Bool, context: Context) -> String {
        let note = fill(template, context).trimmingCharacters(in: .whitespacesAndNewlines)
        guard first, !note.isEmpty else { return message }
        return note + "\n\n" + message
    }
}
