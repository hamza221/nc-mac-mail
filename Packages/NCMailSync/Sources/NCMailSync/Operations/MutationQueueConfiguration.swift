// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailNet
internal import OSLog

/// Every number and every clock the queue uses.
///
/// `now` is injected for the reason `SyncConfiguration` injects it: a test that reads the
/// wall clock flakes, and `docs/architecture/concurrency.md` rules it out. The
/// drainer never waits inside a drain: it stamps `nextAttemptAt` and returns, so a backoff is a
/// column rather than a suspended task that a quit would lose. `sleep` is only how a login's
/// drainer, which nothing else wakes, finds out that the time has come.
public struct MutationQueueConfiguration: Sendable {
    /// Seconds to wait after `n` consecutive failures of one operation, indexed from one.
    /// The last entry repeats, which is `offline-queue.md`'s "then every ten minutes".
    public var backoffSeconds: [Int64]
    /// How many attempts an operation makes before it becomes visible. Under this, retrying
    /// is normal and silence is correct. Also how many times a signature save may be answered
    /// with a 500 before it counts as refused (ADR-0130).
    public var visibleAfterAttempts: Int
    /// Unix seconds.
    public var now: @Sendable () -> Int64
    /// Asks the sync engine to re-read one mailbox, for the 409/412 branch: the server won,
    /// and the only way to find out what it decided is to sync.
    ///
    /// A closure and not a `SyncScheduler` because the scheduler already holds the drainer,
    /// and a type that holds its holder is a retain cycle with extra steps.
    public var forceSync: (@Sendable (Int64) async -> Void)?
    /// Asks for one account to be re-read, after a pass in which the server refused an
    /// operation (403) or a signature.
    public var refreshAccount: (@Sendable (Int64) async -> Void)?
    /// Applies, sends and reverts the contact kinds — the contacts sync (WS-24). Without one,
    /// those kinds cannot be queued.
    public var dav: (any DAVWriteHandling)?
    /// Sends the calendar kinds. Only a login's drainer needs one; queueing does not.
    public var calendar: CalendarWriteSender?
    /// Sends the Calendar app's settings, which are not DAV.
    public var calendarSettings: MailClient?
    /// Asks the calendar sync to read these calendars again, by local id. Empty means the list
    /// itself changed. The sync leaves alone what a waiting write covers, so when one is
    /// discarded or given up it has something to catch up on.
    public var refreshCalendars: (@Sendable (Set<Int64>) async -> Void)?
    /// Another login's drainer has something to do now: the copy of an event arrived here, and
    /// the original may be deleted there.
    public var wakeLogin: (@Sendable (Int64) async -> Void)?
    /// How a login's drainer waits for the next backoff to end.
    public var sleep: @Sendable (Duration) async throws -> Void

    /// `sleep` has its default in here and not in the signature. An async closure as a public
    /// default argument is compiled into every client module too, with another frame size, and
    /// the process aborts when the linker mixes the two (swiftlang/swift#92017).
    public init(
        backoffSeconds: [Int64] = [2, 8, 30, 120, 600],
        visibleAfterAttempts: Int = 5,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        forceSync: (@Sendable (Int64) async -> Void)? = nil,
        refreshAccount: (@Sendable (Int64) async -> Void)? = nil,
        dav: (any DAVWriteHandling)? = nil,
        calendar: CalendarWriteSender? = nil,
        calendarSettings: MailClient? = nil,
        refreshCalendars: (@Sendable (Set<Int64>) async -> Void)? = nil,
        wakeLogin: (@Sendable (Int64) async -> Void)? = nil,
        sleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) {
        self.backoffSeconds = backoffSeconds
        self.visibleAfterAttempts = max(1, visibleAfterAttempts)
        self.now = now
        self.forceSync = forceSync
        self.refreshAccount = refreshAccount
        self.dav = dav
        self.calendar = calendar
        self.calendarSettings = calendarSettings
        self.refreshCalendars = refreshCalendars
        self.wakeLogin = wakeLogin
        self.sleep = sleep ?? { try await Task.sleep(for: $0) }
    }

    /// Seconds to wait after `attempts` consecutive failures.
    func backoff(after attempts: Int) -> Int64 {
        guard attempts >= 1, !backoffSeconds.isEmpty else { return 0 }
        return backoffSeconds[min(attempts - 1, backoffSeconds.count - 1)]
    }
}

/// What ``OperationDrainer/pendingCount`` publishes, and the whole of what WS-13 draws.
///
/// `offline-queue.md` allows exactly one indicator — "2 actions waiting" — and a popover
/// behind it. So there is one count for the popover's list and one for whether the indicator
/// appears at all, and no per-message anything.
public struct PendingSummary: Sendable, Equatable {
    /// Rows still to be sent, however healthy. The number that ticks down on reconnect.
    public var queued: Int
    /// Rows that have failed at least ``MutationQueueConfiguration/visibleAfterAttempts``
    /// times. The indicator appears only when this is above zero; `AppStatus.pendingFailures`
    /// is this number.
    public var failing: Int
    /// One entry per failing row, for the popover's list.
    public var failures: [PendingFailure]

    public init(queued: Int = 0, failing: Int = 0, failures: [PendingFailure] = []) {
        self.queued = queued
        self.failing = failing
        self.failures = failures
    }
}

/// One line of the failure popover.
///
/// No subject and no address: this reaches a view, and it also reaches the log through
/// ``PendingFailure/lastError``, which carries `MailError`'s description and nothing a user
/// wrote.
public struct PendingFailure: Sendable, Equatable, Identifiable {
    public var id: Int64
    public var kind: OperationKind
    /// Local message id, so the view can name the message by reading its own row.
    public var messageId: Int64?
    public var attempts: Int
    public var lastError: String?

    public init(id: Int64, kind: OperationKind, messageId: Int64?, attempts: Int, lastError: String?) {
        self.id = id
        self.kind = kind
        self.messageId = messageId
        self.attempts = attempts
        self.lastError = lastError
    }
}

/// What the queue itself can fail with, as opposed to what the server answered.
public enum OperationError: Error, Sendable, CustomStringConvertible {
    /// `perform` was given an account the mirror has no row for.
    case accountNotMirrored(accountId: Int64)
    /// Every message id in the action had already gone from the mirror. Nothing was queued,
    /// because there is nothing left to describe.
    case noSuchMessages
    /// A mail preference was set for a login that has no mail account to have preferences for.
    /// Contacts and calendars need none.
    case noMailAccount(loginId: Int64)
    /// A contact kind was queued with no ``DAVWriteHandling`` configured.
    case noDAVHandler
    /// A snooze on an account whose snooze mailbox is not set or not mirrored.
    case noSnoozeMailbox
    /// The mailbox the operation names is not in the mirror.
    case noSuchMailbox

    public var description: String {
        switch self {
        case .accountNotMirrored(let accountId): "accountNotMirrored(account: \(accountId))"
        case .noSuchMessages: "noSuchMessages"
        case .noMailAccount(let loginId): "noMailAccount(login: \(loginId))"
        case .noDAVHandler: "noDAVHandler"
        case .noSnoozeMailbox: "noSnoozeMailbox"
        case .noSuchMailbox: "noSuchMailbox"
        }
    }
}

/// One logger for the queue.
///
/// Nothing here ever interpolates a subject, an address, a mailbox name or a payload. Row
/// ids, message ids, kinds and counts are the whole vocabulary, which is why they are marked
/// `.public`: everything that could carry mail is simply absent.
enum OperationLog {
    static let queue = Logger(subsystem: "com.nextcloud.mail.macos", category: "queue")
}
