---
id: SM1445
title: "SM1445: the bad-URL blocker, for agents and for a site that serves a built-in pattern"
subtitle: "Three requests from a site owner, held until after stable (ruling 246): an agent adds patterns, an agent sees blocked addresses, and a built-in pattern can be edited or switched off."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-12
raised-by: "a site owner's requests R1, R2 and R4, ruling 246"
area: security
status-note: "SHIPPED (0.17.3, PENDING) on n851. R1: add_bad_url_pattern and bad-url-pattern-add add one pattern to bad_url_extra; R2: list_bad_url_blocks and bad-url-blocks (with ip) read the blocks, one address and why; R4: bad_url_builtin_off switches a built-in off by name. All under manage_config, instance-wide. R3 was SM1444 (0.17.0). Register entry drafted, awaiting the release manager."
---

# What was asked

The owner of a site that was probed asked for four things. R3 (credential-file patterns) is
SM1444, shipped in 0.17.0. The other three are features that waited until after stable, in
0.17.x edge (ruling 246, 12 Nov 2026, the feature freeze of ruling 228). 0.17.0 and 0.17.1 are
stable, so they were built together on n851.

# What was built

```datatable
columns: Request | Control API | MCP | Grant
widths: 3cm | 5cm | 5cm | X
bold: 1
tone: medium
---
R1 add a pattern | `bad-url-pattern-add` | `add_bad_url_pattern` | `manage_config`, unconfined
R2 read the blocks | `bad-url-blocks` (and `ip`) | `list_bad_url_blocks` | `manage_config`, unconfined
R4 a built-in off | the Config page; `lazysite.conf` | none, on purpose | the site owner
```

No new capability. The blocker's list, block and unblock actions already sat under
`manage_config` (SM128, SM704), and the Config page that holds the blocker's settings is a
`manage_config` page. The two new doors are the instance's (the blocker's stores and its key
belong to the instance), so a grant confined to some domains is refused: the add by its
`instance_wide` declaration, as for `bad-url-block`, and the read by asking the same rule itself
(the declaration is for writes). The list of blocked addresses was readable to such a grant
before, and now is not.

## R1: an agent adds a pattern

One pattern at a time onto `bad_url_extra`, through the one conf writer, under its lock, so two
adds do not drop each other's. The rule is one function, `Lazysite::BadUrl::validate_extra`,
which the Config page's save (its descriptor names it) and the agent's add both apply: a
pattern is 3 to 120 printable characters with no space, at least one a letter or digit (a
pattern is a substring of the request path, so a short or plain one matches nearly every
address), the list holds at most 100, and a pattern that sits inside an address the site serves
is refused naming that address (a page of the content tree, the front page, the manager, the
sign-in page, the engine's assets). Adding what is already there is not an error. The audit trail
records the account, the action `bad-url-pattern-add`, the pattern as the target and the door as
the origin, a refusal included, and the site's content history commits the conf change as the
account. The tool cannot remove a pattern; that stays on the Config page.

## R2: an agent reads the blocks

`bad-url-blocks` answers what the Config page shows a sysop: each blocked address with when,
the hit count and the last path, or who blocked it by hand; the site's own patterns; the
built-ins switched off. With `ip` it answers for one address: blocked or not, and why in a
sentence. Read only: no unblock, no counter reset, and the hit counters (which the page does not
show) are not read. A blocked-address store that exists and cannot be read or decoded is a
refusal of kind `fault`, never an empty list or "not blocked" (ruling 206).

## R4: a built-in switched off, per site

`bad_url_builtin_off` in the site's own `lazysite.conf` names built-in probe paths the site
serves on purpose (`console/`, `vendor/`, `.php`, `.docker/`, ...). The names are made from the
same source text the guard counts, so the two cannot disagree. `lazysite.conf` is written only
when a site is first provisioned, so the choice survives every upgrade (t/tools/698). To edit
a built-in, switch it off and add a narrower pattern to `bad_url_extra`: `/console/login` stays
counted and the rest of `/console/` does not. A name that is not a built-in is refused at save,
naming the names; in a hand-edited file it switches nothing off (the blocker still counts it,
never counts less) and `lazysite check` says it is a failure with the remedy. A built-in that IS
switched off is named by `lazysite check` as a warning on every run. An agent cannot switch a
built-in off: that lowers the guard and is the site owner's.
