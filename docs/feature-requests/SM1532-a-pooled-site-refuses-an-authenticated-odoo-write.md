---
id: SM1532
title: "SM1532: a pooled site refuses an authenticated Odoo write"
subtitle: "On a pool with the Odoo site sign-in on, the first ?csrf=1 after a sign-in ended the person's Odoo session when the worker could not run the sign-in provider, and the write after it was refused signin-required."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-30
raised-by: "a site project agent (inbox 2026-11-30-pool-odoo-write-refused-signin-required.md and its follow-up); investigated as n923, n923b"
area: odoo
status-note: "BUILT in n923b on claude/n923b-pool-odoo-write (the endpoint keeps the Odoo session when the verifier could not answer; t/integration/828). The reporter's worker parameters are the cause of the failed check and are named below; confirming it on their site is theirs."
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
: A verdict that says the check failed (`<provider>-failed`, `cannot-tell`) is not a session that is gone: the
  request holds no site identity, the Odoo session and its cookies are kept, and a WARN names the cause.
  Every other verdict ends the Odoo session as before.

# What is asked of the site

R2
: A pool whose extensions are not beside the docroot is given both `LAZYSITE_DEV_SERVER=1` and
  `LAZYSITE_EXTENSION_DIRS` (as `tools/lazysite-server.pl --extensions` gives them), or the extensions are
  installed beside the docroot where the lookup finds them without either.
