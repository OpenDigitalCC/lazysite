---
id: SM1521
title: "SM1521: manager UI feedback from edge"
subtitle: "Fourteen screen items from the release manager's walk through the edge manager, and the default address profiles for private and non-routable networks, with the list checked."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-29
raised-by: "the release manager, walking the edge manager at 0.17.7"
area: manager-ui
status-note: "CANDIDATE: reported, not investigated. The default address profiles' list is checked (see U15); the rest is as reported."
---

# What was reported

Each item is as the release manager reported it, in the manager on edge at 0.17.7. Nothing here
is investigated yet: a slow page is reported as slow, and the cause is for the build to find
and measure before changing anything.

```datatable
columns: Ref | Screen | Report | Asked for
widths: 1.2cm | 3cm | X | X
bold: 1
---
U1 | Bad-URL auto-blocker | The address list is shown inline. Blocking an address takes no profile. | Show the address list in a modal. A block can choose an address profile.
U2 | Files | The file list is slow to load: icons appear first, then the files. | Find where the time goes, measure it, then fix it.
U3 | Link audit | The run ends with a status of done and no word of where its output is. | Say where the result is, or show it.
U4 | Address profiles: manager only from | A text box. | A select of the defined profiles.
U5 | Address profiles | Each profile is a text list. | A table, one row per profile (name, entries, last changed, edit, delete).
U6 | Themes: browse the repo | The table has no column headers, so its numbers and boxes are unexplained, and its columns do not line up. | Column headers and aligned columns.
U7 | Extensions | Each extension's edit button does what the configure button at the top does. | Remove the per-extension edit button.
U8 | Schedule: new entry | The id field's purpose is unclear. | If it is an internal reference, generate it and do not ask. If people type it, make it a text field with a label that says what it is.
U9 | Cache | The screen is called cache, but it holds only the page cache, and other caches exist. | Call it page cache.
U10 | Data tables | The page is slow to load. | As U2: measure, then fix.
U11 | Stats | Every card starts open. Summary carries the visit details as well as the boxes. | Start every card collapsed except the summary and visits per day. Move the visit details to their own card. Summary keeps the boxes, including who's calling and hits per day.
U12 | Every screen | One action is called settings, edit or configure on different screens. | Check the lexicon and use one word for one action.
U13 | Files: limited by address profile | Every profile is listed, which can be a long list. | A select-and-add control, like the one for people and groups.
U14 | Files: edit | Editing from the file editor and editing from the file list use different dialogs. | Both reuse the same modal.
```

# U15: default address profiles for private and non-routable networks

Add two profiles as shipped defaults, `private_non_routable_subnets_ipv4` and
`private_non_routable_subnets_ipv6`. The proposed list was checked against the IANA special-purpose
registries before it was written here.

## IPv4

```datatable
columns: Entry | What it is | Check
widths: 3.5cm | X | 4cm
---
10.0.0.0/8 | RFC 1918 private | Correct.
172.16.0.0/12 | RFC 1918 private | Correct.
192.168.0.0/16 | RFC 1918 private | Correct.
169.254.0.0/16 | Link-local (RFC 3927) | Correct.
100.64.0.0/10 | Shared address space, carrier-grade NAT (RFC 6598) | Correct.
127.0.0.0/8 | Loopback | Not in the proposal. Added: the IPv6 list carries its loopback (`::1`), so the IPv4 list carries its own.
```

## IPv6

```datatable
columns: Entry | What it is | Check
widths: 3.5cm | X | 4cm
---
fc00::/7 | Unique local addresses (RFC 4193) | Correct.
fd00::/8 | The locally assigned half of fc00::/7 | Correct, but it lies inside fc00::/7, so it adds nothing. Kept only if the label is wanted.
fe80::/10 | Link-local, never routed | Correct.
2001:db8::/32 | Documentation (RFC 3849), never in production | Correct.
::1/128 | Loopback | Correct.
::/128 | Unspecified | Correct.
::ffff:0.0.0.0/96 | IPv4-mapped addresses | Left out. It holds every IPv4 address in IPv6 form, public ones included, so a profile carrying it would treat every client seen in mapped form as private. A mapped address is matched by its IPv4 form against the IPv4 profile.
```

Before the build adds these: the matcher must put a client seen as `::ffff:a.b.c.d` through the
IPv4 profile. That is what makes leaving out `::ffff:0:0/96` correct and not a gap. If it does
not, that is a defect in its own right and is filed on its own.

The defaults are written once, at install or when the profile is absent. They never overwrite a
profile of the same name that a manager has edited.
