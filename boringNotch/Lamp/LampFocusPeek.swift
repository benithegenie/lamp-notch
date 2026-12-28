import SwiftUI

/// Small drop-down under the closed notch while an ended block can still be extended.
struct LampFocusPeek: View {
    @ObservedObject var store = LampStore.shared

    var body: some View {
        VStack(spacing: 4) {
            Text(store.day?.focusTask?.title ?? "Focus block done").font(.callout).lineLimit(1)
            if let next = store.day?.focusTask?.next {
                Text("Next: \(next)").font(.caption2).lineLimit(1)
            }
            HStack {
                Button("+5 min") { store.extendFocus() }
                Button("Done") { store.stopFocus() }
            }
            if let message = store.focusError {
                Text(message).font(.caption2).foregroundStyle(.red)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.gray)
        .frame(width: 300)
        .padding(.bottom, 10)
    }
}
