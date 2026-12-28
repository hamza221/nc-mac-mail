<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0114: "Always show images" is read from the open message's login and lifts the block the way Show images does

**Status:** Accepted — narrows 0091 for the reader
**Date:** 2026-12-16
**Decided by:** parity row main #13947

## Context

nextcloud/mail#13947 adds the user preference `always-show-external-images` (default
`false`) and a Settings ▸ Privacy switch over it. While it is on, `MessageHTMLBody` treats
every sender as trusted: remote images and styles load, the blocked-content warning never
shows, no trusted-sender entry is created, and the trusted-senders list is hidden.

Three things in this app had no single obvious answer:

- [ADR-0091](0091-app-settings-scope.md) reads a switch from the
  first login. The message pane already belongs to one login, and reads that login's
  rows (the composer reads `reply-mode` the same way).
- The body has one path that loads remote content (`MessageRenderPolicy.showsRemoteImages`,
  then the scheme handler's proxy rule in [rendering.md](../architecture/rendering.md)).
  A preference could add a second.
- The preference row is observed, so it arrives after the first render unless the pane
  waits for it.

## Decision

- The Settings switch follows ADR-0091: it reads the first login and queues
  `setPreference` for every login.
- The message pane reads **the open message's login's** row. It reads it once before the
  first render, then observes it. A changed value redraws the open body from the mirror.
- The preference is a third input to `MessageViewModel.loadsRemoteContent`, next to Show
  images for this message and `messageBody.isSenderTrusted`. That value is the
  `showsRemoteImages` of the policy the rewriter and the scheme handler already take, so
  there is no new route to remote content. The blocked-content bar uses the same value.
  Nothing is queued and no body is marked trusted. Turning the preference off brings the
  block back.
- The whole-thread printout uses the same rule for collapsed messages.
- `always-show-external-images` joins `ServerStateConfiguration.webClientPreferenceKeys`.
  A server without #13947 answers `null` for it, which parses as off.

## Consequences

- If someone sets the preference on one server from the web, messages from that login
  follow it, even when the Settings switch shows the first login's value. Setting it in
  this app writes every login, so the two agree again.
- Opening a message waits for one more indexed read before its first render. In exchange,
  a reader who chose to see every image never gets a blocked frame and a banner first.
- Security checkpoint 2 still has one route to check: the policy flag.

## Alternatives considered

- **Read the first login in the pane too.** One value everywhere, but the pane would
  observe a login it does not belong to, and a value set from the web for this server
  would be ignored.
- **Mark the sender trusted when the preference is on.** This is what the bar's "Always
  show" does. It writes rows the reader never asked for, and they would outlast the
  switch. The web says explicitly that no trusted-sender entries are created.
- **Observe only, without the read before the first render.** Simpler. The first frame
  would be blocked and show the banner, and then swap.

## Revisit when

Per-login switches arrive in Settings (ADR-0091 revisited), or the web turns the
preference into a per-account setting.
