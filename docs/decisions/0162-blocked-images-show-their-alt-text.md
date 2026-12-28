<!--
SPDX-FileCopyrightText: Hamza Mahjoubi
SPDX-License-Identifier: AGPL-3.0-or-later
-->

# ADR-0162: A blocked image shows its alt text

**Status:** Accepted
**Date:** 2026-12-24
**Decided by:** issue #47

## Context

The server hides a blocked image with `display:none!important`, and its `alt` with it. An
image-only link then has no name, and a described picture says nothing until remote content is
loaded.

## Decision

- `MessageHTMLRewriter` writes the `alt` after the blocked image, escaped, in a `<span>` without
  a URL. Nothing is requested.
- An empty or missing `alt`, the file name HTMLPurifier fills in, an author-hidden image and
  anything under 5 px stay silent.
- The span carries the image's classes, so a stylesheet that hides the picture by class hides
  the words.
- The words count as link text. An image that reads "paypal.com" and links elsewhere is asked
  about like any other mismatch ([ADR-0106](0106-link-disagreement-is-recorded-per-anchor.md)).

## Consequences

A picture hidden by a selector that names its tag or id still shows its words.
