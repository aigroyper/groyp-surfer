import SwiftUI

/// Tasks running in the background of this window's column, above the thread (TabStore+Tasks.swift).
/// A row shows the task's question and whether it is working, waiting on the person, or done.
/// Clicking it puts that task in the column; the button on the right stops or dismisses it.
struct PanelTaskList: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore

    var body: some View {
        if !store.backgroundTasks.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                PanelSectionRule(title: "Tasks", count: store.backgroundTasks.count)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                ForEach(store.backgroundTasks, id: \.taskKey) { task in
                    PanelTaskRow(store: store, task: task)
                }
            }
            .padding(.horizontal, theme.space.s)
            .padding(.bottom, theme.space.s)
            .overlay(alignment: .bottom) { Rectangle().fill(theme.stroke).frame(height: 1) }
        }
    }
}

private struct PanelTaskRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var task: AssistantSession
    @State private var hovering = false

    private enum State { case working, waiting, done, stopped }

    private var state: State {
        if task.injectionAlert != nil { return .waiting }
        if task.busy { return .working }
        return task.finishedUnseen ? .done : .stopped
    }

    private var detail: String {
        switch state {
        case .working: "Working"
        case .waiting: "Needs you: a page tries to instruct the assistant"
        case .done: "Done. Open to read the reply"
        case .stopped: "Stopped"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { store.showTask(task) } label: {
                HStack(spacing: 10) {
                    statusIcon
                        .frame(width: 16, height: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.taskTitle)
                            .font(theme.ui(TypeScale.callout, state == .done ? .medium : .regular))
                            .foregroundStyle(theme.text)
                            .lineLimit(1)
                        Text(detail)
                            .font(theme.ui(TypeScale.footnote))
                            .foregroundStyle(state == .waiting ? theme.text : theme.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show this task")
            if task.busy {
                ChromeButton(symbol: .square, help: "Stop this task", size: 26) { store.stopTask(task) }
            } else {
                ChromeButton(symbol: .x, help: "Remove from the list. The thread stays in history.", size: 26) {
                    store.dismissTask(task)
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(theme.cardShape.fill(hovering ? theme.surfaceHover : .clear))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(task.taskTitle), \(detail)")
    }

    @ViewBuilder private var statusIcon: some View {
        switch state {
        case .working:
            TimelineView(.animation) { context in
                Icon(.circleDashed, size: 15)
                    .foregroundStyle(theme.textSecondary)
                    .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) * 180))
            }
        case .waiting:
            Icon(.triangleAlert, size: 15).foregroundStyle(theme.text)
        case .done:
            Icon(.circleCheck, size: 15).foregroundStyle(theme.text)
        case .stopped:
            Icon(.circleX, size: 15).foregroundStyle(theme.textTertiary)
        }
    }
}

extension AssistantSession {
    /// Stable identity for SwiftUI lists of tasks.
    var taskKey: ObjectIdentifier { ObjectIdentifier(self) }
}
