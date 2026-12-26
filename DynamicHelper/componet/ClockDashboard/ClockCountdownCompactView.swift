// Compact countdown: keep the readout and timer icon outside the physical notch.
import SwiftUI

struct ClockCountdownCompactView: View {
    @ObservedObject private var countdown = ClockCountdownStore.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = countdown.remainingSeconds(at: context.date)
            HStack(spacing: 6) {
                Image(systemName: "timer")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color(red: 0.72, green: 0.62, blue: 1.0))
                if IslandTypeManager.hasObstructedCenter { Spacer(minLength: 0) }
                Text(ClockCountdownStore.formatted(remaining))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
