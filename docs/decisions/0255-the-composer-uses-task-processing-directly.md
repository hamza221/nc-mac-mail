<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0255: The composer's writing tools call TaskProcessing directly

**Status:** Accepted — extends 0067
**Date:** 2026-12-28
**Decided by:** issue #55; server behaviour measured on Nextcloud 36 with `integration_openai` 6.0

## Context

The composer gets AI writing tools (proofread, rewrite, change tone, simplify) and "compose
from a prompt". Mail has no route for any of them. The server's TaskProcessing API, which the
Assistant app uses, has a task type for each, and any signed-in user may call it. A task is
asynchronous: it can take a second, or minutes when the server's cron job picks it up (77 s
was measured).

The text is an unsent message. It must go nowhere the user did not ask for, and it must not
stay anywhere longer than needed.

## Decision

**The app calls `/ocs/v2.php/taskprocessing` itself.** Thread summaries, smart replies and
translation keep their Mail and core routes.

**A task is a row.** `WritingTaskRunner`, one per login, sends the text, polls, and writes the
state and result to `writingTask`. The composer observes the row. The row keeps the server's
task id, so a relaunch or a reconnect goes on with it.

**The text is sent once.** Before the request the row says `unconfirmed`. When the answer is
lost, the task is looked up by its random `customId` instead of being sent again.

**The server's copy is deleted** as soon as the result is stored, or the user cancels, closes,
sends or discards the message. A deletion that fails is repeated at the next start or
reconnect. The local row is emptied at once and removed after that. Signing out removes the
row, and then only the server's own clean-up is left, which deletes tasks after a week.

**Only what the server offers is shown.** `GET /tasktypes` is cached as a `serverResult` row.

| Action | Task type | Else |
| --- | --- | --- |
| Proofread | `core:text2text:improve` (Nextcloud 35) with an instruction to correct only | `core:text2text:proofread` |
| Rewrite | `core:text2text:reformulation` | hidden |
| Change tone | `core:text2text:changetone`, with the tones the server lists | hidden |
| Simplify | `core:text2text:simplification` | the tone `simpler` of `changetone`, if listed |
| Compose from a prompt | `core:text2text` | hidden |

`core:text2text:proofread` answers a **list of corrections**, not a corrected text. Replacing
the draft with it would destroy the draft, so its result is shown without Replace.

**What is sent** is the selection, or what the user wrote in the editor when nothing is
selected. The signature and the quoted message are kept outside the editor (ADR-0089) and are
not sent, unless the user moved the quote into it with "Edit quoted text". A prompt is sent
without the draft, the recipients or the quoted message.

**A result is characters.** It is inserted as plain text, not read as HTML or Markdown, opens
no trigger and makes no link. It takes the paragraph kinds of the text it replaces. It
replaces that text only if it is still there unchanged. The insertion is one undo step.

**The message is marked as AI generated** when a result is used, except after Proofread. The
user can turn the mark off, as before. Undoing the insertion does not.

**An encrypted message has no writing tools.** Turning encryption on ends a running task.

### The admin's Mail AI setting

It is **not** respected, because the app cannot read it. `mail.llm_processing` is given only to
the web page and to admins ([server-flags.md](../reference/server-flags.md), ADR-0078), and no
route we call refuses when it is off. An admin who turned it off but keeps a text provider for
Assistant will see these tools. They reach nothing the same user cannot reach by pasting the
text into Assistant. An admin who wants no AI on mail text has to turn off the task types,
which hides the tools here. The gap is in
[server-findings.md](../feedback/server-findings.md), finding 60.

### Governance labels

They have no effect here. The restrictions a label can carry are read, download, write,
update, delete and share. None is about AI processing, Mail's own AI features check no label,
and this app does not read labels yet. A forwarded or quoted message, which is where someone
else's label would matter, is not sent.

## Consequences

- No Mail change is needed, and the tools work on every server with a text provider.
- The first text the app sends to something other than Mail, DAV or translation. The security
  document says so.
- Prompts for `improve` and `core:text2text` are ours, in English, asking for the language of
  the text. Their quality depends on the admin's model.
- The server allows 20 tasks per user in two minutes. A refusal is shown and not retried.
- Replacing loses inline formatting, links and images in the replaced text. The panel says so
  when there are any.

## Alternatives considered

**New Mail routes.** They could respect the admin's setting, but would need a Mail release and
would leave every older server without the tools.

**Run them through `ServerResultFetcher`.** Its rows are caches that a view may ask for again.
This is a paid, private, one-time request with a server object to clean up.

**A sheet instead of a panel.** It would block the message for as long as the server takes.

**Read the admin's setting from the web page.** Rejected in ADR-0078.

**Send the quoted message with a prompt.** Better replies, but it would send someone else's
text without the user having chosen that.

## Revisit when

Mail exposes its AI setting to users, governance gains a restriction on AI processing, or the
app starts to read sensitivity labels.
