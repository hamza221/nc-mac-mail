// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailNet

/// The online commands an engine is running, for its `stop()` to end.
///
/// Not Sendable: it belongs to one actor and runs on it. Each command is a task of its own, because the
/// caller's cannot be reached from a sign-out.
final class RunningCommands {
    private var tasks: [UUID: Task<CommandOutcome, Never>] = [:]
    private(set) var isStopped = false

    /// Runs `work` until it is done, the caller is cancelled, or ``stop(isolation:)``. After that nothing
    /// runs any more.
    func run(
        isolation: isolated (any Actor)? = #isolation, _ work: @escaping @Sendable () async -> CommandOutcome
    ) async -> CommandOutcome {
        guard !isStopped else { return .failure(.transport(CancellationError())) }
        let id = UUID()
        let task = Task { await work() }
        tasks[id] = task
        defer { tasks[id] = nil }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Cancels every command and returns when the last has ended.
    func stop(isolation: isolated (any Actor)? = #isolation) async {
        isStopped = true
        let running = Array(tasks.values)
        for task in running { task.cancel() }
        for task in running { _ = await task.value }
    }
}
