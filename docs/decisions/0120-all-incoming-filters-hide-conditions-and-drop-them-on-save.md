<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0120: "All incoming messages" filters hide their conditions and drop them on save

**Status:** Accepted
**Date:** 2026-12-16
**Decided by:** reading nextcloud/mail#13915 (`FilterValidator.php`, `FilterBuilder.php`,
`UpdateModal.vue`) and #13867; no live server

## Context

nextcloud/mail#13915 adds the filter operator `true`, "Perform the actions on all incoming
messages". The server compiles it to `if true` and its new `FilterValidator` rejects the
whole `PUT /api/filter/{id}` with 422 when a `true` filter has any test, or when any filter
has an operator other than `allof`, `anyof` or `true`. #13867 makes allof and anyof need at
least one condition.

Three things could reasonably go either way in the editor:

1. What happens to the conditions when the user picks `true`: clear them at once, or keep
   them.
2. How an operator the app does not know is held. `MailFilterDraft` used to map it to
   `allof`, which silently rewrote such a filter on the next save of any filter, because a
   save sends the whole list.
3. How the "at least one condition" rule shows: the web reports it after a Save click; the
   app already disabled Save without saying why.

## Decision

- Picking `true` hides the Conditions section and keeps the rows in the draft, as the web's
  `UpdateModal` does (`v-if="!appliesToAll"`). Switching back to all or any brings them
  back. `MailFilterDraft.forSaving` empties them, so the server receives `tests: []`. While
  hidden they do not count towards validity.
- The draft keeps the operator as the server's raw string (`operatorValue`), with a typed
  `operator: Operator?` over it, the same way `Action` holds `type` and `kind`. An unknown
  operator shows in the pop-up as its raw value. The app does not require it to have a
  condition, because it cannot know what the operator means; conditions that exist must
  still have values.
- Save stays disabled for all or any without conditions, and an error note "Add at least
  one condition." explains why, all the time instead of only after a Save click.
- `true` is offered only on Mail 6.0 or newer, or for a filter that already has it. Older
  servers skip a filter with no tests (`FilterBuilder`, Mail 5.13), so saving one there turns
  a working filter off without saying so. The server reports no Mail version; the accounts
  payload is the evidence, because `saveSentCopy` first shipped in the same 6.0.0-beta.1
  (`AccountFacts.hasMail6`).
- Both web warnings for `true` are shown: Move into folder ("All incoming messages will be
  moved out of your inbox.") and Stop ("Filters after this one and the autoresponder will
  not run for any incoming message.").

## Consequences

Switching the operator is free to try out: nothing the user typed is lost until Save.
A filter with an unknown operator keeps it through the editor. A server that has
#13915's validator will still refuse the list while that filter is in it, but the app
does not make the data worse. The cost is that the draft carries conditions the user
cannot see, so `json` on an unsaved `true` draft still has tests; only `forSaving` is safe
to send. `FiltersSection` is the only caller and goes through it.

## Alternatives considered

- **Clear the conditions when `true` is picked.** Simpler: the draft never holds hidden
  data. Lost because switching to `true` and back would throw away typed conditions, and
  the web keeps them.
- **Map unknown operators to `allof`, as before.** Lost because it rewrites a filter the
  user never opened.
- **Show the condition error only after a Save click, like the web.** Lost because Save is
  disabled here, so there is no click to react to.

## Revisit when

The server adds another operator, or the web starts clearing conditions when `true` is
picked.
