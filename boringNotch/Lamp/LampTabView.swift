import Defaults
import SwiftUI

struct LampTabView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var store = LampStore.shared
    @Default(.lampFocusMinutes) var minutes
    @State private var newTitle = ""

    /// The focus task takes over "Now" while its block runs or has just ended.
    private var shownFocus: LampFocusTask? {
        store.isFocusing || store.isFocusEnded ? store.day?.focusTask : nil
    }

    private var lists: LampLists { lampLists(store.day?.tasks ?? [], focusTaskId: shownFocus?.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            left.frame(maxWidth: .infinity)
            // The error card stands in for the server's content only; focus is local and works offline.
            Group {
                if store.error == nil { right } else { Color.clear }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { store.startVisible() }
        .onDisappear {
            store.stopVisible()
            vm.isHoveringCalendar = false
        }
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

    private var left: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let failure = store.error {
                card(failure)
            } else {
                // An older server sends no `focus`: no line and no streak.
                if let stats = store.day?.focus,
                   let line = lampFaceLine(isFocusing: store.isFocusing, blocksToday: stats.today,
                                           blockPending: store.isFocusEnded || store.unsynced > 0) {
                    Text(line).font(.caption).italic().foregroundStyle(.secondary).lineLimit(2)
                }
                now
                Spacer(minLength: 0)
            }
            if store.restart != nil {
                TextField("Next time start with…", text: $store.restartDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .onSubmit { Task { await store.sendRestart() } }
            }
            if store.error == nil { addField }
            focus
        }
    }

    private var now: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                header("Now")
                Spacer()
                Text(stats).font(.caption2).foregroundStyle(.secondary)
            }
            if let focus = shownFocus {
                focusNow(focus)
            } else if let task = lists.current {
                LampTaskRow(task: task, large: true)
            } else if let day = store.day {
                let left = day.practiceTotal - day.practiceDone
                Text("Nothing queued." + (left > 0 ? " · \(left) practice\(left == 1 ? "" : "s") left" : ""))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var stats: String {
        guard let focus = store.day?.focus else { return "" }
        return [focus.streak > 0 ? "\(focus.streak)d streak" : nil, focus.today > 0 ? "\(focus.today) today" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func focusNow(_ focus: LampFocusTask) -> some View {
        let done = store.day?.tasks.first { $0.id == focus.id }?.done ?? false
        let links = focus.links.compactMap { lampLink($0) }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Button { Task { await store.toggleTask(focus.id) } } label: {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(done ? "Mark as not done" : "Mark as done")
                LampFocusButton(id: focus.id)
                Text(focus.title).font(.title3).lineLimit(2)
            }
            if let next = focus.next {
                Text("Next: \(next)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 8) {
                ForEach(links, id: \.self) { url in
                    Button("↗ \(url.host ?? "link")") { NSWorkspace.shared.open(url) }
                        .buttonStyle(.plain).font(.caption).lineLimit(1)
                        .accessibilityLabel("Open link \(url.absoluteString)")
                        .help(url.absoluteString)
                }
            }
        }
    }

    private var addField: some View {
        VStack(alignment: .leading, spacing: 2) {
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
    }

    private var right: some View {
        let lists = lists
        return ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if let day = store.day, !day.practices.isEmpty {
                    header("Practice", "\(day.practiceDone)/\(day.practiceTotal)")
                    ForEach(day.practices, id: \.id) { practiceRow($0) }
                }
                if !lists.pad.isEmpty {
                    header("Pad")
                    ForEach(lists.pad, id: \.id) { LampTaskRow(task: $0) }
                }
                if !lists.inbox.isEmpty {
                    header("Inbox", "\(lists.inbox.count)")
                    ForEach(lists.inbox, id: \.id) { LampTaskRow(task: $0) }
                }
                if let q = store.day?.quote {
                    Text(q.text + (q.author.map { " — \($0)" } ?? ""))
                        .font(.caption2).italic().foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Scrolling must not count as the close gesture; the calendar's flag already does that.
        .onHover { vm.isHoveringCalendar = $0 }
        // An error removes this column, and a removed view may get no hover-out.
        .onDisappear { vm.isHoveringCalendar = false }
    }

    private func header(_ title: String, _ detail: String? = nil) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption.bold())
            if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
        }
        .padding(.top, 2)
    }

    private func practiceRow(_ p: LampPractice) -> some View {
        HStack(spacing: 6) {
            Button { Task { await store.togglePractice(p.id) } } label: {
                Image(systemName: p.done ? "checkmark.circle.fill" : "circle")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(p.done ? "Uncheck \(p.name)" : "Check \(p.name)")
            Text(p.name).font(.callout).lineLimit(1)
            Spacer(minLength: 0)
            if p.streak >= 2 {
                Text("\(p.streak)d").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var focus: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Offline during a block, the card hides "Now", so the line stays here then too.
            if let task = store.day?.focusTask, shownFocus == nil || store.error != nil {
                Label(task.title, systemImage: "target").font(.caption).lineLimit(1)
            }
            HStack(spacing: 6) {
                focusControl
                Button("Open The Lamp") { store.openLamp() }
            }
            .controlSize(.small)
            .lineLimit(1)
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
        HStack(spacing: 6) {
            if store.isFocusing {
                LampRemainingText(clock: store.clock)
                Spacer(minLength: 0)
                Button("+5 min") { store.extendFocus() }
                Button("Stop") { store.stopFocus() }
            } else if store.isFocusEnded {
                Text("Block done").font(.caption)
                Spacer(minLength: 0)
                Button("+5 min") { store.extendFocus() }
                Button("Done") { store.stopFocus() }
            } else {
                Picker("", selection: $minutes) {
                    ForEach(LampStore.lengths, id: \.self) { Text("\($0) min").tag($0) }
                }
                .labelsHidden().frame(width: 80)
                Spacer(minLength: 0)
                Button("Start") { store.startFocus() }
            }
        }
    }
}

private struct LampRemainingText: View {
    @ObservedObject var clock: LampClock
    var body: some View { Text(clock.text).font(.callout.monospacedDigit()) }
}
