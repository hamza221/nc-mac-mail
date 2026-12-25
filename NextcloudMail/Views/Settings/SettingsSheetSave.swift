// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Observation

/// The writes of one settings sheet and the line that reports them.
///
/// The settings window's own status lies behind the sheet, where a failure can be neither seen
/// nor reached. So the sheet holds this, shows ``status`` above its buttons, and closes only
/// when ``run(success:_:)`` returns true; what was entered stays for another try.
@Observable
final class SettingsSheetSave {
    private(set) var status: SettingsStatus?
    private(set) var isRunning = false
    private let announce: @MainActor (SettingsStatus) -> Void

    init(announce: @escaping @MainActor (SettingsStatus) -> Void = { $0.announce() }) {
        self.announce = announce
    }

    /// Runs one write, which answers nil or the failure to show. False when it failed, or when
    /// another write is still running: Return in a field reaches the default button as well.
    @discardableResult
    func run(success: String? = nil, _ write: @MainActor () async -> String?) async -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        defer { isRunning = false }
        status = nil
        if let failure = await write() {
            report(.failure(failure))
            return false
        }
        if let success { report(.success(success)) }
        return true
    }

    private func report(_ status: SettingsStatus) {
        self.status = status
        announce(status)
    }
}
