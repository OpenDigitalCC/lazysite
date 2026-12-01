---
id: SM1532
title: "SM1532: a pooled site refuses an authenticated Odoo write"
subtitle: "On a pool with the Odoo site sign-in on, the first ?csrf=1 after a sign-in ended the person's Odoo session when the worker could not run the sign-in provider, and the write after it was refused signin-required."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-30
raised-by: "a site project agent (inbox 2026-11-30-pool-odoo-write-refused-signin-required.md and its follow-up); investigated as n923, n923b"
area: odoo
status-note: "SHIPPED (0.17.11): BUILT in n923b (ruling 340): a failed site-session check still ends the Odoo session but is said - reply field, page message, ERROR log. The cause is a worker given LAZYSITE_EXTENSION_DIRS without LAZYSITE_DEV_SERVER; the site's to set."
---

# What was seen

On a pool (front door on, `lazysited` running oomd and the warm-fork parent, `odoo_daemon: on`, the Odoo
site sign-in on), after a real sign-in the page's own sequence ended in a refusal:

```text
GET  /cgi-bin/lazysite-odoo.pl?binding=<read>   200
GET  /cgi-bin/lazysite-odoo.pl?csrf=1           200 (110 bytes)
POST /cgi-bin/lazysite-odoo.pl                  401 signin-required
```

110 bytes is the `?csrf=1` answer of a person who is not signed in to Odoo
(`{"odoo_signed_in":0,"ok":1,"visitor_token":...}`). The same sequence on the dev server ended with Odoo's own
answer to the write.

# Cause

`?csrf=1` on a site-sign-in site calls `_site_state` (`lazysite-odoo.pl`). With an Odoo session and no site
session behind it, it signs the Odoo session out at Odoo and clears both cookies ("one never outlives the
other"). "No site session" was the verifier's session alone, and `Auth::Session::verify_session_cookie`
answers none both for a session that is gone and for a check that could not be made.

The check could not be made because the worker was told `LAZYSITE_EXTENSION_DIRS` but not
`LAZYSITE_DEV_SERVER`. `Paths::dev_extension_dirs` honours the directories only when the flag is set, so the
provider's hook could not be run (`odoo-failed`: "the hook index is stale for 'odoo'"). The sign-in itself
does not go through that hook, so it succeeded and the failure showed only at the next `?csrf=1`. The
reporter's nginx passes the directories and not the flag.

The sign-in cookie's path is not involved (confirmed by the reporter: `lzs_odoo_session` is
`Path=/cgi-bin/lazysite-odoo.pl`), nor is the warm-fork relay, the front door or a POST's body: the same
signed-in cookies make a read and a write answer on all three routes (t/integration/827).

# What was built

R1
: Every verdict ends an Odoo session that has no site session behind it, as it always did. That includes a
  check that could not be made (`<provider>-failed`, `cannot-tell`); an earlier build of this filing kept the
  session in that case and ruling 340 refused it (below).

# Ruling 340 (release manager, 2026-11-30)

A check that could not be made fails closed: the Odoo session still ends. It is no longer silent:

- the `?csrf=1` reply carries `site_session: "unchecked"` and `site_session_reason` (the verdict name only);
- the Odoo page script shows the person that the site session could not be checked and they must sign in again
  or contact the site operator (`[data-ls-odoo-site-session]`, or a `role="alert"` paragraph it adds);
- the log line is an ERROR naming the cause, for example the hook index stale for 'odoo'.

Every other verdict is unchanged. t/integration/828 and t/unit/odoo/261 hold it.

# What is asked of the site

R2
: A pool whose extensions are not beside the docroot is given both `LAZYSITE_DEV_SERVER=1` and
  `LAZYSITE_EXTENSION_DIRS` (as `tools/lazysite-server.pl --extensions` gives them), or the extensions are
  installed beside the docroot where the lookup finds them without either. docs/OPERATOR.md says it.

# A held write answered as an empty success (n923b, 2026-11-30 evening)

On the same pool, a write Odoo HOLDS (a clock-in sent with no position) came back as
`{"applied":1,"ok":1,"result":{"by_bucket":{},"changes":[],"counts":{},"total":0,...}}` and the page said
"Clocked in." The dev server answered the held change with its reason.

Cause: `Lazysite::Odoo::_applied_answer` (daemon path). oomd answers a plan whose every change is held or skipped
as `kind => 'nothing'` with no result, and the engine turned a missing result into an applied, empty one. The
in-process runner answers the same plan from its journal.

R3
: The daemon path answers such a plan from the plan's own changes (held or skipped, with their reasons and
  counts), as the in-process path does.

R4
: An applied write whose result holds no change and no count is answered 502 `empty-result` (ERROR logged), never
  as a success. t/integration/832 holds both, with oomd on and off.
