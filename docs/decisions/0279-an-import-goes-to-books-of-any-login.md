<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0279: An import takes files of any login and any format, and names its new address books

**Status:** Accepted
**Date:** 2026-12-29
**Decided by:** WS-66. Completes [ADR-0156](0156-every-import-format-becomes-vcards-on-this-mac.md)

## Context

ADR-0156 says what an import does. Building it left open how a file is recognised, whose address books a file
from Finder may go to, and what "New address book" means for several files.

## Decision

- **The format is read from the file, not from its name.** The first character tells the three apart. A `.vcf`
  that holds jCard works, and a renamed picture is refused.
- **Every signed-in login's address books are targets**, with the login's name beside them when there are
  several. The menu of a login preselects its own; a file from Finder belongs to nobody.
- **A new address book has a name**, the file's to begin with. Files that give the same name for the same login
  go into one book. The web makes one for each file.
- **What is there already is counted in order**: a contact that comes with an earlier file for the same book
  counts too, and is updated or skipped like the others.
- **Files from Finder open in a window**, not in a sheet over the main one, which may be closed. Several files
  opened at once are one window. The app offers itself for `public.vcard` with the rank `Alternate`, like
  calendar files ([ADR-0222](0222-calendar-files-and-links-are-reviewed-first.md)).

## Consequences

- jCard and xCard files are not offered in Finder: `.json` and `.xml` are far more often something else.
- UTF-16 files of older address books are read.

## Alternatives considered

**A format menu, like the web's.** It asks the user something the file already says.

## Revisit when

macOS has a type for jCard.
