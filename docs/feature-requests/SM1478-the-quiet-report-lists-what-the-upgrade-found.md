---
id: SM1478
title: "SM1478: the quiet report lists what the upgrade found"
subtitle: "The 0.17.2 rollout of 32 sites printed about ninety finding lines. Messages that differ only by a count or the order of a list were separate lines, one unreadable directory was several, and a site's own content warnings were most of the rest."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-17
raised-by: "the release manager, on the 0.17.2 rollout"
area: tools
status-note: "SHIPPED (0.17.3): BUILT, not yet released (n868). Tools only (the rollout's quiet report); no engine change, and what is checked or refused is unchanged. Builds on SM1453 and SM1457. t/tools/770."
---

# What happened

The 0.17.2 rollout updated 32 sites and printed a quiet report of about ninety finding lines. That
rollout ran before SM1453 and SM1457 were built. Three things made it long:

1. Lines that are one message were several, because a number in a count clause or the order of a
   listed set differed: `probe could not run: the check gave no probe verdict (exit 0): 64 ok, 4
   warning(s), 0 failure(s)` nine times with different counts; `a file the engine refuses is still
   being served ... .pdf, .txt, .css, .gz served, .png, .dat refused` twice with the extensions in a
   different order.
2. One site's one unreadable private directory gave six lines: the ACL probe, the address-profile
   walk, and four of the check's walks, each in its own words.
3. A site's own content warnings (a page with no description or title, shared titles, the old
   "manager" account, the `trusted_proxies` reminder, a `sites/` root that is not declared, data
   tables naming no domain, `db:` with `| html`, pages shadowing a newer manual, an app naming no
   icons) were most of the lines. They are the site's content, not the upgrade's result.

# What the base already does

SM1453 reads the probe's cache verdict as a verdict, so the first example's `exit 0` line is no
longer made by a cache residue; t/tools/683 pins that. SM1457 counts a site's unchanged check
warnings in one standing line and folds an unreadable directory named by several walks into one
line (its Permission denied form). Both are kept as they are. What remains is below.

# The requests

R1 - a number or an order is not a different message
: Findings are grouped on a normalised text. A number in a count clause (`64 ok`, `4 warning(s)`,
  `3 public page(s)`, `2 directories`) and the order of a run of `.ext` names do not make a
  message distinct. The one line shows the sites, and where the numbers differ, the numbers by
  site underneath it.

R2 - one site and directory, one line, naming the checks
: The line for an unreadable directory now ends `; checks that could not look: ...`, naming the
  walks that met it (the check's walks in the check's words, the installer's walks by their
  headings).

R3 - content warnings are one line
: A `lazysite check` finding that is a known content warning and is not an upgrade finding folds
  into `N sites have content warnings - lazysite check --domain DOMAIN shows each: SITES (full
  list: FILE)`. What is an upgrade finding is a declared list in `split_findings`: a refused or
  unreadable path, a probe result or one that could not run, a content-history failure, a site
  root that did not answer, a failure. What is a content warning is a second declared list. A check
  line in neither is UNKNOWN and stays listed, so a new kind of finding is never hidden.
  `--verbose` prints everything, as before; the full-list file still holds every line.

# Settled when built

- Where R3 applies: to the check's findings that are CHANGED since the site's last rollout (the
  ones SM1457 lists). A site's unchanged warnings were already one count, and a first rollout, with
  no record, still counts every warning in that standing line.
- Not a register entry: this changes only how the rollout prints its findings. What is checked,
  what is refused and what is written are unchanged.
- t/tools/770 runs the shipped functions over a fixture: three differing tallies are one line,
  two orders of an extension list are one line, six messages about one directory are one line
  naming the checks, known content warnings on four sites are one line, an unknown message, a
  root that did not answer and a content-history failure stay listed, and `--verbose` prints
  everything. It fails on the base script (four subtests).
