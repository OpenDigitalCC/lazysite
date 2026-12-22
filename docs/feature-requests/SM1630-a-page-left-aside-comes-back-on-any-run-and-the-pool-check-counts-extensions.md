---
id: SM1630
title: "SM1630: a page left aside comes back on any run, and the pool check counts extension code"
subtitle: "SM1590 sets an unedited pay page aside while it asks the engine. A run killed in that time leaves it aside, and only some runs put it back. The pool check also leaves out the extension code a pool loads."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-22
raised-by: "the lazysite dev agent, the SM1590 follow-up"
area: install
status-note: "SHIPPED (next release) - install.pl now puts a page left aside (SM1590) back on every run, a refused or skipped one and a dry run included, and --restore-full removes the aside files before it extracts. engine_state also covers the extensions' descriptors and payload libs, so an extension-only upgrade makes the pool stale. Test: tools/1643."
---

# What happens

SM1590 sets an unedited starter pay page aside (`.<name>.sm1590-aside`, and each render, also in the per-host cache) while it asks the installed engine whether the extension serves the page without it, and puts it back or removes it. A run killed while a copy is aside leaves the aside file. `restore_asides` (install.pl:1651) puts it back at the start of the next run, and is called at install.pl:1239 in `cmd_install`.

1. **Early returns skip it.** `cmd_install` (install.pl:1115) returns before :1239 on the refusals at :1126, :1153, :1166 (SM1599 group), :1207 (the channel ladder skip, exit 3) and :1233 (absent extensions), and on the no-op at :1157. A site whose next run is refused or skipped keeps its pay page aside, and `/pay` answers 404 until a later run gets through.
2. **`--restore-full` does not handle aside files** (`cmd_restore_full`, install.pl:719). It extracts the backup over the docroot and clears `lazysite/cache`. An aside file in the docroot stays. The next upgrade's `restore_asides` then puts back a page the restored backup did not have, or names one as conflicting with a page the backup did have.
3. **`engine_state` leaves out extension code** (install.pl:1765). It records the processor, `lazysite-processor/` and `$ENGINE/lib`. A pool also loads the installed extensions' descriptors (`extensions/<id>.pl`) and payload libs (`extensions/<id>/lib`), and the extension that answers `/pay` is in them. An upgrade that changes only extension code is not seen as making the pool stale, so `stale_pool_socket` (install.pl:1812) can report the pool current while it holds the old extension, and the page is removed while the pool would answer 404.

# What is asked

1. `restore_asides` runs on every `cmd_install` run whose docroot exists, before the first refusal, and a refused or skipped run says what it put back. A dry run says what it would put back and changes nothing.
2. `--restore-full` removes the aside files left in the content root before it extracts, without following a link, and says so. The restored site is what the backup holds.
3. `engine_state` also covers each extension's descriptor and payload lib under `$ENGINE/extensions`, and only those: not pages, assets, templates or state.

# Not asked

- No change to when SM1590 sets a page aside, to the probe, to the 60 s limit, or to the pool restart advice.
