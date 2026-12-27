<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0213: One event is open in the editor, whatever happens to the view that shows it

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** WS-53

## Context

The editor is asked for by the grid, the agenda, messages, contacts and links, and shown as a popover,
in a panel or as a sheet. Popovers close by themselves, panels are toggled and windows closed. The web
client saves when one clicks beside the popover.

## Decision

- `EventEditorCenter` holds the one open event. A view only draws it, so closing the panel or turning to
  mail loses nothing, and "More Details" shows the same edits in a sheet.
- Where it opens: on the event when it was clicked; in the full calendar in front, on a dashed new event;
  otherwise in the agenda panel, in the place of the month and above that day.
- Everything that would end it asks first when there are changes: Escape, a click elsewhere, Cancel,
  another event, quitting. A click elsewhere never saves, because saving can send email.
- Changes in a calendar window that is closed come up in the main window.
- Questions are part of the editor, above its buttons. There are no dialogs: a popover that puts up a
  dialog loses its place, and in the panel a dialog would block mail.
- An existing event opens for reading. A new one is open for typing.
- "Always Open All Details" is kept on this Mac, in `meta`. Settings has it as
  "Simple event editor", and it is sent to the server (ADR-0146).

## Consequences

- Two events cannot be edited side by side. The web client cannot either.
- A caller needs one line, `shell.editor?.edit(…)`, and does not care what is on screen.
- A popover with unsaved changes stays open until the question is answered.

## Alternatives considered

**An editor per view.** Each would need its own rule for unsaved changes, and "More Details" would have
to hand them over.

**Saving on a click elsewhere, as on the web.** An invitation to twenty people sent by a stray click.

**A window for all details.** It would outlive its calendar, and the composer shows how much state that
takes.

## Revisit when

Somebody needs two events open to compare them.
