---
id: SM1544
title: "SM1544: a booking request is a form handler, and its ICS is a good standard one"
subtitle: "A visitor requests a time; the organiser gets a correct ICS and accepts or declines; the requester is told by email. Free/busy is read from the site's own table and, at the moment of sending, from the organiser's remote calendar. Time zones, DST and the ICS fields are the quality bar."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-03
raised-by: "the release manager, 3 December 2026 (chat)"
area: forms
status-note: "Filed from the release manager's design in chat; its six questions were ruled the same day (ruling 370): read the ICS feed and publish one, no CalDAV client; the meeting URL takes any sanitised form field the organiser names; one VEVENT per row; an unanswered request holds its slot for an organiser-set time; one organiser per form; an extension. Candidate, ready to build."
---

# What is asked

A booking feature in the manner of Calendly or cal.com, built the lazysite way. It is shaped by the release manager's design, 3 December 2026.

- **It is a request, not a booking.** The visitor asks for a time. Nothing is confirmed until the organiser accepts. This is the safest and simplest flow: an edge-case double booking reaches a person, who deals with it.
- **It is a form handler.** A native form posts to a handler of type `booking`. There is no new page type and no new door.
- **The organiser's calendar stays the owner of the event.** lazysite sends the organiser an ICS that their own calendar app takes as the organiser's event, so they keep editing it there afterwards.
- **The quality bar is the ICS and the time zones.** Most products' ICS works only inside their own ecosystem. lazysite's must be correct by the standard, so it works in any app.

# The flow

```datatable
columns: Step | What happens
widths: 3.4cm | X
bold: 1
---
1 Request | The visitor picks a time from slots the page offers and submits the form. The handler writes a row to the bookings table, status `requested`
2 Check | At the moment of sending, the handler checks the slot against the table's accepted bookings and the organiser's remote busy times (below). A slot that is taken is refused with a plain message; nothing is sent
3 To the organiser | An email with the ICS attached: the event with the organiser as `ORGANIZER` and the requester as `ATTENDEE`. It carries two signed links: accept and decline. The manager also offers both on the row
4 Accept or decline | The row becomes `accepted` or `declined`
5 To the requester | An email saying which. An acceptance carries the ICS as an invitation from the organiser (iMIP, RFC 6047); a decline carries none
```

# Free/busy

- **The table:** accepted bookings, and requests not yet answered, held for a configurable time.
- **The organiser's remote calendar:** read in, so the page offers no slot the organiser is already busy in.
  - Read by the extension on a schedule, from the calendar's read-only ICS feed, which most servers publish (Nextcloud, Google, Fastmail). It goes through the existing egress controls.
  - Checked again at the moment of sending (step 2), so a slot taken since the last refresh is caught.
  - A CalDAV query proper (REPORT with an XML body) is out: ruled, the ICS feed alone (ruling 370).
- **Rules:** opening hours per weekday, slot length, a buffer between slots, the earliest and latest bookable time, all in the organiser's time zone.

# Time zones and DST

This is the part that matters most.

- **Storage:** each time is stored as UTC, together with the IANA zone it was made in. That zone is the organiser's for the rules and the requester's for display.
- **Slots:** made in the organiser's zone, so a 09:00 slot stays 09:00 local across a DST change.
  - A slot that falls in a non-existent local hour (spring forward) is not offered.
  - A local time that occurs twice (fall back) is offered once, named by its UTC offset.
- **Display:** the page shows times in the visitor's zone, taken from the browser, and names both zones wherever they differ.
- **In the ICS:** `DTSTART` and `DTEND` carry a `TZID`, and a full `VTIMEZONE` component goes with them, generated from tzdata with its DST rules, so a client without the zone still reads it right.
- **Tests:** the DST boundaries of at least Europe/London, America/New_York and a southern-hemisphere zone (Australia/Sydney), plus a zone with a 30-minute offset (Asia/Kolkata).

# The ICS

Correct by RFC 5545, and by RFC 6047 for the email.

```datatable
columns: Field | Rule
widths: 3cm | X
bold: 1
---
Form | CRLF line ends; lines folded at 75 octets; commas, semicolons and backslashes escaped in text
`UID` | Stable for the booking: the same booking always has the same UID
`SEQUENCE` | Starts at 0 and rises with every change lazysite sends, so a client updates the event and does not add a copy
`DTSTAMP`, `CREATED`, `LAST-MODIFIED` | Always set, in UTC
`ORGANIZER`, `ATTENDEE` | `mailto:` with a `CN`; the attendee carries `PARTSTAT`, `ROLE` and `RSVP`
`METHOD` and `STATUS` | `REQUEST` and `CONFIRMED` on acceptance; `CANCEL` and `CANCELLED` if the organiser cancels later
`SUMMARY`, `DESCRIPTION` | From the organiser's settings, with variables
`LOCATION`, `URL` | Prefilled by the organiser, with variables (below)
`VALARM` | Optional: a reminder the organiser sets
Email | `text/calendar; method=REQUEST` as its own MIME part, with a `.ics` attachment as well, as clients differ
```

## Variables in the organiser's fields

The organiser writes `LOCATION`, `URL`, `SUMMARY` and `DESCRIPTION` with Template Toolkit variables, so a meeting room is made for each booking. For example:

```text
https://meet.jit.si/[% booking.name_nospace %]
```

The variables available are the booking's fields:

- the requester's name, with and without spaces;
- the date and time in the organiser's zone;
- a booking reference.

A meeting-room URL is public. It takes whichever form field the organiser names, sanitised for a URL (ruling 370).

# A table as a shared calendar

- **Shared management:** the bookings table can be shared with a group under the table's existing permissions, so several people manage one calendar.
- **A feed of dates:** a site can publish an ICS feed built from a data table, for example a recurring event's dates. It is made simple:
  - one `VEVENT` per row;
  - a stable `UID` per row, and a `SEQUENCE` that rises when the row changes;
  - the organiser as `ORGANIZER`, so subscribers see where it comes from.

  Ruled: one `VEVENT` per row, with no `RRULE` (ruling 370).

# What exists and what is new

```datatable
columns: Need | State
widths: 4.4cm | X
bold: 1
---
Form writes a row | Exists in core: native forms and data tables
Email to the requester | Exists in core: the smtp handler's `to_field` (SM877), rate-limited
Approve on a row | Exists in core: a form can ask for the manager's approve button
Scheduled jobs, egress | Exist in core: the scheduler and the egress controls
The `booking` handler, slots, the check at send | New, in the extension
Reading the remote ICS feed | New, in the extension: it is not a source format in core
ICS writer with `VTIMEZONE` and iMIP email | New, in the extension
Signed accept and decline links | In the extension; it reuses a core signed-link mechanism if one fits
ICS feed from a table | New, in the extension
Refusing a second row for one slot | To check: whether data tables can refuse it today. If they cannot, the extension checks at send, and the organiser deals with a rare double booking, as ruled
```

# The extension boundary

The release manager, 3 December 2026: core is to be pressed smaller. So:

- **The extension carries all of it:** the handler, slots, time zones, the ICS reader and writer, the feeds and the links.
- **Core gains nothing for this feature by default.** A change to core is made only where the extension cannot work without it, and it is then a generic hook that any extension could use, filed and ruled on its own.
- **Dependencies:** the iCalendar and time-zone libraries (the Debian Perl packages for iCalendar parsing and recurrence expansion, and tzdata) are the extension's, not core's.

# Questions for ruling

All six were ruled by the release manager on 3 December 2026 (ruling 370).

1. **Remote calendar:** the ICS feed alone, or a CalDAV client as well?
   **Ruled: read and publish will do.** lazysite reads the organiser's published ICS feed and publishes its own. There is no CalDAV client.
2. **The meeting URL:** built from the requester's name, or from a booking reference?
   **Ruled: from whatever variable the organiser writes.** Any form field may be used, sanitised for a URL.
   - A fixed URL, such as a personal Zoom room, needs no variable.
   - A dynamic one, such as Jitsi, may use any field.
   - A UUID is possible, but is not nice for people to read.
3. **A recurring series in a table's feed:** an `RRULE`, or one event per row?
   **Ruled: something simple:** one `VEVENT` per row, with no `RRULE`.
4. **A request not yet answered:** does it hold its slot, and for how long?
   **Ruled: it holds its slot until a hold time the organiser sets runs out.** The organiser sets it from how long their remote calendar takes to show the event.
5. **Several organisers:** one organiser per form to start, or a choice of organisers?
   **Ruled: one organiser per form.**
6. **Where it lives:** in core, or as an extension, like the Odoo connector?
   **Ruled: an extension.**
