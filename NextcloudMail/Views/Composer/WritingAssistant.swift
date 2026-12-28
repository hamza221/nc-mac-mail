// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailStore
import NCMailSync
import OSLog

/// The composer's AI writing tools (ADR-0255): which ones the server offers, the one task
/// under way, and what happens with its result.
///
/// The model asks ``WritingTaskRunner`` and reads the database; it never sees the network.
/// The draft changes only in ``apply()``, which the user's Replace or Insert calls.
@MainActor
@Observable
final class WritingAssistant {
    enum Stage: Equatable {
        /// Describing the message to write.
        case prompt
        case working
        case ready(String)
        case failed(String)
    }

    private(set) var toolset = WritingToolset()
    private(set) var task: WritingTaskRecord?
    private(set) var isPrompting = false
    /// Kept when a request is cancelled or fails, so that it can be changed instead of retyped.
    var prompt = ""

    /// Between the user's choice and the stored row.
    private(set) var isStarting = false

    @ObservationIgnored private unowned let composer: ComposerModel
    @ObservationIgnored private var loginId: Int64?
    @ObservationIgnored private var runner: @MainActor () -> WritingTaskRunner? = { nil }
    @ObservationIgnored private var toolsObservation: Task<Void, Never>?
    @ObservationIgnored private var taskObservation: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "composer")

    init(composer: ComposerModel) {
        self.composer = composer
    }

    // MARK: - What can be asked

    var actions: [WritingAction] { toolset.actions }

    var isOpen: Bool { isPrompting || isStarting || task != nil }

    /// Why the tools cannot be used on this message now; nil when they can.
    var unavailableReason: String? {
        if composer.smimeEncrypt { return String(localized: "Not available for encrypted messages") }
        if composer.document.isShowingSource { return String(localized: "Not available in the HTML source") }
        return nil
    }

    func canStart(_ action: WritingAction) -> Bool {
        unavailableReason == nil && !isOpen && (action == .compose || !composer.document.isEmpty)
    }

    // MARK: - What is shown

    var action: WritingAction? { isPrompting ? .compose : task.flatMap { WritingAction(rawValue: $0.action) } }

    var stage: Stage? {
        if isPrompting { return .prompt }
        if isStarting { return .working }
        guard let task else { return nil }
        switch task.state {
        case .pending: return .working
        case .ready: return .ready(task.output ?? "")
        case .failed: return .failed(Self.message(for: task))
        case .dismissed: return nil
        }
    }

    /// The result is a list of corrections, which there is nothing to replace with.
    var isAdvice: Bool { task.map { WritingCall.isAdvice(typeId: $0.typeId) } ?? false }

    /// The text the result would replace; nil when it was edited since, and for a prompt.
    var replaceableRange: NSRange? {
        guard let task, let location = task.sourceLocation, let length = task.sourceLength else { return nil }
        return composer.document.locate(task.sourceText, near: NSRange(location: location, length: length))
    }

    func losesFormatting(in range: NSRange) -> Bool { composer.document.hasInlineFormatting(in: range) }

    var canApply: Bool {
        guard case .ready = stage, unavailableReason == nil, !isAdvice else { return false }
        return action == .compose || replaceableRange != nil
    }

    // MARK: - Connecting

    /// Follows the tools of the login the message is sent from, and has them refreshed.
    func connect(
        loginId: Int64, store: MailStore, fetcher: @escaping @MainActor () -> ServerResultFetcher?,
        runner: @escaping @MainActor () -> WritingTaskRunner?
    ) {
        guard loginId != self.loginId else { return }
        self.loginId = loginId
        self.runner = runner
        toolset = WritingToolset()
        toolsObservation?.cancel()
        toolsObservation = Task { [weak self] in
            await fetcher()?.request(kind: .taskTypes, key: ServerResultKind.taskTypesKey)
            do {
                for try await row in store.observeServerResult(
                    kind: ServerResultKind.taskTypes.rawValue, key: ServerResultKind.taskTypesKey, loginId: loginId)
                {
                    guard let self else { return }
                    let payload = row.flatMap { try? ServerResultPayload(payloadJSON: $0.payloadJSON) }
                    let toolset = payload.map(WritingToolset.init) ?? WritingToolset()
                    if toolset != self.toolset { self.toolset = toolset }
                }
            } catch {
                Self.logger.error("writing tools observation stopped")
            }
        }
    }

    /// Picks up the task a restored draft had under way.
    func restore(draftId: Int64) async {
        guard task == nil, let row = try? await composer.session.store.openWritingTask(draftId: draftId) else { return }
        if row.action == WritingAction.compose.rawValue { prompt = row.sourceText }
        follow(row)
    }

    // MARK: - The user's choices

    func startPrompt() {
        guard canStart(.compose) else { return }
        isPrompting = true
    }

    /// Sends the selected text, or the whole draft when nothing is selected. The signature and
    /// the quote are not part of the document, so they are never sent.
    func start(_ action: WritingAction, tone: WritingToolset.Tone? = nil) async {
        let document = composer.document
        guard action != .compose, canStart(action) else { return }
        guard let range = document.textRangeToRewrite else {
            composer.notice = String(localized: "There is no text to work on.")
            return
        }
        let text = document.text(in: range)
        guard let call = toolset.call(action, text: text, tone: tone) else { return }
        await submit(call, source: .init(text: text, range: range))
    }

    func submitPrompt() async {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isPrompting, !text.isEmpty, unavailableReason == nil,
            let call = toolset.call(.compose, text: text)
        else { return }
        isPrompting = false
        await submit(call, source: .init(text: text))
        if task == nil { isPrompting = true }
    }

    private func submit(_ call: WritingCall, source: WritingTaskRunner.Source) async {
        isStarting = true
        defer { isStarting = false }
        guard let runner = runner(), let draftId = await composer.prepareForWritingTask() else {
            composer.notice = Self.couldNotStart
            return
        }
        // Encryption may have been turned on while the draft was written.
        guard unavailableReason == nil, composer.phase == .editing else { return }
        do {
            let id = try await runner.submit(call, source: source, draftId: draftId)
            guard let row = try await composer.session.store.writingTask(id: id) else { return }
            follow(row)
        } catch {
            composer.notice = Self.couldNotStart
        }
    }

    func retry() async {
        guard let id = task?.id, unavailableReason == nil, let runner = runner() else { return }
        guard let copy = try? await runner.retry(id),
            let row = try? await composer.session.store.writingTask(id: copy)
        else { return }
        follow(row)
    }

    /// Puts the result into the draft: the user's Replace or Insert.
    func apply() async {
        guard canApply, case .ready(let text) = stage, let action else { return }
        let document = composer.document
        let range: NSRange
        if action == .compose {
            let selected = document.textView?.selectedRange() ?? NSRange(location: document.storage.length, length: 0)
            range = NSRange(location: NSMaxRange(selected), length: 0)
        } else if let source = replaceableRange {
            range = source
        } else {
            return
        }
        guard document.replaceText(in: range, with: text, actionName: action.title) else { return }
        // Correcting spelling leaves the text the user's own; everything else is the model's.
        if action != .proofread { composer.isAiGenerated = true }
        prompt = ""
        document.textView?.window?.makeFirstResponder(document.textView)
        await stop()
    }

    /// Ends the task, wherever it is, and closes the panel. The runner deletes the server's copy.
    func stop() async {
        isPrompting = false
        taskObservation?.cancel()
        taskObservation = nil
        guard let id = task?.id else { return }
        task = nil
        if let runner = runner() {
            await runner.dismiss(id)
        } else {
            // No engine for this login now; its next start deletes the rest.
            try? await composer.session.store.dismissWritingTask(id: id)
        }
    }

    /// The window is going: nothing may arrive any more.
    func close() async {
        toolsObservation?.cancel()
        await stop()
    }

    // MARK: - Following

    private func follow(_ row: WritingTaskRecord) {
        guard let id = row.id else { return }
        task = row
        taskObservation?.cancel()
        let store = composer.session.store
        taskObservation = Task { [weak self] in
            do {
                for try await row in store.observeWritingTask(id: id) {
                    guard let self, !Task.isCancelled else { return }
                    self.taskChanged(row)
                }
            } catch {
                Self.logger.error("writing task observation stopped")
            }
        }
    }

    private func taskChanged(_ row: WritingTaskRecord?) {
        let wasPending = task?.state == .pending
        task = row?.state == .dismissed ? nil : row
        guard wasPending, let stage else { return }
        switch stage {
        case .ready: Announcer.announce(String(localized: "The suggestion is ready"))
        case .failed(let message): Announcer.announce(message, urgent: true)
        case .prompt, .working: break
        }
    }

    private static var couldNotStart: String { String(localized: "The writing tool could not be started.") }

    private static func message(for task: WritingTaskRecord) -> String {
        if let message = task.errorMessage, !message.isEmpty { return message }
        return switch task.error.flatMap(WritingTaskError.init(rawValue:)) {
        case .offline: String(localized: "The server could not be reached. Try again when you are online.")
        case .rateLimited: String(localized: "Too many requests. Wait two minutes and try again.")
        case .cancelled: String(localized: "The request was cancelled on the server.")
        case .unavailable: String(localized: "The server no longer offers this writing tool.")
        case .failed, nil: String(localized: "The server could not complete the request.")
        }
    }
}

extension WritingAction {
    var title: String {
        switch self {
        case .proofread: String(localized: "Proofread")
        case .rewrite: String(localized: "Rewrite")
        case .changeTone: String(localized: "Change tone")
        case .simplify: String(localized: "Simplify")
        case .compose: String(localized: "Compose from a prompt")
        }
    }
}
