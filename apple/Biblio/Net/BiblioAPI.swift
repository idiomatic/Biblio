import BiblioCore
import Foundation

/// Parameters for a catalog search (`POST /bibs/search`).
nonisolated struct SearchQuery: Hashable, Sendable {
    var query: String
    /// "smart" for keyword searches, "bl" for field-qualified (advanced) queries.
    var searchType: String = "smart"
    /// Extra filters, e.g. `["f_on_order": "true", "f_AUDIENCE": "adult"]`.
    var filters: [String: String] = [:]

    var isEmpty: Bool { query.trimmingCharacters(in: .whitespaces).isEmpty }

    static func newTitles(onOrder: Bool) -> SearchQuery {
        SearchQuery(query: "nw:[0 TO 180]", searchType: "bl", filters: ["f_on_order": onOrder ? "true" : "false"])
    }
}

/// A list page in the core's own form, freed with it.
nonisolated final class CorePage: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<biblio_list_page_t>
    init(_ pointer: UnsafeMutablePointer<biblio_list_page_t>) { self.pointer = pointer }
    deinit { biblio_list_page_free(pointer) }
}

/// The library operations the app uses, each one libbiblio call.
extension BiblioClient {
    // MARK: Catalog

    func search(_ q: SearchQuery, page: Int, sort: String?, format: String?) async throws -> ListPage {
        try await fetch({ client, out, err in
            let filters = q.filters.sorted { $0.key < $1.key }
            return Core.withCStrings(filters.flatMap { [$0.key, $0.value] }) { c in
                let pairs = stride(from: 0, to: c.count, by: 2).map { biblio_pair(key: c[$0], value: c[$0 + 1]) }
                return Core.withCStrings([q.query, q.searchType, sort, format]) { s in
                    pairs.withUnsafeBufferPointer { buf in
                        var query = biblio_search_query(query: s[0], search_type: s[1], filters: buf.baseAddress,
                                                        filter_count: buf.count, page: Int64(page), sort: s[2], format: s[3])
                        return biblio_search(client, &query, out, err)
                    }
                }
            }
        }, free: biblio_list_page_free, ListPage.init)
    }

    func availability(_ metadataId: String) async throws -> [CopyAvailability] {
        try await fetch({ biblio_availability($0, metadataId, $1, $2) }, free: biblio_copy_list_free) {
            buffer($0.items, $0.items_count).map(CopyAvailability.init)
        }
    }

    /// Full record fields ("Details", "About", …). Opinion/UGC sections are never requested.
    func detailFields(_ metadataId: String) async throws -> [DetailField] {
        try await fetch({ biblio_details($0, metadataId, $1, $2) }, free: biblio_detail_list_free) { list in
            buffer(list.items, list.items_count).enumerated().map { i, field in
                DetailField(field, isEdition: Int64(i) == list.edition_index)
            }
        }
    }

    func locations() async throws -> [Location] {
        try await fetch({ biblio_locations($0, $1, $2) }, free: biblio_location_list_free) {
            buffer($0.items, $0.items_count).map(Location.init)
        }
    }

    // MARK: Borrowing

    func holds(page: Int, sort: String?) async throws -> ListPage {
        try await fetch({ biblio_holds($0, Int64(page), sort, $1, $2) }, free: biblio_list_page_free, ListPage.init)
    }

    func checkouts(page: Int, sort: String?) async throws -> ListPage {
        try await fetch({ biblio_checkouts($0, Int64(page), sort, $1, $2) }, free: biblio_list_page_free, ListPage.init)
    }

    func borrowingHistory(page: Int, sort: String?) async throws -> ListPage {
        try await fetch({ biblio_history($0, Int64(page), sort, $1, $2) }, free: biblio_list_page_free, ListPage.init)
    }

    /// A history page as the core returned it, for the borrowed-before index to read.
    func borrowingHistoryCorePage(page: Int) async throws -> CorePage {
        try await run { client in
            var out: UnsafeMutablePointer<biblio_list_page_t>?
            try Core.check { biblio_history(client, Int64(page), nil, &out, $0) }
            guard let out else { throw BiblioError.unexpected("The library returned an unexpected response.") }
            return CorePage(out)
        }
    }

    // MARK: Holds

    func placeHold(_ bib: Bib, pickupBranch: String?) async throws {
        try await perform { biblio_place_hold($0, bib.id, bib.materialType, pickupBranch, $1) }
    }

    /// Checks out an eBook or downloadable audiobook for the library's app, where its format is chosen.
    func checkOut(_ metadataId: String) async throws {
        try await perform { biblio_check_out($0, metadataId, $1) }
    }

    /// A digital checkout's "Access this item" page, which opens it in the library's app or a browser.
    func accessURL(_ checkout: Checkout) async throws -> URL {
        let id = checkout.id
        return try await run { client in
            var url: UnsafeMutablePointer<CChar>?
            try Core.check { biblio_checkout_access_url(client, id, &url, $0) }
            defer { biblio_free(url) }
            guard let link = string(url).flatMap(URL.init(string:)) else {
                throw BiblioError.unexpected("The library didn’t give a link to open this item.")
            }
            return link
        }
    }

    /// Returns a digital checkout early.
    func returnCheckout(_ checkout: Checkout) async throws {
        try await perform { biblio_return_checkout($0, checkout.id, checkout.metadataId, $1) }
    }

    /// Cancels holds and returns the ones the library refused, with its reason
    /// (some libraries don't allow canceling holds that are ready for pickup).
    @discardableResult
    func cancelHolds(_ holds: [Hold]) async throws -> [(hold: Hold, reason: String)] {
        let refused = try await fetch({ client, out, err in
            Core.withCStrings(holds.flatMap { [$0.id, $0.metadataId] }) { c in
                let refs = stride(from: 0, to: c.count, by: 2).map { biblio_hold_ref(id: c[$0], metadata_id: c[$0 + 1]) }
                return biblio_cancel_holds(client, refs, refs.count, out, err)
            }
        }, free: biblio_refusal_list_free) { list in
            buffer(list.items, list.items_count).map { (holdId: string($0.hold_id) ?? "", reason: string($0.reason) ?? "") }
        }
        return refused.compactMap { r in holds.first { $0.id == r.holdId }.map { ($0, r.reason) } }
    }

    // MARK: Settings

    /// Sets the first preferred pickup location (used for new holds).
    func setDefaultPickupLocation(_ branchId: String) async throws {
        try await perform { biblio_set_pickup($0, branchId, $1) }
    }

    func changeLanguage(_ code: String) async throws {
        try await perform { biblio_set_language($0, code, $1) }
    }

    /// Turns the library's record of this account's borrowing history on or off.
    func setBorrowingHistory(enabled: Bool) async throws {
        try await perform { biblio_set_borrowing_history($0, enabled, $1) }
    }

    func changeEmail(_ email: String) async throws {
        try await perform { biblio_change_email($0, email, $1) }
    }

    /// Changes the PIN/password, then keeps the Keychain in step so automatic re-login still works.
    func changePassword(current: String, new: String) async throws {
        try await perform { biblio_change_password($0, current, new, $1) }
        guard Keychain.setPassword(new, subdomain: subdomain, username: username) else {
            throw BiblioError.unexpected("Your password was changed, but Biblio couldn’t save it to the Keychain. Add the user again with the new password.")
        }
    }
}
