import SwiftUI

/// Closed-notch live activity: remaining focus time, laid out like the music one.
struct LampFocusCountdown: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var lamp = LampStore.shared

    var body: some View {
        HStack {
            Image(systemName: "lamp.desk.fill")
                .foregroundStyle(.gray)
                .frame(width: max(0, vm.effectiveClosedNotchHeight - 12), height: max(0, vm.effectiveClosedNotchHeight - 12))
            Rectangle()
                .fill(.black)
                .frame(width: vm.closedNotchSize.width - cornerRadiusInsets.closed.top)
            Text(lamp.remainingText)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.gray)
                .frame(width: max(0, vm.effectiveClosedNotchHeight - 12) + 20, alignment: .center)
        }
        .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
    }
}
