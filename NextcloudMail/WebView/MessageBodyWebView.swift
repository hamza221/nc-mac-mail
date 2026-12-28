// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailNet
import NCMailStore
import SwiftUI
import WebKit

/// One click on a link in a message body, with the question already answered.
nonisolated struct MessageLinkActivation: Equatable, Identifiable {
    var url: URL
    var verdict: LinkDisagreement.Verdict

    var id: String { url.absoluteString }
}

/// The HTML body, in a `WKWebView` that can do nothing except draw it.
///
/// Everything that makes that true is in `makeNSView` and the coordinator below, and none of
/// it is optional: JavaScript off, no persistent data store, one scheme handler, a content
/// rule list that blocks every other load, and a navigation delegate that cancels every
/// navigation after the first.
///
/// The view is `@MainActor` because `WKWebView` is, and it stays that way: nothing here is
/// handed to an actor.
struct MessageBodyWebView: NSViewRepresentable {
    /// The rewritten document and everything learned while rewriting it.
    let rendered: RenderedMessage
    /// What the scheme handler may serve while this document is on screen.
    let assetContext: MailAssetSchemeHandler.Context
    let store: MailStore
    let client: MailClient
    let server: URL
    /// A link the reader clicked, with the confirmation verdict attached.
    let onLinkActivated: (MessageLinkActivation) -> Void
    /// The content rule list would not compile, so nothing was loaded. Fail closed: a body
    /// rendered without the third layer is not a body this app shows.
    let onBlocked: (String) -> Void
    /// Nil where the document is part of something being written, which does not zoom.
    var zoom: MessageZoom? = .shared

    func makeCoordinator() -> Coordinator {
        Coordinator(
            handler: MailAssetSchemeHandler(store: store, client: client, server: server),
            onLinkActivated: onLinkActivated,
            onBlocked: onBlocked
        )
    }

    /// The configuration every web view that draws a message gets: this one and the
    /// offscreen one `MessagePrintJob` prints from. One function, so the printout cannot
    /// drift into being the less protected copy of the same body.
    static func configuration(serving handler: MailAssetSchemeHandler) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        // Nothing a message does survives the view it was drawn in: no cookie, no local
        // storage, no cache shared with the next message.
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(handler, forURLScheme: MailAssetURL.scheme)
        return configuration
    }

    func makeNSView(context: Context) -> WKWebView {
        let webView = MessageBodyWKWebView(
            frame: .zero,
            configuration: Self.configuration(serving: context.coordinator.handler)
        )
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        // The public property. Never the `drawsBackground` KVC trick: it is private API and
        // a notarisation risk (rendering.md).
        webView.underPageBackgroundColor = .white
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        // Pinching. ⌘+ and ⌘− are `pageZoom`, which wraps the text to the window again.
        webView.allowsMagnification = true
        webView.zoom = zoom
        context.coordinator.attach(webView, rendered: rendered, assetContext: assetContext)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(rendered: rendered, assetContext: assetContext)
        if let zoom { context.coordinator.apply(scale: zoom.scale, resetCount: zoom.resetCount) }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.detach()
        (webView as? MessageBodyWKWebView)?.zoom?.reader(webView, isIn: nil)
    }

    /// Navigation delegate, UI delegate, and the gate that keeps the first load from
    /// happening before the content rule list is installed.
    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let handler: MailAssetSchemeHandler
        private let onLinkActivated: (MessageLinkActivation) -> Void
        private let onBlocked: (String) -> Void

        private weak var webView: WKWebView?
        private var rendered: RenderedMessage?
        private var loadedDocument: String?
        private var ruleList: WKContentRuleList?
        private var installation: Task<Void, Never>?
        private var appliedResets = 0

        init(
            handler: MailAssetSchemeHandler,
            onLinkActivated: @escaping (MessageLinkActivation) -> Void,
            onBlocked: @escaping (String) -> Void
        ) {
            self.handler = handler
            self.onLinkActivated = onLinkActivated
            self.onBlocked = onBlocked
        }

        func attach(_ webView: WKWebView, rendered: RenderedMessage, assetContext: MailAssetSchemeHandler.Context) {
            self.webView = webView
            self.rendered = rendered
            handler.update(contexts: [assetContext])
            installation = Task { [weak self] in
                do {
                    let list = try await MailContentRuleList.compiled()
                    guard let self, let webView = self.webView else { return }
                    webView.configuration.userContentController.add(list)
                    self.ruleList = list
                    self.loadIfNeeded()
                } catch {
                    renderLog.error("content rule list failed: \(RenderFailure.label(error), privacy: .public)")
                    self?.onBlocked(RenderFailure.label(error))
                }
            }
        }

        func detach() {
            installation?.cancel()
            webView?.navigationDelegate = nil
            webView?.uiDelegate = nil
            webView = nil
        }

        func update(rendered: RenderedMessage, assetContext: MailAssetSchemeHandler.Context) {
            self.rendered = rendered
            // The handler is told what it may serve *before* the document that asks for it
            // is loaded, never after.
            handler.update(contexts: [assetContext])
            loadIfNeeded()
        }

        /// - Parameter resetCount: a new value puts a pinched body back to its real size.
        func apply(scale: Double, resetCount: Int) {
            guard let webView else { return }
            if webView.pageZoom != scale { webView.pageZoom = scale }
            guard resetCount != appliedResets else { return }
            appliedResets = resetCount
            webView.magnification = 1
        }

        /// Loads only once the rule list is installed, and only when the document actually
        /// changed — SwiftUI calls `updateNSView` for reasons that have nothing to do with
        /// the body, and reloading on each one would restart every image fetch.
        private func loadIfNeeded() {
            guard ruleList != nil, let webView, let rendered else { return }
            guard loadedDocument != rendered.document else { return }
            loadedDocument = rendered.document
            webView.loadHTMLString(rendered.document, baseURL: nil)
        }

        // MARK: - Navigation

        /// The async form of the policy callback, so the signature is WebKit's own and not a
        /// near-match the compiler rejects under strict concurrency.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            let url = navigationAction.request.url
            // `loadHTMLString(_:baseURL: nil)` navigates to `about:blank`. That is the only
            // navigation this view ever performs; everything else is the message trying to
            // go somewhere.
            if let scheme = url?.scheme?.lowercased(), scheme == "about" {
                return .allow
            }
            if let url, navigationAction.navigationType == .linkActivated, MailLinkScheme.isOpenable(url) {
                activate(url)
            }
            return .cancel
        }

        /// `target="_blank"` asks for a second web view. It does not get one.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url, navigationAction.navigationType == .linkActivated,
                MailLinkScheme.isOpenable(url)
            {
                activate(url)
            }
            return nil
        }

        /// Both link callbacks end here, so a plain click and a `target="_blank"` one cannot
        /// be judged differently.
        private func activate(_ url: URL) {
            // `rendered` is set in `attach`, before anything loads, so a click always has
            // one. An empty record answers "ask" for any web link, which is the side to err
            // on if that ever stops being true.
            let verdict = rendered?.verdict(for: url) ?? LinkVerdicts().verdict(for: url)
            onLinkActivated(MessageLinkActivation(url: url, verdict: verdict))
        }
    }
}

/// The message body's `WKWebView`, whose context menu cannot load anything (ADR-0107).
///
/// WebKit's stock link and image menus include items that start a load inside WebKit
/// without asking the navigation delegate, and that the content rule list does not see:
/// **Download Linked File** sent a GET straight to the sender's host, with no link
/// confirmation. Those items are taken out as the menu opens. **Open Link** stays — it
/// arrives as an ordinary link activation and goes through the confirmation — and so does
/// **Copy Link**.
final class MessageBodyWKWebView: WKWebView {
    /// WebKit's `WKMenuItemIdentifier…` constants are exported but not declared in any
    /// public header, so they are spelled here by value — the same strings the menu items
    /// carry as their `identifier`.
    static let loadingItems: Set<String> = [
        "WKMenuItemIdentifierDownloadLinkedFile",
        "WKMenuItemIdentifierDownloadImage",
        "WKMenuItemIdentifierDownloadMedia",
        "WKMenuItemIdentifierOpenLinkInNewWindow",
        "WKMenuItemIdentifierOpenImageInNewWindow",
        "WKMenuItemIdentifierOpenMediaInNewWindow",
        "WKMenuItemIdentifierOpenFrameInNewWindow",
    ]

    var zoom: MessageZoom?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        zoom?.reader(self, isIn: window)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        Self.strip(menu)
    }

    /// Removes the loading items, then any separator the removal left at an end or next to
    /// another one.
    static func strip(_ menu: NSMenu) {
        for item in menu.items where item.identifier.map({ loadingItems.contains($0.rawValue) }) ?? false {
            menu.removeItem(item)
        }
        var previousWasSeparator = true
        for item in menu.items {
            if item.isSeparatorItem, previousWasSeparator {
                menu.removeItem(item)
            } else {
                previousWasSeparator = item.isSeparatorItem
            }
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }
}
