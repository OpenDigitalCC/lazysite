---
title: "lazysite - Reliability and resilience declaration"
subtitle: "SLOs, error budget, RTO/RPO, evidence mapping, and restore rehearsals (eight-dimension review D5)"
brand: plain
---

# Scope and ownership

This document is the project's declared **reference reliability posture**
for a single-host deployment - one web server, one filesystem, the CGI
processor and auth wrapper in front of a static tree. It exists to satisfy
the eight-dimension framework's Dimension 5 requirement that SLO, error
budget, RTO and RPO targets are recorded and mapped to failure-mode
evidence.

Ownership follows the model recorded in
`docs/review/2026-07-01-eight-dimension/90-prelaunch-operational-holds.md`
(decision of 2026-07-04): lazysite is deployed by many operators onto
their own infrastructure, so the operational reliability commitment is
**per implementation**. The project ships the mechanism (backups and
restore, `lazysite-check`, the failure-mode test suite, the access log
that measures availability) plus this reference declaration; **each
operator may override these targets for their deployment**. Where an
operator declares nothing, this reference posture is the posture of
record for their deployment class.

# Declared reference targets

```datatable
columns: Target | Value | Notes
widths: 4.4cm | 4.2cm | X
bold: 1
tone: medium
text: 3
---
Page-serve availability | 99.9% monthly | Anonymous page rendering and static serving - the product's core promise
Manager API and DAV availability | 99.5% monthly, p99 under 2 s | Authoring surfaces; lower target reflects upgrade windows and operator maintenance
Recovery Time Objective (RTO) | 4 hours | Operator-driven recovery via `lazysite-check --fix`, `install.pl --restore`, or `install.pl --restore-full`
RPO - site content | 24 hours | Bounded by a daily scheduled content backup (operator cron calling `action_backup_create`)
RPO - shipped code | 0 (zero loss) | Code is never backed up because it is never at risk - every release is an immutable git tag, re-installable at any time (ADR 0002)
RPO - auth and configuration | 24 hours | Bounded by a scheduled full-system backup, which captures `lazysite/` including the per-site HMAC secret and account store
```

The targets are those proposed in the 2026-07-01 review's holds document
(item 1) and carried through the 2026-07-10 Dimension 5 report. They are
declared now as the project's reference values; the launch-time hosting
decision confirms or overrides them per deployment.

# Which failures each RPO covers

An RPO is bounded by a backup, and a backup that shares the fate of what it
protects bounds nothing. `action_backup_create` writes into
`lazysite/backups/`, **inside the document root it is backing up** - which is
the right default (it needs no credentials and nothing to configure, and
`install.pl --restore` finds it unaided) and is not the whole story.

```datatable
columns: Failure | Docroot survives | Backup survives | RPO holds
widths: X | 3cm | 3cm | 2.6cm
bold: 1
tone: medium
---
A bad edit, a deleted page, a broken upgrade | yes | yes | **yes**
Disk loss, an errant `rm -rf`, a compromise reaching the tree | no | **no** | **no**
```

For the second class the stated 24-hour RPO is not met and cannot be: there
is nothing left to restore from. **An operator who needs the declared RPO to
hold against docroot loss must copy backups off the host**, and no shipped
mechanism does that for them today - it is an operator task, scheduled
alongside the backup itself.

Recorded here rather than left implicit because the 2026-08-26 rehearsal only
completed by copying the backup out before destroying the docroot, which a
real operator has no step for (SM602).

# Error budget

The budget is derived directly from the SLOs over a calendar month
(30-day basis):

```datatable
columns: Surface | SLO | Monthly error budget
widths: 5.2cm | 3.4cm | X
bold: 1
tone: medium
---
Page serving | 99.9% | ~43 minutes of unavailability, or the equivalent share of 5xx responses
Manager API and DAV | 99.5% | ~3 hours 40 minutes
```

Budget policy: when a deployment's page-serve budget for the month is
exhausted, no further edge-channel upgrades are applied to that
deployment until the budget window recovers - stability work (probes,
fixes, rehearsals) takes precedence over feature rollout. This is the
operation-phase instance of the framework's by-design prevention
pattern. Field incidents consume the budget: the 0.6.5–0.6.6 ownership
regression, which 500-ed the auth wrapper across 17 production sites,
is exactly the class of event this budget exists to price.

# Target-to-evidence mapping

The framework's letter pairs every declared target with a failure-mode
scenario. Each target above maps to evidence that already exists and
runs in the suite:

```datatable
columns: Target | Failure-mode evidence | Where
widths: 4cm | X | 5.4cm
bold: 1
tone: medium
text: 2
---
Page-serve availability | Disk-full injection (processor cache, DAV PUT, forms) - a torn cache rewrite is dropped and the old complete file survives; concurrent-writer races produce no interleaved file | `t/integration/13-write-failure.t` (4 subtests)
 | TT compile-cache faults - any compile-cache failure retries once on a fresh instance with the on-disk cache disabled, so an unwritable cache cannot take rendering down | `t/integration/13-layout-compile-cache.t`; `_tt_render` retry in `lazysite-processor.pl`
 | Unhandled processor `die` becomes a clean, logged and recorded 500 rather than a headerless crash (0.6.8) | die-guard wrapper in `lazysite-processor.pl` (SM140)
RTO 4 h | `lazysite-check` is the first-line repair tool: cache/TT writability probe, ownership repair, secrets-mode probe, `--fix` | `tools/lazysite-check.pl`
 | Content restore takes a `prerestore` safety snapshot first and refuses to proceed if that snapshot fails - the restore is itself recoverable | `lib/Lazysite/Manager/Backups.pm` (SM084, 0.5.37)
 | Cross-domain disaster recovery: `install.pl --restore-full <file> --docroot X [--domain Y]` restores a full-system backup from the shell, optionally rewriting the domain | `install.pl` (0.6.1)
RPO 0 (code) | The uncommitted-tree/tagged-release contract: a release is an immutable tag packaged from a clean checkout, so shipped code is always recoverable byte-exact from the tag | ADR 0002; `tools/release.sh`
RPO 24 h (content, auth/config) | Content backups plus full-system backups (config, auth, forms, nav, themes/layouts); scheduling is the operator-side half that bounds the window | `action_backup_create` / `action_backup_create('full')`
Validated failure modes | The 0.6.5–0.6.7 field-incident round - fresh-install trap, fleet ownership regression, TT compile-cache outage - each closed the loop from production failure to fix to probe/test, and demonstrated minutes-to-hours recovery with `lazysite-check --fix` | CHANGELOG 0.6.5–0.6.7; the probes and tests named above
```

The fail-open/fail-closed inventory behind these behaviours (security
decisions fail closed; availability-side auxiliaries fail open) is part
of the security model - see `docs/SECURITY.md` and
`docs/architecture/security.md`.

# Measuring availability

The SM140 first-party access log is the availability measurement source.
The processor records the outcome of every request - including the
500s emitted by the die-guard - to
`lazysite/logs/access-YYYYMMDD.jsonl`, with status codes, anonymised
visitor keys and a 90-day default retention that comfortably covers the
monthly reporting window. Availability for a month is computed from
those files as the share of requests answered without a 5xx status;
the error budget consumed is the complement. No external probe is
required for the measurement itself, though an external uptime probe
remains the recommended alerting complement (holds item 4) - the log
cannot record requests the host never received.

# Restore rehearsals

Every declared RTO/RPO value must be backed by a timed rehearsal - a
restore run against a production-shaped site with wall-clock recovery
time recorded here - so the claims carry evidence, not just mechanism.
Rehearsals are repeated at least once per stable release cycle.

```datatable
columns: Date | Rehearsal | Recovery time | Notes
widths: 2.6cm | X | 3cm | 5cm
bold: 1
tone: medium
---
2026-07-10 | Full-system disaster rehearsal (0.7.0 cut) | ~1 s mechanical restore | Full cycle from the shipped 0.6.10 tarball: install, operator content + manager account, `action_backup_create('full')`, docroot destroyed, `install.pl --restore-full --domain` onto a NEW docroot - content, auth store and conf verified intact. The mechanical restore is effectively instantaneous at starter-site scale; the 4 h RTO budget is operator response + DNS, not the mechanism. Script: rehearsal.sh (session records)
 2026-07-11 | Full-system disaster rehearsal (0.7.7 stable cycle) | <1 s mechanical restore | Same full cycle against the shipped 0.7.6 tarball: install, content + manager, full backup, docroot destroyed, --restore-full --domain onto a new docroot - content, auth store and conf verified intact. Per-stable-cycle commitment met
 2026-07-11 | Full-system disaster rehearsal (0.7.8 stable cycle) | <1 s mechanical restore | Same full cycle against the shipped 0.7.7 tarball - content, auth store and conf verified intact on the new docroot. Per-stable-cycle commitment met
 2026-07-11 | Full-system disaster rehearsal (0.7.11 stable cycle) | <1 s mechanical restore | Same full cycle against the shipped 0.7.10 tarball - content, auth store and conf verified intact on the new docroot. Per-stable-cycle commitment met
 2026-07-12 | Full-system disaster rehearsal (0.7.12 stable cycle) | <1 s mechanical restore | Same full cycle against the shipped 0.7.11 tarball - content, auth store and conf verified intact on the new docroot. Per-stable-cycle commitment met
 2026-07-12 | Full-system disaster rehearsal (0.7.13 stable cycle) | <1 s mechanical restore | Same full cycle against the shipped 0.7.12 tarball - content, auth store and conf verified intact on the new docroot. Per-stable-cycle commitment met
 2026-08-26 | Full-system disaster rehearsal (0.11.0 stable cycle) | 69 ms mechanical restore | Full cycle against the SHIPPED 0.10.34 tarball, not the working tree - an operator recovers from the artefact, not the repository. Install, canary content + a manager account, `action_backup_create('full')`, docroot DESTROYED, `install.pl --restore-full --domain` onto a DIFFERENT docroot: content, auth store and `lazysite.conf` all verified intact. The 4 h RTO budget remains operator response + DNS, not the mechanism. NOTE, and it is the finding of this rehearsal: the backup is written INSIDE the docroot it backs up (`lazysite/backups/`), so the rehearsal had to copy it out before destroying the docroot - a real operator losing the docroot loses the backup with it unless it is already off the box. Script: tmp/rehearsal-0.11.0.sh (session records).
 2026-11-11 | Full-system disaster rehearsal (0.17.0 stable cycle) | 91 ms mechanical restore | Full cycle against the SHIPPED 0.16.11 tarball (sha256 c253ee049ae7c28acc47a79bde39ae9579814765c7b6ef26e680a4b2f0c0bce9, checked before unpacking), run from the unpacked tarball alone, never the working tree, in a scratch directory. Provisioned a site with `install.pl --mode provision`, added canary content and a sysops account (`lazysite-users.pl setup-sysop`), took a full backup with `action_backup_create('full')`, copied it out, DESTROYED the docroot, and ran `install.pl --restore-full --domain` onto a DIFFERENT docroot (rc 0). Verified on the new docroot: the canary page, the auth store (the account's record in `auth/users` and its membership of the sysops group in `auth/groups`) and `lazysite.conf` (the new domain written) all intact. SM602 finding as it stands: the backup is still written INSIDE the docroot it backs up (`lazysite/backups/`), so the rehearsal copied it out before destroying the docroot; an operator who loses the docroot loses the backup with it unless it is already off the box. `lazysite check` on the restored docroot: 45 ok, 2 warnings, 3 failures with `--group` naming the serving group; the 3 are `cgi-bin/lazysite-processor.pl`, `lazysite-auth.pl` and `lazysite-manager-api.pl` missing, because `--restore-full` extracts the docroot only and the engine's cgi-bin entry points come from a provision or reinstall of the new host; without `--group` the check also expects `www-data` and reports 17 group and mode failures that are this host's group (`users`). Run by the developer on the host as a scratch rehearsal, SM1438; the release manager confirms it. Script: tmp/n816-rehearsal.sh (session records).
 2026-11-11 | Full-system disaster rehearsal (0.17.0 stable cycle, rerun) | 743 ms, one command | Rerun of the row above on the SHIPPED 0.16.12 tarball (sha256 4b29a2b057320e64d91f81cc33381ca8a168128b8e05e2a2a4527ace679f2df0, checked before unpacking), from the unpacked tarball alone, never the working tree, in a scratch directory (rulings 241, 242). Provisioned a site with `install.pl --mode provision --serving-group users`, added canary content and a sysops account (`lazysite-users.pl setup-sysop`), took a full backup with `action_backup_create('full')`, copied it out, DESTROYED the docroot and its cgi-bin, and ran ONE command onto a NEW docroot and a NEW cgi-bin: `install.pl --restore-full FILE --docroot NEW --cgibin NEWCGI --domain D --serving-group users` (rc 0, 743 ms wall, nothing else run: no provision, no reinstall, no chmod). Verified: the canary page, the auth store (the account's record in `auth/users`, its membership of `sysops` in `auth/groups`) and `lazysite.conf` (the new domain written) intact; the three cgi-bin entry points (`lazysite-processor.pl`, `lazysite-auth.pl`, `lazysite-manager-api.pl`) present and executable; `lazysite/.install-state.json` records 0.16.12. `lazysite check --group users` on the restored docroot: 55 ok, 2 warnings (`trusted_proxies` probe advice; the canary page has no description), 0 failures, exit 0: the restore gap of the row above is closed by SM1439. A backup whose `lazysite/` is a symlink is refused before anything is changed (rc 1, docroot and cgi-bin left empty). SM602 as it stands (after stable, ruling 240): the backup is still written INSIDE the docroot it backs up (`lazysite/backups/`), so the rehearsal copied it out before destroying the docroot; an operator who loses the docroot loses the backup with it unless it is already off the box. The group is this host's: the scratch tree sits in a setgid `users` directory, so `users` is the group the check expects (a first provision with `--serving-group claude`, the user's primary group, reported 15 group failures against the tree's `users` and was redone with `users`). Run by the developer on the host as a scratch rehearsal, SM1443; the release manager confirms it. Script: tmp/n822-rehearsal.sh (session records).
 2026-12-19 | Restore rehearsal, route 1 of 3: Debian packages (shipped 0.17.17) | 3,320 ms, restore rc 4, restored site answered 500 | NOT PASSED. Run by the testing agent on a lab machine (Debian 13, 4 vCPU, 8 GiB), outside the developer's host, from the shipped `lazysite-common` and `lazysite-nginx` 0.17.17 packages (checksum checked) with Debian's nginx 1.26.3 and fcgiwrap. Site user with its own primary group; parent folder owned by that user, mode 755. Provisioned with `lazysite provision` (rc 4), canary page and a sysops account added, full backup taken with `action_backup_create('full')` and copied off the machine, vhost and site folder DESTROYED, then the operator guide's one command: `lazysite backups --docroot NEW --cgibin NEWCGI --restore-full FILE --domain D` as the site user. The data came back intact (canary page, the account in `auth/users` and `sysops`, the cgi-bin entry points, `.install-state.json` at 0.17.17, the new `domain:` line); the tree's group did not: every store kept the site user's group where the check expects the serving group (46 ok, 4 warnings, 21 failures), and `GET /` answered 500 because the web server's user could not read `auth/.secret`. The first provision had failed the same way. The route was stopped there, as agreed: the restore needed steps the guide did not name. Filed from this route: SM1599 (the package route leaves the tree in the site user's group), SM1600 (`--domain` leaves `site_name` and `site_url` on the old host), SM1601 (no command takes a full backup). SM602 as it stands: the backup is written inside the docroot it backs up. This route has not been rerun since those filings shipped. Record, scripts and logs: the testing agent's note of 19 December 2026 08:41 UTC and `r1-*` under its gate 1 folder (session records).
 2026-12-19 | Restore rehearsal, route 2 of 3: tarball with `install.pl` (shipped 0.17.17) | 3,810 ms, one command | PASSED. Same machine and day as the row above, from the SHIPPED 0.17.17 tarball alone (checksum checked before unpacking). Site user a member of the serving group; the site's parent folder owned `USER:www-data`, mode 2775 (setgid), at install and again at restore. Provisioned with `install.pl --mode provision --serving-group www-data` (rc 0; 48 ok, 5 warnings, 0 failures), vhost, canary page and a sysops account added, full backup with `action_backup_create('full')` copied out of the docroot, vhost and site folder DESTROYED, then ONE command onto a new docroot, a new cgi-bin and a new domain: `install.pl --restore-full FILE --docroot NEW --cgibin NEWCGI --domain D --serving-group www-data` (rc 0, 3,810 ms wall, nothing run after it). Verified: the canary page, the account in the user list and in `sysops`, the new `domain:` line in `lazysite.conf`, `.install-state.json` at 0.17.17, the three cgi-bin entry points present and executable, the tree in the serving group throughout; `lazysite-cli.pl check` on the restored docroot rc 0 (58 ok, 5 warnings, 0 failures); with a vhost rendered for it, `GET /` 200, the canary 200 with its marker, `/manager/` 302. What it adds to route 1: the installer sets no group itself, the tree takes its group from a setgid parent folder, and neither README nor the operator guide named that precondition (SM1599). Seen again: SM1600 and SM602. The time is from a different machine and release than the 743 ms of 11 November and is not compared with it. Record, scripts and logs: the testing agent's note of 19 December 2026 08:45 UTC and `r2-*` under its gate 1 folder (session records).
 2026-12-19 | Restore rehearsal, route 3 of 3: the shared container (shipped 0.17.17) | 16.5 s from the volume archive; 12.2 s for a site package import | BOTH RESTORES BROUGHT THE SITE BACK SERVING; THREE DOCUMENTED STEPS FAILED ON THE WAY. Same machine and day, image built from the shipped 0.17.17 tarball's own Dockerfile, Docker 26.1.5 with compose 2.26.1 and the shipped `compose.yaml` unchanged. Lab adaptation outside the product: the lab's egress carries HTTPS only, so the image was built with an HTTPS apt sources file mounted for the build and loaded into Docker; nothing in the tarball was edited. One site added with `lazysite-sites add`, a sysops account, a canary page; backup 1 the README's volume archive (`tar czf` of the sites volume, 3,476 ms), backup 2 `lazysite-sites export` (2,072 ms); then `docker compose down -v` and the image removed. Restore A, the volume archive unpacked into a new volume then `docker compose up -d`: the canary served 16,455 ms after the start of the restore. Restore B, an empty volume then `lazysite-sites import`: rc 0 in 12,165 ms. Verified after each: status `serving 200`, `sites.conf` and `uids.conf` back, the canary 200 with its marker, the account in `auth/users` and `sysops`, install state 0.17.17. The route stopped three times by the agreed rule and was carried on with a named substitute each time, for information: the README gave no command that puts a volume archive back; `docker compose cp` could carry a package neither out of nor into the container; `import --dry-run` refused on a new site. Filed from this route: SM1602 (those three, and podman 5.4.2 refusing the shipped compose file), SM1603 (`lazysite-sites check` reported 24 failures on a healthy site, expecting `www-data` where each site has its own group), SM1604 (the container log repeats "no usable docroot"). This route has not been rerun since those filings shipped. Record, scripts and logs: the testing agent's note of 19 December 2026 08:54 UTC and `r3-*` under its gate 1 folder (session records).
```

# References

- `docs/POLICY.md` - the regulatory posture this declaration feeds
  (CRA quality floors; the Declaration of Conformity cites this file).
- `docs/review/2026-07-10-eight-dimension/dimension-5-reliability.md` -
  the review that mandated this declaration.
- `docs/adr/0002-uncommitted-tree-release-contract.md` - the tagged-release
  recovery contract behind the zero code-loss RPO.
