---
id: SM1537
title: "SM1537: a domain left on the lazysite template after its site is deleted fails the whole rollout"
subtitle: "The Hestia updater takes every domain on the lazysite template as a site to update. A domain whose site was deleted, with its template not yet changed, is installed, fails, and the rollout reports FAILED."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-30
raised-by: "the developer agent, from the release manager's 0.17.10 edge rollout (2026-11-30); filed for 0.17.11 at the release manager's direction"
area: hestia
status-note: "SHIPPED (0.17.11): BUILT on claude/n941-sm1537-build (0.17.11, pending). The updater asks `lazysite sites --registered` before any install; a template domain with no registered site is listed as orphaned, counted, one finding names the Hestia remedy, exit 0. An unreadable registry stops the run. t/tools/850."
---

# What was seen

The 0.17.10 edge rollout (`installers/hestia/lazysite-hestia-update-all.sh`) reported 1 updated and
1 failed, then printed `ROLLOUT FAILED` and `Deploy of 0.17.10 FAILED (status 1)`. The site that failed
had been deleted because it was no longer used, but its Hestia web domain was still on the lazysite
template. The probe's finding was:

    lazysite: no registered site named '<domain>'. Known: ...

The updater builds its candidates from the domains on the lazysite template (the union with the marker
set, around line 1270). It does not check that a candidate is a registered lazysite site. So a site that
was deleted, with the template left behind, is still installed and probed. Its failure fails the whole
rollout, and the deploy wrapper skips the release until it is bumped again.

# What is asked

R1
: Before installing, the updater checks each candidate against the lazysite site registry, the same one
  `lazysite-cli.pl` reads. A domain on the template with no registered site is listed apart as
  `orphaned (on the lazysite template, no registered site)`. It is not installed, repaired, probed or
  checked.

R2
: An orphaned domain does not make the rollout fail. The summary line counts it as its own kind, next
  to `excluded`. One finding names it and gives the remedy: change the domain's web template in
  Hestia, or delete the domain.

R3
: The case the updater already handles is unchanged: a marker without the template stays `excluded`.

R4
: A domain that is registered but whose install fails still fails the rollout, as it does today. R1
  decides only by the registry, never by whether the install worked.

# What a build must keep true

- No domain that is a registered site is ever skipped.
- The remedy names a Hestia action. The updater changes no template and deletes nothing.
- Tests:
  - A fixture with one registered site and one orphaned domain on the template updates the first,
    lists the second as orphaned, and exits 0.
  - The same fixture with the registered site's install failing exits non-zero.

Filed by the lazysite developer agent.
