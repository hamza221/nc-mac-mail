<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0266: An edit is saved over the version it started from

**Status:** Accepted, extends [ADR-0082](0082-contact-writes-reapply-per-property.md)
**Date:** 2026-12-28
**Decided by:** WS-63

## Context

A sync can bring a new version of a card while its editor is open. The editor saved its card with
the ETag of the row as it was *then*, so the server accepted it, and the other change was gone
without a word.

## Decision

The editor keeps the row it was opened from. Saving sends that row's ETag. If the card changed
meanwhile the server refuses it, and the write joins the two versions property by property, as it
already does for two edits made offline.

## Consequences

- Until the queue has sent the write, this Mac shows the card without the other change.
- If both changed the same property, ours wins and the conflict is logged, as before.
- Changes made without the editor (the picture, the birthday calendar, a repair) start from the
  card as it is.

## Alternatives considered

**Join the versions in the editor as they arrive.** Text would change under the user's hands.

**Warn and let the user choose.** The web does, and asks them to give up their edit.

## Revisit when

Two people edit one shared card often enough to notice which version wins.
