import BiblioCore
import SwiftUI

/// Subtle colors for availability and for this account's relationship to an item.
/// Colors only reinforce text and symbols, never replace them.
enum StatusColors {
    /// Title-level availability ("AVAILABLE", "UNAVAILABLE", "ON_ORDER", …).
    static func availability(_ status: String?) -> Color {
        switch status {
        case "AVAILABLE": .green
        case "UNAVAILABLE", "NOT_AVAILABLE": .orange
        case "ON_ORDER": .teal
        default: .secondary
        }
    }

    static func copy(_ copy: CopyAvailability) -> Color { copy.kind.color }

    static func account(_ status: AccountStatus) -> Color {
        switch status {
        case .onHold(ready: true, _): .green
        case .onHold: .blue
        case .checkedOut(let due, let digital): !digital && due.map(DateText.isPast) == true ? .red : .purple
        }
    }
}

/// A copy's status, grouped by the core (`biblio_copy_t.kind`) from the library's own wording
/// ("In", "Out", "Held", "In-Process", …).
nonisolated enum CopyKind: String, Sendable {
    case available, onOrder, out, held, transit, repair, missing, withdrawn, claimsReturned, libraryUseOnly, other

    var systemImage: String {
        switch self {
        case .available: "checkmark.circle.fill"
        case .onOrder: "shippingbox"
        case .out: "clock"
        case .held: "bag"
        case .transit: "arrow.left.arrow.right"
        case .repair: "bandage"
        case .missing: "questionmark.circle"
        case .withdrawn: "xmark.circle"
        case .claimsReturned: "exclamationmark.circle"
        case .libraryUseOnly: "building.columns"
        case .other: "circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .available: .green
        case .onOrder: .teal
        case .out: .orange
        case .held: .purple
        case .transit: .indigo
        case .repair: .brown
        case .missing: .red
        case .withdrawn: .gray
        case .claimsReturned: .pink
        case .libraryUseOnly: .blue
        case .other: .orange
        }
    }
}

extension AccountStatus {
    var label: String {
        switch self {
        case .onHold(ready: true, _): "Ready for pickup"
        case .onHold(_, let position?): "On hold · #\(position) in line"
        case .onHold: "On hold"
        case .checkedOut(let due?, true): "Checked out until \(DateText.format(due))"
        case .checkedOut(let due?, false): DateText.isPast(due) ? "Overdue" : "Checked out · due \(DateText.format(due))"
        case .checkedOut: "Checked out"
        }
    }

    var systemImage: String {
        switch self {
        case .onHold(ready: true, _): "bag.fill"
        case .onHold: "tray.and.arrow.down.fill"
        case .checkedOut: "book.fill"
        }
    }
}

/// Small capsule naming this account's status for an item, wherever the item shows: list rows
/// and the detail pane. With the account's hold, it names the hold's own state.
struct AccountStatusTag: View {
    var status: AccountStatus
    /// The hold itself, when known, for its state ("In transit", "Paused") and pickup date.
    var hold: Hold? = nil

    var body: some View {
        // On a narrow screen a ready hold says just "Pick up by", and only then does the label
        // truncate.
        ViewThatFits(in: .horizontal) {
            tag().fixedSize(horizontal: true, vertical: true)
            tag(brief: true).fixedSize(horizontal: true, vertical: true)
            tag(brief: true).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func tag(brief: Bool = false) -> some View {
        let (label, symbol, color) = hold.map { Self.describe($0, brief: brief) }
            ?? (status.label, status.systemImage, StatusColors.account(status))
        return HStack(spacing: 4) {
            Image(systemName: symbol)
                .imageScale(.small)
            Text(label)
                .lineLimit(1)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.12), in: Capsule())
    }

    /// A hold's words, symbol, and color: ready, in transit, paused, or waiting, with its place in line.
    /// `brief` words a ready hold's date as "Pick up by" ("Check out by" if digital).
    nonisolated static func describe(_ hold: Hold, brief: Bool = false) -> (String, String, Color) {
        let place = hold.position.map { " · #\($0) in line" } ?? ""
        let name = hold.statusName
        switch hold.rank {
        case BIBLIO_HOLD_READY:
            let symbol = hold.digital ? "arrow.down.circle.fill" : "bag.fill"
            guard let by = hold.pickupByDate.map(DateText.format) else { return (name, symbol, .green) }
            let short = hold.digital ? String(localized: "Check out by \(by)") : String(localized: "Pick up by \(by)")
            return (brief ? short : name + " by \(by)", symbol, .green)
        case BIBLIO_HOLD_IN_TRANSIT:
            return (name + place, "shippingbox.fill", .orange)
        case BIBLIO_HOLD_PAUSED:
            return (name + place, "pause.circle.fill", .secondary)
        default:
            return (name + place, "tray.and.arrow.down.fill", .blue)
        }
    }
}
