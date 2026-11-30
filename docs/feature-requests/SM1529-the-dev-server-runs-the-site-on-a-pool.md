---
id: SM1529
title: "SM1529: the dev server runs the site on a pool, with no web server"
subtitle: "A pool needs a FastCGI front end today, so a developer who wants a warm pool locally has to set up Apache or nginx; the dev server could start the pool itself and hand it the requests."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-29
raised-by: "the release manager, in chat"
area: development
status-note: "SHIPPED (0.17.10): Built for local development and labs (ruling 320): lazysite-server.pl --pool runs the site on a pool it starts as the running user, with no perl per request; the field-test defects are fixed (n922). t/tools/802."
---

# What was seen

Running a site on the pool during local development needs a web server in front of it. The dev
server (`tools/lazysite-server.pl`) forks a child per connection and runs the processor as a new perl
for each request. The pool (`tools/lazysite-pool.pl`) listens on a Unix socket and speaks FastCGI,
which only Apache or nginx talk to on a host today.

The release manager asked what can be shipped that runs standalone and uses the pool.

# What the code already has

- The pool launcher runs unprivileged: started as the target user, it skips the privilege drop, so a
  pool can be started by hand (its header says so).
- With `FRONT_DOOR=1` the pool worker routes every request itself, as behind a one-rule vhost.
- `Lazysite::WarmFork::Wire` holds a FastCGI client with core modules only (`request( $socket,
  \%params, $body )`); the pool's front door already uses it to reach the warm-fork parent.
- The dev server already builds each request's CGI environment, and runs its bad-URL guard
  (`dev_bad_url`) first.

# What is asked

R1
: **`lazysite-server.pl --pool`.** On start the dev server starts `lazysite-pool.pl` as the user
  running it, with `FRONT_DOOR=1`, `DOCROOT=` the docroot it serves and the socket in a private run
  directory (0700). It waits a bounded time for the pool to answer, and refuses to start if it does
  not, naming the pool's output.

R2
: **Requests go to the pool.** The server keeps answering static files and keeps running its bad-URL
  guard before anything else. Every other request is handed to the pool over the socket with
  `Wire::request`, with the CGI environment the server builds today. No new perl per request.

R3
: **A pool that is down is a 503 that says so.** If the pool has died or does not answer, the
  request is answered 503 with a body that names the pool as down. The server never falls back to
  running the processor itself under `--pool`: a lab on `--pool` is often there to time the pool, and
  a silent fallback would measure the wrong thing.

R4
: **The pool stops with the server.** On exit (INT, TERM or a normal end) the server stops the pool's
  process group with a bounded wait, then kills it, and removes its socket and run directory.

R5
: **Without `--pool`, nothing changes.** The server behaves exactly as now.

# What a build must keep true

- **Local development only.** The dev server stays loopback by default (`--host` remains the only
  way to bind elsewhere), and its help and the docs say `--pool` is for local development and labs,
  not a way to serve a site on a host.
- **The warm-fork parent's gate stays as ruled** (SM1226, ruling 273). A dev-server site has no pool
  conf, so no parent is started for it and Odoo endpoint calls through the pool still run their CGI.
  The docs say this beside SM1471's sentence on Odoo timings.
- A test that fails against the old code: `--pool` answers a page through a real pool (FCGI
  installed, else skip); with the pool killed the next request is a 503 naming the pool; the server's
  exit leaves no pool process and no socket.

# Not asked here

- Widening the warm-fork parent's gate for a dev-server site (SM1471 question 1 (b)).
- Any production use of the dev server.

Filed by the lazysite developer agent (n910).
