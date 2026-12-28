<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0110: `make dev` signs a Debug build into the local dev server

**Status:** Accepted
**Date:** 2026-12-18
**Decided by:** developer tooling, against `http://nextcloud.local` (nextcloud-docker-dev)

## Context

Every rebuild of a development copy either went through Login Flow v2 in the browser or read
a Keychain item whose ACL no longer matched the ad-hoc signature, which asks for consent on
each build (ADR-0054). Trying a change against the local server cost a sign-in every time.
The live test suites already took the server through `NCMAIL_LIVE_*`, but each run needed the
same nine variables typed out.

## Decision

`make dev` builds Debug with three build settings, `NCMAIL_DEV_SERVER`, `NCMAIL_DEV_USER` and
`NCMAIL_DEV_PASSWORD` (default `http://nextcloud.local`, `admin`, `admin`), which
`NextcloudMail/System/Info.plist` bakes into the bundle. `DevAccount` reads them in `#if DEBUG`
only. Such a build runs that one account, never reads or writes the Keychain, and opens
`mirror-dev.sqlite` instead of `mirror.sqlite`: the bundle identifier is the release one, so
sharing either would mix the dev server into an installed copy's mail. `make test-live` and
`make test-app-live` point every live suite at the same server.

Build settings rather than launch environment variables, because `open` and a Finder or Dock
relaunch drop the environment; the setting survives every relaunch of that build.

## Consequences

- The dev password sits in the Debug bundle's `Info.plist`. It is the throwaway login of a
  local container; a Release build has the keys empty and never reads them.
- Signing the dev account out in Settings lasts until the next launch of that build.
- A dev build still shares `UserDefaults` (cached theme, window frames) and the app group
  (widget snapshot) with an installed copy; only the mirror and accounts are separate.
