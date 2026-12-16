import SwiftUI
import TFKManagerCore

struct LeaseRow: View {
    let lease: Lease

    var body: some View {
        HStack(spacing: 10) {
            if lease.kind == .dynamic {
                Circle()
                    .fill(lease.isOnline == true ? Color.green : Color.secondary.opacity(0.3))
                    .frame(width: 8, height: 8)
                    .accessibilityLabel(lease.isOnline == true ? Text("Online") : Text("Offline"))
            }
            VStack(alignment: .leading, spacing: 2) {
                if lease.hostname.isEmpty {
                    Text("Ohne Namen")
                        .foregroundStyle(.secondary)
                } else {
                    Text(lease.hostname)
                }
                Text(verbatim: "\(lease.ip) · \(lease.mac)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(lease.kind == .staticReservation ? String(localized: "Statisch") : String(localized: "Dynamisch"))
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(badgeColor.opacity(0.15), in: Capsule())
                .foregroundStyle(badgeColor)
        }
        .padding(.vertical, 1)
    }

    private var badgeColor: Color {
        lease.kind == .staticReservation ? .indigo : .teal
    }
}
