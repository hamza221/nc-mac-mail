<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0123: An uninvited recipient answers an invitation as the account it arrived in

**Status:** Accepted
**Date:** 2026-12-16
**Decided by:** the parity row "main #14578, #14577", from nextcloud/mail#14578's `Imip.vue`
and `util/imip.js` at 0ce4d5b9f and the app's `MessageCalendarModel` as built (WS-34)

## Context

nextcloud/mail#14578 lets someone answer a forwarded invitation that does not list them (the
"party crasher"). When the REQUEST has no ORGANIZER or ATTENDEE line matching the user, the
organiser has not set `X-NC-INVITATION-FORWARDING:FALSE`, and the user has a CalDAV principal
email, the web card shows Accept / Decline / Tentatively accept anyway. Answering calls
`addAttendeeFromNameAndEMail(principal.displayname, principal.email)` on the first VEVENT,
sets PARTSTAT on that new line and saves it. Nextcloud's scheduling then mails the organiser
a REPLY from an attendee who was not on the list.

The web takes the address from the CalDAV principal (`currentUserPrincipalEmail`). This app
mirrors calendars but not the principal. Who "me" is on an invitation is the login's mail
account and alias addresses (`MessageCalendarModel.addresses`), which is the web's rule from
before it read the principal's `calendar-user-address-set`. No principal email or display
name is in the database.

## Decision

The uninvited user answers as the mail account the message arrived in:
`ATTENDEE;CN=<account name>:mailto:<account address>`, with no ROLE or RSVP, as
`addAttendeeFromNameAndEMail` writes it. PARTSTAT, and the comment when there is one, are
then set as for any attendee. The line goes into every VEVENT of the object that lacks it,
not only the first one as on the web: the app already answers a series and its overrides
together, and an override without the user's line would say they are not taking part in
that occurrence.

When the user *is* on the invitation, the same account decides which line is theirs: the
ATTENDEE with its address, else an ATTENDEE with any address of the login, else the ORGANIZER.
The web looks at ORGANIZER first, which is safe there because it only knows the principal's own
addresses. This app matches every account of the login, so with one account inviting another
the organiser would have been named as the invited person and answered in their place.

"Send a reply to the organizer" (on for each new card and not remembered, as on the web) is
stored on the queued `calendarPut` row as `DAVWritePayload.scheduleReply = false`. The
drainer sends that PUT with `Schedule-Reply: F`, also when it retargets the server's copy
(ADR-0093). The comment is dropped when no reply is sent, because only the organiser would
read it.

## Consequences

- The answer and the line the card later reads back (`pendingAnswer`) use the same address,
  because the account address is always one of `addresses`.
- The account the invitation was forwarded to is the address the organiser sees on the
  reply. This is usually what the user expects, since it is where they read the mail.
- The cost: if that address is not in the principal's calendar user address set, Nextcloud
  does not recognise the new line as the calendar owner. It stores the event but sends no
  REPLY. The web uses the principal email, so it always sends one. The app's attendee answers
  already have the same limitation (WS-34).
- No new sync step, table or network read is added.

## Alternatives considered

- **Mirror the CalDAV principal (email, display name, `calendar-user-address-set`)** and add
  that address, like the web does. This is the exact match, but it needs a new PROPFIND in
  the calendar list sync, a store migration and a new way to decide "me". That is a change of
  its own, and it would also change which invitations count as the user's. Left out here.
- **The login's first account, whatever account the message arrived in.** This is arbitrary
  with several accounts, and the organiser would see an address the invitation never went to.
- **Only the first VEVENT, as the web does.** Rejected for the reason in the decision.

## Revisit when

The calendar sync mirrors the CalDAV principal. Then the uninvited line, and the "me"
matching, should use the principal's addresses as the web does.
