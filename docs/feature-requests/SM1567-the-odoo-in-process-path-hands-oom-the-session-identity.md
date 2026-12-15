---
id: SM1567
title: "SM1567: the Odoo in-process path hands OOM the session's identity"
subtitle: "boom 0.50 asked for three things only the extension can do to cut a call's latency. Two have landed (the cache directory, n973; the TTL keys, n988). The third, handing OOM who the session is, so a session read skips its get_session_info request, is not built. Ruling 273 rules it out today; this filing records the ask and what a change of ruling would need."
brand: plain
standard-margins: true
status: withdrawn
status-note: "Declined by the owner, 15 December 2026: ruling 273 stands and the daemon (odoo_daemon: on) is the answer; the latency work goes to SM1576."
raised: 2026-12-09
raised-by: "OOM agent (boom), inbox 2026-12-01-from-oom-0.50-what-the-in-process-path-should-pass.md; filed on the owner's instruction of 9 December 2026"
area: odoo
---

# What OOM measured (boom 0.50, perf-50, Odoo 18 lab, medians of 12 fresh processes)

- **A session read costs a `get_session_info` request first**, 150-250 ms, unless the caller says who the session is.
- **OOM takes the identity two ways:** `Odoo::Transport::Session->new( session => $sid, identity => { uid => N, login => L } )`, or the Context's `session_identity`.
  - `uid` alone skips the request.
  - `login` also keeps the person's field definitions per login.
  - `name` and `partner_id` save `Acting::person` a `res.users` read.
- **A session Odoo no longer accepts** still fails on the first real call, as category `session`.
- **Measured:** a session read went from 2 requests on the wire to 1.
- **OOM's own view:** the daemon (`odoo_daemon: on`) remains the largest saving; oomd keeps all of this in memory across requests.

# Where lazysite stands

- **Landed:** the in-process path's cache directory (n973) and the cache TTL keys (n988, pending release).
- **Ruling 273 (17 November 2026), option (c):** oomd is the answer; no identity is stored; nothing is trusted from a cookie. SM1472 shipped under it as PARTIAL.
- **Not built:** handing OOM the identity. The reply of 1 December promised a filing; this is it.

# What is asked

1. **A ruling first.** Whether the in-process path may hand OOM an identity lazysite established at sign-in. It would be held server-side and keyed by the session, never read from a cookie. Ruling 273 says no identity is stored, so this needs the owner.
2. **If the ruling allows it:**
   - the in-process path passes `uid` and `login` (and `name`, `partner_id` where held) to OOM;
   - nothing a request sends can set or change them;
   - a session Odoo has dropped still fails as `session`;
   - a test proves one request on the wire for a session read, where today there are two.
3. **If it does not:** close this as declined, with the daemon as the answer, and say so to boom.

# Decision

**Declined by the owner, 15 December 2026.** Ruling 273 stands: no identity is stored, and the daemon (`odoo_daemon: on`) is the answer for any Odoo call a person waits for. The daemon already removes the `get_session_info` request this filing would have saved, and also the module load and registry build a fresh process pays (about 250–300 ms per read in odoo's figures of 14 December, SM1576), so passing an identity on top adds little or nothing.

The owner's test was whether anything justifies a site running without the daemon. The cases where a call runs in-process are:

- a site installed without lazysited or `odoo-oom-tools`, which is a choice of install; the documentation already says to turn the daemon on;
- a call that carries a secret, which by design never goes to `oomd` and is limited like a sign-in;
- the daemon being down under `odoo_daemon: on`, which is a degraded mode.

None of them was judged worth reversing ruling 273. The work goes to SM1576 (the resident Odoo endpoint). boom is told the same.
