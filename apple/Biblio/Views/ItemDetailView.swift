import SwiftUI

/// Inspector pane for one item. Availability by location loads in the background.
/// The cover can be dragged onto Holds or onto any window's search field.
struct ItemDetailView: View {
    @Bindable var session: WindowSession
    var bib: Bib
    /// In a combined window, every card's relationship to the item shows, and holds pick a card.
    var cards: CombinedSession?

    @State private var copies: [CopyAvailability]?
    @State private var copiesError: String?
    @State private var fields: [DetailField] = []
    @State private var placing = false
    @State private var canceling = false
    @State private var confirmCancel = false
    @State private var showAllCopies = false
    @State private var paneWidth: CGFloat = 500

    private var transfer: BibTransfer { BibTransfer(subdomain: session.library.subdomain, bib: bib) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if cards == nil, let status = session.accountStatus(for: bib.id) {
                    VStack(alignment: .leading, spacing: 4) {
                        AccountStatusTag(status: status, hold: session.hold(for: bib.id))
                        if let hold = session.hold(for: bib.id) { PickupLine(hold: hold) }
                    }
                }
                if let cards {
                    CardsHoldSection(combined: cards, bib: bib)
                    ForEach(cards.borrowed(for: bib), id: \.login) { mark in
                        HStack(spacing: 6) {
                            CardChip(style: cards.style(mark.login), size: 16)
                            BorrowedLine(match: mark.match, library: session.library)
                        }
                    }
                } else {
                    holdSection
                    if let borrowed = session.borrowed.match(bib) {
                        BorrowedLine(match: borrowed, library: session.library)
                    }
                }
                if let summary = bib.summary {
                    Text(summary)
                        .font(.callout)
                        .textSelection(.enabled)
                }
                availabilitySection
                detailsSection
            }
            .padding()
            // A comfortable reading width on a landscape phone or a wide sheet.
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
        .navigationTitle(bib.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        // A list refresh bumps the revision, so the item's availability and details load again.
        .task(id: [bib.id, String(session.detailsRevision)]) {
            async let avail: Void = loadAvailability()
            async let details: Void = loadFields()
            _ = await (avail, details)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            CoverImage(url: bib.jacketLarge, format: bib.format)
                .frame(width: 110, height: 160)
                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                // Undocumented convenience: drop on Holds to place a hold, or on any search field to search.
                .draggable(transfer) { dragPreview }
            VStack(alignment: .leading, spacing: 6) {
                Text(bib.title)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                if let subtitle = bib.subtitle {
                    // Regular weight, as in the list: a subtitle, not a second title.
                    Text(subtitle).font(.headline.weight(.regular)).foregroundStyle(.secondary)
                }
                ForEach(bib.authors.prefix(3), id: \.self) { author in
                    Button(author) { session.runSearch("contributor:(\(author))", searchType: "bl") }
                        .buttonStyle(.borderless)
                        .help("Search for this author")
                }
                // Format, year, and edition, in the list row's style but a line each, using the room
                // beside the cover. The brief record keeps only the first edition statement; the full
                // record has them all.
                let edition = fields.first(where: \.isEdition)?.values.joined(separator: " · ") ?? bib.edition
                ForEach([session.library.formatName(bib.format), bib.displayDate, edition]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }, id: \.self) { line in
                    Text(line)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var dragPreview: some View {
        HStack {
            Image(systemName: "book.closed.fill")
            Text(bib.title).lineLimit(1)
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var holdSection: some View {
        if session.isGuest {
            VStack(alignment: .leading, spacing: 4) {
                AvailabilityBadge(bib: bib)
                if bib.holdable {
                    Button("Sign In to Place a Hold…", systemImage: "person.crop.circle") {
                        session.requestSignIn()
                    }
                    .buttonStyle(.bordered)
                }
            }
        } else if let hold = session.hold(for: bib.id) {
            VStack(alignment: .leading, spacing: 8) {
                AvailabilityBadge(bib: bib)
                if hold.canCheckOut {
                    CheckOutButton(session: session, hold: hold, title: bib.title)
                }
                if !hold.canCancel {
                    Label(hold.isReady && !hold.digital
                          ? "This library doesn’t allow canceling a hold that’s ready for pickup."
                          : "This library doesn’t allow canceling this hold online.",
                          systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button(role: .destructive) {
                        confirmCancel = true
                    } label: {
                        if canceling { ProgressView().controlSize(.small) }
                        else { Label("Cancel Hold", systemImage: "xmark.circle") }
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .disabled(canceling)
                    .confirmationDialog("Cancel your hold on “\(bib.title)”?", isPresented: $confirmCancel) {
                        Button("Cancel Hold", role: .destructive) {
                            canceling = true
                            Task {
                                await session.cancel([hold])
                                canceling = false
                            }
                        }
                        Button("Keep Hold", role: .cancel) {}
                    } message: {
                        if hold.isReady {
                            Text("This item is waiting for you. Canceling releases it to the next person.")
                        } else if let p = hold.position {
                            Text("You’ll lose your place (#\(p)) in line.")
                        }
                    }
                }
            }
        } else if session.accountStatus(for: bib.id) != nil {
            // Checked out: the tag above says so; no hold to place.
            VStack(alignment: .leading, spacing: 8) {
                AvailabilityBadge(bib: bib)
                if let checkout = session.checkout(for: bib.id), checkout.digital {
                    DigitalCheckoutButtons(session: session, checkout: checkout, bib: bib)
                }
            }
        } else if bib.holdable {
            VStack(alignment: .leading, spacing: 8) {
                AvailabilityBadge(bib: bib)
                // At the preferred pickup location: a menu here read as changing an existing
                // hold's location.
                Button {
                    placing = true
                    Task {
                        await session.placeHold(bib)
                        placing = false
                    }
                } label: {
                    if placing { ProgressView().controlSize(.small) }
                    else { Label("Hold", systemImage: "tray.and.arrow.down").fixedSize() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(placing)
            }
        } else {
            AvailabilityBadge(bib: bib)
        }
    }

    /// A copy's status, with its due date when it's checked out.
    private func copyStatus(_ copy: CopyAvailability) -> Text {
        var text = Text(copy.status).foregroundStyle(StatusColors.copy(copy))
        if let due = copy.dueDate {
            text = text + Text(" · due \(DateText.format(due))").foregroundStyle(.secondary)
        }
        return text
    }

    /// Where a copy sits: its collection and call number, if the library gives them.
    private func shelf(_ copy: CopyAvailability, separator: String) -> String? {
        let parts = [copy.collection, copy.callNumber].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: separator)
    }

    /// Whether the pane is too narrow for side-by-side columns: a phone, or a narrow pane on an
    /// iPad or Mac, whatever the size class says.
    private var compact: Bool { paneWidth < 460 }

    private var availabilitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Availability by Location").font(.headline)
            if let copies {
                if copies.isEmpty {
                    Text(bib.status == "ON_ORDER" ? "On order — no copies on the shelf yet." : "No copies listed.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    let shown = showAllCopies ? copies : Array(copies.prefix(12))
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        ForEach(shown) { copy in
                            GridRow {
                                Image(systemName: copy.kind.systemImage)
                                    .foregroundStyle(StatusColors.copy(copy))
                                    .imageScale(copy.kind == .available ? .medium : .small)
                                    .frame(minWidth: 18)
                                // Status under the branch when compact: three columns would clip on a phone.
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(copy.branch).lineLimit(2)
                                    #if os(iOS)
                                    // No hover on a touch screen, so the shelf shows under the branch.
                                    if let shelf = shelf(copy, separator: " · ") {
                                        Text(shelf).font(.caption).foregroundStyle(.secondary)
                                    }
                                    #endif
                                    if compact { copyStatus(copy).font(.subheadline) }
                                }
                                if !compact { copyStatus(copy) }
                            }
                            .font(.callout)
                            #if os(macOS)
                            .help(shelf(copy, separator: "\n") ?? "")
                            .accessibilityElement(children: .combine)
                            .accessibilityHint(shelf(copy, separator: ", ") ?? "")
                            #else
                            .accessibilityElement(children: .combine)
                            #endif
                        }
                    }
                    if copies.count > shown.count || showAllCopies && copies.count > 12 {
                        Button(showAllCopies ? "Show Fewer" : "Show All ^[\(copies.count) Copy](inflect: true)") {
                            withAnimation { showAllCopies.toggle() }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } else if let copiesError {
                Label(copiesError, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var detailsSection: some View {
        if !fields.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Details").font(.headline)
                if compact {
                    // Label over value: a phone's width is better spent on the values.
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(fields) { field in
                            VStack(alignment: .leading, spacing: 0) {
                                Text(field.label).font(.caption).foregroundStyle(.secondary)
                                Text(field.values.joined(separator: "\n")).textSelection(.enabled)
                            }
                            .font(.callout)
                        }
                    }
                } else {
                    Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
                        ForEach(fields) { field in
                            GridRow {
                                Text(field.label)
                                    .foregroundStyle(.secondary)
                                    .gridColumnAlignment(.trailing)
                                Text(field.values.joined(separator: "\n"))
                                    .textSelection(.enabled)
                            }
                            .font(.callout)
                        }
                    }
                }
            }
        }
    }

    private func loadAvailability() async {
        do {
            let result = try await session.client.availability(bib.id)
            withAnimation { copies = result }
        } catch {
            copiesError = error.localizedDescription
        }
    }

    private func loadFields() async {
        if let result = try? await session.client.detailFields(bib.id) {
            withAnimation { fields = result }
        }
    }
}

/// A digital checkout's Listen Now (or Read Now), which opens the library's access page, and
/// Return, which returns it early after asking.
struct DigitalCheckoutButtons: View {
    var session: WindowSession
    var checkout: Checkout
    var bib: Bib
    @State private var opening = false
    @State private var returning = false
    @State private var confirmReturn = false
    @Environment(\.openURL) private var openURL

    private var isAudio: Bool { bib.format == "AB" || bib.format.uppercased().contains("AUDIO") }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                opening = true
                Task {
                    if let url = await session.accessURL(checkout) { openURL(url) }
                    opening = false
                }
            } label: {
                if opening { ProgressView().controlSize(.small) }
                else if isAudio { Label("Listen Now", systemImage: "headphones").fixedSize() }
                else { Label("Read Now", systemImage: "book").fixedSize() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(opening)
            .help("Open it in the library’s app, such as Libby, or a browser")
            if checkout.canReturn {
                Button {
                    confirmReturn = true
                } label: {
                    if returning { ProgressView().controlSize(.small) }
                    else { Label("Return", systemImage: "arrow.uturn.backward.circle").fixedSize() }
                }
                .buttonStyle(.bordered)
                .disabled(returning)
                .confirmationDialog("Return “\(bib.title)” now?", isPresented: $confirmReturn) {
                    Button("Return", role: .destructive) {
                        returning = true
                        Task {
                            await session.returnCheckout(checkout, title: bib.title)
                            returning = false
                        }
                    }
                    Button("Keep It", role: .cancel) {}
                } message: {
                    Text("You’ll lose access at once. Borrowing it again may mean waiting in line.")
                }
            }
        }
    }
}

/// Checks out a ready eBook or audiobook hold, for reading or listening in the library's app.
struct CheckOutButton: View {
    var session: WindowSession
    var hold: Hold
    var title: String
    @State private var working = false

    var body: some View {
        Button {
            working = true
            Task {
                await session.checkOut(hold, title: title)
                working = false
            }
        } label: {
            if working { ProgressView().controlSize(.small) }
            else { Label("Check Out", systemImage: "arrow.down.circle").fixedSize() }
        }
        .buttonStyle(.borderedProminent)
        .disabled(working)
        .help("Borrow it now, then open it in the library’s app, such as Libby")
    }
}

/// Where a hold will be picked up, below its status.
struct PickupLine: View {
    var hold: Hold

    var body: some View {
        if !hold.digital, let location = hold.pickupLocation {
            Label(location, systemImage: "mappin")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
