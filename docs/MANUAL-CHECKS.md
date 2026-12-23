---
title: "lazysite - What the test suite cannot check"
subtitle: "The areas where a green gate proves nothing, why each one is out of reach, and the manual pass that covers it"
brand: plain
---

# Why this document exists

The gate is thorough about the things it can reach: 6,000-odd tests, a
performance baseline and per-file coverage floors. It is silent about several
areas where lazysite's behaviour actually lives, and that silence reads exactly
like success.

The risk is not that these areas are untested. It is that **"all tests passed"
gets reported as "it works"** when the suite never touched the thing in question.
Every entry below is a case where a change can be complete, green and wrong.

Each section says what cannot be checked, **why** it is out of reach, and the
smallest manual pass that covers it. Where a lint pins the *structure* of
something whose *behaviour* is unreachable, that is called out - a passing lint
there means "the shape is still right", never "it works".

# Data tables

## Why it is out of reach

The Data tables page is the largest single piece of manager JavaScript in the
tree: a descriptor-driven row editor, a staged CSV import, a descriptor text
editor and a migration plan, all on one page. As with every manager page,
nothing executes it under test - the gate reads its source and can say a
function exists; it cannot click Save.

What the gate **can** reach is the server side of every control, and it does:
the listing's `public` and `pending_schema` flags, the refusal that names a
field, the blank-means-not-sent rule, the key that cannot be re-written, the
import that writes nothing on plan and everything-or-nothing on apply, the
source that round-trips a comment, and the plan that surfaces SM487's data
checks. Each has a sabotage that fails its file. So a green gate means **the
server would answer correctly if the page asked**. It does not mean the page
asks.

Two things in particular cannot be seen from the suite:

- **whether a refusal lands on the right input.** The server names the field;
  the page is supposed to outline that input and focus it. A page that shows
  the message and highlights nothing looks identical in the source.
- **whether the rebuild prompt reads as a confirmation.** Typing column names
  into a `prompt()` is a deliberate friction. Whether it is the right amount of
  friction is a judgement only a person at the page can make.

## The pass

Walk `docs/manager-ui-guide/45-data-tables.md` end to end - every *Do* and
*Expect* - on a deployed build with the data extension enabled. The walkthrough
below is the same pass written for somebody who has never seen the page.
Record the result in `docs/manual-check-register.md` as a row against the
version walked.

# Manager UI JavaScript

## Why it is out of reach

The manager pages are shipped Markdown with inline JavaScript, rendered into the
browser. The repository has **no browser harness** - no headless Chrome in the
gate, no DOM, no event loop. Nothing executes that code during a test run.

`t/lint/24-no-control-chars-in-manager-pages.t` and
`t/lint/29-domains-one-form.t` read the page SOURCE. They can tell you a function
exists, an id is not duplicated and a retired form has not come back. They cannot
tell you a button works.

## The pass

Sign in to the manager and work each page you changed. For the Domains page
specifically (SM259 consolidated two forms into one, so both modes need
exercising):

1. **Add domain** &rarr; a content folder, a title, an appearance, seed ticked.
   Confirm it registers, appears in the list, and the seeded home page exists.
2. **Add domain** again &rarr; fill in only the host. Confirm it registers and
   every other value shows as inherited.
3. **Add domain** &rarr; use *Copy settings from* against an existing domain.
   Confirm the content folder, title, appearance and language copy across, and
   that the **site address does not** - the new host gets its own.
4. Type a host into a fresh Add form and watch the **site address fill itself
   in**; then edit the address by hand and keep typing in the host. The address
   must stop following once you have touched it.
5. **Configure** the domain you just made. Confirm the sheet shows what you set,
   and that the two modes agree about which fields a domain has.
6. Confirm **Preview**, **Check**, **Export site** and **Delete** still work from
   the sheet, and that Delete is the only destructive control in the danger zone.

For any other manager page: exercise the control you changed, then reload and
confirm the change persisted - a control that updates the DOM without saving
looks identical to one that works.

## The full walkthrough

`docs/manager-ui-guide/` is the menu-complete companion to this document, and
the split is deliberate. **This document is the things the suite structurally
cannot reach, and why.** That one is the whole manager surface, item by item,
with a Where / Do / Expect / Negative for each - written for a person reviewing
the product end to end, an agent being onboarded, and whoever is owed a tutorial.

Use this document when you have changed something and need to know what a green
suite does not tell you. Use the guide when you are reviewing the product rather
than a change. `t/lint/32-manager-guide-covers-the-nav.t` keeps the guide
menu-complete, so a new item cannot ship without an entry.

## The SM266 / SM267 / SM277 batch

Four panels landed together so they share one pass. Their server-side halves are
covered - `t/unit/manager/60`, `t/unit/manager/65`, `t/unit/manager/66` - so what
follows is the part no test reaches, and only that part.

**The tiers below exist so this does not have to be done in one sitting.** A
walkthrough that must be completed before anything ships gets rushed or skipped,
and a rushed pass is worse than an honest partial one. Tier A is small and
genuinely blocks a release. B and C do not.

Record each tier in `docs/manual-check-register.md` when it is done, against the
version it was done on. A pass nobody wrote down has to be repeated.

### Tier A - blocks STABLE, not the cut and not beta

Four checks, each a control that **writes or destroys** where the data path is
tested and the button wiring is not. About twenty minutes. Do A1 to A3 in order -
the first creates what the next two need; A4 stands alone.

(This said "three" until 2026-08-19. A4 was added with the 0.10.10 pickers and
the count above it was not, so the section understated its own scope - and a
reader counting checks would have stopped one short of the one with access-control
consequence.)

**A tester-facing version of these four checks exists as
`docs/MANUAL-CHECKS-WALKTHROUGH.md`** - same actions, same pass/fail
conditions, with the release machinery and rationale stripped so a
non-technical tester can walk it from a sign-in. When the walkthrough is used,
its four results are recorded in the register like any other tier-A round,
attributed to the tester. Keep the two documents in step: a check that changes
here changes there in the same commit.

**Run these against a deployed EDGE build, not against a released site.** The
first version of this document said tier A blocked the cut, which is circular: the
panels only exist after a cut and a deploy, so nobody can verify them on the
release they are meant to gate. An operator went to run it against 0.10.6 and
correctly found the controls absent - they had never shipped.

The order is: cut as **edge**, deploy to an edge site, run tier A there, and let
passing be what allows promotion to **stable**. A tier-A failure on edge is an
edge release doing its job, and no customer site has seen it.

**Tier A gates STABLE, not beta** (release-manager decision, 2026-08-20). It
gated beta until then, and moving it is a judgement about what each channel
means rather than a relaxation:

- **beta** is where a build is bedded in by people who know they are running a
  beta - the operator's own sites and partner instances. Holding beta on a
  manual walk delays the bedding-in that produces the evidence, and the walk
  itself is better done against a build that has been exercised.
- **stable** is where a build reaches sites that did not choose to be early.
  That is the promise these four checks stand behind, and they block it.

The register still records every round against the version walked, so a stable
cut can point at the walk that cleared it. What changed is which promotion
waits, not whether anyone has to do the work.

Sign in as an operator. You will need one folder of content you do not mind
hiding for a minute; make one if there is not one, with two or three pages in it.

#### A1 - hide a section, then publish it

1. Go to **Files**.
2. Find your folder in the list. At the right-hand end of its row, click the
   small **&#9662;** chevron. A card opens underneath it.
3. In that card, under **Protect this section**, choose **Draft**.
4. Leave *Who may read it* blank.
5. Click **Protect this section**, and confirm.

   *Expected:* a message saying the section is hidden. Re-open the folder's own
   card: under **Protection** it shows a **draft** tag, *readable by* (empty, so
   "nobody but the owner"), and a count of the pages and assets under it.

6. Open the site in a **private/incognito window** (not signed in) and visit the
   folder's page - `https://<your site>/<folder>/`.

   *Expected:* **404**. Not a sign-in prompt - the section's existence is what is
   being withheld.

7. Back in the manager, on that same folder's card, click **Publish**, and
   confirm.

   *Expected:* the tag changes from **draft** to **gated**, and the protection
   block stays - the read list survives. Reload the private window: the page now
   loads (or asks you to sign in, if you left a read list).

**This fails the tier if:** the Protection block does not appear, Publish does not
change the tag, the page still 404s to the public after publishing, or the
protection disappears entirely (Publish must not delete the rule - that is the
other button).

**Rewritten 2026-09-29, and where the buttons went.** Steps 5-7 used to name a
**Protected sections** card. SM635 retired it (see B5's note) and moved the only
Publish / Remove-protection controls onto the folder's **own** row - the card
behind the chevron - rather than deleting them. `files.md` says why in its own
words: they move *"ONLY onto the row that OWNS the rule, because an inherited one
cannot be removed from the row it covers, and offering a button that would act
somewhere else is worse than offering none."*

So on a folder whose protection is **inherited** from a parent or from the
site-wide rule, there is deliberately no button and the card says where to go
instead. Do this check on the folder you set the rule on.

These steps are rewritten from the source, not from a walk. **Their first run is
also their first verification** - if the screen does not match, that is a finding
about the rewrite, and worth reporting as one rather than working around.

#### A2 - remove protection completely

1. On the same folder's card (Protection now showing **gated**), click **Remove
   protection**.
2. Read the confirmation before accepting it.

   *Expected:* it says this drops the read list as well, so the section stops
   being access-controlled - a wider act than Publish, and it should read as one.

3. Accept.

   *Expected:* the Protection block goes. The folder is ordinary content again,
   and its row loses the padlock.

**This fails the tier if:** the confirmation is indistinguishable from Publish's,
or the protection survives, or the content is still gated afterwards.

**Why this was not simply retired.** The 0.15.0 walk found A1's steps 5-7 and all
of A2 naming furniture that no longer exists, and the obvious economy was to drop
them - B4 and B5 were updated for SM635 in this same document and A1/A2 were not,
which reads like a leftover. Checked before deleting anything, and it is not:
**B4 and B5 cover the DATA PATH** - a draft section 404s and is absent from the
sitemap, and a scoped manager sees only sections in scope, whose filter is
suite-covered. **A1 and A2 are the only cover for the two TRANSITIONS**, Publish
and Remove protection, and this tier exists for exactly that - *"each a control
that writes or destroys where the data path is tested and the button wiring is
not"*. Retiring them would have dropped the only check on two buttons that change
who may read content.

#### A3 - apply a site package, then undo it

Needs a second configured domain with its own content root and at least one page
in it. If you do not have one, **skip A3 and say so** - a skipped check recorded
as skipped is fine; a guessed one is not.

1. Go to **Backups**. If there is no site package listed, create one first with
   **Export site** on the Domains page for any domain.
2. On a package row, click **Apply**. A panel opens.
3. In **Apply to**, choose your second domain.

   *Expected:* a block appears saying how many files are new and how many would
   be **overwritten**. Note the overwrite number.

4. Change **Apply to** to a different target, then change it back.

   *Expected:* the numbers **change** when the target changes. A number that
   stays the same is a cached first answer, and that is a failure.

5. Click **Apply package** and confirm.

   *Expected:* a success message, and a bar appears at the top of the page
   offering **Undo - restore <snapshot name>**.

6. Visit the target domain and confirm its content is now the package's.
7. Click **Undo** in that bar, and confirm.

   *Expected:* a restore runs. Visit the target domain again - it is back to what
   it was before step 5.

**This fails the tier if:** the overwrite count does not change with the target,
the Undo bar does not appear, or Undo does not restore the previous content.

#### A4 - name a person, the same way, in four places (0.10.10)

SM305 replaced **five** different controls for naming a person or group with one
shared `<select>`. Four manager pages changed, and every one of them is browser
JavaScript, which no automated test in this repository can reach: the suite
proves the files parse and that no datalist survives, and neither proves a
control works when a human clicks it.

It is tier A rather than tier B because the loosest of the five governed **who
may read protected content**, so a control that silently fails to register a name
grants a section to nobody while reporting success.

1. Go to **Files** and open a folder's card. Under **Protect this section**, use
   the picker beside *Who may read it*.

   *Expected:* a dropdown of real users and `@groups` - not a free-text box.
   Choosing one adds a removable chip. There is no way to type a name that does
   not exist.

2. Add two, remove one with its **&times;**, then click **Protect this section**.

   *Expected:* the section is protected for exactly the remaining name. Re-open
   the card: the read list matches what you left.

3. Go to **Groups**, open a group, and use the *add a user or group* picker.

   *Expected:* a dropdown, and the group itself is **absent** from its own list.
   Selecting a name does **not** post on its own - the **Add** button commits it.
   Arrow through the options with the keyboard: nothing is added until you press
   Add.

4. Go to **Users**, start the add-user form, and use the *add a group* picker.
   Then go to **Domains**, configure a domain, and use the *Groups allowed to
   manage* and *Users locked to this domain* pickers.

   *Expected:* all three are dropdowns constrained to real principals. The
   Domains ones offer only the right kind - groups for one field, users for the
   other.

**This fails the tier if:** any of the five is still a free-text box or a
suggestion list that accepts typed text; if the Groups picker posts on selection
rather than on **Add** (a keyboard user arrowing through options would add
members they never chose); if a chip cannot be removed; or if a saved read list
does not match what was chosen.

### Tier B - blocks the minor bump, not the cut

Verification of things that are wrong-but-recoverable, or read-only.

4. A draft section 404s to a signed-out visitor and is absent from
   `/sitemap.xml`. **A GATED section is also absent from the sitemap** - found
   while discriminating this check on 0.13.15, and worth knowing before you read
   an absence as proof the section is draft rather than merely protected.
5. A **scoped** (non-operator) manager sees only sections inside their scope.
   Security weight, but the filter itself is suite-covered
   (`t/unit/manager/66`) - what is unverified is that the LISTING passes the
   request through it.
   **Do not go looking for a panel: the card this check once named was retired
   by SM635**, which `loadProtectedSections()` states in its own first line -
   *"this no longer paints a card - it loads the map the LISTING reads"*.
   Protection now shows as a padlock on the folder's own row, in Files. The
   behaviour described above is unchanged and correct; only the furniture moved.
6. The readiness warning appears for a target whose DNS is not pointed, and the
   apply is **still allowed**.
7. **Keep this site's theme** on apply: content arrives, theme does not change.
   Untick everything and confirm the previous behaviour is unchanged.
8. Services counts: "held by N groups / M accounts" matches the Groups page, and
   turning a service off flags those grants dormant in the Users grid.

### Tier C - opportunistic

Cosmetic or convenience. Do them when passing.

9. **Retired 2026-09-22.** The counts this check named sat on the
   "Protected sections" card, and SM635 retired the card (see B5's note): a
   protected row in Files now shows a padlock and a modified age and no count
   of any kind, which the 0.14.4 between-releases walk measured and reported
   as an absence. Nothing draws those counts today, so there is nothing to
   check. If the counts come back, they come back with a check of their own.
10. An operator with `manage_config` but not `manage_users` sees **no** Services
    counts - absent, not zero.
11. The connect code counts down, says plainly when it has expired, and strikes
    it through.
12. **Regenerate** swaps the code in place without rebuilding the panel, and the
    old code is refused at the OAuth prompt.

# Web-server behaviour (vhost templates)

## Why it is out of reach

The vhost templates are configuration for Apache and nginx. The suite has
neither. `t/lint/28-registries-routed-to-engine.t` asserts the routing lines are
PRESENT in all four templates and explains why; it cannot start a web server and
issue a request.

This gap has already cost a release: SM248's per-domain handler was correct in
the processor and unreachable in production, because `FallbackResource` only
routes paths that do not exist. It worked on the dev server, which is where it
was tested, and nowhere else.

## The pass

On a real Apache or nginx front, with at least two domains where the secondary
has its own `content_root` **and the primary has registries of its own** (a
primary with no `sitemap.xml` proves nothing - there is nothing to fall through
to):

```bash
curl -sS https://secondary.example/sitemap.xml | head
curl -sS https://secondary.example/llms.txt   | head
```

Both must reflect the secondary domain, not the primary. Repeat for
`robots.txt`, `feed.rss` and `feed.atom`.

**A deployed site does not get this from an upgrade.** The templates apply at
install time, so an existing vhost keeps its old routing until it is regenerated
or the lines are added by hand. Check the vhost actually in force, not the
template in the tree.

# Multi-domain serving

## Why it is out of reach

Per-Host behaviour needs a real `Host` header reaching a real front end. The
integration suite drives the processor directly with a synthesised environment,
which exercises the engine's logic and not the routing in front of it.

## The pass

For each configured domain: its own home page, its own 404 (mistype a URL and
confirm the branding is that domain's), its own theme assets loading rather than
404ing, and - if it is part of a language set - the switcher offering its
siblings.

Confirm a **chrome-only alias** (no `content_root`) still inherits the primary's
content. Breaking that trades one defect for another and the suite will not
notice.

# WebDAV clients

## Why it is out of reach

`t/integration/dav-publish.t` speaks the protocol directly. Real clients -
Finder, Windows Explorer, `rclone`, `cadaver` - differ in how they lock, how they
probe, and what they do with a `507`. A response that satisfies the RFC can still
confuse a specific client.

## The pass

Mount the endpoint with at least one GUI client and one command-line client.
Create, edit, rename and delete a file; confirm each lands. Then write to a
directory the site user cannot write and confirm the error names the condition
(SM235) rather than surfacing as a generic failure.

# The MCP connector

## Why it is out of reach

The unit tests drive the JSON-RPC endpoint as a subprocess, which covers the
protocol and the tool logic. They do not cover a real assistant connecting: the
OAuth exchange, the tool list as the client renders it, or how a model reads a
tool description.

A description that misleads an agent is a real defect and no test will find it -
SM261 exists because five tools returned five differently-named list keys and an
agent reported working code as broken.

## The pass

Connect a real client. Confirm `whoami` and `describe_capabilities` answer, that
the tool list matches what the account should hold, and that a refusal reads
clearly enough to act on. When a tool description changes, have the agent attempt
the task from the description alone.

# Delivery: email, chat, notifications

## Why it is out of reach

SMTP and XMPP delivery need a server on the other end. The suite checks that a
handler is invoked and what it is handed; it stops at the socket.

## The pass

Submit a real form on a site with an SMTP handler and confirm the mail arrives,
including from a queue rather than only in the happy path. With `notify-xmpp`
configured, confirm the chat notice arrives and carries **no submitted content
unless that form asked for it** - SM928 made the content opt-in per form
(`notify: full`), and the default is still the form's name and nothing from the
submission. Check both: a form without the key must produce the same bare notice it
always did, and one with it must produce the fields. The default is what a
regression would break quietly, and it would leak content to a phone on a lock
screen.

For XMPP, press **Send a test notification** on the Extensions page's row FIRST
(SM927). It reaches the socket without a submission, so a configuration fault is
separated from a delivery fault before a real notice is involved - and the stage
report names which of them you have. Then do the submission pass above, which is
still the only thing that proves the notice a real event produces. Confirm the
test message reads as a test: it goes to the same room the real notices do, and one
that reads like an alert teaches people to ignore alerts.

# Installer and permissions

## Why it is out of reach

`install.pl` runs as root against a real filesystem, sets ownership and modes,
and behaves differently under `sudo`. The suite exercises its logic in a
temporary tree as an unprivileged user, which is the wrong user on the wrong
filesystem.

This has already caused a live incident: a stable deploy dropped group write on
every root folder, which is what SM246 exists to prevent recurring.

## The pass

On a scratch host, install fresh and then upgrade in place. After each, confirm
group write survives on the docroot and every directory the engine writes to,
that a site user can still publish, and that `lazysite-check --fix` reports
nothing left to repair. Do the same run under `sudo` - the ownership path differs.

# FastCGI pool

## Why it is out of reach

`t/lib/MiniFcgi.pm` pins state isolation across consecutive pool requests over
the real protocol, which is the part most likely to break. It does not cover the
systemd unit, socket permissions, or what happens when the pool is not running.

## The pass

Under the pool: confirm anonymous traffic is served, a logged-in operator still
gets the admin bar (on the Hestia `lazysite-fcgi` template session traffic is the pool's own, SM1534; on the split templates it stays on the CGI path), and stopping the
pool degrades visibly rather than serving stale or empty pages.

# Security headers as actually served

## Why it is out of reach

The processor's headers are asserted in the suite. What a browser receives is the
processor's set **plus whatever the front end adds, strips or overrides**.

CSP and HSTS are no longer vhost concerns: since SM352 the engine emits both.
HSTS only over TLS, and the CSP only on HTML, in the mode `lazysite.conf` sets -
`csp: enforce | report-only | off`, defaulting to **report-only**.

That default is the thing to check by hand, because the suite cannot: a CSP
hash covers a `<script>` **block** and NOT an inline event-handler attribute,
and the manager's own pages use `onclick=`. So under `csp: enforce` the
manager's cache, audit, sessions and extensions controls may silently stop firing -
in the browser, with nothing in the response to say so. **Walk the manager with
the console open before setting a site to enforce**, and confirm zero CSP
violations.

## The pass

```bash
curl -sSI https://example.test/ | sort
curl -sSI https://example.test/no-such-page | sort
```

The 404 must carry the same baseline set as the 200 (SM253), and that now
includes the CSP and - over TLS - HSTS, because the engine emits them itself.

**402 and 403 are the ones to check by hand**, not the 404: they were found
printing their own headers and carrying none of the baseline set (SM381).

# Static files under access control (SM223)

## Why it is out of reach

The enforcement is engine-side and fully tested: `t/integration/35` drives the
processor directly and covers the read decision, folder scope, group entries,
the 403-versus-login-bounce split and `no-store`. What no test can reach is
whether a front end **lets the request get to the engine at all** - which is the
entire failure mode SM223 exists to fix.

`t/lint/31` asserts the routing rule is present in all ten shipped configs, and
that is a text match. It cannot tell you whether Apache and nginx actually
*behave* that way: rule ordering, the interaction with `DirectoryIndex`, whether
`RewriteCond ... -f` on the ACL file evaluates per request as expected, or
whether nginx's `error_page 418 = @lazysite` jump fires where intended.

The dev server IS covered - `t/unit/tools/03` drives the predicate, and the
behaviour was confirmed against a running instance. Apache and nginx were not,
because this host runs neither.

## The pass

On a site with **no** `lazysite/auth/acls.json`, first confirm nothing changed:

```bash
curl -sS -o /dev/null -w '%{http_code}\n' https://example.test/assets/logo.png
curl -sS -o /dev/null -w '%{http_code}\n' https://example.test/some-static-page
```

Both 200, served by the front end. Check the access log shows no CGI hit for
them - if the engine is now handling every asset on a site with no ACLs, the
condition is inverted and every site pays the indirection.

Then create the store and re-check:

```bash
echo '{"private":{"read":["alice"]}}' > <docroot>/lazysite/auth/acls.json
curl -sSI https://example.test/private/brief.html | head -3
curl -sS https://example.test/private/notes.pdf | head -c 40
```

Anonymous must get a 302 to the login page with `Cache-Control: no-store`, and
**no body bytes**. Then sign in as a permitted user and confirm the file is
served, and as a non-permitted one and confirm 403.

Three specific things to look at, each of which the lint cannot see:

- **ordering** - the ACL rules must fire before the SM133 `.shtml`/`.html`
  fallbacks. Every rule in those files ends in `[L]`, so a mis-ordered ACL rule
  is simply never reached and the file is served as before.
- **no redirect loop** - the rewrite targets `/cgi-bin/lazysite-auth.pl`, and
  `/cgi-bin/` is excluded from the condition. Confirm a normal page still loads.
- **the source hand-off** (SM797) - a `.brief`, a page's `.md` and a backup go to
  the engine before any ACL rule, with or without an ACL store. Request
  `/<page>.md` and confirm the rendered page, and a `.brief` and confirm it 404s.

Remove the test `acls.json` afterwards, or the site keeps routing every static
through the engine.

# The front end that answers first (SM283)

## Why it is out of reach

This is the check that would have caught a live disclosure, and the reason it
did not exist is worth stating plainly: **every check we had asked about the
layer we had a file for.** On Hestia the request path is nginx to Apache.
lazysite shipped four Hestia templates, all of them Apache, and `t/lint/31`
proved the ACL rules were present in every one. They were. Hestia's own nginx
proxy answered the request first, off a fixed list of static extensions, and
Apache never saw it.

The measurement, on a live site: identical bytes uploaded into one ACL'd folder
under five extensions. `.png`, `.pdf`, `.txt` and `.bin` were served to an
anonymous client, byte-identical to the source. `.dat` gated - because `.dat`
was not on the proxy's list. The section's *pages* bounced to login throughout,
so the manager, the audit trail and the operator all agreed it was protected.

The suite now goes further than it could when this section was first written.
`t/lint/34` runs `nginx -t` over every shipped nginx config, and
`t/integration/42` **starts nginx** against the rendered Hestia proxy template
and reproduces the measurement above: five extensions, one folder ACL, all five
must leave nginx. It also pins the fast path, so a template that "fixed" this by
sending every static request to the engine fails too. Both skip where nginx is
absent, which is a real gap and the reason `t/lint/33` still pins the same files
by text.

That leaves a narrower thing for a person, and it is worth being exact about
what it is. The tests render the template with a *representative*
`proxy_extensions` list and no Apache behind it. A real host has Hestia's own
list (which the operator can change), Hestia's rendering of the template, and a
live origin. So what a human is confirming is that **this deployment** behaves,
not that the template is right.

## The pass

**Run this on a deployed Hestia site, after the release is out** - it gates
promotion to beta/stable, not the cut (see *How to use this document*).

1. Ask which front end answered. No credentials, from anywhere:

   ```bash
   curl -sI https://example.test/ | grep -i x-lazysite-front
   ```

   Expect `X-Lazysite-Front: hestia-proxy/acl`. Nothing means the domain is
   still on a stock proxy template - stop here and apply
   `v-change-web-domain-proxy-tpl <user> example.test lazysite-proxy`.

2. Reproduce the original measurement. Put the same bytes under five
   extensions inside a folder you then protect:

   ```bash
   cd <docroot> && mkdir -p upcoming
   head -c 2048 /dev/urandom > upcoming/probe.png
   cp upcoming/probe.png upcoming/probe.pdf
   cp upcoming/probe.png upcoming/probe.txt
   cp upcoming/probe.png upcoming/probe.bin
   cp upcoming/probe.png upcoming/probe.dat
   echo '{"upcoming":{"read":["alice"]}}' > lazysite/auth/acls.json
   ```

   Then, anonymously:

   ```bash
   curl -sS -o /dev/null -w '%{url_effective} %{http_code}\n' \
        https://example.test/upcoming/probe.{png,pdf,txt,bin,dat}
   ```

   **All five must be 302** to the login page. Four 200s and one 302 is the
   defect verbatim. Confirm no body bytes come back on any of them.

3. Confirm the fast path is intact. Delete `lazysite/auth/acls.json` and fetch
   an ordinary asset:

   ```bash
   curl -sI https://example.test/assets/logo.png | grep -i 'expires\|x-lazysite'
   ```

   It should carry `Expires` far in the future - nginx served it directly. A
   site that never asked for access control must not start paying for it.

4. Check the fleet, not just the site in front of you:

   ```bash
   lazysite-hestia-list.sh
   ```

   Any domain flagged `ACL-BYPASSED-BY-PROXY(SM283)` is exposed right now.
   `lazysite-hestia-update-all.sh --proxy` moves them all.

Remove the probe files and the test `acls.json` afterwards.

## Or let the site do it (SM285)

Steps 2 and 3 above are now a command, and it does the whole thing - creates
the probe, gates it, fetches it anonymously under six file extensions, compares
each against a public control of the same type, and cleans up after itself:

```bash
lazysite check --docroot <docroot> --check-acl https://example.test
```

A **FAIL** names the extensions that leaked and says whether the split is by
file type, which is the signature of a front end serving a static list off the
docroot. An **OK** states its evidence: every type was served when public and
refused when gated. A **warn** means it could not tell - the public control did
not come back either, so a refusal proved nothing.

Run this first. The manual pass above is still worth doing once on a new
deployment shape, because a person notices things a probe was not told to look
for - but on a known shape the command answers the same question in one line,
and it is the thing to put in a cron job.

# Card payments (SM1158)

## Why it is out of reach

The suite runs the whole payments path against stand-ins. `t/lib/FakeStripe.pm` answers
for Stripe's API and builds the signed notices Stripe would send (the signature is computed
in the test with `Digest::SHA`); `t/lib/FakeOomPay.pm` answers for OOM's `pay.payable`,
`pay.choices` and `pay.settle`. Nothing reaches a network. A green gate therefore says
that lazysite answers as the stand-ins' authors said Stripe and OOM answer.

Two things cannot be seen from the suite:

- **whether Stripe says what the code expects.** The endpoint paths, the form and field
  names, the event names, the `Stripe-Signature` scheme and its tolerance and the key
  prefixes are written from Stripe's published shape and were never checked against Stripe.
  The header of `extensions/payments/lib/Lazysite/Payments/Stripe.pm` and the payments
  entry of `docs/SECURITY.md` both say so, and both name this proof as the check.
- **whether a real oomd and an Odoo 18.0 with the shop and pay packs take what the hand-off
  sends and answer what it reads.** That covers `pay.payable`, `pay.settle` and
  `shop.confirm_paid`, the service login, the oomd config's `service_only_allow`, and
  Odoo's own refund of the transaction `pay.settle` records (SM1480, decision 3: that Odoo
  18 refunds it with no webhook of its own).

Two passes cover them, in this order. **The shop18 run** needs no Stripe account: it takes
the payment path from the start to the stock check against OOM's Odoo 18.0 test shop, and
it is the ruling 348 run as SM1158 remakes it. **The edge proof** needs Stripe test keys
and an edge site, and ends on the refund pointer. Both are a person's run. SM1158 stays
`partial` until each has a row in `docs/manual-check-register.md`.

## The pass: the shop18 run (ruling 348)

Stripe is not called in this run. Each payment is presented to the hand-off the way Stripe
would report it, and the answers are read in Odoo.

### What you need

- **A place to run from.** Not the shared dev host. Run from a lab machine, or from the odoo
  project's rig on lazysite's request, whichever can reach `shop18`. It is a test host:
  nothing in it is a real order.
- **A scratch site** on the build under test, with the Odoo extension and the payments
  extension enabled on the Extensions page, `site_url` set (the return address is built from
  it) and `payments_mode` at `test` (the default).
- **The Odoo login for the run**, which the release manager gives. The connection user's key
  goes in through `odoo-secret-set` and the service login's key sits in a file the site user
  alone can read (`odoo_service_login`, `odoo_service_key_file`). Neither key is written in
  a script, a note or a chat. lazysite never reads OOM's own secrets.
- **The Odoo side**, as `starter/lazysite/templates/docs/card-payments.md` ("What the
  operator makes in Odoo") sets it up: the read-only group on `payment.provider` with the
  service login in it, a Stripe payment provider in test or enabled state with its journal
  and inbound method line, and the cron "Payment: Post-process transactions" active. The
  instance has boom 0.63 or later, the pay pack 1.1.0 and the shop pack 1.11.0, with
  `pay_settle` not switched off.
- **A real oomd.** `odoo_daemon: required`, so that a call can never fall back to the
  in-process path unseen, with the daemon extension on and `odoo-oom-tools` installed.
  boom 0.65 offers the one-request apply; `lazysite check` says which the installed oomd has.
- **The bindings**, named in the payments settings: `payments_order_binding` (`pay.payable`,
  with `public` among its modes), `payments_handoff_binding` (`pay.settle`, `apply:
  immediate`, mode `scheduled`), `payments_choices_binding` (`pay.choices`) and
  `payments_confirm_binding` (`shop.confirm_paid`, mode `scheduled` only, `apply:
  immediate`). Also needed: `payments_link_binding` (`pay.link`, `credential: service`),
  for every step that makes a pay link with `payments-link` (step 2 here; without it the
  action answers `payments-config`, and the order's own portal link from Odoo is the other
  way to a link). Only for the optional steps: a `shop.abandoned` binding with its
  `schedule.conf` entry, and the guest-match binding named by `basket_binding_match`.
- **The postings**, chosen with the control API actions `payments-choices` and
  `payments-postings-set`, so that `payments_provider_id`, `payments_journal_id` and
  `payments_payment_method_line_id` are set.
- **Two throwaway secrets for the stand-in**, set with `payments-secret-set`: a made-up API
  key for test mode that starts `sk_test_` and a made-up webhook signing secret that starts
  `whsec_`. They are not Stripe's, they are checked only for their prefix, and the stand-in
  never sends them anywhere. Clear them with `payments-secret-clear` when the run is done.
- **How you call the `payments-*` actions.** They are control-API actions, asked of
  `https://<site>/cgi-bin/lazysite-manager-api.pl?action=<name>` (parameters marked `body`
  go in a JSON body). From a script you need `control_api_enabled: true` in
  `lazysite.conf` (the Services page), and an account in a group that holds both the `api`
  capability and `manage_payments`, with its `lzs_` token (the Users page, *Generate
  credential*) sent as HTTP Basic `<account>:<token>`; the operator group holds
  `manage_payments` by default and no other does. `payments-status`, `payments-list`,
  `payments-calls` and `payments-choices` are reads; the rest change something. A signed-in
  manager reaches `payments-status` on the Extensions page and the attempts and calls on
  `/manager/payments-attempts`, with `manage_payments` and no token. A secret goes in the
  request body read from a file only the operator can read, never typed on a command line
  or into a chat.
- **Where the records are.** All under `<docroot>/lazysite/`:
  - *the attempt file* `payments/attempts/<id>.json`: one per attempt, with the fields
    `payments-list` and the Payments page leave out: `handoff.answered`, the `events` list
    and the refund's total (`refund.amount`) and event. Read it on the host as the site's
    user, and never print its `access_token`.
  - *the call record* `payments/calls.jsonl` (also `payments-calls`): one line for each
    notice and each call out.
  - *the audit trail* `logs/audit.log`: one line per row, `<UTC time> | <actor> | <action> |
    <target> | <ip> | <status> | <origin> | <detail>`. A payment's change of state is the
    action `payment`, the target the attempt id, the status the new state, the origin
    `payments`, and the detail `from=<old state> mode=<mode> event=<event id>`. A control-API
    action that changes something also leaves a line under its own name, with the caller.
    Nothing is written when `audit_trail: off` is set in `lazysite.conf` (absence is on), so
    the pass needs it on.
  - *the log*: each line goes to the standard error of the process that wrote it, and WARN
    and above also to syslog (diagnostics forwarding, on by default). So "the log" below is
    named by process: a request's error log (the web server's, or the output of the
    payments endpoint's service when it runs warm), the daemon's output for a daemon job,
    or the driver's own standard error. The hand-off a paid notice starts runs in a
    detached child of the process that answered, with its standard error sent to
    `/dev/null` (`Lazysite::Util::detach`): its INFO lines reach nobody, and its WARN and
    ERROR lines reach syslog alone. Where a step needs an INFO line, the attempt's own
    record says the same and is what to read.
- **The daemon's payments job cannot see these attempts.** The daemon's `payments-handoff`
  job runs every five minutes in the daemon's own process
  (`lib/Lazysite/Daemon/Service/Scheduler.pm`, the `payments-handoff` entry), where the
  stand-in is not set. It would read the PaymentIntent and the session from
  `api.stripe.com` with the made-up key, the read would fail, and `posted` would never
  become 1. The code gives one way to stop it: the scheduler runs no job when the daemon's
  `daemon_job_user` is unset, and records each due job as refused with the reason `no
  daemon_job_user is configured, so no job runs` (Scheduler.pm, `resolve_job_user` and
  `tick`; `docs/OPERATOR.md`, "Jobs run as an account"). Unset it for this site before the
  run and read `lazysite/daemon/scheduler-runs.json`, which must show `payments-handoff`
  refused for that reason. The real oomd keeps running, because it is a service and not a
  job. The cost is that every other scheduled job of the site stands still too, among them
  `schedule-run` (every `schedule.conf` entry, so `shop.abandoned`), `notify-outbox` and
  `sessions-sweep`; step 10 says how the one step that needs the clock is walked after the
  run. `payments-handoff-run` through the control API is not used in this pass: it runs
  inside the web request's process, where the stand-in is not set either.
- **No route to Stripe.** The lab machine has no route to `api.stripe.com` (a firewall
  rule on the machine or its network). The host is fixed in the code, so the route is the
  only thing that makes a stray call fail where it happens, as a hand-off that stays
  `failed` with a `provider-` reason or a `posted` that never reaches 1.
- **A driver that plays Stripe, run from an unpacked release tarball.** No shipped command
  presents a payment to the hand-off, so whoever runs this writes a short driver, kept out
  of the repository. It borrows the suite's helpers: `t/lib/PayTest.pm` (which uses
  `t/lib/TestHelper.pm`) and `t/lib/FakeStripe.pm`. The release tarball carries `t/lib`
  (it is a `git archive` of the tree); the Debian packages install the engine's named files
  only, and no `t/`. `TestHelper::repo_root()` finds the repository by looking for
  `lazysite-processor.pl` up to three directories above the running script, and
  `PayTest` loads `lazysite-pay.pl` from there. So the driver sits inside an unpacked
  tarball of the build under test, at most three levels below its root (for example
  `<tarball>/tmp/shop18/driver.t`), is named with the suffix `.t` (`TestHelper` puts each
  extension's payload lib on `@INC` only for a script ending in `.t`; any other name needs
  `-I<tarball>/extensions/payments/lib` and the Odoo extension's), and runs with
  `perl -I<tarball>/t/lib -I<tarball>/lib`. It does not call `pay_site()`: that builds its
  own throwaway site, with secrets of its own, and sets the stand-in itself. The driver
  makes the stand-in (`FakeStripe->new`), puts it into
  `$Lazysite::Payments::Stripe::TRANSPORT` (the hook the module marks for tests only;
  production never sets it), and calls `PayTest`'s `visitor`, `start`, `hit` and `webhook`
  with `{ d => '<the scratch site's docroot>' }` as the site; `webhook` signs with
  `secrets => [ '<the throwaway webhook secret>' ]`, its default being PayTest's own
  secret. The scratch site is the one set up above, made from the same build.
- **The stand-in must be given each attempt's facts.** `FakeStripe`'s answers are fixed
  unless told otherwise: the PaymentIntent read answers 1999 `eur` with a fee of 88 and a
  net of 1911, a session read answers an open, unpaid session of 1999 `eur`, and
  `event_json` defaults to 1999 `eur`, the attempt `000...0`, session `cs_test_fake1`,
  payment `pi_fake1` and event `evt_fake1`. Left so, step 4's notice carries another
  amount than the quotation and the attempt is `paid` with the flag `amount-mismatch`
  (`Record.pm`, `_amount_differs`). So for each attempt the driver passes `event_json` the
  attempt's `attempt`, `session`, `amount` (minor units) and `currency` from its attempt
  file, a new event `id` and a `payment` id of its own; answers the PaymentIntent read with
  `$fake->tweak( sub { my ( $kind, $answer ) = @_; ...set amount, currency, and the balance
  transaction's fee, net and currency when $kind is 'retrieve'...; return $answer } )`;
  and answers the session read with `$fake->session( '<session id>', status => 'complete',
  payment_status => 'paid', payment_intent => '<payment id>', amount_total => N, currency
  => '<code>' )`. The create answer already echoes the request's amount and currency.
- **The stand-in's requests are kept in a file.** The webhook starts the attempt's hand-off
  in a detached child of the driver (`_start_handoff` in `lazysite-pay.pl`). The child
  carries the stand-in, so nothing reaches Stripe, but it records its requests in its own
  copy and the driver's list never sees them. The driver wraps the transport so that each
  request it answers (method and path) is also appended to a file the driver names, and
  reads that file at the end.
- **Everything that could call Stripe is driven by the driver.** The start and the notices
  (`start`, `webhook`), the hand-off's reads and its post-polls, and the sweep, which are
  `Lazysite::Payments::Handoff::run( docroot => D [, now => N] )` (the sweep, then every
  hand-off that is due, then every posting still asked about; it answers `swept`, `due`,
  `done`, `retried` and `flagged`) and, for one attempt, `run_attempt( docroot => D,
  attempt => ID )`. Pass `now` to stand at a later time than the clock does. The driver
  re-reads the attempt file to see the detached child's hand-off finish.

### The run

1. **Readiness.** Run `lazysite check --docroot <docroot>`.

   *Expected:* the line "the payments hand-off can run: the Odoo service credential is set",
   and no payments line at FAIL. `payments-status` says `mode` `test` and `has_secret` 1 for the
   test `secret` and `webhook`. The oomd config `lazysite/odoo/oomd.conf` holds an `act_as`
   line and the line `service_only_allow = pay.link, shop.abandoned, shop.confirm_paid,
   shop.guest_match` (written only for boom 0.63 or later and only when the service
   credential is set; do not paste the file anywhere, it names the key file's path).
   `payments-choices` lists the journals and method lines of `shop18`, and `payments-status`
   shows the three posting ids.

2. **A quotation in Odoo.** In `shop18` make a quotation with a line or two that are in stock.
   Note its reference and its access token (the customer-portal link carries both), or make
   the link with the manager's `payments-link` action (the order's name; the link is shown once).

   *Expected:* `payments-link` answers a `/pay?order=...&access_token=...` address, once. The
   payments extension writes one log line from that request (INFO `a pay link was made` with
   the order's name and the outcome, or WARN `a pay link was refused`; in the request's error
   log, and in syslog only when it is the WARN), and no call-record line and no `payment`
   audit line. The control API's own audit line for the call carries the action's name and
   the caller, not the order. None of them holds the link or the token. Without
   `payments_link_binding` the answer is `payments-config`, naming the setting.

3. **The start.** From the driver, fetch the visitor token (`visitor`, which is `GET
   lazysite-pay.pl?csrf=1`), then `POST lazysite-pay.pl?start=1` (`start`, with `body => {
   order => ..., access_token => ... }`) with the order, the access token and that token,
   the way the `/pay` page does. The request carries no amount.

   *Expected:* `ok` 1 and a `url` on `https://checkout.stripe.com/` (the stand-in's address).
   The attempt file `lazysite/payments/attempts/<id>.json` has `state` `open`, `order_ref`,
   an `order_version` of `v1:` and 64 hex digits, the amount in minor units and the currency
   as Odoo's `pay.payable` gave them, a `session_id`, and an `access_token` (do not print
   it). The stand-in's recorded create request carries Odoo's amount and the metadata
   `lazysite_payment`, `lazysite_order` and `lazysite_version`. The call record has a `start`
   line with `phase` `caps`, `outcome` `accepted`, and a `create` line with `outcome` `ok`.
   The audit trail has `started` and then `open` for the attempt. In Odoo the quotation is
   unchanged: the start only reads. The stand-in saw no request but the create.

4. **The payment, presented.** Have the driver deliver a `checkout.session.completed` notice
   for that attempt: `livemode` false, `payment_status` `paid`, the session id, a
   `payment_intent` id, and the attempt id as `client_reference_id` and in
   `metadata.lazysite_payment`; signed as Stripe signs. Have the stand-in answer the read of
   the PaymentIntent (`GET /v1/payment_intents/<id>` with `expand[]=latest_charge.balance_transaction`)
   as `succeeded`, with the amount and currency of the attempt, a charge and a balance
   transaction with a fee and a net.

   *Expected:* the webhook answers `200` with `ok` 1 and `outcome` `applied`. The attempt is
   `paid`, with `payment_id` the PaymentIntent, no flags and `handoff` `{state: "pending"}`
   or already moving. The marker `lazysite/payments/events/stripe/<event id>` exists with no
   `pending` key. The call record has a `webhook` line, `phase` `apply`, `outcome` `applied`.
   The audit trail has `paid` for the attempt (`from=open`, `event=<event id>`, actor
   `webhook:stripe`). `payments-status` shows a last webhook for `test`. The status route
   (`GET lazysite-pay.pl?status=<attempt id>`) answers `code` `paid`.

5. **`pay.settle`.** The paid notice starts that attempt's hand-off in a detached child of
   the driver, which carries the stand-in. Re-read the attempt file until `handoff.state`
   is no longer `pending`. If the child did not run it, call `run_attempt` (or `run`) from
   the driver, which answers `swept`, `due`, `done`, `retried` and `flagged`. Do not use
   `payments-handoff-run`.

   *Expected:* the attempt file's `handoff` is `{state: "done", answered: "recorded"}`
   (`answered` is in the file only: `payments-list` and the Payments page show the
   hand-off's `state`, `attempts`, `posted` and the like, and not `answered`). Odoo holds
   one payment transaction under its Stripe provider whose provider reference is the
   PaymentIntent id, for the quotation's total, and, once Odoo's post-processing cron has run
   (usually within ten minutes), posted to the journal the postings name. Until then `posted`
   is 0 and the next ask is due after 15 minutes and then hourly: call `run` from the
   driver again, with its default time once Odoo's cron has run (each such ask reads the
   PaymentIntent from the stand-in again and calls `pay.settle` again); when `posted` is 1
   the attempt file no longer holds the `access_token`. The call record has a `handoff`
   line, `phase` `record`, actor `job:payments-handoff` (the label of the code that made
   the call, whichever process ran it), `outcome` `done`; the audit trail has
   `handoff-done`; `lazysite/odoo/calls.jsonl` has the `pay.settle` call. The stand-in's
   request file shows the PaymentIntent read for each try, and nothing else but the
   create.

6. **`shop.confirm_paid`.** The same hand-off then checks the stock once, as the service
   login. Read `handoff.confirm` on the attempt (the Payments page at
   `/manager/payments-attempts` shows it, or `payments-list`).

   *Expected, stock enough:* `confirm.state` `done`, and the quotation is now a sale order in
   Odoo. `confirm.state` is `already` (with `confirmed_now` 0) only when Odoo's own cron
   confirmed the order before the stock check: nothing was confirmed twice, and the INFO
   line saying so is written by the hand-off's process, which here is the detached child, so
   read `confirm.state`. A run in which the cron was not first does not show `already`: say
   so in the register row; it cannot be made to appear.

   *Expected, oversold:* make a second quotation for more than is in stock, pay it as in steps
   3 to 5. `confirm.state` is `oversold`, `short` names each variant and how much it falls
   short, and `flagged` is 1 (a To Do activity for staff, assigned to
   `payments_oversold_assign_to` when that is set) or 0 with a `flag_note`. The order is
   confirmed all the same; nothing is cancelled and nothing is refunded. A WARN line saying
   the order is oversold is written by the hand-off's process: here the detached child,
   whose WARN lines reach syslog and no other log.

7. **A repeat.** Deliver the same notice again with the same event id, and call `run` from
   the driver again.

   *Expected:* the webhook answers `200` with `outcome` `duplicate`, the attempt does
   not change and no second hand-off starts. `run` finds nothing due for a `done` and posted
   attempt. While `posted` was still 0 each ask of `pay.settle` with the same PaymentIntent
   was answered `recorded`: Odoo still holds one transaction, `handoff.answered` is as it
   was, and the stock check was not called again (a post-poll never calls it). Write down
   the two words the run saw: `duplicate` for the repeated notice and `recorded` for the
   repeated `pay.settle`. The stock check has no answer to a repeat: its `already` is
   `confirm.state` and appears only when Odoo's own cron confirmed the order first (step 6),
   and the code has no other word for "already" here (`already-paid` is Odoo's refusal of a
   second payment, which step 9 provokes). Do not record `already` for a repeat.

8. **The sweep: an attempt left open.** Make a quotation, start a payment as in steps 2 and
   3 and present no notice. Give the stand-in the session's answer (`$fake->session(
   '<session id>', status => 'complete', payment_status => 'paid', payment_intent =>
   '<payment id>', amount_total => N, currency => '<code>' )`) and the PaymentIntent's, as
   step 4 does. The sweep reads attempts `open` and unchanged for an hour (`Record.pm`,
   `$OPEN_STALE`), so call `run( docroot => D, now => time + 3700 )` from the driver.

   *Expected:* `run` answers `swept` 1, then `due` 1 and `done` 1 for the same attempt. The
   attempt is `paid`, its `events` list (in the attempt file) holds an entry
   `read_<attempt id>_paid` of type `provider-read`, the audit trail has `paid` with
   `event=read_<attempt id>_paid`, and the hand-off ends as in step 5. The INFO line `an
   attempt left open was settled from the provider's own record` is written to the driver's
   own standard error, because `run` is called in the driver's process. The stand-in's
   request file shows the session read and the PaymentIntent read. A notice for that attempt
   delivered afterwards (a new event id) is answered `200` with `outcome` `no-change`. An
   amount or currency in the session answer that is not the attempt's sets `amount-mismatch`.

9. **Each documented refusal.** Provoke each one that `shop18` lets you and note its answer.
   At the start the stand-in is never asked to create a session, but each start that passes
   the rate check still writes a `start` line with `phase` `caps` and `outcome` `accepted`
   to the call record, and each one refused after it writes a second `start` line with the
   phase of the check that refused it (`order`, `stock`, `version`, `key`) and the refusal
   as its `outcome`:

   - no token, or a stale one: `403`, `kind` `csrf`.
   - a wrong access token, and an order that does not exist: both `404`, `not-found`, in
     the same words.
   - a cancelled quotation: `409`, `not-payable`, `reason` `cancelled`; an order already paid
     (pay one, then start again): `already-paid`; likewise `expired`, `nothing-to-pay`,
     `not-a-quotation` as the instance allows.
   - a request carrying a `version` that Odoo no longer holds (change a line in Odoo, then
     send the old version): `409`, `changed`, with `version` naming the current one.
   - with `payments_rate_per_visitor_hour` at 1, the second start in the hour: `429`, `rate`.
     The count is of the `accepted` lines of that visitor in the last hour, and a start
     refused later (a wrong token, a changed version) was counted when it was accepted. So
     use a fresh visitor (a new `?csrf=1` cookie), make one start with it, and then the
     second is refused; the cap's own refusal writes one `start` line with `phase` `caps` and
     `outcome` `rate`, and a WARN log line `a payment start was refused by its cap` (the driver's standard
     error here, because the driver runs the start; syslog too). The
     site-wide `payments_rate_per_hour` counts every visitor's `accepted` lines in the same
     way and answers the same `rate`.
   - with one posting key removed: `503`, `payments-config`, naming the first missing setting.

   At the hand-off the attempt ends `flagged` with the reason, is never retried, and the
   Payments page shows the sentence. Start a payment, then change what the order is, then
   present the payment:

   - a line changed in Odoo after the start: reason `changed`.
   - the quotation cancelled in Odoo after the start: reason `cancelled`.
   - a PaymentIntent whose amount is not the quotation's (have the stand-in answer another
     amount): reason `amount-mismatch`; the notice's own amount against the attempt's sets the
     attempt flag `amount-mismatch`.
   - the service login taken out of the `payment.provider` group: `flagged` with `kind`
     `config`, `reason` `not-permitted` and the setting named. Put it back and call `run( docroot => D,
     now => time + 3700 )` from the driver: that try (a config refusal is tried hourly for seven
     days) records the payment and clears the flag.

   In every case Odoo holds no transaction for a refused payment.

10. **The abandoned-basket and guest-match cases** (optional, if the basket and the mail path
    are set up on the scratch site). The basket endpoint is `/cgi-bin/lazysite-odoo.pl`,
    and its calls are `GET` and `POST` `?basket=1`, so the log lines below are that request's
    error log (WARN lines also reach syslog).
   - Make a guest basket on the site (the `::: odoo-basket` component), give a contact, and
     pay from it. The start takes the order and its token from the basket's own record and
     ignores any the request names. Ask for more than is in stock: `409`, `not-payable`,
     `reason` `stock`, with the lines that fell short, and the stand-in saw no create.
   - After a paid basket, on the return page, `POST ?basket=1` with `{op: "match"}` mails a
     six-digit code to the guest's address (fifteen minutes, three tries, one mail to an
     address in ten minutes; a second is `429` `rate`). Send the code back. *Expected:*
     `match.outcome` is `matched`, `none` or `ambiguous`; a wrong code is `400` with the tries
     left; a matched order shows under the customer in Odoo; `ambiguous` leaves the guest a
     guest and writes the WARN line `a guest order matched more than one customer and stays a
     guest`. A signed-in person's basket is never offered a match.
   - Leave a quotation untouched, and run the `shop.abandoned` schedule entry when it falls
     due. The entry fixes `days` at 30, so the quotation must be that old (use one `shop18`
     already holds, or record this bullet as not walked). The clock that runs it is the
     daemon's `schedule-run` job, which the unset `daemon_job_user` of the prerequisites
     stopped. So walk this bullet in a second sitting, after the rest: make sure no attempt
     of the run is still `open`, `pending`, `failed` or at `posted` 0 in `payments-list`,
     clear both test secrets with `payments-secret-clear` (with no key the daemon's payments
     job reads nothing from Stripe: `Handoff.pm`, `_ask` and `hand_off`), set
     `daemon_job_user` back, and let the entry fall due. *Expected:* the daemon's output has
     the INFO line `shop.abandoned cancelled N, skipped M`; a quotation that holds a
     payment, such as the one paid above, is among the skipped and stays.

11. **Stripe was not called.** Last, once the daemon is back as it was. Nothing in the
    product shows a call that went out: a stand-in's answer is written to the call record
    like a real one. So read the machine's own egress log (or its firewall's counters) for
    the period of the run, and expect no connection to `api.stripe.com`. Then read the
    driver's request file: it lists only what the stand-in answered (session create, session
    read, PaymentIntent read). Clear the throwaway secrets with `payments-secret-clear`
    (`mode` `test`, `kind` `secret` and `webhook`) and set `daemon_job_user` back if step
    10 has not.

### Recording the result

After the run add one row to `docs/manual-check-register.md`: the date, the engine version
(and boom and pack versions in the chunk cell), the chunk "Card payments: the shop18 run
(SM1158, ruling 348)", the result, and who ran it. Write the steps walked: "steps 1-9 and
11, 10 not walked" is a useful row and "done" is not, if it was not. A result that differs from what
this section expects is a finding, and a finding becomes a filing; the register records what
was looked at.

## The pass: the edge proof with Stripe test keys

This is SM1158's own exit condition: a real Checkout in test mode with a test card and a
real signed webhook, run by the operator on an edge site. It sends real calls to Stripe's
test mode and receives real signed notices.

### What you need

- **Do the shop18 run first**, so that the Odoo side is already known to work. Everything
  that run needs on the Odoo side is needed here too, on an Odoo 18 host the edge site can
  reach (shop18 or its successor, boom 0.63 or later with the pay pack 1.1.0 and the shop pack
  1.11.0, so that `service_only_allow` is written).
- **Stripe test-mode keys, from the owner:** a restricted key (`rk_test_`) or a secret key
  (`sk_test_`), and the signing secret (`whsec_`) of a test-mode webhook endpoint. No live key
  is used. An operator sets them with `payments-secret-set` (`mode` `test`, `kind` `secret`
  and `webhook`); they are never pasted into a file, a script or a chat, and a build agent
  never holds them. A key in the wrong slot is refused at set time, which step 1 uses.
- **A restricted key's permissions**, as the guide gives them: create and expire Checkout
  Sessions, read Checkout Sessions, PaymentIntents, Charges and Balance Transactions.
- **The test-mode webhook endpoint**, made in Stripe's dashboard at
  `https://<your site>/cgi-bin/lazysite-pay.pl?webhook=stripe`, sent the five events
  `checkout.session.completed`, `checkout.session.async_payment_succeeded`,
  `checkout.session.async_payment_failed`, `checkout.session.expired` and `charge.refunded`.
  Odoo's own Stripe webhook is removed from the Stripe account.
- **The edge site**: `site_url` set to its public `https://` address, the payments extension
  on with `payments_mode` `test`, the three postings set, the bindings of the shop18 run
  (`payments_link_binding` among them: steps 3, 9 and 11 make links with `payments-link`),
  and the service credential. The daemon runs here with `daemon_job_user` set, because step
  7 needs its `payments-handoff` job and the sweep it runs against Stripe's own record.
- **How you call the actions and where the records are**, as the shop18 pass sets them out
  ("How you call the `payments-*` actions" and "Where the records are": the attempt file,
  the call record, the audit trail in `lazysite/logs/audit.log` (nothing is written when
  `audit_trail: off`), and which process writes which log). Here the real endpoint serves the
  webhook, so the webhook's log lines are the request's error log, and the INFO lines of the
  hand-off that a webhook starts are not readable anywhere (its detached child has no
  standard error): read the attempt file for them.
- **Reachability each way.** The edge host can reach `api.stripe.com` (the host is fixed in
  the code, there is no test base address) and the Odoo 18 host through oomd. Stripe can
  reach the edge site's public webhook address over https.
- **The Odoo provider's own test keys** in Odoo's Stripe provider, for step 15. They are
  Odoo's and apart from the site's, and they must belong to the same Stripe account and the
  same test mode as the site's keys: Odoo asks Stripe for the refund by the PaymentIntent
  id, which only the account that took the payment holds (SM747, pay-48 S-0.4: `payment_stripe`
  asks `refunds` with `payment_intent` the transaction's `provider_reference`). The provider
  is in the test or enabled state, not `disabled`: Odoo sends nothing for a disabled one.
- **Stripe's documentation open** for the tick-list at the end, and Stripe's dashboard in test
  mode, with its delivery log and request log.
- **Room for several test payments.** The run makes about ten: A, B and C below, the
  delayed, declined and cancelled ones of step 10, and those of steps 11 to 14. They stay
  in Stripe's test mode.

### The run

1. **Keys and readiness.** Set the test secret key and the test webhook signing secret with
   `payments-secret-set`. Try once to set a value that starts `sk_live_` in the test slot (a
   made-up one: it is refused before it is stored). Run `lazysite check --docroot <docroot>`.

   *Expected:* the live-looking value is refused, naming the test slot and what it must start
   with. `payments-status` says `has_secret` 1 for the test `secret` and `webhook` and 0 for the
   live pair. `lazysite check` has no payments FAIL. With the webhook secret missing it would
   have the FAIL "the payments webhook cannot be verified: no test webhook signing secret is
   set", and it has the line about `http://` only in `live` mode.

2. **The door refuses what is not Stripe's.** From any machine, `POST` to
   `https://<your site>/cgi-bin/lazysite-pay.pl?webhook=stripe` with a small body and: no
   `Stripe-Signature` header; a header that is not `t=...,v1=...`; the header
   `t=1,v1=` and 64 zeros; and a header with the current time as `t` and 64 zeros as `v1`.

   *Expected:* each is `400` `invalid`, with `reason` `missing-header`, `malformed-header`,
   `outside-tolerance` and `bad-signature` in that order. Each leaves one `webhook` line in
   `lazysite/payments/calls.jsonl` with `phase` `verify` and the reason as `outcome`, and
   nothing else: no marker, no attempt changed, no audit line.

3. **Payment A: the start.** In Odoo make a quotation; make its pay link (`payments-link`) and
   open it. Press **Pay by card**.

   *Expected:* the browser lands on a `checkout.stripe.com` page that shows the order and the
   amount from Odoo. In the dashboard (test mode) the Checkout Session has `mode` `payment`,
   one line for the order total in minor units and the currency in lower case,
   `client_reference_id` the attempt id (32 hex digits), the metadata `lazysite_payment` (the
   attempt id), `lazysite_order` (the order reference) and `lazysite_version` (`v1:` and 64 hex
   digits), `success_url` `<site_url><payments_return_page>?payment=<attempt id>` and a
   `cancel_url` that adds `&cancelled=1`. The request log shows the `Idempotency-Key` equal to
   the attempt id. The attempt is `open` with a `session_id` that begins `cs_`. Pressing Pay a
   second time sends the same payer to the same page and makes no second session (one `reuse`
   line in the call record).

4. **Pay with the test card.** On Stripe's page pay with `4242 4242 4242 4242` (the card the
   guide gives for test mode), any future expiry and any security code.

   *Expected:* Stripe sends the browser back to the `success_url`. The status route answers
   `processing` until the notice arrives and then `paid`. Stripe's delivery log shows
   `checkout.session.completed` answered `200`. The attempt is `paid` with `payment_id` the
   PaymentIntent, no flags, and one entry in `events` (the attempt file: neither `payments-list`
   nor the Payments page shows `events`). The marker for the event exists without
   `pending`. The call record has `webhook`, `apply`, `applied`; the audit trail has `paid` with
   `actor` `webhook:stripe`; `payments-status` shows a last webhook for `test`. Any event type
   the endpoint is sent that is not one of the five is answered `200` and recorded `ignored`.

5. **A replayed delivery.** In the dashboard's delivery log resend the same event to the
   endpoint.

   *Expected:* `200`, `outcome` `duplicate`. The attempt is unchanged, `events` has the same
   length, and no second hand-off starts. Odoo still holds one transaction.

6. **The hand-off, recorded.** Read the attempt a minute later, then after Odoo's cron has run.

   *Expected:* as shop18 steps 5 and 6, with Stripe's real facts: `handoff` `done`, `answered`
   `recorded`; in Odoo one transaction under the Stripe provider whose provider reference is
   the PaymentIntent id, for the amount Stripe charged, with the fee and net Stripe's balance
   transaction gives (the fee currency can differ from the charge's), the charge's time in UTC
   and `livemode` false; `confirm.state` `done`, `already` or `oversold`. The fee and net in
   the hand-off match the balance transaction in the dashboard.

7. **Payment B: a worker killed mid-event.** Start a payment B as in step 3 and note the
   attempt id from the Stripe session's metadata or from `payments-list`. Before paying, in a
   terminal on the edge host as the site user, hold the attempt's lock:

   ```bash
   flock <docroot>/lazysite/payments/attempts/<attempt id>.lock sleep 300
   ```

   Pay with the test card. Stripe delivers `checkout.session.completed`; the engine makes the
   event's marker and then waits on the attempt's lock (`update` in `Record.pm` takes a
   blocking `flock` on that file). Find the process that waits, not by name: the payments
   endpoint is warm, and a warm child is a fork of the warm-fork parent, whose command line
   is `perl ... WarmFork.pm --docroot ... --script .../lazysite-pay.pl ...` and which a
   child keeps (nothing renames it), so `lazysite-pay.pl` names the parent and every
   child alike, and killing the one the name finds can take the endpoint down. (Served as a
   plain CGI, the process is named `lazysite-pay.pl`, and the same method works.) Ask who
   has the lock file open: `fuser -v <docroot>/lazysite/payments/attempts/<attempt id>.lock`
   or `lsof` on it lists the `flock` and `sleep` you started and one more process, the
   waiting worker; or read `/proc/locks`, where a waiting process is the line that begins
   `->` and names the same inode as the file (`stat -c %i`). Stop that worker, and only
   that one, by its id with `kill -9`.

   *Expected, before you end the `sleep`:* the attempt is still `open`. The marker
   `lazysite/payments/events/stripe/<event id>` exists and holds `"pending":1`. The call
   record has no `apply` line for the event, and the audit trail has no `paid` line for the
   attempt. Stripe's delivery log shows the delivery failed and a retry is due. Check all of
   this first and then end the `sleep` to release the lock: a retry or a resend that reaches
   the endpoint while the lock is held waits on the lock the same way the killed worker did,
   and applies when the lock is released, so the state of a killed worker is seen only
   before that.

   Then either of these, whichever comes first, and the other with a new payment:

   - **The resend.** The lock is released and Stripe's retry arrives (or one that was
     already waiting runs), or you resend the event from the dashboard. *Expected:* `200`
     with `outcome` `applied`, not `duplicate` (the marker was pending and the attempt's
     `events` did not hold the event). The attempt is `paid`, the hand-off runs, and the
     marker no longer holds `pending`.
   - **The sweep.** No resend arrives. An hour after the attempt's last change the daemon's
     five-minute `payments-handoff` job (or the `payments-handoff-run` action, which runs
     the same function in that request) reads the session from Stripe. *Expected:* the
     attempt is `paid`, its `events` (in the attempt file) has an entry
     `read_<attempt id>_paid` of type `provider-read`, the audit trail has `paid` with
     `event=read_<attempt id>_paid`, and the hand-off runs. The INFO line `an attempt left
     open was settled from the provider's own record` is in the daemon's output for the job,
     or in that request's error log for the action. A later arrival of the original event is
     answered `200` `no-change`.

8. **Refund events, recorded on the attempt.** With payment B paid, refund part of it from
   the Stripe dashboard (test mode), then the rest. Odoo is not told of a refund made in
   Stripe's dashboard, as the guide says; B is left as it is afterwards.

   *Expected:* Stripe sends `charge.refunded` to the site's own webhook endpoint (that is how
   the site learns of a refund; it starts none). After the part, the attempt stays `paid` and
   its file has `refund` `{state: "partial"}` with `amount` the total refunded in minor units
   and `event` the event's id (`payments-list` and the Payments page show the state only);
   after the rest, `state` `full`. The status route answers `refund` `partial` and then
   `full` beside `code` `paid`. The audit trail has `refund-partial` and `refund-full`. A
   refund in another currency than the attempt's adds the flag `refund-mismatch`.

9. **Payment C: a start against a stale version is refused.** Start a payment C as in step 3
   and note the attempt's `order_version` (`payments-list`). Change a line of the quotation in
   Odoo. Fetch the visitor token and cookie, then start with the old version:

   ```bash
   curl -sS -c pay.jar 'https://<your site>/cgi-bin/lazysite-pay.pl?csrf=1'
   curl -sS -b pay.jar -H 'Content-Type: application/json' \
        -d '{"order":"<reference>","access_token":"<token>","version":"<the old version>","visitor_token":"<from the first answer>"}' \
        'https://<your site>/cgi-bin/lazysite-pay.pl?start=1'
   ```

   *Expected:* `409`, `kind` `changed`, with `version` naming the one Odoo holds now; the call
   record has a `start` line with `phase` `version`, `outcome` `changed`, and no new Checkout
   Session is made. Then press Pay on the pay link, which carries no version: the earlier attempt
   is ended at Stripe (an `expire` line, `outcome` `ok`, and the attempt `expired`), a new
   attempt on the new version is `open`, and Stripe's `checkout.session.expired` for the old
   session is answered `200` `no-change`. Pay the new attempt with the test card: this is
   payment C, used in step 15.

10. **A delayed method and a declined card.** In Stripe's dashboard, if the test account offers
    a delayed-notification payment method for Checkout, pay a new payment with it using the
    test details Stripe's documentation gives for it. *Expected:* `checkout.session.completed`
    with `payment_status` `unpaid` makes the attempt `processing` (status route `processing`),
    and the later `checkout.session.async_payment_succeeded` makes it `paid` and starts the
    hand-off. With the test details Stripe's documentation gives for a delayed payment that
    fails, `checkout.session.async_payment_failed` makes it `failed` (status route `failed`).
    If the account offers no delayed method, record the step as not walked.

    Pay a further payment with the decline card Stripe's documentation gives, and write down
    what Stripe's page does. *Expected on the site:* no event reaches it and the attempt stays
    `open`. Follow Stripe's cancel link on another attempt: the return address carries
    `cancelled=1`. The status route answers `cancelled` only when it is asked with that flag,
    `GET lazysite-pay.pl?status=<attempt id>&cancelled=1`, and only for an attempt still
    `started` or `open`; asked without it, the same attempt answers `processing`. The attempt
    itself is unchanged.

11. **A second paid session for one order.** Make a quotation and start a payment for it
    from two browsers (two visitors: an open attempt is reused only for the same payer)
    before paying either, because once Odoo holds a payment for the order a start is
    refused as `already-paid`. Pay both with the test card. *Expected:* the attempt that
    became `paid` second has the flag `second-payment` (`payments-list` with `flag`
    `second-payment` finds it), and the first has none. Both go on to the hand-off. The
    code takes Odoo's `already-paid` refusal of the second `pay.settle` as a person's case:
    the hand-off ends `flagged` with `reason` `already-paid` and the sentence that Odoo says
    the order is already paid and a person decides in Odoo what to do with this second
    payment; it is never retried. If Odoo records the second payment instead, write down what
    Odoo holds (two transactions for one order), which is the finding.

12. **An event naming no attempt of the site.** In Stripe's test mode make a payment that
    this site did not start (a payment from Stripe's own dashboard tools, or a test Checkout
    made outside the site) so that a `checkout.session.completed`, or a `charge.refunded` for
    a PaymentIntent no attempt holds, reaches the endpoint. *Expected:* `200` with `outcome`
    `unknown-attempt`, so Stripe stops resending it; the marker for the event exists with no
    `pending` key; no attempt is made or changed; the call record has `webhook`, `apply`,
    `unknown-attempt`; no audit line.

13. **Odoo down during the hand-off.** Make a payment as in steps 3 and 4 with Odoo
    unreachable from the site (stop oomd, or cut the route to Odoo: whichever the host
    allows, and put it back after). *Expected:* the attempt is `paid` and `handoff` is `failed`
    with `attempts` 1, `last` naming why Odoo was not reached, and `next` five minutes after
    the try; the following tries are at 15 minutes, then an hour, then hourly (the daemon's
    job or `payments-handoff-run` makes each try when it falls due). While it fails nothing
    is lost: the attempt keeps its token and the Payments page lists it under the failures.
    Put Odoo back: the next try records the payment (`done`, `answered` `recorded`) and the
    count of `attempts` includes the failures. A hand-off still failing three days after the
    payment is `flagged` with `reason` `retries-exhausted` and the last reason in `last`
    (`Handoff.pm`, `$RETRY_WINDOW`); an operator can see that only by leaving Odoo down for
    three days, so record it as not walked unless it was. A payment taken more than a day ago
    that Odoo has not been told of is also named once by a WARN line `payments taken more than
    a day ago that Odoo has not been told of` in the job's output, and by a notice to the
    operator.

14. **A rolled webhook secret.** In Stripe's dashboard roll the signing secret of the test
    endpoint with the old one kept valid for a while, so that Stripe signs each delivery
    with both. Resend an earlier event, or make a payment. *Expected:* the delivery carries a
    `Stripe-Signature` header with two `v1` values, and the site, which holds only the old
    secret, answers `200` (`applied` for a new event, `duplicate` for a resent one; it
    accepts a delivery when any `v1` verifies). When the old secret
    has lapsed in Stripe and the site still holds the old one, a delivery is `400` `invalid`
    with `reason` `bad-signature`, and the call record has a `webhook` line with `phase`
    `verify`. Set the new secret with `payments-secret-set` (`mode` `test`, `kind` `webhook`)
    and the next delivery is `200` again.

15. **Odoo's refund, and the pointer OOM could not prove.** This is the last step and runs
    on the Odoo 18 host. Use payment C: `paid`, `handoff` `done`, `posted` 1, so that
    Odoo's cron has made the `account.payment` from the transaction `pay.settle` recorded.
    Odoo offers the refund on that payment (`account.payment`, its Refund button, which
    opens `payment.refund.wizard`), and not on the transaction. SM747 (the pay-48 S-0.4
    rows) names what the button needs: the payment holds its `payment_transaction_id`; the
    provider and the method do not say `support_refund` `none`; the transaction's `operation`
    is not `refund`; and the refund is shown while the payment's `amount_available_for_refund`
    is above 0. The refund itself needs the transaction in state `done` and the provider not
    `disabled`. Refund payment C with it. Odoo makes the refund transaction and asks Stripe
    for the refund itself, with Odoo's own provider keys, which are the site's Stripe
    account's (the prerequisites); Odoo's own webhook is not on the Stripe account, so none
    can reach it.

    *Expected:* the refund completes in Odoo, with no webhook of Odoo's own, and the refund
    transaction Odoo made points back at the transaction `pay.settle` made (its
    `source_transaction_id`). If it stays pending, or points at another, that is the finding:
    it is the open question of SM1480 decision 3 (SM747 proved it in source only, because no
    Stripe key could be given). Stripe's dashboard shows the refund against the
    PaymentIntent. The site learns of the refund the same way as in step 8, through
    `charge.refunded` arriving at its own endpoint: the attempt for C stays `paid` and its
    file now has `refund` `{state: "full"}`, the audit trail has `refund-full`, and the
    status route answers `refund` `full`.

16. **The Stripe particulars tick-list.** While running steps 1 to 15, check each of these
    against Stripe's own documentation and tick it, or write down what Stripe says
    instead. They are the particulars the code takes from knowledge
    (`extensions/payments/lib/Lazysite/Payments/Stripe.pm`, header; `docs/SECURITY.md`,
    the payments entry):

    - the API host `https://api.stripe.com`, the `Authorization: Bearer <key>` header and a
      form-encoded body.
    - `POST /v1/checkout/sessions` and the form fields the code sends: `mode`, `line_items[0][quantity]`,
      `line_items[0][price_data][currency]`, `line_items[0][price_data][unit_amount]`,
      `line_items[0][price_data][product_data][name]`, `client_reference_id`,
      `metadata[lazysite_payment]`, `metadata[lazysite_order]`, `metadata[lazysite_version]`,
      `success_url`, `cancel_url`, and the `Idempotency-Key` header.
    - the answer's `id`, `url`, `amount_total` and `currency`, and that `url` is on
      `checkout.stripe.com` over https.
    - `POST /v1/checkout/sessions/<id>/expire`, and its answer's `id`.
    - `GET /v1/checkout/sessions/<id>` and its `status` (`open`, `complete`, `expired`),
      `payment_status` (`paid`, `unpaid`), `payment_intent`, `livemode` and
      `metadata.lazysite_payment`.
    - `GET /v1/payment_intents/<id>` with `expand[]=latest_charge.balance_transaction`, and the
      fields read: `status` `succeeded`, `amount`, `currency`, `livemode`, `latest_charge.id`,
      `latest_charge.created` (seconds), and the balance transaction's `id`, `fee`, `currency`
      and `net` in minor units.
    - the `Stripe-Signature` header: `t=<seconds>,v1=<hex>`, with more than one `v1` while a
      secret is rolled, each the hex HMAC-SHA256 of `<t>.<raw body>` under the endpoint's
      signing secret, and the 300-second tolerance, which is the default of
      `payments_signature_tolerance` (60 to 600).
    - the event envelope: `id`, `type`, `created`, `livemode`, `data.object`; and the five event
      types and their objects: a Checkout Session for the four `checkout.session.*` events
      (`id`, `payment_status`, `payment_intent`, `amount_total`, `currency`,
      `client_reference_id`, `metadata`), and a Charge for `charge.refunded` (`payment_intent`,
      `amount`, `amount_refunded`, `currency`).
    - that Stripe resends a delivery the endpoint did not answer with a 2xx.
    - the key prefixes `sk_test_`, `rk_test_`, `sk_live_`, `rk_live_` and `whsec_`.
    - that no API version is pinned and the account's default version still gives all of the
      above.

    *Expected:* every item ticked. One that Stripe's documentation or the run contradicts is a
    finding, and the code is wrong until a change says otherwise.

### Recording the result

Add a row to `docs/manual-check-register.md` as for the shop18 run, with the chunk "Card
payments: the edge proof with Stripe test keys (SM1158, SM1480 decision 3)", the engine
version and the boom and pack versions, and the steps walked. Step 15 can be recorded on its
own if the rest was walked earlier. Three cases are walked only if Stripe's account or the
host allows them: the delayed method (step 10), the three-day end of step 13 and the
rolled secret's lapse (step 14); record each that was not walked as not walked. A finding
becomes a filing. SM1158 moves to `shipped` only
when this row and the shop18 row are both in the register.

# How to use this document

Read the section matching what you changed, not the whole file. If a change
touches an area listed here, **say so when reporting it**: "tests pass" is true
and incomplete, and the difference between the two is what this document exists
to keep visible.

When a manual pass finds something, the fix is usually a test one level down -
the routing lint (SM248) and the one-form lint (SM259) both exist because a
manual pass found what the suite could not.
