<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0282: Team members are chosen in one search and added together

**Status:** Accepted, extends ADR-0097
**Date:** 2026-12-28
**Decided by:** WS-67, on the answers of Nextcloud 36

## Context

Members were added one at a time, and the kind (user, group, address) was chosen first. The web client has one
search over everything, several choices, and one request.

## Decision

- One field searches users, groups, teams, contacts, addresses and federated users. Without a text it offers
  the people the server recommends. What is chosen stays when the text changes.
- One request adds them all (`members/multi`).
- The server drops names it does not know without saying so. The app compares the members afterwards and says
  who is missing.
- A contact joins by their address, as on the web, not as a Circles "contact".
- Somebody from another server is offered only when the team allows federated members and this server trusts
  the other one. Allowing federation asks first, because it cannot be taken back.
- Somebody who asked to join can take the request back, with the route for leaving. The web client cannot.
- The member list is asked for only when the reader is a member. The server answers others with 403 and counts
  that as an attempt to break in, which makes all its answers to that person slower.

## Consequences

- For a team one can only see, the app shows the name, the owner, the description and the number of members.
- An address that belongs to a user joins as an address.

## Alternatives considered

**One request for each member.** It would say who failed, but the server allows only a few in a minute.
