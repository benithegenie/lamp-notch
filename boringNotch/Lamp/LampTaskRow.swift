import SwiftUI

/// Chooses the task to focus on; pressing the chosen one clears it.
struct LampFocusButton: View {
    let id: Int
    @ObservedObject var store = LampStore.shared

    var body: some View {
        let isTarget = store.day?.focusTask?.id == id
        let label = isTarget ? "Stop focusing on this task" : "Focus on this task"
        Button { Task { await store.setFocusTask(id) } } label: {
            Image(systemName: "target").foregroundStyle(isTarget ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

struct LampTaskRow: View {
    let task: LampTask
    var large = false
    @State private var hovering = false

    var body: some View {
        let store = LampStore.shared
        HStack(spacing: 6) {
            Button { Task { await store.toggleTask(task.id) } } label: {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.done ? "Mark as not done" : "Mark as done")
            LampFocusButton(id: task.id)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(task.title).font(large ? .title3 : .callout).lineLimit(large ? 2 : 1)
                    if task.starred { Text("★").font(.caption).foregroundStyle(.yellow) }
                }
                if let sub = lampSubLine(task) {
                    Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if !task.done, let iso = task.dueDate {
                let due = lampDue(iso, today: lampISODate())
                Text(due.text).font(.caption2).foregroundStyle(color(due.state)).fixedSize()
            }
            if let url = lampLink(task.notes) {
                Button { NSWorkspace.shared.open(url) } label: { Text("↗") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open link")
                    .help(url.absoluteString)
            }
            // Hidden by opacity so the row does not shift under the pointer.
            Button { Task { await store.deleteTask(task.id) } } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .accessibilityLabel("Delete task")
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityAction(named: "Delete task") { Task { await store.deleteTask(task.id) } }
        .help(task.goal ?? task.area ?? "")
    }

    private func color(_ state: LampDueState) -> Color {
        switch state {
        case .late: Color(red: 1, green: 0.35, blue: 0.2)
        case .today: Color(red: 1, green: 0.75, blue: 0.1)
        case .tomorrow, .later: .secondary
        }
    }
}
