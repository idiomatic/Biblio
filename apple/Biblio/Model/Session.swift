import Foundation
import Observation

/// Keeps one client per (library, user) and lets only one window use a login at a time.
/// BiblioCommons ends a session when the same login signs in elsewhere, so two windows on
/// one login would keep evicting each other. Guest windows have no login and are unlimited.
@Observable
final class ClientPool {
    static let shared = ClientPool()
    @ObservationIgnored private var clients: [String: BiblioClient] = [:]
    /// Login key → the window currently using it.
    private var owners: [String: UUID] = [:]

    private func key(_ subdomain: String, _ username: String) -> String { "\(subdomain)|\(username)" }

    func client(subdomain: String, username: String) -> BiblioClient {
        let key = key(subdomain, username)
        if let c = clients[key] { return c }
        let c = BiblioClient(subdomain: subdomain, username: username, status: FetchStatus())
        clients[key] = c
        return c
    }

    func discard(subdomain: String, username: String) {
        clients[key(subdomain, username)] = nil
    }

    func isInUse(subdomain: String, username: String) -> Bool {
        !username.isEmpty && owners[key(subdomain, username)] != nil
    }

    /// Whether a window other than `window` uses the login.
    func isInUse(subdomain: String, username: String, otherThan window: UUID) -> Bool {
        guard !username.isEmpty, let owner = owners[key(subdomain, username)] else { return false }
        return owner != window
    }

    /// Reserves a login for a window. Fails if another window already uses it.
    func claim(subdomain: String, username: String, window: UUID) -> Bool {
        guard !username.isEmpty else { return true }
        let key = key(subdomain, username)
        if let owner = owners[key], owner != window { return false }
        owners[key] = window
        return true
    }

    func release(subdomain: String, username: String, window: UUID) {
        let key = key(subdomain, username)
        if owners[key] == window { owners[key] = nil }
    }
}

nonisolated enum AppSection: Hashable, Identifiable, Codable {
    case search, newTitles, holds, checkouts, history
    /// A card's account page, by username.
    case account(String)

    var id: Self { self }

    var title: String {
        switch self {
        case .search: "Search"
        case .newTitles: "New Titles"
        case .holds: "Holds"
        case .checkouts: "Checked Out"
        case .history: "Borrowing History"
        case .account: "Account"
        }
    }

    var systemImage: String {
        switch self {
        case .search: "magnifyingglass"
        case .newTitles: "sparkles"
        case .holds: "tray.and.arrow.down"
        case .checkouts: "books.vertical"
        case .history: "clock.arrow.circlepath"
        case .account: "person.crop.circle"
        }
    }
}

/// Everything one window shows: its signed-in patron and its own lists.
@Observable
final class WindowSession {
    /// What a window's account view can do beyond editing the account.
    struct WindowActions {
        /// Removes a card and its saved password.
        var removeCard: (String) -> Void
        var useDifferentLibrary: () -> Void
        var addCard: () -> Void
    }

    let library: LibraryInfo
    /// Empty for a guest window, which browses the catalog without signing in.
    let username: String
    let client: BiblioClient

    var patron: Patron?
    var loginError: String?
    /// Whether the library card barcode is showing; the Lock Screen control sets it.
    var showingLibraryCard = false
    /// What a card's page can do beyond editing the account; set by the window's root.
    var windowActions: WindowActions?
    /// Switching sections closes the inspector and clears its item, which belonged to the old list.
    var section: AppSection? = .search {
        didSet {
            guard section != oldValue else { return }
            showInspector = false
            selection = nil
            selectedEntries = []
        }
    }
    var selection: Bib?
    /// All selected rows when more than one is selected (the inspector then shows bulk actions).
    var selectedEntries: [ListEntry] = []
    var showInspector = false
    /// Bumped by a list refresh so the open item's details and availability load again.
    var detailsRevision = 0
    var searchText = ""
    var banner: Banner?
    /// Shows the login picker, so a guest can sign in without leaving the window.
    var showingSignIn = false
    /// On iPhone the item sheet closes for the login picker; this reopens it afterwards.
    var reopenInspector = false
    /// Whether the inspector is a sheet (a compact width), which the login picker can't cover.
    var inspectorIsSheet = false

    let searchList: ItemListModel
    let newTitlesList: ItemListModel
    let holdsList: ItemListModel
    let checkoutsList: ItemListModel
    let historyList: ItemListModel
    /// What this card borrowed before, from its borrowing history.
    let borrowed: BorrowedIndex
    var locations: [Location] = []

    struct Banner: Identifiable, Equatable {
        let id = UUID()
        var message: String
        var isError: Bool
    }

    init(library: LibraryInfo, username: String) {
        self.library = library
        self.username = username
        let client = ClientPool.shared.client(subdomain: library.subdomain, username: username)
        self.client = client
        searchList = ItemListModel(client: client, source: .search(SearchQuery(query: "")))
        newTitlesList = ItemListModel(client: client, source: .search(.newTitles(onOrder: false)), defaultSort: "newly_acquired")
        holdsList = ItemListModel(client: client, source: .holds)
        checkoutsList = ItemListModel(client: client, source: .checkouts)
        historyList = ItemListModel(client: client, source: .history)
        borrowed = BorrowedIndex(subdomain: library.subdomain, username: username)
    }

    var isGuest: Bool { username.isEmpty }
    var displayName: String { isGuest ? "Guest" : patron?.name ?? username }

    /// What the card is called in a window with several cards ("Hold for …"): the name the user
    /// gave it, else the library's first name for the account, else the first word of its name.
    var callName: String {
        LibraryStore.shared.callName(subdomain: library.subdomain, username: username,
                                     firstName: patron?.firstName, name: patron?.name)
    }

    func start() async {
        if isGuest {
            if locations.isEmpty { locations = (try? await client.locations()) ?? [] }
            return
        }
        do {
            patron = try await client.login()
            loginError = nil
            rememberCard()
            // Fill the sidebar's hold and checkout counts without waiting for those lists to be opened.
            holdsList.loadIfNeeded()
            checkoutsList.loadIfNeeded()
            if locations.isEmpty { locations = (try? await client.locations()) ?? [] }
            // After the other launch requests: holds and search mark what was borrowed before.
            borrowed.start(client: client, historyEnabled: patron?.borrowingHistoryEnabled)
        } catch {
            loginError = error.localizedDescription
        }
    }

    func list(for section: AppSection) -> ItemListModel? {
        switch section {
        case .search: searchList
        case .newTitles: newTitlesList
        case .holds: holdsList
        case .checkouts: checkoutsList
        case .history: historyList
        case .account: nil
        }
    }

    /// Set by a combined window, which runs every search on its first card and shows its results.
    var searchRouter: ((String, String) -> Void)?

    func runSearch(_ text: String, searchType: String = "smart") {
        if let searchRouter {
            searchRouter(text, searchType)
        } else {
            performSearch(text, searchType: searchType)
        }
    }

    /// Runs the search in this session's own list, showing the Search section.
    func performSearch(_ text: String, searchType: String) {
        searchText = text
        section = .search
        searchList.source = .search(SearchQuery(query: text, searchType: searchType))
        searchList.reload()
    }

    /// Carries what a guest was looking at over to the session they signed in to.
    func continueBrowsing(from guest: WindowSession) {
        searchText = guest.searchText
        searchList.source = guest.searchList.source
        section = guest.section
        selection = guest.selection
        showInspector = guest.showInspector || guest.reopenInspector
        locations = guest.locations
    }

    func requestSignIn() {
        reopenInspector = showInspector
        if inspectorIsSheet { showInspector = false }
        showingSignIn = true
    }

    /// After the login picker closes without signing in.
    func signInDismissed() {
        if reopenInspector { showInspector = true }
        reopenInspector = false
    }

    func select(_ bib: Bib) {
        selection = bib
        selectedEntries = []
        showInspector = true
    }

    func placeHold(_ bib: Bib, pickup: String? = nil) async {
        guard !isGuest else {
            requestSignIn()
            return
        }
        do {
            try await client.placeHold(bib, pickupBranch: pickup)
            show(String(localized: "Hold placed on “\(bib.title)”."))
            markHeld(bib)
            // Load the whole (short) holds list so the new hold can be found and canceled.
            Task { await reloadHolds(placed: [bib]) }
        } catch {
            if await holdPlacedDespite(error, bib) {
                show(String(localized: "Hold placed on “\(bib.title)”. The library reported an error first, but the hold is there."))
                markHeld(bib)
                holdLoaded(bib.id)
            } else {
                show(error.localizedDescription, isError: true)
            }
        }
    }

    /// Marks a hold just placed on the catalog rows, one more person waiting, until the
    /// holds list has it (`holdLoaded`).
    func markHeld(_ bib: Bib) {
        for list in [searchList, newTitlesList] {
            list.setAccountStatus(.onHold(ready: false, position: nil), for: bib.id)
        }
        adjustPeopleWaiting(bib.id, by: 1)
    }

    /// Reloads the whole (short) holds list, so new holds can be found and canceled, and shows
    /// their places in line.
    func reloadHolds(placed bibs: [Bib]) async {
        await holdsList.reloadAll()
        for bib in bibs { holdLoaded(bib.id) }
    }

    /// Once the holds list has an item's hold: its place in line on the catalog rows, and the
    /// library's count of people waiting (at least the place in line) in the rows and details.
    func holdLoaded(_ bibID: String) {
        guard let entry = holdsList.holdEntry(for: bibID) else { return }
        for list in [searchList, newTitlesList] {
            list.setAccountStatus(entry.accountStatus, hold: entry.hold, for: bibID)
        }
        let waiting = max(entry.bib.heldCopies, entry.hold?.position ?? 0)
        if waiting > 0 {
            for s in catalogSessions { s.setPeopleWaiting(bibID) { _ in waiting } }
        }
    }

    /// Set by a combined window, whose catalog lists, item details, and banner are its first card's.
    weak var catalogSession: WindowSession?

    /// The sessions whose catalog rows and item details show this card's holds.
    private var catalogSessions: [WindowSession] {
        guard let other = catalogSession, other !== self else { return [self] }
        return [self, other]
    }

    /// After placing (+1) or canceling (−1) a hold: the item's people waiting, until the
    /// library says.
    private func adjustPeopleWaiting(_ bibID: String, by delta: Int) {
        for s in catalogSessions { s.setPeopleWaiting(bibID) { max(0, $0 + delta) } }
    }

    private func setPeopleWaiting(_ bibID: String, _ count: (Int) -> Int) {
        for list in [searchList, newTitlesList] {
            list.updateCatalogEntries(for: bibID) { $0.bib.heldCopies = count($0.bib.heldCopies) }
        }
        if let selected = selection, selected.id == bibID {
            let held = count(selected.heldCopies)
            if held != selected.heldCopies { selection?.heldCopies = held }
        }
    }

    /// After a hold request the library answered with a server error: it may have placed the
    /// hold anyway, so reload the holds and look. False for any other kind of failure.
    func holdPlacedDespite(_ error: Error, _ bib: Bib) async -> Bool {
        guard case BiblioError.http(let status, _) = error, status >= 500 else { return false }
        await holdsList.reloadAll()
        return hold(for: bib.id) != nil
    }

    func placeHold(_ transfer: BibTransfer) async {
        guard transfer.subdomain == library.subdomain else {
            show(String(localized: "“\(transfer.title)” belongs to a different library."), isError: true)
            return
        }
        await placeHold(transfer.bib)
    }

    /// Selection from a list: one row shows its details; several show bulk actions.
    func select(entries: [ListEntry]) {
        guard !entries.isEmpty else { return }
        if entries.count == 1 {
            select(entries[0].bib)
        } else {
            selectedEntries = entries
            showInspector = true
        }
    }

    /// Places holds on several items, one at a time, and reports the outcome in one banner.
    func placeHolds(_ bibs: [Bib]) async {
        guard !isGuest else { requestSignIn(); return }
        var placed: [Bib] = []
        var firstError: String?
        for bib in bibs {
            do {
                try await client.placeHold(bib, pickupBranch: nil)
                placed.append(bib)
                markHeld(bib)
            } catch {
                if await holdPlacedDespite(error, bib) {
                    placed.append(bib)
                    markHeld(bib)
                    continue
                }
                firstError = firstError ?? error.localizedDescription
                // The library refuses everything after its hold limit; stop asking.
                if case BiblioError.holdLimit = error { break }
            }
        }
        if let firstError {
            show(inflected("Placed \(placed.count) of ^[\(bibs.count) hold](inflect: true). \(firstError)"), isError: true)
        } else {
            show(placed.count == 1 ? String(localized: "Hold placed.") : inflected("^[\(placed.count) hold](inflect: true) placed."))
        }
        if !placed.isEmpty { Task { await reloadHolds(placed: placed) } }
    }

    func cancel(_ requested: [Hold]) async {
        do {
            let refused = try await client.cancelHolds(requested)
            let refusedIDs = Set(refused.map(\.hold.id))
            let holds = requested.filter { !refusedIDs.contains($0.id) }
            if let reason = refused.first?.reason {
                show(holds.isEmpty ? reason : inflected("Canceled \(holds.count) of ^[\(requested.count) hold](inflect: true). \(reason)"),
                     isError: true)
            } else {
                show(holds.count == 1 ? String(localized: "Hold canceled.") : inflected("^[\(holds.count) hold](inflect: true) canceled."))
            }
            for hold in holds {
                for list in [searchList, newTitlesList] { list.setAccountStatus(nil, for: hold.metadataId) }
                adjustPeopleWaiting(hold.metadataId, by: -1)
            }
            holdsList.remove { entry in
                if case .hold(let h) = entry.kind { return holds.contains(h) }
                return false
            }
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    /// Checks out a ready eBook or audiobook hold: it leaves Holds for Checked Out, to be read
    /// or heard in the library's app (Libby).
    func checkOut(_ hold: Hold, title: String) async {
        do {
            try await client.checkOut(hold.metadataId)
            show(String(localized: "Checked out “\(title)”. Open it in the library’s app, such as Libby."))
            for list in [searchList, newTitlesList] { list.setAccountStatus(.checkedOut(due: nil, digital: true), for: hold.metadataId) }
            holdsList.remove { entry in
                if case .hold(let h) = entry.kind { return h.id == hold.id }
                return false
            }
            await checkoutsList.reloadAll()
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    /// Returns a digital checkout early: it leaves Checked Out at once.
    func returnCheckout(_ checkout: Checkout, title: String) async {
        do {
            try await client.returnCheckout(checkout)
            show(String(localized: "Returned “\(title)”."))
            for list in [searchList, newTitlesList] { list.setAccountStatus(nil, for: checkout.metadataId) }
            checkoutsList.remove { entry in
                if case .checkout(let c) = entry.kind { return c.id == checkout.id }
                return false
            }
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    /// A digital checkout's "Access this item" page, where the library's app or a browser takes
    /// over; nil, with the reason shown, if the library gives none.
    func accessURL(_ checkout: Checkout) async -> URL? {
        do {
            return try await client.accessURL(checkout)
        } catch {
            show(error.localizedDescription, isError: true)
            return nil
        }
    }

    /// This account's checkout of an item, if Checked Out has it.
    func checkout(for metadataId: String) -> Checkout? {
        for entry in checkoutsList.entries where entry.bib.id == metadataId {
            if case .checkout(let c) = entry.kind { return c }
        }
        return nil
    }

    /// This account's hold on an item, from whichever of this window's lists knows it.
    func hold(for metadataId: String) -> Hold? {
        for list in [holdsList, searchList, newTitlesList] {
            if let hold = list.hold(for: metadataId) { return hold }
        }
        return nil
    }

    /// This account's status for an item, from whichever of this window's lists knows it.
    func accountStatus(for metadataId: String) -> AccountStatus? {
        for list in [checkoutsList, holdsList, searchList, newTitlesList] {
            if let status = list.accountStatus(for: metadataId) { return status }
        }
        return nil
    }

    /// Shows a banner in this card's window: a combined window shows its first card's.
    func show(_ message: String, isError: Bool = false) {
        (catalogSession ?? self).banner = Banner(message: message, isError: isError)
    }

    func refreshPatron() async {
        patron = await client.patron
        rememberCard()
        if patron?.borrowingHistoryEnabled == false { borrowed.clear() }
    }

    /// After the account lists refresh: brings what was borrowed before up to date too.
    func syncBorrowed() {
        guard !isGuest, patron?.borrowingHistoryEnabled != false else { return }
        borrowed.sync(client: client)
    }

    /// Keeps this user's card for the card view's rotation between logins.
    private func rememberCard() {
        guard let card else { return }
        LibraryStore.shared.saveCard(card)
    }

    /// This user's library card, once the patron has loaded with a barcode.
    var card: CardInfo? {
        guard !isGuest, let patron else { return nil }
        return CardInfo(library: library, username: username, patron: patron)
    }
}
