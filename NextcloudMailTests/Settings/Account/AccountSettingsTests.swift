// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

private let identity = ServerIdentity(serverURL: "https://cloud.example.com", loginName: "lorelai")

private func account(
    rawJSON: String = "{}", sieveEnabled: Bool = false, provisioningId: Int64? = nil, isDelegated: Bool = false,
    editorMode: String? = nil, mailProtocol: MailProtocol = .imap
) -> AccountRecord {
    AccountRecord(
        id: 1, identity: identity, remoteId: 1, name: "Lorelai", emailAddress: "lorelai@example.com",
        rawJSON: rawJSON, editorMode: editorMode, sieveEnabled: sieveEnabled, provisioningId: provisioningId,
        isDelegated: isDelegated, mailProtocol: mailProtocol)
}

// MARK: - Section list (§8, §9)

@Suite("Account settings sections")
struct AccountSettingsSectionTests {
    @Test func aPlainAccountListsEverythingButCalendarAndScript() {
        let sections = AccountSettingsSection.visible(for: account())
        #expect(!sections.contains(.calendar))
        #expect(!sections.contains(.sieveScript))
        #expect(sections.contains(.autoresponder) && sections.contains(.filters))
        #expect(sections.contains(.mailServer) && sections.contains(.delegation))
    }

    @Test func theCalendarSwitchFollowsThePayloadAndTheScriptFollowsSieve() {
        let sections = AccountSettingsSection.visible(
            for: account(rawJSON: #"{"imipCreate":false}"#, sieveEnabled: true))
        #expect(sections.contains(.calendar))
        #expect(sections.contains(.sieveScript))
    }

    @Test func aDelegatedAccountHasNoMailServerAndNoDelegation() {
        let sections = AccountSettingsSection.visible(for: account(isDelegated: true))
        #expect(!sections.contains(.mailServer))
        #expect(!sections.contains(.delegation))
    }

    /// The web shows "Save a copy of sent messages" to IMAP accounts that are not
    /// provisioned (nextcloud/mail#13997, #14209); a server too old to send the field would
    /// ignore the switch, so it needs the field as well.
    @Test func theSentCopySwitchNeedsThePayloadAnUnprovisionedImapAccount() {
        #expect(AccountFacts(account(rawJSON: #"{"saveSentCopy":false,"protocol":"imap"}"#)).offersSaveSentCopy)
        #expect(AccountFacts(account(rawJSON: #"{"saveSentCopy":true}"#)).offersSaveSentCopy)
        #expect(!AccountFacts(account(rawJSON: #"{"protocol":"imap"}"#)).offersSaveSentCopy)
        // A JMAP account's server files sent mail itself (`AccountDefaultsSettings.vue`
        // hides the switch for `protocol === 'jmap'`); the mirrored kind decides.
        #expect(
            !AccountFacts(account(rawJSON: #"{"saveSentCopy":true,"protocol":"jmap"}"#, mailProtocol: .jmap))
                .offersSaveSentCopy)
        #expect(
            !AccountFacts(account(rawJSON: #"{"saveSentCopy":true}"#, provisioningId: 3)).offersSaveSentCopy)
    }

    @Test func aProvisionedAccountLocksBothServersAndHidesDelegation() {
        let provisioned = account(provisioningId: 3)
        let sections = AccountSettingsSection.visible(for: provisioned)
        #expect(!sections.contains(.delegation))
        #expect(AccountSettingsSection.mailServer.isLocked(for: provisioned))
        #expect(AccountSettingsSection.sieveServer.isLocked(for: provisioned))
        #expect(!AccountSettingsSection.aliases.isLocked(for: provisioned))
        #expect(!AccountSettingsSection.mailServer.isLocked(for: account()))
    }

    /// The web settled on showing a JMAP account's server in the Mail server section
    /// (nextcloud/mail#14216 undid #14130's hiding it) and keeps the Sieve server, which is
    /// ManageSieve whatever the mail protocol.
    @Test func aJMAPAccountKeepsItsMailServerAndSieveSections() {
        let sections = AccountSettingsSection.visible(for: account(mailProtocol: .jmap))
        #expect(sections.contains(.mailServer) && sections.contains(.sieveServer))
    }
}

// MARK: - Pages (the Accounts tab's navigation)

@Suite("Account settings pages")
struct AccountSettingsGroupTests {
    private let accounts = [
        account(),
        account(rawJSON: #"{"imipCreate":false}"#, sieveEnabled: true),
        account(isDelegated: true),
        account(provisioningId: 3),
        account(rawJSON: #"{"imipCreate":true}"#, sieveEnabled: true, provisioningId: 3, isDelegated: true),
    ]

    @Test func everySectionIsOnExactlyOnePage() {
        for section in AccountSettingsSection.allCases {
            let pages = AccountSettingsGroup.allCases.filter { $0.sections.contains(section) }
            #expect(pages == [AccountSettingsGroup.containing(section)], "\(section)")
        }
        let listed = AccountSettingsGroup.allCases.flatMap(\.sections)
        #expect(listed.count == AccountSettingsSection.allCases.count)
        #expect(Set(listed) == Set(AccountSettingsSection.allCases))
    }

    @Test func thePagesGroupTheSectionsAsListed() {
        let general: [AccountSettingsSection] = [.aliases, .certificates, .writingMode, .classification, .calendar]
        #expect(AccountSettingsGroup.general.sections == general)
        #expect(AccountSettingsGroup.signature.sections == [.signature])
        #expect(AccountSettingsGroup.folders.sections == [.defaultFolders, .trashRetention, .folderSearch])
        #expect(AccountSettingsGroup.autoresponder.sections == [.autoresponder])
        #expect(AccountSettingsGroup.filters.sections == [.filters])
        #expect(AccountSettingsGroup.quickActions.sections == [.quickActions])
        #expect(AccountSettingsGroup.mailServer.sections == [.mailServer])
        #expect(AccountSettingsGroup.sieve.sections == [.sieveServer, .sieveScript])
        #expect(AccountSettingsGroup.delegation.sections == [.delegation])
    }

    @Test func aSectionWithItsOwnFormIsAloneOnItsPage() {
        for group in AccountSettingsGroup.allCases where group.sections.contains(where: \.ownsForm) {
            #expect(group.sections.count == 1, "\(group)")
        }
    }

    @Test func theVisiblePagesReachEveryVisibleSectionAndNothingElse() {
        for account in accounts {
            let visible = AccountSettingsSection.visible(for: account)
            let pages = AccountSettingsGroup.visible(for: account)
            let reached = pages.flatMap { $0.sections.filter(visible.contains) }
            #expect(reached == pages.flatMap(\.sections).filter(visible.contains))
            #expect(Set(reached) == Set(visible))
            for page in pages {
                #expect(page.sections.contains(where: visible.contains), "\(page) is empty")
            }
        }
    }

    @Test func aPlainAccountShowsEveryPage() {
        #expect(AccountSettingsGroup.visible(for: account()) == AccountSettingsGroup.allCases)
    }

    @Test func aDelegatedAccountFallsBackToGeneralForThePagesItLacks() {
        let delegated = account(isDelegated: true)
        let pages = AccountSettingsGroup.visible(for: delegated)
        #expect(!pages.contains(.mailServer) && !pages.contains(.delegation))
        #expect(AccountSettingsGroup.mailServer.resolved(for: delegated) == .general)
        #expect(AccountSettingsGroup.delegation.resolved(for: delegated) == .general)
        #expect(AccountSettingsGroup.sieve.resolved(for: delegated) == .sieve)
        #expect(AccountSettingsGroup.delegation.resolved(for: account()) == .delegation)
    }

    @Test func theGoToLinksLandOnAVisiblePage() {
        // Aliases' "Edit" goes to Mail server; Autoresponder's and Filters' hint to Sieve.
        #expect(AccountSettingsGroup.containing(.mailServer) == .mailServer)
        #expect(AccountSettingsGroup.containing(.sieveServer) == .sieve)
        for account in accounts {
            let pages = AccountSettingsGroup.visible(for: account)
            #expect(pages.contains(.sieve))
            #expect(pages.contains(.mailServer) == AccountSettingsSection.visible(for: account).contains(.mailServer))
        }
    }
}

// MARK: - Quick actions (§8.7)

@Suite("Quick action terminal-step rules")
struct QuickActionDraftTests {
    @Test func aTerminalStepStaysLastAndLaterStepsGoBeforeIt() {
        var draft = QuickActionDraft(name: "Tidy")
        draft.add(QuickActionStep.markAsRead)
        draft.add(QuickActionStep.moveThread)
        draft.add(QuickActionStep.applyTag)
        #expect(
            draft.steps.map(\.name) == [
                QuickActionStep.markAsRead, QuickActionStep.applyTag, QuickActionStep.moveThread,
            ])
    }

    @Test func onlyOneTerminalStepIsOffered() {
        var draft = QuickActionDraft(name: "Spam")
        #expect(draft.addableStepNames == QuickActionDraft.allStepNames)
        draft.add(QuickActionStep.markAsSpam)
        #expect(!draft.addableStepNames.contains(where: QuickActionStep.isTerminal))
        #expect(draft.add(QuickActionStep.deleteThread) == nil)
        #expect(draft.steps.count == 1)
    }

    @Test func theTerminalStepNeitherMovesNorIsJumped() {
        var draft = QuickActionDraft(name: "x")
        draft.add(QuickActionStep.markAsRead)
        draft.add(QuickActionStep.markAsFavorite)
        draft.add(QuickActionStep.deleteThread)
        let read = draft.steps[0].id
        let favorite = draft.steps[1].id
        let delete = draft.steps[2].id
        #expect(!draft.canMove(delete, by: -1))
        #expect(!draft.canMove(favorite, by: 1))
        #expect(draft.canMove(favorite, by: -1))
        draft.move(favorite, by: -1)
        #expect(draft.steps.map(\.id) == [favorite, read, delete])
    }

    @Test func saveNeedsANameAStepAndEveryChoice() {
        var draft = QuickActionDraft(name: " ")
        draft.add(QuickActionStep.applyTag)
        #expect(!draft.canSave)
        draft.name = "Tag it"
        #expect(!draft.canSave)
        draft.steps[0].tagRemoteId = 4
        #expect(draft.canSave)
    }

    @Test func removeTagsIsOfferedAfterATerminalStepAndNeedsNoChoice() {
        var draft = QuickActionDraft(name: "Untag")
        #expect(draft.addableStepNames.contains(QuickActionStep.removeTags))
        draft.add(QuickActionStep.deleteThread)
        #expect(draft.addableStepNames.contains(QuickActionStep.removeTags))
        draft.add(QuickActionStep.removeTags)
        #expect(draft.steps.map(\.name) == [QuickActionStep.removeTags, QuickActionStep.deleteThread])
        #expect(QuickActionDraft.title(of: QuickActionStep.removeTags) == "Remove tags")
        #expect(draft.canSave)
    }

    @Test func removeTagsIsOfferedOnlyWhereTheServerKnowsIt() {
        let draft = QuickActionDraft(name: "Untag")
        #expect(draft.offeredStepNames(hasMail6: true) == QuickActionDraft.allStepNames)
        #expect(
            draft.offeredStepNames(hasMail6: false)
                == QuickActionDraft.allStepNames.filter { $0 != QuickActionStep.removeTags })
    }

    @Test func onlyNewAndChangedStepsAreWritten() {
        let saved = QuickActionDraft(
            remoteId: 9, name: "x",
            steps: [
                .init(remoteId: 1, name: QuickActionStep.markAsRead),
                .init(remoteId: 2, name: QuickActionStep.applyTag, tagRemoteId: 5),
            ])
        var edited = saved
        edited.steps[1].tagRemoteId = 6
        edited.add(QuickActionStep.markAsFavorite)
        let writes = edited.stepWrites(comparedTo: saved)
        #expect(writes.map(\.step.remoteId) == [2, nil])
        #expect(writes.map(\.order) == [2, 3])
    }
}

// MARK: - Filters (§8.6)

@Suite("Mail filter (de)serialisation")
struct MailFilterDraftTests {
    /// The shape the live server stored and answered (Mail 5.12, 2026-10-04), including a
    /// key the editor does not model.
    static let live = #"""
        [{"name":"WS39 all kinds","enable":true,"operator":"anyof","priority":20,
          "tests":[{"field":"from","operator":"matches","values":["*@ws39.example"]},
                   {"field":"to","operator":"is","values":["a@b.c"]}],
          "actions":[{"type":"addsystemflag","flag":"\\Seen"},{"type":"fileinto","mailbox":"INBOX"},
                     {"type":"redirect","to":"x@example.com"},{"type":"stop"}],
          "x-unknown":"kept"}]
        """#

    @Test func parsesEveryModelledField() throws {
        let filter = try #require(MailFilterDraft.parse(Self.live)?.first)
        #expect(filter.name == "WS39 all kinds")
        #expect(filter.enable)
        #expect(filter.operator == .any)
        #expect(filter.priority == 20)
        #expect(filter.conditions.map(\.field) == [.from, .to])
        #expect(filter.conditions.map(\.match) == [.matches, .is])
        #expect(filter.actions.map(\.kind) == [.addSystemFlag, .fileInto, nil, .stop])
        #expect(filter.actions[0].value == "\\Seen")
        #expect(filter.actions[1].value == "INBOX")
    }

    @Test func writesBackWhatItReadIncludingUnknownKeys() throws {
        guard case .array(let items) = try JSONDecoder().decode(AnyJSON.self, from: Data(Self.live.utf8)) else {
            Issue.record("fixture is not an array")
            return
        }
        let original = try #require(items.first)
        let filter = try #require(MailFilterDraft.parse(Self.live)?.first)
        #expect(filter.json == original)
    }

    @Test func noFiltersYetIsNilAndAnEmptyListIsEmpty() {
        #expect(MailFilterDraft.parse(nil) == nil)
        #expect(MailFilterDraft.parse("[]") == [])
    }

    @Test func aNewFilterRunsAfterTheOthers() {
        let existing = MailFilterDraft.parse(Self.live) ?? []
        let fresh = MailFilterDraft.new(after: existing)
        #expect(fresh.priority == 30)
        #expect(fresh.enable && fresh.operator == .all)
        #expect(fresh.conditions.map(\.match) == [.is])
        #expect(fresh.actions.map(\.kind) == [.fileInto])
        #expect(!fresh.isValid)
    }

    @Test func stopStaysLastAndChangingKindDropsTheValue() throws {
        var filter = try #require(MailFilterDraft.parse(Self.live)?.first)
        filter.addAction()
        #expect(filter.actions.last?.kind == .stop)
        filter.actions[1].change(to: .addFlag)
        #expect(filter.actions[1].value.isEmpty)
        #expect(MailFilterDraft.values(from: " a, b ,,c ") == ["a", "b", "c"])
    }

    // MARK: All incoming messages (nextcloud/mail#13915)

    /// The web's shape for "Perform the actions on all incoming messages", from
    /// nextcloud/mail#13915 (`FilterValidator`, `UpdateModal.vue`); no live recording.
    static let allIncoming = #"""
        [{"id":3,"name":"Everything","enable":true,"operator":"true","priority":10,"tests":[],
          "actions":[{"type":"fileinto","mailbox":"Archive"}]}]
        """#

    @Test func readsAndWritesTrueWithNoTests() throws {
        let filter = try #require(MailFilterDraft.parse(Self.allIncoming)?.first)
        #expect(filter.operator == .always)
        #expect(filter.appliesToAll)
        #expect(filter.conditions.isEmpty)
        #expect(filter.isValid)
        let original = try JSONDecoder().decode(AnyJSON.self, from: Data(Self.allIncoming.utf8))
        #expect(.array([filter.json]) == original)
    }

    @Test func allIncomingIsOfferedOnlyWhereTheServerCompilesIt() throws {
        #expect(!AccountFacts(account(rawJSON: #"{"imipCreate":true}"#)).hasMail6)
        #expect(AccountFacts(account(rawJSON: #"{"saveSentCopy":false}"#)).hasMail6)

        let conditional = try #require(MailFilterDraft.parse(Self.live)?.first)
        #expect(conditional.offeredOperators(hasMail6: false) == [.all, .any])
        #expect(conditional.offeredOperators(hasMail6: true) == [.all, .any, .always])
        let always = try #require(MailFilterDraft.parse(Self.allIncoming)?.first)
        #expect(always.offeredOperators(hasMail6: false).contains(.always))
    }

    @Test func anUnknownOperatorRoundTripsAndPickingNoneKeepsIt() throws {
        let newer = Self.allIncoming.replacingOccurrences(of: #""operator":"true""#, with: #""operator":"noneof""#)
        var filter = try #require(MailFilterDraft.parse(newer)?.first)
        #expect(filter.operator == nil)
        #expect(.array([filter.json]) == (try JSONDecoder().decode(AnyJSON.self, from: Data(newer.utf8))))
        // The pop-up's own entry for the unknown operator writes nil back.
        filter.operator = nil
        #expect(filter.json.objectValue?["operator"] == .string("noneof"))
        filter.operator = .any
        #expect(filter.json.objectValue?["operator"] == .string("anyof"))
    }

    @Test func switchingToAllIncomingDropsConditionsOnlyOnSave() throws {
        var filter = try #require(MailFilterDraft.parse(Self.live)?.first)
        filter.operator = .always
        #expect(filter.conditions.count == 2)
        let saved = filter.forSaving
        #expect(saved.conditions.isEmpty)
        #expect(saved.json.objectValue?["tests"] == .array([]))
        #expect(saved.json.objectValue?["operator"] == .string("true"))
        filter.operator = .any
        #expect(filter.forSaving.conditions.count == 2)
    }

    @Test func allAndAnyNeedAConditionButAllIncomingNeedsNone() {
        var filter = MailFilterDraft(
            name: "Rule", enable: true, operator: .all, priority: 10, conditions: [],
            actions: [.init(type: "fileinto", fields: ["mailbox": .string("Archive")])])
        #expect(filter.needsCondition && !filter.isValid)
        filter.operator = .any
        #expect(filter.needsCondition && !filter.isValid)
        filter.operator = .always
        #expect(!filter.needsCondition && filter.isValid)
        // A hidden, half-filled condition does not block a save that drops it.
        filter.conditions = [.init()]
        #expect(filter.isValid)
        filter.operator = .all
        #expect(!filter.needsCondition && !filter.isValid)
        filter.conditions[0].values = ["Invoice"]
        #expect(filter.isValid)
    }

    @Test func onlyAllIncomingWarnsAboutMoveAndStop() throws {
        var filter = try #require(MailFilterDraft.parse(Self.live)?.first)
        #expect(!filter.movesEveryMessage && !filter.stopsEveryMessage)
        filter.operator = .always
        #expect(filter.movesEveryMessage && filter.stopsEveryMessage)
        filter.actions.removeAll { $0.kind == .fileInto || $0.kind == .stop }
        #expect(!filter.movesEveryMessage && !filter.stopsEveryMessage)
    }
}

// MARK: - Autoresponder (§8.4)

@Suite("Autoresponder form")
struct OutOfOfficeDraftTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return calendar
    }

    @Test func readsTheServersStateBackAsDays() throws {
        let sieve = SieveStateRecord(
            accountId: 1,
            outOfOfficeJSON:
                #"{"enabled":true,"start":"2026-10-04T22:00:00+00:00","end":"2026-10-11T22:00:00+00:00","subject":"Away","message":"Back soon"}"#,
            fetchedAt: 0
        )
        let draft = OutOfOfficeDraft(account: account(), sieve: sieve, now: Date(), calendar: calendar)
        #expect(draft.mode == .on)
        let first = calendar.dateComponents([.month, .day], from: draft.firstDay)
        let last = calendar.dateComponents([.month, .day], from: try #require(draft.lastDay))
        #expect(first.month == 10 && first.day == 5)
        #expect(last.month == 10 && last.day == 11)
    }

    @Test func lastDayStartsSixDaysLaterAndKeepsTheGap() throws {
        var draft = OutOfOfficeDraft(firstDay: Date(timeIntervalSince1970: 1_790_000_000))
        draft.setHasLastDay(true, calendar: calendar)
        let gap = calendar.dateComponents([.day], from: draft.firstDay, to: try #require(draft.lastDay)).day
        #expect(gap == 6)
        draft.setFirstDay(draft.firstDay.addingTimeInterval(2 * 86_400), calendar: calendar)
        let kept = calendar.dateComponents([.day], from: draft.firstDay, to: try #require(draft.lastDay)).day
        #expect(kept == 6)
    }

    @Test func onNeedsSubjectAndMessageButOffAlwaysSaves() {
        var draft = OutOfOfficeDraft(firstDay: Date())
        #expect(draft.canSave)
        draft.mode = .on
        #expect(!draft.canSave)
        draft.subject = "Away"
        draft.message = "Back soon"
        #expect(draft.canSave)
    }

    @Test func followSystemIsItsOwnCommand() {
        var draft = OutOfOfficeDraft(firstDay: Date())
        draft.mode = .followSystem
        guard case .followSystemOutOfOffice(accountId: 1) = draft.command(accountId: 1) else {
            Issue.record("expected followSystemOutOfOffice")
            return
        }
    }
}

// MARK: - Small rules

@Suite("Account settings rules")
struct AccountSettingsRulesTests {
    @Test func trashRetentionTreatsEmptyAsZero() {
        #expect(TrashRetention.days(from: "") == 0)
        #expect(TrashRetention.days(from: " 14 ") == 14)
        #expect(TrashRetention.days(from: "-1") == nil)
        #expect(TrashRetention.days(from: "two") == nil)
        #expect(TrashRetention.text(nil).isEmpty)
        #expect(TrashRetention.text(0).isEmpty)
        #expect(TrashRetention.text(7) == "7")
    }

    @Test func signatureWarnings() {
        #expect(SignatureRules.isLarge(String(repeating: "a", count: SignatureRules.largeSignatureBytes + 1)))
        #expect(!SignatureRules.isLarge("Lorelai"))
        let withImage = #"<p>Hi</p><img src="data:image/png;base64,AAAA">"#
        #expect(SignatureRules.overridesPlainText(withImage, editorMode: AccountEditorMode.plain))
        #expect(!SignatureRules.overridesPlainText(withImage, editorMode: AccountEditorMode.rich))
    }

    /// The recorded 422 body: the parser's message, JSON-encoded inside `message`.
    @Test func aSieve422ShowsTheParsersMessageUnquoted() throws {
        let body = try JSONDecoder().decode(
            [String: String].self, from: try FixtureBytes.data("error-sieve-script-422.json"))
        let outcome = CommandOutcome.failure(.server(status: 422, message: body["message"]))
        #expect(
            CommandMessage.sieveScriptFailure(outcome)
                == "Oh Snap! The syntax seems to be incorrect: Expected token \"command\" but found \"this\" at line 0, column 0."
        )
        #expect(CommandMessage.sieveScriptFailure(.success) == nil)
    }

    @Test func aBlankPasswordKeepsTheStoredOne() {
        let raw =
            #"{"imapHost":"mail.example.com","imapPort":993,"imapSslMode":"ssl","imapUser":"u","smtpHost":"mail.example.com","smtpPort":"465","smtpSslMode":"ssl","smtpUser":"u","authMethod":"password"}"#
        var draft = MailServerDraft(account: account(rawJSON: raw))
        #expect(draft.smtpPort == 465)
        #expect(draft.isValid)
        #expect(draft.request.imapPassword == nil)
        draft.smtpPassword = "secret"
        #expect(draft.request.smtpPassword == "secret")
        #expect(!draft.usesOAuth)
    }

    /// A JMAP account's Mail server form is its JMAP server: no IMAP or SMTP server to fill
    /// in, and none sent.
    @Test func aJMAPAccountsMailServerFormHasNoIMAPOrSMTPServer() throws {
        let raw =
            #"{"protocol":"jmap","imapHost":"jmap.example.com","imapPort":443,"imapSslMode":"yes","imapUser":"u","path":"/.well-known/jmap","authMethod":"password"}"#
        var draft = MailServerDraft(account: account(rawJSON: raw, mailProtocol: .jmap))
        #expect(draft.isJMAP)
        #expect(draft.jmapServer == "https://jmap.example.com/.well-known/jmap")
        #expect(draft.isValid)

        draft.jmapServer = "http://jmap.example.com:8080"
        draft.imapPassword = "secret"
        let sent = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft.request)) as? [String: Any])
        #expect(sent["protocol"] as? String == "jmap")
        #expect(sent["imapHost"] as? String == "jmap.example.com")
        #expect(sent["imapPort"] as? Int == 8080)
        #expect(sent["imapSslMode"] as? String == "no")
        #expect(sent["imapPassword"] as? String == "secret")
        #expect(sent["path"] == nil)
        #expect(sent.keys.filter { $0.hasPrefix("smtp") }.isEmpty)

        draft.jmapServer = "ftp://jmap.example.com"
        #expect(!draft.isValid)
    }

    @Test func sieveDefaultsToTheIMAPHostOnStartTLS() {
        let raw = #"{"imapHost":"mail.example.com","imapUser":"u"}"#
        var draft = SieveServerDraft(account: account(rawJSON: raw), sieve: nil)
        #expect(draft.host == "mail.example.com")
        #expect(draft.port == 4190)
        #expect(draft.security == .tls)
        #expect(!draft.customCredentials)
        draft.enabled = true
        #expect(draft.request.sieveUser.isEmpty)
        draft.enabled = false
        #expect(draft.request.sieveEnabled == false)
    }

    @Test func delegateSearchKeepsOtherUsersOnly() {
        let payload =
            #"{"status":"ready","data":[{"type":"user","shareWith":"rory","displayName":"Rory"},{"type":"group","shareWith":"staff"},{"type":"user","shareWith":"lorelai"},{"type":"user","shareWith":"luke"}]}"#
        let row = ServerResultRecord(loginId: 1, kind: "sharees", key: "r", payloadJSON: payload, fetchedAt: 0)
        let users = AccountSettingsModel.users(in: row, excluding: ["lorelai", "luke"])
        #expect(users == [AccountSettingsModel.Sharee(userId: "rory", displayName: "Rory")])
    }
}

// MARK: - The model over a real queue

@MainActor
@Suite("Account settings model")
struct AccountSettingsModelTests {
    @Test func aNewQuickActionAndItsStepsAreQueuedAgainstThePlaceholder() async throws {
        let store = try MailStore.inMemory()
        let records = try await store.upsert(
            accounts: [AccountWrite(identity: identity, remoteId: 1, name: "Work", emailAddress: "l@example.com")])
        let accountId = try #require(records.first?.id)
        let model = AccountSettingsModel(
            accountId: accountId, store: store,
            services: AccountSettingsServices(
                queue: { _ in MutationQueue(store: store) },
                run: { _, _ in .success },
                searchSharees: { _, _ in }
            ))

        var draft = QuickActionDraft(name: "Read and star")
        draft.add(QuickActionStep.markAsRead)
        draft.add(QuickActionStep.markAsFavorite)
        let failure = await model.save(&draft, original: nil)
        #expect(failure == nil)

        let action = try #require(try await store.quickActions(accountId: accountId).first)
        #expect(action.name == "Read and star")
        #expect(action.remoteId < 0)
        let steps = try await store.quickActionSteps(accountId: accountId)[try #require(action.id)] ?? []
        #expect(steps.map(\.name) == [QuickActionStep.markAsRead, QuickActionStep.markAsFavorite])
        #expect(steps.map(\.position) == [1, 2])
        #expect(model.queueError == nil)
    }

    @Test func aRemoveTagsStepIsStoredUnderTheServersNameAndReadsBack() async throws {
        let store = try MailStore.inMemory()
        let records = try await store.upsert(
            accounts: [AccountWrite(identity: identity, remoteId: 1, name: "Work", emailAddress: "l@example.com")])
        let accountId = try #require(records.first?.id)
        let model = AccountSettingsModel(
            accountId: accountId, store: store,
            services: AccountSettingsServices(
                queue: { _ in MutationQueue(store: store) },
                run: { _, _ in .success },
                searchSharees: { _, _ in }
            ))

        var draft = QuickActionDraft(name: "Clean up")
        draft.add(QuickActionStep.removeTags)
        let failure = await model.save(&draft, original: nil)
        #expect(failure == nil)

        let action = try #require(try await store.quickActions(accountId: accountId).first)
        let steps = try await store.quickActionSteps(accountId: accountId)[try #require(action.id)] ?? []
        // `QuickActionsService::AVAILABLE_ACTION_STEPS` refuses any other spelling.
        #expect(steps.map(\.name) == ["removeTags"])
        #expect(steps.first?.tagRemoteId == nil)
        let queued = try await store.pendingOperations(accountId: accountId).map(\.payloadJSON)
        #expect(queued.contains { $0.contains(#""name":"removeTags""#) })

        let reopened = QuickActionDraft(action: action, steps: steps)
        #expect(reopened.steps.map(\.name) == [QuickActionStep.removeTags])
        #expect(reopened.canSave)
        #expect(reopened.stepWrites(comparedTo: reopened).isEmpty)
    }

    /// The switch's state is the row's: flipping it queues the patch and the row follows
    /// before any request.
    @Test func theSentCopySwitchFollowsTheRowItPatches() async throws {
        let store = try MailStore.inMemory()
        let records = try await store.upsert(
            accounts: [AccountWrite(identity: identity, remoteId: 1, name: "Work", emailAddress: "l@example.com")])
        let accountId = try #require(records.first?.id)
        #expect(records.first?.saveSentCopy == true)
        let model = AccountSettingsModel(
            accountId: accountId, store: store,
            services: AccountSettingsServices(
                queue: { _ in MutationQueue(store: store) }, run: { _, _ in .success }, searchSharees: { _, _ in }))

        await model.patch(AccountPatch(saveSentCopy: false))
        #expect(try await store.account(id: accountId)?.saveSentCopy == false)
        await model.patch(AccountPatch(saveSentCopy: true))
        #expect(try await store.account(id: accountId)?.saveSentCopy == true)
        #expect(model.queueError == nil)
    }

    @Test func aMissingQueueIsALocalError() async throws {
        let store = try MailStore.inMemory()
        let model = AccountSettingsModel(
            accountId: 1, store: store,
            services: AccountSettingsServices(
                queue: { _ in nil }, run: { _, _ in .success }, searchSharees: { _, _ in }))
        #expect(await model.perform(.setSignature("x")) == false)
        #expect(model.queueError != nil)
    }
}
