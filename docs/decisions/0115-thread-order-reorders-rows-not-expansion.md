<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0115: Thread order reorders the rows, not the expansion or the subject

**Status:** Accepted — extends 0085 and 0091
**Date:** 2026-12-16
**Decided by:** parity thread-order (nextcloud/mail#12510)

## Context

nextcloud/mail#12510 adds "Thread message order" (Oldest first / Newest first) under Sorting
in the web's appearance settings, over the `thread-order` preference (`oldest` | `newest`,
default `oldest`). The web implements it in one place: `getEnvelopesByThreadRootId` reverses
its date-sorted result for `newest`. Everything in `Thread.vue` reads that list, so four
things follow from the one reversal:

- the envelopes are drawn newest first;
- `resetThread` still expands `[this.threadId]`, the opened envelope, wherever it now sits;
- `printThread` prints `expandedIndices`, which are in thread order, so the printout is
  reversed too;
- `threadSubject` is `thread[0].subject`, which becomes the *newest* message's subject —
  usually "Re: …".

The native thread view ([ADR-0085](0085-thread-mode-expands-one-message-at-a-time.md)) has
one expanded message, the envelopes above it and below it, and a whole-thread print, all
fed by `MessageViewModel.thread`. Two things had to be chosen: where the reader gets the
preference from, and which of the web's consequences to copy.

## Decision

1. **One window value, read like the list's.** `thread-order` joins
   `MessageListPreferences` and is read from the first login and written to every login
   through `MessageListPreferenceStore.write` (ADR-0088, ADR-0091). `MessageView` takes it
   from that store in its environment and hands it to the model; the "Open in New Window"
   window installs its own store, because it does not inherit the main window's
   environment. The mirror reads the key with the other web preferences.
2. **The model reorders; nothing else changes.** `MessageViewModel` keeps the mirror's rows
   oldest first and derives `thread` in the chosen order, so a change of setting redraws
   without waiting for the mirror. Expansion follows the selection exactly as before: the
   selected message is the expanded one whether it lands at the top or the bottom, as the
   web's `resetThread` does. With nothing expanded, every row is in the band above, in the
   chosen order.
3. **Print follows the screen.** Whole-thread print walks `thread`, so it prints newest
   first under `newest`, matching the web.
4. **The thread's title stays the conversation's first subject.** The title above the
   envelopes, and the subject each envelope is compared against, is the oldest message's,
   in either order. This deviates from the web, whose title becomes the newest reply's
   "Re: …" only as a side effect of reading `thread[0]`; the setting's label promises an
   order, not a new title.

## Consequences

- The setting reorders the thread pane and its printout and nothing else; the list's
  Sorting is a separate key with the opposite default.
- Someone who set different values on two servers in the web client sees the first login's
  in this app, as with every other switch (ADR-0091).
- Each message window runs its own small preference observation (accounts plus six keys),
  stopped when the window closes.

## Alternatives considered

- **Have `MessageViewModel` observe `thread-order` for the message's own login.** Works in
  every window without wiring, but makes the thread pane the one place that reads per-login
  while Settings shows the first login's value: the two could disagree on screen.
- **Expand the top row under `newest`.** Would make the expanded message depend on the
  setting rather than on what the reader opened, and the web does not do it.
- **Copy the web's title (`thread[0].subject`).** Rejected for the reason in decision 4;
  the envelopes compare subjects without `Re:`/`Fwd:`, so only the title would change.
