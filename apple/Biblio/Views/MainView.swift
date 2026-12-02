import SwiftUI

/// The front window's current list, refreshed by View > Refresh (⌘R).
struct RefreshAction {
    let perform: () -> Void
}

extension FocusedValues {
    @Entry var refreshList: RefreshAction?
    /// Set in a window whose only login lets it add another card or library.
    @Entry var addAnother: RefreshAction?
}

#if os(macOS)
struct AddAnotherCommands: Commands {
    @FocusedValue(\.addAnother) private var addAnother

    var body: some Commands {
        CommandGroup(after: .newItem) {
            if let addAnother {
                Button("Add Another Card…", systemImage: "person.crop.circle.badge.plus") { addAnother.perform() }
            }
        }
    }
}
#endif

struct RefreshCommands: Commands {
    @FocusedValue(\.refreshList) private var refresh

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Button("Refresh", systemImage: "arrow.clockwise") { refresh?.perform() }
                .keyboardShortcut("r")
                .disabled(refresh == nil)
            Divider()
        }
    }
}

struct MainView: View {
    @Bindable var session: WindowSession
    /// The library's cards, when it has two or more.
    var scope: CardScope?
    var signOut: () -> Void
    /// Switches this guest window to a signed-in user.
    var signIn: (String) -> Void

    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    /// Which column a compact window shows; a scope change reopens on the sidebar it came from.
    @State private var preferredColumn: NavigationSplitViewColumn
    @State private var holdsDropTargeted = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    init(session: WindowSession, scope: CardScope?, signOut: @escaping () -> Void, signIn: @escaping (String) -> Void,
         startOnSidebar: Bool = false) {
        self.session = session
        self.scope = scope
        self.signOut = signOut
        self.signIn = signIn
        _preferredColumn = State(initialValue: startOnSidebar ? .sidebar : .detail)
    }

    var body: some View {
        content
    }

    // A guest signing in swaps the session. On macOS the split view stays (replacing it leaves
    // the window's toolbar without its sidebar section), and only the detail and inspector,
    // which keep per-session state, start afresh.
    private var content: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $preferredColumn) {
            sidebar
        } detail: {
            NavigationStack {
                detail
            }
            .id(ObjectIdentifier(session))
        }
        .modifier(ItemInspector(isPresented: $session.showInspector) { inspector.id(ObjectIdentifier(session)) })
        #if os(iOS)
        .onChange(of: sizeClass, initial: true) { _, size in session.inspectorIsSheet = size == .compact }
        #endif
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { InspectorToggle(session: session) }
        }
        #endif
        .overlay(alignment: .bottom) { BannerView(session: session) }
        .modifier(StatusBarPlacement(status: session.client.status))
        .navigationTitle(session.library.shortName ?? session.library.name)
        #if os(macOS)
        .navigationSubtitle(session.displayName)
        #endif
        .task(id: ObjectIdentifier(session)) { await session.start() }
        .environment(\.borrowedIndex, session.isGuest ? nil : session.borrowed)
        .focusedSceneValue(\.addAnother, session.isGuest ? nil
                           : session.windowActions.map { RefreshAction(perform: $0.addCard) })
        .sheet(isPresented: $session.showingSignIn, onDismiss: session.signInDismissed) {
            LoginPicker(library: session.library, signIn: signIn)
        }
        // Dismissing clears the error, so "Try Again" shows the alert again only if the retry fails.
        .alert("Couldn’t Sign In", isPresented: Binding(get: { session.loginError != nil && session.patron == nil },
                                                        set: { if !$0 { session.loginError = nil } })) {
            Button("Try Again") { Task { await session.start() } }
            Button("Choose Another User", role: .cancel) { signOut() }
        } message: {
            Text(session.loginError ?? "")
        }
    }

    private var inspector: some View {
        Group {
            if session.selectedEntries.count > 1 {
                MultiSelectionView(session: session, entries: session.selectedEntries)
            } else if let bib = session.selection {
                ItemDetailView(session: session, bib: bib)
                    .id(bib.id)
            } else {
                ContentUnavailableView("No Selection", systemImage: "book.closed",
                                       description: Text("Select an item to see its details and availability."))
            }
        }
        .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
    }

    private var sidebar: some View {
        List(selection: $session.section) {
            if let scope, !session.isGuest {
                CardsSection(scope: scope)
            }
            Section("Catalog", isExpanded: LibraryStore.shared.sidebarSection("Catalog", in: session.library.subdomain)) {
                sidebarRow(.search)
                sidebarRow(.newTitles)
            }
            if !session.isGuest {
                Section("My Library", isExpanded: LibraryStore.shared.sidebarSection("My Library", in: session.library.subdomain)) {
                    sidebarRow(.holds)
                        .onDrop(of: [.biblioItem], isTargeted: $holdsDropTargeted) { providers in
                            BibTransfer.load(from: providers) { item in Task { await session.placeHold(item) } }
                        }
                        .listRowBackground(holdsDropTargeted ? Color.accentColor.opacity(0.25) : nil)
                    sidebarRow(.checkouts)
                    sidebarRow(.history)
                }
            }
            // Account settings live on each card's page (the Cards rows), and
            // a guest signs in from the toolbar.
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { VersionLabel() }
        .navigationTitle(session.library.shortName ?? "Library")
        #if os(macOS)
        .navigationSplitViewColumnWidth(min: 190, ideal: 220)
        .toolbar {
            ToolbarItem(placement: .navigation) { LibrariesBackButton(action: signOut) }
            // No library card button: nobody brings a Mac to the checkout desk, and each card's
            // page shows its barcode.
            if session.isGuest {
                ToolbarItem {
                    Button(action: session.requestSignIn) {
                        Label("Sign In", systemImage: "person.crop.circle")
                    }
                    .help("Sign in to place holds and see your account")
                }
            }
        }
        #else
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { LibrariesBackButton(action: signOut) }
            ToolbarItem(placement: .topBarTrailing) {
                if session.isGuest {
                    Button("Sign In", systemImage: "person.crop.circle", action: session.requestSignIn)
                } else {
                    LibraryCardButton(session: session)
                }
            }
        }
        #endif
    }

    private func sidebarRow(_ section: AppSection) -> some View {
        NavigationLink(value: section) {
            if section == .history {
                HistorySidebarLabel(indexes: [session.borrowed])
            } else {
                Label(section.title, systemImage: section.systemImage)
                    .badge(badge(for: section))
            }
        }
    }

    private func badge(for section: AppSection) -> Int {
        switch section {
        case .holds: session.holdsList.loaded ? session.holdsList.total : 0
        case .checkouts: session.checkoutsList.loaded ? session.checkoutsList.total : 0
        default: 0
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch session.section ?? .search {
        case .search: SearchView(session: session)
        case .newTitles: NewTitlesView(session: session)
        case .holds: BorrowingListView(session: session, section: .holds, model: session.holdsList)
        case .checkouts: BorrowingListView(session: session, section: .checkouts, model: session.checkoutsList)
        case .history: BorrowingListView(session: session, section: .history, model: session.historyList)
        case .account(let user):
            // One view whether the card is on or off, so switching it keeps the page (and its scroll).
            AccountView(library: session.library, username: user, session: user == session.username ? session : nil,
                        actions: session.windowActions, isBusy: scope?.isBusy(user) ?? false)
                .id(user)
        }
    }
}

/// Item details: an inspector beside the window's content, or a sheet at compact width.
struct ItemInspector<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder var panel: Panel
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        // An inspector is a sheet on iPhone anyway, and as one it leaves a window restored at
        // launch with its sidebar under the navigation bar.
        if sizeClass == .compact {
            content.sheet(isPresented: $isPresented) {
                NavigationStack {
                    panel.toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { isPresented = false } }
                    }
                }
            }
        } else {
            content.inspector(isPresented: $isPresented) { panel }
        }
        #else
        content
            .background(InspectorEdgeGuard())
            .inspector(isPresented: $isPresented) { panel }
        #endif
    }
}

/// Shows or hides the item details. On macOS each list adds it to its own toolbar, because
/// SwiftUI orders a window's toolbar items outermost view first and this button belongs last.
struct InspectorToggle: View {
    @Bindable var session: WindowSession

    var body: some View {
        Button {
            session.showInspector.toggle()
        } label: {
            Label("Item Details", systemImage: "sidebar.trailing")
        }
        .help("Show or hide item details")
    }
}

/// The app's version, subtly at the foot of the sidebar; it opens the About box.
struct VersionLabel: View {
    @State private var showingAbout = false

    var body: some View {
        Button {
            #if os(macOS)
            About.showPanel()
            #else
            showingAbout = true
            #endif
        } label: {
            Text("Biblio \(About.version)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About Biblio, version \(About.version)")
        .sheet(isPresented: $showingAbout) { AboutView() }
    }
}

/// Search field that also accepts dropped items (from any window) and searches for them: AppKit's
/// own on the Mac, as in Phonotheque's book search.
struct SearchField: View {
    @Bindable var session: WindowSession
    @State private var isTargeted = false

    var body: some View {
        #if os(macOS)
        AppKitSearchField(text: $session.searchText, prompt: "Search the catalog",
                          submit: { session.runSearch(session.searchText) },
                          drop: { session.runSearch($0) })
            .frame(height: ListBar.height)
        #else
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search the catalog", text: $session.searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .onSubmit { session.runSearch(session.searchText) }
                #if os(iOS)
                .submitLabel(.search)
                #endif
            if !session.searchText.isEmpty {
                Button {
                    session.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(isTargeted ? 1 : 0.6), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor, lineWidth: isTargeted ? 2 : 0)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let text = items.first?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return false }
            session.runSearch(text)
            return true
        } isTargeted: { isTargeted = $0 }
        #endif
    }
}

#if os(macOS)
/// AppKit's search field, its text bound; Return runs `submit`, and its clear button and Escape
/// clear the text without searching. Text dropped on it goes to `drop`, as SwiftUI's drop
/// destinations never get drops over an AppKit view.
struct AppKitSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let submit: () -> Void
    let drop: (String) -> Void

    func makeNSView(context: Context) -> DroppableSearchField {
        let field = DroppableSearchField()
        field.drop = drop
        field.placeholderString = prompt
        field.sendsSearchStringImmediately = false
        field.sendsWholeSearchString = true
        field.controlSize = .large
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: DroppableSearchField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
        field.drop = drop
        context.coordinator.parent = self
    }

    /// A search field taking dropped text whole, outlined in the accent color while it's over it,
    /// even while it's being edited.
    final class DroppableSearchField: NSSearchField {
        var drop: (String) -> Void = { _ in }

        override class var cellClass: AnyClass? {
            get { Cell.self }
            set {}
        }

        /// Edits with its own field editor, so drops pass it by.
        final class Cell: NSSearchFieldCell {
            private lazy var editor: NSTextView = {
                let editor = Editor()
                editor.isFieldEditor = true
                return editor
            }()

            override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
        }

        /// A field editor that takes no drops, leaving them to the field around it.
        final class Editor: NSTextView {
            override func updateDragTypeRegistration() { unregisterDraggedTypes() }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([.string])
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        private func dropped(_ info: NSDraggingInfo) -> String? {
            guard let text = info.draggingPasteboard.string(forType: .string)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }

        private func outline(_ on: Bool) {
            wantsLayer = true
            layer?.cornerRadius = bounds.height / 2
            layer?.borderWidth = on ? 2 : 0
            layer?.borderColor = NSColor.controlAccentColor.cgColor
        }

        override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
            guard dropped(info) != nil else { return [] }
            outline(true)
            return .copy
        }

        override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
            dropped(info) != nil ? .copy : []
        }

        override func draggingExited(_ info: NSDraggingInfo?) { outline(false) }

        override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
            outline(false)
            guard let text = dropped(info) else { return false }
            drop(text)
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: AppKitSearchField

        init(parent: AppKitSearchField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.text = control.stringValue
            parent.submit()
            return true
        }
    }
}
#endif

/// The window's latest request to the library: `TITLE [SIZE]` (the URL on hover), with a spinner
/// while fetching. It fades out after a quiet spell.
struct StatusBar: View {
    var status: FetchStatus
    @State private var isShown = false
    /// The bar's height; on iOS the margin on each side is half as much again, clear of the
    /// screen's rounded corners (the iPhone 17's clip anything nearer at the bottom edge).
    @State private var barHeight: CGFloat = 24
    static let fadeDelay: Duration = .seconds(2)
    /// A request still running after this long with nothing else happening fades too, so a
    /// request that never reports back can't keep the bar up.
    static let stalledDelay: Duration = .seconds(20)

    var body: some View {
        HStack(spacing: 6) {
            if let fetch = status.last {
                let kib = (Double(fetch.bytes) / 1024).formatted(.number.precision(.fractionLength(1)))
                Text("\(fetch.title) [\(kib) KiB]")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(fetch.url.absoluteString)
            }
            Spacer(minLength: 0)
            if status.active > 0 {
                ProgressView().controlSize(.mini)
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .frame(minHeight: 16)
        .padding(.vertical, 4)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
        #if os(macOS)
        .padding(.horizontal, 10)
        #else
        .padding(.horizontal, barHeight * 1.5)
        #endif
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .opacity(isShown ? 1 : 0)
        .task(id: status.activity) {
            guard status.activity > 0 else { return }
            withAnimation(.easeIn(duration: 0.15)) { isShown = true }
            try? await Task.sleep(for: status.active == 0 ? Self.fadeDelay : Self.stalledDelay)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.6)) { isShown = false }
        }
    }
}

struct BannerView: View {
    @Bindable var session: WindowSession

    var body: some View {
        if let banner = session.banner {
            Label(banner.message, systemImage: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .foregroundStyle(banner.isError ? Color.red : Color.primary)
                .shadow(radius: 6, y: 2)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: banner.id) {
                    var announcement = AttributedString(banner.message)
                    announcement.accessibilitySpeechAnnouncementPriority = banner.isError ? .high : .default
                    AccessibilityNotification.Announcement(announcement).post()
                    try? await Task.sleep(for: .seconds(banner.isError ? 6 : 3))
                    withAnimation { session.banner = nil }
                }
                .onTapGesture { withAnimation { session.banner = nil } }
        }
    }
}

/// The bottom of the navigation stack is the library menu; this is its back button.
struct LibrariesBackButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) { Label("Libraries", systemImage: "chevron.backward") }
            .help("Choose another library, or browse one as a guest")
    }
}

/// macOS: a bar under the window's content. iOS: the same full-width bar over its bottom edge,
/// reaching the screen's edge so its text sits where the home indicator's blank zone would be
/// (an inset would stop above it and leave two lines of nothing under the text).
struct StatusBarPlacement: ViewModifier {
    var status: FetchStatus

    func body(content: Content) -> some View {
        #if os(macOS)
        content.safeAreaInset(edge: .bottom, spacing: 0) { StatusBar(status: status) }
        #else
        content.overlay(alignment: .bottom) {
            StatusBar(status: status)
                .ignoresSafeArea(.container, edges: .bottom)
                .allowsHitTesting(false)
        }
        #endif
    }
}
