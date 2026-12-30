<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# v3 plan: the rest of Nextcloud Contacts

*v2 shipped contacts. This is what the web client could do and the app could not: 32 rows,
C14 to C45 in [parity.md](../product/parity.md#contacts-what-is-missing). The decisions are
ADR-0152 to ADR-0158, and ADR-0260 to ADR-0291 from building it.*

**Status: built** on `claude/contacts-build`, not merged, except the views of WS-66 (address books, import, merge
and moving: C19, C20, C28 and C30 to C35), which are being finished. Every other row was audited by WS-69. The
plan builds on the [calendar plan](v3-calendar-plan.md): it uses the login's
queue ([ADR-0149](../decisions/0149-calendar-and-contact-writes-belong-to-the-login.md)) and
the server feature check
([ADR-0151](../decisions/0151-server-features-come-from-the-version-and-the-app-list.md)).

## Baseline

- Web client: `nextcloud/contacts` main at `2721dee` (2026-12-22, `8.11.0-rc.1`), read in
  source.
- This app: `main` at `0d66998` (1.0.0).

## What existed at the start, and what did not

| Area | Had | Was missing |
| --- | --- | --- |
| Card | View and edit of 16 properties, picture, favourite, recent mail | 13 properties, most types, custom labels, date picker, QR code, move, clone, one-card export |
| Groups | Sidebar rows, chips in the editor | Everything done to a group: create, add people, rename, delete, export, email |
| List | Sort, search on names, addresses and organisation, multi-select | Search on phone, groups and notes; Not grouped; adding to groups and moving in bulk |
| Address books | Create, rename, show, share, export, delete | Seeing and ending shares, leaving a shared book |
| Import and merge | `.vcf`, one file; merge of 18 properties | jCard, xCard, several files, skip or overwrite, new book; merge of the rest |
| Organisation chart | From a card | From the sidebar, all charts |
| Teams | List, create, members, roles, options | Join, picture, passwords, shared resources, admin-managed groups |
| External invitations | — | All of it |

Three of these were wrong, not just missing:

- **A birthday without a year showed the year 1604.** The server stores `--0214` as
  `BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14`, and the card ignored the parameter (C16). Fixed by
  WS-62 ([ADR-0260](../decisions/0260-a-date-without-a-year-in-every-spelling.md)).
- **One read-only contact in a selection disabled Delete for all of them.** The web deletes the
  others and says how many it skips (C28). Fixed by WS-64.
- **A merge drops what it does not list**: the other card's unlisted properties and its
  favourite (C34). WS-66.

## Measured on the dev server, 2026-12-24

Nextcloud 36, Contacts 8.11.0-rc.1, basic authentication. The writes used two scratch address
books and one scratch card, deleted afterwards.

| Question | Answer | Consequence |
| --- | --- | --- |
| Does `MOVE` work between address books? | Yes, 201. UID, ETag and favourite all survive | [ADR-0153](../decisions/0153-a-contact-moves-with-move-and-is-cloned-as-a-new-card.md) |
| Does it respect `If-Match`? | Yes, 412 on a stale ETag | A queued move is as safe as a queued edit |
| What if the target has the UID already? | `no-uid-conflict`, naming the card that has it. Servers before 32.0.13, 33.0.7 and 34.0.2 take it | Parked with a reason |
| Does `COPY` give a new UID? | No, both cards keep the same one | We clone with our own PUT instead |
| Can shares be read? | Yes, `oc:invite` on the book: principal, name, read or read-write | [ADR-0155](../decisions/0155-address-book-shares-are-mirrored-and-can-be-ended.md) |
| Can a share be ended? | Yes: `oc:remove` by the owner (200), `DELETE` of the shared book by the recipient (204). The owner's book stays | Same |
| Can the social picture setting be read? | Yes, `GET …/social/config/user/enableSocialSync`; `"null"` when never set | [ADR-0158](../decisions/0158-the-social-picture-switch-is-the-servers.md) |
| How does a server without invitations answer? | 403 with the code `ocm_invites_disabled` | A clean check, no guessing ([ADR-0157](../decisions/0157-external-invitations-are-online-commands.md)) |
| Can team resources be read? | Yes, `GET /ocs/v2.php/teams/{id}/resources` | Mirrored result row |
| Can a user's admin-managed groups be read? | Yes, `GET /ocs/v2.php/cloud/users/{id}/groups/details` | Same |

External invitations were measured by WS-68, accepting included: one server accepts its own invitation
under a second host name.

WS-69 tried Talk and `related_resources` on Nextcloud 35 in a throwaway container. Talk works. The other app answers
with nothing for every user, because of an error in it
([server finding 60](../feedback/server-findings.md)). `MOVE` out of Recently contacted was measured by WS-65: it works, with a new ETag.

## Order

**The first milestone needs nothing from the calendar and no new request.** Every missing
field, every group action and the wider search are ordinary edits of a card the app already
mirrors, sent by the queue it already has. It can ship before the calendar does.

Moving, shares, Teams and invitations need WS-46's DAV and feature-check work, so they come
second.

## Workstreams

| ID | Title | Depends on | Owns | Size |
| --- | --- | --- | --- | --- |
| [WS-62](briefs/WS-62-contact-format-and-store.md) | Contact format and store | — | `NCMailCore/Contacts/**`, contact files of `NCMailStore/**` | M |
| [WS-63](briefs/WS-63-contact-card-and-editor.md) | Contact card and editor | 62 | `Views/Contacts/**` card and editor files; one entry point in `Views/People/**` | L |
| [WS-64](briefs/WS-64-contact-groups-and-list.md) | Contact groups and list | 62 | `Views/Contacts/Groups/**`, list, browser and sidebar files | L |
| [WS-65](briefs/WS-65-contact-writes.md) | Contact writes: move, clone, shares, social setting | 46, 50, 62 | `NCMailSync/Contacts/**`, contact kinds in `NCMailSync/Operations/**` | M |
| [WS-66](briefs/WS-66-address-books-import-merge.md) | Address books, import, merge | 65 | `Views/Contacts/AddressBooks/**` | L |
| [WS-67](briefs/WS-67-teams-and-chart.md) | Teams, user groups, organisation chart, shared items | 46 | `Views/Contacts/Teams/**`, `ServerResultFetcher+Teams.swift` | L |
| [WS-68](briefs/WS-68-external-invitations.md) | External invitations | 46 | `Views/Contacts/Invitations/**`, `NCMailNet/Endpoints/Endpoints+Invitations.swift` | M |
| [WS-69](briefs/WS-69-contacts-parity-audit.md) | Contacts parity audit, also on an older server and one without Teams or the Contacts app | all | Status column of C14 to C45 | S |

WS-46 already plans `MOVE` and unshare for calendars. Both must take any DAV collection, so
that WS-65 can use them for address books. WS-50 moves the queue to the login; WS-65 starts
from that. Creating a team calendar (part of C41) waits for WS-55.

```mermaid
flowchart LR
    F[WS-62 format, store] --> C[WS-63 card, editor]
    F --> G[WS-64 groups, list]
    A[WS-46 DAV, feature check] --> W[WS-65 writes]
    Q[WS-50 login queue] --> W
    F --> W
    W --> B[WS-66 books, import, merge]
    A --> T[WS-67 Teams, chart]
    A --> I[WS-68 invitations]
    C --> Z[WS-69 audit]
    G --> Z
    B --> Z
    T --> Z
    I --> Z
```

## Milestones

| M | Milestone | Workstreams | Demonstrable |
| --- | --- | --- | --- |
| M22 | A contact is complete | 62, 63, 64 | Offline: set pronouns, a line manager and a birthday without a year; make a group, drop three people on it, email it. Reconnect, and web Contacts shows all of it |
| M23 | Contacts go where they belong | 65, 66 | Move ten contacts to another book; see who a book is shared with and stop it; import a jCard file into a new book |
| M24 | It is at contacts parity | 67, 68, 69 | Ask to join a team, set its picture, create its folder; accept an external invitation; C14 to C45 are `Done` with evidence or `Excluded` with an ADR |

**State, 2026-12-30.** M22 is met. M23 has its engine, tested live, and waits for WS-66's views. M24 is met but for the
rows of WS-66: their evidence is in [parity.md](../product/parity.md#contacts-what-is-missing). All of it ships with the
calendar, as a beta from `main`.

Tried on Nextcloud 36 (dev server), 35.0.4 with every app, and 31.0.14 as it is installed, without Teams, and with Contacts
7.3. What only a person can check: dragging a contact with a real mouse, a QR code with a phone, and VoiceOver by ear.

## Risks

| Risk | Why it is real | What we do |
| --- | --- | --- |
| Renaming a group touches many cards | A group is only a word on each card. 200 members are 200 writes, at 0.23 to 0.33 s each on the dev server | One queued write per card, with progress; [ADR-0154](../decisions/0154-a-contact-group-lives-on-its-cards.md) |
| An edit rewrites properties of other clients | The editor starts to own 13 more | Same rule as today: a line the user did not touch stays byte for byte ([ADR-0075](../decisions/0075-lossless-raw-line-retention.md)), tested per property |
| A move overtakes an edit of the same card | Both are queued | They stay in order; an edit after a move goes to the new address |
| Teams is split between two web apps | From Nextcloud 35 the Teams app has the team pages, and web Contacts hides its own | The routes are the same. Scope is what web Contacts offers, on every version ([ADR-0152](../decisions/0152-contacts-parity-completion-scope.md)) |
| Invitations contact other servers | Accepting one sends the user's name, address and cloud ID to a stranger's server | Said before accepting, as the web does; the token is a secret and is never logged |
| Two plans change the same files | WS-56 and WS-61 add entries to the contact card and team view | Settled: one entry point each |
| What waits in the queue is discarded while a request is out | The server may be doing it that moment | What is being sent cannot be discarded. Every order of two changes and one more, with three ways for the request to end, leaves on the server what the user saw (`ContactDiscardTests`) |
| A file from anybody is imported | 2 MB in one tag took 14 seconds, 1 MB of old vCard text 19 | Read in one pass, and refused when made to cost ([ADR-0290](../decisions/0290-a-contact-file-is-bounded-in-what-it-costs.md)) |
| An app on the server changes a route that is not an API | Invitations, the social setting and related items are the web pages' own routes | A failure keeps the last answer, a 404 hides the feature |

## Open questions

Both questions of the draft are answered: contacts were built after the calendar, and external invitations stayed in.

1. **Shared Talk, calendar and Deck items** stay empty until `related_resources` is fixed. We could ask Talk, Calendar
   and Deck ourselves, with three requests for each card that is opened. Not proposed: the web has the same gap.
