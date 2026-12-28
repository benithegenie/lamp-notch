import Defaults
import SwiftUI

struct LampTabView: View {
    @ObservedObject var store = LampStore.shared
    @Default(.lampFocusMinutes) var minutes
    @State private var newTitle = ""

    var body: some View {
        // The error card stands in for the server's content only; focus is local and works offline.
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onAppear { store.startVisible() }
            .onDisappear { store.stopVisible() }
    }

    private func card(_ failure: LampFailure) -> some View {
        var text = "The Lamp is unreachable"
        var retry = true
        switch failure {
        case .notConfigured: text = "Add the Lamp address and token in Settings"; retry = false
        case .client(.unauthorized): text = "The Lamp refused the token — check Settings"; retry = false
        case .client: break
        }
        return VStack(spacing: 8) {
            Text(text).font(.callout).foregroundStyle(.gray)
            if retry { Button("Retry") { Task { await store.refresh() } } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 16) {
            if let failure = store.error { card(failure) } else { tasks }
            VStack(alignment: .leading, spacing: 6) {
                if store.error == nil { practices } else { Spacer(minLength: 0) }
                focus
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 4)
    }

    private var tasks: some View {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(store.day?.tasks ?? [], id: \.id) { t in
                            HStack(spacing: 6) {
                                Button { Task { await store.toggleTask(t.id) } } label: {
                                    Image(systemName: t.done ? "checkmark.circle.fill" : "circle")
                                }.buttonStyle(.plain)
                                focusButton(t.id)
                                Text(t.title).font(.callout).lineLimit(1)
                                if t.starred { Text("★").font(.caption).foregroundStyle(.yellow) }
                                if let sub = t.goal ?? t.area {
                                    Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                TextField("Add a task", text: $newTitle)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .onSubmit {
                        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !title.isEmpty else { return }
                        Task { if await store.addTask(title) { newTitle = "" } }
                    }
                if store.pending > 1 {
                    Text("waiting…").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
    }

    private func focusButton(_ id: Int) -> some View {
        let isTarget = store.day?.focusTask?.id == id
        let label = isTarget ? "Stop focusing on this task" : "Focus on this task"
        return Button { Task { await store.setFocusTask(id) } } label: {
            Image(systemName: "target").foregroundStyle(isTarget ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private var practices: some View {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(store.day?.practices ?? [], id: \.id) { p in
                            HStack(spacing: 6) {
                                Button { Task { await store.togglePractice(p.id) } } label: {
                                    Image(systemName: p.done ? "checkmark.square.fill" : "square")
                                }.buttonStyle(.plain)
                                Text(p.name).font(.callout).lineLimit(1)
                                Spacer(minLength: 0)
                                Text("\(p.streak)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let q = store.day?.quote {
                            Text(q.text + (q.author.map { " — \($0)" } ?? ""))
                                .font(.caption2).italic().foregroundStyle(.secondary)
                                .padding(.top, 4)
                        }
                    }
                }
    }

    private var focus: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let task = store.day?.focusTask {
                Text(task.title).font(.callout).lineLimit(1)
                if let next = task.next {
                    Text("Next: \(next)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            focusControl
            if let message = store.focusError {
                Text(message).font(.caption2).foregroundStyle(.red)
            }
            if store.unsynced > 0 {
                Text("\(store.unsynced) focus block\(store.unsynced == 1 ? "" : "s") waiting to sync")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var focusControl: some View {
        HStack {
            if store.isFocusing {
                LampRemainingText(clock: store.clock)
                Spacer()
                Button("+5 min") { store.extendFocus() }
                Button("Stop") { store.stopFocus() }
            } else if store.isFocusEnded {
                Text("Block done").font(.callout)
                Spacer()
                Button("+5 min") { store.extendFocus() }
                Button("Done") { store.stopFocus() }
            } else {
                Picker("", selection: $minutes) {
                    ForEach(LampStore.lengths, id: \.self) { Text("\($0) min").tag($0) }
                }
                .labelsHidden().frame(width: 90)
                Spacer()
                Button("Start") { store.startFocus() }
            }
        }
    }
}

private struct LampRemainingText: View {
    @ObservedObject var clock: LampClock
    var body: some View { Text(clock.text).font(.callout.monospacedDigit()) }
}
