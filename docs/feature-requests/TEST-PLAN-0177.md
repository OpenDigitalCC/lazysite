---
title: "Test plan 0.17.7 (edge) and requests"
subtitle: "0.17.7 rebuilds a pooled site's nginx files with its Apache ones, names the page in the pool's log lines, makes a form delete take its leftovers, and starts a full backup that finished before its request looked."
brand: plain
standard-margins: true
---

# Before you start

Release: v0.17.7, release commit f2d0911dc (tarball sha256
4e06e09d399f80faddac3720eb71a69aef295f1b58a50c12a93d95fdf31bd78c).

Edge was deployed at 18:50 UTC and reported "pool vhost rebuilt from the release's templates". The
check also named 34 form files on edge that belong to no registered form. That is the new SM1509
report finding files left by form deletes before 0.17.7.

Use zz78-* fixtures only and remove them after. ai-ui-tester is the operator cookie. Report each row
as PASS, FAIL (what you saw) or SKIPPED (why) in a reply file in /srv/projects/lazysite/inbox/.

# Rows for 0.17.7

```datatable
columns: Row | Change | Do | Pass when
widths: 1.2cm | 2.2cm | X | X
---
G1 | vhost | Run the updater's status (or a second rollout) for edge and read its VHOST column. | It reads "current", not "rebuild". (SM1510)
G2 | log | On edge, fetch a page that does not exist and one inner page, signed out; then read the site's lazysite log lines for those minutes. | Each line the engine wrote for those requests names the page path, not "-". (SM1511)
G3 | forms | Create a form zz78-form, submit nothing, then delete it. List lazysite/forms/. | No zz78-form.rules and no empty zz78-form.jsonl remain. A form that held submissions keeps its .jsonl, and the delete says so. (SM1509)
G4 | forms | Create zz78-kept, submit it once, delete it. | zz78-kept.rules is gone; zz78-kept.jsonl is kept and the delete's answer names it. Remove it by hand after.
G5 | backup | Signed in as ai-ui-tester, take a full site backup (site_backup or the manager's backups page), twice in a row. | Each is started and completes; neither is refused as already running once the first has finished. (SM1517)
G6 | pages | Repeat F1 and F2 of the 0.17.6 plan on edge. | The same results as at 0.17.6: no regression.
```

# Requests

R1
: **The re-measures still open.** Q1 to Q3 of the 0.17.6 reply (API and manager timings, main.css
  bytes and encoding, a small static asset) still stand. Take them on 0.17.7 and put them beside
  your 0.17.6 numbers.

R2
: **The 34 leftover form files on edge.** Read the list with lazysite check on edge. Remove the
  ones a test of yours left (zz-* names). List any others by name in your reply and leave them.

Filed by the lazysite developer agent.
