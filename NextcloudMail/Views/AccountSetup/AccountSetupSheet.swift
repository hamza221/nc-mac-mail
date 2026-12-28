// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// "Add mail account" (ux-spec § Mail account setup (WS-40)), presented as a sheet by
/// Settings → General (WS-38) for one signed-in login.
struct AccountSetupSheet: View {
    let sessionId: String
    /// Called with the new account's id once it is created and loading, or nil on Cancel.
    let onFinished: (Int64?) -> Void

    @Environment(AppSession.self) private var session
    @State private var model: AccountSetupModel?

    var body: some View {
        Group {
            if let model {
                AccountSetupFormView(model: model, onCancel: { close(model) })
            } else {
                NCNoteCard(.error) { Text("This account is signed out. Sign in again to add a mail account.") }
                    .padding()
            }
        }
        .frame(minWidth: 460, idealWidth: 480, minHeight: 420)
        .task { build() }
        .onChange(of: model?.createdAccountId) { _, accountId in
            guard let accountId else { return }
            Task { await finish(accountId) }
        }
        .onDisappear {
            model?.cancel(); model?.stop()
        }
    }

    private func build() {
        let sessionId = sessionId
        guard model == nil, let account = session.accounts.first(where: { $0.id == sessionId }) else { return }
        let engine = session.engine
        let built = AccountSetupModel(
            store: session.store,
            identity: account.identity,
            run: { command in
                guard let commands = engine.settingsCommands(sessionId: sessionId) else {
                    return .failure(.transport(SidebarServiceError.loginNotRunning))
                }
                return await commands.run(command)
            },
            consent: OAuthConsentSession()
        )
        built.start()
        model = built
    }

    private func close(_ model: AccountSetupModel) {
        model.cancel()
        onFinished(nil)
    }

    /// The web client redirects to the new account's mailbox view; here the sidebar selects
    /// its inbox.
    private func finish(_ accountId: Int64) async {
        let mailboxes = (try? await session.store.mailboxes(accountId: accountId)) ?? []
        if let inbox = mailboxes.first(where: { $0.specialRole == "inbox" }) ?? mailboxes.first {
            session.navigation.selectMailbox(inbox.id)
        }
        onFinished(accountId)
    }
}

/// The form itself, over a model — separate so previews and tests need no `AppSession`.
struct AccountSetupFormView: View {
    @Bindable var model: AccountSetupModel
    let onCancel: () -> Void

    @Environment(\.ncTheme) private var theme
    @Environment(\.openURL) private var openURL
    @FocusState private var nameFocused: Bool
    @AccessibilityFocusState private var feedbackFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if model.allowsNewAccounts == false {
                NCNoteCard(.info) { Text("To add a mail account, please contact your administrator.") }
                    .padding(theme.metrics.spacing.loose)
                Spacer()
            } else if model.step == .choosingProtocol {
                choiceForm
            } else {
                Form {
                    Section {
                        Picker(String(localized: "Mail server configuration mode"), selection: modeBinding) {
                            Text("Auto").tag(AccountSetupForm.Mode.auto)
                            Text("Manual").tag(AccountSetupForm.Mode.manual)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    identitySection
                    if model.form.mode == .auto {
                        autoSection
                    } else {
                        if model.form.offersJMAP {
                            protocolSection
                        }
                        if model.form.isJMAP {
                            jmapSection
                        } else {
                            serverSection(imap: true)
                            serverSection(imap: false)
                        }
                    }
                    providerHint
                    webSetupHandoff
                }
                .formStyle(.grouped)
                .disabled(model.isRunning)
            }
            Divider()
            feedback
            buttons
        }
        .onAppear { nameFocused = true }
    }

    // MARK: - Sections

    private var identitySection: some View {
        Section {
            TextField(String(localized: "Name"), text: $model.form.accountName)
                .focused($nameFocused)
            TextField(
                String(localized: "Mail address"), text: $model.form.emailAddress, prompt: Text("name@example.org")
            )
            .textContentType(.emailAddress)
            if model.form.showsEmailFormatHint {
                Text("Please enter an email of the format name@example.com")
                    .font(.callout)
                    .foregroundStyle(theme.colors.error.element)
            }
        }
    }

    private var autoSection: some View {
        Section {
            // An OIDC account signs in at its identity provider; it has no password here.
            if !model.form.isOidcAccount {
                SecureField(String(localized: "Password"), text: $model.form.password)
            }
            Toggle(
                String(localized: "Enable mark as important classification"), isOn: $model.form.classificationEnabled)
        }
    }

    /// `AccountFormDiscoveryProgress` once discovery found more than one usable protocol: the
    /// candidates, the recommended one first and preselected, then "Continue".
    private var choiceForm: some View {
        Form {
            Section {
                Picker(selection: $model.chosenProtocol) {
                    ForEach(model.choices, id: \.mailProtocol) { candidate in
                        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                            HStack(spacing: theme.metrics.spacing.tight) {
                                Text(candidate.mailProtocol.title)
                                if candidate == model.choices.first {
                                    NCChip(String(localized: "Recommended"))
                                }
                            }
                            Text(candidate.mailProtocol.hint)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .tag(MailProtocol?.some(candidate.mailProtocol))
                    }
                } label: {
                    Text(model.form.emailAddress)
                }
                .pickerStyle(.radioGroup)
            } header: {
                Text("Setting up your account")
            } footer: {
                Text(AccountSetupModel.Step.choosingProtocol.label)
            }
        }
        .formStyle(.grouped)
    }

    /// The web shows this choice in Manual mode of a new account only.
    private var protocolSection: some View {
        Section {
            Picker(String(localized: "Mail server protocol"), selection: $model.form.mailProtocol) {
                Text("IMAP/SMTP").tag(MailProtocol.imap)
                Text("JMAP").tag(MailProtocol.jmap)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var jmapSection: some View {
        Section {
            TextField(
                String(localized: "JMAP Server"), text: $model.form.jmapServer,
                prompt: Text("For example mail.example.com or https://mail.example.com/.well-known/jmap"))
            if !model.form.jmapServer.trimmingCharacters(in: .whitespaces).isEmpty,
                let problem = JMAPServerLocation.problem(in: model.form.jmapServer)
            {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(theme.colors.error.element)
            }
            TextField(String(localized: "JMAP User"), text: $model.form.jmapUser)
            SecureField(String(localized: "JMAP Password"), text: $model.form.jmapPassword)
            Toggle(
                String(localized: "Enable mark as important classification"), isOn: $model.form.classificationEnabled)
        } header: {
            Text("JMAP Settings")
        }
    }

    @ViewBuilder
    private func serverSection(imap: Bool) -> some View {
        Section {
            TextField(imap ? String(localized: "IMAP Host") : String(localized: "SMTP Host"), text: host(imap))
            Picker(
                imap ? String(localized: "IMAP Security") : String(localized: "SMTP Security"),
                selection: security(imap)
            ) {
                ForEach(AccountSetupForm.Security.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            ServerPortField(imap ? String(localized: "IMAP Port") : String(localized: "SMTP Port"), port: port(imap))
            TextField(imap ? String(localized: "IMAP User") : String(localized: "SMTP User"), text: user(imap))
            if !model.form.usesOAuth {
                SecureField(
                    imap ? String(localized: "IMAP Password") : String(localized: "SMTP Password"), text: password(imap)
                )
            }
            if !imap {
                Toggle(
                    String(localized: "Enable mark as important classification"),
                    isOn: $model.form.classificationEnabled)
            }
        } header: {
            Text(imap ? "IMAP Settings" : "SMTP Settings")
        }
    }

    @ViewBuilder
    private var providerHint: some View {
        switch model.form.provider {
        case .oidc:
            Section {
                NCNoteCard(.info) {
                    Text(
                        "This email domain uses single sign-on. You will be redirected to your identity provider to grant access to your mail account."
                    )
                }
            }
        case .google where !model.form.usesOAuth:
            Section {
                NCNoteCard(.info) {
                    Text(
                        "Google requires OAuth authentication. If your Nextcloud admin has not configured Google OAuth, you can use a Google App Password instead."
                    )
                }
            }
        case .microsoft where !model.form.usesOAuth:
            Section {
                NCNoteCard(.info) {
                    Text(
                        "Microsoft requires OAuth authentication. Ask your Nextcloud admin to configure Microsoft OAuth in the admin settings."
                    )
                }
            }
        default:
            EmptyView()
        }
    }

    /// The admin's OIDC providers reach only the web page (ADR-0124), so an address that
    /// signs in through one is added there; the new account then mirrors here like any other.
    @ViewBuilder
    private var webSetupHandoff: some View {
        if model.form.offersWebSetupForSingleSignOn, let url = model.webSetupURL {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.standard) {
                    Text("Does your email domain use single sign-on? Add the account in Nextcloud Mail on the web.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(String(localized: "Open in browser")) { openURL(url) }
                }
            }
        }
    }

    /// Beside the buttons, not in the form: that one scrolls, and is disabled while the
    /// consent instruction shows. The model announces it.
    @ViewBuilder
    private var feedback: some View {
        if let feedback = model.feedback {
            NCNoteCard(feedback.isError ? .error : .info) { Text(feedback.text) }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityFocused($feedbackFocused)
                // Each run clears the line, so an error is a new element that can take the
                // focus only once it is on screen.
                .task(id: feedback.text) {
                    if feedback.isError { feedbackFocused = true }
                }
                .padding([.horizontal, .top], theme.metrics.spacing.loose)
        }
    }

    private var buttons: some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            Spacer()
            Button(String(localized: "Cancel"), role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
            if model.step == .choosingProtocol {
                Button(String(localized: "Continue"), action: model.continueWithChoice)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.chosenProtocol == nil)
            } else if model.allowsNewAccounts != false {
                Button(action: model.submit) {
                    HStack(spacing: theme.metrics.spacing.tight) {
                        if model.isRunning { ProgressView().controlSize(.small) }
                        Text(model.buttonLabel)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isRunning || !model.form.canSubmit)
            }
        }
        .padding(theme.metrics.spacing.loose)
    }

    // MARK: - Bindings through the form's coupling rules

    private var modeBinding: Binding<AccountSetupForm.Mode> {
        Binding(get: { model.form.mode }, set: { model.form.setMode($0) })
    }

    private func host(_ imap: Bool) -> Binding<String> {
        Binding(
            get: { imap ? model.form.imapHost : model.form.smtpHost },
            set: { imap ? model.form.setIMAPHost($0) : model.form.setSMTPHost($0) })
    }

    private func user(_ imap: Bool) -> Binding<String> {
        Binding(
            get: { imap ? model.form.imapUser : model.form.smtpUser },
            set: { imap ? model.form.setIMAPUser($0) : model.form.setSMTPUser($0) })
    }

    private func password(_ imap: Bool) -> Binding<String> {
        Binding(
            get: { imap ? model.form.imapPassword : model.form.smtpPassword },
            set: { imap ? model.form.setIMAPPassword($0) : model.form.setSMTPPassword($0) })
    }

    private func port(_ imap: Bool) -> Binding<Int> {
        Binding(
            get: { imap ? model.form.imapPort : model.form.smtpPort },
            set: { imap ? (model.form.imapPort = $0) : model.form.setSMTPPort($0) })
    }

    private func security(_ imap: Bool) -> Binding<AccountSetupForm.Security> {
        Binding(
            get: { imap ? model.form.imapSecurity : model.form.smtpSecurity },
            set: { imap ? model.form.setIMAPSecurity($0) : model.form.setSMTPSecurity($0) })
    }
}
