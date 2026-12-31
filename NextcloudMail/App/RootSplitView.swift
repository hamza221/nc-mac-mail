// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailNet
import NextcloudUI
import SwiftUI

/// `LoginView` before there is an account, three columns after.
///
/// The shell owns the split view, the column-width restoration, the status footer, the
/// sign-in gate and the one 401 modal. The contents of the three columns belong to WS-07,
/// WS-08 and WS-09; what is here is the construction of their models, which all three need a
/// `MailStore` for and none of them may open one themselves.
///
/// `session` is passed in rather than read from the environment because the two column models
/// are `@State` built in `init`, so they survive a redraw instead of being rebuilt — and the
/// store they take is not available to a `@State` initialiser through `@Environment`.
struct RootSplitView: View {
    private let session: AppSession
    @Environment(AppUpdater.self) private var updater

    @State private var sidebar: SidebarStore
    @State private var messageList: MessageListStore
    @State private var listPreferences: MessageListPreferenceStore
    /// The Contacts section's shared state: per-login models and the list selection (WS-35).
    @State private var contacts: ContactsBrowser
    /// Contact changes the server does not have, for the footer (WS-66).
    @State private var contactChanges: ContactChanges
    /// Where the columns are, for the calendar around them (WS-51).
    @State private var columns = WindowColumns()

    @SceneStorage("shell.sidebarWidth") private var sidebarWidth = ColumnWidth.sidebar.ideal
    @SceneStorage("shell.contentWidth") private var contentWidth = ColumnWidth.content.ideal

    @State private var isShowingExpiredAlert = false
    @State private var isPresentingReauth = false
    @State private var isShowingMirrorAlert = false

    init(session: AppSession) {
        self.session = session
        let sidebar = SidebarStore(store: session.store)
        // The sidebar's own Refresh, which was log-only until the engine existed to call.
        sidebar.refresh = { [weak session] accountId, mailboxId in
            session?.engine.refresh(mailboxId: mailboxId, accountId: accountId)
        }
        _sidebar = State(initialValue: sidebar)
        _messageList = State(initialValue: MessageListWiring.makeStore(session: session))
        _listPreferences = State(initialValue: MessageListWiring.makePreferences(session: session))
        _contacts = State(
            initialValue: ContactsBrowser(
                store: session.store, queue: { [weak session] in session?.engine.loginQueue(sessionId: $0) }))
        _contactChanges = State(
            initialValue: ContactChanges(
                store: session.store, drainer: { [weak session] in session?.engine.loginDrainer(loginId: $0) }))
    }

    var body: some View {
        shell
            .triagePresentations(session.triage)
            .background(HostWindowReader { session.triage.listWindow = $0 })
            // On the sign-in screen as well as the columns: the mirror is shared by every
            // account, and an unreadable one affects whichever screen comes up first.
            .onAppear { isShowingMirrorAlert = session.mirrorIsTemporary }
            .alert("Your mail on this Mac could not be opened", isPresented: $isShowingMirrorAlert) {
                Button("Delete and Download Again", role: .destructive) { session.deleteMirrorAndRelaunch() }
                Button("Continue Without Saving", role: .cancel) {}
                Button("Quit") { NSApp.terminate(nil) }
            } message: {
                Text(
                    """
                    Nextcloud Mail keeps a copy of your mail on this Mac, and that copy is damaged. \
                    Your mail is safe on the server. Delete the copy and the app downloads it again. \
                    If you continue without saving, nothing you read is kept after you quit.
                    """
                )
            }
    }

    @ViewBuilder
    private var shell: some View {
        if session.needsSignIn {
            LoginView(onSignedIn: session.signedIn)
        } else {
            // The server's `layout-mode` picks the window's shape; the three columns' views
            // are the same in every shape, and the selection lives in `messageList` (WS-29).
            MessageListLayoutHost(
                layout: listPreferences.preferences.layout,
                openedMessageId: $messageList.openedMessageId
            ) {
                VStack(spacing: 0) {
                    SidebarView(model: sidebar, navigation: session.navigation)
                        .covered(isShowingCalendar)
                        .overlay {
                            if isShowingCalendar {
                                CalendarSidebar(shell: session.calendar, view: session.calendar.view)
                            }
                        }
                    UpdateAvailableBanner(updater: updater)
                    ContactChangesFooter(changes: contactChanges)
                    if session.calendar.conflicts.items.isEmpty {
                        // "Actions waiting" would only say the same with less.
                        if contactChanges.counts.problems == 0 {
                            StatusFooter(status: session.status, retry: { session.engine.retryFailedActions() })
                        }
                    } else {
                        CalendarConflictFooter(conflicts: session.calendar.conflicts, clock: session.calendar.clock)
                    }
                }
                .toolbar { calendarButton }
                .navigationSplitViewColumnWidth(
                    min: ColumnWidth.sidebar.min, ideal: sidebarWidth, max: ColumnWidth.sidebar.max
                )
                .trackingWidth($sidebarWidth)
            } content: {
                contentColumn
                    .covered(isShowingCalendar)
                    .reportsColumn(isListLayout ? [.list, .message] : [.list], to: columns)
                    .toolbar { if isListLayout { agendaToggle } }
                    .navigationSplitViewColumnWidth(
                        min: ColumnWidth.content.min, ideal: contentWidth, max: ColumnWidth.content.max
                    )
                    .trackingWidth($contentWidth)
                    .task { session.triage.listStore = messageList }
            } detail: {
                detailColumn
                    .covered(isShowingCalendar)
                    .reportsColumn(isListLayout ? [.list, .message] : [.message], to: columns)
                    .navigationSplitViewColumnWidth(min: ColumnWidth.detail.min, ideal: ColumnWidth.detail.ideal)
                    // Reply, Forward, Archive, Delete, Junk, Move, Star, Mark unread, Refresh: the message
                    // pane's toolbar (ux-spec.md#message-view). Built since WS-10 and never
                    // installed, which is why there was no Refresh button.
                    .toolbar {
                        if showsMailbox { TriageToolbar(context: session.triage) }
                        agendaToggle
                    }
                    // Which actions the selection can take is a database read per account.
                    .task(id: messageList.selection) { await session.triage.refreshAvailability() }
            }
            .modifier(
                CalendarOverMail(shell: session.calendar, navigation: session.navigation, columns: columns)
            )
            .modifier(AutoresponderRouting(shell: session.calendar))
            .environment(listPreferences)
            .environment(contacts)
            // The panel's day follows the message; its calendar cards then say which day that is.
            .onChange(of: messageList.focusedMessageId, initial: true) { _, id in
                session.calendar.focus.messageOpened(id)
            }
            .task { listPreferences.start() }
            .undoSendBanner(session: session)
            .systemRouting(messageList: messageList, contacts: contacts)  // WS-42 exception
            .onChange(of: session.expiredAccount) { _, newValue in
                isShowingExpiredAlert = newValue != nil
            }
            .alert("Your session has expired.", isPresented: $isShowingExpiredAlert) {
                Button("Sign In Again") { isPresentingReauth = true }
            } message: {
                Text("Sign in again.")
            }
            .sheet(isPresented: $isPresentingReauth) {
                LoginView(onSignedIn: { credentials in
                    session.signedIn(credentials)
                    isPresentingReauth = false
                })
            }
        }
    }

    private var isShowingCalendar: Bool { session.navigation.isShowingCalendar }
    private var isListLayout: Bool { listPreferences.preferences.layout == .list }

    /// Not there without a calendar, except as the way back.
    @ToolbarContentBuilder
    private var calendarButton: some ToolbarContent {
        if session.calendar.catalog.hasCalendars || isShowingCalendar {
            ToolbarItem(id: "calendar.button") {
                CalendarButton(shell: session.calendar, navigation: session.navigation)
            }
        }
    }

    @ToolbarContentBuilder
    private var agendaToggle: some ToolbarContent {
        if session.calendar.isInMail {
            ToolbarItem(id: CalendarWindowBridge.agendaItem) {
                let isOpen = session.calendar.isAgendaOpen
                Button {
                    session.calendar.setAgendaOpen(!isOpen)
                } label: {
                    MailSymbol.agenda.view(label: .text(isOpen ? "Hide Agenda" : "Show Agenda"))
                }
                .buttonStyle(.icon)
                .help(isOpen ? "Hide Agenda" : "Show Agenda")
            }
        }
    }

    /// Routes on ``SidebarSelection``: every message source is the searchable list (WS-29),
    /// the outbox is WS-27's view, a Contacts entry is WS-35's list
    /// (ux-spec.md, "What the sidebar can select").
    @ViewBuilder
    private var contentColumn: some View {
        switch session.navigation.selection {
        case nil, .mailbox, .unifiedInbox, .priorityInbox, .favorites:
            SearchableMessageList(
                model: session.search,
                list: messageList,
                navigation: session.navigation,
                isOffline: session.status.isOffline,
                triage: session.triage,
                calendar: session.calendar
            )
        case .outbox:
            OutboxView(session: session)
        case .contacts(let sessionId, .invitations):
            InvitationsColumn(sessionId: sessionId)
        case .contacts(let sessionId, let scope):
            ContactsListView(sessionId: sessionId, scope: scope)
        }
    }

    /// Nothing selected yet, or a message list: the message detail column.
    private var showsMailbox: Bool {
        session.navigation.selection.map { MessageListSource($0) != nil } ?? true
    }

    /// The message, from the account the selected mailbox belongs to.
    ///
    /// `.id(accountId)` is what makes a second account correct rather than nearly correct:
    /// `MessageView` builds its model from `services` once, in `init`, so switching to a
    /// mailbox on another server has to rebuild the view or the WebView would go on fetching
    /// assets with the first account's client.
    @ViewBuilder
    private var detailColumn: some View {
        let accountId = messageList.focusedAccountId
        if case .contacts(let sessionId, .invitations) = session.navigation.selection {
            InvitationDetailColumn(sessionId: sessionId)
        } else if case .contacts(let sessionId, let scope) = session.navigation.selection {
            ContactsDetailColumn(sessionId: sessionId, scope: scope)
        } else if showsMailbox, let services = session.messageServices(accountId: accountId) {
            MessageView(
                services: services,
                messageId: messageList.focusedMessageId,
                isOffline: session.status.isOffline,
                printer: session.printer,
                triage: session.triage,
                close: listPreferences.preferences.layout.offersCloseMessage ? { messageList.closeMessage() } : nil
            )
            .id(accountId)
            .task(id: messageList.focusedMessageId) {
                guard let opened = messageList.focusedMessageId else { return }
                await session.triage.actions.messageOpened(opened)
            }
        } else {
            // The outbox has no detail. Something still has to say where the column is.
            Color.clear
        }
    }
}

/// The window column breakpoints [ux-spec.md](../../docs/product/ux-spec.md#window)
/// specifies. Not theme metrics: these are the window's shape, not a spacing or radius
/// token, and `NCTheme` has no slot for them.
///
/// `ideal` is a first-layout hint, not a live binding — SwiftUI's
/// `navigationSplitViewColumnWidth(min:ideal:max:)` has no overload that reports back what a
/// drag resized a column to — which is why `.trackingWidth(_:)` reads the column's rendered
/// width back into the same `@SceneStorage` value instead. See this workstream's report for
/// the caveats of measuring rather than being told.
enum ColumnWidth {
    static let sidebar = (min: 200.0, ideal: 240.0, max: 320.0)
    static let content = (min: 280.0, ideal: 320.0, max: 480.0)
    static let detail = (min: 420.0, ideal: 420.0)
}

extension View {
    /// Feeds a column's actual rendered width back into `width`, so the value a drag settles
    /// on becomes next launch's `ideal`. An approximation, not a real API for this: it
    /// reflects whatever the column measures at, including its very first layout at `ideal`
    /// itself, which is harmless — that write is a no-op the first time and only changes
    /// `width` when a resize actually moves it.
    fileprivate func trackingWidth(_ width: Binding<Double>) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size.width, initial: true) { _, newValue in
                        width.wrappedValue = newValue
                    }
            }
        }
    }
}

/// One line, in priority order, or nothing at all — [ux-spec.md](../../docs/product/ux-spec.md#sidebar)
/// is explicit that idle chrome is noise.
private struct StatusFooter: View {
    let status: AppStatus
    /// "Retry now" for actions the server keeps refusing: clears every backoff and drains.
    let retry: () -> Void

    @Environment(\.ncTheme) private var theme

    var body: some View {
        switch status.display {
        case .mirroring(let progress):
            let downloaded = progress.bodiesPresent + progress.bodiesFailed
            HStack(spacing: theme.metrics.spacing.tight) {
                MailSymbol.sync.view(size: .small, label: .decorative)
                Text("Downloading messages — \(downloaded.formatted()) of \(progress.totalMessages.formatted())")
                    .font(.caption)
            }
            .padding(theme.metrics.spacing.tight)
        case .offline:
            Text("Offline")
                .font(.caption)
                .padding(theme.metrics.spacing.tight)
        case .pendingFailures(let count):
            HStack(spacing: theme.metrics.spacing.tight) {
                Text("\(count) action\(count == 1 ? "" : "s") waiting")
                    .font(.caption)
                // The one recovery the spec allows for a queue that keeps failing: an
                // aggregate indicator with a way to try again, never a dialogue.
                Button("Retry", action: retry)
                    .buttonStyle(.tertiary)
                    .controlSize(.small)
            }
            .padding(theme.metrics.spacing.tight)
        case .none:
            EmptyView()
        }
    }
}
