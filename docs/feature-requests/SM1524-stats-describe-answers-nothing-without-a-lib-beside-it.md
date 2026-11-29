---
id: SM1524
title: "SM1524: stats.pl --describe answers nothing when there is no lib beside it"
subtitle: "The describe path lists the trail days, which loads Lazysite::Paths; with no lib on the path the script dies before it prints, so the bench's extension list is always short of stats."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-29
raised-by: "the developer agent, from the SM1520 follow-up (n901) and the 0.17.8 bench"
area: extensions
status-note: "SHIPPED (PENDING), n906: R1 and R2 built. _trail_days guards the directory lookup, so --describe prints with no lib and offers no days; a site with the lib lists its days as before. t/unit/lib/328 fails on the old code."
---

# What was seen

The bench lays a site out so that `extensions/stats.pl` has no `lib/Lazysite` at `$bin/lib`,
`$bin/../lib` or `$bin/../../lib`. There `perl stats.pl --describe` prints nothing and exits 2. The
extension list (`action_extension_list`) takes an empty answer as "no descriptor" and drops the
extension, so the list the bench measures is always one extension short, and SM1520's follow-up (n901)
had to keep such a list as partial for 60 seconds to stop every call rebuilding it.

Run on a copy of the script in a directory with no lib:

```text
Can't locate Lazysite/Paths.pm in @INC ... at ./stats.pl line 562.
```

# Why

The `BEGIN` block says "the loads are lazy, so --describe answers even where the tree is not found".
It does not, because the describe block builds its `actions` list with `_trail_days()`:

```text
_lz(".")          stats.pl line 562   (require Lazysite::Paths)
_trails_dir()     stats.pl line 2487
_trail_days()     stats.pl line 2044
the --describe block                  stats.pl line 761
```

`_lz` is the one place that asks the resolver where the engine tree is. A descriptor that lists the
days that have a trails file needs the site's directory, and so needs the lib.

# Proposed fix

R1
: `--describe` answers without the lib. When `Lazysite::Paths` cannot be loaded, `_trail_days` returns
  an empty list (no days offered) and the descriptor is printed; it does not die. The same answer a
  site with no trails directory gives.

R2
: Nothing else changes. The trails directory stays in the extension list's fingerprint (SM1520), so
  a site that has the lib still lists its days.

# Test

`t/unit/lib`: copy `stats.pl` to a directory with no lib, run `--describe`, and hold that it prints a
descriptor with `id` `stats` and an empty `choices` list. It fails against the script at 0.17.8,
which exits 2 with no output.
