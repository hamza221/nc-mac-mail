#!/usr/bin/env bash
# SPDX-FileCopyrightText: Hamza Mahjoubi
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Record real server responses as test fixtures, scrubbed.
#
# Fixtures are recorded, never hand-written: a fixture someone typed tests that
# the decoder matches that person's idea of the payload, which is the thing most
# likely to be wrong. See docs/delivery/testing-strategy.md.
#
#   Scripts/record-fixtures.sh https://cloud.example.com alice 'app-password' [--scrub-content]
#
# Writes to Packages/NCMailTestSupport/Sources/NCMailFixtures/Resources/Fixtures/, the
# dependency-free target every package's tests can reach through Bundle.module (ADR-0026).
# Addresses, tokens, hmacs and hostnames are replaced before anything is written. Subjects
# and preview text are KEPT — they are what makes a decoding test real — unless
# --scrub-content is passed.
#
# NOT READ-ONLY: mutating routes are recorded against scratch objects the run creates
# and deletes, and three messages are sent to the account's own address (ADR-0080).
# Point it at a dedicated test account, never a production one.

set -euo pipefail

if [ $# -lt 3 ]; then
    echo "usage: $0 <server-url> <login-name> <app-password> [--scrub-content]" >&2
    exit 64
fi

SERVER="${1%/}"
LOGIN="$2"
PASSWORD="$3"
SCRUB_CONTENT="${4:-}"

API="$SERVER/index.php/apps/mail/api"
OUT="$(cd "$(dirname "$0")/.." && pwd)/Packages/NCMailTestSupport/Sources/NCMailFixtures/Resources/Fixtures"
mkdir -p "$OUT"

command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 69; }

# The account's real identity, derived up front so every scrub pass below can
# rewrite it wherever it appears — not just in the fields the v1 scrubber knew
# about (an MX lookup answers bare hostnames, a DAV ORGANIZER line carries the
# profile address). Never written anywhere except through a scrub.
REAL_ACCOUNT="$(curl -s -u "$LOGIN:$PASSWORD" -H 'OCS-APIRequest: true' -H 'Accept: application/json' "$API/accounts")"
SELF_EMAIL="$(printf '%s' "$REAL_ACCOUNT" | jq -r '.[0].emailAddress // empty' 2>/dev/null || true)"
IMAP_HOST="$(printf '%s' "$REAL_ACCOUNT" | jq -r '.[0].imapHost // empty' 2>/dev/null || true)"
MAIL_DOMAIN="${SELF_EMAIL#*@}"
IMAP_DOMAIN="$(printf '%s' "$IMAP_HOST" | awk -F. 'NF >= 2 {print $(NF-1)"."$NF}')"

# Rewrites ONLY the operator's real identity: server host, mail/IMAP domains,
# the DAV login path segment. The targeted pass shared by every fixture kind —
# it deliberately leaves synthetic *.example addresses alone, because the DAV
# content fixtures depend on their variety (three distinct EMAILs on one card).
scrub_identity() {
    local host args
    host="$(printf '%s' "$SERVER" | sed -E 's#^https?://##; s#/.*##')"
    args=(-E
        -e "s#$host#cloud.example.com#g"
        -e "s#/(addressbooks/users|calendars|files|principals/users)/$LOGIN([/<])#/\1/user\2#g"
        -e "s#>(principal:)?principals/users/$LOGIN<#>\1principals/users/user<#g")
    [ -n "$MAIL_DOMAIN" ] && args+=(
        -e "s#[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+\.)?$MAIL_DOMAIN#user@example.com#g"
        -e "s#([A-Za-z0-9-]+\.)*$MAIL_DOMAIN#example.com#g")
    [ -n "$IMAP_DOMAIN" ] && args+=(
        -e "s#([A-Za-z0-9-]+\.)*$IMAP_DOMAIN#mail.example.com#g")
    sed "${args[@]}"
}

scrub() {
    scrub_identity | sed -E \
        -e 's#"(appPassword|token|hmac|requesttoken|password_single|invitationCode)":[[:space:]]*"[^"]*"#"\1":"REDACTED"#g' \
        -e 's#(hmac=)[A-Za-z0-9%+/=_-]+#\1REDACTED#g' \
        -e 's#https?://[^/"]*:[^@"]*@#https://REDACTED@#g' \
        -e 's#[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}#user@example.com#g' \
        -e 's#[A-Za-z0-9._+-]+%40[A-Za-z0-9.-]+\.[A-Za-z]{2,}#user%40example.com#g' \
        -e 's#"(imapHost|smtpHost)":[[:space:]]*"[^"]*"#"\1":"mail.example.com"#g' \
        -e 's#/var/www/html/#/srv/nextcloud/#g'
}

# A server in debug mode appends the PHP stack to every JSON error body
# (`data.trace`, plus `file`/`line` beside it, nested again under `previous`).
# The client decodes `status`, `message`, `type` and `code`; the stack is
# server layout, not payload. Dropped wherever a `trace` key appears. The HTML
# error pages keep their trace text, with the install root rewritten by scrub().
scrub_debug() {
    jq 'walk(if type == "object" and has("trace") then del(.trace, .file, .line) else . end)'
}

# Per-recipient tracking tokens. A marketing mail's links carry an opaque id
# that identifies the recipient to the sender's click tracker. The URL shape is
# what a WebView test needs; the token is not. Structure kept, token replaced.
scrub_tracking() {
    python3 -c '
import re, sys
# 24+ url-safe characters containing at least one digit. The digit requirement
# is what keeps CSS keywords such as -webkit-text-size-adjust intact, and the
# lookbehind keeps a match from starting right after a backslash — otherwise a
# JSON "\t" escape followed by a folded DKIM value loses its "t" and the
# fixture stops being JSON at all.
sys.stdout.write(re.sub(r"(?<!\\)(?=[A-Za-z0-9_-]*[0-9])[A-Za-z0-9_-]{24,}", "TRACKINGID", sys.stdin.read()))
'
}

scrub_content() {
    if [ "$SCRUB_CONTENT" = "--scrub-content" ]; then
        # Everything a human wrote or was named in. Addresses are handled by
        # scrub(); these are the fields that carry a person's NAME rather than
        # their address -- display labels, attachment filenames (a CV filename
        # is as identifying as an address), and the body text itself. The
        # shapes all survive: a label is still a string, an attachment still
        # has a fileName with its real extension — and a null stays null,
        # because "the field can be null" is part of what a decode test tests.
        jq '(.. | objects | select(.subject? | type == "string") | .subject) |= "Subject redacted"
            | (.. | objects | select(.previewText? | type == "string") | .previewText) |= "Preview redacted"
            | (.. | objects | select(.summary? | type == "string") | .summary) |= "Summary redacted"
            | (.. | objects | select(.label? | type == "string") | .label) |= "Name redacted"
            | (.. | objects | select(.body? | type == "string") | .body) |= "Body redacted"
            | (.. | objects | select(.fileName? | type == "string") | .fileName) |=
                (if test("\\.") then "attachment." + (split(".") | last) else "attachment" end)'
    else
        cat
    fi
}

# The unscrubbed bytes of the most recent fetch/post/req/post_multipart
# response. Lifecycle steps read ids (and the one vCard UID) from here, never
# from the written fixture — scrub_tracking happily rewrites a long sabre UID.
LAST_RAW="$(mktemp)"
fetch() {
    # $1 output file, $2 url, $3 optional "raw" for non-JSON text, "bin" for binary
    local out="$OUT/$1" url="$2" mode="${3:-json}" tmp
    tmp="$(mktemp)"
    local status
    status="$(curl -sS -o "$tmp" -w '%{http_code}' \
        -u "$LOGIN:$PASSWORD" \
        -H 'OCS-APIRequest: true' \
        -H 'Accept: application/json' \
        -H 'User-Agent: Nextcloud Mail (macOS)/fixtures' \
        "$url" || true)"

    cp "$tmp" "$LAST_RAW"
    if [ "$mode" = "json" ] && jq -e . >/dev/null 2>&1 < "$tmp"; then
        jq '.' < "$tmp" | scrub_debug | scrub_content | scrub | scrub_tracking > "$out"
    elif [ "$mode" = "bin" ]; then
        # sed would mangle NUL bytes; a zip or image is committed verbatim. Nothing textual
        # survives uncompressed in these, which is why "bin" is reserved for true binaries.
        cat "$tmp" > "$out"
    else
        scrub < "$tmp" | scrub_tracking > "$out"
    fi
    printf '  %-38s HTTP %s  %s\n' "$1" "$status" "$(wc -c < "$out" | tr -d ' ') bytes"
    rm -f "$tmp"
}

post() {
    # $1 output file, $2 url, $3 json body
    local out="$OUT/$1" tmp status
    tmp="$(mktemp)"
    status="$(curl -sS -o "$tmp" -w '%{http_code}' -X POST \
        -u "$LOGIN:$PASSWORD" \
        -H 'OCS-APIRequest: true' \
        -H 'Accept: application/json' \
        -H 'Content-Type: application/json' \
        -H 'User-Agent: Nextcloud Mail (macOS)/fixtures' \
        -d "$3" "$2" || true)"
    cp "$tmp" "$LAST_RAW"
    if jq -e . >/dev/null 2>&1 < "$tmp"; then
        jq '.' < "$tmp" | scrub_debug | scrub_content | scrub | scrub_tracking > "$out"
    else
        scrub < "$tmp" | scrub_tracking > "$out"
    fi
    printf '  %-38s HTTP %s  %s\n' "$1" "$status" "$(wc -c < "$out" | tr -d ' ') bytes"
    rm -f "$tmp"
}

# Internal fetch for ids and addresses the lifecycle targets below need. Never
# writes a fixture, so it carries the REAL values — nothing from here may reach
# a file except through scrub().
rawget() {
    curl -s -u "$LOGIN:$PASSWORD" \
        -H 'OCS-APIRequest: true' -H 'Accept: application/json' \
        -H 'User-Agent: Nextcloud Mail (macOS)/fixtures' "$1"
}

# Setup/cleanup requests that record nothing: restoring a signature, deleting a
# scratch object a recorded DELETE already covered elsewhere.
quiet() {
    # $1 method, $2 url, $3 optional json body
    if [ -n "${3:-}" ]; then
        curl -sS -o /dev/null -X "$1" -u "$LOGIN:$PASSWORD" \
            -H 'OCS-APIRequest: true' -H 'Accept: application/json' \
            -H 'Content-Type: application/json' -d "$3" "$2" || true
    else
        curl -sS -o /dev/null -X "$1" -u "$LOGIN:$PASSWORD" \
            -H 'OCS-APIRequest: true' -H 'Accept: application/json' "$2" || true
    fi
}

# Like post(), any method. The recorder's mutating targets (PUT/PATCH/DELETE)
# all go through here so every response body passes the same scrub pipeline.
req() {
    # $1 method, $2 output file, $3 url, $4 optional json body
    local method="$1" out="$OUT/$2" url="$3" body="${4:-}" tmp status
    tmp="$(mktemp)"
    local args=(-sS -o "$tmp" -w '%{http_code}' -X "$method" \
        -u "$LOGIN:$PASSWORD" \
        -H 'OCS-APIRequest: true' \
        -H 'Accept: application/json' \
        -H 'User-Agent: Nextcloud Mail (macOS)/fixtures')
    [ -n "$body" ] && args+=(-H 'Content-Type: application/json' -d "$body")
    status="$(curl "${args[@]}" "$url" || true)"
    cp "$tmp" "$LAST_RAW"
    if jq -e . >/dev/null 2>&1 < "$tmp"; then
        jq '.' < "$tmp" | scrub_debug | scrub_content | scrub | scrub_tracking > "$out"
    else
        scrub < "$tmp" | scrub_tracking > "$out"
    fi
    printf '  %-38s HTTP %s  %s\n' "$2" "$status" "$(wc -c < "$out" | tr -d ' ') bytes"
    rm -f "$tmp"
}

# Multipart upload — POST /api/attachments and S/MIME import. Fields arrive as
# curl -F arguments after the url.
post_multipart() {
    # $1 output file, $2 url, $3.. -F arguments
    local out="$OUT/$1" url="$2" tmp status
    shift 2
    tmp="$(mktemp)"
    status="$(curl -sS -o "$tmp" -w '%{http_code}' -X POST \
        -u "$LOGIN:$PASSWORD" \
        -H 'OCS-APIRequest: true' \
        -H 'Accept: application/json' \
        -H 'User-Agent: Nextcloud Mail (macOS)/fixtures' \
        "$@" "$url" || true)"
    cp "$tmp" "$LAST_RAW"
    if jq -e . >/dev/null 2>&1 < "$tmp"; then
        jq '.' < "$tmp" | scrub_debug | scrub_content | scrub | scrub_tracking > "$out"
    else
        scrub < "$tmp" | scrub_tracking > "$out"
    fi
    printf '  %-38s HTTP %s  %s\n' "${out##*/}" "$status" "$(wc -c < "$out" | tr -d ' ') bytes"
    rm -f "$tmp"
}

# --- DAV -------------------------------------------------------------------
# CardDAV/CalDAV fixtures all pass through scrub_identity and nothing else: no
# jq, no tracking pass, no blanket address rewrite. WS-17's round-trip tests
# compare the fixture's exact bytes (server line folding included) and depend
# on the variety of the synthetic *.example addresses; only the operator's
# real identity is rewritten, which scrub_identity already does everywhere —
# including an ORGANIZER line sabre derives from the principal's profile.

dav() {
    # $1 output file, $2 method, $3 url, $4 depth ('' omits the header), $5 optional body,
    # $6 optional content type (default XML — pass text/calendar for an invalid-PUT probe)
    local out="$OUT/$1" method="$2" url="$3" depth="${4:-}" body="${5:-}" tmp status
    tmp="$(mktemp)"
    local args=(-sS -o "$tmp" -w '%{http_code}' -X "$method" \
        -u "$LOGIN:$PASSWORD" \
        -H 'User-Agent: Nextcloud Mail (macOS)/fixtures')
    [ -n "$depth" ] && args+=(-H "Depth: $depth")
    [ -n "$body" ] && args+=(-H "Content-Type: ${6:-application/xml; charset=utf-8}" --data-binary "$body")
    status="$(curl "${args[@]}" "$url" || true)"
    scrub_identity < "$tmp" > "$out"
    printf '  %-38s HTTP %s  %s\n' "$1" "$status" "$(wc -c < "$out" | tr -d ' ') bytes"
    rm -f "$tmp"
}

# A request whose fixture is the response HEADERS (the ETag is the payload
# WS-17 decodes) — a PUT answering 201/204, an extended MKCOL or an oc:share
# POST answering with an empty body.
dav_headers() {
    # $1 output file, $2 method, $3 url, $4 optional body, $5 optional content type
    local out="$OUT/$1" method="$2" url="$3" body="${4:-}" tmp status
    tmp="$(mktemp)"
    local args=(-sS -D "$tmp" -o /dev/null -w '%{http_code}' -X "$method" \
        -u "$LOGIN:$PASSWORD" \
        -H 'User-Agent: Nextcloud Mail (macOS)/fixtures')
    [ -n "$body" ] && args+=(-H "Content-Type: ${5:-application/xml; charset=utf-8}" --data-binary "$body")
    status="$(curl "${args[@]}" "$url" || true)"
    # Session cookies (oc_sessionPassphrase, the instance cookie) are live
    # credentials; request ids and debug tokens identify one server log line.
    # None is payload — WS-17 reads the status line and ETag — so all are dropped.
    # X-User-Id is the operator's login, which scrub_identity only rewrites inside paths.
    scrub_identity < "$tmp" | tr -d '\r' | grep -viE '^(set-cookie|x-request-id|x-debug-token|x-user-id):' > "$out" || true
    printf '  %-38s HTTP %s  %s\n' "$1" "$status" "$(wc -c < "$out" | tr -d ' ') bytes"
    rm -f "$tmp"
}

# Internal DAV request — discovery and setup/cleanup, records nothing.
rawdav() {
    # $1 method, $2 url, $3 optional depth, $4 optional body, $5 optional content type
    local args=(-sS -X "$1" -u "$LOGIN:$PASSWORD" -H 'User-Agent: Nextcloud Mail (macOS)/fixtures')
    [ -n "${3:-}" ] && args+=(-H "Depth: $3")
    [ -n "${4:-}" ] && args+=(-H "Content-Type: ${5:-application/xml; charset=utf-8}" --data-binary "$4")
    curl "${args[@]}" "$2" || true
}

urlencode() { jq -rn --arg v "$1" '$v|@uri'; }

# --- Calendar (WS-46) ------------------------------------------------------
# Every calendar call against two scratch calendars, a scratch subscription, one scratch
# appointment configuration and scratch proposals, all deleted at the end. Shares and
# delegation go to the server's own users, email only to the login's own address (ADR-0080).
#
# The server allows ten calendar creations an hour and ten appointment creations per twenty
# minutes for each user. One run spends three and one. On its own, without touching mail:
#
#   NCMAIL_FIXTURES_ONLY=calendar Scripts/record-fixtures.sh http://… user password

cal_dav() {
    # $1 "body" or "headers", $2 output file, $3 method, $4 url, $5 body, $6 content type, $7.. extra headers
    local mode="$1" out="$OUT/$2" name="$2" method="$3" url="$4" body="$5" type="$6" tmp head status
    shift 6
    tmp="$(mktemp)"; head="$(mktemp)"
    local args=(-sS -D "$head" -o "$tmp" -w '%{http_code}' -X "$method" -u "$LOGIN:$PASSWORD" \
        -H 'User-Agent: Nextcloud Mail (macOS)/fixtures')
    [ -n "$body" ] && args+=(-H "Content-Type: $type" --data-binary "$body")
    while [ $# -gt 0 ]; do args+=(-H "$1"); shift; done
    status="$(curl "${args[@]}" "$url" || true)"
    cp "$tmp" "$LAST_RAW"
    if [ "$mode" = headers ]; then
        scrub_identity < "$head" | tr -d '\r' | grep -viE '^(set-cookie|x-request-id|x-debug-token|x-user-id|server-timing):' > "$out" || true
    else
        scrub_identity < "$tmp" > "$out"
    fi
    printf '  %-44s HTTP %s  %s\n' "$name" "$status" "$(wc -c < "$out" | tr -d ' ') bytes"
    rm -f "$tmp" "$head"
}

record_calendar() {
    local stamp dav home a b sub xml ics webcal gone props principal self second third
    # Six digits keep a calendar's name under the 24 characters scrub_tracking replaces.
    stamp="$(($(date +%s) % 1000000))"
    dav="$SERVER/remote.php/dav"
    home="$dav/calendars/$LOGIN"
    principal="$dav/principals/users/$LOGIN"
    a="$home/ncmail-ws46-a-$stamp"
    b="$home/ncmail-ws46-b-$stamp"
    sub="$home/ncmail-ws46-sub-$stamp"
    xml='application/xml; charset=utf-8'
    ics='text/calendar; charset=utf-8'
    webcal='X-NC-CalDAV-Webcal-Caching: On'
    gone='X-NC-CalDAV-No-Trashbin: 1'
    local ns='xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.com/ns" xmlns:ic="http://apple.com/ns/ical/" xmlns:s="http://sabredav.org/ns"'
    # The login's own address and two other accounts of this server.
    self="$(rawdav PROPFIND "$principal/" 0 "<d:propfind $ns><d:prop><s:email-address/></d:prop></d:propfind>" | sed -n 's#.*<s:email-address>\([^<]*\)<.*#\1#p')"
    second="$(rawget "$SERVER/ocs/v2.php/cloud/users" | jq -r --arg me "$LOGIN" '[.ocs.data.users[]? | select(. != $me)][0] // empty')"
    third="$(rawget "$SERVER/ocs/v2.php/cloud/users" | jq -r --arg me "$LOGIN" '[.ocs.data.users[]? | select(. != $me)][1] // empty')"
    [ -n "$self" ] && [ -n "$second" ] && [ -n "$third" ] || { echo "calendar: needs an address and two other users" >&2; return 1; }

    # Whatever happens below, nothing scratch stays behind.
    calendar_cleanup() {
        local url
        for url in "$a" "$b" "$sub"; do
            curl -sS -o /dev/null -X DELETE -u "$LOGIN:$PASSWORD" -H "$gone" -H "$webcal" "$url/" || true
        done
    }
    trap calendar_cleanup EXIT

    ws46_event() {
        # $1 uid
        printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//WS46//EN\r\nBEGIN:VEVENT\r\nUID:%s\r\nDTSTAMP:20261224T100000Z\r\nDTSTART:20270114T090000Z\r\nDTEND:20270114T100000Z\r\nSUMMARY:WS46 fixture event\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n' "$1"
    }
    local create='<d:mkcol '"$ns"'><d:set><d:prop><d:resourcetype><d:collection/><cal:calendar/></d:resourcetype><d:displayname>WS46 %s</d:displayname><ic:calendar-color>#0082c9</ic:calendar-color><oc:calendar-enabled>1</oc:calendar-enabled><cal:supported-calendar-component-set><cal:comp name="VEVENT"/><cal:comp name="VTODO"/></cal:supported-calendar-component-set></d:prop></d:set></d:mkcol>'

    echo "-- Calendar: collections"
    # shellcheck disable=SC2059
    cal_dav headers dav-calendar-create-ws46.txt MKCOL "$a/" "$(printf "$create" A)" "$xml"
    # shellcheck disable=SC2059
    rawdav MKCOL "$b/" '' "$(printf "$create" B)" >/dev/null
    cal_dav headers dav-calendar-subscribe-ws46.txt MKCOL "$sub/" '<d:mkcol '"$ns"'><d:set><d:prop><d:resourcetype><d:collection/><cs:subscribed/></d:resourcetype><d:displayname>WS46 Subscription</d:displayname><ic:calendar-color>#dd2200</ic:calendar-color><oc:calendar-enabled>1</oc:calendar-enabled><cs:source><d:href>https://holidays.example.org/ws46.ics</d:href></cs:source></d:prop></d:set></d:mkcol>' "$xml"

    echo "-- Calendar: objects"
    cal_dav headers dav-object-create-ws46.txt PUT "$a/one.ics" "$(ws46_event "ws46-one-$stamp")" "$ics" 'If-None-Match: *'
    cal_dav body dav-error-object-exists-ws46.xml PUT "$a/one.ics" "$(ws46_event "ws46-one-$stamp")" "$ics" 'If-None-Match: *'
    cal_dav headers dav-object-move-ws46.txt MOVE "$a/one.ics" '' '' "Destination: $b/one.ics" 'Overwrite: F'

    echo "-- Calendar: trash bin"
    rawdav PUT "$a/two.ics" '' "$(ws46_event "ws46-two-$stamp")" "$ics" >/dev/null
    rawdav DELETE "$a/two.ics" >/dev/null
    local query='<cal:calendar-query '"$ns"'><d:prop><d:getetag/><cal:calendar-data/><nc:calendar-uri/><nc:source-calendar-uri/><nc:calendar-owner-principal-uri/><nc:deleted-at/><nc:delegator/></d:prop><cal:filter><cal:comp-filter name="VCALENDAR"/></cal:filter></cal:calendar-query>'
    cal_dav body dav-trash-objects-ws46.xml REPORT "$home/trashbin/objects/" "$query" "$xml" 'Depth: 1'
    local trashed
    trashed="$(python3 -c '
import sys, xml.etree.ElementTree as E
for r in E.parse(sys.argv[1]).getroot():
    if sys.argv[2] in E.tostring(r, encoding="unicode"): print(r.findtext("{DAV:}href"))
' "$LAST_RAW" "ws46-two-$stamp" | head -1)"
    if [ -n "$trashed" ]; then
        cal_dav headers dav-trash-restore-ws46.txt MOVE "$SERVER$trashed" '' '' "Destination: $home/trashbin/restore/file" 'Overwrite: F'
        rawdav DELETE "$a/two.ics" >/dev/null
        cal_dav headers dav-trash-delete-ws46.txt DELETE "$SERVER$trashed" '' ''
    fi

    echo "-- Calendar: home, with every property set on one calendar"
    local tz='BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//WS46//EN
BEGIN:VTIMEZONE
TZID:Europe/Berlin
BEGIN:STANDARD
DTSTART:19701025T030000
TZOFFSETFROM:+0200
TZOFFSETTO:+0100
END:STANDARD
END:VTIMEZONE
END:VCALENDAR'
    cal_dav body dav-calendar-proppatch-ws46.xml PROPPATCH "$a/" '<d:propertyupdate '"$ns"'><d:set><d:prop><ic:calendar-order>7</ic:calendar-order><oc:calendar-enabled>0</oc:calendar-enabled><cal:schedule-calendar-transp><cal:transparent/></cal:schedule-calendar-transp><cal:calendar-timezone>'"$tz"'</cal:calendar-timezone><nc:default-alarm-part-day>-900</nc:default-alarm-part-day><nc:default-alarm-full-day>32400</nc:default-alarm-full-day><nc:disable-alarm-notifications>1</nc:disable-alarm-notifications></d:prop></d:set></d:propertyupdate>' "$xml"
    cal_dav headers dav-calendar-share-ws46.txt POST "$a/" "<oc:share $ns><oc:set><d:href>principal:principals/users/$second</d:href></oc:set></oc:share>" "$xml"
    rawdav POST "$a/" '' "<oc:share $ns><oc:set><d:href>principal:principals/users/$third</d:href><oc:read-write/></oc:set></oc:share>" >/dev/null
    cal_dav headers dav-calendar-publish-ws46.txt POST "$a/" "<cs:publish-calendar $ns/>" "$xml"
    cal_dav body dav-calendar-publish-url-ws46.xml PROPFIND "$a/" "<d:propfind $ns><d:prop><cs:publish-url/></d:prop></d:propfind>" "$xml" 'Depth: 0'
    local token
    token="$(sed -n 's#.*/public-calendars/\([A-Za-z0-9]*\)<.*#\1#p' "$LAST_RAW")"
    rawdav DELETE "$b/" >/dev/null
    props='<d:resourcetype/><d:displayname/><d:sync-token/><cs:getctag/><d:current-user-privilege-set/><cal:supported-calendar-component-set/><cal:schedule-calendar-transp/><cal:calendar-timezone/><ic:calendar-color/><ic:calendar-order/><oc:calendar-enabled/><oc:read-only/><oc:owner-principal/><oc:invite/><cs:allowed-sharing-modes/><cs:publish-url/><cs:source/><nc:owner-displayname/><nc:default-alarm-part-day/><nc:default-alarm-full-day/><nc:disable-alarm-notifications/><nc:trash-bin-retention-duration/><nc:deleted-at/>'
    cal_dav body dav-calendar-home-ws46.xml PROPFIND "$home/" "<d:propfind $ns><d:prop>$props</d:prop></d:propfind>" "$xml" 'Depth: 1' "$webcal"
    # The same home without the header, where a subscription still knows its source.
    cal_dav body dav-calendar-home-subscriptions-ws46.xml PROPFIND "$home/" "<d:propfind $ns><d:prop><d:resourcetype/><cs:source/><ic:refreshrate/></d:prop></d:propfind>" "$xml" 'Depth: 1' 'X-NC-CalDAV-Webcal-Caching: Off'
    cal_dav headers dav-calendar-restore-ws46.txt MOVE "$b/" '' '' "Destination: $home/trashbin/restore/file" 'Overwrite: F'
    cal_dav headers dav-calendar-delete-permanently-ws46.txt DELETE "$b/" '' '' "$gone"
    # Idempotent: on a login that has the birthday calendar already it only regenerates it.
    cal_dav headers dav-birthday-enable-ws46.txt POST "$home/" "<nc:enable-birthday-calendar $ns/>" "$xml"

    echo "-- Calendar: principals and delegation"
    local who='<d:displayname/><d:principal-URL/><cal:calendar-user-type/><cal:calendar-user-address-set/><s:email-address/><nc:language/><cal:calendar-home-set/><cal:schedule-inbox-URL/><cal:schedule-outbox-URL/><cal:schedule-default-calendar-URL/><nc:room-type/><nc:room-seating-capacity/><nc:room-building-name/><nc:room-building-address/><nc:room-building-story/><nc:room-building-room-number/><nc:room-features/>'
    cal_dav body dav-principal-ws46.xml PROPFIND "$principal/" "<d:propfind $ns><d:prop>$who</d:prop></d:propfind>" "$xml" 'Depth: 0'
    cal_dav body dav-principal-search-ws46.xml REPORT "$dav/" "<d:principal-property-search $ns test=\"anyof\"><d:property-search><d:prop><d:displayname/><s:email-address/></d:prop><d:match>$second</d:match></d:property-search><d:prop>$who</d:prop><d:apply-to-principal-collection-set/></d:principal-property-search>" "$xml" 'Depth: 0'
    cal_dav body dav-room-search-ws46.xml REPORT "$dav/" "<d:principal-property-search $ns test=\"allof\"><d:property-search><d:prop><nc:room-seating-capacity/></d:prop><d:match>4</d:match></d:property-search><d:prop>$who</d:prop><d:apply-to-principal-collection-set/></d:principal-property-search>" "$xml" 'Depth: 0'
    # Rooms need a room backend. Without one these are an empty answer and an empty collection.
    cal_dav body dav-principal-rooms-ws46.xml PROPFIND "$dav/principals/calendar-rooms/" "<d:propfind $ns><d:prop>$who</d:prop></d:propfind>" "$xml" 'Depth: 1'
    local members='<d:propfind '"$ns"'><d:prop><d:group-member-set/></d:prop></d:propfind>'
    if rawdav PROPFIND "$principal/calendar-proxy-write/" 0 "$members" | grep -q '<d:group-member-set>'; then
        echo "  (delegation skipped, the login already has delegates and the recorder will not replace them)"
    else
        cal_dav body dav-delegates-set-ws46.xml PROPPATCH "$principal/calendar-proxy-write/" "<d:propertyupdate $ns><d:set><d:prop><d:group-member-set><d:href>/remote.php/dav/principals/users/$second/</d:href></d:group-member-set></d:prop></d:set></d:propertyupdate>" "$xml"
        cal_dav body dav-delegates-ws46.xml PROPFIND "$principal/calendar-proxy-write/" "$members" "$xml" 'Depth: 0'
        # Nobody may ask whose delegate someone else is: 403 inside the 207.
        cal_dav body dav-delegators-forbidden-ws46.xml PROPFIND "$dav/principals/users/$second/" "<d:propfind $ns><d:prop><d:group-membership/></d:prop></d:propfind>" "$xml" 'Depth: 0'
        cal_dav body dav-delegates-cleared-ws46.xml PROPPATCH "$principal/calendar-proxy-write/" "<d:propertyupdate $ns><d:set><d:prop><d:group-member-set/></d:prop></d:set></d:propertyupdate>" "$xml"
    fi

    # The other direction needs somebody to delegate to this login, so it needs their password.
    if [ -n "${NCMAIL_FIXTURE_SECOND_PASSWORD:-}" ]; then
        second_group() {
            curl -sS -o /dev/null -X PROPPATCH -u "$second:$NCMAIL_FIXTURE_SECOND_PASSWORD" -H "Content-Type: $xml" \
                "$dav/principals/users/$second/calendar-proxy-write/" \
                --data-binary "<d:propertyupdate $ns><d:set><d:prop><d:group-member-set>$1</d:group-member-set></d:prop></d:set></d:propertyupdate>"
        }
        second_group "<d:href>/remote.php/dav/principals/users/$LOGIN/</d:href>"
        cal_dav body dav-delegators-ws46.xml PROPFIND "$principal/" "<d:propfind $ns><d:prop><d:group-membership/></d:prop></d:propfind>" "$xml" 'Depth: 0'
        second_group ''
    else
        echo "  (delegators skipped, set NCMAIL_FIXTURE_SECOND_PASSWORD to the password of $second)"
    fi

    echo "-- Calendar: free/busy"
    # The scratch calendar was made transparent above, which would hide its event from free/busy.
    rawdav PROPPATCH "$a/" '' "<d:propertyupdate $ns><d:set><d:prop><cal:schedule-calendar-transp><cal:opaque/></cal:schedule-calendar-transp></d:prop></d:set></d:propertyupdate>" >/dev/null
    rawdav PUT "$a/busy.ics" '' "$(ws46_event "ws46-busy-$stamp")" "$ics" >/dev/null
    cal_dav body dav-freebusy-ws46.xml POST "$home/outbox/" "$(printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//WS46//EN\r\nMETHOD:REQUEST\r\nBEGIN:VFREEBUSY\r\nUID:ws46-freebusy\r\nDTSTAMP:20261224T100000Z\r\nDTSTART:20270114T000000Z\r\nDTEND:20270115T000000Z\r\nORGANIZER:mailto:%s\r\nATTENDEE:mailto:%s\r\nATTENDEE:mailto:nobody@unknown.example\r\nEND:VFREEBUSY\r\nEND:VCALENDAR\r\n' "$self" "$self")" "$ics"

    echo "-- Calendar app"
    local app="$SERVER/index.php/apps/calendar/v1" proposal="$SERVER/ocs/v2.php/calendar/proposal" id appointment draft
    fetch server-apps-ws46.json "$SERVER/ocs/v2.php/core/navigation/apps"
    fetch server-capabilities-ws46.json "$SERVER/ocs/v2.php/cloud/capabilities"
    appointment="$(jq -nc --arg uri "$(basename "$a")" '{name:"WS46 appointment",description:"Recorded",location:"Room 1",visibility:"PRIVATE",targetCalendarUri:$uri,calendarFreeBusyUris:["personal"],availability:{timezoneId:"Europe/Berlin",slots:{MO:[{start:1790000000,end:1790028800}],TU:[],WE:[],TH:[],FR:[],SA:[],SU:[]}},start:null,end:null,length:1800,increment:900,preparationDuration:300,followupDuration:0,timeBeforeNextSlot:0,dailyMax:4,futureLimit:5184000,createTalkRoom:false}')"
    post appointment-created-ws46.json "$app/appointment_configs" "$appointment"
    id="$(jq -r '.data.id // empty' < "$LAST_RAW" 2>/dev/null || true)"
    if [ -n "$id" ]; then
        req PUT appointment-updated-ws46.json "$app/appointment_configs/$id" "$(printf '%s' "$appointment" | jq -c '.name = "WS46 renamed" | .location = null | .dailyMax = null')"
        fetch appointments-ws46.json "$app/appointment_configs"
        req PUT appointment-invalid-ws46.json "$app/appointment_configs/$id" "$(printf '%s' "$appointment" | jq -c '.length = 0')"
        req DELETE appointment-deleted-ws46.json "$app/appointment_configs/$id"
    fi
    # firstRun is the one setting whose write changes nothing: the server stores a fixed "no".
    post calendar-setting-saved-ws46.json "$app/config/firstRun" '{"value":"no"}'
    [ -n "$token" ] && post calendar-link-sent-ws46.json "$app/public/sendmail" "{\"recipient\":\"$self\",\"token\":\"$token\"}"
    draft="$(jq -nc --arg to "$self" '{proposal:{"@type":"MeetingProposal",id:null,uuid:null,title:"WS46 proposal",description:"Recorded",location:"Room 1",duration:30,responseNotify:false,participants:[{"@type":"MeetingProposalParticipant",id:null,name:"Self",address:$to,attendance:"R",status:"P",realm:"I"}],dates:[{"@type":"MeetingProposalDate",id:null,date:"2027-01-14T09:00:00.000Z"},{"@type":"MeetingProposalDate",id:null,date:"2027-01-15T09:00:00.000Z"}]}}')"
    post proposal-created-ws46.json "$proposal/create" "$draft"
    id="$(jq -r '.id // empty' < "$LAST_RAW" 2>/dev/null || true)"
    if [ -n "$id" ]; then
        # Votes come from the participant's own link, as they would on the web.
        quiet POST "$proposal/response" "$(jq -c '{response:{"@type":"MeetingProposalResponse",token:.participants[0].token,dates:[.dates[] | {"@type":"MeetingProposalResponseDate",id,date,vote:"Y"}]}}' < "$LAST_RAW")"
        post proposal-modified-ws46.json "$proposal/modify" "$(jq -c '{proposal:(. | del(.votes) | .title = "WS46 proposal, renamed")}' < "$LAST_RAW")"
        post proposals-ws46.json "$proposal/list" '{}'
        post proposal-deleted-ws46.json "$proposal/destroy" "{\"id\":$id}"
    fi
    id="$(curl -sS -u "$LOGIN:$PASSWORD" -H 'OCS-APIRequest: true' -H 'Accept: application/json' -H 'Content-Type: application/json' -d "$draft" "$proposal/create" | tee "$LAST_RAW" | jq -r '.id // empty' 2>/dev/null || true)"
    if [ -n "$id" ]; then
        local converting
        converting="$(jq -c '{proposalId:.id,dateId:.dates[0].id,options:{timezone:"Europe/Berlin",attendancePreset:true}}' < "$LAST_RAW")"
        post proposal-convert-missing-date-ws46.json "$proposal/convert" "{\"proposalId\":$id,\"dateId\":0,\"options\":{}}"
        post proposal-converted-ws46.json "$proposal/convert" "$converting"
    fi
    # Converting writes the meeting into the primary calendar; take it out for good.
    calendar_purge_events "$home" 'WS46 proposal'
    # Ten a minute: the eleventh list is a real 429, whose headers are the finding (no Retry-After).
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do quiet POST "$proposal/list" '{}'; done
    cal_dav headers proposals-rate-limited-ws46.txt POST "$proposal/list" '{}' 'application/json' 'OCS-APIRequest: true' 'Accept: application/json'

    echo "-- Talk (whatever the server answers, a missing app included)"
    if jq -e '.ocs.data.capabilities.spreed' >/dev/null < "$OUT/server-capabilities-ws46.json"; then
        fetch talk-rooms-ws46.json "$SERVER/ocs/v2.php/apps/spreed/api/v4/room?noStatusUpdate=1"
        post talk-room-created-ws46.json "$SERVER/ocs/v2.php/apps/spreed/api/v4/room" '{"roomType":3,"roomName":"WS46 fixture room"}'
        token="$(jq -r '.ocs.data.token // empty' < "$LAST_RAW")"
        if [ -n "$token" ]; then
            post talk-participant-added-ws46.json "$SERVER/ocs/v2.php/apps/spreed/api/v4/room/$token/participants" "{\"newParticipant\":\"$second\",\"source\":\"users\"}"
            quiet DELETE "$SERVER/ocs/v2.php/apps/spreed/api/v4/room/$token"
        fi
    else
        cal_dav headers talk-missing-ws46.txt GET "$SERVER/ocs/v2.php/apps/spreed/api/v4/room" '' '' 'OCS-APIRequest: true' 'Accept: application/json'
    fi

    cal_dav headers dav-calendar-unshare-ws46.txt POST "$a/" "<oc:share $ns><oc:remove><d:href>principal:principals/users/$second</d:href></oc:remove></oc:share>" "$xml"
    cal_dav headers dav-calendar-unpublish-ws46.txt POST "$a/" "<cs:unpublish-calendar $ns/>" "$xml"
    calendar_cleanup
    trap - EXIT
}

# Deletes every object in the primary calendar and the schedule inbox whose text contains $2,
# then its trash entry.
calendar_purge_events() {
    # $1 calendar home, $2 text
    local query href
    query='<cal:calendar-query xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav"><d:prop><cal:calendar-data/></d:prop><cal:filter><cal:comp-filter name="VCALENDAR"/></cal:filter></cal:calendar-query>'
    for collection in personal inbox trashbin/objects; do
        rawdav REPORT "$1/$collection/" 1 "$query" | python3 -c '
import sys, xml.etree.ElementTree as E
for r in E.fromstring(sys.stdin.read()):
    if sys.argv[1] in E.tostring(r, encoding="unicode"): print(r.findtext("{DAV:}href"))
' "$2" | while IFS= read -r href; do rawdav DELETE "$SERVER$href" >/dev/null; done
    done
}

echo "Recording fixtures into $OUT"

# --- Calendar mirror (WS-49) -----------------------------------------------
# One scratch calendar as a syncing client meets it, before and after changes; a subscription to
# it; and the home of somebody who delegated to the login. Spends two of the ten calendar
# creations an hour.
#
#   NCMAIL_FIXTURES_ONLY=calendar-mirror NCMAIL_FIXTURE_SECOND_PASSWORD=… \
#   NCMAIL_FIXTURE_SQL='docker exec -i master-database-mysql-1 mariadb -unextcloud -pnextcloud nextcloud' \
#     Scripts/record-fixtures.sh http://… user password
#
# NCMAIL_FIXTURE_SQL is a command that reads SQL. The server refuses a PUT it cannot parse, so a
# damaged object, which real databases do hold, can only be made there. The answers are the
# server's own.

record_calendar_mirror() {
    local dav="$SERVER/remote.php/dav" xml='application/xml; charset=utf-8' ics='text/calendar; charset=utf-8'
    local home="$dav/calendars/$LOGIN" principal="$dav/principals/users/$LOGIN"
    local a="$home/ncmail-ws49-a" sub="$home/ncmail-ws49-sub" path="/remote.php/dav/calendars/$LOGIN/ncmail-ws49-a"
    local webcal='X-NC-CalDAV-Webcal-Caching: On' gone='X-NC-CalDAV-No-Trashbin: 1'
    local ns='xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.com/ns" xmlns:ic="http://apple.com/ns/ical/" xmlns:s="http://sabredav.org/ns"'
    local second=alice self published token
    self="$(rawdav PROPFIND "$principal/" 0 "<d:propfind $ns><d:prop><s:email-address/></d:prop></d:propfind>" | sed -n 's#.*<s:email-address>\([^<]*\)<.*#\1#p')"
    [ -n "$self" ] || { echo "calendar mirror: the login needs an address" >&2; return 1; }

    mirror_cleanup() {
        local url
        for url in "$sub" "$a"; do
            curl -sS -o /dev/null -X DELETE -u "$LOGIN:$PASSWORD" -H "$gone" -H "$webcal" "$url/" || true
        done
        [ -z "${NCMAIL_FIXTURE_SECOND_PASSWORD:-}" ] || second_delegates ''
    }
    second_delegates() {
        curl -sS -o /dev/null -X PROPPATCH -u "$second:$NCMAIL_FIXTURE_SECOND_PASSWORD" -H "Content-Type: $xml" \
            "$dav/principals/users/$second/calendar-proxy-write/" \
            --data-binary "<d:propertyupdate $ns><d:set><d:prop><d:group-member-set>$1</d:group-member-set></d:prop></d:set></d:propertyupdate>"
    }
    trap mirror_cleanup EXIT

    # $1 name, $2 lines of the component(s)
    mirror_put() {
        rawdav PUT "$a/$1.ics" '' "$(printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//WS49//EN\r\n%b\r\nEND:VCALENDAR\r\n' "$2")" "$ics" >/dev/null
    }
    # $1 fixture, $2 collection, $3.. object paths
    mirror_multiget() {
        local out="$1" url="$2" hrefs=''
        shift 2
        while [ $# -gt 0 ]; do hrefs="$hrefs<d:href>$1</d:href>"; shift; done
        cal_dav body "$out" REPORT "$url/" "<cal:calendar-multiget $ns><d:prop><d:getetag/><cal:calendar-data/></d:prop>$hrefs</cal:calendar-multiget>" "$xml" 'Depth: 1' "$webcal"
    }
    # $1 fixture, $2 collection, $3 token
    mirror_sync() {
        cal_dav body "$1" REPORT "$2/" "<d:sync-collection $ns><d:sync-token>$3</d:sync-token><d:sync-level>1</d:sync-level><d:prop><d:getetag/></d:prop></d:sync-collection>" "$xml" 'Depth: 0' "$webcal"
    }
    local props='<d:resourcetype/><d:displayname/><d:sync-token/><d:current-user-privilege-set/><cal:supported-calendar-component-set/><cal:schedule-calendar-transp/><cal:calendar-timezone/><ic:calendar-color/><ic:calendar-order/><oc:calendar-enabled/><oc:read-only/><oc:owner-principal/><nc:owner-displayname/><oc:invite/><cs:allowed-sharing-modes/><cs:publish-url/><nc:default-alarm-part-day/><nc:default-alarm-full-day/><nc:disable-alarm-notifications/><nc:trash-bin-retention-duration/><nc:deleted-at/>'
    # $1 fixture infix, $2 home
    mirror_home() {
        cal_dav body "dav-$1-ws49.xml" PROPFIND "$2/" "<d:propfind $ns><d:prop>$props</d:prop></d:propfind>" "$xml" 'Depth: 1' "$webcal"
        cal_dav body "dav-$1-subscriptions-ws49.xml" PROPFIND "$2/" "<d:propfind $ns><d:prop><d:resourcetype/><cs:source/><ic:refreshrate/></d:prop></d:propfind>" "$xml" 'Depth: 1' 'X-NC-CalDAV-Webcal-Caching: Off'
    }

    echo "-- Calendar mirror: first sync"
    rawdav MKCOL "$a/" '' "<d:mkcol $ns><d:set><d:prop><d:resourcetype><d:collection/><cal:calendar/></d:resourcetype><d:displayname>WS49 scratch</d:displayname><ic:calendar-color>#0082c9</ic:calendar-color><cal:supported-calendar-component-set><cal:comp name=\"VEVENT\"/><cal:comp name=\"VTODO\"/></cal:supported-calendar-component-set></d:prop></d:set></d:mkcol>" >/dev/null
    mirror_put single 'BEGIN:VEVENT\r\nUID:ws49-single\r\nDTSTAMP:20261224T100000Z\r\nDTSTART:20270114T090000Z\r\nDTEND:20270114T100000Z\r\nSUMMARY:WS49 single\r\nLOCATION:Room 1\r\nEND:VEVENT'
    mirror_put series "BEGIN:VEVENT\\r\\nUID:ws49-series\\r\\nDTSTAMP:20261224T100000Z\\r\\nDTSTART:20270104T080000Z\\r\\nDTEND:20270104T083000Z\\r\\nRRULE:FREQ=WEEKLY;COUNT=10\\r\\nSUMMARY:WS49 series\\r\\nEND:VEVENT\\r\\nBEGIN:VEVENT\\r\\nUID:ws49-series\\r\\nRECURRENCE-ID:20270111T080000Z\\r\\nDTSTAMP:20261224T100000Z\\r\\nDTSTART:20270111T120000Z\\r\\nDTEND:20270111T123000Z\\r\\nSUMMARY:WS49 series, moved once\\r\\nEND:VEVENT"
    mirror_put allday "BEGIN:VEVENT\\r\\nUID:ws49-allday\\r\\nDTSTAMP:20261224T100000Z\\r\\nDTSTART;VALUE=DATE:20270120\\r\\nDTEND;VALUE=DATE:20270121\\r\\nSUMMARY:WS49 all day\\r\\nORGANIZER:mailto:$self\\r\\nATTENDEE;PARTSTAT=ACCEPTED:mailto:$self\\r\\nEND:VEVENT"
    mirror_put task 'BEGIN:VTODO\r\nUID:ws49-task\r\nDTSTAMP:20261224T100000Z\r\nDUE:20270115T170000Z\r\nSUMMARY:WS49 task\r\nEND:VTODO'
    rawdav POST "$a/" '' "<cs:publish-calendar $ns/>" >/dev/null
    published="$(rawdav PROPFIND "$a/" 0 "<d:propfind $ns><d:prop><cs:publish-url/></d:prop></d:propfind>" | sed -n 's#.*\(/public-calendars/[A-Za-z0-9]*\)<.*#\1#p')"
    # The server fetches it at once, so this subscription is a filled one.
    rawdav MKCOL "$sub/" '' "<d:mkcol $ns><d:set><d:prop><d:resourcetype><d:collection/><cs:subscribed/></d:resourcetype><d:displayname>WS49 subscription</d:displayname><cs:source><d:href>$dav$published?export</d:href></cs:source></d:prop></d:set></d:mkcol>" >/dev/null
    mirror_home calendar-home "$home"
    mirror_sync dav-calendar-sync-initial-ws49.xml "$a" ''
    token="$(sed -n 's#.*<d:sync-token>\([^<]*\)</d:sync-token>.*#\1#p' "$LAST_RAW")"
    mirror_multiget dav-calendar-multiget-ws49.xml "$a" "$path/single.ics" "$path/series.ics" "$path/allday.ics" "$path/task.ics"

    echo "-- Calendar mirror: subscription"
    mirror_sync dav-subscription-sync-refused-ws49.xml "$sub" ''
    cal_dav body dav-subscription-etags-ws49.xml PROPFIND "$sub/" "<d:propfind $ns><d:prop><d:getetag/><d:sync-token/></d:prop></d:propfind>" "$xml" 'Depth: 1' "$webcal"
    # shellcheck disable=SC2046 # one argument per object
    mirror_multiget dav-subscription-multiget-ws49.xml "$sub" $(grep -o '<d:href>[^<]*\.ics</d:href>' "$LAST_RAW" | sed 's#</*d:href>##g')

    echo "-- Calendar mirror: after an edit, a delete and a new event"
    mirror_put series 'BEGIN:VEVENT\r\nUID:ws49-series\r\nDTSTAMP:20261224T110000Z\r\nDTSTART:20270104T090000Z\r\nDTEND:20270104T093000Z\r\nRRULE:FREQ=WEEKLY\r\nSUMMARY:WS49 series, renamed\r\nSEQUENCE:1\r\nEND:VEVENT'
    rawdav DELETE "$a/allday.ics" >/dev/null
    mirror_put added 'BEGIN:VEVENT\r\nUID:ws49-added\r\nDTSTAMP:20261224T110000Z\r\nDTSTART:20270116T090000Z\r\nDTEND:20270116T100000Z\r\nSUMMARY:WS49 added\r\nEND:VEVENT'
    mirror_home calendar-home-changed "$home"
    mirror_sync dav-calendar-sync-incremental-ws49.xml "$a" "$token"
    mirror_sync dav-calendar-sync-full-ws49.xml "$a" ''
    # allday.ics is asked for as a client does that listed it just before it was deleted.
    mirror_multiget dav-calendar-multiget-changed-ws49.xml "$a" "$path/series.ics" "$path/added.ics" "$path/allday.ics"

    if [ -n "${NCMAIL_FIXTURE_SQL:-}" ]; then
        echo "-- Calendar mirror: damaged objects"
        printf "UPDATE oc_calendarobjects o JOIN oc_calendars c ON c.id = o.calendarid SET o.calendardata = LEFT(o.calendardata, 120) WHERE c.uri = 'ncmail-ws49-a' AND o.calendartype = 0 AND o.uri = 'single.ics';" | $NCMAIL_FIXTURE_SQL
        mirror_multiget dav-calendar-multiget-cut-ws49.xml "$a" "$path/single.ics" "$path/series.ics" "$path/task.ics" "$path/added.ics"
        printf "UPDATE oc_calendarobjects o JOIN oc_calendars c ON c.id = o.calendarid SET o.calendardata = REPLACE(o.calendardata, 'WS49 task', CONCAT('WS49', CHAR(11), 'task')) WHERE c.uri = 'ncmail-ws49-a' AND o.calendartype = 0 AND o.uri = 'task.ics';" | $NCMAIL_FIXTURE_SQL
        mirror_multiget dav-calendar-multiget-not-xml-ws49.xml "$a" "$path/series.ics" "$path/task.ics"
        mirror_multiget dav-calendar-multiget-series-ws49.xml "$a" "$path/series.ics"
        mirror_multiget dav-calendar-multiget-task-not-xml-ws49.xml "$a" "$path/task.ics"
    else
        echo "  (damaged objects skipped, set NCMAIL_FIXTURE_SQL)"
    fi

    if [ -n "${NCMAIL_FIXTURE_SECOND_PASSWORD:-}" ]; then
        echo "-- Calendar mirror: a delegator's home"
        second_delegates "<d:href>/remote.php/dav/principals/users/$LOGIN/</d:href>"
        cal_dav body dav-delegator-principal-ws49.xml PROPFIND "$dav/principals/users/$second/" "<d:propfind $ns><d:prop><d:displayname/><cal:calendar-user-type/><cal:calendar-user-address-set/><s:email-address/><cal:calendar-home-set/></d:prop></d:propfind>" "$xml" 'Depth: 0'
        mirror_home delegator-home "$dav/calendars/$second"
        second_delegates ''
        cal_dav body dav-delegators-none-ws49.xml PROPFIND "$principal/" "<d:propfind $ns><d:prop><d:group-membership/></d:prop></d:propfind>" "$xml" 'Depth: 0'
    else
        echo "  (delegator skipped, set NCMAIL_FIXTURE_SECOND_PASSWORD to the password of $second)"
    fi
    mirror_cleanup
    trap - EXIT
}

# --- Calendar management (WS-55) -------------------------------------------
# One scratch calendar as the owner reads it back while it is shared and published, and whom one
# can share with: a scratch team, and somebody on another server. Spends one of the ten calendar
# creations an hour. Needs a second user.
#
#   NCMAIL_FIXTURES_ONLY=calendar-management Scripts/record-fixtures.sh http://… user password

record_calendar_management() {
    local dav="$SERVER/remote.php/dav" xml='application/xml; charset=utf-8' second=alice
    local a="$dav/calendars/$LOGIN/ncmail-ws55-a"
    local webcal='X-NC-CalDAV-Webcal-Caching: On' gone='X-NC-CalDAV-No-Trashbin: 1'
    local ns='xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.com/ns" xmlns:ic="http://apple.com/ns/ical/"'
    local props='<d:resourcetype/><d:displayname/><d:sync-token/><d:current-user-privilege-set/><cal:supported-calendar-component-set/><cal:schedule-calendar-transp/><ic:calendar-color/><ic:calendar-order/><oc:calendar-enabled/><oc:read-only/><oc:owner-principal/><nc:owner-displayname/><oc:invite/><cs:allowed-sharing-modes/><cs:publish-url/>'
    management_cleanup() {
        # Twice: the first puts it into the trash bin whatever the header says.
        curl -sS -o /dev/null -X DELETE -u "$LOGIN:$PASSWORD" -H "$gone" "$a/" || true
        curl -sS -o /dev/null -X DELETE -u "$LOGIN:$PASSWORD" -H "$gone" "$a/" || true
    }
    trap management_cleanup EXIT
    # $1 fixture
    management_state() {
        cal_dav body "$1" PROPFIND "$a/" "<d:propfind $ns><d:prop>$props</d:prop></d:propfind>" "$xml" 'Depth: 0' "$webcal"
    }
    # $1 sharee, $2 access element
    management_share() {
        rawdav POST "$a/" '' "<oc:share $ns><oc:set><d:href>$1</d:href>$2</oc:set></oc:share>" >/dev/null
    }

    echo "-- Calendar management: sharing and publishing one calendar"
    rawdav MKCOL "$a/" '' "<d:mkcol $ns><d:set><d:prop><d:resourcetype><d:collection/><cal:calendar/></d:resourcetype><d:displayname>WS55 A</d:displayname><ic:calendar-color>#0082c9</ic:calendar-color></d:prop></d:set></d:mkcol>" >/dev/null
    management_state dav-calendar-state-private-ws55.xml
    management_share "principal:principals/users/$second" '<oc:read/>'
    management_state dav-calendar-state-read-ws55.xml
    management_share "principal:principals/users/$second" '<oc:read-write/>'
    management_state dav-calendar-state-edit-ws55.xml
    # Nobody of that name: the server says 200 and shares nothing.
    cal_dav headers dav-calendar-share-ignored-ws55.txt POST "$a/" "<oc:share $ns><oc:set><d:href>principal:principals/users/nobody-ws55</d:href></oc:set></oc:share>" "$xml"
    rawdav POST "$a/" '' "<cs:publish-calendar $ns/>" >/dev/null
    management_state dav-calendar-state-published-ws55.xml

    management_cleanup
    trap - EXIT
}

# Creates no calendar, so it can be run alone: NCMAIL_FIXTURES_ONLY=calendar-sharees.
record_calendar_sharees() {
    local sharees="$SERVER/ocs/v2.php/apps/files_sharing/api/v1/sharees?format=json&perPage=200" team
    echo "-- Calendar management: teams and other servers"
    team="$(curl -s -u "$LOGIN:$PASSWORD" -H 'OCS-APIRequest: true' -H 'Accept: application/json' -H 'Content-Type: application/json' \
        -X POST "$SERVER/ocs/v2.php/apps/circles/circles" -d '{"name":"ncmail-ws55 desk","personal":false,"local":false}' | jq -r '.ocs.data.id // empty')"
    fetch calendar-sharee-teams-ws55.json "$sharees&itemType=principals&search=ncmail-ws55"
    fetch calendar-sharee-remotes-ws55.json "$sharees&itemType=calendar&shareType%5B%5D=4&shareType%5B%5D=6&shareType%5B%5D=9&lookup=false&search=sookie%40dragonfly.example.org"
    [ -z "$team" ] || quiet DELETE "$SERVER/ocs/v2.php/apps/circles/circles/$team"
}

if [ "${NCMAIL_FIXTURES_ONLY:-}" = calendar-management ]; then
    record_calendar_management
    record_calendar_sharees
    exit 0
fi

if [ "${NCMAIL_FIXTURES_ONLY:-}" = calendar-sharees ]; then
    record_calendar_sharees
    exit 0
fi

if [ "${NCMAIL_FIXTURES_ONLY:-}" = calendar-mirror ]; then
    record_calendar_mirror
    echo "done"
    exit 0
fi

# --- Attendees (WS-54) -------------------------------------------------------
# Who somebody is, and the members of a team. Read-only.
#
#   NCMAIL_FIXTURES_ONLY=attendees NCMAIL_FIXTURE_PERSON=<a user with an email address> \
#     Scripts/record-fixtures.sh http://… user password

record_attendees() {
    local dav="$SERVER/remote.php/dav" xml='application/xml; charset=utf-8' ics='text/calendar; charset=utf-8'
    local ns='xmlns:d="DAV:" xmlns:s="http://sabredav.org/ns" xmlns:cal="urn:ietf:params:xml:ns:caldav"'
    local json=('OCS-APIRequest: true' 'Accept: application/json') person="${NCMAIL_FIXTURE_PERSON:?}" email self team
    echo "-- Attendees"
    email="$(rawdav PROPFIND "$dav/principals/users/$person/" 0 "<d:propfind $ns><d:prop><s:email-address/></d:prop></d:propfind>" | sed -n 's#.*<s:email-address>\([^<]*\)<.*#\1#p')"
    self="$(rawdav PROPFIND "$dav/principals/users/$LOGIN/" 0 "<d:propfind $ns><d:prop><s:email-address/></d:prop></d:propfind>" | sed -n 's#.*<s:email-address>\([^<]*\)<.*#\1#p')"
    cal_dav body dav-principal-by-email-ws54.xml REPORT "$dav/" "<d:principal-property-search $ns test=\"anyof\"><d:property-search><d:prop><d:displayname/><s:email-address/></d:prop><d:match>$email</d:match></d:property-search><d:prop><d:displayname/><cal:calendar-user-type/><cal:calendar-user-address-set/><s:email-address/></d:prop><d:apply-to-principal-collection-set/></d:principal-property-search>" "$xml" 'Depth: 0'
    cal_dav body dav-freebusy-person-ws54.xml POST "$dav/calendars/$LOGIN/outbox/" "$(printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//WS54//EN\r\nMETHOD:REQUEST\r\nBEGIN:VFREEBUSY\r\nUID:ws54-freebusy\r\nDTSTAMP:20261224T100000Z\r\nDTSTART:20270114T000000Z\r\nDTEND:20270115T000000Z\r\nORGANIZER:mailto:%s\r\nATTENDEE:mailto:%s\r\nATTENDEE:mailto:nobody@unknown.example\r\nEND:VFREEBUSY\r\nEND:VCALENDAR\r\n' "$self" "$email")" "$ics"
    cal_dav body server-user-ws54.json GET "$SERVER/ocs/v2.php/cloud/users/$person" '' '' "${json[@]}"
    # Nobody away is the usual answer. An absence is not made up here: it would change a profile.
    cal_dav headers absence-none-ws54.txt GET "$SERVER/ocs/v2.php/apps/dav/api/v1/outOfOffice/$person" '' '' "${json[@]}"
    team="$(rawget "$SERVER/ocs/v2.php/apps/circles/circles" | jq -r '.ocs.data[0].id // empty')"
    [ -z "$team" ] || cal_dav body team-attendees-ws54.json GET "$SERVER/index.php/apps/calendar/v1/circles/getmembers?circleId=$team" '' '' "${json[@]}"
}

if [ "${NCMAIL_FIXTURES_ONLY:-}" = attendees ]; then
    record_attendees
    echo "done"
    exit 0
fi

# --- Contact format (WS-62) --------------------------------------------------
# One card with every property web Contacts edits, written as 4.0 and read back as 3.0, 4.0 and
# jCard; one as web Contacts leaves it in 3.0. One scratch book, deleted at the end.
#
#   NCMAIL_FIXTURES_ONLY=contact-format \
#   NCMAIL_FIXTURE_PHP='docker exec -i -u www-data master-nextcloud-1 php' \
#   Scripts/record-fixtures.sh http://… user password
#
# NCMAIL_FIXTURE_PHP runs PHP on the server. No route answers with xCard, so that one is written by
# the server's own vCard library (sabre), which cannot write a TYPE of several values: see the sed.

record_contact_format() {
    local dav="$SERVER/remote.php/dav" vcf='text/vcard; charset=utf-8'
    local book="$dav/addressbooks/users/$LOGIN/ncmail-ws62" full web
    contact_format_cleanup() { rawdav DELETE "$book/" >/dev/null; }
    trap contact_format_cleanup EXIT
    echo "-- Contact format"
    rawdav MKCOL "$book/" '' '<?xml version="1.0"?><d:mkcol xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:set><d:prop><d:resourcetype><d:collection/><card:addressbook/></d:resourcetype><d:displayname>WS62 scratch</d:displayname></d:prop></d:set></d:mkcol>' >/dev/null
    full="$(printf '%s\r\n' BEGIN:VCARD VERSION:4.0 UID:ws62-full 'FN:Ada Forty' 'N:Forty;Ada;Mary,Jane;Dr.;' \
        X-PHONETIC-FIRST-NAME:Eida X-PHONETIC-LAST-NAME:Fohti BDAY:--0214 ANNIVERSARY:20100621 DEATHDATE:--0301 \
        'BIRTHPLACE:Berlin\, Mitte' DEATHPLACE:Potsdam 'GENDER:F;Lady' PRONOUNS:she/her 'PRONOUNS;LANGUAGE=de:sie' \
        GEO:geo:52.52,13.405 'CLOUD;TYPE=HOME:ada@cloud.example.org' TZ:Europe/Berlin 'LANG;PREF=1:en' LANG:de \
        RELATIONSHIP:FRIEND 'X-MANAGERSNAME;UID=ws62-boss:Grace Boss' X-NC-EXCLUDE-FROM-BIRTHDAY-CALENDAR:true \
        'TEL;TYPE=work,cell;PREF=1:+49 30 123-456' 'TEL;TYPE="voice,home";VALUE=uri:tel:+1-555-0100' \
        'nextcloud1.EMAIL;TYPE=WORK:boat@example.org' 'nextcloud1.X-ABLABEL:Boat house' EMAIL:ada@example.org \
        'ADR;TYPE=HOME:;;Hauptstr. 5;Potsdam;;14467;Germany' 'ORG:Globex\, Inc.;Research' 'TITLE:Navigator' \
        'NICKNAME:Addie,Countess' 'URL:https://example.org/a?b=c,d;e' \
        'RELATED;TYPE=friend:urn:uuid:ws62-friend' 'RELATED;TYPE=ASSISTANT;VALUE=text:Kirk Gleason' \
        'CATEGORIES:Sailing,Book club' 'NOTE:Likes the regatta\, and tea.\nSecond line' \
        'X-CUSTOM;X-PARAM=kept:some\;thing' \
        'PHOTO:data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7' END:VCARD)"
    rawdav PUT "$book/full.vcf" '' "$full"$'\r\n' "$vcf" >/dev/null
    dav contact-full-as30-ws62.vcf GET "$book/full.vcf"
    cal_dav body contact-full-as40-ws62.vcf GET "$book/full.vcf" '' '' 'Accept: text/vcard; version=4.0'
    cal_dav body contact-full-ws62.jcard.json GET "$book/full.vcf" '' '' 'Accept: application/vcard+json'

    # How web Contacts writes "omit year" and a custom label into a 3.0 card, a location as a pair,
    # and two of the faults it repairs. The server keeps a 3.0 card as it came.
    web="$(printf '%s\r\n' BEGIN:VCARD VERSION:3.0 UID:ws62-web 'FN:Web Contact' 'N:Contact;Web;;;' \
        'BDAY;X-APPLE-OMIT-YEAR=1990:1990-03-05' 'ANNIVERSARY;VALUE=DATE:2010-06-21' 'GEO:52.5200;13.4050' \
        'NEXTCLOUD2.TEL:+49 (0)30 123-456' 'NEXTCLOUD2.X-ABLABEL:Boat house' 'TEL;TYPE=CELL,WORK,cell:0170 5551234' \
        'GENDER;TYPE=F:' 'ITEM1.URL:https://example.org' 'ITEM1.X-ABLABEL:_$!<HomePage>!$_' \
        'ITEM2.EMAIL;TYPE=INTERNET,HOME,pref:web@example.org' ITEM2.X-ABADR:de END:VCARD)"
    rawdav PUT "$book/web.vcf" '' "$web"$'\r\n' "$vcf" >/dev/null
    dav contact-web-ws62.vcf GET "$book/web.vcf"

    if [ -n "${NCMAIL_FIXTURE_PHP:-}" ]; then
        printf '%s\r\n' "$full" | sed 's/TYPE=work,cell/TYPE=cell/' | $NCMAIL_FIXTURE_PHP -d display_errors=0 -r '
            require "/var/www/html/3rdparty/autoload.php";
            echo Sabre\VObject\Writer::writeXml(Sabre\VObject\Reader::read(stream_get_contents(STDIN)));' \
            > "$OUT/contact-full-ws62.xcard.xml"
        echo "  contact-full-ws62.xcard.xml"
    else
        echo "  (xCard skipped, set NCMAIL_FIXTURE_PHP)"
    fi
    contact_format_cleanup
    trap - EXIT
}

if [ "${NCMAIL_FIXTURES_ONLY:-}" = contact-format ]; then
    record_contact_format
    echo "done"
    exit 0
fi

# --- Contact writes (WS-65) --------------------------------------------------
# Moving a card between two scratch books, onto a UID the target has, and who a book is shared
# with; and the Contacts app's social picture setting, which is put back. Only occ can take a
# setting away again that was never set, hence the container.
#
#   NCMAIL_FIXTURES_ONLY=contact-writes NCMAIL_FIXTURE_CONTAINER=master-nextcloud-1 \
#   Scripts/record-fixtures.sh http://… user password

record_contact_writes() {
    local dav="$SERVER/remote.php/dav" vcf='text/vcard; charset=utf-8'
    local home="$dav/addressbooks/users/$LOGIN" a b second card
    local setting="$SERVER/index.php/apps/contacts/api/v1/social/config/user/enableSocialSync"
    a="$home/ncmail-ws65-a"; b="$home/ncmail-ws65-b"
    contact_writes_cleanup() { rawdav DELETE "$a/" >/dev/null; rawdav DELETE "$b/" >/dev/null; }
    trap contact_writes_cleanup EXIT
    echo "-- Contact writes"
    for book in "$a" "$b"; do
        rawdav MKCOL "$book/" '' '<?xml version="1.0"?><d:mkcol xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:set><d:prop><d:resourcetype><d:collection/><card:addressbook/></d:resourcetype><d:displayname>WS65 scratch</d:displayname></d:prop></d:set></d:mkcol>' >/dev/null
    done
    card="$(printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ws65-card\r\nFN:WS65 Card\r\nEND:VCARD\r\n')"
    rawdav PUT "$a/ws65-card.vcf" '' "$card" "$vcf" >/dev/null
    rawdav PUT "$b/ws65-taken.vcf" '' "$card" "$vcf" >/dev/null
    cal_dav body dav-contact-uid-conflict-ws65.xml MOVE "$a/ws65-card.vcf" '' '' "Destination: $b/ws65-moved.vcf" 'Overwrite: F'
    rawdav DELETE "$b/ws65-taken.vcf" >/dev/null
    cal_dav headers dav-contact-move-ws65.txt MOVE "$a/ws65-card.vcf" '' '' "Destination: $b/ws65-moved.vcf" 'Overwrite: F'

    second="$(curl -s -u "$LOGIN:$PASSWORD" -H 'OCS-APIRequest: true' -H 'Accept: application/json' "$SERVER/ocs/v2.php/cloud/users" | jq -r --arg me "$LOGIN" '[.ocs.data.users[]? | select(. != $me)][0] // empty')"
    rawdav POST "$a/" '' '<?xml version="1.0"?><o:share xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns"><o:set><d:href>principal:principals/users/'"$second"'</d:href><o:read-write/></o:set><o:set><d:href>principal:principals/groups/admin</d:href><o:read/></o:set></o:share>' >/dev/null
    dav dav-addressbook-shares-ws65.xml PROPFIND "$a/" 0 \
        '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns"><d:prop><o:invite/></d:prop></d:propfind>'
    dav dav-addressbooks-ws65.xml PROPFIND "$home/" 1 \
        '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns"><d:prop><d:resourcetype/><d:displayname/><d:sync-token/><d:current-user-privilege-set/><o:enabled/><o:read-only/><o:owner-principal/><o:invite/></d:prop></d:propfind>'
    contact_writes_cleanup
    trap - EXIT

    if [ "$(rawget "$setting")" = '"null"' ] && [ -n "${NCMAIL_FIXTURE_CONTAINER:-}" ]; then
        fetch contacts-social-setting-unset-ws65.json "$setting"
        quiet PUT "$setting" '{"allow":"yes"}'
        fetch contacts-social-setting-ws65.json "$setting"
        docker exec -u www-data "$NCMAIL_FIXTURE_CONTAINER" php occ user:setting "$LOGIN" contacts enableSocialSync --delete
    else
        echo "  (social picture setting skipped: it is set, or NCMAIL_FIXTURE_CONTAINER is not)"
    fi
}

if [ "${NCMAIL_FIXTURES_ONLY:-}" = contact-writes ]; then
    record_contact_writes
    echo "done"
    exit 0
fi

# --- An address book with a description (WS-66) ------------------------------
# One scratch book, deleted again.
#
#   NCMAIL_FIXTURES_ONLY=address-book-description Scripts/record-fixtures.sh http://… user password

if [ "${NCMAIL_FIXTURES_ONLY:-}" = address-book-description ]; then
    book="$SERVER/remote.php/dav/addressbooks/users/$LOGIN/ncmail-ws66-described"
    trap 'rawdav DELETE "$book/" >/dev/null' EXIT
    echo "-- An address book with a description"
    rawdav MKCOL "$book/" '' '<?xml version="1.0"?><d:mkcol xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:set><d:prop><d:resourcetype><d:collection/><card:addressbook/></d:resourcetype><d:displayname>WS66 scratch</d:displayname><card:addressbook-description>Suppliers &amp; guests</card:addressbook-description></d:prop></d:set></d:mkcol>' >/dev/null
    dav dav-addressbook-description-ws66.xml PROPFIND "$book/" 0 \
        '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:prop><d:resourcetype/><d:displayname/><d:sync-token/><d:current-user-privilege-set/><o:enabled/><o:read-only/><o:owner-principal/><o:invite/><card:addressbook-description/></d:prop></d:propfind>'
    echo "done"
    exit 0
fi

# --- Teams (WS-67) -----------------------------------------------------------
# Joining, passwords, the picture, what belongs to a team, groups and the member search. Needs an
# administrator: a second person and a group are made for it, and everything is deleted at the end.
#
#   NCMAIL_FIXTURES_ONLY=teams Scripts/record-fixtures.sh http://… user password

record_teams() {
    local api="$SERVER/ocs/v2.php" teams="$SERVER/ocs/v2.php/apps/circles/circles" me="$LOGIN" mine="$PASSWORD"
    local guest="ncmail-ws67-guest" secret group='ncmail ws67 A+B %/x' team folder collective name
    local types='shareType%5B%5D=0&shareType%5B%5D=1&shareType%5B%5D=4&shareType%5B%5D=6&shareType%5B%5D=7'
    secret="$(uuidgen)"
    echo "-- Teams"
    # Lists hold the account's own teams as well: only the scratch one is kept.
    only_scratch() {
        jq '.ocs.data |= map(select(.name | startswith("ncmail-ws67")))' "$OUT/$1" > "$OUT/$1.tmp" && mv "$OUT/$1.tmp" "$OUT/$1"
    }
    as_guest() { LOGIN="$guest" PASSWORD="$secret" "$@"; }

    quiet POST "$api/cloud/users" "{\"userid\":\"$guest\",\"password\":\"$secret\"}"
    quiet POST "$api/cloud/groups" "{\"groupid\":\"$group\",\"displayname\":\"Crew\"}"
    quiet POST "$api/cloud/users/$guest/groups" "{\"groupid\":\"$group\"}"

    req POST team-name-short-ws67.json "$teams" '{"name":"ab","personal":false,"local":false}'
    req POST team-local-refused-ws67.json "$teams" '{"name":"ncmail-ws67 local","personal":false,"local":true}'
    req POST team-created-ws67.json "$teams" '{"name":"ncmail-ws67 crew","personal":false,"local":false}'
    team="$(jq -r '.ocs.data.id' < "$LAST_RAW")"

    quiet PUT "$teams/$team/config" '{"value":88}'
    as_guest fetch teams-visible-ws67.json "$teams"; only_scratch teams-visible-ws67.json
    as_guest fetch team-members-refused-ws67.json "$teams/$team/members"
    as_guest req PUT team-join-ws67.json "$teams/$team/join"
    as_guest fetch teams-pending-ws67.json "$teams"; only_scratch teams-pending-ws67.json
    as_guest req PUT team-join-again-ws67.json "$teams/$team/join"
    as_guest req PUT team-request-withdrawn-ws67.json "$teams/$team/leave"

    req POST team-members-added-ws67.json "$teams/$team/members/multi" \
        "{\"members\":[{\"id\":\"$guest\",\"type\":1},{\"id\":\"nobody-ws67\",\"type\":1},{\"id\":\"$group\",\"type\":2},{\"id\":\"sookie@dragonfly.example.org\",\"type\":4}]}"
    fetch team-members-ws67.json "$teams/$team/members"
    req PUT team-setting-ws67.json "$teams/$team/setting" '{"setting":"enforce_password","value":"true"}'
    quiet PUT "$teams/$team/setting" "{\"setting\":\"password_single\",\"value\":\"$(uuidgen)\"}"
    quiet PUT "$teams/$team/setting" '{"setting":"password_single_enabled","value":"true"}'
    fetch teams-own-ws67.json "$teams"; only_scratch teams-own-ws67.json

    fetch team-picture-none-ws67.json "$teams/$team/avatar"
    post_multipart team-picture-invalid-ws67.json "$teams/$team/avatar" -F 'file=no picture;filename=picture.jpg'
    # One pixel.
    base64 -d <<< 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==' > "$LAST_RAW.png"
    post_multipart team-picture-set-ws67.json "$teams/$team/avatar" -F "file=@$LAST_RAW.png;type=image/png;filename=picture.png"
    fetch team-picture-ws67.png "$teams/$team/avatar" bin
    req DELETE team-picture-removed-ws67.json "$teams/$team/avatar"
    rm -f "$LAST_RAW.png"

    folder="$SERVER/remote.php/dav/files/$LOGIN/ncmail-ws67%20plans"
    dav_headers dav-folder-created-ws67.txt MKCOL "$folder"
    dav dav-folder-exists-ws67.xml MKCOL "$folder"
    req POST team-share-ws67.json "$api/apps/files_sharing/api/v1/shares" \
        "{\"path\":\"/ncmail-ws67 plans\",\"shareType\":7,\"shareWith\":\"$team\",\"permissions\":31}"
    req POST team-share-refused-ws67.json "$api/apps/files_sharing/api/v1/shares" \
        '{"path":"/ncmail-ws67 plans","shareType":7,"shareWith":"nobody","permissions":31}'
    req POST team-collective-ws67.json "$api/apps/collectives/api/v1.0/collectives" '{"name":"ncmail-ws67 crew"}'
    collective="$(jq -r '.ocs.data.collective.id // empty' < "$LAST_RAW")"
    req POST team-collective-again-ws67.json "$api/apps/collectives/api/v1.0/collectives" '{"name":"ncmail-ws67 crew"}'
    fetch team-resources-ws67.json "$api/teams/$team/resources"
    fetch team-resources-none-ws67.json "$api/teams/nobody/resources"

    as_guest fetch current-user-ws67.json "$api/cloud/user"
    as_guest fetch user-groups-ws67.json "$api/cloud/users/$guest/groups/details"
    name="$(urlencode "$(urlencode "$group")")"
    fetch group-members-ws67.json "$api/cloud/groups/$name/users"
    as_guest fetch group-members-refused-ws67.json "$api/cloud/groups/admin/users"

    fetch team-candidates-ws67.json "$api/apps/files_sharing/api/v1/sharees?format=json&itemType=teams&search=ncmail-ws67&perPage=25&lookup=false&$types"
    fetch team-candidates-remote-ws67.json "$api/apps/files_sharing/api/v1/sharees?format=json&itemType=teams&search=sookie%40dragonfly.example.org&perPage=25&lookup=false&$types"
    fetch team-candidates-recommended-ws67.json "$api/apps/files_sharing/api/v1/sharees_recommended?format=json&itemType=contacts&$types"
    fetch related-missing-ws67.json "$api/apps/related_resources/related/account?itemId=$guest&resourceType=talk&limit=5"

    [ -z "$collective" ] || quiet DELETE "$api/apps/collectives/api/v1.0/collectives/$collective"
    [ -z "$collective" ] || quiet DELETE "$api/apps/collectives/api/v1.0/collectives/trash/$collective"
    rawdav DELETE "$folder" >/dev/null
    quiet DELETE "$teams/$team"
    LOGIN="$me" PASSWORD="$mine" quiet DELETE "$api/cloud/users/$guest"
    quiet DELETE "$api/cloud/groups/$name"
}

if [ "${NCMAIL_FIXTURES_ONLY:-}" = teams ]; then
    record_teams
    echo "done"
    exit 0
fi

# --- Personal settings (WS-60) -----------------------------------------------
# The days somebody is away, and the hours they work, both from the personal settings page. Needs an
# administrator: the person is made for it and deleted again. The hours are the text that page writes.
#
#   NCMAIL_FIXTURES_ONLY=personal-settings Scripts/record-fixtures.sh http://… admin password

record_personal_settings() {
    local person=ncmail-ws60-person secret users="$SERVER/ocs/v2.php/cloud/users" hours
    local xml='application/xml; charset=utf-8' json=('OCS-APIRequest: true' 'Accept: application/json')
    local ns='xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav"'
    secret="$(uuidgen)"
    echo "-- Personal settings"
    quiet POST "$users" "{\"userid\":\"$person\",\"password\":\"$secret\"}"
    trap 'quiet DELETE "$SERVER/ocs/v2.php/cloud/users/ncmail-ws60-person"' EXIT
    hours="$(printf '%s\r\n' BEGIN:VCALENDAR 'PRODID:Nextcloud DAV app' BEGIN:VTIMEZONE TZID:Europe/Berlin \
        BEGIN:STANDARD TZNAME:CET TZOFFSETFROM:+0200 TZOFFSETTO:+0100 DTSTART:19701025T030000 \
        'RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU' END:STANDARD BEGIN:DAYLIGHT TZNAME:CEST TZOFFSETFROM:+0100 \
        TZOFFSETTO:+0200 DTSTART:19700329T020000 'RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU' END:DAYLIGHT END:VTIMEZONE \
        BEGIN:VAVAILABILITY \
        BEGIN:AVAILABLE 'DTSTART;TZID=Europe/Berlin:20270111T083000' 'DTEND;TZID=Europe/Berlin:20270111T120000' \
        UID:0bdcf85a-8a5d-4121-bd26-23b15715e411 'RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH' END:AVAILABLE \
        BEGIN:AVAILABLE 'DTSTART;TZID=Europe/Berlin:20270111T130000' 'DTEND;TZID=Europe/Berlin:20270111T170000' \
        UID:9725abda-6a84-406a-bac5-d0666f09d530 'RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH' END:AVAILABLE \
        BEGIN:AVAILABLE 'DTSTART;TZID=Europe/Berlin:20270111T083000' 'DTEND;TZID=Europe/Berlin:20270111T130000' \
        UID:c01b0823-d563-45a1-9f61-683cd0d7a5f5 'RRULE:FREQ=WEEKLY;BYDAY=FR' END:AVAILABLE \
        END:VAVAILABILITY END:VCALENDAR)"
    # A subshell: from here on it is that person who asks.
    (
        LOGIN="$person" PASSWORD="$secret"
        local inbox="$SERVER/remote.php/dav/calendars/$LOGIN/inbox/"
        local ask="<d:propfind $ns><d:prop><cal:calendar-availability/></d:prop></d:propfind>"
        cal_dav body dav-working-hours-none-ws60.xml PROPFIND "$inbox" "$ask" "$xml" 'Depth: 0'
        rawdav PROPPATCH "$inbox" '' "<d:propertyupdate $ns><d:set><d:prop><cal:calendar-availability>$hours</cal:calendar-availability></d:prop></d:set></d:propertyupdate>" >/dev/null
        cal_dav body dav-working-hours-ws60.xml PROPFIND "$inbox" "$ask" "$xml" 'Depth: 0'
        quiet POST "$SERVER/ocs/v2.php/apps/dav/api/v1/outOfOffice/$LOGIN" \
            "{\"firstDay\":\"$(date -v+7d +%F)\",\"lastDay\":\"$(date -v+14d +%F)\",\"status\":\"Away\",\"message\":\"I am away.\",\"replacementUserId\":\"alice\"}"
        cal_dav body absence-ws60.json GET "$SERVER/ocs/v2.php/apps/dav/api/v1/outOfOffice/$LOGIN" '' '' "${json[@]}"
        sed -i '' "s/$LOGIN/fixture-away/" "$OUT/absence-ws60.json"
    )
}

if [ "${NCMAIL_FIXTURES_ONLY:-}" = personal-settings ]; then
    record_personal_settings
    echo "done"
    exit 0
fi

# --- External invitations (WS-68) ----------------------------------------------
# Off on every server until an administrator switches it on, so this switches it on through occ and
# puts every setting back. Needs an administrator: the two people are made for it and deleted again
# with their contacts. Mail goes to addresses in example.com. The last invitation is accepted for
# real, when the server has a second host name among its trusted domains to be asked under.
#
#   NCMAIL_FIXTURES_ONLY=invitations NCMAIL_FIXTURE_CONTAINER=master-nextcloud-1 \
#     NCMAIL_FIXTURE_OTHER_HOST=nextcloud Scripts/record-fixtures.sh http://… admin password

ws68_occ() { docker exec -u www-data "$NCMAIL_FIXTURE_CONTAINER" php occ "$@" 2>/dev/null; }

ws68_flag() {
    # $1 the setting, $2 true, false, or nothing to take it away
    if [ -n "$2" ]; then
        ws68_occ config:app:set contacts "$1" --type=boolean --value="$2" >/dev/null
    else
        ws68_occ config:app:delete contacts "$1" >/dev/null
    fi
}

# Each token becomes a made-up one, the same everywhere, so that a list still has different ones.
ws68_keep() {
    # $1 output file, $2 method, $3 path under ocm/invitations, $4 optional json body
    local status raw
    raw="$(mktemp)"
    status="$(curl -sS -o "$raw" -w '%{http_code}' -X "$2" -u "$LOGIN:$PASSWORD" -H 'OCS-APIRequest: true' \
        -H 'Accept: application/json' -H 'Content-Type: application/json' ${4:+-d "$4"} "$WS68/invitations$3" || true)"
    cp "$raw" "$LAST_RAW"
    if [ "$1" = invitation-created-ws68.json ]; then WS68_FIRST="$(jq -r .invite < "$raw" | sed 's#.*/##')"; fi
    jq . < "$raw" | scrub_identity | sed -e "s#${WS68_FIRST:-none}#$WS68_TOKEN-000000000001#g" \
        -e "s#${WS68_SECOND:-none}#$WS68_TOKEN-000000000002#g" > "$OUT/$1"
    printf '  %-38s HTTP %s\n' "$1" "$status"
    rm -f "$raw"
}

ws68_end() {
    local token key
    for token in "${WS68_FIRST:-}" "${WS68_SECOND:-}"; do
        [ -z "$token" ] || LOGIN=ws68-inviter PASSWORD="$WS68_SECRET" quiet DELETE "$WS68/invitations/$token"
    done
    for key in ws68-inviter ws68-guest; do quiet DELETE "$SERVER/ocs/v2.php/cloud/users/$key"; done
    for key in ocm_invites_enabled ocm_invites_optional_mail; do
        ws68_flag "$key" "$(jq -r --arg key "$key" 'if has($key) then .[$key] else "" end' <<< "$WS68_BEFORE")"
    done
}

record_invitations() {
    local person accept
    WS68="$SERVER/index.php/apps/contacts/ocm"
    WS68_TOKEN=00000000-0000-4000-8000
    WS68_SECRET="$(uuidgen)"
    WS68_BEFORE="$(ws68_occ config:list contacts | jq -c '.apps.contacts')"
    trap ws68_end EXIT
    echo "-- External invitations"
    for person in inviter guest; do
        quiet POST "$SERVER/ocs/v2.php/cloud/users" \
            "{\"userid\":\"ws68-$person\",\"password\":\"$WS68_SECRET\",\"displayName\":\"Fixture $person\",\"email\":\"ws68-$person@example.com\"}"
    done
    # The clean-up needs the administrator again.
    local admin="$LOGIN" admin_password="$PASSWORD"
    LOGIN=ws68-inviter PASSWORD="$WS68_SECRET"
    ws68_flag ocm_invites_enabled false
    ws68_keep invitations-disabled-ws68.json GET ''
    ws68_flag ocm_invites_enabled true
    ws68_flag ocm_invites_optional_mail false
    ws68_keep invitation-address-required-ws68.json POST '' '{"email":"","message":""}'
    ws68_flag ocm_invites_optional_mail true
    ws68_keep invitations-none-ws68.json GET ''
    ws68_keep invitation-created-ws68.json POST '' '{"email":"","message":""}'
    quiet POST "$WS68/invitations" '{"email":"lane@example.com","message":"Hello from the recorder"}'
    WS68_SECOND="$(rawget "$WS68/invitations" | jq -r '.[] | select(.recipientEmail == "lane@example.com") | .token')"
    ws68_keep invitations-ws68.json GET ''
    ws68_keep invitation-duplicate-ws68.json POST '' '{"email":"lane@example.com","message":""}'
    ws68_keep invitation-resent-ws68.json PATCH "/$WS68_SECOND/resend"
    ws68_keep invitation-no-address-ws68.json PATCH "/$WS68_FIRST/resend"
    ws68_keep invitation-address-invalid-ws68.json PATCH "/$WS68_FIRST/email" '{"email":"not an address","message":""}'
    ws68_keep invitation-attached-ws68.json PATCH "/$WS68_FIRST/email" '{"email":"michel@example.com","message":""}'
    ws68_keep invitation-revoked-ws68.json DELETE "/$WS68_SECOND"
    ws68_keep invitation-gone-ws68.json DELETE "/$WS68_SECOND"
    ws68_keep invitation-own-ws68.json PATCH "/$WS68_FIRST/accept" "{\"provider\":\"$SERVER\"}"
    fetch own-details-ws68.json "$SERVER/ocs/v2.php/cloud/user"
    if [ -n "${NCMAIL_FIXTURE_OTHER_HOST:-}" ]; then
        LOGIN=ws68-guest
        accept="{\"provider\":\"http://$NCMAIL_FIXTURE_OTHER_HOST\"}"
        ws68_keep invitation-unknown-ws68.json PATCH "/ws68-no-such-token/accept" "$accept"
        ws68_keep invitation-accepted-ws68.json PATCH "/$WS68_FIRST/accept" "$accept"
        ws68_keep invitation-used-ws68.json PATCH "/$WS68_FIRST/accept" "$accept"
    fi
    LOGIN="$admin" PASSWORD="$admin_password"
}

if [ "${NCMAIL_FIXTURES_ONLY:-}" = invitations ]; then
    record_invitations
    exit 0
fi

if [ "${NCMAIL_FIXTURES_ONLY:-}" = calendar ]; then
    record_calendar
    exit 0
fi

fetch capabilities.json "$SERVER/ocs/v2.php/cloud/capabilities"
fetch accounts.json "$API/accounts"

ACCOUNT_ID="$(jq -r '.[0].id // empty' < "$OUT/accounts.json")"
[ -n "$ACCOUNT_ID" ] || { echo "no accounts on this login; nothing more to record" >&2; exit 1; }

fetch "mailboxes-account.json" "$API/mailboxes?accountId=$ACCOUNT_ID"

# The inbox: first mailbox whose specialRole is inbox.
MAILBOX_ID="$(jq -r '[.mailboxes[] | select(.specialRole == "inbox")][0].databaseId // .mailboxes[0].databaseId' < "$OUT/mailboxes-account.json")"

# Prime the server cache, which also records what an init sync looks like.
post "sync-initial.json" "$API/mailboxes/$MAILBOX_ID/sync" '{"ids":[],"init":true}'

fetch "messages-inbox-page1.json" "$API/messages?mailboxId=$MAILBOX_ID&view=singleton&limit=100"

CURSOR="$(jq -r 'if type == "array" and length > 0 then (map(.dateInt) | min) else empty end' < "$OUT/messages-inbox-page1.json")"
if [ -n "$CURSOR" ]; then
    fetch "messages-inbox-page2.json" "$API/messages?mailboxId=$MAILBOX_ID&view=singleton&limit=100&cursor=$CURSOR"
fi

# An incremental sync with a small known window — the shape every sync test needs.
KNOWN_IDS="$(jq -c 'if type == "array" then [limit(5; .[].databaseId)] else [] end' < "$OUT/messages-inbox-page1.json")"
post "sync-incremental.json" "$API/mailboxes/$MAILBOX_ID/sync" "{\"ids\":$KNOWN_IDS,\"init\":false,\"sortOrder\":\"newest\"}"

# Bodies: one message's body and thread. The HTML route is recorded further
# down, from the attachment self-send, which is the one message the recorder
# guarantees has a non-empty HTML part.
HTML_ID="$(jq -r 'if type == "array" then ([.[] | select(.previewText != null)][0].databaseId // .[0].databaseId) else empty end' < "$OUT/messages-inbox-page1.json")"
if [ -n "$HTML_ID" ]; then
    fetch "message-body.json" "$API/messages/$HTML_ID/body"
    fetch "message-thread.json" "$API/messages/$HTML_ID/thread"
fi

# A body that carries an attachment. The attachment entries inside an envelope
# are a reduced shape -- id, fileName, mime, downloadUrl, mimeUrl -- and only
# the body endpoint returns the full one with size, cid, disposition, isImage
# and isCalendarEvent. Attachment is decoded from both, so both are recorded.
ATTACHMENT_MESSAGE_ID="$(jq -r 'if type == "array" then ([.[] | select((.attachments | length) > 0)][0].databaseId // empty) else empty end' < "$OUT/messages-inbox-page1.json")"
if [ -n "$ATTACHMENT_MESSAGE_ID" ]; then
    fetch "message-body-attachments.json" "$API/messages/$ATTACHMENT_MESSAGE_ID/body"
fi

# Small payloads with their own models: MailboxStats, Preference and the
# trusted-sender list, which arrives wrapped in the JsonResponse success
# envelope rather than as a bare array.
fetch "mailbox-stats.json" "$API/mailboxes/$MAILBOX_ID/stats"
fetch "preference-sort-order.json" "$API/preferences/sort-order"
fetch "trustedsenders.json" "$API/trustedsenders"

# Error shapes. These are the fixtures nobody has when they need them.
#
# A bad id on either route answers HTTP 403 with a body of exactly `[]`, not a 404 —
# DelegationService resolves the effective user before the controller runs, and an id that
# does not exist cannot be resolved to one the caller may see, so "gone" and "never yours"
# are the same answer. See docs/reference/api-payloads.md#what-a-missing-thing-actually-answers.
# Naming these "-not-found" would repeat the mistake this comment is fixing: the fixture
# names say what the server actually sent, not what the id turned out to mean.
fetch "error-mailbox-forbidden.json" "$API/mailboxes/99999999/stats"
fetch "error-message-forbidden.json" "$API/messages/99999999/body"
# A missing avatar is a genuine 404 with a zero-byte text/html body, not JSON — hence "raw"
# and the .txt extension rather than .json.
fetch "avatar-404.txt" "$API/avatars/image/nobody%40example.invalid" raw

# ===========================================================================
# v2 (WS-19): every WS-16 route, CardDAV/CalDAV, and the non-Mail OCS probes.
#
# Reads are fetched as-is. Mutating routes are recorded against SCRATCH OBJECTS
# the recorder creates and deletes in the same run (a tag, an alias, a mailbox,
# a draft, an outbox message, a text block, a quick action, an uploaded
# attachment, a self-signed S/MIME certificate), so a run leaves the account
# the way it found it — modulo one message sent BY the account TO ITSELF,
# which is the standing rule for send fixtures: never record a send to any
# address but the test account's own (docs/delivery/testing-strategy.md).
#
# Routes whose precondition the test server cannot meet (LLM processing off,
# ManageSieve disabled, notifications app absent, no MDN request on any
# message) still get their fixture: the honest error body the server sends,
# which is exactly what the client must decode in that situation.
# ===========================================================================

NOW="$(date +%s)"

echo
echo "-- accounts"
fetch account-quota.json "$API/accounts/$ACCOUNT_ID/quota"
fetch account-test.json "$API/accounts/$ACCOUNT_ID/test"
req PATCH account-patch.json "$API/accounts/$ACCOUNT_ID" '{"order":0}'
req PUT account-signature.json "$API/accounts/$ACCOUNT_ID/signature" '{"signature":"Recorded fixture signature"}'
quiet PUT "$API/accounts/$ACCOUNT_ID/signature" '{"signature":null}'
# WS-39: the mail-server update, re-sending the account's own settings without passwords
# (the server keeps the stored ones). Its answer is a PARTIAL account — order, editorMode
# and the special-mailbox ids come back null — which is why SettingsCommands re-reads the
# account after it.
UPDATE_BODY="$(rawget "$API/accounts" | jq -c --argjson id "$ACCOUNT_ID" '.[] | select(.id == $id) | {accountName: .name, emailAddress, imapHost, imapPort, imapSslMode, imapUser, smtpHost, smtpPort, smtpSslMode, smtpUser}' 2>/dev/null || true)"
[ -n "$UPDATE_BODY" ] && req PUT account-updated.json "$API/accounts/$ACCOUNT_ID" "$UPDATE_BODY"
fetch account.json "$API/accounts/$ACCOUNT_ID"

echo "-- aliases"
post alias-created.json "$API/accounts/$ACCOUNT_ID/aliases" "{\"alias\":\"fixture-alias@$MAIL_DOMAIN\",\"aliasName\":\"Fixture Alias\"}"
ALIAS_ID="$(jq -r '.id // .data.id // empty' < "$LAST_RAW" 2>/dev/null || true)"
fetch aliases.json "$API/accounts/$ACCOUNT_ID/aliases"
if [ -n "$ALIAS_ID" ]; then
    req PUT alias-updated.json "$API/accounts/$ACCOUNT_ID/aliases/$ALIAS_ID" "{\"alias\":\"fixture-alias@$MAIL_DOMAIN\",\"aliasName\":\"Fixture Alias Renamed\"}"
    req PUT alias-signature.json "$API/accounts/$ACCOUNT_ID/aliases/$ALIAS_ID/signature" '{"signature":"Alias signature"}'
    # WS-21: the accounts index with an account signature and an alias signature both
    # set, so the mirror's "signatures come from the payload, never a blank" has a real
    # payload to be tested against. Restored to no signature straight after.
    quiet PUT "$API/accounts/$ACCOUNT_ID/signature" '{"signature":"Recorded fixture signature"}'
    fetch accounts-signatures.json "$API/accounts"
    quiet PUT "$API/accounts/$ACCOUNT_ID/signature" '{"signature":null}'
    req DELETE alias-deleted.json "$API/accounts/$ACCOUNT_ID/aliases/$ALIAS_ID"
else
    echo "  (alias lifecycle skipped — create returned no id)"
fi

echo "-- autoconfig (rate limited 5/60s; run at most once per minute)"
fetch autoconfig-ispdb.json "$API/autoconfig/ispdb/gmail.com/user%40gmail.com"
fetch autoconfig-mx.json "$API/autoconfig/mx/$(urlencode "$SELF_EMAIL")"
fetch autoconfig-test.json "$API/autoconfig/test?host=$IMAP_HOST&port=993"

# Message ids are re-listed here, immediately before use, and every route that
# only reads runs BEFORE anything that moves a message — a snooze renumbers the
# message's databaseId, and a request with the old id answers the delegation
# 403, which is an honest fixture but not the one these names promise.
echo "-- message routes"
FRESH_IDS="$(rawget "$API/messages?mailboxId=$MAILBOX_ID&view=singleton&limit=100")"
MID="$(printf '%s' "$FRESH_IDS" | jq -r 'if type == "array" then (.[0].databaseId // empty) else empty end' 2>/dev/null || true)"
MID_THREAD="$(printf '%s' "$FRESH_IDS" | jq -r 'if type == "array" then (.[1].databaseId // empty) else empty end' 2>/dev/null || true)"
if [ -n "$MID" ]; then
    fetch message-source.json "$API/messages/$MID/source"
    fetch message-export.eml "$API/messages/$MID/export" raw
    fetch message-itineraries.json "$API/messages/$MID/itineraries"
    fetch message-dkim.json "$API/messages/$MID/dkim"
    # LLM processing is off on the test server: these answer the honest body
    # the client decodes when the admin has not enabled it (204, empty).
    fetch thread-summary.json "$API/thread/$MID/summary"
    fetch thread-eventdata.json "$API/thread/$MID/eventdata"
    fetch message-smartreply.json "$API/messages/$MID/smartreply"
    # No message on the test account requests an MDN and none carries
    # List-Unsubscribe; both record the server's refusal, which is the shape
    # the client sees when the user asks for either on the wrong message.
    post message-mdn.json "$API/messages/$MID/mdn" '{}'
    post unsubscribe.json "$API/list/unsubscribe/$MID" '{}'
    post message-saved-to-files.json "$API/messages/$MID/file" '{"targetPath":"/"}'
else
    echo "  (message routes skipped — inbox is empty)"
fi

echo "-- tags"
post tag-created.json "$API/tags" '{"displayName":"Fixture tag","color":"#0082c9"}'
TAG_ID="$(jq -r '.id // .data.id // empty' < "$LAST_RAW" 2>/dev/null || true)"
TAG_LABEL="$(jq -r '.imapLabel // .data.imapLabel // empty' < "$LAST_RAW" 2>/dev/null || true)"
if [ -n "$TAG_ID" ]; then
    req PUT tag-updated.json "$API/tags/$TAG_ID" '{"displayName":"Fixture tag renamed","color":"#aa0000"}'
    if [ -n "$TAG_LABEL" ] && [ -n "$MID" ]; then
        req PUT message-tag-added.json "$API/messages/$MID/tags/$(urlencode "$TAG_LABEL")"
        req DELETE message-tag-removed.json "$API/messages/$MID/tags/$(urlencode "$TAG_LABEL")"
    fi
    req DELETE tag-deleted.json "$API/tags/$ACCOUNT_ID/delete/$TAG_ID"
else
    echo "  (tag lifecycle skipped — create returned no id)"
fi

echo "-- mailbox lifecycle (scratch folder; also the snooze destination)"
# Self-healing: a previous run that died mid-lifecycle leaves a scratch folder
# behind. Leftovers are swept first, and each run's folder carries the run's
# timestamp anyway — an IMAP folder the Mail cache no longer lists (so the
# sweep cannot see it) must not make this run's create collide with it.
sweep_scratch_mailboxes() {
    for OLD_ID in $(rawget "$API/mailboxes?accountId=$ACCOUNT_ID" | jq -r '.mailboxes[] | select(.name | test("^FixtureScratch")) | .databaseId' 2>/dev/null || true); do
        quiet DELETE "$API/mailboxes/$OLD_ID"
    done
}
sweep_scratch_mailboxes
# The space keeps the name under scrub_tracking's 24-character token length,
# so the fixture shows the real name rather than TRACKINGID.
SCRATCH_NAME="FixtureScratch $NOW"
post mailbox-created.json "$API/mailboxes" "{\"accountId\":$ACCOUNT_ID,\"name\":\"$SCRATCH_NAME\"}"
SCRATCH_ID="$(jq -r '.databaseId // empty' < "$LAST_RAW" 2>/dev/null || true)"
if [ -n "$SCRATCH_ID" ]; then
    if [ -n "$MID" ]; then
        post message-snoozed.json "$API/messages/$MID/snooze" "{\"unixTimestamp\":$((NOW + 3600)),\"destMailboxId\":$SCRATCH_ID}"
        # The move gives the message a new databaseId, and the new folder's
        # cache is cold — sync it, then address the message by its new id.
        quiet POST "$API/mailboxes/$SCRATCH_ID/sync" '{"ids":[],"init":true}'
        SNOOZED_ID="$(rawget "$API/messages?mailboxId=$SCRATCH_ID&view=singleton&limit=10" | jq -r '.[0].databaseId // empty' 2>/dev/null || true)"
        post message-unsnoozed.json "$API/messages/${SNOOZED_ID:-$MID}/unsnooze" '{}'
    fi
    if [ -n "$MID_THREAD" ]; then
        post thread-snoozed.json "$API/thread/$MID_THREAD/snooze" "{\"unixTimestamp\":$((NOW + 3600)),\"destMailboxId\":$SCRATCH_ID}"
        quiet POST "$API/mailboxes/$SCRATCH_ID/sync" '{"ids":[],"init":true}'
        SNOOZED_T="$(rawget "$API/messages?mailboxId=$SCRATCH_ID&view=singleton&limit=10" | jq -r '.[0].databaseId // empty' 2>/dev/null || true)"
        post thread-unsnoozed.json "$API/thread/${SNOOZED_T:-$MID_THREAD}/unsnooze" '{}'
    fi
    # Clearing deletes whatever is in the folder. A snoozed message whose
    # unsnooze failed would still be here; move it home before the clear.
    quiet POST "$API/mailboxes/$SCRATCH_ID/sync" '{"ids":[],"init":true}'
    for STRANDED in $(rawget "$API/messages?mailboxId=$SCRATCH_ID&view=singleton&limit=50" | jq -r 'if type == "array" then .[].databaseId else empty end' 2>/dev/null || true); do
        quiet POST "$API/messages/$STRANDED/move" "{\"destFolderId\":$MAILBOX_ID}"
    done
    post mailbox-read.json "$API/mailboxes/$SCRATCH_ID/read" '{}'
    post mailbox-cleared.json "$API/mailboxes/$SCRATCH_ID/clear" '{}'
    post mailbox-repaired.json "$API/mailboxes/$SCRATCH_ID/repair" '{}'
    req DELETE mailbox-sync-dropped.json "$API/mailboxes/$SCRATCH_ID/sync"
    # The IMAP rename gives the folder a NEW databaseId — the rename goes last,
    # and the delete takes its id from the PATCH response.
    req PATCH mailbox-patched.json "$API/mailboxes/$SCRATCH_ID" "{\"name\":\"${SCRATCH_NAME}Renamed\"}"
    RENAMED_ID="$(jq -r '.databaseId // empty' < "$LAST_RAW" 2>/dev/null || true)"
    req DELETE mailbox-deleted.json "$API/mailboxes/${RENAMED_ID:-$SCRATCH_ID}"
else
    echo "  (mailbox lifecycle skipped — create returned no id)"
fi
sweep_scratch_mailboxes

echo "-- drafts and outbox (sends go to the account's own address, never anywhere else)"
DRAFT_JSON="{\"accountId\":$ACCOUNT_ID,\"subject\":\"Fixture draft\",\"bodyPlain\":\"Recorded by the fixture recorder.\",\"bodyHtml\":\"\",\"editorBody\":\"\",\"isHtml\":false,\"smimeSign\":false,\"smimeEncrypt\":false,\"to\":[{\"label\":\"Self\",\"email\":\"$SELF_EMAIL\"}],\"cc\":[],\"bcc\":[],\"attachments\":[]}"
post draft-created.json "$API/drafts" "$DRAFT_JSON"
DRAFT_ID="$(jq -r '.id // .data.id // empty' < "$OUT/draft-created.json" 2>/dev/null || true)"
if [ -n "$DRAFT_ID" ]; then
    req PUT draft-updated.json "$API/drafts/$DRAFT_ID" "$(printf '%s' "$DRAFT_JSON" | jq -c '.subject = "Fixture draft updated" | .failed = false')"
fi
post draft-second.tmp.json "$API/drafts" "$DRAFT_JSON"
DRAFT2_ID="$(jq -r '.id // .data.id // empty' < "$OUT/draft-second.tmp.json" 2>/dev/null || true)"
rm -f "$OUT/draft-second.tmp.json"
if [ -n "$DRAFT2_ID" ]; then
    post draft-moved.json "$API/drafts/move/$DRAFT2_ID" '{}'
fi
post draft-third.tmp.json "$API/drafts" "$DRAFT_JSON"
DRAFT3_ID="$(jq -r '.id // .data.id // empty' < "$OUT/draft-third.tmp.json" 2>/dev/null || true)"
rm -f "$OUT/draft-third.tmp.json"
if [ -n "$DRAFT3_ID" ]; then
    post outbox-from-draft.json "$API/outbox/from-draft/$DRAFT3_ID" "{\"sendAt\":$((NOW + 86400))}"
    OB_FD="$(jq -r '.id // .data.id // empty' < "$OUT/outbox-from-draft.json" 2>/dev/null || true)"
fi
OUTBOX_JSON="$(printf '%s' "$DRAFT_JSON" | jq -c ". + {\"subject\":\"Fixture outbox message\",\"sendAt\":$((NOW + 86400))} | del(.attachments) + {\"attachments\":[]}")"
post outbox-created.json "$API/outbox" "$OUTBOX_JSON"
OB1="$(jq -r '.id // .data.id // empty' < "$OUT/outbox-created.json" 2>/dev/null || true)"
fetch outbox.json "$API/outbox"
if [ -n "$OB1" ]; then
    req PUT outbox-updated.json "$API/outbox/$OB1" "$(printf '%s' "$OUTBOX_JSON" | jq -c '.subject = "Fixture outbox updated"')"
    fetch outbox-message.json "$API/outbox/$OB1"
fi
if [ -n "${OB_FD:-}" ]; then
    # The one real send of the run — to the account itself (see the rule above).
    post outbox-sent.json "$API/outbox/$OB_FD" '{}'
fi
if [ -n "$OB1" ]; then
    req DELETE outbox-deleted.json "$API/outbox/$OB1"
fi
# WS-21: the outbox once this run's scratch messages are gone — what the 60 s poll reads
# when it is about to stop.
fetch outbox-drained.json "$API/outbox"
if [ -n "$DRAFT_ID" ]; then
    req DELETE draft-deleted.json "$API/drafts/$DRAFT_ID"
fi
# The moved draft now sits in the IMAP drafts folder; a run must not leave one
# behind per invocation, so it is deleted through the message route.
DRAFTS_MAILBOX_ID="$(rawget "$API/mailboxes?accountId=$ACCOUNT_ID" | jq -r '[.mailboxes[] | select(.specialRole == "drafts")][0].databaseId // empty' 2>/dev/null || true)"
if [ -n "$DRAFTS_MAILBOX_ID" ]; then
    quiet POST "$API/mailboxes/$DRAFTS_MAILBOX_ID/sync" '{"ids":[],"init":true}'
    for STALE_DRAFT in $(rawget "$API/messages?mailboxId=$DRAFTS_MAILBOX_ID&view=singleton&limit=50" | jq -r '.[] | select(.subject | startswith("Fixture draft")) | .databaseId' 2>/dev/null || true); do
        quiet DELETE "$API/messages/$STALE_DRAFT"
    done
fi

echo "-- attachment upload (multipart), and a self-send that carries it"
ATT_FILE="$(mktemp)"
printf 'WS19 fixture attachment payload\n' > "$ATT_FILE"
post_multipart attachment-uploaded.json "$API/attachments" -F "attachment=@$ATT_FILE;filename=fixture.txt;type=text/plain"
LOCAL_ATTACHMENT="$(jq -c '. // empty' < "$LAST_RAW" 2>/dev/null || true)"
rm -f "$ATT_FILE"
# Sending the upload to the account itself is what puts a message WITH an
# attachment into the inbox — the attachment body shape, the zip download and
# save-to-Files have nothing to answer otherwise. It is also the HTML message:
# real markup, so the html route has something to answer. The subject carries
# the run's timestamp so the poll below finds THIS run's message, not a
# previous run's.
if [ -n "$LOCAL_ATTACHMENT" ] && [ "$LOCAL_ATTACHMENT" != "null" ]; then
    ATT_SUBJECT="Fixture attachment message $NOW"
    OUTBOX_ATT_JSON="$(printf '%s' "$DRAFT_JSON" | jq -c --argjson att "$LOCAL_ATTACHMENT" --arg subject "$ATT_SUBJECT" \
        '.subject = $subject | .attachments = [$att] | .isHtml = true
        | .bodyHtml = "<p>Recorded by the <strong>fixture recorder</strong>.</p><ul><li>one</li><li>two</li></ul><p><a href=\"https://example.com/\">A link</a></p>"
        | .editorBody = .bodyHtml')"
    ATT_OB_ID="$(curl -sS -u "$LOGIN:$PASSWORD" -H 'OCS-APIRequest: true' -H 'Accept: application/json' -H 'Content-Type: application/json' -d "$OUTBOX_ATT_JSON" "$API/outbox" | jq -r '.id // .data.id // empty' 2>/dev/null || true)"
    if [ -n "$ATT_OB_ID" ]; then
        quiet POST "$API/outbox/$ATT_OB_ID"
        # SMTP round trip: poll the inbox for this run's message.
        ATT_MSG_ID=""
        for _ in 1 2 3 4 5 6 7 8; do
            sleep 3
            quiet POST "$API/mailboxes/$MAILBOX_ID/sync" '{"ids":[],"init":true}'
            ATT_MSG_ID="$(rawget "$API/messages?mailboxId=$MAILBOX_ID&view=singleton&limit=50" | jq -r --arg subject "$ATT_SUBJECT" '[.[] | select(.subject == $subject)][0].databaseId // empty' 2>/dev/null || true)"
            [ -n "$ATT_MSG_ID" ] && break
        done
        if [ -n "$ATT_MSG_ID" ]; then
            fetch message-body-attachments.json "$API/messages/$ATT_MSG_ID/body"
            FULL_ATT_ID="$(jq -r '.attachments[0].id // empty' < "$LAST_RAW" 2>/dev/null || true)"
            fetch message-html-plain.html "$API/messages/$ATT_MSG_ID/html?plain=true" raw
            fetch message-attachments.zip "$API/messages/$ATT_MSG_ID/attachments" bin
            if [ -n "$FULL_ATT_ID" ]; then
                post attachment-saved-to-files.json "$API/messages/$ATT_MSG_ID/attachment/$FULL_ATT_ID" '{"targetPath":"/"}'
            fi
        else
            echo "  (attachment message never arrived — html, zip and save-to-Files not recorded)"
        fi
    fi
fi

echo "-- a remote-content HTML self-send (the rewriter's subject matter)"
# The attachment message above is deliberately small. The message-view rewriter
# needs what real marketing mail carries, and nothing in a fresh test inbox
# guarantees one: remote images with their own inline style, a 1x1 tracking
# pixel, a <style> block that @imports a stylesheet from a fourth host, several
# anchors onto two click-tracker URLs. So this run sends one to the account
# itself. The markup goes out as the author wrote it; what is recorded is what
# the server's sanitiser makes of it — blocked-image placeholders, proxied
# data-original-src URLs (hmac scrubbed), the pixel's URL dropped. The envelope
# is recorded beside it so a test can seed the same message the body belongs to.
REMOTE_HTML="$(cat <<'HTML'
<html><head><style type="text/css">
@import url(https://fonts.example.org/css/brand-fonts.css);
.preheader { display: none !important; }
.mobile-only { display: none !important; }
@media only screen and (max-width: 480px) { .desktop-only { display: none !important; } }
</style></head><body>
<div class="preheader">The autumn collection is here.</div>
<table width="600" cellpadding="0" cellspacing="0" border="0"><tr><td>
<a href="https://click.example.net/l/shop"><img alt="Brand logo" title="Brand logo" src="https://images.example.net/brand/logo.png" width="600" style="display:block;text-decoration:none;height:auto;font-size:13px;width:100%;"></a>
<img alt="The autumn collection" title="The autumn collection" src="https://images.example.net/campaign/hero.jpg" width="600" style="display:block;text-decoration:none;height:auto;font-size:13px;width:100%;">
<img alt="Scarves" title="Scarves" src="https://images.example.net/campaign/scarves.jpg" width="600" style="display:block;text-decoration:none;height:auto;font-size:13px;width:100%;">
<img alt="Hoodies" title="Hoodies" src="https://images.example.net/campaign/hoodies.jpg" width="600" style="display:block;text-decoration:none;height:auto;font-size:13px;width:100%;">
<img alt="Gloves" title="Gloves" src="https://images.example.net/campaign/gloves.jpg" width="600" style="display:block;text-decoration:none;height:auto;font-size:13px;width:100%;">
<img alt="Every purchase plants a tree" title="Every purchase plants a tree" src="https://images.example.net/campaign/purpose.jpg" width="600" style="display:block;text-decoration:none;height:auto;font-size:13px;width:100%;">
<p class="desktop-only"><a style="color:#f1a7a5;text-decoration:underline;" href="https://click.example.net/l/shop">Shop the collection</a></p>
<p class="mobile-only"><a style="color:#f1a7a5;text-decoration:underline;" href="https://click.example.net/l/shop">Hoodies</a> and <a style="color:#f1a7a5;text-decoration:underline;" href="https://click.example.net/l/shop">Scarves</a></p>
<p>
<img alt="Facebook" src="https://images.example.net/social/facebook_96.png" width="32" style="width:32px;">
<img alt="Instagram" src="https://images.example.net/social/instagram_96.png" width="32" style="width:32px;">
<img alt="Mastodon" src="https://images.example.net/social/mastodon_96.png" width="32" style="width:32px;">
</p>
<p><a class="unsubscribe-link" style="color:#f1a7a5;font-weight:normal;text-decoration:underline;" href="https://click.example.net/p/unsubscribe">Unsubscribe</a></p>
<img src="https://track.example.net/open.gif" alt="" width="1" height="1" border="0" style="height:1px;width:1px;border-width:0;margin:0;padding:0;">
</td></tr></table>
</body></html>
HTML
)"
REMOTE_SUBJECT="Fixture remote images message $NOW"
OUTBOX_REMOTE_JSON="$(printf '%s' "$DRAFT_JSON" | jq -c --arg html "$REMOTE_HTML" --arg subject "$REMOTE_SUBJECT" \
    '.subject = $subject | .isHtml = true | .bodyPlain = "" | .bodyHtml = $html | .editorBody = $html')"
REMOTE_OB_ID="$(curl -sS -u "$LOGIN:$PASSWORD" -H 'OCS-APIRequest: true' -H 'Accept: application/json' -H 'Content-Type: application/json' -d "$OUTBOX_REMOTE_JSON" "$API/outbox" | jq -r '.id // .data.id // empty' 2>/dev/null || true)"
if [ -n "$REMOTE_OB_ID" ]; then
    quiet POST "$API/outbox/$REMOTE_OB_ID"
    REMOTE_MSG_ID=""
    for _ in 1 2 3 4 5 6 7 8; do
        sleep 3
        quiet POST "$API/mailboxes/$MAILBOX_ID/sync" '{"ids":[],"init":true}'
        REMOTE_MSG_ID="$(rawget "$API/messages?mailboxId=$MAILBOX_ID&view=singleton&limit=50" | jq -r --arg subject "$REMOTE_SUBJECT" '[.[] | select(.subject == $subject)][0].databaseId // empty' 2>/dev/null || true)"
        [ -n "$REMOTE_MSG_ID" ] && break
    done
    if [ -n "$REMOTE_MSG_ID" ]; then
        fetch message-remote-images-envelope.json "$API/messages/$REMOTE_MSG_ID"
        fetch message-html-remote-images.html "$API/messages/$REMOTE_MSG_ID/html?plain=true" raw
    else
        echo "  (remote-images message never arrived — its html and envelope not recorded)"
    fi
fi

echo "-- S/MIME certificates (multipart; a throwaway self-signed certificate)"
if command -v openssl >/dev/null 2>&1; then
    CERT_DIR="$(mktemp -d)"
    openssl req -x509 -newkey rsa:2048 -keyout "$CERT_DIR/key.pem" -out "$CERT_DIR/cert.pem" \
        -days 2 -nodes -subj "/CN=Fixture User/emailAddress=$SELF_EMAIL" >/dev/null 2>&1
    post_multipart smime-certificate-created.json "$API/smime/certificates" \
        -F "certificate=@$CERT_DIR/cert.pem" -F "privateKey=@$CERT_DIR/key.pem"
    CERT_ID="$(jq -r '.id // .data.id // empty' < "$OUT/smime-certificate-created.json" 2>/dev/null || true)"
    fetch smime-certificates.json "$API/smime/certificates"
    if [ -n "$CERT_ID" ]; then
        req PUT account-smime-certificate.json "$API/accounts/$ACCOUNT_ID/smime-certificate" "{\"smimeCertificateId\":$CERT_ID}"
        quiet PUT "$API/accounts/$ACCOUNT_ID/smime-certificate" '{"smimeCertificateId":null}'
        req DELETE smime-certificate-deleted.json "$API/smime/certificates/$CERT_ID"
    fi
    rm -rf "$CERT_DIR"
else
    fetch smime-certificates.json "$API/smime/certificates"
    echo "  (openssl not found — certificate import/link/delete not recorded)"
fi

echo "-- preferences, trusted senders, internal addresses"
req PUT preference-saved.json "$API/preferences/sort-order" '{"key":"sort-order","value":"newest"}'
req PUT trusted-sender-added.json "$API/trustedsenders/example.org?type=domain"
# WS-21: the list with one domain and one individual entry, so both kinds the mirror
# keeps apart are in a recording. The individual is in another domain on purpose: the
# server leaves an address out of the listing while its domain is trusted (measured).
# Scratch entries, removed straight after.
quiet PUT "$API/trustedsenders/$(urlencode "fixture-sender@example.net")?type=individual"
fetch trustedsenders-populated.json "$API/trustedsenders"
quiet DELETE "$API/trustedsenders/$(urlencode "fixture-sender@example.net")?type=individual"
req DELETE trusted-sender-removed.json "$API/trustedsenders/example.org?type=domain"
fetch internal-addresses.json "$API/internalAddress"
req PUT internal-address-created.json "$API/internalAddress/example.org?type=domain"
fetch internal-addresses-populated.json "$API/internalAddress"
req DELETE internal-address-deleted.json "$API/internalAddress/example.org?type=domain"

echo "-- sieve, filters, out of office (ManageSieve is off on the test server; errors are the honest shape)"
req PUT sieve-account-updated.json "$API/sieve/account/$ACCOUNT_ID" '{"sieveEnabled":false,"sieveHost":"","sievePort":4190,"sieveUser":"","sievePassword":"","sieveSslMode":"none"}'
fetch sieve-active.json "$API/sieve/active/$ACCOUNT_ID"
# A 422 needs ManageSieve on, which the test server's account is not. Scratch
# lifecycle (ADR-0080): enable it against the account's own IMAP host with
# an empty sieveUser (the server then reuses the IMAP credentials), send one
# script that does not parse, and switch it off again whatever happened.
SIEVE_HOST="$(rawget "$API/accounts" | jq -r --argjson id "$ACCOUNT_ID" '.[] | select(.id == $id) | .imapHost // empty' 2>/dev/null || true)"
if [ -n "$SIEVE_HOST" ] && nc -z -G 5 "$SIEVE_HOST" 4190 >/dev/null 2>&1; then
    quiet PUT "$API/sieve/account/$ACCOUNT_ID" "{\"sieveEnabled\":true,\"sieveHost\":\"$SIEVE_HOST\",\"sievePort\":4190,\"sieveUser\":\"\",\"sievePassword\":\"\",\"sieveSslMode\":\"tls\"}"
    req PUT error-sieve-script-422.json "$API/sieve/active/$ACCOUNT_ID" '{"script":"require [\"fileinto\"];\nthis is not sieve;\n"}'
    # WS-21: what the server-state mirror reads from an account with Sieve on — the
    # account entry carrying the Sieve settings, the active script, the parsed filters and
    # the out-of-office state.
    fetch accounts-sieve-enabled.json "$API/accounts"
    fetch sieve-active-enabled.json "$API/sieve/active/$ACCOUNT_ID"
    fetch filters-enabled.json "$API/filter/$ACCOUNT_ID"
    fetch out-of-office-enabled.json "$API/out-of-office/$ACCOUNT_ID"
    quiet PUT "$API/sieve/account/$ACCOUNT_ID" '{"sieveEnabled":false,"sieveHost":"","sievePort":4190,"sieveUser":"","sievePassword":"","sieveSslMode":"none"}'
else
    echo "  (no ManageSieve on the account's IMAP host — error-sieve-script-422.json not recorded)"
fi
# Both filter routes answer an HTTP 500 HTML page on this server (uncaught
# exception when ManageSieve is disabled) — recorded under names that say so.
fetch error-filter-500.html "$API/filter/$ACCOUNT_ID" raw
req PUT error-filter-put-500.html "$API/filter/$ACCOUNT_ID" '{"filters":[]}'
fetch out-of-office.json "$API/out-of-office/$ACCOUNT_ID"
post out-of-office-updated.json "$API/out-of-office/$ACCOUNT_ID" '{"enabled":false,"start":null,"end":null,"subject":"","message":""}'
post out-of-office-follow-system.json "$API/out-of-office/$ACCOUNT_ID/follow-system" '{}'

echo "-- follow-up reminders"
post follow-up-check.json "$API/follow-up/check-message-ids" "{\"messageIds\":$KNOWN_IDS}"

echo "-- quick actions"
post quick-action-created.json "$API/quick-actions" "{\"name\":\"Fixture action\",\"accountId\":$ACCOUNT_ID}"
QA_ID="$(jq -r '.id // .data.id // empty' < "$OUT/quick-action-created.json" 2>/dev/null || true)"
if [ -n "$QA_ID" ]; then
    post action-step-created.json "$API/action-step" "{\"name\":\"markAsRead\",\"order\":1,\"actionId\":$QA_ID}"
    STEP_ID="$(jq -r '.id // .data.id // empty' < "$OUT/action-step-created.json" 2>/dev/null || true)"
    if [ -n "$STEP_ID" ]; then
        req PUT action-step-updated.json "$API/action-step/$STEP_ID" '{"name":"markAsUnread","order":1}'
    fi
    req PUT quick-action-updated.json "$API/quick-actions/$QA_ID" '{"name":"Fixture action renamed"}'
    fetch quick-actions.json "$API/quick-actions"
    if [ -n "$STEP_ID" ]; then
        req DELETE action-step-deleted.json "$API/action-step/$STEP_ID"
    fi
    req DELETE quick-action-deleted.json "$API/quick-actions/$QA_ID"
else
    fetch quick-actions.json "$API/quick-actions"
    echo "  (quick-action lifecycle skipped — create returned no id)"
fi

echo "-- text blocks"
post text-block-created.json "$API/textBlocks" '{"title":"Fixture block","content":"Recorded by the fixture recorder."}'
TB_ID="$(jq -r '.id // .data.id // empty' < "$OUT/text-block-created.json" 2>/dev/null || true)"
if [ -n "$TB_ID" ]; then
    req PUT text-block-updated.json "$API/textBlocks/$TB_ID" '{"title":"Fixture block renamed","content":"Updated content."}'
    post text-block-share-created.json "$API/textBlockshares" "{\"textBlockId\":$TB_ID,\"shareWith\":\"admin\",\"type\":\"group\"}"
    fetch text-block-shares.json "$API/textBlocks/$TB_ID/shares"
    fetch text-blocks.json "$API/textBlocks"
    fetch text-block-shares-all.json "$API/textBlockshares"
    req DELETE text-block-share-deleted.json "$API/textBlockshares/$TB_ID?shareWith=admin"
    req DELETE text-block-deleted.json "$API/textBlocks/$TB_ID"
else
    fetch text-blocks.json "$API/textBlocks"
    echo "  (text-block lifecycle skipped — create returned no id)"
fi

echo "-- account create refusals (WS-40; deliberately wrong credentials, so nothing is created)"
# CouldNotConnectException's fail envelope: the account form's §1.5 strings key off
# data.error and data.service. Create is rate limited, so only two are recorded.
WS40_BODY() {
    jq -nc --arg h "$1" --arg u "ws40-probe@$MAIL_DOMAIN" '{accountName:"WS40 probe",emailAddress:$u,
        imapHost:$h,imapPort:993,imapSslMode:"ssl",imapUser:$u,imapPassword:"wrong-password",
        smtpHost:$h,smtpPort:587,smtpSslMode:"tls",smtpUser:$u,smtpPassword:"wrong-password"}'
}
post error-account-create-wrong-password.json "$API/accounts" "$(WS40_BODY "$IMAP_HOST")"
post error-account-create-unreachable.json "$API/accounts" "$(WS40_BODY no-such-host.invalid)"

echo "-- delegation (a second server user; self-delegation for the refusal)"
# The server refuses self-delegation — that refusal is its own fixture.
post error-delegation-self.json "$API/delegations/$ACCOUNT_ID" "{\"userId\":\"$LOGIN\"}"
DELEGATE="$(rawget "$SERVER/ocs/v2.php/cloud/users" | jq -r --arg me "$LOGIN" '[.ocs.data.users[]? | select(. != $me)][0] // empty' 2>/dev/null || true)"
if [ -n "$DELEGATE" ]; then
    # A grant left by a dead run would make the create collide.
    quiet DELETE "$API/delegations/$ACCOUNT_ID/$DELEGATE"
    post delegation-created.json "$API/delegations/$ACCOUNT_ID" "{\"userId\":\"$DELEGATE\"}"
    fetch delegations.json "$API/delegations/$ACCOUNT_ID"
    req DELETE delegation-deleted.json "$API/delegations/$ACCOUNT_ID/$DELEGATE"
else
    fetch delegations.json "$API/delegations/$ACCOUNT_ID"
    echo "  (delegation lifecycle skipped — no second user on this server)"
fi

echo "-- oauth state"
post oauth-state.json "$API/oauth/state" "{\"accountId\":$ACCOUNT_ID}"
# The state token is a signed secret; the shape is the fixture, the value is not.
OAUTH_TMP="$(mktemp)"
sed -E 's#"state": *"[^"]*"#"state": "REDACTED"#' "$OUT/oauth-state.json" > "$OAUTH_TMP" && mv "$OAUTH_TMP" "$OUT/oauth-state.json"

# ---------------------------------------------------------------------------
# CardDAV / CalDAV (WS-17).
#
# The .vcf and .ics fixtures are byte-precise: WS-17's round-trip tests parse
# and re-serialise them and compare bytes, so they pass through scrub_identity
# only (plain sed, real identity only, server line folding preserved — no jq,
# no tracking pass, no blanket address rewrite). The recorder assumes the
# default addressbook holds the two
# non-trivial contacts named *alice* and *bob* and the default calendar holds
# a *standup* event and a *todo* task — synthetic objects, kept on the test
# server precisely so this script can re-record them.
# ---------------------------------------------------------------------------

echo "-- DAV: principal discovery"
DAVROOT="$SERVER/remote.php/dav"
dav dav-current-user-principal.xml PROPFIND "$DAVROOT/" 0 \
    '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:current-user-principal/></d:prop></d:propfind>'
dav dav-principal-home-sets.xml PROPFIND "$DAVROOT/principals/users/$LOGIN/" 0 \
    '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav" xmlns:cal="urn:ietf:params:xml:ns:caldav"><d:prop><d:displayname/><card:addressbook-home-set/><cal:calendar-home-set/></d:prop></d:propfind>'
dav dav-addressbooks-depth1.xml PROPFIND "$DAVROOT/addressbooks/users/$LOGIN/" 1 \
    '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:cs="http://calendarserver.org/ns/" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:prop><d:resourcetype/><d:displayname/><cs:getctag/><d:sync-token/><card:supported-address-data/></d:prop></d:propfind>'

echo "-- DAV: sync-collection (temp contacts arrange one changed and one removed entry)"
AB_URL="$DAVROOT/addressbooks/users/$LOGIN/contacts"
V_REMOVED="$(printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ws19-temp-removed\r\nFN:WS19 Temp Removed\r\nEMAIL;TYPE=HOME:temp-removed@example.org\r\nEND:VCARD\r\n')"
V_CHANGED="$(printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ws19-temp-changed\r\nFN:WS19 Temp Changed\r\nEMAIL;TYPE=WORK:temp-changed@example.org\r\nEND:VCARD\r\n')"
rawdav PUT "$AB_URL/ws19-temp-removed.vcf" '' "$V_REMOVED" 'text/vcard; charset=utf-8' >/dev/null
SYNC_PROPS='<d:sync-level>1</d:sync-level><d:prop><d:getetag/></d:prop>'
dav dav-sync-initial.xml REPORT "$AB_URL/" 0 \
    '<?xml version="1.0"?><d:sync-collection xmlns:d="DAV:"><d:sync-token/>'"$SYNC_PROPS"'</d:sync-collection>'
SYNC_TOKEN="$(grep -o '<d:sync-token>[^<]*</d:sync-token>' "$OUT/dav-sync-initial.xml" | head -1 | sed -E 's#</?d:sync-token>##g' || true)"
dav_headers dav-put-contact-response.txt PUT "$AB_URL/ws19-temp-changed.vcf" "$V_CHANGED" 'text/vcard; charset=utf-8'
rawdav DELETE "$AB_URL/ws19-temp-removed.vcf" >/dev/null
if [ -n "$SYNC_TOKEN" ]; then
    dav dav-sync-incremental.xml REPORT "$AB_URL/" 0 \
        '<?xml version="1.0"?><d:sync-collection xmlns:d="DAV:"><d:sync-token>'"$SYNC_TOKEN"'</d:sync-token>'"$SYNC_PROPS"'</d:sync-collection>'
else
    echo "  (dav-sync-incremental skipped — no sync token in the initial response)"
fi
# Truncation: sabre answers HTTP 207 whose last d:response carries an inline
# "HTTP/1.1 507 Insufficient Storage" status plus a valid sync-token — the
# top-level status does NOT become 507.
dav dav-sync-truncated.xml REPORT "$AB_URL/" 0 \
    '<?xml version="1.0"?><d:sync-collection xmlns:d="DAV:"><d:sync-token/>'"$SYNC_PROPS"'<d:limit><d:nresults>1</d:nresults></d:limit></d:sync-collection>'
rawdav DELETE "$AB_URL/ws19-temp-changed.vcf" >/dev/null

echo "-- DAV: contacts (verbatim vCards and multiget)"
VCF_HREFS="$(rawdav PROPFIND "$AB_URL/" 1 '<d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>' | grep -o '<d:href>[^<]*\.vcf</d:href>' | sed -E 's#</?d:href>##g' || true)"
ALICE_HREF="$(printf '%s\n' "$VCF_HREFS" | grep -i alice | head -1 || true)"
BOB_HREF="$(printf '%s\n' "$VCF_HREFS" | grep -i bob | head -1 || true)"
[ -n "$ALICE_HREF" ] || ALICE_HREF="$(printf '%s\n' "$VCF_HREFS" | sed -n 1p)"
[ -n "$BOB_HREF" ] || BOB_HREF="$(printf '%s\n' "$VCF_HREFS" | sed -n 2p)"
if [ -n "$ALICE_HREF" ] && [ -n "$BOB_HREF" ]; then
    dav contact-alice.vcf GET "$SERVER$ALICE_HREF"
    dav contact-bob.vcf GET "$SERVER$BOB_HREF"
    dav dav-addressbook-multiget.xml REPORT "$AB_URL/" 1 \
        '<?xml version="1.0"?><card:addressbook-multiget xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:prop><d:getetag/><card:address-data/></d:prop><d:href>'"$ALICE_HREF"'</d:href><d:href>'"$BOB_HREF"'</d:href></card:addressbook-multiget>'
else
    echo "  (contacts skipped — fewer than two .vcf in $AB_URL)"
fi

echo "-- DAV: calendars"
CAL_HOME="$DAVROOT/calendars/$LOGIN"
dav dav-calendars-depth1.xml PROPFIND "$CAL_HOME/" 1 \
    '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:cs="http://calendarserver.org/ns/" xmlns:cal="urn:ietf:params:xml:ns:caldav"><d:prop><d:resourcetype/><d:displayname/><cs:getctag/><d:sync-token/><cal:supported-calendar-component-set/></d:prop></d:propfind>'

echo "-- DAV: WS-24 listings (the properties ContactsSync and CalendarListSync request)"
# Exactly the PROPFIND bodies NCMailSync sends, so a parse test reads what the
# sync reads. A scratch book is created first and disabled (oc:enabled=0), so
# the listing carries a disabled book next to the read-only, system-owned
# "Accounts" book; deleted right after.
WS24_AB_PROPS='<d:prop><d:resourcetype/><d:displayname/><d:sync-token/><d:current-user-privilege-set/><o:enabled/><o:read-only/><o:owner-principal/></d:prop>'
WS24_TMP_AB="$DAVROOT/addressbooks/users/$LOGIN/ws24-temp-disabled"
rawdav MKCOL "$WS24_TMP_AB/" '' '<?xml version="1.0"?><d:mkcol xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:set><d:prop><d:resourcetype><d:collection/><card:addressbook/></d:resourcetype><d:displayname>WS24 Temp Disabled</d:displayname></d:prop></d:set></d:mkcol>' >/dev/null
rawdav PROPPATCH "$WS24_TMP_AB/" '' '<?xml version="1.0"?><d:propertyupdate xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns"><d:set><d:prop><o:enabled>0</o:enabled></d:prop></d:set></d:propertyupdate>' >/dev/null
dav dav-addressbooks-ws24.xml PROPFIND "$DAVROOT/addressbooks/users/$LOGIN/" 1 \
    '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns">'"$WS24_AB_PROPS"'</d:propfind>'
rawdav DELETE "$WS24_TMP_AB/" >/dev/null
dav dav-calendars-ws24.xml PROPFIND "$CAL_HOME/" 1 \
    '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns" xmlns:cal="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/"><d:prop><d:resourcetype/><d:displayname/><d:current-user-privilege-set/><cal:supported-calendar-component-set/><a:calendar-color/><a:calendar-order/><o:read-only/><o:owner-principal/></d:prop></d:propfind>'
# Nextcloud answers schedule-default-calendar-URL on the principal, not on the
# schedule inbox where RFC 6638 puts it (measured: the inbox answers 404).
dav dav-principal-schedule-default.xml PROPFIND "$DAVROOT/principals/users/$LOGIN/" 0 \
    '<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav"><d:prop><cal:schedule-default-calendar-URL/></d:prop></d:propfind>'

echo "-- DAV: WS-24 concurrent-edit lifecycle (scratch book ws24-temp-merge, deleted after)"
# One card PUT three times, as a second client would: the base, then a different-field edit
# (TEL), then a same-field edit (EMAIL). Each version is captured by a one-href multiget —
# the request the 412 recovery sends — so the merge tests run on server-normalised text.
# The empty book's first sync-collection is the "nothing in here" answer.
WS24_MERGE_AB="$DAVROOT/addressbooks/users/$LOGIN/ws24-temp-merge"
WS24_CARD="$WS24_MERGE_AB/ws24-merge.vcf"
WS24_CARD_HREF="${WS24_CARD#$SERVER}"
WS24_MULTIGET='<?xml version="1.0"?><card:addressbook-multiget xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:prop><d:getetag/><card:address-data/></d:prop><d:href>'"$WS24_CARD_HREF"'</d:href></card:addressbook-multiget>'
rawdav MKCOL "$WS24_MERGE_AB/" '' '<?xml version="1.0"?><d:mkcol xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:set><d:prop><d:resourcetype><d:collection/><card:addressbook/></d:resourcetype><d:displayname>WS24 Temp Merge</d:displayname></d:prop></d:set></d:mkcol>' >/dev/null
dav dav-sync-empty.xml REPORT "$WS24_MERGE_AB/" 0 \
    '<?xml version="1.0"?><d:sync-collection xmlns:d="DAV:"><d:sync-token/>'"$SYNC_PROPS"'</d:sync-collection>'
rawdav PUT "$WS24_CARD" '' "$(printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ws24-merge\r\nFN:WS24 Merge\r\nN:Merge;WS24;;;\r\nEMAIL;TYPE=WORK:merge-base@example.org\r\nTEL;TYPE=CELL:+1 555 0100\r\nNOTE:base\r\nEND:VCARD\r\n')" 'text/vcard; charset=utf-8' >/dev/null
dav dav-ws24-merge-base.xml REPORT "$WS24_MERGE_AB/" 1 "$WS24_MULTIGET"
# A book without a sync-token ("Recently contacted" answers sync-collection with 415
# ReportNotSupported) is mirrored from a Depth-1 ETag listing; this is that listing's shape.
dav dav-ws24-merge-etags.xml PROPFIND "$WS24_MERGE_AB/" 1 \
    '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>'
rawdav PUT "$WS24_CARD" '' "$(printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ws24-merge\r\nFN:WS24 Merge\r\nN:Merge;WS24;;;\r\nEMAIL;TYPE=WORK:merge-base@example.org\r\nTEL;TYPE=CELL:+1 555 0199\r\nNOTE:base\r\nEND:VCARD\r\n')" 'text/vcard; charset=utf-8' >/dev/null
dav dav-ws24-merge-server-tel.xml REPORT "$WS24_MERGE_AB/" 1 "$WS24_MULTIGET"
rawdav PUT "$WS24_CARD" '' "$(printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ws24-merge\r\nFN:WS24 Merge\r\nN:Merge;WS24;;;\r\nEMAIL;TYPE=WORK:merge-web@example.org\r\nTEL;TYPE=CELL:+1 555 0199\r\nNOTE:base\r\nEND:VCARD\r\n')" 'text/vcard; charset=utf-8' >/dev/null
dav dav-ws24-merge-server-email.xml REPORT "$WS24_MERGE_AB/" 1 "$WS24_MULTIGET"
dav dav-ws24-merge-sync.xml REPORT "$WS24_MERGE_AB/" 0 \
    '<?xml version="1.0"?><d:sync-collection xmlns:d="DAV:"><d:sync-token/>'"$SYNC_PROPS"'</d:sync-collection>'
# A token the server never issued: 403 + Sabre\DAV\Exception\InvalidSyncToken (measured).
dav dav-error-invalid-sync-token.xml REPORT "$WS24_MERGE_AB/" 0 \
    '<?xml version="1.0"?><d:sync-collection xmlns:d="DAV:"><d:sync-token>ws24-not-a-token</d:sync-token>'"$SYNC_PROPS"'</d:sync-collection>'
rawdav DELETE "$WS24_MERGE_AB/" >/dev/null

echo "-- DAV: WS-35 favourites and social avatar (scratch book ws35-temp-fav, deleted after)"
# Web Contacts' favourite is the WebDAV dead property {http://nextcloud.com/ns}favorite on
# the card resource, not a vCard property (cdav-library `_exposeProperty("favorite", NEXTCLOUD)`).
# Measured: the PROPPATCH moves neither the card ETag nor the book sync-token, so the mirror
# lists favourites with a Depth-1 PROPFIND each pass (ADR-0092). Bodies are exactly what
# DAVRequestBody sends. Two cards: one favourited, one plain with a Gravatar profile.
WS35_AB="$DAVROOT/addressbooks/users/$LOGIN/ws35-temp-fav"
WS35_NS='xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav" xmlns:cal="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.com/ns"'
rawdav MKCOL "$WS35_AB/" '' '<?xml version="1.0"?><d:mkcol xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:set><d:prop><d:resourcetype><d:collection/><card:addressbook/></d:resourcetype><d:displayname>WS35 Temp Fav</d:displayname></d:prop></d:set></d:mkcol>' >/dev/null
rawdav PUT "$WS35_AB/ws35-fav.vcf" '' "$(printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ws35-fav\r\nFN:WS35 Favourite\r\nN:Favourite;WS35;;;\r\nEMAIL;TYPE=WORK:ws35-fav@example.org\r\nEND:VCARD\r\n')" 'text/vcard; charset=utf-8' >/dev/null
rawdav PUT "$WS35_AB/ws35-social.vcf" '' "$(printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ws35-social\r\nFN:WS35 Social\r\nN:Social;WS35;;;\r\nEMAIL;TYPE=HOME:beau@dentedreality.com.au\r\nX-SOCIALPROFILE;TYPE=GRAVATAR:beau@dentedreality.com.au\r\nEND:VCARD\r\n')" 'text/vcard; charset=utf-8' >/dev/null
dav dav-ws35-favorite-proppatch.xml PROPPATCH "$WS35_AB/ws35-fav.vcf" '' \
    '<?xml version="1.0" encoding="utf-8" ?><d:propertyupdate '"$WS35_NS"'><d:set><d:prop><nc:favorite>1</nc:favorite></d:prop></d:set></d:propertyupdate>'
dav dav-ws35-favorites.xml PROPFIND "$WS35_AB/" 1 \
    '<?xml version="1.0" encoding="utf-8" ?><d:propfind '"$WS35_NS"'><d:prop><d:getetag/><nc:favorite/></d:prop></d:propfind>'
dav dav-ws35-multiget-favorite.xml REPORT "$WS35_AB/" 1 \
    '<?xml version="1.0" encoding="utf-8" ?><card:addressbook-multiget '"$WS35_NS"'><d:prop><d:getetag/><card:address-data/><nc:favorite/></d:prop><d:href>'"${WS35_AB#$SERVER}"'/ws35-fav.vcf</d:href><d:href>'"${WS35_AB#$SERVER}"'/ws35-social.vcf</d:href></card:addressbook-multiget>'
dav dav-ws35-favorite-unproppatch.xml PROPPATCH "$WS35_AB/ws35-fav.vcf" '' \
    '<?xml version="1.0" encoding="utf-8" ?><d:propertyupdate '"$WS35_NS"'><d:remove><d:prop><nc:favorite/></d:prop></d:remove></d:propertyupdate>'
# The Contacts app's social-avatar route (was "unverified" in the plan): the server downloads
# the picture and writes PHOTO into the card itself; the answer body is an empty list.
req PUT contacts-social-avatar.json "$SERVER/index.php/apps/contacts/api/v1/social/avatar/gravatar/ws35-temp-fav/ws35-social"
rawdav DELETE "$WS35_AB/" >/dev/null
CAL_URL="$CAL_HOME/personal"
ICS_HREFS="$(rawdav PROPFIND "$CAL_URL/" 1 '<d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>' | grep -o '<d:href>[^<]*\.ics</d:href>' | sed -E 's#</?d:href>##g' || true)"
STANDUP_HREF="$(printf '%s\n' "$ICS_HREFS" | grep -i standup | head -1 || true)"
# The task may live in its own VTODO-only calendar; search every calendar in
# the home, the personal one first.
TODO_HREF="$(printf '%s\n' "$ICS_HREFS" | grep -iE 'todo|task' | head -1 || true)"
if [ -z "$TODO_HREF" ]; then
    for CAL_HREF in $(grep -o '<d:href>[^<]*/</d:href>' "$OUT/dav-calendars-depth1.xml" | sed -E 's#</?d:href>##g; s#^/remote.php/dav/calendars/user/##' | grep -vE '^$|^(personal|inbox|outbox|trashbin|contact_birthdays)/$' || true); do
        TODO_HREF="$(rawdav PROPFIND "$CAL_HOME/$CAL_HREF" 1 '<d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>' | grep -o '<d:href>[^<]*\.ics</d:href>' | sed -E 's#</?d:href>##g' | grep -iE 'todo|task' | head -1 || true)"
        [ -n "$TODO_HREF" ] && break
    done
fi
[ -n "$STANDUP_HREF" ] || STANDUP_HREF="$(printf '%s\n' "$ICS_HREFS" | sed -n 1p)"
if [ -n "$STANDUP_HREF" ]; then
    dav event-standup.ics GET "$SERVER$STANDUP_HREF"
    CMG_HREFS="<d:href>$STANDUP_HREF</d:href>"
    if [ -n "$TODO_HREF" ]; then
        dav todo-task.ics GET "$SERVER$TODO_HREF"
        # calendar-multiget answers for its own collection only.
        case "$TODO_HREF" in
            "${CAL_URL#$SERVER}"/*) CMG_HREFS="$CMG_HREFS<d:href>$TODO_HREF</d:href>" ;;
        esac
    fi
    dav dav-calendar-multiget.xml REPORT "$CAL_URL/" 1 \
        '<?xml version="1.0"?><cal:calendar-multiget xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav"><d:prop><d:getetag/><cal:calendar-data/></d:prop>'"$CMG_HREFS"'</cal:calendar-multiget>'
else
    echo "  (calendar objects skipped — no .ics in $CAL_URL)"
fi
# The personal calendar accepts VEVENT and VTODO; a VJOURNAL PUT records the
# supported-calendar-component precondition error body.
dav dav-error-invalid-component.xml PUT "$CAL_URL/ws19-journal.ics" '' \
    "$(printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//WS19//EN\r\nBEGIN:VJOURNAL\r\nUID:ws19-journal\r\nDTSTAMP:20260101T000000Z\r\nSUMMARY:Not allowed here\r\nEND:VJOURNAL\r\nEND:VCALENDAR\r\n')" \
    'text/calendar; charset=utf-8'

echo "-- DAV: extended MKCOL, PROPPATCH, oc:share (temp addressbook, deleted after)"
TMP_AB="$DAVROOT/addressbooks/users/$LOGIN/ws19-temp-book"
# MKCOL and the share POST answer 201/200 with empty bodies; the headers are
# the informative part, hence .txt header fixtures like the PUT one above.
dav_headers dav-mkcol-response.txt MKCOL "$TMP_AB/" \
    '<?xml version="1.0"?><d:mkcol xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav"><d:set><d:prop><d:resourcetype><d:collection/><card:addressbook/></d:resourcetype><d:displayname>WS19 Temp Book</d:displayname></d:prop></d:set></d:mkcol>'
dav dav-proppatch.xml PROPPATCH "$TMP_AB/" '' \
    '<?xml version="1.0"?><d:propertyupdate xmlns:d="DAV:"><d:set><d:prop><d:displayname>WS19 Temp Book Renamed</d:displayname></d:prop></d:set></d:propertyupdate>'
dav_headers dav-share-response.txt POST "$TMP_AB/" \
    '<?xml version="1.0"?><o:share xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns"><o:set><d:href>principal:principals/groups/admin</d:href><o:summary>WS19 fixture share</o:summary><o:read-only/></o:set></o:share>'
rawdav DELETE "$TMP_AB/" >/dev/null

echo "-- contact integration (after the DAV sync fixtures, so the new contact cannot pollute them)"
fetch autocomplete.json "$API/autoComplete?term=a"
fetch contact-autocomplete.json "$API/contactIntegration/autoComplete/a"
ALICE_MAIL="$(rawdav GET "${ALICE_HREF:+$SERVER$ALICE_HREF}" | grep -i '^EMAIL' | head -1 | sed 's/.*://' | tr -d '\r' || true)"
fetch contact-match.json "$API/contactIntegration/match/$(urlencode "${ALICE_MAIL:-user@example.com}")"
req PUT contact-created.json "$API/contactIntegration/new" '{"contactName":"WS19 Fixture","mail":"ws19-fixture@example.org"}'
# The UID comes from the raw response: the scrubbed fixture's UID is TRACKINGID.
NEW_UID="$(jq -r '.. | objects | .UID? // .uid? // empty' < "$LAST_RAW" 2>/dev/null | head -1 || true)"
if [ -n "$NEW_UID" ]; then
    req PUT contact-added-email.json "$API/contactIntegration/add" "{\"uid\":\"$NEW_UID\",\"mail\":\"ws19-extra@example.org\"}"
    # Best-effort cleanup through CardDAV; the contact lands in the default book.
    NEW_HREF="$(rawdav PROPFIND "$AB_URL/" 1 '<d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>' | grep -o "<d:href>[^<]*$NEW_UID[^<]*</d:href>" | sed -E 's#</?d:href>##g' | head -1 || true)"
    if [ -n "$NEW_HREF" ]; then
        rawdav DELETE "$SERVER$NEW_HREF" >/dev/null
    fi
fi

# ---------------------------------------------------------------------------
# OCS: the Mail OCS surface plus the non-Mail integrations WS-16 must confirm.
# Absent apps and disabled providers answer errors; those bodies ARE the
# fixture — the client decodes exactly this when the server lacks the feature.
# ---------------------------------------------------------------------------

echo "-- OCS"
OCSAPI="$SERVER/ocs/v2.php"
fetch ocs-account-list.json "$OCSAPI/apps/mail/account/list"
fetch ocs-mailboxes.json "$OCSAPI/apps/mail/ocs/mailboxes?accountId=$ACCOUNT_ID"
fetch ocs-messages.json "$OCSAPI/apps/mail/ocs/mailboxes/$MAILBOX_ID/messages?limit=10&view=singleton"
# Direct SMTP send — to the account's own address, per the standing rule.
post ocs-message-sent.json "$OCSAPI/apps/mail/message/send" \
    "{\"accountId\":$ACCOUNT_ID,\"fromEmail\":\"$SELF_EMAIL\",\"subject\":\"Fixture OCS send\",\"body\":\"Recorded by the fixture recorder.\",\"isHtml\":false,\"to\":[{\"label\":\"Self\",\"email\":\"$SELF_EMAIL\"}]}"
fetch references-providers.json "$OCSAPI/references/providers"
fetch picker-search-files.json "$OCSAPI/search/providers/files/search?term=fixture"
fetch search-providers.json "$OCSAPI/search/providers"
fetch sharees.json "$OCSAPI/apps/files_sharing/api/v1/sharees?format=json&itemType=file&search=admin&shareType%5B%5D=0&shareType%5B%5D=1"
fetch notifications.json "$OCSAPI/apps/notifications/api/v2/notifications"
fetch translation-languages.json "$OCSAPI/translation/languages"
post translation-translate.json "$OCSAPI/translation/translate" '{"text":"Hello","fromLanguage":null,"toLanguage":"de"}'
fetch taskprocessing-tasktypes.json "$OCSAPI/taskprocessing/tasktypes"
fetch circles.json "$OCSAPI/apps/circles/circles"

echo "-- OCS: share link (first file in the account's root, unshared afterwards)"
FILE_HREF="$(rawdav PROPFIND "$DAVROOT/files/$LOGIN/" 1 '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>' | grep -o '<d:href>[^<]*</d:href>' | sed -E 's#</?d:href>##g' | grep -v '/$' | head -1 || true)"
if [ -n "$FILE_HREF" ]; then
    FILE_PATH="$(printf '%s' "${FILE_HREF#/remote.php/dav/files/$LOGIN}" | sed 's/%20/ /g')"
    post share-link-created.json "$OCSAPI/apps/files_sharing/api/v1/shares" "{\"path\":\"$FILE_PATH\",\"shareType\":3}"
    SHARE_ID="$(jq -r '.ocs.data.id // empty' < "$OUT/share-link-created.json" 2>/dev/null || true)"
    if [ -n "$SHARE_ID" ]; then
        req DELETE share-link-deleted.json "$OCSAPI/apps/files_sharing/api/v1/shares/$SHARE_ID"
    fi
else
    echo "  (share link skipped — no file found in the root folder)"
fi

# WS-33: exactly the PROPFIND body FilesListingSync sends, against the Files root, and a
# folder that does not exist (the 404 a stale breadcrumb produces).
echo "-- DAV: Files listings (WS-33)"
WS33_FILES_PROPS='<?xml version="1.0" encoding="utf-8" ?><d:propfind xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav" xmlns:cal="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" xmlns:oc="http://owncloud.org/ns"><d:prop><d:resourcetype/><d:getcontenttype/><d:getcontentlength/><d:getlastmodified/><oc:fileid/><oc:size/></d:prop></d:propfind>'
dav dav-files-root-ws33.xml PROPFIND "$SERVER/remote.php/dav/files/$LOGIN/" 1 "$WS33_FILES_PROPS"
dav dav-files-missing-ws33.xml PROPFIND "$SERVER/remote.php/dav/files/$LOGIN/ws33-no-such-folder/" 1 "$WS33_FILES_PROPS"

# WS-34: the calendar cards. These fixtures keep synthetic *.example.net addresses (organiser
# and attendee must stay distinct for the iMIP card to mean anything), so they pass through
# scrub_identity only — the operator's own address still becomes user@example.com.
echo "-- WS-34: calendar (iMIP body, itinerary, UID conflict)"
ws34_fetch() {
    # $1 output file, $2 url — JSON through scrub_identity only
    local out="$OUT/$1" tmp status
    tmp="$(mktemp)"
    status="$(curl -sS -o "$tmp" -w '%{http_code}' -u "$LOGIN:$PASSWORD" \
        -H 'OCS-APIRequest: true' -H 'Accept: application/json' \
        -H 'User-Agent: Nextcloud Mail (macOS)/fixtures' "$2" || true)"
    cp "$tmp" "$LAST_RAW"
    jq '.' < "$tmp" | scrub_debug | scrub_identity > "$out"
    printf '  %-38s HTTP %s  %s\n' "$1" "$status" "$(wc -c < "$out" | tr -d ' ') bytes"
    rm -f "$tmp"
}
# A PUT of a second object with an existing UID into the same calendar: 409 UidConflict,
# naming the existing href in cal:no-uid-conflict (measured; ADR-0093).
WS34_UID="ws34-uid-conflict-$NOW"
WS34_ICS="$(printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//WS34//EN\r\nBEGIN:VEVENT\r\nUID:%s\r\nDTSTAMP:20261004T100000Z\r\nDTSTART:20261110T090000Z\r\nDTEND:20261110T100000Z\r\nSUMMARY:WS34 UID conflict\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n' "$WS34_UID")"
rawdav PUT "$CAL_URL/ws34-first.ics" '' "$WS34_ICS" 'text/calendar; charset=utf-8' >/dev/null
dav dav-error-uid-conflict-ws34.xml PUT "$CAL_URL/ws34-second.ics" '' "$WS34_ICS" 'text/calendar; charset=utf-8'
rawdav DELETE "$CAL_URL/ws34-first.ics" >/dev/null
# Itinerary: a draft whose HTML carries schema.org JSON-LD, moved into the IMAP Drafts
# folder; the server's KItinerary extractor (kitinerary-extractor on PATH or the
# kitinerary_bin app) answers the itineraries route. Without an extractor it answers [].
WS34_LD='{"@context":"http://schema.org","@type":"FlightReservation","reservationNumber":"WS34AB","underName":{"@type":"Person","name":"Test Person"},"reservationFor":{"@type":"Flight","flightNumber":"123","airline":{"@type":"Airline","iataCode":"LH","name":"Lufthansa"},"departureAirport":{"@type":"Airport","iataCode":"TXL","name":"Berlin Tegel"},"departureTime":"2026-11-20T09:30:00+01:00","arrivalAirport":{"@type":"Airport","iataCode":"MUC","name":"Munich"},"arrivalTime":"2026-11-20T10:35:00+01:00"}}'
WS34_HTML="<html><head><script type=\"application/ld+json\">$WS34_LD</script></head><body><p>WS34 flight confirmation LH123 TXL-MUC</p></body></html>"
WS34_SUBJECT="WS34 itinerary seed $NOW"
WS34_DRAFT="$(jq -nc --argjson a "$ACCOUNT_ID" --arg h "$WS34_HTML" --arg s "$WS34_SUBJECT" --arg to "$SELF_EMAIL" \
    '{accountId:$a,subject:$s,bodyPlain:"",bodyHtml:$h,editorBody:$h,isHtml:true,smimeSign:false,smimeEncrypt:false,to:[{label:"Self",email:$to}],cc:[],bcc:[],attachments:[]}')"
WS34_DRAFT_ID="$(curl -sS -u "$LOGIN:$PASSWORD" -H 'OCS-APIRequest: true' -H 'Accept: application/json' -H 'Content-Type: application/json' -d "$WS34_DRAFT" "$API/drafts" | jq -r '.data.id // .id // empty' 2>/dev/null || true)"
if [ -n "$WS34_DRAFT_ID" ] && [ -n "$DRAFTS_MAILBOX_ID" ]; then
    quiet POST "$API/drafts/move/$WS34_DRAFT_ID" '{}'
    quiet POST "$API/mailboxes/$DRAFTS_MAILBOX_ID/sync" '{"ids":[],"init":true}'
    WS34_MID="$(rawget "$API/messages?mailboxId=$DRAFTS_MAILBOX_ID&view=singleton&limit=50" | jq -r --arg s "$WS34_SUBJECT" '[.[] | select(.subject == $s)][0].databaseId // empty' 2>/dev/null || true)"
    if [ -n "$WS34_MID" ]; then
        ws34_fetch message-itineraries-flight-ws34.json "$API/messages/$WS34_MID/itineraries"
        quiet DELETE "$API/messages/$WS34_MID"
    fi
else
    echo "  (itinerary skipped — no draft or no drafts folder)"
fi
# iMIP: a real iMIP REQUEST (text/calendar; method=REQUEST plus a named .ics attachment)
# APPENDed to the inbox through the server's own IMAP client, because outgoing SMTP is not
# something a recorder can count on. Needs the server's container:
# NCMAIL_FIXTURE_CONTAINER=<docker container name>.
if [ -n "${NCMAIL_FIXTURE_CONTAINER:-}" ]; then
    WS34_IMIP_UID="ws34-imip-$NOW"
    WS34_IMIP_ICS="$(printf 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Sabre//Sabre VObject 4.5.6//EN\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:%s\r\nDTSTAMP:20261004T100000Z\r\nDTSTART:20261112T090000Z\r\nDTEND:20261112T093000Z\r\nSUMMARY:WS34 seeded invitation\r\nLOCATION:Room 1\r\nORGANIZER;CN=Alice:mailto:alice@example.net\r\nATTENDEE;CN=Alice;PARTSTAT=ACCEPTED;ROLE=CHAIR:mailto:alice@example.net\r\nATTENDEE;CN=Self;PARTSTAT=NEEDS-ACTION;RSVP=TRUE;ROLE=REQ-PARTICIPANT:mailto:%s\r\nSEQUENCE:0\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n' "$WS34_IMIP_UID" "$SELF_EMAIL")"
    WS34_EML="$(mktemp)"
    printf 'From: Alice <alice@example.net>\r\nTo: Self <%s>\r\nSubject: Invitation: WS34 seeded invitation\r\nDate: Sun, 04 Oct 2026 12:00:00 +0000\r\nMessage-ID: <%s@example.net>\r\nMIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary="b1"\r\n\r\n--b1\r\nContent-Type: multipart/alternative; boundary="b2"\r\n\r\n--b2\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nYou are invited to WS34 seeded invitation.\r\n--b2\r\nContent-Type: text/calendar; charset=utf-8; method=REQUEST\r\n\r\n%s--b2--\r\n--b1\r\nContent-Type: application/ics; name="invite.ics"\r\nContent-Disposition: attachment; filename="invite.ics"\r\n\r\n%s--b1--\r\n' \
        "$SELF_EMAIL" "$WS34_IMIP_UID" "$WS34_IMIP_ICS" "$WS34_IMIP_ICS" > "$WS34_EML"
    WS34_PHP="$(mktemp)"
    cat > "$WS34_PHP" <<'PHP'
<?php
require '/var/www/html/lib/base.php';
$account = \OCP\Server::get(\OCA\Mail\Service\AccountService::class)->findById((int)$argv[1]);
$client = \OCP\Server::get(\OCA\Mail\IMAP\IMAPClientFactory::class)->getClient($account);
$client->append('INBOX', [['data' => file_get_contents($argv[2]), 'flags' => []]]);
$client->logout();
PHP
    # mktemp files are 0600; the container's www-data must read them.
    chmod 644 "$WS34_EML" "$WS34_PHP"
    docker cp "$WS34_EML" "$NCMAIL_FIXTURE_CONTAINER:/tmp/ws34.eml" >/dev/null
    docker cp "$WS34_PHP" "$NCMAIL_FIXTURE_CONTAINER:/tmp/ws34-append.php" >/dev/null
    docker exec -u www-data "$NCMAIL_FIXTURE_CONTAINER" php /tmp/ws34-append.php "$ACCOUNT_ID" /tmp/ws34.eml
    rm -f "$WS34_EML" "$WS34_PHP"
    quiet POST "$API/mailboxes/$MAILBOX_ID/sync" '{"ids":[],"init":false}'
    WS34_IMIP_MID="$(rawget "$API/messages?mailboxId=$MAILBOX_ID&limit=20" | jq -r '[.[] | select(.imipMessage == true)][0].databaseId // empty' 2>/dev/null || true)"
    if [ -n "$WS34_IMIP_MID" ]; then
        ws34_fetch message-body-imip-ws34.json "$API/messages/$WS34_IMIP_MID/body"
    fi
else
    echo "  (iMIP body skipped — set NCMAIL_FIXTURE_CONTAINER to APPEND the invitation)"
fi

# WS-37: the Teams (Circles) routes the fetcher and the team commands use, against a scratch
# team created and deleted here, plus the two files_sharing listings "Shared items" filters.
# Members: a second server user, a group, an address — the three kinds the add-member sheet
# offers besides a team. The share is a scratch user share of the first root file.
echo "-- WS-37: Teams lifecycle (scratch team, deleted after) and shares listings"
WS37_CIRCLES="$OCSAPI/apps/circles/circles"
WS37_SECOND="$(rawget "$SERVER/ocs/v2.php/cloud/users" | jq -r --arg me "$LOGIN" '[.ocs.data.users[]? | select(. != $me)][0] // empty' 2>/dev/null || true)"
WS37_GROUP="$(rawget "$SERVER/ocs/v2.php/cloud/groups" | jq -r '.ocs.data.groups[0] // empty' 2>/dev/null || true)"
post circle-created-ws37.json "$WS37_CIRCLES" '{"name":"Fixture WS37 team","personal":false,"local":false}'
WS37_TEAM="$(jq -r '.ocs.data.id // empty' < "$LAST_RAW" 2>/dev/null || true)"
if [ -n "$WS37_TEAM" ]; then
    post circle-member-added-ws37.json "$WS37_CIRCLES/$WS37_TEAM/members" '{"userId":"fixture-member@example.net","type":4}'
    WS37_MEMBER="$(jq -r '.ocs.data.id // empty' < "$LAST_RAW" 2>/dev/null || true)"
    [ -n "$WS37_SECOND" ] && quiet POST "$WS37_CIRCLES/$WS37_TEAM/members" "{\"userId\":\"$WS37_SECOND\",\"type\":1}"
    [ -n "$WS37_GROUP" ] && quiet POST "$WS37_CIRCLES/$WS37_TEAM/members" "{\"userId\":\"$WS37_GROUP\",\"type\":2}"
    fetch circle-members-ws37.json "$WS37_CIRCLES/$WS37_TEAM/members"
    if [ -n "$WS37_MEMBER" ]; then
        req PUT circle-member-level-ws37.json "$WS37_CIRCLES/$WS37_TEAM/members/$WS37_MEMBER/level" '{"level":4}'
        req DELETE circle-member-removed-ws37.json "$WS37_CIRCLES/$WS37_TEAM/members/$WS37_MEMBER"
    fi
    req PUT circle-config-ws37.json "$WS37_CIRCLES/$WS37_TEAM/config" '{"value":8}'
    req PUT circle-description-ws37.json "$WS37_CIRCLES/$WS37_TEAM/description" '{"value":"Recorded by the fixture recorder."}'
    req DELETE circle-deleted-ws37.json "$WS37_CIRCLES/$WS37_TEAM"
else
    echo "  (Teams lifecycle skipped — the Circles app did not create a team)"
fi
WS37_FILE="$(rawdav PROPFIND "$SERVER/remote.php/dav/files/$LOGIN/" 1 '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>' | grep -o '<d:href>[^<]*</d:href>' | sed -E 's#</?d:href>##g' | grep -v '/$' | head -1 || true)"
WS37_SHARE=""
if [ -n "$WS37_SECOND" ] && [ -n "$WS37_FILE" ]; then
    WS37_PATH="$(printf '%s' "${WS37_FILE#/remote.php/dav/files/$LOGIN}" | sed 's/%20/ /g')"
    WS37_SHARE="$(curl -s -u "$LOGIN:$PASSWORD" -H 'OCS-APIRequest: true' -H 'Accept: application/json' \
        -H 'Content-Type: application/json' -X POST "$OCSAPI/apps/files_sharing/api/v1/shares" \
        -d "{\"path\":\"$WS37_PATH\",\"shareType\":0,\"shareWith\":\"$WS37_SECOND\"}" | jq -r '.ocs.data.id // empty' 2>/dev/null || true)"
fi
fetch shares-mine-ws37.json "$OCSAPI/apps/files_sharing/api/v1/shares"
fetch shares-with-me-ws37.json "$OCSAPI/apps/files_sharing/api/v1/shares?shared_with_me=true"
[ -n "$WS37_SHARE" ] && quiet DELETE "$OCSAPI/apps/files_sharing/api/v1/shares/$WS37_SHARE"

record_calendar
record_calendar_mirror
record_calendar_management
record_calendar_sharees
record_contact_format
record_contact_writes
record_teams

# WS-61: somebody who is away and somebody who is not. Needs an administrator, because the person who
# is away is made for it and deleted again. Their id in the fixture is "fixture-away".
echo "-- absence (WS-61)"
WS61_USER="ncmail-ws61-away"
WS61_PASSWORD="$(uuidgen)"
WS61_ABSENCE="$OCSAPI/apps/dav/api/v1/outOfOffice"
quiet POST "$OCSAPI/cloud/users" "{\"userid\":\"$WS61_USER\",\"password\":\"$WS61_PASSWORD\"}"
if curl -sf -o /dev/null -u "$WS61_USER:$WS61_PASSWORD" -H 'OCS-APIRequest: true' "$OCSAPI/cloud/user"; then
    curl -sS -o /dev/null -X POST -u "$WS61_USER:$WS61_PASSWORD" -H 'OCS-APIRequest: true' \
        -H 'Content-Type: application/json' "$WS61_ABSENCE/$WS61_USER" \
        -d "{\"firstDay\":\"$(date +%F)\",\"lastDay\":\"$(date -v+7d +%F)\",\"status\":\"Away\",\"message\":\"I am away.\",\"replacementUserId\":\"$LOGIN\"}"
    fetch absence-now-ws61.json "$WS61_ABSENCE/$WS61_USER/now"
    sed -i '' "s/$WS61_USER/fixture-away/" "$OUT/absence-now-ws61.json"
    fetch absence-now-none-ws61.json "$WS61_ABSENCE/$LOGIN/now"
    quiet DELETE "$OCSAPI/cloud/users/$WS61_USER"
else
    echo "  (absence skipped: no user could be made)"
fi

echo
echo "Done. Before committing:"
echo "  1. grep the fixtures for your real domain and your real addresses."
echo "  2. Skim message-body.json — content is kept unless --scrub-content was passed."
echo "  3. Note the app version this was recorded against in the pull request."
