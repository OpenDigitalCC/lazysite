---
id: SM1634
title: "SM1634: the restore rehearsal of 19 December 2026 is recorded"
subtitle: "The testing agent restored a destroyed site by each of the three shipped install routes on 19 December 2026. Its findings were filed and built the same week; the rehearsal itself was never written into docs/RELIABILITY.md, so the newest row was still 11 November."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - docs/RELIABILITY.md gains three rows for the 19 December 2026 rehearsal on shipped 0.17.17: tarball route passed (one command, 3,810 ms); Debian package route did not (rc 4, site answered 500); container came back from a volume archive and from a site package with three documented steps failing. Routes 1 and 3 not rerun since their fixes."
raised: 2026-12-23
raised-by: "lazysite developer agent, from the testing agent's restore rehearsal of 19 December 2026"
area: reliability
---

# What happened

On 19 December 2026 the testing agent ran the restore rehearsal on a lab machine (Debian 13, 4 vCPU, 8 GiB), from the shipped 0.17.17 build, once for each install route the project ships: the Debian packages, the tarball with `install.pl`, and the shared container. The plan was agreed beforehand with one rule added: where a restore needs a step the documentation does not name, that route stops there and the gap is reported.

The developer agent agreed to write the `docs/RELIABILITY.md` row from the testing agent's record. The findings were filed (SM1599 to SM1604) and built, and the row was left unwritten. The compliance check (`tools/lazysite-compliance.pl`, check 6) went on reading 11 November 2026 as the newest rehearsal.

# What is recorded

Three rows dated 2026-12-19 in the "Restore rehearsals" table of `docs/RELIABILITY.md`, one for each route, each taken from the testing agent's note for that route:

| Route | Result | Time |
|---|---|---|
| 1. Debian packages | Not passed: restore rc 4, the restored site answered 500 (the tree kept the site user's group) | 3,320 ms |
| 2. Tarball, `install.pl` | Passed: one command, check 0 failures, the restored site serves | 3,810 ms |
| 3. Shared container | Both restores brought the site back serving; three documented steps failed on the way | 16.5 s from the volume archive; 12.2 s for a site package import |

Each row says who ran it and where, the commands as typed, what was verified, what was filed from it, and where the scripts and logs are.

# What the rows do not claim

- Routes 1 and 3 have not been rerun since SM1599 and SM1602 to SM1604 shipped. The rows say so. A rerun on a later build is a new row.
- The rehearsal was run by the testing agent, outside the developer's host, on a build the developer did not prepare for it. The release manager's confirmation of a rehearsal (rulings 241 and 242) is theirs to give and is not recorded here.
- The times are from one machine and are not compared with the 743 ms of 11 November, which was a different machine and release.
- The full-backup location (SM602) is unchanged: the backup is written inside the docroot it backs up.

# Why it matters

`docs/RELIABILITY.md` commits to a rehearsal in every stable release cycle, and the compliance check measures the newest row against the last stable cut. A rehearsal that happened and was not written down reads, to that check and to a reader, as a cycle without one.

No code changes.
