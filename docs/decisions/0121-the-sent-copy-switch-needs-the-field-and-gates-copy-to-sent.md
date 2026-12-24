<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0121: The sent-copy switch is a column, shown only where the server has it, and off means no Copy to Sent

**Status:** Accepted
**Date:** 2026-12-16
**Decided by:** the parity row "main #13997", reading nextcloud/mail#13997 and #14209
(`MailAccount::toJson`, `AccountsController::patchAccount`,
`ImapTransmissionConnector::saveToSentMailbox`, `AccountDefaultsSettings.vue`,
`Provisioning\Manager::updateAccount`) at origin/main 0ce4d5b9f

## Context

Mail on `main` gained a per-account `saveSentCopy` (default on). Off, the server marks a sent
message processed without appending it to the Sent mailbox, for providers that file sent
mail themselves. The web shows the switch "Save a copy of sent messages" under the Sent
picker, for accounts whose `protocol` is not `jmap` and that are not provisioned; a
provisioned account takes the value from its provisioning configuration on every
provisioning update (#14209), so a user's change there would not last.

Three things had to be chosen natively:

1. Where the value lives. The account settings the switches read are columns
   (`imipCreate`, `searchBody`, …), written by the accounts refresh and by queued patches.
2. When to show the switch. Servers before #13997 send no `saveSentCopy` and ignore the key
   a `PATCH` sends.
3. What "off" does to the Outbox. A message that failed its Sent copy earlier (status 11)
   stays in the outbox with "Copy to "Sent" Folder". With the setting now off, the same
   `POST /api/outbox/{id}` reaches `saveToSentMailbox`, which returns early: the server
   marks the message processed and deletes it, and nothing is copied.

## Decision

- `account.saveSentCopy INTEGER NOT NULL DEFAULT 1`, added by migration `v5`. The mapping
  reads the payload's value and a missing key as `true`, because a server without the field
  always copies. A patch writes the row at once, as every queued setting does.
- The switch is shown when the payload carries `saveSentCopy`, `protocol` is not `jmap`
  and `provisioningId` is null. The last two are the web's rule; the first is the
  `imipCreate` rule the Calendar section already follows: the payload is the evidence
  that the server will honour the switch.
- With the setting off, the Outbox does not offer Copy to Sent on that account's status-11
  rows, and `OutboxSender.copyToSent` throws `OutboxError.sentCopyOff` before any request.
  The row keeps its "Could not copy to "Sent" folder" line; Delete is still offered.
- The Sent mailbox is still synced after a send with the setting off. The provider is
  presumably filing the message there itself, which is the reason to turn the setting off.

## Consequences

- An older server never shows a switch that would silently do nothing.
- The Outbox now observes accounts as well as outbox rows, so flipping the switch changes
  the menu without a refresh.
- Native differs from the web in one place: the web still offers Copy to Sent with the
  setting off, and the message then disappears uncopied while the web reports it copied.
- `v5` also adds `saveSentCopy` to the account snapshots inside queued operations. Without it,
  an account or signature change queued offline before the update would no longer decode, and
  the queue would drop it unsent.
- `v5` is the first numbered migration since `v4`. A parallel change that also adds `v5`
  has to be renumbered when the two meet.

## Alternatives considered

- **Keep it in `rawJSON` only, like the connection fields.** That would save the migration,
  but the queue applies patches to columns. A JSON-only value would flip back on screen
  until the next accounts refresh.
- **Show the switch on every IMAP account, as the web does.** On a server before #13997 the
  patch is accepted and ignored. The switch would turn off on this Mac, and the server
  would go on copying.
- **Keep Copy to Sent and let the server drop the message.** That matches the web's
  behaviour, but the success notice "Message copied to "Sent" folder" would then be false.
- **Skip the post-send Sent sync when off.** That saves one sync. It would also hide, until
  the next scheduled pass, the copy that a provider filed itself.

## Revisit when

The web changes what Copy to Sent does when the setting is off, or the server starts
reporting whether the provider files sent mail itself (then the switch could default from
that).
