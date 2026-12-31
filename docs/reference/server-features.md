<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Server features

*What calendar and contacts ask of a server, and since when a server has it. The rule is
[ADR-0151](../decisions/0151-server-features-come-from-the-version-and-the-app-list.md). The
mail flags are in [server-flags.md](server-flags.md).*

Versions were read on 2026-12-24 from the tags of
[nextcloud/server](https://github.com/nextcloud/server/releases) and
[nextcloud/calendar](https://github.com/nextcloud/calendar/releases): every major from 25.0.0
to 35.0.0, and the newest patch releases 32.0.15, 33.0.12, 34.0.7 and 35.0.4.

## Used without a check

Part of the server in every release from 25 on, which is older than any server a current Mail
app runs on (Mail 5.7 already needs Nextcloud 32). No app is needed.

| Feature | Read in |
| --- | --- |
| Discovery, `sync-collection`, multiget, queries, PUT, DELETE, calendar create and edit | Plain CalDAV |
| Scheduling, free/busy, reading the default calendar for invitations | Plain CalDAV; `schedule-default-calendar-URL` |
| Sharing with users, groups and teams | `principals/circles` in the sharing backend. Teams also need the app, below |
| Moving an event between calendars | `Calendar::moveInto` |
| Trash bin | `nc-calendar-trashbin` |
| Subscriptions kept by the server, synced like calendars | `X-NC-CalDAV-Webcal-Caching`; `CachedSubscription::getChanges` |
| Publishing a calendar | `oc-calendar-publishing` |
| Birthday calendar switch | `nc-enable-birthday-calendar` |
| Rooms and resources | `principals/calendar-rooms`. Hidden while the server lists none |

## Needs a minimum server version

| Feature | Since | Read in | Without it |
| --- | --- | --- | --- |
| A person's absence | 28.0.0 | `out_of_office` routes. From 31 the `dav.absence-supported` capability is there exactly when it is switched on, so from 31 it is required (read in v30.0.0 and v31.0.0) | No "is away" line |
| Choosing the calendar for invitations | 29.0.0 | `CustomPropertiesBackend` takes `schedule-default-calendar-URL` on the principal; absent in 28.0.14 (read 2026-12-27) | The choice is not shown |
| Sharing with people on other servers | 32.0.0 | `CalendarFederationConfig`, `RemoteUserPrincipalBackend` | They are not suggested |
| Default reminders per calendar | 34.0.0 | Stored by `CalDavBackend` | The app's own default is used |
| Invitation forwarding switch | 34.0.0 | `TipBroker` | No switch |
| Delegation | 34.0.0 | The groups are older, but delegates' rights on the owner's calendars were completed in 34, and the web client starts there too | No delegation section |
| Muting a calendar's reminders | **36, not released yet** | Stored by `CalDavBackend` on `master` only | No mute |
| Dates before 1970 and after 2037 | **36, not released yet** | The web client's limit, `davRestrictions.js` | The date picker stops there |

Read the two rows for 36 again when 36.0.0 is published.

## Needs an app

| Feature | Check | Without it |
| --- | --- | --- |
| Appointments | `calendar` in the user's app list. In the app since 3.0.0 | No appointments section |
| Meeting proposals | `calendar` in the app list. In the app since 6.0.0, which needs Nextcloud 32, so nothing older is asked. Older app versions answer 404 to the first list request, which hides the section | No proposals section |
| Links to one event (`/apps/calendar/object/{uid}`) | `calendar` in the app list. In the app since 6.4.0 (`ObjectController`), which needs Nextcloud 32, so nothing older is asked | No "Copy Link" in the event editor |
| The page of a public link, and embedding it | `calendar` in the app list. The feed itself is the server's | Only the subscription link |
| Saving view settings, sending a public link by email | `calendar` in the app list. Settings differ by app version: default reminders came by 6.4.0, `showDeclined` and `showCompletedTasks` after 6.6.0. An unknown one is answered 400 and stays on this Mac | Settings stay on this Mac; "Copy link" and our own composer |
| Talk conversations | Capability `spreed`, and its `config.conversations.can-create` for a new one | No Talk button |
| Teams as attendees and sharees | Capability `circles` | Teams are not suggested |
| "Open in Tasks" and "Open in Deck" | `tasks`, `deck` in the app list | Tasks still show, without the link |

The table in code is `ServerFeature` in `NCMailCore/Models/Calendar`. Its raw values are stored,
so a case is never renamed. The app list is `GET /ocs/v2.php/core/navigation/apps`, which holds
only apps with a page of their own: Teams and Talk are recognised by their capability.

## Contacts

Read on 2026-12-24 from the same server tags (25.0.0, 28.0.0, 31.0.0 to 35.0.4), the tags of
[nextcloud/circles](https://github.com/nextcloud/circles/releases) from 33.0.0 and of
[nextcloud/contacts](https://github.com/nextcloud/contacts/releases). Contacts themselves are
plain CardDAV and need no app.

| Feature | Since or check | Read in | Without it |
| --- | --- | --- | --- |
| Moving a contact between address books | In 28.0.0, not in 25.0.0; older than any server we support | `AddressBook::moveInto` | — |
| Excluding a contact from the birthday calendar | In 28.0.0, not in 25.0.0; same | `BirthdayService` | — |
| Listing and ending address book shares, and leaving one | In 25.0.0, and in every tag read since | `DAV/Sharing/Plugin`, `AddressBook::delete` | — |
| Refusing a second card with the same UID when one is moved | 32.0.13, 33.0.7, 34.0.2, 35.0.0. Not in 31.0.14. Before, the book ends up with both | `CardDavBackend::moveCard` | The app does not queue a move the mirror knows to be one |
| Team resources | 29.0.0, and capability `circles` | `TeamsApiController` | No resources section |
| Team picture | 34.0.0, and capability `circles` | Circles `uploadAvatar` | The team icon, as today |
| Social picture setting | `contacts` in the app list | `social_api#get_user_config`, in every tag read from 5.0.0 | No switch |
| External invitations | `contacts` in the app list, from 8.9.0 (not in 8.8.0), and switched on: the list answers 403 `ocm_invites_disabled` otherwise, and before 8.9.0 the app's web page with 200 | `FederatedInvitesController` | Nothing shows |
| Talk conversations, calendars and Deck boards shared with a user | The `related_resources` app, which is in no list: its route answers 404 without it ([ADR-0280](../decisions/0280-an-app-without-an-entry-is-found-by-its-route.md)). In 31.0.14 and 35.0.4 it is there and answers with nothing ([server finding 60](../feedback/server-findings.md)) | Web Contacts' panels | Files only |
| Collective for a team | `collectives` in the app list | `apps/collectives` | "Collective…" is not offered |
| Calendar for a team | `calendar` in the app list, as on the web | `principals/circles` | "Calendar…" is not offered |
| Local team | Capability `circles.status.globalScale` | Circles `ConfigService` | No "Local team" switch |
| Server-side import | 33.0.12 and 34.0.5, not in 34.0.4. **Not used** ([ADR-0156](../decisions/0156-every-import-format-becomes-vcards-on-this-mac.md)) | `ContactsImportController` | — |

### What the server does to a card

Measured on 2026-12-28 on 36 (sabre/vobject 4.6.1). A card is stored as it was sent. It is given
out in 3.0 unless the request says otherwise, and a 4.0 card is converted for that, on every read.
A 3.0 card comes back byte for byte.

| In the 4.0 card | In the 3.0 answer |
| --- | --- |
| `BDAY:--0214`, `DEATHDATE:--0301` | `BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14`, `DEATHDATE` the same way |
| `ANNIVERSARY:20100621` | `X-ANNIVERSARY;VALUE=DATE-AND-OR-TIME:…` and `ITEM1.X-ABDATE` with `ITEM1.X-ABLABEL:_$!<Anniversary>!$_`; no `ANNIVERSARY` |
| `PREF=1` | `TYPE=PREF`; any other number is dropped |
| `nextcloud1.X-ABLABEL:…` | `NEXTCLOUD1.X-ABLABEL:…`, and moved up in the card |
| `PHOTO:data:image/gif;base64,…` | `PHOTO;ENCODING=b;TYPE=GIF:…` |
| `KIND:individual`; `KIND:group`; `MEMBER` | Gone; `X-ADDRESSBOOKSERVER-KIND`; `X-ADDRESSBOOKSERVER-MEMBER` (read in source) |
| `URL:https://…?b=c,d` | `URL;VALUE=URI:https://…?b=c\,d` |
| `N:Forty;Ada;Mary,Jane;;` | `N:Forty;Ada;Mary\,Jane;;`: two names become one |
| `GEO:geo:52.52,13.405` | The same, so a 3.0 card can hold a 4.0 location |
| The other properties of web Contacts | The same |

`PRODID` is added. `GET` with `Accept: text/vcard; version=4.0` or `application/vcard+json` gives
4.0 or jCard; there, `GEO` is one property with two values. The server has no xCard route.

## Adding a row

1. Is it plain CalDAV in every release from 25 on? Use it, and list it in the first table.
2. Otherwise find the first **published release tag** whose code implements it, not only names
   it. Check patch releases too, for backports.
3. If it belongs to an app, add an app check instead.
4. Test it both ways: shown on a server that has it, hidden on one that does not.
