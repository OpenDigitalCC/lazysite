---
id: SM1495
title: "SM1495: lint 321 counts every extension's names"
subtitle: "When SM1483 to SM1493 have landed, lint 321 widens from Odoo's names to every extension's, so a new line in core that names any extension fails."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: tests
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 15. Lint 321 widens after SM1483 to SM1493 (ruling 289), not before.

# What is in core today

`t/lint/321-core-names-no-extension.t` counts Odoo's names only (`odoo`, `OOM`, `oomd`): ruling 136
chose that so that SM1369 X7 empties the allow-list (`%ALLOWED`, 14 files and 133 lines today). Its
header says the other extensions' names (data, stats, briefs, remap and the rest) are "an ordinary word
a pattern cannot tell from prose".

# What moves

The lint's set of names grows to every extension's, each defined by what only the extension uses: its
script and module names, its action prefixes, its capability and job names, its directory, rather than
the bare word. The allow-list starts from what SM1483 to SM1493 leave in core and may only shrink.
Themes, domains and backups stay core until SM1481 to SM1492 are done, and are not extension names
here.

# What core keeps

The lint's rules: comments, POD and template comments are left out, a file over or under its count
fails, and the sabotage check stays.

# Guard tests

The lint is the guard. Its own test of a planted name in `lib/Lazysite/Paths.pm` fails naming the file
and line, for a data name and for a stats name as it does for Odoo's.

# Size, order and dependencies

Size S. After SM1483 to SM1493. SM1490 empties Odoo's part of the same list first.

# ADR 0007

No trigger fires.
