<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0150: Stable versions come from `prod`, betas from `main`

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** the maintainer; the build-number rule follows from Sparkle's comparison

## Context

1.0.0 is out, and v3 work is about to land on `main`. Until now every release came from
`main`, so a small fix for production would have shipped with whatever was half done there.

Two facts limit how the branches can work ([ADR-0108](0108-in-app-updates-use-sparkle-outside-ncmailnet.md)).
Installed apps read the update feed from `appcast.xml` on `main`, and that path cannot change.
And Sparkle compares build numbers, never version names, while offering stable releases to
beta testers too.

## Decision

- `main` is the beta branch, `prod` the production branch. `Scripts/release.sh` takes the
  branch from the version: a pre-release suffix means `main`, anything else means `prod`.
- The feed stays on `main` for both. The script edits it in a temporary worktree of
  `origin/main`; `appcast.xml` on `prod` is never read or written.
- **The newer version must have the higher build**, against every item in the feed
  (`Scripts/check-release-order.py`). A fix from `prod` takes a dotted build between two
  existing ones: `4 < 4.1 < 5`, which Sparkle compares part by part.
- CI runs on pushes to both branches. The website is still published from `main`.

## Consequences

- Production can be fixed while `main` is unstable.
- Beta testers are never moved down to an older version. With the previous rule, "above every
  build in the feed", a 1.0.1 fix would have replaced their 1.1.0 beta, on a database that
  beta may already have migrated.
- A fix has to be merged back into `main` by hand, or the next beta loses it.
- A beta tester does not receive a production fix until the next beta.

## Alternatives considered

**One branch, with fixes on release tags.** Each fix would need its own branch anyway, and
none of them would have CI.

**A feed on each branch.** 1.0.0 is installed with the `main` address in it.

**Hide stable releases from beta testers.** They would miss 1.1.0 final after testing it.

## Revisit when

Releases move to CI, or production needs fixes for more than one older version.
