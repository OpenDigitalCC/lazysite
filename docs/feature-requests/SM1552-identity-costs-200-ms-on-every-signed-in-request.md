---
id: SM1552
title: "SM1552: identity costs about 200 ms on every signed-in request"
subtitle: "A signed-in request spends about 200 ms deciding who is calling, a static file as much as a page; the Odoo endpoint spends about 280 ms of its own outside the call, which its log line cannot split."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-08
raised-by: "project-ascenta's inbox note of 8 December 2026 (their AS-567); filed at the release manager's word, 8 December 2026 (chat)"
area: performance
status-note: "SHIPPED (0.17.14): Measured on this tree (docs/plans/2026-12-10-sm1552-where-the-identity-time-goes.md): a cold process spent about 65 ms decoding the hook index for an Odoo session; now decoded by the XS decoder (step 1 found, built). Steps 2, 4, 5 and 6 open; step 3 is n986. Ascenta's 190 ms is unconfirmed."
---

# What was measured

project-ascenta measured release 0.17.13 (commit 88900abb) on their development site, with the pool and the one-rule front, using the Odoo site sign-in. Their sources were the engine's access log (`tm`), the Odoo extension's call records and a browser's resource timings. The engine was not changed.

```datatable
columns: Request | Account | Median phases (ms)
widths: X | 2.5cm | X
---
a page | signed in | config 15, identity 189, render 453
a .js file (n=133) | signed in | config 13, identity 195, render 1
a .css file (n=64) | signed in | config 13, identity 201, render 2
a .woff2 file (n=32) | signed in | config 12, identity 185, render 2
a .js file (n=16) | none | config 23, identity 0, render 2
the Odoo endpoint, page line (n=17) | signed in | config 13, identity 200, render 1
the Odoo endpoint, front line (n=42) | not named | config 642, the only phase logged
```

They also followed one data request (binding `core-me`, cache on) through:

- the browser waits 667 to 754 ms;
- the front line logs 389 to 485 ms, all of it under `config`;
- the call record says 128 to 180 ms, via the daemon.

For a heavier reading (`approvals-mine`) the figures were 1691 ms in the browser, 1479 to 1501 ms on the front line, and 1190 to 1218 ms in the call record.

# What follows

- **Identity:** every signed-in request spends about 190 to 200 ms in `identity`, and an anonymous one spends 0. The session registry held 18 lines (3.8 kB), so reading it is not the cost.
- **The endpoint:** a data request pays that identity cost once, then about 280 to 290 ms in the endpoint outside the Odoo call. The figure is the same for a small reading and a large one. For `core-me` the call is under a third of the wait.
- **The log:** the endpoint's front line names only `config`. The `identity` and `call` phases that `lazysite-odoo.pl` opens do not reach the log line, so the 280 ms cannot be split from the log.
- **Assets:** with the browser cache off, each of a page's 17 asset requests waits its own 200 ms, six at a time.

# What is asked

1. **Find the cost.** Find what in `Lazysite::Auth::Session::request_session`, or the identity phase around it, takes the 200 ms, and reproduce it in a test site. Measure the current release before changing anything.
2. **Make identity cheap.** Cut the cost on every request. In particular, a static asset should not pay a full identity decision that its answer does not use.
3. **Make the endpoint's front line carry its phases.** The front line of `lazysite-odoo.pl` should log the phases it opens (`identity`, `call` and the rest), so that its time outside the call can be read from the log.
4. **Split the 280 ms and cut it.** Once the phases are logged, cut whatever that time turns out to be.
5. **Hold the gain.** Add a bench or timing check that pins the identity phase for a signed-in static request on the build machine, never on ai-dev.

# A related case: the sign-in helper's token fetch

BOOM Lab reported a related case on 8 December 2026. The Odoo extension's sign-in helper (`lazysite-odoo.js`, `getTokens`) requests `?csrf=1` from the site once per page load. That request returns the visitor and session tokens a POST must carry, and the signed-in person's display name. The helper keeps them in memory only, so every page asks again. On their dev-server shop the request took about 200 ms a page. Each page's first write waits for it, and so does the header's name (`who()`).

That request is a signed-in request, so it pays the identity cost measured above. Their dev server also starts a process per request.

6. **Measure the token fetch after items 1 and 2.** If it still costs real time on a pooled install, look at keeping the tokens between pages: for example, handing the current tokens to the page when it is rendered for a session, with the fetch only as a fallback when they are refused. Whatever the mechanism, it must hold under the token model. Keeping session tokens in `sessionStorage` would put them within reach of any script on the page, so it needs that weighed first.

# Not measured

- What inside `request_session` takes the 190 ms.
- What the endpoint does in its 280 ms outside the call.
- Any release later than 0.17.13.

# Source

- project-ascenta's inbox note, 8 December 2026, and their task AS-567.
- The odoo project's (BOOM Lab) inbox note, 8 December 2026: the sign-in helper fetches its tokens on every page. It was added here at the release manager's word, 8 December 2026 (chat).
