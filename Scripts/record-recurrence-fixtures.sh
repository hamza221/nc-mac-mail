#!/usr/bin/env bash
# SPDX-FileCopyrightText: Hamza Mahjoubi
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Record scratch recurring series next to the server's own expansion of them.
#
# The server is the oracle for our recurrence engine (ADR-0143): every series below is PUT
# into a scratch calendar, read back, and expanded by the server with <c:expand>. The tests
# in NCMailCore assert that both give the same starts, or name the reason why not.
#
#   Scripts/record-recurrence-fixtures.sh http://nextcloud.local admin 'app-password'
#
# Writes, under Packages/NCMailTestSupport/Sources/NCMailFixtures/Resources/Fixtures/:
#   ical-series-<name>.ics            the object as the server serves it
#   ical-series-<name>.expanded.ics   its <c:expand> answer; absent when the server refused
#   ical-series-manifest.json         range and HTTP status of every series
#   ical-freebusy-*                   one free/busy POST and its answer
#
# NOT READ-ONLY: it creates one calendar named ncmail-ws45-* and deletes it at the end,
# past the trash bin. No series has an attendee, so nothing is emailed. The free/busy
# request asks about the account itself and an address nobody has; it creates nothing.

set -euo pipefail

if [ $# -ne 3 ]; then
    echo "usage: $0 <server-url> <login-name> <app-password>" >&2
    exit 64
fi

SERVER="${1%/}"
LOGIN="$2"
PASSWORD="$3"
FIXTURES="$(cd "$(dirname "$0")/.." && pwd)/Packages/NCMailTestSupport/Sources/NCMailFixtures/Resources/Fixtures"
HOME_URL="$SERVER/remote.php/dav/calendars/$LOGIN"
CALENDAR="$HOME_URL/ncmail-ws45-$$-$(date +%s)"
WORK="$(mktemp -d)"
# Replaces the committed fixtures only once the whole run succeeded.
OUT="$WORK/fixtures"
mkdir "$OUT"

dav() { # METHOD URL [curl args…]
    local method="$1" url="$2"
    shift 2
    curl -sS --max-time 60 -u "$LOGIN:$PASSWORD" -X "$method" "$@" "$url"
}

cleanup() {
    dav DELETE "$CALENDAR/" -H 'X-NC-CalDAV-No-Trashbin: 1' -o /dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

dav MKCOL "$CALENDAR/" --fail -o /dev/null -H 'Content-Type: application/xml' --data '<?xml version="1.0"?>
<d:mkcol xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:set><d:prop>
<d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>ncmail-ws45</d:displayname>
</d:prop></d:set></d:mkcol>'

: >"$WORK/manifest"

BERLIN='BEGIN:VTIMEZONE
TZID:Europe/Berlin
BEGIN:DAYLIGHT
TZOFFSETFROM:+0100
TZOFFSETTO:+0200
TZNAME:CEST
DTSTART:19700329T020000
RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU
END:DAYLIGHT
BEGIN:STANDARD
TZOFFSETFROM:+0200
TZOFFSETTO:+0100
TZNAME:CET
DTSTART:19701025T030000
RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU
END:STANDARD
END:VTIMEZONE'

NEW_YORK='BEGIN:VTIMEZONE
TZID:America/New_York
BEGIN:DAYLIGHT
TZOFFSETFROM:-0500
TZOFFSETTO:-0400
TZNAME:EDT
DTSTART:20070311T020000
RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU
END:DAYLIGHT
BEGIN:STANDARD
TZOFFSETFROM:-0400
TZOFFSETTO:-0500
TZNAME:EST
DTSTART:20071104T020000
RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU
END:STANDARD
END:VTIMEZONE'

# A zone neither the system nor the server knows by name: +03:30, one hour more from the
# first Friday of April to the last Friday of September. The Outlook-style 1601 start is kept.
CUSTOM='BEGIN:VTIMEZONE
TZID:Ship Time (custom)
BEGIN:STANDARD
TZOFFSETFROM:+0430
TZOFFSETTO:+0330
DTSTART:16010101T030000
RRULE:FREQ=YEARLY;BYMONTH=9;BYDAY=-1FR
END:STANDARD
BEGIN:DAYLIGHT
TZOFFSETFROM:+0330
TZOFFSETTO:+0430
DTSTART:16010101T020000
RRULE:FREQ=YEARLY;BYMONTH=4;BYDAY=1FR
END:DAYLIGHT
END:VTIMEZONE'

# Text or cdata of the first calendar-data element, CRLF line ends as in the stored object.
calendar_data() {
    python3 -c '
import sys, xml.etree.ElementTree as ET
node = ET.parse(sys.argv[1]).getroot().find(".//{urn:ietf:params:xml:ns:caldav}calendar-data")
if node is None or not node.text: sys.exit(3)
sys.stdout.buffer.write(node.text.replace("\r\n", "\n").replace("\n", "\r\n").encode())
' "$1"
}

# series NAME RANGE_START RANGE_END [VTIMEZONE…] — components on stdin. Every VEVENT gets the
# same UID, so an object may hold a series and its overrides.
series() {
    local name="$1" start="$2" end="$3" zone body url status
    shift 3
    {
        echo 'BEGIN:VCALENDAR'
        echo 'VERSION:2.0'
        echo 'PRODID:-//Nextcloud Mail (macOS)//Recurrence recorder//EN'
        for zone in "$@"; do echo "$zone"; done
        cat
        echo 'END:VCALENDAR'
    } | sed -e "s/^BEGIN:VEVENT\$/&\nUID:ncmail-ws45-$name\nDTSTAMP:20261224T000000Z\nSUMMARY:$name/" \
        | sed -e 's/$/\r/' >"$WORK/object.ics"

    url="$CALENDAR/$name.ics"
    status="$(dav PUT "$url" -H 'Content-Type: text/calendar; charset=utf-8' \
        --data-binary "@$WORK/object.ics" -o "$WORK/put" -w '%{http_code}')"
    if [ "$status" != 201 ]; then
        cp "$WORK/object.ics" "$OUT/ical-series-$name.ics"
        printf '%s\t%s\t%s\tput\t%s\n' "$name" "$start" "$end" "$status" >>"$WORK/manifest"
        # A failed PUT may still have stored something, and the next query must not see it.
        dav DELETE "$url" -H 'X-NC-CalDAV-No-Trashbin: 1' -o /dev/null
        echo "  $name: PUT $status"
        return
    fi
    dav GET "$url" --fail -o "$OUT/ical-series-$name.ics"
    status="$(dav REPORT "$CALENDAR/" -H 'Depth: 1' -H 'Content-Type: application/xml' -o "$WORK/expanded.xml" \
        -w '%{http_code}' --data "<?xml version=\"1.0\"?>
<c:calendar-query xmlns:d=\"DAV:\" xmlns:c=\"urn:ietf:params:xml:ns:caldav\"><d:prop>
<c:calendar-data><c:expand start=\"$start\" end=\"$end\"/></c:calendar-data></d:prop>
<c:filter><c:comp-filter name=\"VCALENDAR\"><c:comp-filter name=\"VEVENT\">
<c:time-range start=\"$start\" end=\"$end\"/></c:comp-filter></c:comp-filter></c:filter></c:calendar-query>")"
    if [ "$status" = 207 ]; then
        calendar_data "$WORK/expanded.xml" >"$OUT/ical-series-$name.expanded.ics" \
            || rm -f "$OUT/ical-series-$name.expanded.ics"
    fi
    printf '%s\t%s\t%s\texpand\t%s\n' "$name" "$start" "$end" "$status" >>"$WORK/manifest"
    echo "  $name: expand $status, $(grep -c '^BEGIN:VEVENT' "$OUT/ical-series-$name.expanded.ics" 2>/dev/null || true) occurrences"
    dav DELETE "$url" -H 'X-NC-CalDAV-No-Trashbin: 1' --fail -o /dev/null
}

# event NAME START END 'VTIMEZONE or empty' LINE… — a series of one component.
event() {
    local name="$1" start="$2" end="$3" zone="$4"
    shift 4
    { echo 'BEGIN:VEVENT'; printf '%s\n' "$@"; echo 'END:VEVENT'; } \
        | series "$name" "$start" "$end" ${zone:+"$zone"}
}

BER='TZID=Europe/Berlin'
NYC='TZID=America/New_York'

echo "Series the engine must expand exactly as the server does"

event dst-spring 20270320T000000Z 20270405T000000Z "$BERLIN" \
    "DTSTART;$BER:20270322T093000" "DTEND;$BER:20270322T100000" 'RRULE:FREQ=DAILY'
event dst-spring-gap 20270325T000000Z 20270401T000000Z "$BERLIN" \
    "DTSTART;$BER:20270320T023000" "DTEND;$BER:20270320T031500" 'RRULE:FREQ=DAILY'
event dst-autumn 20271028T000000Z 20271104T000000Z "$BERLIN" \
    "DTSTART;$BER:20271001T093000" "DTEND;$BER:20271001T100000" 'RRULE:FREQ=DAILY'
event dst-autumn-repeated-hour 20271104T000000Z 20271111T000000Z "$NEW_YORK" \
    "DTSTART;$NYC:20271001T013000" "DTEND;$NYC:20271001T014500" 'RRULE:FREQ=DAILY'
event dst-new-york 20270301T000000Z 20271130T000000Z "$NEW_YORK" \
    "DTSTART;$NYC:20270302T090000" 'DURATION:PT45M' 'RRULE:FREQ=WEEKLY;BYDAY=TU,TH'
event leap-day-yearly 20240101T000000Z 20450101T000000Z '' \
    'DTSTART;VALUE=DATE:20240229' 'DTEND;VALUE=DATE:20240301' 'RRULE:FREQ=YEARLY'
event leap-day-timed 20240101T000000Z 20450101T000000Z "$BERLIN" \
    "DTSTART;$BER:20240229T120000" "DTEND;$BER:20240229T130000" 'RRULE:FREQ=YEARLY;INTERVAL=2'
event monthly-31st 20270101T000000Z 20290101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270131T180000" "DTEND;$BER:20270131T190000" 'RRULE:FREQ=MONTHLY'
event monthly-last-workday 20270101T000000Z 20280201T000000Z "$BERLIN" \
    "DTSTART;$BER:20270129T160000" "DTEND;$BER:20270129T170000" \
    'RRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1'
event monthly-setpos-pair 20270101T000000Z 20280101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270105T080000" "DTEND;$BER:20270105T083000" \
    'RRULE:FREQ=MONTHLY;BYDAY=TU,WE;BYSETPOS=1,-2'
event monthly-second-tuesday 20270101T000000Z 20280101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270112T200000" "DTEND;$BER:20270112T220000" 'RRULE:FREQ=MONTHLY;BYDAY=2TU'
event monthly-last-friday-quarterly 20270101T000000Z 20290101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270129T200000" "DTEND;$BER:20270129T220000" 'RRULE:FREQ=MONTHLY;INTERVAL=3;BYDAY=-1FR'
event monthly-days 20270101T000000Z 20271001T000000Z "$BERLIN" \
    "DTSTART;$BER:20270115T070000" "DTEND;$BER:20270115T071500" 'RRULE:FREQ=MONTHLY;BYMONTHDAY=15,30,-1'
event monthly-friday-13th 20270101T000000Z 20310101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270813T130000" "DTEND;$BER:20270813T140000" 'RRULE:FREQ=MONTHLY;BYMONTHDAY=13;BYDAY=FR'
event yearly-thanksgiving 20270101T000000Z 20350101T000000Z "$NEW_YORK" \
    "DTSTART;$NYC:20271125T120000" "DTEND;$NYC:20271125T180000" 'RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=4TH'
event yearly-two-months 20270101T000000Z 20310101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270310T100000" "DTEND;$BER:20270310T110000" 'RRULE:FREQ=YEARLY;BYMONTH=3,9'
event yearly-month-days 20270101T000000Z 20310101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270601T100000" "DTEND;$BER:20270601T110000" 'RRULE:FREQ=YEARLY;BYMONTH=6,12;BYMONTHDAY=1,-1'
event yearly-week-number 20270101T000000Z 20310101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T100000" "DTEND;$BER:20270104T110000" 'RRULE:FREQ=YEARLY;BYWEEKNO=1,20;BYDAY=MO,WE'
event yearly-day-number 20270101T000000Z 20310101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270101T100000" "DTEND;$BER:20270101T110000" 'RRULE:FREQ=YEARLY;BYYEARDAY=1,100,-1'
event weekly-alternate-monday-start 20270101T000000Z 20270401T000000Z "$BERLIN" \
    "DTSTART;$BER:20270105T100000" "DTEND;$BER:20270105T110000" 'RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU;WKST=MO'
event weekly-alternate-sunday-start 20270101T000000Z 20270401T000000Z "$BERLIN" \
    "DTSTART;$BER:20270105T100000" "DTEND;$BER:20270105T110000" 'RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU;WKST=SU'
event weekly-hours 20270322T000000Z 20270405T000000Z "$BERLIN" \
    "DTSTART;$BER:20270323T090000" "DTEND;$BER:20270323T091500" 'RRULE:FREQ=WEEKLY;BYDAY=TU,SA;BYHOUR=9,17'
event daily-workdays-in-winter 20271101T000000Z 20280401T000000Z "$BERLIN" \
    "DTSTART;$BER:20271213T070000" "DTEND;$BER:20271213T073000" 'RRULE:FREQ=DAILY;BYMONTH=1,12;BYDAY=MO,FR'
event daily-hours 20271029T000000Z 20271102T000000Z "$BERLIN" \
    "DTSTART;$BER:20271001T080000" "DTEND;$BER:20271001T081500" 'RRULE:FREQ=DAILY;BYHOUR=8,12,20'
event hourly-autumn 20271107T000000Z 20271107T120000Z "$NEW_YORK" \
    "DTSTART;$NYC:20271106T221500" "DTEND;$NYC:20271106T223000" 'RRULE:FREQ=HOURLY'
event hourly-spring 20270327T200000Z 20270328T060000Z "$BERLIN" \
    "DTSTART;$BER:20270327T221500" "DTEND;$BER:20270327T223000" 'RRULE:FREQ=HOURLY'
event hourly-six-autumn 20271030T000000Z 20271102T000000Z "$BERLIN" \
    "DTSTART;$BER:20271030T033000" "DTEND;$BER:20271030T034500" 'RRULE:FREQ=HOURLY;INTERVAL=6'
event hourly-six-spring 20270327T000000Z 20270330T000000Z "$BERLIN" \
    "DTSTART;$BER:20270327T023000" "DTEND;$BER:20270327T024500" 'RRULE:FREQ=HOURLY;INTERVAL=6'
event until-other-zone 20270101T000000Z 20270201T000000Z "$NEW_YORK" \
    "DTSTART;$NYC:20270104T200000" "DTEND;$NYC:20270104T210000" 'RRULE:FREQ=DAILY;UNTIL=20270109T010000Z'
event until-is-a-date 20270101T000000Z 20270201T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T200000" "DTEND;$BER:20270104T210000" 'RRULE:FREQ=DAILY;UNTIL=20270108'
event until-before-start 20270101T000000Z 20270201T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T200000" "DTEND;$BER:20270104T210000" 'RRULE:FREQ=DAILY;UNTIL=20260108T000000Z'
event count-and-until 20270101T000000Z 20270201T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T200000" "DTEND;$BER:20270104T210000" 'RRULE:FREQ=DAILY;COUNT=5;UNTIL=20270106T000000Z'
event count-with-exceptions 20270101T000000Z 20270401T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T080000" "DTEND;$BER:20270104T090000" 'RRULE:FREQ=WEEKLY;COUNT=6' \
    "EXDATE;$BER:20270111T080000" 'EXDATE:20270125T070000Z'
event count-start-off-pattern 20270101T000000Z 20270401T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T080000" "DTEND;$BER:20270104T090000" 'RRULE:FREQ=WEEKLY;BYDAY=TU,TH;COUNT=5'
event first-excluded 20270101T000000Z 20270201T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T080000" "DTEND;$BER:20270104T090000" 'RRULE:FREQ=WEEKLY;COUNT=3' \
    "EXDATE;$BER:20270104T080000"
event date-exception-on-timed 20270101T000000Z 20270201T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T080000" "DTEND;$BER:20270104T090000" 'RRULE:FREQ=DAILY;COUNT=4' \
    'EXDATE;VALUE=DATE:20270105'
event all-day-weekly 20270301T000000Z 20270501T000000Z '' \
    'DTSTART;VALUE=DATE:20270301' 'DTEND;VALUE=DATE:20270303' 'RRULE:FREQ=WEEKLY;UNTIL=20270419' \
    'EXDATE;VALUE=DATE:20270329'
event all-day-until-instant 20270301T000000Z 20270501T000000Z '' \
    'DTSTART;VALUE=DATE:20270301' 'RRULE:FREQ=DAILY;INTERVAL=3;UNTIL=20270313T000000Z'
event floating-daily 20270327T000000Z 20270401T000000Z '' \
    'DTSTART:20270301T073000' 'DTEND:20270301T080000' 'RRULE:FREQ=DAILY'
event utc-weekly 20270301T000000Z 20270501T000000Z '' \
    'DTSTART:20270302T120000Z' 'DTEND:20270302T130000Z' 'RRULE:FREQ=WEEKLY;BYDAY=TU'
event dates-only 20270101T000000Z 20280101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T080000" "DTEND;$BER:20270104T090000" \
    "RDATE;$BER:20270210T080000,20270705T100000" 'RDATE:20270310T070000Z'
event overlapping-range-start 20270110T120000Z 20270120T000000Z "$BERLIN" \
    "DTSTART;$BER:20270101T200000" "DTEND;$BER:20270104T080000" 'RRULE:FREQ=WEEKLY'

series override-moved-outside 20270111T000000Z 20270118T000000Z "$BERLIN" <<EOF
BEGIN:VEVENT
DTSTART;$BER:20270104T100000
DTEND;$BER:20270104T110000
RRULE:FREQ=WEEKLY;BYDAY=MO,WE
END:VEVENT
BEGIN:VEVENT
RECURRENCE-ID;$BER:20270113T100000
DTSTART;$BER:20270220T150000
DTEND;$BER:20270220T160000
END:VEVENT
EOF
series override-moved-inside 20270218T000000Z 20270223T000000Z "$BERLIN" <<EOF
BEGIN:VEVENT
DTSTART;$BER:20270104T100000
DTEND;$BER:20270104T110000
RRULE:FREQ=WEEKLY;BYDAY=MO,WE
END:VEVENT
BEGIN:VEVENT
RECURRENCE-ID:20270113T090000Z
DTSTART;$BER:20270220T150000
DTEND;$BER:20270220T160000
END:VEVENT
EOF
series override-all-day 20270301T000000Z 20270401T000000Z <<'EOF'
BEGIN:VEVENT
DTSTART;VALUE=DATE:20270301
RRULE:FREQ=WEEKLY;COUNT=4
END:VEVENT
BEGIN:VEVENT
RECURRENCE-ID;VALUE=DATE:20270315
DTSTART;VALUE=DATE:20270316
END:VEVENT
EOF
series override-without-series 20270101T000000Z 20270401T000000Z "$BERLIN" <<EOF
BEGIN:VEVENT
RECURRENCE-ID;$BER:20270113T100000
DTSTART;$BER:20270113T110000
DTEND;$BER:20270113T120000
END:VEVENT
BEGIN:VEVENT
RECURRENCE-ID;$BER:20270210T100000
DTSTART;$BER:20270210T140000
DTEND;$BER:20270210T150000
END:VEVENT
EOF

echo "Series where RFC 5545 and the server are expected to disagree (server-findings 50)"

event rfc-dates-and-rule 20270101T000000Z 20270301T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T080000" "DTEND;$BER:20270104T090000" 'RRULE:FREQ=WEEKLY;COUNT=4' \
    "RDATE;$BER:20270210T080000"
event rfc-date-period 20270101T000000Z 20270301T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T080000" "DTEND;$BER:20270104T090000" \
    'RDATE;VALUE=PERIOD:20270210T080000Z/PT3H'
event rfc-monthly-in-months 20270101T000000Z 20280101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270115T080000" "DTEND;$BER:20270115T090000" 'RRULE:FREQ=MONTHLY;BYMONTH=1,6'
event rfc-weekly-in-month 20270101T000000Z 20270801T000000Z "$BERLIN" \
    "DTSTART;$BER:20270601T080000" "DTEND;$BER:20270601T090000" 'RRULE:FREQ=WEEKLY;BYMONTH=6;COUNT=8'
event rfc-daily-on-month-days 20270101T000000Z 20270301T000000Z "$BERLIN" \
    "DTSTART;$BER:20270101T080000" "DTEND;$BER:20270101T090000" 'RRULE:FREQ=DAILY;BYMONTHDAY=1,15'
event rfc-daily-workdays-gap 20270325T000000Z 20270403T000000Z "$BERLIN" \
    "DTSTART;$BER:20270320T023000" "DTEND;$BER:20270320T031500" 'RRULE:FREQ=DAILY;BYDAY=SA,SU,MO,TU'
event rfc-yearly-day-without-month 20270101T000000Z 20280101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T080000" "DTEND;$BER:20270104T090000" 'RRULE:FREQ=YEARLY;BYDAY=1MO,-1MO'
event rfc-yearly-twentieth-monday 20270101T000000Z 20290101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270517T080000" "DTEND;$BER:20270517T090000" 'RRULE:FREQ=YEARLY;BYDAY=20MO'
event rfc-yearly-month-day-overflow 20270101T000000Z 20280101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270131T080000" "DTEND;$BER:20270131T090000" 'RRULE:FREQ=YEARLY;BYMONTH=1,2,3'
event rfc-week-number-default-day 20270101T000000Z 20300101T000000Z "$BERLIN" \
    "DTSTART;$BER:20270519T080000" "DTEND;$BER:20270519T090000" 'RRULE:FREQ=YEARLY;BYWEEKNO=20'
event rfc-last-week-number 20270101T000000Z 20300101T000000Z "$BERLIN" \
    "DTSTART;$BER:20271227T080000" "DTEND;$BER:20271227T090000" 'RRULE:FREQ=YEARLY;BYWEEKNO=-1;BYDAY=MO'
event rfc-day-366 20270101T000000Z 20330201T000000Z "$BERLIN" \
    "DTSTART;$BER:20281231T080000" "DTEND;$BER:20281231T090000" 'RRULE:FREQ=YEARLY;BYYEARDAY=366'
event rfc-repeated-hour 20271030T000000Z 20271102T000000Z "$BERLIN" \
    "DTSTART;$BER:20271001T023000" "DTEND;$BER:20271001T024500" 'RRULE:FREQ=DAILY'
event rfc-minutely 20270104T000000Z 20270105T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T080000" "DTEND;$BER:20270104T080500" 'RRULE:FREQ=MINUTELY;INTERVAL=30;COUNT=5'
event rfc-secondly 20270104T000000Z 20270105T000000Z "$BERLIN" \
    "DTSTART;$BER:20270104T080000" "DTEND;$BER:20270104T080500" 'RRULE:FREQ=SECONDLY'
event rfc-zero-length-at-start 20270105T080000Z 20270108T000000Z '' \
    'DTSTART:20270104T080000Z' 'RRULE:FREQ=DAILY'
event rfc-custom-zone 20270320T000000Z 20270420T000000Z "$CUSTOM" \
    'DTSTART;TZID=Ship Time (custom):20270326T100000' 'DTEND;TZID=Ship Time (custom):20270326T110000' \
    'RRULE:FREQ=WEEKLY'
event rfc-unsupported-rule 20270101T000000Z 20270401T000000Z "$BERLIN" \
    "DTSTART;$BER:20270131T080000" "DTEND;$BER:20270131T090000" \
    'RRULE:RSCALE=GREGORIAN;FREQ=MONTHLY;SKIP=FORWARD'
series rfc-this-and-future 20270101T000000Z 20270301T000000Z "$BERLIN" <<EOF
BEGIN:VEVENT
DTSTART;$BER:20270104T100000
DTEND;$BER:20270104T110000
RRULE:FREQ=WEEKLY;COUNT=6
END:VEVENT
BEGIN:VEVENT
RECURRENCE-ID;RANGE=THISANDFUTURE;$BER:20270118T100000
DTSTART;$BER:20270119T140000
DTEND;$BER:20270119T160000
END:VEVENT
EOF

python3 - "$WORK/manifest" >"$OUT/ical-series-manifest.json" <<'PY'
import json, sys
rows = [line.rstrip("\n").split("\t") for line in open(sys.argv[1])]
json.dump([dict(name=n, start=s, end=e, step=step, status=int(code)) for n, s, e, step, code in rows],
          sys.stdout, indent=1)
print()
PY

echo "Free/busy"
# Busy, tentative and unavailable time in a week where the account has nothing else.
busy() { # NAME LINE…
    local name="$1"
    shift
    printf '%s\r\n' 'BEGIN:VCALENDAR' 'VERSION:2.0' 'PRODID:-//Nextcloud Mail (macOS)//Recurrence recorder//EN' \
        'BEGIN:VEVENT' "UID:ncmail-ws45-$name" 'DTSTAMP:20261224T000000Z' "SUMMARY:$name" "$@" \
        'END:VEVENT' 'END:VCALENDAR' \
        | dav PUT "$CALENDAR/$name.ics" --fail -H 'Content-Type: text/calendar; charset=utf-8' --data-binary @- -o /dev/null
}
busy busy-confirmed 'DTSTART:20330207T090000Z' 'DTEND:20330207T100000Z' 'RRULE:FREQ=DAILY;COUNT=2'
busy busy-tentative 'DTSTART:20330207T130000Z' 'DTEND:20330207T140000Z' 'STATUS:TENTATIVE'
busy busy-transparent 'DTSTART:20330207T150000Z' 'DTEND:20330207T160000Z' 'TRANSP:TRANSPARENT'

ADDRESS="$(dav PROPFIND "$SERVER/remote.php/dav/principals/users/$LOGIN/" -H 'Depth: 0' \
    --data '<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop><c:calendar-user-address-set/></d:prop></d:propfind>' \
    | grep -o 'mailto:[^<]*' | head -1)"
printf '%s\r\n' 'BEGIN:VCALENDAR' 'VERSION:2.0' 'PRODID:-//Nextcloud Mail (macOS)//Recurrence recorder//EN' \
    'METHOD:REQUEST' 'BEGIN:VFREEBUSY' 'UID:ncmail-ws45-freebusy' 'DTSTAMP:20261224T000000Z' \
    'DTSTART:20330207T000000Z' 'DTEND:20330209T000000Z' "ORGANIZER:$ADDRESS" "ATTENDEE:$ADDRESS" \
    'ATTENDEE:mailto:nobody@example.org' 'END:VFREEBUSY' 'END:VCALENDAR' >"$OUT/ical-freebusy-request.ics"
dav POST "$HOME_URL/outbox/" --fail -H 'Content-Type: text/calendar; charset=utf-8; method=REQUEST' \
    --data-binary "@$OUT/ical-freebusy-request.ics" -o "$WORK/freebusy.xml"
calendar_data "$WORK/freebusy.xml" >"$OUT/ical-freebusy-reply.ics"
# The account's own address is the operator's; every other byte is the server's.
sed -i '' -e "s#$ADDRESS#mailto:user@example.com#g" "$OUT/ical-freebusy-request.ics" "$OUT/ical-freebusy-reply.ics"

rm -f "$FIXTURES"/ical-series-* "$FIXTURES"/ical-freebusy-*
cp "$OUT"/* "$FIXTURES"/
echo "done: $(find "$OUT" -name 'ical-series-*.ics' | wc -l | tr -d ' ') series files"
