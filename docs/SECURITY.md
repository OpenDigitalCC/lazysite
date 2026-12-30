# lazysite - threat model

Structured security assessment for the Commercial regime (eight-dimension
review D6). Method: **STRIDE** over the attack surface, with control
verification framed against **OWASP ASVS L1** (a user-facing service; L2 items
noted where already met). This is the threat-model home; the mechanism-level
narrative it references lives in `docs/architecture/security.md`, and the
vulnerability-disclosure policy in the repo-root `SECURITY.md`.

## Assets and trust boundaries

Assets: account credentials (hashed passwords, `lzs_` tokens, TOTP seeds),
session cookies (from 0.16.7 a format an outside process on the same host may
verify read-only, SM1383, holding the same key), site content, form submissions,
the per-install HMAC secret, the audit trail, the Odoo connection user's key and a
person's Odoo session (0.15.5), and, since the visitor log names the signed-in
account (0.16.1, SM1219), account names in the log. From 0.16.8: rows' earlier values
in the data store's row history, kept for each table's period (SM1355), and, where
the offline kit is on, a person's kept reads and queued changes in their own browser
under a label of their login (SM1396). From 0.16.9: an account's passkeys, public keys
only (SM1352), its web-push endpoints and optional phone number (SM1363), the site's
own web-push signing key and an outside sign-in provider's client secret, the last in
the one secrets store (SM1351, SM1369 X6), and, in a table that names a source, the
rows another system's API sends (SM1364). Restated at the 0.16.9 walk; confirmed by the release manager on
2026-11-10 (ruling 226).

Trust boundaries (each is where an attacker's input crosses into trusted code):

1. **The public web request** -> the processor / auth wrapper (anonymous
   internet).
2. **The `X-Remote-*` header contract** -> everything downstream trusts it;
   the edge must strip client-supplied copies (the two-signal trust gate). From
   0.16.9 (SM297) it is the contract across an exec only: the auth wrapper is its one
   producer, for the surface it execs (the CGI path, and the pool's relay to the
   manager API). A surface converted to identity-as-a-value (the data endpoint first)
   holds the verified identity in `Lazysite::Auth::Identity::$HELD` and its readers are
   answered that; it writes no header and none is read.
3. **The WebDAV / control-API / MCP partner** -> a token holder with a bounded
   capability set and per-file ACLs.
4. **Authored content + layouts** -> Template Toolkit evaluates them server
   side.
5. **The manager operator** (cookie, a member of the operator group - the
   group carrying the `manager` flag, which setup-sysop makes) -> passes the
   manager's capability gates and per-file ACLs (SM991). `manage_users` is
   user and group management and nothing more: since SM979 a file's rule binds
   it, and since SM991 it passes no other capability gate and cannot change the
   operator's account or the operator group, or revoke the operator's sessions
   or access keys. `local` (the CLI) and an unsecured site pass too; a token
   never does.
6. **The served tree boundary** (SM286, 0.10.8) -> protected content is MOVED
   out of the document root into `<docroot>-lazysite-private`, so the boundary
   is now a filesystem one and not only a decision one. A front end that serves
   a file without asking the engine can no longer reach protected bytes. See
   `architecture/security.md` - "Content outside the served tree".
7. **The front door** (SM293, 0.10.8) -> `lazysite-front.pl` +
   `Lazysite::FrontDoor::route()` may be the single entry point that decides
   which surface handles a request. Where deployed, the routing table becomes
   one point of correctness for every request rather than a rule per URL class.
   See `architecture/security.md` - "The front door".
8. **The scheduled actor** (SM666, 0.13.0-0.13.1) -> a long-lived,
   privilege-dropped process acting on a clock with a capability-holding
   account and NO request. Two gates: the account must hold `run_jobs`, and
   each job faces the ordinary capability gate for the work it does. The job
   set is engine code; no configuration can add one. `daemon_job_user` is a
   delegation - a `manage_config` holder names which `run_jobs` account acts -
   bounded by that closed set.
9. **The pool worker's identity** (SM1181, 0.15.12) -> on the one-rule pool a
   signed-in request is no longer passed between two programs by headers; the
   front door calls `Lazysite::Auth::Session::request_session` and the worker
   holds the answer as a value for that request only. The worker never believes
   `LAZYSITE_AUTH_TRUSTED` from its environment, strips every identity and
   payment header when it holds a value, and clears the value at both ends of the
   request. See `architecture/security.md` - "Who a request is, decided once".
10. **The trusted proxy and the forwarded address** (SM1129-SM1131, 0.15.10;
    SM929, SM1189, SM1194, SM1196, 0.15.11) -> two lists, kept apart:
    `auth_proxy_trusted_from` (whose identity headers are believed, matched
    against the TCP peer) and `trusted_proxies` (whose `X-Forwarded-For` is
    believed about a visitor's address). A front end that passes the client's
    `X-Forwarded-For` through lets any visitor choose their address, so the rollout
    and `lazysite check` name that as a failure. Every address-keyed control and
    every address rule sits behind this boundary.
11. **The address rule** (SM1134, 0.15.10; SM1343, 0.16.5) -> named address profiles
    that pages, folders and groups allow or deny; it narrows what other rules grant
    and never widens it. From 0.16.11 (SM1435, ruling 234; confirmed by the release
    manager on 2026-11-11, ruling 237) a rule names only profiles that exist, refused at
    save at every door, and a profile a rule names cannot be deleted.
12. **The Odoo extension** (SM747, 0.15.5; SM1160, 0.15.10) -> an outbound
    connection to an ERP on the operator's URL, a connection user's key, a person's
    own Odoo session, an anonymous visitor's bounded write path, and (opt-in) the
    person's Odoo login as the site sign-in under an `odoo:<login>` identity. From
    0.16.7 (SM1369 X7 part one; confirmed by the release manager on 2026-11-07,
    ruling 149) its modules live in the extension's own payload lib,
    `extensions/odoo/lib`, and core loads them only through
    `Lazysite::Extensions::require_payload`, the X1 rule: the same code in the same
    processes, from one place; and the endpoint carries a renewal step (SM1381,
    `?renew=1`), a tokenless GET that asks Odoo once under the person's own Odoo
    session cookie and renews or ends the site session as `?csrf=1` does.
13. **oomd, the resident OOM** (SM1164, 0.15.10) -> one long-lived process per
    site, opt-in (`odoo_daemon`), supervised by lazysited as the same user, reached
    by a Unix socket in a 0700 directory, holding the connection's key files by label.
14. **The warm-fork parent of the Odoo endpoint** (SM1226, 0.16.1) -> one long-lived
    process per site with a pool conf and the Odoo extension on, supervised by
    lazysited as the request-path user, listening on a 0600 socket in the site's 0700
    `lazysite/run/`. The one-rule pool hands it the endpoint's requests; it holds
    compiled code and nothing else, and forks a fresh child per request.
    SM1515 R1: behind the one-rule pool (FRONT_DOOR=1 in its conf) the payments endpoint has a
    parent of its own (the payments-endpoint service). The split templates route only the Odoo
    path to the pool, so they start none; a container site starts one because the container
    lays its pool conf, FRONT_DOOR=1 included, for each site (SM1629: root writes
    `/srv/sites/.pools/NAME/NAME.conf`, 0640 in the site's group, in a 0750 directory of that group
    under a 0711 `.pools`, before the runtime and pool start; each process started for the site is
    given that directory as LAZYSITE_POOLS_DIR, so no site reads another's conf or lists the sites,
    and an operator's LAZYSITE_POOLS_DIR is not read). The parent is the same program on its own 0600 socket. Its webhook door reads
    its raw signed body in the child exactly as in a CGI (the front door passes the body and the
    request environment on; the signature is checked over those bytes in the child,
    t/integration/851); a child serves one request and shares no body, connection or key with
    another, and the parent holds code only. A paid webhook's hand-off detaches from the child as
    it does from the CGI.
15. **An extension's code in a core process** (SM1369 X1, 0.16.6; confirmed by the release
    manager on 2026-11-06, ruling 142) -> the hook loader,
    `Lazysite::Extensions::Hooks::call_hook`, runs a function an enabled extension
    declares from its own payload lib (`extensions/<stem>/lib`) inside the calling
    process, with that process's rights, once a slice gives it a caller. In 0.16.6 it has
    none and no hook kind is accepted. From 0.16.8 it has three (restated at the 0.16.8
    walk; confirmed by the release manager on 2026-11-08, ruling 182): the manager API and MCP run
    an extension's declared actions (SM1369 X2), the processor resolves its page
    sources and the handler catalogue and the timer run its handler types (X3), and
    the processor serves its asset files and renders its components and template
    variables (X5's asset part); Odoo is the first extension declaring each, and the
    offline kit (SM1396) the second asset consumer. From 0.16.9 it has more callers
    (restated at the 0.16.9 walk; confirmed by the release manager on 2026-11-10, ruling 226): the
    session code asks an extension's identity provider for its `on`,
    `still_valid` and `groups` (SM1369 X4; the `oidc` extension is the second provider,
    SM1351), an extension's endpoint runs after core's request kit has capped the body
    and checked the token (X5), the supervisor runs the services it declares (X5),
    `lazysite check` runs the checks it declares (X6), and the processor serves a page it
    ships under `/manager/` to a holder of its capability (X6). The secrets store is
    core's, not a caller: an extension passes its own id. On an engine carrying
    `SHARED-ENGINE` (SM1361, X7) the loader finds an extension only in the engine's own
    directory and refuses anything in the site's. What crosses is the extension's declaration, the
    index the manager writes from it (`lazysite/extensions.index.json`) and the module
    files it names; each is checked at the build and again at the call. See
    `architecture/security.md` - "Extension hooks, agent roles and the primary's reach".

Not yet code, so not yet boundaries: SM1128's directory groups. Its native OpenID
Connect relying party is code in 0.16.9, as the `oidc` extension (SM1351), reached
through boundary 15 and the new-external-interface its entry records. Corrected at the 0.16.9 walk; confirmed by the
release manager on 2026-11-10 (ruling 226). The visitor log's
signed-in account (SM1219) and the maintenance capability (SM1118), held out of the
0.16.0 stable, are in 0.16.1; see `architecture/security.md` and the register.

## STRIDE assessment

```datatable
columns: Category | Top threat for lazysite | Control (and where) | Residual / ASVS
widths: 2.6cm | X | X | 3.4cm
bold: 1
tone: medium
text: 2 3
---
Spoofing | Forged `X-Remote-User` / `X-Remote-Groups` headers from the client, impersonating an operator | Two-signal trust gate + mandatory edge stripping (`apply_trust_gate`; security.md "Auth proxy trust model"); cookie is HMAC-signed | Since SM293 step 4 the gate is an ENFORCED APPLICATION CONTROL (`t/lint/38`), so edge stripping is defence in depth rather than the sole control - this was the single highest-consequence operator obligation and is no longer; verified by lazysite-check --check-dav and the vhost template shipping the RequestHeader unset lines
Tampering | Hostile `layout.tt` / page executing arbitrary Perl through Template Toolkit | TT runs with `EVAL_PERL=0`; layout authoring gated by manage_layouts + webdav; content vs layout capability split (SM082) | ASVS V5: a layouts-capable partner is inside the trust boundary by design - scoped by capability, not sandboxed
Repudiation | An action taken with no attributable record | Append-only audit trail (who/what/target/origin/outcome), incl. denied attempts; login/logout audited; shell user management audited too (origin `cli`, invoking OS identity), installs/upgrades as origin `install`; the writer is failure-loud (0664 umask-proof create, self-heal, WARN naming any lost entry) | Audit read gated by the `audit` capability; ASVS V7 logging met; time is server clock
Information disclosure | Protected content served by a front end that never consults the engine (SM248, SM268 H17, SM283 - three incidents, one cause); auth secrets or raw logs readable off the docroot; visitor PII in stats | **Protecting content MOVES it out of the document root** (SM286), so this is structural rather than configurational; the front door makes the routing decisions inside the engine (SM293); secrets under `lazysite/auth/` (Apache-denied, 0660); stats export is aggregated + IP-anonymised; raw-log download removed (0.5.29); error surface synthesised | Sections protected BEFORE 0.10.8 stay in the document root until re-applied - an operator action no upgrade performs. TOTP seeds are stored recoverable (documented at-rest note, security.md) - accepted at L1, an L2 gap to close with an at-rest key
Denial of service | A flood of CGI forks, or an unbounded upload / render, exhausting the host; vulnerability-scanner probe floods | Login rate limiting (per-IP window; an extension, on by default - switched off it says NOT in force in the log and in lazysite check, SM798; unable to count it refuses every sign-in, ruling 206); upload size gate; PUT streamed in bounded chunks; checked writes fail closed on ENOSPC (review D5). SM128: the bad-URL auto-blocker (on by default) refuses an IP after it hits too many scanner-probe paths in a window, enforced in the auth wrapper | No global concurrency cap (relies on the web server / MPM); capacity test is a held pre-launch item; the auto-blocker covers auth-wrapped sites
Elevation of privilege | A token/WebDAV partner reaching manager-only actions or another account's files; a manager account driven remotely | Token clients are confined to the control-API subset + `%need` capability map; never operators; per-file ACLs bind them (SM074); manager bypass is cookie-only. SM127: an account with group-granted manager access (`ui`) is refused outright on the api/mcp transports, and a group may not combine `ui` with `api`/`mcp` - manager access is interactive-only, so a leaked/misissued token on a manager account cannot drive the site | ASVS V4 met; the capability model is groups-only + explicit (ADR 0003), removing implicit manager status
Spoofing | A request's identity decided in a long-lived pool worker: a client's own `X-Remote-User`, or `LAZYSITE_AUTH_TRUSTED` sent as a FastCGI parameter, read as a verified identity; one visitor's identity served to the next (SM1181) | `request_session` is the one function behind the wrapper and the pool; in the pool the sentinel is never believed and a held value makes `apply_trust_gate` strip every identity and payment header; the value is cleared at the start and the end of each request (t/lint/269); `auth/.secret` is read per call and never cached | The split FastCGI templates keep the CGI wrapper for signed-in requests by decision; the security review in the SM1181 filing lists fourteen threats with the test that holds each
Spoofing | A client naming its own address or account through a proxy: identity headers from an unlisted peer; `X-Forwarded-For` passed through by an old front end (SM1129-SM1131, SM1189, SM1194, SM1196) | Identity headers are believed only from `auth_proxy_trusted_from`, which fails closed; one reader honours the configured header names; the proxy's user wins over a cookie; the Hestia rollout compares and replaces an old template and reports a pass-through vhost as a failure; `lazysite check` warns while the trust set is not empty | The private-range default for `trusted_proxies` is believed behind a front end that passes the header through until the vhost is rebuilt; verified by the rollout and by a probe request
Elevation of privilege | Odoo sign-in granting site rights, or an anonymous visitor reaching an ERP through a page (SM747, SM1160) | The Odoo-minted site session grants only the mapped groups, held server-side, and a mapping to any group carrying a capability is refused at save and at load; a public or scheduled write needs `apply: immediate` and is bounded by the connection user's Odoo rights, the bound operation, hourly caps and a visitor-bound token; a session binding never falls back to the connection user; OOM's approval gate stays on | A site session lives at most `odoo_identity_ttl` past the last Odoo check; the connection user's rights are set in Odoo by whoever administers it
Elevation of privilege | A process that outlives a request taking calls without the request's gates (oomd, SM1164) | Opt-in and off by default; started only while every gate holds; the socket directory is 0700 and the config 0600 with credentials as labels; `required` refuses with `daemon-down` where `on` falls back in-process | oomd has no sign-in verb, so sign-in stays in-process
Tampering | A raw or `api:` page served as `text/html` past the ADR 0006 downgrade through a front-matter spelling the renderer read and the downgrade did not (SM1213) | One reading of `api:` and `raw:` in the renderer, the manager and the downgrade's peek; an empty key takes its own line only | Closed in 0.15.15; no gated page opened (t/integration/305)
Information disclosure | A page or a group's rights reaching an address the operator excluded (SM1134) | Named lists decided by one module; deny wins; an unreadable store, an unparseable address and a wrong-kind name each deny; every layer must admit; groups drop out for a refused address | Only as good as the request address: see the trusted-proxy row
Information disclosure | A page held back by a rule keyed by its stem (`/about` stored as `about`) published by a move or a delete that re-keys only the page's own key, its bytes synced back into the document root (SM1257, SM1242, SM1258) | `Acl::fold_page_stem` is the one function every mover and deleter calls (the manager, MCP `move_file` and `rename_page`, the control API, WebDAV MOVE and DELETE): the stem rule moves or goes with the page while no folder of that name exists, and the store sync puts the bytes where the rule says | Closed in 0.16.1; a stem key that is a folder's rule is left alone by design (t/unit/manager/160, t/unit/dav/34)
Information disclosure | A long-lived parent that every Odoo endpoint child is forked from holds a key, a secret or one visitor's request, and every later child inherits it (SM1226) | The parent requires code and runs none of it, reads no configuration or key and never reads a request; a fresh child per request, which exits; the child's environment is the parameters less every identity variable, and the endpoint verifies the cookie itself; `srand` in the child | t/integration/325 reads the parent's memory after signed-in requests and finds no secret, key, cookie signature, token or parameter; t/lint/272 classifies what it holds
Elevation of privilege | A theme archive's symbolic link copied into the served asset mirror, so a public URL under `/lazysite-assets/` named any file the web server can read - the session-signing secret `lazysite/auth/.secret` among them, from which a `manage_themes` holder could mint an operator's session (SM1303) | The theme upload checks every entry before extracting any and refuses a symbolic link, a file type the web server runs and an archive over the upload limit; `lazysite check` warns for every link under `lazysite-assets/` (SM1304) | Closed in 0.16.2; a link planted before then stays until removed, and the secret it may have served until rotated (t/integration/336, t/tools/290)
Information disclosure | A grant confined to a scope answered from the whole docroot by a listing or search that names no path, which the scope check skips; a search quoting lines of a file whose rule the caller does not pass (SM1308) | A confined grant's missing or empty path is its scope roots and every walk starts there (MCP `list_files`, `list_pages`, `search_files`, `delete_page`'s references, `rename_page`'s link rewrite; the manager API's `list` and `pages`); each search hit is asked `_acl_denied`, read_file's question | Closed in 0.16.3 (t/unit/mcp/65, t/unit/manager/415); `audit_site` is confined too and a page's title is listed only to a caller who may read it (SM1311, SM1312; t/unit/mcp/68, t/unit/mcp/69)
Elevation of privilege | A member of a protected area writing a rule on a subfolder that admits a non-member, which replaces the area's rule there by longest match (SM1309) | Writing or moving a rule that admits, to read or write, anyone its enclosing rule does not is refused unless the operator or the enclosing rule's owner does it (`Acl::widening_refusal`, `move_widening_refusal`), on every surface that writes or moves a rule | Closed in 0.16.3 (t/unit/mcp/66, t/unit/dav/36); a carve-out written before then is honoured until removed, and `lazysite check` names each for review (SM1313; t/tools/295)
Denial of service | An upgrade that moves the extensions directory and its key leaving a site's list, or one entry, under the old spelling, so each extension it names reads as off, and silently - the login rate limiter among them (SM1142) | `install.pl`'s one-time `extensions-rename` converts the list and its entries and moves the directory, and is recorded as done only when it ran without a warning; `login-rate-limit-on` runs after it; `lazysite check` names an old-spelling line by number and an old directory left beside the docroot, and says when the limiter is not in force (SM798) | 0.16.4 (t/tools/306, t/journey/06); a line written back by hand reads as off until it is corrected
Elevation of privilege | A theme's source re-mirrored into the served asset mirror on every write to it (SM1335), so a symbolic link or a file type the web server runs that reaches a theme's `assets/` by any means - a shell, a restore, a WebDAV or manager write - is published under `/lazysite-assets/` with no activation, as SM1303's archive link was | `_mirror_theme_assets`, the one writer of every copy, refuses to switch in a copy whose `assets/` holds a symbolic link or a server-run file type (`_mirror_unsafe_entry`, SM1303's two checks; links listed, never followed) and keeps the copy it had; a served copy itself is refused to every writer, the operator included (`served_artifact_refusal`, SM1339) | 0.16.5 (t/unit/manager/430, 432, t/unit/dav/38); the refusal is a log line and a `mirrored: 0` answer, so a source that holds such an entry stops reaching its copies until it is removed
Denial of service | The bad-URL blocker exempting loopback always (SM1321, ruling 83): on a site behind a front end that `trusted_proxies` does not cover, every visitor arrives as 127.0.0.1, so no probe is counted and the blocker is off for everyone | The blocker asks `request_address` under `trusted_proxies` (SM929), so behind a covered front end the exemption is the machine's own checks only; `lazysite check` warns when address rules exist and `trusted_proxies` trusts no front end (SM1141); `bad_url_exempt: none` removes loopback's exemption | 0.16.5 (t/unit/lib/98); the blocker was refusing every visitor on such a site before (T-03), so the change trades a self-inflicted refusal of everyone for no probe counting until `trusted_proxies` is set; the default trusts only the private ranges, not loopback, and a site with no address rules is not warned (UPGRADE.md, the 0.16.5 entry, says to name a front end on the same host)
Denial of service | The bad-URL blocker believed on and off behind Apache (SM1455): the auth wrapper took its path from `REDIRECT_URL`, which Apache leaves unset on the rewrite [PT] and `FallbackResource` routes into it, so the guard asked about `/` on every request and never counted a probe | The wrapper's path is `REDIRECT_URL`, else `REQUEST_URI` less its query, the front door's precedence; t/integration/732 sends probes by both routes to real Apache, the template's own rules, and is refused at the threshold | 0.17.1 (t/integration/732, 14; drafted by the developer agent, for the release manager's confirmation); access rules were never affected (the processor reads the right path), so the exposure was scanner probes going uncounted, from the line's first release
Elevation of privilege | An extension's own Perl run inside a core process (SM1369 X1): code that is not the extension's - core's, a system module's, a planted file's - run under its name, a disabled extension's entry or an edited index still honoured, a hook that dies taking the process with it | The declaration is validated before it is indexed; each module must be a regular file in the extension's payload lib, a real directory, found nowhere else on `@INC`, checked at the build and at the call; the payload lib is appended to `@INC`, never prepended; the extension and what it requires must be on at the call, read fresh; a dying hook is a failure, never an exception into core | 0.16.6 (t/unit/extensions/70, 71; t/tools/330; row confirmed, ruling 142): built with no caller and no live kind; in process a hook is a contract, not a sandbox, so trust is what is installed (ADR 0009); each later slice that adds a caller is assessed against boundary 15
Information disclosure | An account reaching the primary - one granted nothing, or the primary's row - reading and writing every secondary domain's folder under the docroot through the primary's content (SM1372, the residual risk SM1332-SM1334 recorded) | The primary's content is the docroot less the other domains' content roots, one rule (`DomainAccess::foreign_root_of`) asked by the manager API, MCP and WebDAV, on reads, writes and walks; a listing leaves those folders out for a caller refused them (ruling 137) | Closed in 0.16.6 (t/unit/manager/446, t/unit/dav/39, t/unit/mcp/74; row confirmed, ruling 142); the operator group and an account granted a domain keep it; a secondary with no content root of its own serves the primary's content
Denial of service | The site used as a mailer: a visitor typing a stranger's address in a form whose conf opts in to an acknowledgement, so the site mails it (SM1362) | The message is the form's fixed text with nothing of the submission in it; 3 an hour per address and 60 per site across every form and smtp handler, one record; the form's own per-address limit, render timestamp and honeypot first; a quarantined submission is never answered; an unreadable cap record refuses | 0.16.6 (t/unit/forms/68; row confirmed, ruling 142); opt-in per form; a visitor can still have the fixed text sent to an address they name, within the caps
Tampering | An Odoo module loaded from the wrong place now that the extension's modules live in its payload lib (SM1369 X7 part one): a stale copy an earlier release left in core's `lib/`, an edited one the upgrade kept as an orphan, a module planted in a second payload lib, or a payload linked in from elsewhere, run in place of the extension's own | `require_payload` loads only a regular file in exactly one payload lib - a real directory beside a descriptor under the engine's own `extensions/`, appended to `@INC`, never prepended - and refuses by name a module that also resolves anywhere else on `@INC`, so nothing loads; the upgrade removes the old copies and the directories they emptied, and keeps an edited copy only as a named orphan, which is then refused, never run | 0.16.7 (t/unit/extensions/75, t/lint/335, t/tools/335; row confirmed by the release manager on 2026-11-07, ruling 149): an edited old copy stops Odoo until it is removed, fail closed; whoever can write the engine tree can write either copy, as before
Information disclosure | A page source an extension declares (SM1369 X3, H-2) handed a visitor's session credential into a render that is shared and cached, so one viewer's value is served to the next; a value a remote system answered reaching a template with markup in it; a handler type an extension declares (H-3) run from an origin it did not list, or configured, scheduled and run under a capability it never declared | Core hands a source the page, the key, the request address and host and mode `render`, and the cookie header and identity only to a source that declared `per_viewer`, whose page is never read from or written to the page cache and is no-store (the gated page's treatment), and is refused outside a page's own front matter; every value a source answers is made inert by core (escaped, no link scheme) before a template sees it; a source that dies or answers nothing is the empty string and one WARN line; a type's `cap` must be a capability the engine or an extension declares, gates creating, editing and scheduling it and must be held by the timer's job account, and a delivery from an origin the type did not list is refused by core before the extension's code is loaded; two extensions cannot declare one prefix or one type name | 0.16.8 (t/unit/extensions/79, 73; drafted by the developer agent, confirmed by the release manager on 2026-11-08 with the X3 entry, ruling 177): the first callers of boundary 15's loader on the request path and in the handler catalogue; what a source reads and what a type does are the extension's own code (Odoo's refusals of a write, a visitor key, a session binding and a download moved with it), and a type's `deliver` runs with the visible fields of a submission, so the extension sees what a core type sees
Tampering | The renewal step on the Odoo endpoint, `GET /cgi-bin/lazysite-odoo.pl?renew=1`, reached with no token (SM1381): a cross-site request ending a person's site session (a forced sign-out), `next` or the renewal path as an open redirect, a redirect loop, or repeated requests driving calls to Odoo | Nothing is renewed or ended without the `lzs_odoo_session` cookie, `SameSite=Strict` and scoped to the endpoint, which a cross-site request does not carry; the step grants only what `?csrf=1` grants, under the group map's capability refusal; `next` and the site's `auth_redirect` pass `sanitise_next`, and core accepts the renewal path only as a same-site path with a query; GET only, one Odoo call per stale session, and one renewal a minute per browser (`lzs_renewed`) | 0.16.7 (t/unit/odoo/135, t/unit/auth/74, t/integration/293; row confirmed by the release manager on 2026-11-07, ruling 149): a holder of a stale session can make one Odoo call per request to the step, as with `?csrf=1`; a client that sets `lzs_renewed` itself skips only its own renewal
Spoofing | One key signing three payloads with no domain separation (SM1383, found; SM1390, closed): a theme-preview cookie `v1:<expiry>:<layout>:<theme>:<user>` read as a legacy session for an account named `v1`, a session read as a preview, a timestamp in the future outliving the lifetime, and the key itself in the hands of an outside process on the same host that verifies `lazysite_auth` | The session verifier refuses a payload beginning `v1:` before anything else is read, and a timestamp or `seen` time more than 300 seconds ahead of its clock; the preview verifier refuses a payload without exactly five fields; no account may be named `v1` on any door that creates or renames one, and `lazysite check` names one that exists; the contract document puts an outside reader in the web server's trust, forbids it the groups in the cookie and every write, and the format changes only versioned, reader before writer | 0.16.7 (t/unit/auth/75, 76; t/integration/361; t/unit/users/71; t/tools/333; row confirmed by the release manager on 2026-11-07, ruling 149): the key stays symmetric, so a process that can verify can mint, and "read-only" is that process's promise; the CSRF token shares the key and never travels with its payload
Elevation of privilege | A group deleted while an access rule, a page, a domain, a data table, an Odoo binding, a connector or a group map still names it, so a group made later under that name - by any `manage_users` holder, a token included - inherits every grant those references make (SM1387; the cookie Groups page did this) | `group-delete`, MCP `delete_group` and the Groups page all go through the users tool, the store's one writer, which refuses the operator group, a group with a member and a group anything names (`Lazysite::Auth::GroupRefs`, the twelve places), naming each; a confined caller deletes only a group it created with `group-set`; audited as `@group` | 0.16.7 (t/integration/357; row confirmed by the release manager on 2026-11-07, ruling 149): a store naming groups that GroupRefs does not read is not refused, so a new one is added there; a reference left by a deletion before 0.16.7 admits nobody through the name until it is reused
Elevation of privilege | A member - an account without `ui`, perhaps one of hundreds - writing through the manager API's cookie door once `write_content` opens it (SM1414): a path no rule governs, a file whose rule names someone else, the engine's `lazysite/` tree, another domain's content or the primary's, an action outside the content verbs, a rule widened | The door admits a `write_content` holder only for the six actions declared `member_content` (read, list, save, mkdir, move, delete), checked at load; a write needs the governing rule's write list to name the account or its group, so an ungoverned path and a rule naming others are refused; paths are refused climbing, NUL, backslash or reserved, and resolved inside the session's domain's content root, another domain's root refused; a listing shows only entries a rule lets the member read; acl-set is outside the set; CSRF and the audit row are the door's | 0.16.8 (t/integration/377; row written at the 0.16.8 walk, confirmed by the release manager on 2026-11-08 (ruling 182), with the SM1414 entry confirmed by ruling 177): a folder rule naming a members' group lets any member overwrite or delete another's file under it, which is what the rule says; a listing does not ask the address rules per entry
Information disclosure | A person's earlier values kept after the table no longer holds them (SM1355): a row's values before a change, and a deleted row's, in the row history (`_row_changes`), read back by someone who may not read the table or for longer than the site means to keep them | The history is read only with `manage_data` under the table's read rule; it is kept for the table's period (90 days by default, `row_history_days` otherwise) and pruned after each recorded write and daily by the daemon's `row-history-prune` job, which needs only `run_jobs` and is audited each run (rulings 170, 175); an undo past the period is refused | 0.16.8 (t/unit/data/81, 82; t/unit/daemon/05; row written at the 0.16.8 walk, confirmed by the release manager on 2026-11-08 (ruling 182), with the SM1355 entry, which fires new-processing-of-restricted-data, confirmed contained by ruling 177): where the daemon does not run, a store nobody writes to keeps expired changes until its next write; the store is in the site's backups as the table is
Information disclosure | The offline kit's kept reads and queued changes in a browser (SM1396) shown to, or sent as, the next person at a shared device, or kept for nobody and sent as whoever signs in next | What is kept is stored under the owner label `?csrf=1` names (a hash of the login, on a site whose Odoo sign-in is the site sign-in), shown and sent only while that owner is signed in; nothing is kept with no owner; the kit's wrapper of the Odoo helper's sign-out empties that owner's kept reads; a queued change is sent once with its `Idempotency-Key`; no token, cookie or password is stored | 0.16.8 (t/unit/extensions/78; t/unit/odoo/28, 41, 63; row written at the 0.16.8 walk, confirmed by the release manager on 2026-11-08 (ruling 182), with the SM1396 entry, which fires new-processing-of-restricted-data, confirmed contained by ruling 177): a session that ends without the helper's sign-out leaves the kept reads under the owner's label, readable in that browser's storage by whoever uses its profile; a queued change waits for its owner by design; both are kept as built (ruling 183)
Spoofing | An extension's identity provider minting a session under another provider's id or a local name, outliving its provider, or handing a group that carries a capability (SM1369 X4, H-1) | Only core signs: `mint_provider_session` and `renew_provider_session` are the provider's only way to a session; the provider is read from the index and never from the cookie, whose `<id>=` prefix cannot be a local name; the extension must be on at every check; a group that carries a capability is dropped unless the provider declares `grants`, and a provider function that fails is no session | 0.16.9 (t/unit/extensions/80; row written at the 0.16.9 walk, confirmed by the release manager on 2026-11-10 (ruling 226), with the X4 entry, confirmed on 2026-11-10 (ruling 225)): a provider is the extension's own code under boundary 15's contract, not a sandbox
Spoofing | A forged, replayed or misdirected answer from an outside OpenID Connect provider (SM1351): a login-CSRF answer, a code started in another browser, an ID token for another issuer, client or time, a provider named inside another's family | A state in an HttpOnly, SameSite=Lax cookie must match the answer and name a single-use pending record that lasts ten minutes; the code is exchanged over TLS with PKCE (S256) and the client's secret; the ID token must name the configured issuer, this client (`azp` with several audiences) and the nonce sent, and not have expired; every call is https (http only to this host), follows no redirect, is capped at 256 KB and times out at 10 s; core refuses another extension's provider inside an instances provider's family | 0.16.9 (t/unit/extensions/170; row written at the 0.16.9 walk, confirmed by the release manager on 2026-11-10 (ruling 226), with the SM1351 entry, confirmed on 2026-11-10 (ruling 225)): the ID token's signature is not checked (ruling 185), so the trust rests on TLS to the token endpoint
Elevation of privilege | A provider's group claim making a manager here (SM1351, ruling 186): a group mapped to operators or any capability group, whoever controls that group at the provider | A person in no mapped group is not signed in and no account is made; the record's groups are re-read against the current map at every request; every sign-in and renewal writes a `login-grant` or `renew-grant` audit row naming the groups granted; only the operator saves a map entry whose target carries capabilities (ruling 214); the Sessions page can mark a session stale so the provider is asked again (`session-reauth`) | 0.16.9 (t/unit/extensions/170, t/unit/manager/582; row written at the 0.16.9 walk, confirmed by the release manager on 2026-11-10 (ruling 226), with the SM1351 entry, confirmed on 2026-11-10 (ruling 225) and ruling 186's first use): membership is read at sign-in only, so a person removed at the provider keeps the group until the session ends, is revoked or is marked stale; the map is for a provider whose membership the site controls
Spoofing | A passkey sign-in accepted for a signature the site did not ask for, one made for another site, a replayed or cloned answer, or a passkey planted in another person's account (SM1352) | A challenge is 32 random bytes, answerable for five minutes, issued for one purpose and spent by the first answer; the origin and the RP ID hash must be this host's and user presence and user verification both set; the signature is checked with the key and algorithm stored at enrolment over bytes the engine builds, a counter that does not advance is refused; the sign-in passes the password sign-in's address scope, rate limiter and account gates; a passkey is added only by its own account, and a manager can only wipe them all | 0.16.9 (t/unit/auth/107-109, t/unit/account/36; row written at the 0.16.9 walk, confirmed by the release manager on 2026-11-10 (ruling 226), with the SM1352 entry, confirmed on 2026-11-10 (ruling 225)): attestation is `none`, so the authenticator's make is not checked; the challenge directory holds at most 1000 for five minutes, so a flood can delay passkey sign-ins
Tampering | A web-push endpoint an account registered pointing the site at an internal address, or a notice's content leaving by a push or a webhook (SM1363) | An endpoint is stored only as https, 1024 characters at most, a bounded number per account, and at send passes `Fetch::is_safe_url`, follows no redirect and is read to 4 KB in ten seconds; a push carries no payload; the webhook body is the notice's kind, title, login and link, never its content; `webhook.per_hour` and `mail.per_hour` bound the sends; only the account adds or removes its own device | 0.16.9 (t/unit/notify/41, t/unit/account/38; row written at the 0.16.9 walk, confirmed by the release manager on 2026-11-10 (ruling 226), with the SM1363 entry, confirmed on 2026-11-10 (ruling 225)): a name that re-resolves between the check and the connect could still reach a private address, the window `Fetch` has
Information disclosure | An account's phone number leaving the site, or set for a stranger's (SM1363, ruling 196) | The number is carried in the webhook route's connector call alone, not in a push, a mail, the bell record or the log; the route reaches an account only where an operator set `notify_routes: webhook`, under its own bound and the connector's call record; the form is checked in the users tool | 0.16.9 (t/unit/notify/41, t/unit/account/39; row written at the 0.16.9 walk, confirmed by the release manager on 2026-11-10 (ruling 226), with the SM1363 phone entry, confirmed on 2026-11-10 (ruling 225), which fires new-processing-of-restricted-data): a member whose account was given the webhook route can set any number in the right form; the number is at rest with the rest of the record
Spoofing | An identity written into the data endpoint's environment, by the client or the web server or the process, believed by the endpoint's readers (SM297, boundary 2) | The endpoint holds the verified identity as a value (`local $Lazysite::Auth::Identity::HELD`), its readers are answered that and read nothing from `%ENV` while it is held, and it writes no `X-Remote-*` header; a session whose store cannot be read is refused 503 | 0.16.9 (t/unit/auth/177, t/integration/478, 479; row written at the 0.16.9 walk, confirmed by the release manager on 2026-11-10 (ruling 226), with the SM297 entry, confirmed on 2026-11-10 (ruling 225)): the manager API in the pool keeps its relay and the header contract until 0.17.0 (ruling 217)
Elevation of privilege | Code planted in a site's extensions directory run in place of an engine extension, on the shared container's read-only engine (SM1361, SM1369 X7) | On an engine carrying `SHARED-ENGINE` every extension is the engine's own copy, anything in the site's extensions directory is refused by name and named by `lazysite check`, a site payload module that an engine extension's lib holds is refused, and the marker is read from the engine's own root and never a site's | 0.16.9 (t/unit/extensions/130, t/tools/391, t/lint/391, 392; row written at the 0.16.9 walk, confirmed by the release manager on 2026-11-10 (ruling 226), with the SM1361 entry, confirmed on 2026-11-10 (ruling 225)): until n959 (SM1361 R1, 0.17.12, PENDING) every site in the container ran as www-data (ruling 210), so one site's process could read another's state and the separation was the engine's confinement of each request; since then each site is its own Unix user (rulings 359-362), and what is still shared is the SM1361 R1 entry's residual risk
Tampering | A remote system's answer writing columns of a table, rows another door could forge, or emptying the table (SM1364) | Only the one table that names a connector as its source is written by that connector's answer, through `import_rows`' coercion and all or nothing; mapped columns are refused at every write door; a row is removed only when the answer is a non-empty list, as a recorded, undoable change; the on-demand refresh needs `manage_data` and the connector's own callers rule | 0.16.9 (t/unit/data/110, t/unit/manager/512; row written at the 0.16.9 walk, confirmed by the release manager on 2026-11-10 (ruling 226), with the SM1364 entry, confirmed on 2026-11-10 (ruling 225), ruling 190): an operator who marks a sourced table `public: true` publishes what the source sends
Elevation of privilege | The root-run Hestia deploy (SM1427) writing outside the site, or acting on a site tree the site user owns: a registry entry built from the site's own files, one overwriting another site's, a claim link made for the wrong account, a `--all` naming sites the registry did not | The registry entry is built from the command line's USER and DOMAIN alone, written only when none exists (a test, then a temporary file moved with `mv -n`); `install.pl --site-url` and `setup-sysop` run as the site user through `sudo -u`, not as root; `--sysop` and `--channel` are checked before anything is touched; the claim link is `setup-sysop`'s single-use, 24-hour link; `upgrade --all` still skips a site whose `update_policy` is not `auto` | 0.16.10 (t/tools/624, 625, 627; row written at the 0.16.10 walk, confirmed by the release manager on 2026-11-10 (ruling 233), with the walk's entry and the claim-link residual risk, SM1429): the claim link is printed to the terminal of whoever runs the deploy (the summary says it is a credential for 24 hours); USER and DOMAIN are validated, USER against Hestia, before anything is touched
Elevation of privilege | A deny rule that names an address profile the store lacks, which excludes nobody and says so only in a log line; an allow rule that names one, which admits nobody; a profile deleted while a rule names it (SM1139's accept-with-warning, SM1141's force) | A rule, a group's address limit and a page's `addresses:` / `addresses_deny:` are refused at every door when they name a profile the store does not hold, naming it, with nothing written; the names a rule already carries are checked on its next save; a profile a rule names cannot be deleted, at any door, with no force; a store that cannot be read refuses and is named (ruling 206); `lazysite check` names a rule or a page already on disk that names a missing profile | 0.16.11 (t/integration/730 and 731, t/unit/mcp/489 and 490, t/unit/users/548 and 53, t/unit/manager/974; row written at the 0.16.11 walk, SM1436, confirmed by the release manager on 2026-11-11 (ruling 237), with the SM1435 entry): a rule or page saved before 0.16.11 that names a missing profile stands until it is changed, a file edited on disk outside a door is not refused, and the runtime's treatment of an unknown name is unchanged
Elevation of privilege | A full backup restored by `install.pl --restore-full` (SM1439): a tarball bringing code, modes or an owner of its own, or a restore leaving a site that does not serve | The restore is a system-user operation (a full backup carries the auth secrets; no manager or network door); every file of code it writes, every mode and the group come from the release it runs and the operator's `--serving-group`, the extraction takes no owner or mode from the archive (`--no-same-owner`, `--no-same-permissions`) and vets member names for `..`, an engine that cannot be laid refuses before anything is extracted, and the install state is written from what was laid | 0.16.12 (t/tools/628; row written at the 0.16.12 walk, SM1441, confirmed by the release manager on 11 Nov 2026 (ruling 243), with the SM1439 entry): a backup holding `lazysite/`, `lazysite/auth` or `lazysite/forms` as a symlink is refused before anything is made (t/tools/628), and the backup is still written inside the docroot (SM602)
Denial of service | A full backup taken in a detached worker that outlives its request, started again and again, or never ending (SM1446, ruling 248) | The worker is the request's own code under the same unix user, with no new action: starting one is `manage_config` (cookie) only; a second full backup is refused while a live pid marker under six hours old names one in progress (409, naming the running file); the worker holds no input after the request, its stdin, stdout and stderr are /dev/null, it ends with `_exit`, and a backup it does not finish is listed as unfinished and never restored | 0.17.0 (t/unit/manager/977; row written at the 0.17.0 walk, SM1448, confirmed by the release manager on 12 Nov 2026 (ruling 251)): one residual, that two starts in the same instant can both pass the check (it reads the markers before the claim is made), so two tars can run at once; and a worker still running after six hours is no longer counted as in progress
Tampering | A WebDAV request making folders in the private store (SM1679), now that a file a rule holds back may be created in a folder only the docroot has: by whom, which folders, and a link planted in the store turning the folder chain, and the file written after it, into folders and a file in another directory or another site's tree | Only a caller whom the path's rule lets write reaches it (the authorisation runs first), and only the chain of a parent the docroot already holds, confined to the docroot, with no `.`, `..` or empty segment. The chain is made one segment at a time with `lstat` (`Private::safe_mkpath`, the installer's rule, SM268 H5): a link or a file at any segment is refused with a fixed 403 and nothing is written, a dangling link included, and the real path of the folder must lie inside the real store root before anything is written. `Private::_mkpath` sends every folder inside the store to the same walk (`move_in`, `_merge_in`, the other movers), and so does the manager's `_mkpath_checked` (save, mkdir, copy, move), for a folder that exists as much as for one it makes. One check (`_leaf_link_refusal`) refuses a link AT the name for PUT, MKCOL, the destination of COPY and MOVE (files and collections) and LOCK-create, in both trees, dangling or not; `move_in`, `move_out` and the manager's copy refuse one too. The temp files of the PUT, of the rule store (`acls.json.tmp.<pid>`) and of the manager's text and binary save (`<name>.<pid>.tmp`) are opened O_EXCL and O_NOFOLLOW after a stale name is removed. The manager's text save, binary save and move refuse a link, dangling or not, at a name in the store (in the docroot a manager save replaces a dangling link and writes through a live one, as before). A PUT through an ordinary in-docroot link, 204 and a write of the target on 31ce57498, answers 403. A parent in neither tree is still 409 | Next release (t/unit/dav/41, 44, t/unit/lib/1695): a PUT refused after the chain was made (a body too large, a refused page) leaves the empty folders in the store, outside the document root, serving nothing; the store root itself may be a link the sysop made (resolved once, and what is made under it is confined to it); the backup restore, site packages, protected history, handlers and the bundle and site-create tools still make store folders with `make_path`, and the pid-named temp files of other writers (Backups, Connectors, Upload, Extensions, Themes, Notices, PageCopy, the lock file) open plainly; the manager, the control API and MCP handle docroot links differently from WebDAV (SM1690, candidate, no code); PROPFIND Depth 1 shows an excluded caller the name and the size of a governed file and of a link to it, as on main; a store folder the engine cannot write answers 500
Elevation of privilege | An access rule looked up under the path as the request spelt it (SM1680): `pub//bp.txt` and `pub/./bp.txt` are the file `pub/bp.txt` to the file system, but the rule is keyed `pub/bp.txt`, so a caller the rule excludes could overwrite the file (a 201 where the plain path answers 403), read it where the rule hides it, and a held-back file written by a caller the rule permits could land in the document root, public, where a draft is meant to be served to no one; the same through a symlink in the docroot to a folder that holds a rule (`lnk/bp.txt`), which WebDAV keyed as `lnk/bp.txt`; and a rule the store holds under a non-canonical key (`pub//keyed.txt`, as the old manager wrote it), which governed nothing, so its file was open to read and overwrite | WebDAV refuses a `.` segment or a doubled slash in the path and in a COPY or MOVE Destination (400, as `..` is) in `sanitise_path`, before any rule is looked up or any file touched; the manager's `validate_path` collapses doubled slashes and `.` segments first, so the control API, MCP's file tools, `acl-set` and `acl-get` key by the one canonical path. Leading and trailing slashes were already the same path. WebDAV derives the rule key from the real location of the parent folder (`Acl::real_rel_key`, as the manager derives it) for the path and for the Destination, so a symlinked folder is no second key; a link at the name itself is SM1679's leaf check for a write, and on WebDAV, for every verb, a link at the name (to a file or a chain of links) is ruled by its own name AND by every file it leads to, hop by hop (`_link_governor_keys`), refused if any one refuses; DELETE of a link removes the link, never the target (on 31ce57498 it removed the governed file), MOVE of a link moves the link, and a link to a file outside the docroot is refused. The rule store is read canonically (`Acl::canonical_acl_map`, and the processor's own copy): an old key governs its file again, the next write stores canonical keys, `acl-remove` takes a rule under any spelling, two keys that become one are merged by the more restrictive outcome (draft if either; each allow list the intersection; deny addresses the union), and a pair with no common outcome refuses the path to every caller and stays as the two stored rules through later writes of the store until an operator removes or resets the key; `lazysite check` names such keys and the pair. The engine's page lookup for reads did not serve a held-back page under any of these spellings (tested, unchanged) | Next release (t/unit/dav/43, t/unit/manager/2700): a path that differs only by case or a trailing dot is a different file on a case-sensitive file system, so it reaches no rule's file; a case-insensitive file system under the docroot is not supported and was not measured; on the manager, the control API, MCP and the engine's page read a rule keyed only on a link's own name (hand-written; `acl-set` keys the target) is not asked, the target's rule alone decides, and they follow a docroot link to a folder outside the docroot, where WebDAV refuses (SM1690, candidate, no code), the same on main; a fresh `acl-set` over a conflict stores the marker's owner and `draft true`, so only the admin can read or remove a conflict pair; the readers of `acls.json` read it through `load_acls` (data-table access, the manager) or only test that it exists (domain rewrites, the front door)
Denial of service | An account that may set a rule choosing a path with a non-ASCII character (SM1681), so that the rule store was written in a form that does not decode and every WebDAV path, manager read and rule change was refused | The store keeps names as UTF-8 text and a key that is not valid UTF-8 refuses the write before the file is touched; every lookup and every rule write asks for the one canonical key (`_acl_norm` makes a path sent as characters, by MCP or a JSON body, the UTF-8 bytes the store holds; the processor's lookups do the same), and `acl-set` on a path that is not valid UTF-8 says so and writes nothing; a store that does not decode is still refused by every door and never opens (ruling 206), so the fault could lock paths but never open one | Residual: a store already damaged by an earlier version is repaired from the command line; readers that decode the file themselves were not measured with a non-ASCII path
```

## Five priority entries (from the review)

1. **Forged trust headers** - the top spoofing risk; mitigated only if the
   edge strips `X-Remote-*`. Ship-time obligation, config-verified.
2. **Hostile `layout.tt` = code execution surface** - `EVAL_PERL=0` plus the
   manage_layouts capability boundary; a layouts partner is trusted by design.
3. **Secrets under the docroot** (HMAC secret, TOTP seeds, password hashes) -
   directory denial + mode; TOTP-at-rest is the known L2 gap.
4. **Partner write-boundary bypass** - capability map + per-file ACLs keep a
   token client off manager actions and others' files.
5. **CGI-fork DoS** - rate limiting + size/stream bounds today; a global
   concurrency cap and a capacity test are held pre-launch items.

## ASVS status (L1 baseline)

Met: session management (HMAC cookie, SameSite, HttpOnly, expiry), password
storage (salted sha256-iter, legacy auto-rehash), access control (groups-only
capabilities + per-file ACLs), input validation (path traversal, SSRF, header
injection, open redirect, upload validation - all in security.md), CSRF (HMAC
token on manager writes), security headers, logging.

Open (tracked): TOTP-seed at-rest encryption (L2); a documented pen-test
against this model (held pre-launch, review D6); a dependency CVE check (held,
review D6). See `docs/review/2026-07-01-eight-dimension/` and
`docs/review/2026-07-01-eight-dimension/90-prelaunch-operational-holds.md`.

## Significant-change assessments

The pentest gate (declared with a dated deferral waiver in
`docs/adr/0007-pentest-deferral.md`) fires ahead of schedule on significant
change unless a recorded assessment finds the change contained. This register
is that record - one dated entry per fired trigger, auditable per the
framework's letter. Verdict "accepted" means: contained, compensating
controls sufficient, no ahead-of-schedule engagement required. Entries for
changes shipped before this register existed are marked retrospective.

### 2026-07-10 (retrospective) - SM070/071/072: WebDAV, theme/layout management, self-service credentials

what changed
: the `/dav` endpoint (Basic over TLS), staged theme/layout authoring with a
  delegated sub-user model and pairing-key -> token lifecycle, claim links,
  TOTP MFA, account expiry - new external interfaces and new authentication
  methods (shipped pre-0.5.x; assessed retrospectively).

threat delta
: Spoofing, Tampering, Elevation of privilege, Information disclosure.

controls
: The detached pruner calls setsid, points stdin and stdout at /dev/null and stderr at `lazysite/logs/odoo-prune.log` (mode as the logs directory's; it holds one line per pass, the entries removed and the milliseconds, and the error line of a failed pass), closes every other inherited descriptor except the stamp's lock, so it holds no connection, cookie or request body, and leaves with `_exit`; the double fork leaves no zombie. groups-only capability model (ADR 0001/0003), per-file ACLs, token `%need`
  map, `EVAL_PERL=0` on layouts, rate limits, single-use hashed claims; all
  folded into the STRIDE table above. Batch-1 hardening (bdb4c86): the six
  `:utf8` readers of `user-settings.json` re-paired to `:raw` so the account
  gates (disabled/expired/MFA) cannot fail open on non-ASCII bytes.

residual risk
: a layouts-capable partner is trusted by design; TOTP seeds at rest (L2 gap).

verdict
: accepted.

### 2026-07-10 (retrospective) - SM128: bad-URL auto-blocker (shipped 0.5.41, default on)

what changed
: a new enforcement surface with persistent blocking state on the anonymous
  request path - scanner-probe detection per source IP, 403 at threshold.

threat delta
: Denial of service (mitigation added, plus a new self-DoS surface),
  Tampering (the counter store).

controls
: keyed on `REMOTE_ADDR` only (not client-suppliable headers), list/unblock
  gated on `manage_config`, auto-blocks audited.

residual risk
: store fails open (corrupt counter file disables the blocker - consistent
  with the availability posture); behind a front proxy that leaves
  `REMOTE_ADDR` as the proxy address, a threshold hit blocks all visitors -
  deployment note for non-Hestia fronts.

verdict
: accepted.

### 2026-07-10 (retrospective) - SM136: notify-xmpp (shipped 0.6.2)

what changed
: XMPP notice delivery via `Net::XMPP` - a new dependency with authentication
  logic (the framework-named trigger, verbatim), a new outbound interface, and
  a new stored credential class (the per-site XMPP account password in
  `lazysite/notify-xmpp.conf`).

threat delta
: Information disclosure (credential at rest, notice content in transit),
  Spoofing (the XMPP account).

controls
: credential file WebDAV-denied and web-denied; password never shown back;
  TLS on by default with peer verification (`XML::Stream` 1.24); delivery
  lazy-loaded, best-effort, time-boxed (`alarm 15`); CR/LF stripped from
  notices. Batch-1 fix (bdb4c86): password-carrying extension configs are now
  chmod 0660 on save, and `notify-xmpp.conf` + `forms/smtp.conf` joined the
  `lazysite-check` secrets probe (world-access FAIL, `--fix` repairs).

residual risk
: authenticated outbound egress to the configured XMPP host; `Net::XMPP` in
  the SBOM/CVE surface (declared in `sbom-deps.json`).

verdict
: accepted.

### 2026-07-10 (retrospective) - SM137: SMTP password + staged validation (shipped 0.6.3–0.6.4)

what changed
: a stored SMTP password (new credential class) in `lazysite/forms/smtp.conf`,
  and a manager-driven staged connection check (DNS/TCP/TLS/auth) against the
  saved settings.

threat delta
: Information disclosure (credential at rest), Spoofing/SSRF-shaped probe
  (operator-driven TCP connect to an arbitrary configured host:port).

controls
: `smtp.conf` inside the 02770-checked `forms/` directory, WebDAV-denied by
  name, never returned to the UI; `resolve_password` shared by delivery and
  validation; the Validate action is cookie-only manager-gated, never sends
  mail, is time-boxed, probes plain-first; pinned by
  `t/unit/forms/05-smtp-validate.t`.

residual risk
: the SSRF-shaped validate primitive - acceptable at manager trust, recorded
  here.

verdict
: accepted.

### 2026-07-10 (retrospective) - SM140: first-party access log (shipped 0.6.8–0.6.9)

what changed
: a new data classification processed - visitor behavioural records, written
  anonymised to `lazysite/logs/access-YYYYMMDD.jsonl` and read by the
  analytics/export layer.

threat delta
: Information disclosure (visitor privacy), Repudiation (the log doubles as
  the availability record - see `docs/RELIABILITY.md`).

controls
: anonymise-at-write (keyed HMAC, daily-salted, truncated to 16 hex; the IP
  itself never written); log-injection defence (control chars stripped,
  length-capped, JSON-escaped); 90-day prune; `first_party: off` switch;
  recording can never break serving. Batch-1 fix (bdb4c86): the HMAC now
  keys on a persistent random salt (`lazysite/logs/.access-salt`, 0660),
  closing the empty-`.secret` brute-force corner on never-authed sites.

residual risk
: the anonymised log is group-readable on multi-user hosts (0664 under
  02775) - acceptable given anonymisation.

verdict
: accepted.

### 2026-07-10 - SM142: persistent runtime, dual-mode FastCGI accept loop (shipped 0.7.1)

what changed
: the processor gains a persistent execution mode - a long-lived worker
  servicing the anonymous request path from a FastCGI accept loop, prefork
  via `FCGI::ProcManager` - introducing the cross-request state-bleed risk
  class that per-request CGI made structurally impossible, plus two new
  (lazily required) dependencies.

threat delta
: Information disclosure / Tampering (request state leaking into a later
  request in the same worker), Denial of service (a wedged or leaking
  worker now affects subsequent requests).

controls
: per-request state reset shared by both paths (`handle_one_request`:
  `reset_request_state` + the die-guard; `local %ENV` isolates request
  environment); state isolation across consecutive requests pinned over the
  real FCGI protocol (`t/lib/MiniFcgi.pm`); worker recycling
  (`LAZYSITE_FCGI_MAX_REQUESTS`, default 500); an unhandled render error
  answers a clean 500 and the loop continues; plain-CGI invocation stays
  byte-identical. The auth wrapper is deliberately NOT pooled: the
  trust-header enforcement point keeps its per-request exec design, and in
  the shipped vhost template only cookie-less visitor traffic reaches the
  pool socket - the pool is anonymous by design.

residual risk
: `FCGI`/`FCGI::ProcManager` join the SBOM/CVE surface (declared in
  `sbom-deps.json`); a missed reset in future request-scoped state is the
  standing risk class - mitigated by the shared reset helper and the
  state-isolation test pattern, not eliminated.

verdict
: accepted.

### 2026-07-10 - SM139: packaged distribution - debs, host CLI, root-run integrator (shipped 0.7.2)

what changed
: a new distribution surface: `lazysite-common` + `lazysite-hestia` debs,
  the `lazysite` host CLI, a root-owned host registry and pool-config area
  under `/etc/lazysite/`, the root-started pool launcher
  (`lazysite-pool.pl` via the `lazysite@` systemd template unit), and
  `lazysite-hestia-domain` - a root-run-by-design panel integrator.

threat delta
: Elevation of privilege (root-run integrator; root-started launcher on the
  request path), Tampering (registry entries and pool configs as root-owned
  inputs to privileged code).

controls
: the SM139 principle enforced in code, not convention - `provision` and
  single-site `upgrade` refuse to run as root; `upgrade --all` drops to each
  site's owner via `sudo -n -u` per site; the pool launcher refuses
  `USER=root`, drops privileges before exec and verifies the drop stuck (no
  root remains in the request path); the integrator's root pass is bounded
  to domain layout/ownership, with every site-tree write behind
  `sudo -n -u <panel-user>`. Domain names are validated to the hostname
  alphabet before becoming file names, path components or unit instances;
  `--force-security` is honoured only when the payload manifest declares
  `"security_critical": true`. Invariants pinned by `t/tools/29-cli-fleet.t`
  and `t/tools/30-hestia-pkg.t` (incl. the FallbackResource-to-auth contract
  and the socket convention in the shipped templates).

residual risk
: the integrator and launcher run as root by design (bounded, reviewed
  paths); `/etc/lazysite/` is a root-owned admin surface - a compromised
  root already owns the host; correct `sudo` availability is a host
  dependency (`sudo -n` fails loudly, never prompts).

verdict
: accepted.

### 2026-07-10 - SM141: session registry + revocation (unreleased, on main)

what changed
: an auth-path change: the session cookie payload gains a random session id
  (`user:ts:sid:groups`), login writes an advisory session registry
  (`lazysite/auth/sessions.jsonl`), cookie verification gains a revocation
  check (`lazysite/auth/revoked.json`: sids + per-user `not_before`), and
  three new manager API actions (`sessions-list` / `session-revoke` /
  `user-revoke`) drive the new Sessions page.

threat delta
: Information disclosure (session metadata at rest: user, IP, sanitised UA),
  Tampering (two new files consumed by the auth path), Denial of service
  (a corrupt revocation file on every cookie check), Elevation of privilege
  (the revocation actions themselves).

controls
: signed cookies remain the sole source of authentication truth - the
  registry is advisory listing metadata, never consulted to authenticate;
  revocation is enforced at the single enforcement point (cookie
  verification in the auth wrapper; the processor keeps trusting only the
  wrapper's `X-Remote-*` headers); both files live in the web-denied,
  WebDAV-denied `lazysite/auth/`; the registry is loss-tolerant (a write
  failure never blocks login), UA-sanitised and 24-hour self-pruning; an
  absent `revoked.json` costs one stat and a corrupt one fails open with a
  loud WARN (no lockout, consistent with the availability posture); the
  actions are `manage_users`-gated, cookie-only (not in the token `%need`
  set), and revokes are audited with sid-prefix/username targets;
  `lazysite-check` probes both files alongside the secrets. Tests:
  `t/unit/auth/12-session-registry.t`, `t/unit/manager/24-sessions.t`.

residual risk
: fail-open on a corrupt `revoked.json` trades containment for availability
  (loudly logged); legacy pre-sid cookies cannot be listed or revoked
  individually - only per-user `not_before` or secret rotation reaches them,
  until they age out at 24 h.

verdict
: accepted.

### 2026-07-10 - SM085 phase 1: content history - git execution on the write path (unreleased, on main)

what changed
: an opt-in per-file version history: enabling (`git_history: enabled` +
  `git-init`) puts the docroot under git with the repository at
  `lazysite/git/`, and every content write (manager, WebDAV, MCP, uploads,
  nav/config saves, backup restores) invokes the `git` host binary to
  auto-commit. New attack surface: subprocess execution with
  attacker-influenced arguments (paths, commit messages, usernames) on
  every write; historic content exposure through the new `git-history` /
  `git-show` / `git-restore` actions; and a repository whose future remote
  sync (the git-sync extension follow-up) must never carry a secret.

threat delta
: Elevation of privilege / Tampering (command construction on the write
  path), Information disclosure (a leaked repo would expose the whole
  content history; history reads bypass "the file was edited since"),
  Denial of service (git failures on the save path).

controls
: every git invocation is LIST-FORM exec (`open '-|'` on an argument list -
  no shell anywhere; messages/paths/authors can never be interpreted);
  shas are validated against `/\A[0-9a-f]{7,40}\z/` and paths
  traversal-checked (no `..`/absolute/option-shaped segments) before any
  git call; the author string is stripped to a safe alphabet. GIT_DIR
  lives inside the protected `lazysite/` tree - no `.git` under a served
  path (and the processor/DAV deny lists refuse `/.git` anyway, defence in
  depth). The `info/exclude` written at init keeps secrets and personal
  data out of the history (`lazysite/auth/`, `lazysite/forms/`,
  `notify-xmpp.conf`, logs, the CSRF secret) - asserted literally in
  t/unit/lib/15-git.t and probed by a `lazysite-check` FAIL when
  `lazysite/auth` is not excluded. History reads run behind the same path
  validation, deny lists and per-file ACL read gate as `read`; restore
  routes through `action_save` (locks, ACLs, audit, cache invalidation) -
  no divergent write path. Token gating: reads/restore `manage_content`,
  init `manage_config`; restore and init are audited. All git work is
  eval-guarded: a git failure WARNs and the save proceeds (availability
  posture).

residual risk
: the repo doubles content at rest under `lazysite/git/` (0770, probed);
  a manage_content token may read any non-ACL-restricted file's history,
  which mirrors its live read grant; remote-sync risk is deferred to the
  git-sync extension's own assessment.

verdict
: accepted.

### 2026-07-10 - SM085 phase 1 (sync half): git-sync - egress to an operator-configured remote (unreleased, on main)

what changed
: the `git-sync` extension (opt-in) pushes/pulls the content history to a
  remote the OPERATOR configures, with a stored credential. New surface:
  outbound network connections from the site host to an
  operator-controlled address (git-over-https/ssh egress); a long-lived
  access token at rest in `lazysite/git-sync.conf`; a pull path that
  rewrites the worktree from remote-supplied content outside the normal
  save path; and a request-supplied action parameter (the
  keep_mine/take_theirs choice) reaching a child process.

threat delta
: Information disclosure (the token; the history leaving the host;
  SSRF-shaped abuse of the remote address), Tampering (remote-supplied
  content applied to the worktree; argument injection through the URL or
  branch), Repudiation (sync outcomes must be attributable).

controls
: remote address shape-validated before any git call - `https://host/path`
  (no userinfo), `git@host:path` or `ssh://` only; `javascript:`, `file:`,
  other schemes, option-shaped strings and shell metacharacters refused;
  branch name regex-validated. The token is never on a command line (no
  `ps` exposure), never in the stored remote URL or git config, and not in
  the askpass helper either: it travels in the process environment
  (same-uid visibility only) and git reads it via a transient 0700
  `GIT_ASKPASS` helper under the never-served `lazysite/git/`, removed
  after every action; `GIT_TERMINAL_PROMPT=0` + ssh BatchMode fail closed.
  `git-sync.conf` is 0660 (password-field rule) and on the never-versioned
  exclude list (init + self-heal before every sync + a `lazysite-check`
  SECURITY FAIL), so the pushed history cannot carry it - and the phase-1
  exclude list already keeps every other secret out of what egresses. The
  choice parameter is validated against the descriptor's declared ids in
  the manager AND re-validated in the extension; all git execution stays
  list-form via `Lazysite::Git::run_git`. Pull applies only fast-forwards
  or explicit `-X ours/theirs` merges, each behind a prerestore safety
  snapshot; a failed merge is aborted (worktree unchanged). Push never
  forces. Outcomes are audited (`extension-action git-sync (push|pull
  choice)`) and logged; raw git stderr goes to the server log, never to
  the operator response.

residual risk
: egress destination is operator-chosen by design (an operator could sync
  the content tree to any reachable git host - equivalent to their
  existing download rights); the token is recoverable by anything running
  as the site uid while an action runs; content pulled from the remote is
  trusted as operator content (same standing as a WebDAV write; the
  processor's normal escaping applies at render).

verdict
: accepted.

### 2026-07-18 - SM165: domain-owned access-control model (0.7.26)

what changed
: access confinement moved from a per-user/per-group `dav_scope` to a
  domain-owned model - each domain names `allowed_groups` (who may manage it)
  and `locked_users` (accounts confined to it), resolved through
  `Lazysite::Auth::DomainAccess` and the shared `resolve_user_scopes` (domain
  access intersected with the sub-user ceiling up the `created_by` chain). A
  new authorisation surface enforced on the manager UI, control-API token, MCP
  and WebDAV.

threat delta
: Elevation of privilege, Information disclosure.

controls
: a `DENY_ALL_SCOPE` sentinel so a locked user with no allowed domain is
  denied everywhere (never silently unconfined); scope intersection up the
  created_by chain so a sub-user can never out-reach its creator; enforcement
  code unchanged (only the SOURCE of `dav_scopes` moved). Verified by
  reproduction and `t/unit/lib/20-domain-access.t` (deny-all, empty allow-list,
  lock-narrowing, disjoint-intersection -> deny-all).

residual risk
: operators define the domain->group mapping; a misconfiguration is an
  operator error, not an engine bypass.

verdict
: accepted.

### 2026-07-18 - SM175: content history follows renames (0.7.26)

what changed
: git-backed content history now records renames as first-class moves (a
  `Lazysite-Renamed-From` commit trailer) and walks an incarnation-bounded
  lineage, so history follows a move but a delete truly ends the thread (a
  later file at the same path cannot inherit the deleted one's timeline). Adds
  `commit_move` on the git write path.

threat delta
: Information disclosure (history leakage across a delete/recreate).

controls
: the lineage walk follows explicit trailers (not git's `--follow` heuristic,
  which was shown to leak across delete/recreate) with a cycle guard and clean
  limit handling; the git write path keeps the existing `EVAL_PERL=0` /
  checked-write posture; the `18-git-guarantee` HOOK_RE covers `commit_move`.

residual risk
: none beyond the existing content-history trust model (an operator with
  content access already sees all versions).

verdict
: accepted.

### 2026-07-18 - SM179: multilingual language sets + engine i18n (0.7.27-0.7.28)

what changed
: a new content-partner-controllable input surface - a page's front-matter
  `lang:`, per-host `lang`/`lang_group` conf/`domain-set` keys, per-language
  content roots, `json:` content-root resolution, layout `strings/<lang>.json`,
  an engine i18n layer (`lazysite/i18n/<lang>.json`), and the `lang-status`
  control-API action.

threat delta
: Tampering (stored XSS / header injection), Information disclosure, path
  traversal.

controls
: `Lazysite::I18n` fails closed to English on any miss and never affects an
  auth decision; the i18n/lang file paths are lang-code validated (no
  traversal); `json:`/content-root resolution stays confined under the docroot
  (SM151); the 404 fallback HTML-escapes the request URI; `lang`/`lang_group`
  are validated at `domain-set`/`domain-add` and CR/LF-guarded (F6.11);
  `lang-status` is a read-only report gated on `manage_content`. FIXED during
  this assessment (F6.10, serious): the front-matter `lang:` flowed unescaped
  into `<html lang>` and `Content-Language` - now sanitised at the render point
  to a bare tag (`s/[^A-Za-z-]//g`), with regression test
  `t/integration/26-lang-injection.t`.

residual risk
: none identified after the F6.10 fix; the cross-host page cache is host-keyed
  (no cross-host poisoning).

verdict
: accepted (contingent on the F6.10 fix, which shipped in this cut).

### 2026-07-18 - raw/api script-capable content_type refusal (0.8.0)

what changed
: mechanical enforcement of ADR 0006. A `raw:`/`api:` page is served
  verbatim, with no layout and no output escaping, but a content author could
  set `content_type: text/html` (or `application/xhtml+xml`, `image/svg+xml`)
  and thereby have arbitrary page content executed as script in every
  visitor's browser - a stored-XSS vector that a `manage_content`-only
  delegate (who cannot author layouts) could reach. ADR 0006 had stated this
  was "enforced editorially, not mechanically"; a live-authoring review showed
  editorial-only is insufficient once content authorship is delegated.

threat delta
: Tampering (stored XSS) via the content-authoring surface, under the
  content/layout capability split (SM082).

controls
: at serve time (`peek_content_type`, the single content-type choke point for
  both the process and cache-serve paths) a raw/api page declaring a
  script-capable type is downgraded to `text/plain; charset=utf-8` and the
  attempt is logged (WARN). Combined with the `X-Content-Type-Options:
  nosniff` header the response already carries, the browser cannot execute or
  MIME-sniff the body back to HTML. Safe data artifacts (JSON, CSV, XML,
  plain text, images, PDF) are unaffected. Regression test
  `t/integration/27-raw-content-type.t`; authoring docs (raw-mode, frontmatter,
  ai-briefing-authoring) rewritten to use data examples and to state the
  refusal. Genuine HTML/SVG belongs in a layout (which escapes content) or a
  static file served by the web server.

residual risk
: none identified; HTML still reaches visitors only via a layout (escaped) or
  a web-server-served static file, neither of which passes through raw/api.

verdict
: accepted; closes the last serious finding from the 0.8.0 eight-dimension
  audit's security dimension (D6).

### 2026-07-19 - adversarial security-testing breadth pass (0.8.0)

what changed
: a breadth pass over the manager / MCP / control-API / WebDAV authorization
  surface before certifying the stable line. Motivated by the trust-gate gap
  (a sibling CGI consumed an identity header the processor gated) - the concern
  being that per-action negative tests leave structural gaps no single test
  guards. Two hardening fixes and a set of guarantee + negative tests.

threat delta
: Elevation of privilege (an ungated action, a channel-divergent capability
  gate, a write-guard bypass, a dropped dav_scope, a confused-deputy delegate,
  a crafted-backup auth overwrite), Tampering (path traversal), Denial of
  service (a fail-closed rate limiter).

controls
: fixes - backup restore now excludes `./lazysite` on extraction (a crafted
  content tarball cannot overwrite the auth/config namespace to escalate);
  `session-revoke`/`user-revoke`/`key-revoke` are forced to POST so the
  method-keyed CSRF gate covers them by construction. Structural guarantee
  tests (fail the build on drift): `14-capability-gate-guarantee` (token
  default-deny; every action classified/gated; cookie<->token capability
  parity), `15-write-guard-parity` (every write channel routes through the path
  guard), `16-scope-enforcement-guarantee` (dav_scope enforced on every
  channel). Negative tests: `40-subuser-escalation` (delegate confused-deputy
  confinement), `42-path-traversal-sweep` (every path-taking action), and
  `04-login-rate-failopen` (the rate limiter fails open, not closed). The
  existing trust-gate (`13`) and forged-identity (`39`) tests remain.

residual risk
: deferred as a 0.8.1 fast-follow (not gating this cut): a cross-site token
  parity test (tokens verify per-docroot, so cross-site is already structurally
  blocked) and an SSRF review of the `domain-check`/preview fetch paths. No
  open finding.

verdict
: accepted; the manager/API authorization surface now has structural backstops
  against the whole class the trust-gate gap belonged to.

### 2026-07-19 - 0.8.1 fast-follow: SSRF guard, tenant-token isolation, SM127 fix

what changed
: the two 0.8.1 items deferred above, plus a control-API/MCP regression the
  0.8.0 upgrade surfaced.

threat delta
: Server-Side Request Forgery (domain-check outbound probes), tenant
  cross-talk (a token used against another site), and an availability/usability
  regression on the token path (introspection + agent accounts wrongly refused).

controls
: (1) SSRF - `domain_check` (manage_domains) opens outbound TLS + HTTPS
  connections to a caller-influenced host. It now refuses the probes unless
  EVERY resolved address is public (`_ip_is_public`: blocks loopback, RFC1918,
  169.254/16 incl. the cloud metadata endpoint, CGNAT 100.64/10, IPv6
  ULA/link-local, v4-mapped equivalents, unspecified/reserved). Keying on the
  RESOLVED IPs closes the DNS-rebinding path and IP-literal/`localhost` hosts
  alike (both pass `_valid_host`). `domain-preview` shells the processor
  server-side and makes no outbound request. Test
  `t/unit/manager/44-domain-check-ssrf.t` (network-free via the resolve/tls/
  fetch hooks) asserts no connection is attempted for any internal range and
  that a public host is still probed. (2) Tenant isolation - a token is a
  credential in one site's per-docroot auth store, so it cannot authenticate
  against another site's docroot; pinned end-to-end by
  `t/unit/manager/45-cross-site-token.t`. (3) SM127 fix - see the commit; the
  manager-UI-remote gate now blocks only accounts that can ACTUALLY use the
  interactive UI (`manager_ui && ui`) and never blocks introspection, restoring
  the documented capability-based token contract for agent accounts.

residual risk
: none identified. The SSRF guard blocks by default; a self-hosted install
  whose legitimate domains resolve to RFC1918 would see domain-check refuse the
  reachability probes - acceptable (that deployment does not use public DNS/TLS
  checks), and revisitable behind a config opt-out if a real deployment needs it.

verdict
: accepted.

### 2026-08-11 - SM279: the retired group `dav_scope` is refused and reported

what changed
: the SM165 migration above moved confinement to the domain-owned model in
  0.7.26 and did not withdraw the mechanism it replaced. `group-set GROUP
  dav_scope PATH`, the per-account redirect that pointed at it, and
  `partner-create --scope` all kept accepting a value that
  `resolve_user_scopes` had stopped reading. Every release from 0.7.26 to
  0.10.6 stored those values and enforced none of them. The writers now
  refuse (clearing a stale value is still allowed), the dead resolvers
  `group_scopes` / `group_home_domain` and their module-free processor copies
  are deleted, and `lazysite-check` reports any group still carrying the field
  as a FAIL.

threat delta
: Elevation of privilege - specifically, a confinement an operator believes
  is in force and which is not. No enforcement path changed; nothing that was
  confined becomes unconfined.

controls
: refusal at the writer rather than a deprecation notice, so the false
  affordance cannot be exercised at all; `partner-create --scope` refused
  BEFORE the account is created, so a partner is never half-provisioned by a
  flag that would do nothing; the check reports and `--fix` deliberately does
  NOT clear, because the stale value is the only remaining evidence that
  somebody relied on it and clearing it would destroy that evidence while
  leaving the account unconfined. Verified by
  `t/unit/users/26-group-scope-retired.t`, every assertion confirmed failing
  against the pre-fix tools.

residual risk
: any site that set a group `dav_scope` between 0.7.26 and this release has an
  account that is not confined as intended, and this release detects that
  rather than repairing it - repair is an operator decision about which domain
  the group should own. `t/unit/manager/30-dav-scope.t` lost its
  `group_scopes` block: it had been testing dead code since 0.7.26 and reading
  as coverage.

verdict
: accepted.

### 2026-08-13 - SM286/SM293: protected content leaves the document root, and the front door

what changed
: two changes to the same question - where restricted content lives, and what
  decides whether a request reaches the engine. Both shipped in 0.10.7-0.10.8
  and both fire a trigger in `docs/adr/0007-pentest-deferral.md`.

  **New processing of restricted data (SM286).** Protecting a path now MOVES
  its content out of the served tree into a private store beside the docroot,
  `dirname(docroot)/basename(docroot)-lazysite-private`. Previously the content
  stayed in the document root and was protected by an access decision the
  engine made on request; now the engine is the only thing that can reach the
  bytes at all. The store is named for the docroot so two sites under one
  parent can never share one, and `Lazysite::Private` holds an invariant that
  content is in exactly one tree - the failure direction is "not moved", never
  "in both".

  **New external interface (SM293 step 5).** `lazysite-front.pl` is a new CGI
  surface. A front end is pointed at it and it makes every routing decision the
  vhost templates used to make - which URLs reach which surface, what is
  wrapped by the auth wrapper, what is refused outright - via the pure function
  `Lazysite::FrontDoor::route()`. SM293 steps 2-4 also allow the engine tree to
  move outside the docroot, generate the registries on request rather than from
  disk, and gate the trust headers in the application rather than relying on
  the front end to strip them.

threat delta
: Information disclosure, primarily, and in the reducing direction. The
  arrangement being removed is the one behind SM248, SM268 H17 and SM283: a
  front end serving a file the engine never sees, so no access rule the engine
  holds can apply. Moving the bytes out of the served tree makes that
  structurally impossible rather than configurationally avoidable. Elevation of
  privilege is unchanged - the ACL model, the capability model and the group
  resolution are untouched by both changes.

  The new surfaces this creates: a directory outside the docroot that the CGI
  identity must be able to create and write; and a single entry point whose
  routing table, if wrong, is wrong for every request rather than for one rule.

controls
: the store's location is derived, never configured, so it cannot be pointed
  somewhere unintended; `resolve_for_write` checks the public ancestor first so
  a store container cannot be mistaken for a gate; `lazysite check` reports
  whether the store exists and is writable, naming the directory, its owner and
  its mode, and speaks only on a site that actually protects something.
  `Lazysite::FrontDoor::route()` is a pure function with no I/O beyond
  existence tests, so the whole routing table is unit-tested directly
  (`t/unit/lib/21`) - which the vhost templates never could be - and driven
  through real Apache in `t/integration/49`. `t/lint/39` asserts the module and
  the shipped templates agree, so the migration cannot quietly change behaviour
  while claiming to preserve it. `t/lint/38` makes the trust-header gate an
  enforced application control rather than a front-end configuration
  requirement.

residual risk
: **A defect in the move path was live in 0.10.8 and is the reason this entry
  is not simply "accepted" (see the verdict).** `File::Path::make_path` croaks
  rather than returning false, so the guard following it was unreachable and a
  protect call died after storing the ACL and before moving the content or
  writing the audit line - leaving content stored-as-protected, still served,
  and absent from the trail. Filed as SM296, fixed on
  `claude/sm296-acl-set-crash`.

  Separately and by design: **every section protected BEFORE 0.10.8 stays in
  the document root** until its rule is re-applied, because the move happens on
  the act of protecting. Measured on an upgraded site, 19 of 25 extensions were
  still served byte-identically to an anonymous request. This is an operator
  action that no package upgrade delivers.

  The front door is CGI-only in 0.10.8; SM294 adds the pooled path and SM297
  records the auth-spine change that would remove the remaining fork.

verdict
: **accepted with a condition.** The architectural direction reduces the threat
  it addresses and is assessed as contained. The condition is SM296: until that
  fix ships and the affected sections are re-applied, a site that protected
  content on 0.10.8 may be in the state this change exists to prevent. Assessed
  as NOT requiring an ahead-of-schedule third-party engagement, because the
  defect is a local coding error with a known cause and a written fix rather
  than a weakness in the model - but the condition is recorded here so that
  judgement is auditable rather than implied.

### 2026-08-26 - SM570/SM578/SM577/SM593/SM589/SM592/SM618 (0.11.0): confinement stops being a property of how a partner was scoped, and two capabilities admit what they hand over

what changed
: The release assesses **twenty-five versions**, 0.10.10 to 0.11.0, because the
  register's previous entry stopped at 0.10.9 - that gap is itself recorded
  here rather than closed silently. Four changes move the security posture.
  **SM570**: the `acl-get`/`acl-set`/`acl-remove` trio was gated on
  `webdav || manage_content`, so a token holding neither - a zero-capability
  grant - reached them; it is `manage_content` alone now. **SM578/SM577**: the
  site-package verbs skipped their scope check entirely when a caller had no
  `dav_scope`, on the reading that no scope means unconfined. That is true of a
  cookie session and false of a token or MCP grant, so a partner holding
  `manage_domains` and no scope reached every domain's package on the instance
  - a package being a whole site. **SM593**: `manage_data` is an instance
  capability and a table's ACL path carried no domain component, so on a shared
  instance one client's grant read every other client's tables, and
  `Data::Access::may_read` returns true for a `manage_data` caller, so the ACL
  was bypassed rather than merely the listing. **SM589**: the capability floor
  returned `_script` and `config_file` - internal paths - to a caller holding
  nothing. **SM592**, found while writing coverage rather than by report: a
  cross-device collection MOVE out of an unwritable parent emptied the source
  and deleted the copy. **SM618** changes no behaviour and belongs here anyway:
  a capability-row campaign measured `audit` returning the WHOLE instance's
  trail - actor identities and raw source IPv4 addresses, including the
  operator's own manager, command-line and install sessions - under a partner
  token holding that one capability, and `manage_forms` returning live
  submission bodies (name, email, phone, message, submitter IP) under the grant
  an operator gives an agent to WIRE UP a form. Both titles described only the
  benign half. The operator's ruling is that both reaches STAND, `audit` on
  `purge`'s SM577 precedent; the titles now state them.

threat delta
: **Information disclosure moves most, and moves down.** Three separate routes
  by which one tenant of a shared instance reached another tenant's material -
  packages, data tables, and the ACL trio - are closed. **Elevation of
  privilege** is unchanged in mechanism but the capability model gained
  vocabulary: `manage_briefs`, `housekeeping` and `purge` as grants of their
  own, an exposure axis distinct from destructiveness, and groups that declare
  whether they are assignable. Each is a narrowing. **Loss of integrity**
  improves by one measured case (SM592). **Denial of service** is unchanged; no
  new long-lived execution path was added in this range. Against the movement
  down, SM618 records **no change in exposure and a change in what is known
  about it**: two capabilities disclose personal data to a partner token and
  always did. Nothing was closed, so nothing may be counted as closed - what
  changed is that an operator granting them can now read that fact before
  granting rather than after. A register that logged only the narrowings would
  make this release look better than it is.

controls
: Confinement is derived from the caller's own grant through one function per
  surface rather than per verb - SM578's field pass found two of four package
  verbs still carrying their own copy of the old test, which is why the four
  now ask one. The refusal for another domain's table is byte-identical to the
  refusal for a table that does not exist, so an instance cannot be enumerated
  by guessing names. `t/lint/87` requires the four surfaces to agree on every
  operation; `t/lint/86` refuses a channel used as an authority. For SM618 the
  DECLARATION is the control, because the reach is sanctioned: an instance-wide
  capability that says so is the model `purge` set, and `t/unit/manager/122`
  pins it for `audit` and `manage_forms` as `t/unit/manager/114` already did
  for `purge` - the three are coupled deliberately and change together.

residual risk
: **SM593's central guarantee is now field-verified, and this entry's previous
  text saying otherwise is superseded rather than deleted.** The operator issued
  a domain-scoped credential (`dav_scopes` = `sites/edge3`) on 2026-08-26 - the
  first non-`/` scope any measurement on this instance had held - and two
  throwaway tables identical but for their `domain:` field were read from it.
  The out-of-scope table was absent from the listing, and its refusal by name
  was word-for-word identical to the refusal for a table that does not exist,
  differing only in the echoed name. The property the controls paragraph claims
  from the source is therefore observed in behaviour: an instance cannot be
  enumerated by guessing table names. **A table
  naming no domain remains reachable by any `manage_data` holder** - deliberate,
  so an instance carrying live tables loses nothing on upgrade, and it means
  the protection is opt-in until an operator migrates. `lazysite-check` lists
  what is unmigrated. **The audit trail remains instance-wide and carries raw
  source IPs** - accepted, declared, and the largest single disclosure a
  one-capability partner token can obtain on this estate. It is recorded as
  residual rather than resolved because the declaration changed and the reach
  did not. **SM602** records that the full-system backup is written
  inside the docroot it backs up, so the declared RPO does not hold for
  docroot loss.

### 2026-08-14 - SM294/SM301 (0.10.9): a forked relay in the worker, and one more control-API action

what changed
: **SM294** lets the FastCGI pool worker be the site's front door. Requests it
  cannot answer as itself - another CGI surface, or anything needing the auth
  wrapper - are RELAYED to a forked child with the request body on a pipe.
  That is a new execution path inside a long-lived, privilege-dropped worker.
  **SM301** adds `regenerate-registries` to the control API; it clears
  generated registries and is the twin of an MCP tool that has existed since
  SM264.

threat delta
: Denial of service is the one that moves, and it moves in a direction worth
  naming: a worker blocked forever on a wedged child serves NOTHING else, so
  one hung request would take a site down. Elevation of privilege is unchanged
  - the child inherits the worker's already-dropped identity and the auth
  wrapper's contract is untouched, which is why SM297 (identity as a value) was
  deliberately NOT taken here. SM301 adds no new capability: the action is
  gated by `manage_content`, which the callers already hold on another channel.

controls
: a `RELAY_TIMEOUT` (120s, configurable) after which the child is TERMed then
  KILLed and the worker answers 504, so a wedged surface cannot take the site;
  `local $SIG{CHLD} = 'DEFAULT'` so FCGI::ProcManager's reaper cannot consume
  the exit status and leave `waitpid` blocking; `IO::Select` pumping both
  directions so a large body cannot deadlock against a large response; the
  relay target constrained to `lazysite-[a-z-]+\.pl` within a resolved cgi-bin,
  with an `-f` check, so no path outside it is reachable. Off entirely unless
  `FRONT_DOOR=1`. For SM301, the same implementation serves both channels so
  they cannot answer differently, and it is skip-listed from the audit
  alongside `cache-invalidate` - it removes generated artefacts and audits must
  not drown in operational noise.

residual risk
: the fork costs a process on relayed requests, which is the same cost those
  requests already pay under CGI - so a site with an ACL store pays it per
  static file (SM223 routes those through the wrapper). That is the measured
  argument for SM297 rather than a regression. The pooled front door is opt-in
  and unused by default, so the exposure of this path on the fleet is currently
  nil.

verdict
: accepted. No ahead-of-schedule third-party engagement required: the new path
  is a fork within an existing trust boundary, bounded by a timeout, and adds
  no new identity, capability or external interface.

### 2026-09-05 - SM666/SM755 (0.13.0-0.13.1): a scheduled actor without a request

what changed
: **SM666 phase 1** adds a per-site persistent runtime: a supervisor
  (`tools/lazysited.pl`, `lazysited@.service`) and under it a scheduler that
  runs engine maintenance on a clock - the statistics rollup and the expired
  session sweep in 0.13.1 - as a lazysite ACCOUNT, with no request behind it.
  It ships as an ADR 0009 extension, born disabled, where disabled means the
  process never starts. **SM755**, from the 0.13.1 eight-dimension review
  (`docs/review/0.13.1-daemon/`), corrected the supervisor's restart path
  before the service reached a host.

threat delta
: A new long-lived process, privilege-dropped like the pool, that acts
  WITHOUT a request - so the request-path controls (the two-signal trust gate,
  the `X-Remote-*` contract, per-request capability resolution) do not apply
  to it by construction and something else must. Elevation of privilege is the
  question that moves: a timer that can call anything is a second write plane
  wearing a clock. Denial of service moves too: a process restarted for ever
  is a fork every two seconds per misconfigured site, and two supervisors on
  one docroot would run the same jobs against the same files. No new external
  interface, no listener, no egress (phase 1 by decision), no new
  authentication method.

controls
: the identity gate fails closed in every direction - no account, a `system:`
  identity refused by name, an account lacking `run_jobs`, an account lacking
  the job's own capability (`analytics`, `manage_users`) - and a refusal does
  not consume the schedule slot. The job set is a closed table in engine code;
  `t/unit/daemon/02` writes a job into the daemon's config and asserts the set
  is unchanged. `needs` per job is read by `t/unit/daemon/05` from the manager
  API's own gate table, so a job cannot need less than the manager charges for
  the same work. Every subprocess is list-form; the actor travels in
  `LAZYSITE_ACTING_USER` as the API sends it. The privilege drop is the
  pool's, verbatim, with a check that both real and effective uid left 0, and
  root without `--user` is refused. SM755: exits counted with backoff and a
  ceiling (FAILED, once, with a state file), the enabled gate re-read every
  10 s so disabling the extension stops the runtime, one supervisor per docroot
  by advisory lock, an orphan adopted only with pid AND kernel start-time
  proof, a 30 s stop deadline then KILL, a torn run record logged. The unit
  carries the SEC-2026-07 sandbox set (`NoNewPrivileges`, `ProtectSystem=full`,
  `PrivateTmp`, `PrivateDevices`, `RestrictSUIDSGID`, `ProtectKernelTunables`,
  `ProtectControlGroups`). The sessions sweep REMOVES personal data (IP, UA on
  expired registry rows) on a clock; the run record carries counts, not
  contents.

residual risk
: the daemon has not yet run on a real host under the unit; the privilege
  drop is proved in its unprivileged branch and by the pool's precedent
  (`docs/review/0.13.1-daemon/dimension-5`, F5.8). `daemon_job_user` lets a
  `manage_config` holder point the scheduler at any existing `run_jobs`
  account, including a person's; the consequences are bounded by the closed
  job set, and the extension's config note says a purpose account is preferred
  and why. Memory at rest is ~10 MB PSS per instance, two processes; a
  300-site host pays ~3 GB.

verdict
: accepted. No ahead-of-schedule third-party engagement required: no new
  external interface, authentication method or dependency; the new actor acts
  through the existing capability model with a second gate in front of it.
  Trigger review at phase 2 (the local socket), which IS a new interface.

### 2026-10-06 - SM924/SM925/SM928/SM929/SM938 (0.15.2): submission content can leave the site, and three new actions reach it

Signed off by the release manager 2026-10-06, in their words: "notify - yes it
may via xmpp, as email does. it is likely more contained than email."

what changed
: **SM928**: a submission notice can carry the submitted fields - over XMPP and
  in the bell - when, and only when, the form says `notify: full`; on `on`, the
  default, the notice stays one line. **SM938 D4/D5**: two control-API/MCP
  actions and a manager page - `form-notify-save` / `set_form_notify` (writes a
  form's `notify:`, gated `manage_forms`) and `form-submission` /
  `read_form_submission` (reads one stored submission by store and row id, gated
  `read_submissions`), with `/manager/submission` showing it. **SM924**:
  deleting submissions over the API is a capability of its own,
  `delete_submissions`, off by default, with no MCP twin. **SM925 X2**: the XMPP
  endpoint is found from the domain's SRV record through `Net::DNS` - a new
  dependency, lazy-loaded only when the XMPP extension is enabled. **SM929**: the
  one reader that consulted `X-Forwarded-For` stops believing it.

threat delta
: Information disclosure is the question that moves: with `notify: full`,
  submitted personal data leaves the site to a third-party XMPP server and a
  phone, where before only the form's name did - new processing of restricted
  data, which is a named trigger. The new read action exposes nothing the
  submissions table did not, but it is an addressable URL carrying a store path
  and an id, so confinement has to hold for a crafted one. `delete_submissions`
  lets a token destroy personal data, which no token could before. `Net::DNS`
  is a dependency with no authentication logic and adds an outbound DNS query to
  the host's configured resolver. SM929 removes a spoofing path rather than
  adding one.

controls
: `notify: full` is per form and opt-in, set by a `manage_forms` holder; the
  shipped default is unchanged, so an upgrade emits nothing new. Fields in a
  notice are truncated, and the XMPP transport is TLS with peer verification by
  default (the SM136 entry). `form-submission` goes through the same
  `_submissions_path` confinement as the table - a store outside the configured
  submission directories is refused, which `t/unit/forms/34` asserts with a real
  file outside them - and the page renders values with `textContent` only.
  `delete_submissions` is held by no group after an upgrade, is named for what
  it permits (any submission on the site), and the manager's own delete is
  unchanged. Every new action is classified in the gate, audit and git
  guarantees (lints 14, 98; t/unit/lib/16, 18), and the MCP/API parity lint
  pins both twins.

residual risk
: a site that enables `notify: full` sends personal data to whoever operates
  its XMPP account - the same exposure an email handler has always had, over a
  transport that is encrypted by default. The form docs now say so (closed
  with this entry); nothing records the choice beyond the form's own conf. The SRV lookup trusts
  the resolver the host is configured with.

verdict
: accepted. The restricted-data trigger fired (SM928) and is contained: the data
  flow is the one email delivery of a submission has always been, by the release
  manager's ruling likely more contained than email, opt-in per form with an
  unchanged default and an encrypted transport. The new actions sit behind
  existing, narrower-than-admin capabilities with the table's confinement. No
  ahead-of-schedule third-party engagement required.

### 2026-10-20 - SM1042/SM1043 (0.15.5): a member changes their own password and sets up their own two-factor

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-21.

what changed
: **SM1043**: `/account`, a system page in the site's own layout (`account_page:
  disabled` withdraws it), and the `me-*` actions - a member reads and changes only
  their own account, ends their own sessions, and signs out everywhere. **SM1042**:
  a member enrols, confirms, disables and regenerates recovery codes for their own
  two-factor (`me-2fa-enrol`, `-confirm`, `-disable`, `me-recovery-codes`); manager
  enrolment is removed in the same release, so a manager can only reset a member's
  two-factor and never sees a secret or a recovery code. Ruled by the release manager
  2026-10-12 ("Self-enrol only"; "Accept, build phase 1").

threat delta
: A new interface that changes credentials, so Spoofing and Elevation of privilege
  are the questions: a stolen session that holds the password could swap the
  authenticator, and a manager door that enrols two-factor can read the secret.
  Repudiation moves too: a credential change needs an attributable record.

controls
: The actions are declared `self`, cookie-only and CSRF-gated; an access key or a
  token is refused. Each sensitive request re-authenticates with the current password
  and counts against the sign-in rate limiter, by address and by account (five in five
  minutes, "share the sign-in limit"); six guesses from six addresses close the
  account's bucket. `me-2fa-enrol` is refused while two-factor is on; disabling needs
  the password and a current code or one recovery code; a changed credential ends the
  account's other sessions (SM1040). A body naming another account changes nothing; another
  account's session id is indistinguishable from a made-up one. The audit trail records
  every change, wrong-password attempts included, and carries no password. The manager
  API refuses `mfa-enroll`, `-confirm`, `-recovery-regenerate`, `-verify` and
  `totp-code`, and the users tool refuses the enrolment verbs to any actor that is not
  the account. t/unit/account/01-05, sabotaged one control at a time.

residual risk
: The TOTP seed is still stored at rest (the L2 gap in the STRIDE table). The
  `me-sign-out-everywhere` action ends the current session too, as ruled.

verdict
: accepted, confirmed by the release manager on 2026-10-21. The new interface only reaches the caller's own account, behind
  re-authentication, the shared rate limit and an audit row; the manager lost a
  capability rather than gaining one. No ahead-of-schedule third-party engagement
  required.

### 2026-10-20 - SM1019/SM1020 (0.15.5): a notification rule over a form event

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-21.

what changed
: A `notify` handler type queues a rule over a form event, and the engine job
  `notify-outbox` sends each recipient once, by email and the per-member bell.
  Recipients may be addresses stored in a table, owners' accounts, fixed addresses or
  the submitter (ruled in SM1010, 2026-10-12). Authoring needs a new capability,
  `manage_notifications`.

threat delta
: Information disclosure: the event's visible fields reach recipients the submitter
  did not name, which is new processing of restricted data. Denial of service: a rule
  can mail many people.

controls
: `manage_notifications` is off by default, held by the manager groups only. The
  grammar is checked at save (every fixed address is exactly one address, SM1017; every
  table declared and every column present). The queue entry carries the event's
  visible fields, bounded, and never files. A quarantined submission queues nothing.
  Sending is once per recipient under a hashed ledger, capped per recipient
  (`per_recipient_hour`, default 3), leaves the actor out unless `notify_actor`, and
  writes one audit row per recipient; messages carry an unsubscribe link and a
  `List-Unsubscribe` header unless the rule turns it off. t/unit/notify/01-05.

residual risk
: The handler actions' door (`manage_forms`, `manage_data` or `manage_connectors`) is
  unchanged, so a group holding `manage_notifications` alone cannot reach the handler
  page; whether to widen it is an open question in the SM1019 filing.

verdict
: accepted, confirmed by the release manager on 2026-10-21. Recipients and their sources were ruled by the release manager;
  authoring is capability-gated and off by default; the data flow is the one a form
  mail handler has always had, with a per-recipient cap and an unsubscribe. No
  ahead-of-schedule third-party engagement required.

### 2026-10-20 - SM747 (0.15.5 onward): the Odoo extension

Assessment drafted by the developer agent; the release manager confirms.

what changed
: `extensions/odoo.pl` (born disabled) and the page endpoint `lazysite-odoo.pl`. A
  connection user (a site Odoo account, its key stored like a connector secret) runs
  named operations for pages, MCP and backend work; a public or scheduled binding may
  apply a write unattended when it declares `apply: immediate` (ruled Q1, 2026-10-12;
  an e-commerce basket becomes a quotation); a person may sign in to Odoo through a
  page and run `credential: session` bindings as themselves (slices B, C, D, 0.15.5);
  MCP uses the connection user or a per-grant account (slice E). Ruled X4: the
  extension's outbound HTTP is mode 2 inside SM579's policy.

threat delta
: Four of ADR 0007's triggers fire. A new external interface (an outbound connection
  to an ERP on the operator's URL, a page endpoint, MCP tools); a new authentication
  method (a person's own Odoo session, kept in a signed cookie); a new dependency with
  authentication logic (OOM, delivered as `libodoo-oom-perl` and vendored as a pinned
  snapshot for the tests, whose session transport takes the password); and new
  processing of restricted data (ERP records rendered into pages). Spoofing, Tampering,
  Elevation of privilege and Information disclosure are all in play: an anonymous
  write path into an ERP is the sharpest thing the extension adds.

controls
: The filing's engine controls on every public apply: the mode gate
  (`Lazysite::Egress::may_invoke`: who, the extension switch, OOM's presence and
  version, the connection); per-visitor and per-binding hourly caps taken before the call,
  where a count that cannot be taken refuses; a CSRF token bound to a 256-bit
  server-minted visitor key (`HttpOnly; SameSite=Strict`, signed); input checked against
  the operation's declared parameters, with `fixed:` and the visitor parameter
  unoverridable; a plan owned by the key or account that made it and confirmed only by
  it; an audit record naming a hash of the visitor key and the IP. Transport: `https://`
  to any host, `http://` to loopback only, no credentials in the URL; the key is a 0600
  file never returned or logged. The person's password is in one POST to OOM's session
  transport and in no URL, cookie, log or record; the cookies are signed under the
  extension's own secret, `lzs_odoo_session` is `HttpOnly; SameSite=Strict` and scoped to
  the endpoint, and the identity cookie authorises nothing. A session binding never
  falls back to the connection user. OOM's approval gate stays on. A page render never
  runs a write and never renders a visitor's binding. t/lint/240 keeps Odoo knowledge out
  of lazysite; every guard was broken on purpose and its test went red (t/unit/odoo/01-31).

residual risk
: The connection user's rights are set in Odoo by whoever administers Odoo; lazysite
  narrows nothing Odoo allows. No third-party test has covered the endpoint or its public
  write path. The binding and operation declarations are still read from OOM's registry
  in the request's process. Idle time-out for a person's Odoo session is not built.

verdict
: accepted, contingent on the first third-party engagement required by ADR 0007 before
  2026-12-31 taking the Odoo endpoint and its public write path in scope. The triggers
  fired and the engine controls are specific, tested and sabotaged. Accepted by the
  release manager on 2026-10-20 ("accept").

### 2026-10-20 - SM1160 (0.15.10): the person's Odoo login is the site sign-in

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-21.

what changed
: On a site that sets `odoo_site_signin: on` (default off), a successful Odoo sign-in
  (the password and, where Odoo asks, the authenticator code) is the site sign-in. The
  identity is `odoo:<login>`; no lazysite account is made. Ruled 2026-10-18; SM1157
  put Odoo's own two-factor code in the dialog.

threat delta
: A new authentication method. Spoofing and Elevation of privilege: a forged or stolen
  cookie, a forged header, a group mapping that grants manager rights, and a site
  session that outlives the Odoo session.

controls
: The session is the wrapper's own cookie and registry (`auth/sessions.jsonl`), so the
  one verifier chain every surface calls applies. The cookie's user field is
  `odoo=<login>` percent-encoded and its group field is empty and ignored (SEC-2026-07
  M5); the mapped groups are held in the server-side record, which is the authority: no
  record, or one for another user, is no session. A local account name cannot contain `=`
  or `:`, so `odoo:<login>` cannot be shadowed. `odoo_group_map` is asked of Odoo as the
  person (`core.has_groups`, no administrator right) and a target that carries any
  capability is refused at save and at load, by name. A record older than
  `odoo_identity_ttl` (default 900 s) grants nothing until `?csrf=1` asks Odoo once and
  renews it; sign-out ends both sessions and each ends the other. An unsecured site
  refuses the session. A forged `X-Remote-User: odoo:x` is stripped by the existing
  gates. Attempts share the site's limiter. t/unit/odoo/63, 64, sabotaged.

residual risk
: A site session keeps what it had for at most `odoo_identity_ttl` after Odoo changes
  (the operator-set bound the ruling asks for). A reader idle on one page past that is
  sent to the sign-in page by the next restricted link. The wrapper's own logout ends the
  site session and leaves the Odoo session cookie until the next `?csrf=1`. Idle time-out
  is not built, as ruled.

verdict
: accepted, confirmed by the release manager on 2026-10-21. The trigger fired and is contained: no capability can be reached
  through the door, the cookie carries no authority of its own, and the bound on a stale
  session is stated and operator-set. No ahead-of-schedule third-party engagement required
  beyond the one ADR 0007 already requires.

### 2026-10-20 - SM1164/SM1207 (0.15.10, 0.15.14): oomd, a resident OOM

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-21.

what changed
: With `odoo_daemon` set to `on` or `required` (default `off`), lazysited supervises one
  `oomd` per site and the Odoo extension sends its calls through it over a Unix socket,
  falling back to the in-process path on `on`. SM1207 verified that a pack's custom
  change applies through it. Sign-in, sign-out and the two-factor step stay in-process.

threat delta
: A new long-lived process and a new local interface (the 2026-09-05 entry marked a
  local socket as a new interface). Elevation of privilege: a process that acts without
  the request's gates; Information disclosure: a socket that carries the person's
  session id and a config that names key files.

controls
: Off by default; the supervisor lists oomd only while the Odoo extension is enabled, a
  connection loads, `odoo_daemon` is on and oomd is installed, re-read every 5 s, so with
  any gate closed no process exists. It runs as the user lazysited runs as (SM760). The
  config `lazysite/odoo/oomd.conf` is written 0600 through a temporary file under umask
  077, names credentials only as labels of key files and carries no key. The socket is
  `lazysite/run/oomd.sock` when that path is under 104 bytes, otherwise under
  `/tmp/oomd-<uid>/`, a directory the service creates 0700. The person's session id is in
  the request to the daemon and in no file (the test greps the whole site). The client
  is always `fallback => 0`; `required` refuses with `daemon-down`. A leftover oomd of the
  same socket is told to stop before a new one starts. t/unit/odoo/60-62, 79,
  t/unit/daemon/14.

residual risk
: Not yet exercised on a real host: the tests run the vendored `bin/oomd` against OOM's
  fake Odoo, not `/usr/bin/oomd`, a real Odoo's latency (D5) or the supervisor under
  `lazysited@<domain>` and systemd; the same-user arrangement is the supervisor's,
  unchanged.

verdict
: accepted, confirmed by the release manager on 2026-10-21. Opt-in, off by default, the same user and privilege drop as the
  scheduler, no key in any file it reads, and every gate closing stops it. Trigger review
  of the production unit when a host first runs it.

### 2026-10-20 - SM1129-SM1131, SM929, SM1189, SM1194, SM1196 (0.15.10-0.15.11): a proxy is believed only from its address

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-21.

what changed
: SM1129: `auth_proxy_trusted_from` (a CIDR list matched against the TCP peer,
  failing closed) gates the identity headers. SM1130: a proxy's user wins over a cookie.
  SM1131: one reader honours the configured header names everywhere. SM1189: an address
  rule of the wrong form or kind is named and denies. SM1194 and SM1196: the 0.15.10
  edge walk (F-6) found a pre-SM929 vhost passing the client's `X-Forwarded-For`
  through, so Hestia's template is refreshed on rollout and a pass-through vhost is a
  failure. `auth_proxy_trusted` was enabled on no site (release manager, 2026-10-17).
  SM1128's phases 2-3 (a native OIDC relying party, directory groups) have no code.

threat delta
: No trigger of ADR 0007's four fired: no new interface, method, dependency or data. The
  trust contract of an existing flag changed, which is a Spoofing question, and F-6 was a
  Spoofing finding: every address-keyed control (the sign-in rate limit, the bad-URL
  blocker, the form handler's limit, every address rule) took the visitor's word behind an
  old front end.

controls
: The identity headers are believed only from a listed peer and from any other are
  stripped as with the flag off; an empty or unparseable list believes nobody; the reader
  asks `proxy_identity` and a client can never make a configured name count; t/lint/267
  and 268 hold the arrangement. The rollout reports a pass-through vhost as a failure
  (exit 2) on every site not set to `trusted_proxies: none`, refreshes Hestia's copy of
  each template (keeping a `.bak-TIMESTAMP`), and names the domains to rebuild; `lazysite
  check` warns whenever the trust set is not empty. t/integration/263-265, t/tools/185,
  186, t/unit/lib/205.

residual risk
: A site behind an old front end is spoofable until its vhost is rebuilt from the
  refreshed template; the private-range default for `trusted_proxies` stays and only
  `none` trusts nothing. The `.deb` does not install the templates into Hestia's tree, so
  the copy after an upgrade is a documented step the domain tool checks.

verdict
: accepted, confirmed by the release manager on 2026-10-21. No trigger fired; recorded because identity and address trust
  changed. The F-6 exposure is closed by the rollout where the rollout is run. When SM1128
  phase 2 is built it fires the new-authentication-method trigger and, with its JWT
  verifier, the new-dependency one, and is assessed then.

### 2026-10-20 - SM1134 (SM1138-SM1141, 0.15.10): access limited by the visitor's address

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-21.

what changed
: Named allow and deny address lists in `lazysite/auth/address-lists.json`, applied to
  pages and folders (`addresses`, `addresses_deny` in front matter and `acls.json`), to
  groups (a group does not count from a refused address), and to sign-in (SM1159); a
  template test `visitor.in_list` that exposes membership only. Ruled in full 2026-10-17.

threat delta
: No trigger fired. Information disclosure and Elevation of privilege are the
  questions a new access rule raises: a rule that fails open, an inner rule that opens
  what an outer one limits, and a group's rights reaching an address the operator
  excluded.

controls
: One module answers (`Lazysite::Auth::AddressLists::decide`): deny wins; an unreadable
  store, an unparseable address and a wrong-kind name deny; a name the store does not
  hold in an allow slot admits nobody. Every layer that names a list must admit, so an
  inner rule cannot open an outer limit, and the address is asked before the who-may-read
  rule, so `auth: none` cannot lift it. Enforced in the processor, WebDAV, the manager
  API and MCP. A group dropped for an address loses its capabilities, page access and
  operator status and everything reached through it by nesting. The template test
  exposes no address, and a render that asked is never cached. A list a rule names cannot
  be deleted without `--force`. t/unit/auth/63-64, t/integration/266, 280, 281, 285.

residual risk
: A page limited only by its front matter binds where it is served; the manager's and
  WebDAV's file reads decide from `acls.json` alone, so the rule goes in `acls.json`
  (`acl-set`) to cover every door. The address is only as good as `trusted_proxies`
  (see the entry above). An IPv4-mapped address is an IPv6 address to the matcher. A
  layout changed from a shell, outside the engine, is seen only when something else
  stales the page.

verdict
: accepted, confirmed by the release manager on 2026-10-21. Nothing in it widens access; the failure direction of every
  fault is a refusal.

### 2026-10-20 - SM1181 (0.15.12): who a request is, decided once

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-21.

what changed
: On the one-rule pool a signed-in request is rendered in the pool worker with the
  identity as a value (`request_session`), where it used to cross two programs by
  identity headers; the manager API is one program; the dev server runs the four
  surfaces that verify their own caller direct. Ruled 2026-10-19 ("Yes, plan + review
  first"; "All as proposed"); the review ran before any code.

threat delta
: No trigger fired. Spoofing and Information disclosure are the questions: a long-lived
  worker that decides identity can hand one visitor's identity to the next, and a
  header or a FastCGI parameter must never be read as one.

controls
: The security review in the filing (T1-T14) names the threat, the protection and the
  test for each. In the pool the sentinel is never believed from the environment and a
  held value makes `apply_trust_gate` strip every identity and payment header; the value
  is cleared at both ends of a request and a die leaves nothing for the next
  (t/integration/290-297, two requests through one worker among them); `auth/.secret`
  is read per call and never cached; the front door runs the bad-URL guard on every
  request, closing T13; t/lint/38, 13, 267, 268 and 269 are extended, not relaxed.

residual risk
: The split FastCGI templates keep signed-in requests on the CGI wrapper by decision
  (R8), so they gain nothing and lose nothing. MCP, DAV, OAuth and the wrapper's own
  actions keep their own credentials and are not moved.

verdict
: accepted, confirmed by the release manager on 2026-10-21. No new interface, method, dependency or data; the review preceded
  the code and every threat has a test that was broken on purpose.

### 2026-10-20 - SM1213 (0.15.15): an empty front-matter key reads as empty

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-21.

what changed
: The page front matter's scalar reader ran over the newline after an empty key, so
  `title:` took the next line and that key was lost. The same readers in the renderer,
  the manager's `page_form` and `raw_html_page_refusal` now read a value from its own
  line, and the ADR 0006 downgrade reads `api:` and `raw:` as the render does.

threat delta
: Tampering. No gated page opened: every reader that decides who gets a page reads the
  front matter line by line (t/integration/305, before and after). The reader did let a
  raw page be served as `text/html` past the downgrade in four spellings (`api:` above
  `true`, `api: "true"`, `raw: 'true'`, a quoted `"text/html"`), each measured before the
  fix. A Markdown page's `<script>` already reaches the browser through the layout; the
  bypass added a whole response with no layout around it.

controls
: One reading of the keys in the renderer, the manager and the downgrade's peek. The
  downgrade stays the mechanical enforcement of ADR 0006 recorded in the 2026-07-18
  entry above.

residual risk
: None identified beyond the 2026-07-18 entry's.

verdict
: accepted, confirmed by the release manager on 2026-10-21. No trigger fired; recorded because it closed a bypass of a boundary
  this register names.

### 2026-10-20 - SM1219, SM1118 (held for 0.16.1; not in the 0.16.0 stable): the visitor log's accounts and the maintenance capability

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-21 ("Confirm now"). Both are
shipped on held branches (n705, n706), written here ahead of their release so the entry
exists when they land. They are in 0.16.1 if they land, and not in the 0.16.0
stable.

what changed
: **SM1219** (ruled #339, 2026-10-20): the access record gains `u`, the account the engine
  verified, read with the `analytics` capability, a domain-confined caller seeing only its
  own domains' accounts, kept as long as the rest of the log, shown per account in the
  manager. **SM1118** (ruled #338, 2026-10-20): a switch sends page requests by 302 to a
  page that answers 503; the new capability `maintenance_access`, held by the operator
  group and assignable, gets through; MCP, the control API, WebDAV, the data endpoint and
  posted forms follow the same capability.

threat delta
: SM1219 fires new-processing-of-restricted-data: account names in a log are personal
  data. SM1118 fires none: it adds a capability and a way to refuse requests.

controls
: SM1219 reads the account from the one identity reader at the end of the request, only
  for source `cookie` (including the pool's held value) or `proxy`, never the raw
  `X-Remote-User`, so a forged header records nobody; the default analytics reply carries
  no account name; the capability text now says visits per signed-in account are shown to
  it. SM1118 sits in the processor's `main()`, so it holds on CGI, the split templates and
  the pool; a switch-on needs the capability on the account doing it (no self-lockout); a
  form posted during maintenance stores nothing. t/integration/310-312, 315-320.

residual risk
: SM1219: per-account figures are read from the raw log, so they reach back
  `retention_days`, and telling the people who sign in is the operator's duty (SM1010
  principle). SM1118: a file the web server serves by name never reaches the engine and is
  not redirected; the OAuth and Odoo endpoints are not gated; a site with no accounts is
  closed to everyone while the switch is on.

verdict
: accepted, confirmed by the release manager on 2026-10-21 ("Confirm now"). Both remain held for 0.16.1 and are not in the 0.16.0 code.

landed
: Both landed on main after the 0.16.0 stable and are in 0.16.1, as assessed above (walk
  of 2026-10-23, SM1269). Since the entry, SM1241 adopts every shipped bundle on an
  existing site, which is how `cap-maintenance` reaches one; see the 2026-10-23 entry for
  the bundle record (SM1262).

### 2026-10-21 - SM975, SM976, SM979-SM982, SM991-SM993, SM1057, SM1092 (0.15.3-0.15.7), SM1234 (0.15.16): gate-tightening fixes and a release with no code change

Decision of the release manager, 2026-10-21, at the 0.16.0 stable sign-off.

what changed
: The fixes in 0.15.3 to 0.15.7 that tightened existing gates (SM975, SM976,
  SM979-SM982, SM991-SM993, SM1057, SM1092, the set listed in
  `docs/compliance/OBLIGATIONS.md` under "Walked for 0.16.0"). 0.15.16 (SM1234)
  carries no code change.

threat delta
: None. Each narrowed a gate that already existed and added no interface, method,
  dependency or data.

controls
: The existing gates, narrowed; nothing new was added to control.

residual risk
: None identified beyond the entries above.

verdict
: accepted. No trigger fired for the 0.15.3-0.15.7 fixes, and none fires for 0.15.16,
  which has no code change. Decision of the release manager, 2026-10-21.

### 2026-10-23 - SM1226 (0.16.1): the Odoo endpoint runs warm-forked

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-23.

what changed
: On a site with a pool conf and the Odoo extension on (never on a plain-CGI site),
  lazysited supervises an `odoo-endpoint` service: a parent that has compiled
  `lazysite-odoo.pl` and the `Lazysite::` modules it names, listens on
  `lazysite/run/odoo-endpoint.sock` (0600, in the site's 0700 `lazysite/run/`) and forks
  a fresh child per request, which runs the endpoint as the CGI does and exits. The
  one-rule pool hands it the endpoint's requests, and the split FastCGI templates (nginx
  and Apache `vhost-fcgi`, Hestia's fcgi templates) send `/cgi-bin/lazysite-odoo.pl` to
  the pool. With no parent listening the pool runs the CGI.

threat delta
: A new long-lived process and a new local interface, the oomd entry's shape: the
  new-external-interface trigger fires in the sense the 2026-09-05 entry gave a local
  socket. Information disclosure and Spoofing are the questions: a parent that held a
  key or a visitor's request would hand it to every child, a forged identity could
  enter a child by its parameters, and a request could reach a child no gate saw.

controls
: The filing's W1-W7, each with its test. The parent requires code and runs none of it,
  reads no configuration or key and never reads a request (t/lint/272; t/integration/325
  reads its memory after signed-in requests and finds no session secret, connection key,
  cookie signature, token or visitor parameter). A fresh child per request, which exits;
  `srand` in the child. The child's environment is the parameters less the sentinel,
  sid, flag and every trust header, and the endpoint verifies the cookie itself, so a
  forged `X-Remote-User` is nobody (t/unit/daemon/15, t/integration/325). The program
  starts by exec, never as a fork of the supervisor, so it holds nothing the supervisor
  read; it exits when its code changes on disk or it is re-parented, and removes its
  socket. The web server reaches only the pool's socket, so the parent's socket stays the
  request-path user's (SM760). A request the parent has taken is never re-run.

residual risk
: Every gate of the endpoint is the CGI's own and runs in the child, unchanged; what is
  new is the process, which the tests hold to holding nothing. A site on a pre-SM1226
  split template keeps a parent nobody calls until its vhost is regenerated. Not yet run
  under `lazysited@<domain>` and systemd on a production host.

verdict
: accepted, confirmed by the release manager on 2026-10-23. The trigger fires on a local socket and is contained: the
  socket is the request-path user's alone, the parent holds compiled code and nothing a
  request or a configuration carries, and the endpoint's own gates run unchanged in each
  child. No ahead-of-schedule third-party engagement beyond the one ADR 0007 already
  requires, which takes the Odoo endpoint in scope (the SM747 entry).

### 2026-10-23 - SM1257, SM1242, SM1258 (0.16.1): a page's stem rule moves and goes with the page

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-23.

what changed
: A rule set on `/about` is stored as `about` and governs `about.md` (SM268 H14). Every
  mover re-keyed only the page's own key, so a moved page left its draft rule behind,
  was served to anyone at its new path, and the store sync put its bytes back in the
  document root, where a front end serves them too (SM1257). Deleting a page left the
  stem rule for the next page written there (SM1242, SM1258 for WebDAV DELETE). One
  shared function, `Lazysite::Auth::Acl::fold_page_stem`, now folds the stem rule into
  the page's key before the manager's move, MCP `move_file` and `rename_page`, the
  control API's move and WebDAV MOVE, and drops it on every delete, while no folder of
  that name exists. SM1242 also makes `set_permissions` report what the rules decide
  after the save (`draft_note` for a draft), rather than only the page's own record.

threat delta
: Information disclosure. A held-back page was published by an ordinary move, and its
  bytes crossed the served-tree boundary (boundary 6) back into the document root. No
  trigger of ADR 0007's four fired: no interface, method, dependency or data was added.

controls
: One function behind every mover and deleter, so the surfaces cannot answer
  differently; a stem key that is a folder's rule is left alone; folding takes the
  stem's value only for a mode the page's own key does not carry, so no rule is widened.
  t/unit/manager/160 and t/unit/dav/34 each fail with the change reverted: the page is
  published and its bytes land in the document root.

residual risk
: A page moved by a shell, outside the engine, is not seen. A page drafted through its
  stem and moved before 0.16.1 was published at its new path and stays published: no
  rule follows it, so neither the upgrade nor the SM1238 dry run names it, and the rule
  left at its old stem holds back only a page written there later.

verdict
: accepted, confirmed by the release manager on 2026-10-23. No trigger fired; recorded because it closed a bypass of a
  boundary this register names, as the SM1213 entry was. The remediation record ADR 0007
  asks for stays for the certified release (`docs/compliance/OBLIGATIONS.md`).

### 2026-10-23 - SM1223-SM1225, SM1244, SM1247, SM1248, SM1261 (0.16.1): the Odoo extension's options and OOM 0.42

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-23.

what changed
: SM1223: a page's `Idempotency-Key` (8 to 128 characters) is hashed with the binding and
  the caller into OOM's `idem`, so a repeat answers the first plan or result. SM1224: a
  rows key an operation declares with its own `max` (up to 1,048,576) is capped there; a
  JSON body over 64 KB names its binding and is held to that binding's budget (20 MB at
  most). SM1225: a binding with `answer: download` answers a GET with the document its
  report holds, `Cache-Control: private, no-store`, capped by `download_max_kb` (default
  10 MB) and refused over it. SM1244: `lazysite check` warns below OOM 0.38, which can
  resend a write whose answer timed out. SM1247: the vendored test snapshot moves from
  OOM 0.38 to 0.42; SM1248 adopts oomd's config `namespaces` and its `reload` verb, so a
  pack change no longer restarts oomd. SM1261: a confirm whose daemon run is gone answers
  `not-found`, naming no path.

threat delta
: No trigger fired. OOM is the SM747 entry's dependency at a newer version, reached
  through the same interfaces; the `reload` verb is a request on oomd's existing socket;
  a report is ERP data the extension already processes, answered as a file rather than as
  JSON. Denial of service (a larger declared value), Spoofing (a key that replays another
  caller's write) and Information disclosure (a cached or oversized document) are the
  questions.

controls
: The idempotency key is hashed with the binding and who sent it, so nobody collides
  with or replays another person. A declared `max` raises only that key's cap, and the
  body is held to its binding's budget. A download runs the binding's gate, callers, rate
  caps and both paths unchanged, carries a safe file name and `no-store`, and is refused
  over its cap, never cut short. Each change of OOM 0.39 to 0.42 was checked against
  lazysite (SM1247), and every Odoo test passes on the new snapshot unchanged (t/lint/207,
  261). The OOM version warning names the file the site loads.

residual risk
: An operator who raises `download_max_kb` or declares a large `max` raises what one
  call may cost. A host still on OOM 0.37 or earlier can make a write twice until it is
  upgraded; the check says so and does not refuse.

verdict
: accepted, confirmed by the release manager on 2026-10-23. No trigger fired; recorded because the extension's inputs, outputs
  and dependency version moved.

### 2026-10-23 - SM1233 (0.16.1): a Docker Compose package

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-23.

what changed
: `installers/docker/` ships in the tarball: one container running nginx, the one-rule
  FastCGI pool and lazysited, the engine in the image and the site in three volumes (the
  docroot, `lazysite/`, the private store), built locally from the unpacked release with
  `docker compose build`. No registry image and no Odoo. The first start runs `install.pl`
  into the empty volumes; the first account is `setup-sysop`.

threat delta
: A new product form, the SM139 entry's question in a container. No trigger fired: the
  container serves the engine's existing HTTP surface through the shipped one-rule
  template, adds no authentication method, and carries the debs' own dependencies.
  Elevation of privilege and Information disclosure are the questions: what the
  container runs as, what it publishes, and whether the private store stays outside the
  served tree.

controls
: The processes run as `www-data`; compose drops all capabilities and publishes the port
  on loopback by default. The vhost is made by `sed` from
  `installers/nginx/vhost-one-rule-pool.conf.example`, so the rule (with its trust-header
  blanking) is written in one place. The private store is its own volume, the docroot's
  sibling, where `install.pl` and the engine put it. Every install path is `install.pl`.
  t/tools/210 holds the compose file, the Dockerfile's `sed` on the real template and the
  entrypoint's decisions.

residual risk
: The container serves plain HTTP on 8080; TLS is the front end's, and so is HSTS (sent
  only over TLS). Built and run once by hand; the test runs without Docker. An operator
  who publishes the port beyond loopback without a TLS front end serves sign-in in clear.

verdict
: accepted, confirmed by the release manager on 2026-10-23. No trigger fired; recorded because it is a new way the product is
  distributed and run.

### 2026-10-23 - SM1240, SM1241, SM1262, SM1263, SM1266, SM1221, SM1235-SM1239, SM1249, SM1265, SM1256, SM1259, SM1260 (0.16.1): access, rollout and channel changes with no trigger

Assessment drafted by the developer agent; confirmed by the release manager on 2026-10-23.

what changed
: SM1240: the sign-in rate counter `auth/.login-rate.db` is created 0660 in the auth
  directory's group under any umask (two sites had it owned by the site user, so the
  www-data CGI could not open it and allowed every attempt). SM1241: every shipped bundle
  is adopted on an existing site, only when absent, only for the shipped roles present,
  never rewriting an edited group; SM1262 records the bundles a site has had in
  `auth/bundles-adopted.json`, so a deleted bundle stays deleted and an unreadable record
  adopts nothing. SM1263: MCP `remove_permissions`, the twin of `acl-remove`, under
  `manage_content` with the owner refusal and the `acl-remove` audit action. SM1266: a
  page may ask `<feature>: self` for any feature Permissions-Policy denies, as SM1174
  allowed the camera. SM1221: a signed-out manager API call answers 401. SM1235-SM1239,
  SM1249, SM1265: the Hestia rollout reports and repairs (the ACL dry run as the site's
  own user, `--rebuild-exposed`, a root `--fix` creating an empty private store in SM313's
  shape, 2770). SM1256, SM1259, SM1260: the certified channel is accepted where ADR 0010
  says it is.

threat delta
: None of ADR 0007's four triggers fired. SM1240 closed a sign-in limiter that had failed
  open (Denial of service, against guessing). SM1241 grants capabilities on upgrade, an
  Elevation of privilege question. SM1266 loosens a security header for one page, an
  Information disclosure question (a camera, microphone or location reaching the page's
  script). SM1263 is one more tool on an existing capability, as SM301 was one more
  action.

controls
: SM1240: the limiter still fails open when it cannot open the counter (SM798), and the
  auth log says so on each attempt and `lazysite check` reports it; a counter the process owns that lost group access gets it
  back. SM1241: only the shipped nesting, only to shipped roles a site already has, only
  on a site that has the bundle layer; SM1262's record is fail-closed. SM1263: the same
  function as the control API, so the same gate, refusal and audit. SM1266: the value
  `self` and nothing else, front matter only, honoured over https only, that page alone;
  `payment` and `browsing-topics` cannot be asked for; a page that asks for nothing sends
  the header it sent before; the validator reports an unknown or unreadable value. The
  rollout changes run in the root-run integrator SM139 bounded, and a site-tree write
  stays the site user's.

residual risk
: SM1266: an author who can save a page can give that page's scripts a device feature;
  the site-level allow list is later. SM1241: the shipped roles an existing site has
  gain the shipped bundles' capabilities on upgrade, as a new install's have them.

verdict
: accepted, confirmed by the release manager on 2026-10-23. No trigger fired; recorded because access, a sign-in control and a
  security header moved.

### 2026-10-23 - SM1303 (0.16.2): a theme archive's symbolic link reached the served asset mirror

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-05 (ruling 65). Ruling 41 as revised (2026-10-23): with the exposure able to disclose the session-signing secret, so that a `manage_themes` holder could forge an operator's session, this is a security release. Ruling 41b: the archive checks and the planted-link warning (SM1304) land alone on main and are cut as 0.16.2, marked `security_critical` (`tools/release.sh --security-critical`, SM1305) and pushed fleet-wide with `lazysite upgrade --all --force-security`, which reaches stable sites too (on a Hestia host, the updater's `--force-security`, SM1307). Ruling 44 (2026-10-23): no exploitation of SM1303 is known, so there is no CRA Article 14 notification and no advisory; the release notes carry it.

what changed
: The manager's Upload Theme (`theme-upload`, `Manager::Themes::action_theme_upload`)
  extracted a theme zip and copied it, with `cp -r`, under each layout and its `assets/`
  folder into `/lazysite-assets/LAYOUT/THEME/` in the document root. A zip member that
  is a symbolic link (what `zip --symlinks` writes) was extracted as a link and copied
  into the mirror as one, so a public URL under `/lazysite-assets/` named any file the
  link pointed at. Shown, not assumed: with the old code t/integration/336's archive left
  `lazysite-assets/default/linky/passwd` pointing at `/etc/passwd`. Every entry is now
  checked before any is extracted, and a symbolic link refuses the whole archive
  (`blocked`). The same function also applies the site's upload limit and refuses a file
  type the web server runs (`@DANGEROUS_EXT`), as WebDAV and MCP `upload_file` already
  did under a theme. `lazysite check` warns for every symbolic link under
  `lazysite-assets/`, naming it and its target, and never removes one (SM1304).

affected versions
: Every release, 0.1.0 (2026-04-21) to 0.16.1. The upload has copied with `cp -r`
  since the manager's first theme support (2026-04-18), extracting with `unzip` and,
  from the D017 remediation before 0.1.0 was tagged, Archive::Zip; both extract links.
  The fix is in 0.16.2.

who could do it
: A signed-in manager holding `manage_themes`, the capability the action has needed
  since SEC-2026-07 (0.7.19). Before 0.7.19 the cookie path was not capability-gated,
  so any signed-in manager account. Not reachable with a token (the action is
  cookie-only) or anonymously - though once a link was planted, anyone could fetch what
  it pointed at.

threat delta
: Information disclosure, and through it elevation of privilege. Whatever the web
  server's user can read, served to anyone at a public URL, where the front end follows
  symbolic links (Apache with `FollowSymLinks`, nginx by default). On a lazysite host
  that includes the engine tree beside or inside the docroot - `lazysite/auth/` is
  group-readable by the web user, so the auth secret `lazysite/auth/.secret`, the
  account and group stores - and the site's configuration, its form submissions and any
  file of the host the web user may read. A session cookie is an HMAC under that
  secret, so whoever read it could mint a session for any account, the operator's
  included. The holder of `manage_themes` is trusted with how every page looks, not
  with those files or that account, so this crossed the served-tree boundary
  (boundary 6) from inside. No trigger of ADR 0007's four fired: no interface, method,
  dependency or data was added by the fix.

controls
: The member check runs before extraction (`isSymbolicLink`, then `@DANGEROUS_EXT`),
  so nothing reaches the staging directory or the mirror. t/integration/336 drives the
  manager's own upload as a signed-in person and fails with the change reverted (the
  link is in the mirror). t/tools/290 holds the check to naming every link, with its
  target and the remedy, to removing none, and `lazysite repair` to counting such a
  site as needing a human.

residual risk
: A link already planted by an upload before 0.16.2 stays in the mirror until an
  operator removes it; the upgrade's own health check names it (SM1304, ruling 42), and
  ruling 43 takes no host-wide sweep before the release. A secret it may have served
  stays valid until rotated: the manager's Sessions page, "Log out all users"
  (`rotate-auth-secret`), writes a new one and ends every session and preview cookie.

verdict
: accepted, confirmed by the release manager on 2026-11-05. Recorded because it closed a
  bypass of a boundary this register names, as the SM1213 and SM1257 entries were. The
  remediation record ADR 0007 asks for stays for the certified release
  (`docs/compliance/OBLIGATIONS.md`).

### 2026-11-04 - SM1308, SM1309, SM1311-SM1313 (0.16.3): a confined agent reached outside its scope, and a member could widen an area's rule

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-05 (ruling 65). Ruling 94 (2026-11-05): no exploitation of SM1308 or SM1309 is known, so there is no CRA Article 14 notification and no advisory; the 0.16.3 release notes carry what was exposed and what to do. Both were reported on 2026-10-27 by a site building a protected, agent-first intranet (gaps G3 and G4), verified against the source in the inbox triage of 2026-11-04 (T-01, T-02), and ruled on the same day (rulings 47 and 46): both are fixed in 0.16.3, the edge batch, with this entry. No exploitation outside the reporter's own test site is known. 0.16.3 is cut as an edge release, not marked security-critical, so the fixes reach each site by its own update channel.

what changed
: SM1308 (T-01). MCP's scope pass checks each path argument a tool declares and skips
  one that is absent or empty, so a grant confined to a scope, refused `/` when it named
  it, was answered from the whole document root when it named nothing: `list_files`
  defaulted to `/`, `search_files` walked the docroot, `list_pages` (which takes no path)
  walked it too, as did `delete_page`'s reference list and `rename_page`'s link rewrite,
  which saved pages outside the scope. The manager API's `pages` took no path, and its
  `list` with an empty path listed the docroot. And `search_files` quoted lines of any file
  it walked, with no per-file rule asked, where `read_file` refuses a file whose read list
  or address rule the caller does not pass. Shown, not assumed: the reporter's agent found
  a line of a page outside its area and was listed 108 site pages, and with the fix
  reverted t/unit/mcp/65 and t/unit/manager/415 reproduce each. A confined grant's missing
  or empty path is now its scope roots, every one of those walks starts there, and the
  search asks each file read_file's question (`_acl_denied`) before it quotes it.
  Rulings 59 and 60 close the two walks left: `audit_site` audits a confined grant's scope
  and lists a link outside it as outside the scope, never as broken (SM1311), and
  `list_pages` asks a page's rule before it lists the title (SM1312).
: SM1309 (T-02). A mode's list is decided by the longest match, so a rule on a subfolder
  replaces the enclosing rule there rather than narrowing it, and anyone with write access
  to a path may write its first rule. A member of a protected area, or the member's agent,
  therefore opened a subfolder to a non-member with one `set_permissions` call, and the
  non-member read its pages (the reporter measured 403, then 200). Longest match stays, so
  an operator can still carve a wider audience out of a private site (SM287, SM223).
  Writing a rule that admits, to read or to write, anyone the enclosing rule does not is
  now refused unless the operator or the enclosing rule's owner writes it, naming the
  enclosing rule; a move that would carry such a rule inside the area is refused the same
  way, since a move carries the rules under it to the target (within ruling 46, ruling
  64). `lazysite check` names each stored rule of that kind for the operator to review,
  and changes nothing (SM1313, ruling 61).

affected versions
: SM1308: 0.7.19 (2026-07-16), when MCP and the control API began confining a partner to
  its scope (SEC-2026-07 M2, SM155), to 0.16.2. Before 0.7.19 nothing confined a partner,
  so there was no scope to reach outside. The search's missing per-file check is older:
  `search_files` shipped in 0.4.11 (2026-06-25) and has quoted files under a read rule
  since then. From 0.10.8 (SM286) such a file is moved out of the document root, so after
  that it is reached only where content stayed in the docroot: a section protected before
  0.10.8 and not re-applied, or a rule carrying only address lists (SM1134, 0.15.10),
  which moves nothing.
: SM1309: 0.10.5 (2026-08-09), when a folder rule began to govern its section by longest
  match (SM181, SM223; on the manager, MCP and WebDAV from SM268 H3 in the same release),
  to 0.16.2. The move route is from 0.10.19 on WebDAV (CF-2) and 0.10.32 on the manager
  (SM518), inside that range.
: Both are fixed in 0.16.3.

who could do it
: SM1308: an MCP grant holding `mcp` and `manage_content` and confined to a scope (a token
  or OAuth partner whose account's group a domain names in `allowed_groups`); on the manager
  API, a signed-in editor or a token so confined, through `pages` (`manage_content` or
  `manage_nav`) and, for a cookie session, `list` with an empty path. It could read the
  names, titles and text of pages outside its scope, other domains' among them, and, through
  `rename_page`'s link rewrite, change the links in them. The search's per-file half reached
  any `manage_content` grant, confined or not, for the files described above. Not
  anonymous, and not a write beyond the link rewrite.
: SM1309: an account that may write a path inside a protected area: a member of the
  area's write list (or, with no write list, anyone with `manage_content` there), through
  the manager, the control API, MCP `set_permissions`, `lazysite acl set` as that account,
  or a move over the manager, MCP or WebDAV. The audience it could add is any account or
  group, so the area's content reached people its owner had not admitted; with a write
  list, they could change it too. Not anonymous: an anonymous visitor matches no read list.

threat delta
: Information disclosure, and for SM1309 elevation of privilege inside the access model.
  SM1308 crossed the confinement boundary SEC-2026-07 drew between a domain's partner and
  the rest of the instance; SM1309 let a member decide an audience the area's owner
  decides, which the documented "a folder rule gates its section" read as closed. No trigger
  of ADR 0007's four fired: the fixes add no interface, method, dependency or data. The
  refusals are new answers on existing calls (`widens-enclosing-rule`; a confined
  listing's `scope_roots`).

controls
: SM1308: `_walk_roots` (the grant's scope roots, nested ones dropped) for every MCP walk;
  `Files::action_list_scope_roots`, the one answer to a confined listing that names no
  folder on both doors; `outside_all_scopes` asked again of every search candidate; and
  `Acl::_acl_denied` at each file's first matching line, before the match is counted.
  t/unit/mcp/65 and t/unit/manager/415 fail with the change reverted.
: SM1309: `Acl::widening_refusal` (the enclosing rule by the readers' own walk with the
  path's key taken out; only principals the path's present rule does not already admit;
  nesting and case as the readers read them), asked by `Files::action_acl_set`, which
  every rule writer calls, before it writes or answers a dry run; and
  `Acl::move_widening_refusal`, asked by `Files::action_move` and WebDAV MOVE before
  anything moves. t/unit/mcp/66 and t/unit/dav/36 fail with the change reverted.

residual risk
: SM1308: protected content is not searched at all (T-15, 0.16.4).
: SM1309: a carve-out a member wrote before 0.16.3 is honoured until an operator removes
  it. The check is on writing; `lazysite check` names each such rule as a WARN and changes
  nothing, and `lazysite repair` leaves it for a person (SM1313). A group's membership is
  read when the rule is written, so a group a carve-out names admits whoever joins it
  later, as it always has. A site package restore (`site_apply`) writes its rules as
  packaged; it is an operator's act and is not checked (ruling 62).

verdict
: accepted, confirmed by the release manager on 2026-11-05. Recorded because each
  closed a bypass of a boundary this register names (confinement; the access rule), as the
  SM1257 and SM1303 entries were. The 0.16.3 notes tell an operator to read the check's
  new warning and review each rule it names (ruling 61).

### 2026-11-05 - SM1270, SM1272, SM1273, SM1275-SM1280, SM1283-SM1286, SM1290, SM1291, SM1294, SM1295, SM1299, SM1310, SM1314, SM1315 (0.16.3): access, serving, Odoo and release-path changes with no trigger

Assessment drafted by the developer agent at the 0.16.3 compliance walk; confirmed by the release manager on 2026-11-05 (ruling 93). The rest of 0.16.3 is styling, wording and tests and moves no control: SM1274 (Dismiss all), SM1288 and SM1289 (stylesheets), SM1296 (get_permissions names the rule that governs a page; it reads and changes nothing), SM1297 (an empty `maintenance` means off, as absent did), SM1298 (one warning wording), SM1301, SM1302 (test harness) and SM1316 (the updater's command written with one stage).

what changed
: Access. SM1270: the control API `acl-remove` with no path or an empty one, which
  removed the site-wide rule, is refused on every channel and in
  `Files::action_acl_remove`; `path=/` removes it (ruling 17). SM1272, SM1273: `lazysite
  repair` runs the users tool's top-up (`group-reach`) for each manager group, so a
  capability a release added is granted there and then, where it was granted on the next
  use of the users tool (SM645); a declined one stays declined (ruling 25). SM1310: MCP
  `replace_text` saves with the modification time it read, so a page changed under it is
  refused as a conflict. SM1294: `permissions_policy_allow`, an optional ceiling on the
  browser features a page may ask for (ruling 29).
: Serving. SM1284: the `/docs` manual ships in the engine tree
  (`{LAZYSITE}/templates/docs/`) and serves at `/docs/` whenever the site has no page of
  its own there; access rules over `docs/` govern it by the path it serves at, and it
  stays out of the site's search, sitemap, feeds and `llms.txt` unless
  `engine_docs_public: true`. The upgrade removes each docroot copy whose checksum still
  matches the install state, with its cached renders, and keeps an edited one (rulings 27,
  32, 34, 35). SM1283: the render path's content-root confinement accepts a source the
  system-page fallback itself chose when its real path is under one of the engine's page
  trees; every other source is confined as before. SM1285: a new site has no starter pages
  unless `--starter` asks (ruling 33); SM1286: `lazysite starter --remove-unmodified`
  removes the unmodified ones, as the site user, never as root, audited, never an edited
  page or one the site needs (ruling 34). SM1295, SM1299: `/odoo-signin`, a system page
  for a site whose sign-in is the Odoo login (SM1160), present only while
  `odoo_site_signin` is on, reachable in maintenance as `/login` is, returning to `?next=`
  only when it is a path on the site (rulings 36-39).
: Themes over MCP. SM1291: MCP `install_theme` (`manage_themes`) installs a theme zip
  through `Manager::Themes::action_theme_upload`, the function the manager's Upload Theme
  calls, so the theme upload, cookie-only until now, is reachable with a token. SM1290: MCP
  `preview_page` takes `theme` (`manage_themes` or `manage_layouts`, with
  `manage_content`) and renders with an installed theme that is not active, writing
  nothing.
: Odoo. SM1275-SM1279: a run that ended unknown is read back and resumed, and a change no
  read can tell is settled by its maker or a holder of `settle_odoo_writes`, a capability
  the Odoo extension declares (every operator group holds it, an older site's by the SM645
  top-up); the manager, the control API and MCP list, settle and dismiss such runs, and an
  open one is kept until it is settled or dismissed (rulings 10a-10c). SM1280: a binding's
  `address_profile` gives its operation 1 or 0, whether the call came from inside a named
  address list, never the address (rulings 3, 58).
: Release path. SM1314: `release.sh build --security-critical` refuses without `--final`
  (or `--certified`). SM1315: the deploy hook (`tools/lazysite-deploy.sh`) reads the
  `release-manifest.json` inside the tarball it deploys and passes the Hestia updater
  `--force-security` when the manifest declares `security_critical` (ruling 45).

threat delta
: None of ADR 0007's four triggers fired: no new interface (`install_theme`, the
  `odoo-*` run actions and `/odoo-signin` are actions and a page on existing surfaces, as
  SM301 and SM1263 were), no new sign-in method (`/odoo-signin` is a page in front of
  SM1160's), no new dependency and no new restricted data (SM1280 passes one bit and
  never the address). The questions are these. SM1291: the code path SM1303 exposed
  becomes reachable by a token (Elevation of privilege, through what an upload can place
  in the served tree). SM1283, SM1284: content served from outside the document root, on a
  path an access rule governs, and the upgrade deleting files in the docroot (Information
  disclosure; Tampering). SM1299: a sign-in page that redirects (Spoofing, through an open
  redirect). SM1276: a new capability that decides whether an ERP write happened
  (Tampering, of the record of what Odoo was sent). SM1273: capabilities granted inside a
  repair (Elevation of privilege). SM1315: a field of the deployed release widening which
  sites the deploy reaches.

controls
: SM1291: the upload's checks are the function's, so the token path has every refusal the
  manager's has, 0.16.2's among them (no symbolic link, no file type the web server runs,
  the site's upload limit, no absolute or `..` entry), and nothing is activated; the audit
  row is `theme-upload`'s and `delete_theme` reaches only what the caller installed (SM262).
  t/unit/mcp/61. SM1283: the exception is for a source the fallback chose, resolved with
  `realpath` (t/integration/340). SM1284: the engine's page is named by the path it serves
  at, so a rule, address list, draft section or section theme over `docs/` holds it; the
  site's own page wins; the upgrade removes only a copy whose checksum matches what it
  installed, and `lazysite check` names an edited copy that shadows the engine's
  (t/tools/280, t/unit/processor/160). SM1286 runs as the site user and refuses root.
  SM1299: `Lazysite::Util::sanitise_next`, the one check behind `/login` and
  `/odoo-signin`, now also refuses a `//` anywhere in the path. SM1276: the capability is
  grantable only where the extension is installed; a dismissal sends nothing to Odoo; each
  decision is one call record and one audit line naming the run; a visitor never resumes a
  public binding's run. SM1273: the top-up is SM645's, on an operator's explicit
  `repair`, and grants nothing a group declined (SM685 stands). SM1315: the deploy hook
  already runs, as root, whatever release it finds in its dist directory; the key is read
  from that same tarball, a missing, false or unreadable manifest adds nothing, and the
  hook still deploys only a strictly higher version. SM1314 makes a security release a
  stable cut, so the standard deploy reaches every site and no push is left to a hand.

residual risk
: SM1291: a token holding `manage_themes` can now install a theme's CSS and fonts site-wide
  as the manager's upload could, which is what the capability grants. SM1284: a site that
  relied on deleting `docs/` to hide the manual now serves the engine's copy; access rules
  over `docs/` still govern it. SM1276: a holder of `settle_odoo_writes` can record a write
  as made that was not, or the reverse; OOM reads each change back first, and only a change
  no read can tell reaches a person. SM1315: whoever can place a tarball in the watcher's
  dist directory decides what is deployed, as before.

verdict
: accepted, confirmed by the release manager on 2026-11-05. No trigger fired;
  recorded because access, the served tree, the theme upload's reach, an Odoo control and
  the deploy path moved, as the 0.16.1 entry of 2026-10-23 recorded its own.

### 2026-11-06 - SM1142 (0.16.4): one name for extensions, on disk, in lazysite.conf and on the wire

Assessment drafted by the developer agent at the 0.16.4 compliance walk; confirmed by the release manager on 2026-11-06 (ruling 127). 0.16.4 is SM1142 alone (ruling 63), cut as an edge release, not marked security-critical. Ruling 95: the response keys move with the rest of the wire (`extensions` on extension-list and whoami, `capability_extension` on groups-read), a breaking change for an external reader, recorded in the CHANGELOG and UPGRADE.md.

what changed
: On disk. The engine's extensions ship in `extensions/` beside the docroot (deb:
  `/usr/share/lazysite/extensions`), and every lookup of an extension's script asks one
  resolver, `Lazysite::Extensions::locate` (t/lint/306 refuses another). A site's
  `lazysite.conf` lists the enabled ones as `- extensions/<file>.pl` under
  `extensions:`, the only spelling a reader accepts.
: The upgrade step. `install.pl`'s one-time `extensions-rename` moves each entry left in
  the old directory beside the docroot into `extensions/` (a copy of a shipped file the
  site edited is kept beside the release's, under a suffix naming the old directory),
  rewrites the conf's list and its
  entries so every extension that was on stays on, re-points a cgi-bin symbolic link into
  the old directory at the moved file, rewrites a start page stored as the old Extensions
  page, removes the emptied old directory, and lists what it did in the upgrade summary
  under `Extensions:`. It is recorded as done in the install state only when it ran
  without a warning, so a step that warned runs again on the next upgrade. On HestiaCP
  the root-run deploy (`lazysite-hestia-deploy.sh`) makes `extensions/` and gives it and
  the old directory to the site user before the install, and removes the old directory
  with `rmdir` after it.
: On the wire. The actions, the parameter and whoami's switch in the old spelling
  are refused with `not-found`, naming the `extension-*` spelling, before
  authentication. The responses name `extensions` (extension-list, whoami) and
  `capability_extension` (groups-read) (ruling 95). An audit row for the seven extension
  actions records `extension-*` where it recorded the old spelling, SM831's
  `spelling=deprecated` flag goes with the spelling, and the runner's refusal of a
  disabled extension logs as `extension-gate`. The manager pages are
  `/manager/extensions` and `/manager/extension-config`; the old addresses are not kept.
  MCP's tool names, arguments and responses are unchanged; its descriptions say
  extension.
: `lazysite check` names, by line, a list or an entry in the old spelling written
  back by hand, and an old directory left beside the docroot.

threat delta
: None of ADR 0007's four triggers fired: no new interface (actions, parameters and
  pages are renamed, none added), no new sign-in method, no new dependency and no new
  restricted data. The questions are these. The step moves files and re-points links in
  every site's tree, on HestiaCP after a root-run `chown` (Tampering; Elevation of
  privilege, through a link planted in the old directory or a link re-pointed out of the
  site). The conf rewrite decides which extensions run, the login rate limiter among them
  (Denial of service, against guessing, if the limiter read as off). The audit's action
  names change (Repudiation: a reader filtering the old names stops matching). The
  old-spelling refusal answers before authentication (Information disclosure).

controls
: The step refuses to run unless its two directories resolve to the old directory's
  name and `.../extensions`, skips an old directory that is itself a symbolic link, moves each
  entry with `rename` (a link is moved as a link, never followed), and never overwrites:
  an entry whose kept-copy name is taken too is left in place and named. It
  re-points only a
  cgi-bin link whose target is a file in the old directory, and only at a regular file of that name
  in `extensions/`. The conf and the start-page store are rewritten through
  `_replace_conf`, a temporary file renamed over the original with its mode and group,
  as the other conf conversions are. The root-run `chown -R` is the one the deploy
  already ran on the old directory with the docroot, `lib/` and `tools/` (it does not
  follow links); the removal is `rmdir`, which removes only an empty directory. The rate
  limiter's entry is converted with the rest, `login-rate-limit-on` runs after the step,
  and `lazysite check` says when the limiter is not in force (SM798) as well as naming
  an old-spelling line. The refusal says how an action is spelled and nothing about the
  site. t/tools/306 (the step), t/tools/307 (the Hestia deploy's order and its
  removal), t/unit/manager/168 (the refusals), t/journey/06 (a pre-rename site upgraded
  in place: the sign-in CGI's rate limiter, the data gate, the runtime's start gate, the
  notifier and the registry see what they saw before); t/lint/306, t/lint/307.

residual risk
: A reference the upgrade cannot see stays the operator's: a crontab or pipe naming the
  old directory's `stats.pl` or `form-smtp.pl` stops running (a form's mail pipe stops
  sending), a script on the old spelling is refused, a reader of the old response keys
  reads nothing, and an audit filter on the old action names matches no row written
  from 0.16.4. UPGRADE.md and the 0.16.4 notes list all four. An
  old-spelling entry line written back by hand under `extensions:` reads as off in the manager and as on in
  the notifier and the processor nav, which match an entry by its file name (older than
  the rename and not widened by it); `lazysite check` names the line. A step that warned
  leaves its files in the old directory, run by nothing, until the next upgrade.

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired;
  recorded because the upgrade moves files and links in every site's tree (on HestiaCP
  after a root-run step), decides which extensions stay on, the login rate limiter among
  them, and changes what an external reader and the audit trail see (ruling 95).

### 2026-11-05 - SM1324 (0.16.5): a protected folder keeps a history, by choice

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 127). Ruling
50 (T-16) made history for a protected folder an opt-in. It creates a second copy of
protected content, so it is recorded here.

what changed
: A folder rule may carry `history: true`. The folder's versions are kept in a second git
  repository whose work tree is the private store, with its own object store, at
  `<store>/lazysite/git` (02770, as the store). The public repository never holds them,
  so a git-sync remote never receives them. Off by default: a site with no such rule never
  creates the repository.

who can do it
: whoever may set the folder's rule (`Files::action_acl_set`: the operator, or the rule's
  owner), on the manager, the control API, MCP and the CLI.

who can read it
: whoever may read the file. Every history reader resolves its target through
  `_git_target`, which applies the file's read rule; a restore goes through `action_save`
  and its write rule; the overview filters each path by the read rule (SM683 step one).

data and privacy
: a second copy of protected content, kept for as long as the repository is kept. A
  folder's flag covers the rules nested in it unless one says `history: false` (ruling
  100), so a nested folder an owner did not think about is copied too unless it says
  otherwise. Clearing the flag or removing the rule keeps what was recorded; only the
  operator deletes it, with `lazysite acl purge-history` (ruling 99), which rewrites the
  folder out of the history and prunes its objects, and is audited. It is in a site
  backup, as the store is, and a backup taken before a purge still holds it. The public repository still holds a
  file's versions from before its folder was protected (SM683's third step, open).

residual risk
: the repository's permissions are set when it is made and are not probed by
  `lazysite check`.

verdict
: accepted, confirmed by the release manager on 2026-11-06 (ruling 125): the
  new-processing-of-restricted-data trigger the walk records below is contained.

walked
: At the 0.16.5 compliance walk (2026-11-06), against the code on the stack's tip: the
  repository is made 02770 inside the private store (`Lazysite::ProtectedHistory`), the
  purge is the operator's and audited, and `lazysite check`'s mode probe covers the
  docroot's `lazysite/git`, not this one, as the residual risk says. ADR 0007's
  new-processing-of-restricted-data trigger fires: protected content gains a second
  store, kept for as long as the repository is, as SM286's move of where protected
  content lives fired it. The entry above is that trigger's assessment; the release
  manager confirms it with the verdict. No other trigger fires: the `history` key is a
  new value on the existing rule writers, and the readers are the existing history
  actions.

### 2026-11-05 - SM1325 (0.16.5): a site can audit the AI reads of its content

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 127). Ruling
50 (T-17) made an audit of successful AI reads a per-site opt-in. It adds personal data to
the trail, so it is recorded here.

what changed
: `audit_reads: on` in lazysite.conf records each successful MCP `read_file`, `read_page`,
  `view_version` and `preview_page`, and a token's control-API `git-show`, as one `ok` row
  (time, account, path, address, origin) in `logs/audit-reads.log`, beside the trail
  (ruling 97). Off by default; any value
  but on is off. A signed-in person's reads and WebDAV are not recorded.

who can switch it
: an account or token holding `manage_config` AND `audit_switch` (the Config page,
  `config-set`), the gate of the trail's own switch (ruling 96); and whoever edits
  lazysite.conf on the host. The switch itself is on the change trail.

data and privacy
: the trail gains which account read which file, and when, and from which address. That
  is about agents' accounts, and it names protected paths to whoever may read the audit
  (the Audit page's AI reads view, scoped as the trail is). It is kept and rotated as the
  trail is (the logrotate stanza covers `logs/*.log`: weekly, eight kept, where installed),
  and forwarded to syslog if `forward_audit` is on.

residual risk
: volume, bounded by rotation only. The reads have their own file and view, so they do
  not push a change off the change view.

verdict
: accepted, confirmed by the release manager on 2026-11-06 (ruling 125): the trigger
  the walk records below is contained. Added at the 0.16.5
  compliance walk: the entry as filed carried no verdict.

walked
: At the 0.16.5 compliance walk (2026-11-06), against the code on the stack's tip: the
  rows go to `logs/audit-reads.log` (`Lazysite::Audit`), and the Config page's switch
  needs `manage_config` and `audit_switch` together (`Manager::Config`). ADR 0007's
  new-processing-of-restricted-data trigger fires: which account read which protected
  path, when and from which address, is personal data added to a log, as SM1219's account
  names in the visitor log fired it (2026-10-20). The entry above is that trigger's
  assessment. No other trigger fires: the switch is a new key on the existing Config
  page and `config-set`, and the view is a filter on the existing Audit page. Telling the
  people whose agents' reads are recorded is the operator's, as SM1219's notice is
  (OBLIGATIONS.md, the operate-side row added at this walk).

### 2026-11-05 - SM1332-SM1334 (0.16.5): a domain grant adds, the primary can be granted, and a group can pin

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 127).

what changed
: Ruling 78. The primary site is a grantable row in the domain list (the bare
  `allowed_groups:` line in `lazysite.conf`). A grant there adds the scope `/` (the
  docroot, `DomainAccess::PRIMARY_SCOPE`) to its members; grants add, so an account keeps
  the other domains it is granted. An account granted nothing keeps the primary, as
  before. `caller_may_reach_domain` reads `/` as the primary only; the content checks read
  it as the whole docroot, as they read an unbound account's empty list.
: SM1333: the primary's row is written through `domain-set` with host `(default)`
  (control API, MCP `domain_set`, `lazysite-domains.pl`, the Domains page), access
  keys only; a secondary row no longer displays the primary's access as inherited.
: SM1334: a domain's `locked_groups` pins every member of the groups it names, as
  `locked_users` pins an account; a pin on the primary confines to the primary; a
  request's scopes are held inside the account's whole, so a group its address leaves
  out cannot lift a pin.

threat delta
: Elevation of privilege is the question: a scope that by path contains every domain's
  content root, read as such by the domain rule, would reach every domain. It does not:
  the domain rule sets it apart (t/unit/manager/425 holds beta.test out of reach of a
  caller granted alpha and the primary), and the sub-user ceiling lets it meet only
  itself. Reach widens only through an explicit grant on the primary's row, and only to
  what an unbound account already had there - the primary's content, which by path is the
  whole docroot as it always was for an unbound account, and the primary's
  instance-wide settings (SM976 R1, for a caller not confined to other domains). Nothing
  widens at upgrade: no primary row named a group before (t/unit/lib/210). No trigger of
  ADR 0007's four fires: no interface, method, dependency or data is added; the row is a
  new value for an existing key, written through the existing `domain-set`.
: SM1334 only narrows: a pin removes domains and never adds one, and it closes a
  widening the group pin would otherwise have opened (a request's group left out by its
  address taking the pin with it; t/unit/lib/211).

controls
: One resolver (`DomainAccess::effective_scopes`, with the processor's rooting copy held
  to it by t/unit/processor/175) and one domain rule (`caller_may_reach_domain`, asked by
  every host-addressed action, t/lint/218). Writing the primary's row needs what writing
  any domain's access does: `manage_domains` and `manage_users`, and a confined caller
  reaches the row only when it already reaches the primary.

residual risk
: An account granted the primary reaches the primary's content as an unbound account
  does, and by path that holds the other domains' folders (sites/...). This is today's
  unbound reach, carried over; whether the primary's content should exclude the other
  domains' roots was put to the release manager: ruling 126 (2026-11-06), it will, for
  granted and unbound accounts alike, in 0.16.6.

verdict
: accepted, confirmed by the release manager on 2026-11-06.

walked
: At the 0.16.5 compliance walk (2026-11-06): no trigger fires, as the entry finds. The
  question in the residual risk (whether the primary's content should exclude the other
  domains' roots) was carried to the 0.16.5 "what a person must confirm" list in
  OBLIGATIONS.md and ruled there (126).

### 2026-11-05 - SM1343-SM1345 (0.16.5): an address rule's allow or deny moves from the list to the use

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 127).

what changed
: The release manager's request of 24 October 2026 (rulings 56-58, 105-108). SM1134's
  named address lists each carried a kind (allow or deny) fixed at creation; they are now
  address profiles with no kind, in `lazysite/auth/address-profiles.json`. Whether a
  profile allows or denies is the slot the rule names it in (`addresses` /
  `addresses_deny`, the manager's and sign-in's `_deny` keys, a session binding's), so one
  profile may be allowed by one rule and denied by another. SM1189's "wrong kind" refusal
  (a rule naming a list in the other slot refused everyone) goes with the kind. The names
  are renamed outright (actions, MCP tool, CLI, store, page, the template test
  `visitor.in_profile` / `visitor.in_any_profile`); an old action, tool or command is
  refused naming the new one, and a `kind` sent is refused by name. The upgrade converts
  the store once (same names and entries; the old file kept as
  `address-lists.json.converted`) and rewrites the site's template calls, reporting each
  file. The Files card and the Groups page choose Allow or Deny per profile.

threat delta
: A control's semantics change: what a stored name means is now decided by where it is
  used, not by the record it names. Elevation of privilege is the question: a rule whose
  effect widens with no edit to the rule. Every rule a save could write already named its
  list in the slot its kind meant, so for those nothing changes. A rule in the other slot
  (a hand edit only) refused every visitor before and now applies in its slot - it can
  widen. And a store left unconverted, read as empty, would let every deny rule block
  nobody.

controls
: `Lazysite::Auth::AddressProfiles::decide` is still the one answer: deny wins, every layer
  must admit, a faulted store denies wherever a profile is named, a name the store does not
  hold admits nobody where it is allowed. A site with `address-lists.json` and no profile
  store is a fault (`unconverted`), not an empty store: every rule naming a profile
  refuses, and the writer will not start a profile store beside it. The conversion never
  overwrites a profile store, leaves an undecodable old store in place (still refusing),
  and is re-tried until it finishes. `lazysite check` names every rule whose slot differs
  from its old list's kind (read from the kept `.converted` file, ruling 106) and every
  template call left under the old names (which are now false). Writes stay the operator's
  and cookie-only; a profile a rule names is not deleted without a second confirmation.
  t/unit/auth/63, t/integration/144, 145, 266, t/unit/tools/85, t/tools/315, t/lint/320.

residual risk
: A hand-edited wrong-slot rule widens at the upgrade until the operator acts on the
  check's warning; the 0.16.5 notes tell operators to run `lazysite check` after
  upgrading. A template call written back under an old name is false (fails closed for a
  block shown only inside a profile, open for one hidden from it) until the check's
  warning is acted on. The template rewrite edits files outside content history.

verdict
: accepted, confirmed by the release manager on 2026-11-06. Recorded because the
  meaning of an access control's stored value changes (the kind moves from the profile to
  the use), and the upgrade can widen a hand-edited rule; the check names each, and every
  fault on the way fails closed.

walked
: At the 0.16.5 compliance walk (2026-11-06), against the code on the stack's tip: the
  conversion keeps the old store as `address-lists.json.converted` and renames the
  template calls in the pages, layouts, themes, templates and private store
  (`install.pl`), `lazysite check` names an unconverted store, each wrong-slot rule and
  each old call, and the old action, tool and command names are refused naming the new
  ones (`ControlApi::Actions`, the users tool). No trigger fires: the actions, tool and
  page are renamed, none added, and no data is added. SM1321's `bad_url_exempt` (the
  2026-11-06 entry) names profiles too, membership only.

### 2026-11-06 - SM1335, SM1336, SM1339 (0.16.5): a theme's served copies follow its source, and are not written

Assessment drafted by the developer agent at the 0.16.5 compliance walk; confirmed by the release manager on 2026-11-06 (ruling 127; ruling 81; rulings 109-112, 120).

what changed
: SM1335. A write to a theme's source, on any surface (the manager's save, upload,
  delete, move and copy, WebDAV PUT, DELETE, MOVE and COPY, MCP `create_theme`, theme
  delete), re-mirrors that theme to every host's copy, the docroot's and each content
  root's (`Themes::follow_source_write`), or removes the copies when the source is gone,
  and drops the cached renders that link it. Before, a copy was written at activation,
  apply, domain-add and creation only. One theme per write, never the site's.
: SM1336. An installed theme (Upload Theme, MCP `install_theme`) and a copied theme
  (`theme-copy`, `copy_theme`) have their copies written by the same writer,
  `_mirror_theme_assets`, with the tokens and the fingerprint (SM830), where they were
  built by hand from `assets/` or from the docroot's copy.
: SM1339. A write into a host's `/lazysite-assets/<layout>/<theme>/`, the layout folder or
  `lazysite-assets` itself is refused for every caller, the operator included, naming
  the source to write instead (`served_artifact_refusal`, the SM976 F1 rule the choke
  point and WebDAV share). Reading a copy, copying out of one and removing the copy of a
  theme no longer installed are not refused. The theme and the layout a secondary domain
  serves as its own are read-only on every surface, as the primary's are
  (`active_artifact_refusal`, `Common::domain_active_artifacts`; rulings 109, 120).
  `list_files` and the Files page mark each copy `served_copy`. `theme-copy` and
  `copy_theme` take the theme by its path as well as by its name.

threat delta
: None of ADR 0007's four triggers fired: no new interface (the refusals and the
  `served_copy` mark are on existing actions; the theme's path is a new spelling of an
  existing argument), no new sign-in method, no new dependency and no new restricted data
  (a theme's assets are public by design). The question is SM1303's: what reaches the
  served asset mirror (boundary 6). Before, a theme's source reached a copy only at an
  activation or an upload, both checked; now every source write reaches every copy with
  no activation, so whatever lands in a theme's `assets/` - by a manager or WebDAV write,
  a restore or a shell - is published under `/lazysite-assets/` at the next write
  (Elevation of privilege, through a symbolic link to the session secret, as in SM1303;
  Tampering, through a server-run file). The refusal on the copies narrows: no writer,
  the operator included, edits a published copy directly.

controls
: `_mirror_theme_assets` is the one writer of every copy, and refuses to switch in a copy
  whose `assets/` holds a symbolic link or a file type the web server would run
  (`_mirror_unsafe_entry`: SM1303's two archive checks, links listed and never followed),
  keeping the copy it had and logging the entry. The copy is built in a staging directory
  and swapped in, as before. A write to a source needs what it did: the theme's layout
  capability and the path's own reach; a secondary domain's active theme and layout are
  refused to every caller, so a domain's served look changes only by copy, edit and
  activate with `host`. t/unit/manager/430, 431, 432, t/unit/dav/38, t/unit/mcp/73,
  t/integration/116.

residual risk
: A theme's source holding a link or a server-run file stops reaching its copies, and
  says so in the log and the write's answer, until it is removed. An edit to a theme
  reaches every visitor of every page that uses it at once, with no activation step to
  review it. A copy planted before 0.16.2 stays until `lazysite check` names it and the
  operator removes it (SM1304; OBLIGATIONS.md).

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired;
  recorded because the path into the served asset mirror (SM1303's) now runs on every
  theme write, and a served copy is refused to the operator.

### 2026-11-06 - SM1321, SM1322, SM1327, SM1328, SM1340, SM1341, SM1347, SM1365 (0.16.5): access, sign-in, serving and Odoo changes with no trigger

Assessment drafted by the developer agent at the 0.16.5 compliance walk; confirmed by the release manager on 2026-11-06 (ruling 127). The rest of 0.16.5 moves no control: SM1330 and SM1346 are the test harness and the pinned OOM snapshot in `t/vendor/oom` (0.42 to 0.44, never installed; lazysite's code is unchanged by it, ruling 82), and SM1342 is the manual's anchors. The other changes of 0.16.5 have their own entries: SM1324 and SM1325 (2026-11-05, each firing new-processing-of-restricted-data, recorded at this walk), SM1332-SM1334 and SM1343-SM1345 (2026-11-05), SM1335, SM1336 and SM1339 (2026-11-06).

what changed
: SM1321, the bad-URL blocker (rulings 48, 83, 84). A path that resolves to a regular file
  under the docroot is never counted as a probe (`Lazysite::BadUrl::site_has_file`: the
  path less its query, percent-decoded once, plain segments `lstat`'d from the docroot
  down; a `.` or `..`, a symbolic link on the way, a dot name, the engine tree, a NUL or a
  backslash is not the site's file). Loopback (127.0.0.0/8, ::1) is always exempt, never
  counted or refused, a block on file included; `bad_url_exempt` names address profiles
  whose addresses are exempt too, and the value `none` removes loopback's exemption. The
  Config page refuses an address, an unknown profile, or `none` beside names.
: SM1322, `/login` (rulings 49, 85). `lazysite-auth.pl?action=session` (GET) answers only
  `signed_in` yes or no for the request's own cookie, from
  `Lazysite::Auth::Session::request_session`, the verdict every surface asks; `no-store`,
  logged as a session line, and a no clears the display marker. The chrome script asks
  it on a page carrying `data-ls-auth-check`. "Sign in as someone else" is the sign-out
  with `then=signin`, landing on the sign-in page with `next` through `sanitise_next`.
: SM1327, MCP `write_file` (ruling 51). An optional `base_mtime` makes a write conditional
  on the version read: stale, or for a file gone, nothing is written and the answer is a
  conflict. `rename_page`'s alias and link rewrite save with the time they read.
: SM1328, the Odoo name (ruling 52). `odoo_display_name` in the Odoo extension's
  settings is said by the sign-in dialog, `/odoo-signin`, `/login`'s link, the browser
  helper's messages, the page endpoint's errors and the Unknown Odoo writes panel; one
  reader, `Lazysite::Odoo::Name`, and the helper script carries it as an attribute.
: SM1340, the design guide (rulings 79, 114). `design_guide: /path`, and
  `alias.<host>.design_guide` for a domain, put a link at the head of `/docs/layouts` and
  `/docs/ai-briefing-layouts`; only a same-site path counts (the processor's copy of
  `sanitise_next`'s rule), written through `url_safe`.
: SM1341, the AI docs (rulings 80, 113, 115). Connect an AI assistant
  (`/docs/ai-connector-setup`) becomes public, carrying the endpoints, the connection
  modes and how a client authenticates (pairing key, access token, checking access), with
  placeholders only; `.well-known/ai-partner` lists it. The tools reference stays
  signed-in.
: SM1347, Odoo results (rulings 103, 104). A write Odoo did not keep names its fields
  (`not_kept`), never the values asked or found, with a note the helper draws as text;
  `refused/access` and `refused/missing` each have their own sentence.
: SM1365, the ACL 403. A signed-in visitor refused by an `auth/acls.json` read list who
  opens a page gets the site's 403 page, naming the list's groups (never a user on it), as
  the front-matter group gate does; a file keeps the short 403.

threat delta
: None of ADR 0007's four triggers fired: no new interface (`action=session` is an action
  on the existing sign-in CGI, as `/odoo-signin` was a page on existing surfaces (SM1299); `base_mtime`,
  `bad_url_exempt`, `odoo_display_name` and `design_guide` are a parameter and keys on
  existing surfaces), no new sign-in method (the session check asks the existing
  verdict), no new dependency and no new restricted data. The questions are these.
  SM1321: an exemption on a guard (Denial of service: the blocker counts nothing from an
  exempt address, and behind a front end `trusted_proxies` does not cover, every visitor
  is loopback; a STRIDE row records it), and a path resolved against the disk from a
  request (Information disclosure, by probing which files exist). SM1322: an
  unauthenticated endpoint about a session (Information disclosure, Spoofing). SM1328,
  SM1340: a site-set value written into pages and scripts (Tampering, by markup in the
  value; Spoofing, by an open redirect through the link). SM1341: how a client
  authenticates, readable before sign-in (Information disclosure). SM1365: the 403 page
  names groups (Information disclosure). SM1347: what an ERP write held reaching a page
  (Information disclosure). SM1327 reduces Tampering: a lost update between two writers.

controls
: SM1321: the file test changes only whether a hit is counted, never what is served, and
  answers the same as a fetch of the path would; the exemption is asked only for an
  address on file or a probe about to be counted, of the address `request_address` gives
  under `trusted_proxies` (SM929); profile names only, validated at save, and
  `lazysite check` names an unknown one (t/unit/lib/98, t/integration/296). SM1322: the
  answer is one bit about the requester's own cookie, never why; nothing is set but the
  marker's clearing, and the HttpOnly cookie is left to the endpoints that own it
  (t/unit/auth/74). SM1328: the name is set by a holder of the extension's settings and is
  escaped where it is written (t/unit/odoo/121, t/unit/processor/172). SM1340: a full URL,
  `//`, a backslash or any character outside a path's is no guide at all
  (t/unit/processor/180). SM1341: the page carries placeholders only, held by
  t/lint/311, and describes the engine's own mechanisms, which ship in every release's
  source; no site's addresses, accounts or credentials are on it. SM1365: the groups are the ones the front-matter gate's 403 already names for a
  page; users on the list are never named; draft sections keep their 404 and anonymous
  requests the bounce to sign in (t/integration/345). SM1347: field names only
  (t/unit/odoo/122-124). SM1327: t/unit/mcp/70.

residual risk
: SM1321: a site behind a front end on the same host with `trusted_proxies` unset (the
  default trusts the private ranges, not loopback) counts no probe until it is set (the
  STRIDE row); `lazysite check` warns about it only where address rules are in use, so
  UPGRADE.md says to name such a front end. A probe can learn whether a path is a real file by whether it is counted,
  which a fetch of the path already tells it. SM1341: a site that kept the setup steps
  private by the signed-in manual now publishes them; an access rule over `docs/` or a
  page of the site's own at that path governs it (SM1284). SM1365: a signed-in visitor
  refused a folder learns the names of the groups that may read it, as a front-matter
  gate already told them. SM1322: the answer is uncached and per request, so it is one
  more request a page makes while the marker is set.

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired;
  recorded because a guard's exemption, the sign-in page's check, a page's public status
  and what a refusal names moved, as the 0.16.3 entry of 2026-11-05 recorded its own.

### 2026-11-06 - SM1369 X0, X1 (0.16.6): an extension's own code can be loaded into a core process

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 134).
Ruling 55; the design is the extension-hooks proposal, whose security model (G-1 to
G-10, and what an extension can never do) these slices begin to build.

what changed
: X0. `t/lint/321` fails a new core line that names Odoo (`odoo`, `OOM`, `oomd`; ruling
  136 counts Odoo's names only, not every extension's script name); the lines there today
  are an allow-list that may only shrink. No behaviour changes.
: X1. An extension's `owns` may declare `hooks` (a mapping) and `requires` (extension
  ids). `Lazysite::Extensions::Hooks` validates both. The manager writes
  `lazysite/extensions.index.json` from the enabled extensions' descriptors on enable,
  disable and save, and `install.pl` does it on every upgrade and reinstall, as the
  site user. `Hooks::call_hook` loads an indexed function from the extension's payload
  lib (`extensions/<stem>/lib`, put on `@INC` by `Lazysite::Extensions::add_payload_lib`)
  and calls it in the calling process. Enabling an extension whose `requires` names one
  that is off is refused by name. In this release no hook kind is live: every
  declaration of one is refused, naming the slice that builds it, and no core code calls
  `call_hook`.

threat delta
: ADR 0007's new-external-interface trigger fires. Until now an extension ran only as
  a separate process (`--describe`, its declared actions); X1 builds an interface
  through which an extension's own Perl runs inside a core process - the manager, and
  from later slices the request path - with that process's rights, its open handles and
  its memory. Nothing reaches it in 0.16.6 (no live kind, no caller), but the interface
  is built here, and each later slice adds only a caller, so the assessment is recorded
  now rather than at the first caller. The other three triggers do not fire: no sign-in
  method (H-1 is X4), no new dependency (Cwd, JSON::PP and Time::HiRes are core and
  declared), no restricted data. The questions are these. Elevation of privilege and
  Tampering: an extension's code running as core, or code that is not the extension's
  (core's, a system module's, a planted file's) run under its name. Denial of service:
  a hook that dies or hangs in a core process. Spoofing: a disabled extension's index
  entry, or a dependency switched off, still being honoured. Tampering: the index file
  itself, between the write and the read.

controls
: The declaration is validated before anything is indexed: unknown hooks and hooks not
  yet built are refused by name, a function is a fully qualified name never in
  `main::`, `CORE::` or `UNIVERSAL::` and never `import`, `DESTROY` or a phase block.
  Only the extension's own code runs: each module a declaration names must be a regular
  file in its payload lib, which is a real directory at each step (a link is refused),
  and must not resolve anywhere else on `@INC`, checked at the build and again at the
  call, with a module already loaded from elsewhere refused; the payload lib is appended
  to `@INC`, never prepended, so it cannot replace core's modules. Only what the index
  lists runs: `call_hook` refuses a function the indexed declaration does not name. Off
  means off (G-1): the extension and every extension it requires must be in
  `lazysite.conf` at the call, read fresh, never cached; the payload lib must be the one
  the index was built from, so an edited index runs nothing. A hook that dies is a
  failure with its reason, never an exception into core (G-9). The index is written
  atomically by the manager, and the build runs extension code only as `--describe`,
  out of process, as before (G-10). t/unit/extensions/70 (the validator),
  t/unit/extensions/71 (the build and the loader, including a stale index after a
  disable, a shadowing module, a linked payload, a dying hook and an unmet `requires`),
  t/tools/330 (the upgrade step), t/lint/125 (the call's enabled-list reader), t/lint/321.

residual risk
: In process the hooks are a contract, not a sandbox (the proposal's "What the model
  does not claim"): an extension is Perl running as the site user and, once a caller
  exists, could do in core's process anything core can. Trust comes from what is
  installed, and ADR 0009 keeps third-party extensions out of tree aside until a signing
  story exists; that boundary is unchanged and is what holds this. A hook that loops is
  not bounded by `call_hook`; each slice that adds a caller decides that caller's
  budget. A long-lived process (a pool worker, from later slices) keeps a payload lib on
  `@INC` and a module loaded once it has run a hook, and two extensions cannot ship a
  module of the same name (the second is refused as found elsewhere). Whoever can write
  `lazysite/` can write the index, as they can already write `lazysite.conf` and
  `handlers.conf`; the call-time checks bound what an edited index can name to an
  enabled extension's own payload.

verdict
: accepted, confirmed by the release manager on 2026-11-06 (ruling 134): the trigger
  fires and the change is contained for 0.16.6, because no hook kind is live and nothing
  calls the loader. The first slice that makes a kind live (X2) adds a caller to this interface
  and should be assessed against this entry, in its own.

walked
: At the 0.16.6 compliance walk (2026-11-06), against the code on the stack's tip
  (41c47b006): `Lazysite::Extensions::Hooks::call_hook` has no caller (no
  file under `lib/`, `lazysite-processor/`, the manager API or `extensions/` calls it), no
  hook kind is accepted, `add_payload_lib` appends to `@INC` and never prepends, and
  `call_hook` reads the enabled list fresh at each call (`enabled_keys`).
  `lib/Lazysite/Extensions/Hooks.pm` is the one shipped file 0.16.6 adds (the SBOM's 462nd
  component; its `use` lines are core modules, declared). ADR 0007's new-external-interface
  trigger fires as the entry says, and the entry is its assessment, confirmed contained
  (ruling 134). The walk records the interface as trust boundary 15 and a STRIDE row, both
  confirmed by the release manager on 2026-11-06 (ruling 142).

### 2026-11-06 - SM1370 (0.16.6): a token follows its account's grant

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 140).

what changed
: Ruling 121. Measured, before any change: no token door fixes a capability into a
  credential. The pairing exchange (`cmd_token_exchange`) replaces the account's
  credential and sets its expiry; an lzs_ token verifies through
  `Auth::Verify::verify_credential`, which resolves `caps_for` from the group store at that
  request (manager API `%token_caps` and MCP `verify_bearer`, per request); an OAuth access
  token maps to a partner, resolved through `partner-caps` at each MCP call, and a refresh
  mints no capability; WebDAV asks `caps_for` once per CGI process. What changes is
  reporting: both whoamis carry a `grant` block (`Capabilities::whoami_roles`) saying the
  grant is the account's at each request, and the layouts briefing stops advising a token
  rotation.

threat delta
: Elevation of privilege is the question: a token holding more than its account now holds,
  after a grant is taken away. It does not, on any door, and did not before
  (t/unit/manager/460 subtests 1-3 pass on b7f178856): a removed grant is refused on the
  token's next request over the control API, MCP bearer and MCP OAuth, and a token confined
  to one domain is refused another's page, read and write, after the account gains four
  capabilities. The `grant` block is a fixed sentence about the engine, no account data. No
  trigger of ADR 0007's four fires: no interface, method, dependency or data is added.

controls
: One resolver (`caps_for`, ADR 0001), asked per request by every door; t/unit/manager/460
  pins each door in each direction, so a capability cache or a snapshot in a credential
  fails there.

residual risk
: An MCP client keeps the tool list it fetched at connect: after a grant is removed it may
  still show a tool, which the server refuses (the call is refused and audited, -32002);
  after a grant is added it may not show the tool until it lists again. The server declares
  `listChanged: false` and has no push channel, so the remedy is the client's (the whoami
  note and the docs). There is no per-token narrowing in this release; what narrows a token
  is its account's domain scope and address rule (SM1140), both per request.

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired; recorded
  because ruling 121 is an access-control rule and this is where it is shown to hold.

walked
: At the 0.16.6 compliance walk (2026-11-06), against the code on the stack's tip
  (41c47b006): both whoamis carry the `grant` block
  (`Capabilities::whoami_grant` and `whoami_roles`, from `lazysite-mcp.pl` and
  `Manager::Users`), and t/unit/manager/460 holds each door both ways. No trigger fires.

### 2026-11-06 - SM1371 (0.16.6): agent roles, the role summary, the extension offer, and a form's config

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 140).

what changed
: Ruling 122. Four assignable groups ship in the seed, each over MCP with one job's
  capabilities on the record: `content-agent` (`manage_content`, `manage_nav`,
  `manage_forms`), `data-agent` (`manage_data`, `write_data`, `manage_briefs`),
  `forms-reader` (`read_submissions`), `analytics-agent` (`analytics`). An existing site
  with the shipped role layer adopts each absent one once, with no members, recorded in
  `bundles-adopted.json` (`_adopt_agent_roles`).
: `Auth::Settings::role_summary`: the account's direct assignable groups that grant
  something, less its own `role-<account>` group, and the capabilities it holds that none
  of them grants (`beyond`), reported by both whoamis and by `users-page` to the Users page.
: The Groups page's capability map (`channel-services`) carries each owning extension's
  `script`; ticking a grant whose extension is off asks to enable it, through
  `extension-enable`.
: `manage_forms` reads and writes `lazysite/forms/<name>.conf` through MCP `read_file` /
  `write_file` and the manager's `read` / `save`, as over WebDAV since 0.8.1: the carve-out
  gate requires it (`carveout_requirement`, `form_conf_name`), and the choke point asks it
  again from `Manager::Files::$CALLER_CAPS`; a write meets WebDAV's rules (UTF-8, targets
  naming existing handlers only, the form in the caller's reach, handlers it may use).

threat delta
: Elevation of privilege is the question for each part.
: The roles: a shipped group is a grant waiting for a member. Adoption adds no member, so
  no account's capabilities change at the upgrade (t/unit/users/70); putting an account in
  a role is the existing `group-add`, with SM195's conferral ceiling (a delegate confers
  only what it may). No role carries `ui`, `api`, `webdav`, design, settings, people,
  audit or purge.
: The role summary and the map's `script`: read-only, shown to callers who already see the
  account's settings (users-page) or their own grant (whoami); the script path is the one
  the Extensions page already lists.
: The extension offer: the enable stays a separate request that needs `manage_config`
  (`cookie_cap` on `extension-enable`) and is audited as a mutating action; a grant never
  enables anything by itself. A Groups-page user without `manage_config` is refused the
  enable as before.
: The form config: this widens what `manage_forms` reaches on two doors to what it
  already reached on the third. A form's config names which handlers a form dispatches to,
  and `manage_forms` already writes it through `bind_form`, `set_form_uploads`,
  `set_form_notify` and `form-targets-save`; the raw write meets the same binding rules,
  so it reaches no handler, destination or form those verbs refuse. Credentials
  (`smtp.conf`), handler definitions (`handlers.conf`) and the schedule stay refused
  (t/unit/manager/461). Undef caps (an unsecured site, where the gate is skipped) refuse.
: No trigger of ADR 0007's four fires: no new interface (two blocks on whoami, a field on
  an existing response, existing actions), no new sign-in method, no new dependency, no new
  restricted data.

controls
: Groups-only resolution (ADR 0003, `caps_for`), the adoption rules of SM1241/SM1262
  reused, the carve-out definition shared by both dispatchers (SM268 H4) and answered again
  at the choke point, `Handlers::form_conf_problems` and `handler_bind_refusal` as on the
  other doors. Tests: t/unit/users/70, t/unit/manager/460 (subtest 4), 461, 462.

residual risk
: A site that granted `manage_forms` to an account it would not trust with a form's raw
  config gains nothing it could not already do through the binding verbs, but the raw file
  is now one more way to do it; UPGRADE.md says to check who holds `manage_forms`. An
  operator who puts an agent in `data-agent` gives it `manage_briefs` with the data
  capabilities (a choice recorded in the filing). The four roles appear on every site with
  the shipped role layer; an operator who does not want them deletes them once.

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired; recorded
  because shipped grants, a capability's reach on two doors and the Groups page's enable
  path moved.

walked
: At the 0.16.6 compliance walk (2026-11-06), against the code on the stack's tip
  (41c47b006): the four roles are added by `_adopt_agent_roles` in
  `tools/lazysite-users.pl`, run on ordinary use of the users tool, with no members;
  `carveout_requirement` and `form_conf_name` gate a form's conf in `Manager::Common` and
  `Manager::Files`; t/unit/users/70 and t/unit/manager/461 and 462 are on the tip. No
  trigger fires. OBLIGATIONS.md gains an operate-side row: who holds `manage_forms`, and
  which of the four roles a site keeps.

### 2026-11-06 - SM1373 (0.16.6): an extension's settings read answers only its own keys

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 140).

what changed
: `extension-read` (`Lazysite::Manager::Extensions::action_extension_read`) answered
  every `key: value` pair in an extension's `config_file`. For the two extensions whose
  file is `lazysite/lazysite.conf` (bad-url-blocker, log) that was the site's whole main
  config; for one with its own file, any key its schema does not name. Only the
  extension's own `type: password` fields were dropped. The answer is now the keys the
  extension's `config_schema` or `config_keys` names, whatever its file, with password
  fields still dropped.

threat delta
: Information disclosure, narrowed: a read of one extension's settings no longer carries
  site settings and secrets kept in the same file that the extension does not own (a
  credential another extension keeps in `lazysite.conf`, for one). Who may call it is
  unchanged: `extension-read` is absent from the token gate (`%GATE` in
  `Lazysite::ControlApi::Actions`), so no access token, MCP client or partner reaches
  it; it is reachable by a manager cookie session only, with `manage_config` (its
  `cookie_cap`; the dispatcher's cookie check in `lazysite-manager-api.pl` asks it).
  The exposure was to an account trusted with the site's settings, but wider than its
  own door: `config-read`, the Config page's reader, answers a named safe subset of
  `lazysite.conf` with no secrets (SM122), and `extension-read` answered the rest.
  No trigger of ADR 0007's four fires: no interface,
  method, dependency or data is added, and the change removes output.

controls
: One key list, the extension's own declaration, read where the values are chosen;
  t/unit/manager/445 puts a foreign key (and a foreign password-shaped key) beside
  bad-url-blocker's and log's in `lazysite.conf` and a key outside form-smtp's schema in
  its own file, and finds none answered, and the password field still dropped.

residual risk
: An extension that declares a key also kept by another extension in the same file is
  answered it; that is a shared key by the extensions' own declarations. Whoever
  can read `lazysite/lazysite.conf` as a file on the host still reads it whole.

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired; recorded
  because what a settings read discloses moved.

walked
: At the 0.16.6 compliance walk (2026-11-06), against the code on the stack's tip
  (41c47b006): `extension-read` carries `cookie_cap => 'manage_config'` and no
  `%GATE` line in `Lazysite::ControlApi::Actions`, so no token reaches it, and
  t/unit/manager/445 is on the tip. No shipped extension keeps a credential in
  `lazysite/lazysite.conf`: the two that keep their settings there (bad-url-blocker, log)
  have none, and the credentials are each extension's own file (`forms/smtp.conf`,
  `notify-xmpp.conf`, the Odoo key files), whose own password fields were already
  dropped. What the read answered beyond the extension's keys was the site's other
  settings, to an account trusted with them, on a cookie session only. Judged at this walk
  a hardening of what a trusted role's read shows, not the fix of a vulnerability: 0.16.6
  is not cut security-critical for it (OBLIGATIONS.md, the vulnerability-handling row). A
  credential an operator wrote into `lazysite.conf` by hand was answered to a
  `manage_config` holder until 0.16.6. No trigger fires.

### 2026-11-06 - SM1374 (0.16.6): a plan Odoo refused shows the visitor only validation text

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 140).

what changed
: An Odoo plan that failed at Odoo answered `apply-incomplete` with "the plan did not
  apply completely - see the counts", and each failed change carried Odoo's message
  through SM1186's filter (`_usage_text`: control characters, a cap, a path, a trace or a
  secret's name withholds it), whatever kind of fault it was. Now the message is shown
  only for a change whose journal entry's OOM category is `validation` (ValidationError,
  UserError), without the "Odoo Server Error:" prefix, and that message is the answer's
  `error`; a refusal raised by the operation itself (kind `refused`, SM1198) keeps its
  sentence; every other failure, and one whose journal cannot be read, is withheld, and
  `error` is a plain sentence for the visitor. The counts stay in `result`, the journal
  and a WARN log line (binding, operation, plan, counts; never a change's text).

threat delta
: Information disclosure, narrowed. An access fault's text names a model and the groups
  that may reach it, a missing record's its id, an unclassified fault anything Odoo's
  server says (a table or column name); the filter's patterns did not catch those, and
  a public binding's visitor received them. No trigger of ADR 0007's four fires: no
  interface, method, dependency or data is added; the change removes output.

controls
: The category is OOM's (`Odoo::Error::fault_category`, from the server's exception
  class), read from the journal OOM kept of the apply, by change; a change with no
  readable category is withheld (fail closed). A shown message still passes the filter.
  t/unit/odoo/125 drives UserError and ValidationError (shown, prefix gone), and
  AccessError, MissingError and an unclassified fault (the plain sentence, and none of
  the text anywhere in the answer), with the shop fixture's fake transport; t/unit/odoo/77
  holds the same through the real oomd.

residual risk
: A validation message is Odoo's text, written for the person who sent the data; one a
  module writes with internals in it reaches the visitor unless the filter catches it.
  A change whose answer never came (`unknown`, SM1218) still carries the transport's
  message through the filter, as before.

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired; recorded
  because what a refusal tells a visitor moved.

walked
: At the 0.16.6 compliance walk (2026-11-06), against the code on the stack's tip
  (41c47b006): the category is `fault_category`'s, read in `Lazysite::Odoo`
  and `Lazysite::Odoo::Session`, and t/unit/odoo/125 and 77 are on the tip. No trigger
  fires.

### 2026-11-06 - SM1366 (0.16.6): an Odoo call's record names the signed-in account

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 140).

what changed
: Ruling 124. An Odoo call made under a person's Odoo session was recorded (the call
  record and the audit line) with `actor` `session:<hash>` alone (design B: the session
  id is a credential). Where the request is also signed in to the site, the Odoo endpoint
  names that identity (`$Lazysite::Odoo::SIGNED_IN`, local to the request) and the
  record's `actor` is it, with the hash kept in a new `session` field and as
  `session=<hash>` on the audit row.

threat delta
: Repudiation, reduced: the row says who acted, as the processor's line for the same
  request already did. Information disclosure is the question: the audit log and the
  call record now carry an account name (`odoo:<login>` is an e-mail-shaped login) beside
  the session hash. The audit log already carries it (a site sign-in's audit row is
  `odoo:<login> | login`; the processor's ACL line writes `user=odoo:<login>`), and the
  call record already names the account of a call that is not a session binding's; both
  are read by the same readers as before: the audit trail by a holder of `audit` (a
  `create_sub_users` holder sees its own sub-users' rows only, SM173) and the call record
  through `odoo-calls`, which needs `manage_connectors`. The
  session id is still never written, a refused sign-in keeps `signin:<hash>` (a typed
  login is not an account), and the identity named is the one the session cookie
  verified, never a header. No trigger of ADR 0007's four fires: no interface, method or
  dependency is added, and no new kind of data is kept (the account name is in the same
  log already).

controls
: The rewrite is in `record_call`, the one writer, and applies only to an actor of the
  exact `session:<16 hex>` shape while an identity is set; the context's actor, which
  owns a session binding's plans and decides who may confirm, withdraw or resume them,
  is untouched (t/unit/odoo/126). The record's fixed field list gains `session` and still
  refuses any other (t/unit/odoo/03). The endpoint's wiring is held through the real
  endpoint (t/unit/odoo/63).

residual risk
: A person signed in to the site as one local account who signs in to Odoo as another
  person is recorded under the site account: the row names who was at the site, with the
  Odoo session's hash beside it to tell them apart.

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired; recorded
  because what the audit trail names moved.

walked
: At the 0.16.6 compliance walk (2026-11-06), against the code on the stack's tip
  (41c47b006): `$Lazysite::Odoo::SIGNED_IN` is local to the request and read
  only by `record_call` in `Lazysite::Odoo`; t/unit/odoo/03, 63 and 126 are on the tip. No
  trigger fires. A script that reads the audit row's actor for an Odoo session call reads
  the account from 0.16.6, with `session=` beside it (UPGRADE.md).

### 2026-11-06 - SM1362 (0.16.6): a form mails its owner, and can answer the submitter

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 140).

what changed
: Ruling 123. (1) `lazysite/notify.conf` `owner_contact:` names one address, and each
  form submission's notice is also mailed there through SM485's `send_mail` (the Form
  SMTP extension, the per-site `mail.per_hour` bound, `logs/notice-mail.jsonl`).
  (2) A form's conf may opt in to an acknowledgement: `acknowledge_field` (the field
  holding the address), `acknowledge_subject`, `acknowledge_message`; after the
  submission is stored, the form's own text is mailed to the one address in that field,
  under SM877's per-recipient (3/hour) and per-site (60/hour) caps, counted with the
  smtp handler's acknowledgements in `logs/submitter-mail.jsonl`.

threat delta
: The question is (2): the site sends an email to an address a visitor typed. That is
  abuse of the site as a mailer (Denial of service against a third party's inbox, and
  the site's own sending reputation; Spoofing, by mail that comes from the site), and
  it is the open-relay shape SM877's caps were built for. Three things bound it. The
  message is the form's fixed text with no part of the submission in it (not a field,
  not the name), so an attacker chooses only the recipient, never the words: the form
  cannot carry their content to a stranger. The rate: per recipient, 3 an hour, so one
  inbox cannot be flooded; per site, 60 an hour across every form and every smtp
  handler's acknowledgements (one shared record, so a second door is not a second
  bucket); the form's own limit per source address (SM401, 5 submissions an hour, waived for a signed-in member) and the
  render timestamp and honeypot apply before any of it. And a quarantined submission
  (links, shorteners, a repeated value, the site's keywords) is never answered (SM913).
  An unreadable cap record refuses rather than counts as zero (within_caps). (1) sends
  to an address the site's configuration names, never one a request carries; its
  abuse case is volume, bounded by `mail.per_hour` and by the notice's own rules (no
  notice on `notify: off` or for a quarantined submission). Information disclosure:
  the owner mail carries the submitted fields only for a form set to `notify: full`,
  as the chat notice does; otherwise a line and a link that needs a sign-in.
  ADR 0007: no new interface (keys in existing configuration files, the existing form
  CGI), no new authentication method, no new dependency (the Form SMTP extension is
  the existing transport). New processing of restricted data: no new data is kept
  (the address is not written to either cap record, only a hash for the
  per-recipient count, as SM877), but personal data now leaves the site to a second
  party, the owner, for a `notify: full` form - the same disclosure an smtp handler
  makes, chosen by the operator. Ruling 140 (2026-11-06): an owner notice under
  `notify: full` carries a submission's contents by email, so ADR 0007's
  new-processing-of-restricted-data trigger fires, and it is assessed contained: it is
  off by default (no `owner_contact`, and `notify: full` set per form), it goes only to
  the one address the operator names in `owner_contact`, never to one a request
  carries, and it is rate-limited by `mail.per_hour`.

controls
: t/unit/forms/68 through the real form CGI and Form SMTP with a mock sendmail: the
  acknowledgement carries the form's words and none of the visitor's text and never the
  owner's address; nothing is sent without the opt-ins; a quarantined submission tells
  nobody; the per-address cap, the form's per-site cap, `mail.per_hour` and the bucket
  shared with the smtp handler each hold; two addresses in `owner_contact` mail nobody.
  The address is checked by `Lazysite::Mail::one_address` (SM1017) on both paths.

residual risk
: A visitor can still make the site send its fixed acknowledgement to an address they
  name, three times an hour per address and up to the site's 60; the owner should
  word it so that receiving it unasked is harmless. The acknowledgement does not ask
  whether the Form SMTP extension is enabled (as SM877's does not): its settings file
  is what sends it.

verdict
: accepted, confirmed by the release manager on 2026-11-06 (ruling 140): the
  new-processing-of-restricted-data trigger fires for a `notify: full` form's owner
  mail, and the change is contained (off by default, only to the operator's named
  `owner_contact` address, rate-limited by `mail.per_hour`).

walked
: At the 0.16.6 compliance walk (2026-11-06), against the code on the stack's tip
  (41c47b006): `owner_contact` is read in `Lazysite::Notify`,
  `acknowledge_field` in `Lazysite::Handlers`, and both addresses pass
  `Lazysite::Mail::one_address`; t/unit/forms/68 is on the tip. ADR 0007's
  new-processing-of-restricted-data trigger fires as the entry says, and the entry is its
  assessment, confirmed contained (ruling 140). OBLIGATIONS.md gains an operate-side row:
  the owner's address, the personal data a `notify: full` form's mail carries, and the
  acknowledgement's wording.

### 2026-11-06 - SM1372 (0.16.6): the primary's content leaves out the other domains' roots

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 140).

what changed
: Ruling 126, closing the residual risk SM1332-SM1334's entry (2026-11-05) recorded. An
  account whose scopes reach the primary's content - an unbound account (an empty scope
  list) or one granted the primary's row (`PRIMARY_SCOPE`) - read the whole docroot as
  its content, and by path the docroot holds every secondary domain's content root
  (`sites/...`). Now the primary's content is the docroot less those roots: one rule,
  `Lazysite::Auth::DomainAccess::foreign_root_of` (the root a path lies in, for a list
  that reaches the docroot and names no scope covering it), asked by
  `Lazysite::Manager::Common::outside_all_scopes` and `caller_may_reach_path` (so the
  manager API's dispatch gate `_confine_scope`, now asked for an empty list too, the
  file actions, the zip download, the sections listing, PDF parts and the form and
  brief rules), by the MCP path gate and its docroot walks (`list_pages`, `search_files`
  and the other `_each_page` walks), and by WebDAV's `authorise`. Kept: the unconfined
  operator (the manager's cookie operator, whose scopes are never resolved; on WebDAV
  a member of the operator group, SM991), and any root the account is granted on its own.
  A manager holding `manage_users` outside the operator group is not the operator and is
  held to it, as are tokens, MCP grants and WebDAV accounts.

threat delta
: Elevation of privilege and Information disclosure, reduced: an account given the
  primary, or nothing, no longer reads or writes another domain's pages through it. Who
  can lose access: a non-operator account that worked on a secondary domain's folder
  without a grant on it (UPGRADE.md says how to find and grant it). No trigger of ADR
  0007's four fires: no interface, method, dependency or data is added; the change
  narrows an existing content-path rule. The domain rule (`caller_may_reach_domain`) and
  the scope resolver (`effective_scopes`, and the processor's copy held to it by
  t/unit/processor/175) are unchanged, so who is confined, who may write instance-wide
  settings and the sub-user ceiling do not move.

controls
: t/unit/manager/446 (the rule; the token, primary-granted token and unbound cookie
  manager refused another domain's page; a granted domain kept; the operator kept) and
  t/unit/dav/39 (WebDAV, with the real resolver: GET and PUT refused for unbound and
  primary-granted accounts, nothing written; a granted domain and the operator group kept).
  Each fails with the change reverted.

residual risk
: Ruling 137 (2026-11-06) closes what this entry first left: the folder names. A listing
  (the manager's Files, `Manager::Files::action_list`; MCP `list_files`, which answers
  through it with the grant's scopes; WebDAV PROPFIND) leaves out another domain's
  content root for a caller refused it, so a listing of `sites/` no longer names them.
  The operator (the operator group, SM991, confirmed as intended) and an account granted
  the domain still see them. t/unit/manager/446, t/unit/dav/39 and t/unit/mcp/74 each
  fail with the listing's filter reverted. What stays: the manager's file browser roots
  such an account at the docroot, and a folder holding only other domains' roots lists
  as present (its `empty` flag counts them). A content root that is not a folder of its own
  (a secondary domain with no `content_root`) serves the primary's content and is the
  primary's. The WebDAV operator test is `account_is_operator` (the operator group), as the
  manager's cookie operator is decided (SM991); a token is never an operator.

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired; recorded
  because a content boundary moved and closes a recorded residual risk.

walked
: At the 0.16.6 compliance walk (2026-11-06), against the code on the stack's tip
  (41c47b006): `Lazysite::Auth::DomainAccess::foreign_root_of` is asked by
  `Manager::Common`, `Manager::Files`, `lazysite-manager-api.pl`, `lazysite-mcp.pl` and
  `lazysite-dav.pl`, and t/unit/manager/446, t/unit/dav/39 and t/unit/mcp/74 are on the
  tip. No trigger fires. It closes the residual risk SM1332-SM1334's entry recorded
  (ruling 126); a STRIDE row records it. OBLIGATIONS.md gains an operate-side row: grant
  the domain an account relied on.

### 2026-11-06 - SM1379 (0.16.6): the quarantine reads email fields for probes and leaves them out of the repetition rule

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 140).

what changed
: The form handler's quarantine (`extensions/form-handler.pl`, `_spam_assessment`) gains
  one signal and corrects another. An email field (named so, or holding only an address)
  that holds a quote, an SQL comment marker or SQL-shaped text quarantines
  the submission, the reason naming the field and never the value. Ruling 138
  (2026-11-06): a single apostrophe in an address's local part passes
  (`o'brien@example.org`); double quotes, backticks, a second apostrophe or one outside
  the local part, SQL comments and SQL-shaped text still quarantine. SM913 S3's "one value
  in every field" rule leaves email fields out, so a random address no longer defeats it.

threat delta
: Abuse detection widened on a public, unauthenticated surface. Quarantine stores and
  flags; nothing is refused, so a false positive costs a message read from the
  Quarantine filter instead of the bell; the commonest one, an address with a legal
  apostrophe, is no longer one (ruling 138). A probe made of one apostrophe in an
  otherwise plain address passes; it carries no SQL, which the other shapes read.
  The probe's text is stored as submitted, as before, and is never interpolated into a
  query: storage is the file and table handlers' own, unchanged. The stored reason holds
  the field name only. No trigger of ADR 0007's four fires: no interface,
  authentication method, dependency or data processing is added.

controls
: t/unit/forms/75 posts built probes and honest addresses through the handler and
  asserts each outcome; each part, reverted, fails it. t/unit/forms/23 still passes.

residual risk
: A heuristic: a probe written without any of the listed shapes is not seen, and a form
  that names its email field otherwise and posts a non-address is read only by the
  value test (which a probe with spaces fails). A form with a rules sidecar declaring
  `type: email` refuses a non-address there first (SM934).

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired; recorded
  because what a public form's quarantine reads moved.

walked
: At the 0.16.6 compliance walk (2026-11-06), against the code on the stack's tip
  (41c47b006): the quarantine is `_spam_assessment` in
  `extensions/form-handler.pl`, and t/unit/forms/75 is on the tip. No trigger fires.

### 2026-11-06 - SM1377 (0.16.6): the data endpoint refuses a query parameter it does not read

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 140).

what changed
: `/cgi-bin/lazysite-data.pl` answered a read carrying a query parameter outside
  `table`, `order_by`, `order`, `limit`, `offset` and `csrf` with 200 and every row the
  caller may read, naming the parameter in `ignored` (SM606). It now answers 400,
  `kind: unknown-parameter`, before any value is read or any row resolved. `_` (a
  cache-buster) is accepted and unread.

threat delta
: None to access. The endpoint still resolves as the visitor with no operator bypass
  (SM476), so what a caller may read is unchanged; what changes is that a script asking
  for a subset by an unsupported filter is refused instead of handed the whole readable
  table as if filtered, which an app scoping rows by a column displayed. The refusal
  names only the caller's own parameter names and the four the endpoint reads. No
  trigger of ADR 0007's four fires: no interface, authentication method, dependency or
  data processing is added; an existing endpoint refuses more.

controls
: The read set is one declared list in lazysite-data.pl; t/integration/355 asserts the
  refusal, `_`, and the four parameters, and fails with the change reverted.

residual risk
: Ruling 139 (2026-11-06) closes what this entry first left: the control API's
  `data-rows` action, reached only with `manage_data`, refuses an unknown parameter the
  same way (400, `kind: unknown-parameter`), reading only what its declaration lists
  (`table`, `order_by`, `order`, `limit`, `offset`) and `action`, with `_` and
  `csrf_token` accepted and unread; t/integration/355 fails with it reverted.

verdict
: accepted, confirmed by the release manager on 2026-11-06. No trigger fired; recorded
  because what a public endpoint answers moved.

walked
: At the 0.16.6 compliance walk (2026-11-06), against the code on the stack's tip
  (41c47b006): the endpoint's read set is one list in `lazysite-data.pl`
  (`table order_by order limit offset csrf _`), and `data-rows`'s is
  `_data_rows_unknown_parameters` in `lazysite-manager-api.pl` (the declaration's
  parameters, `action`, `_`, `csrf_token`); t/integration/355 is on the tip. No trigger
  fires. OBLIGATIONS.md gains an operate-side row: a site's own scripts that send a
  parameter the endpoint does not read.

### 2026-11-06 - SM1375, SM1378 (0.16.6): the 403 page's group list and a layout's engine requirement, with no trigger

Assessment drafted by the developer agent at the 0.16.6 compliance walk; confirmed by the release manager on 2026-11-06 (ruling 142). The rest of 0.16.6 moves no control: SM1376 is a filing (file write-back to a source's API, a candidate for 0.17.0) and SM1350's commit is its umbrella's row; SM1380 is this walk. The other changes of 0.16.6 have their own entries: SM1369 (firing new-external-interface, ruling 134), SM1362 (firing new-processing-of-restricted-data, ruling 140), SM1366, SM1370-SM1374, SM1377 and SM1379.

what changed
: SM1375, the 403 page. The shipped `templates/system/403.md` writes the groups a page
  needs as an HTML list (`<ul class="auth-required-groups">`, one `<li>` per group), on a
  front-matter group gate and on an `auth/acls.json` read-list refusal alike, where the
  Markdown list never started. A site's own `403.md` is unchanged.
: SM1378, a layout's engine. `requires.lazysite` in a layout's `layout.json` is read when
  the layout is installed (Upload, MCP `install_layout`), activated, or bound to a domain
  (`domain-set` with `layout`), by `Lazysite::Manager::Themes::layout_engine_requirement`;
  when the site's engine (`.install-state.json`) is older, or the value is not a version,
  the answer carries `requires` and a `warning` naming both, and a WARN log line. It goes
  ahead either way.

threat delta
: None of ADR 0007's four triggers fired: no new interface (a field and a warning on
  existing answers; a template's markup), no new sign-in method, no new dependency and no
  new restricted data. The questions are these.
: SM1375: Tampering, by markup in a group name reaching the 403 page. Found at this walk:
  `auth_required_groups` is not among the values the stash escapes. SM709 escapes
  `auth_user`, `auth_name`, `auth_email` and each of `auth_groups` at the one point they
  enter the stash (`lazysite-processor/render.pm`), and `auth_required_groups` enters raw
  with the rest of `%AUTH_CONTEXT`, where SM1375's commit says the stash escapes it.
  Measured on the tip: a read list naming `@<i>bad</i>` in `auth/acls.json` renders
  `<li><i>bad</i></li>` on the 403 page of a refused signed-in visitor. It is not new with
  SM1375: before it the same value reached the page unescaped after Markdown had run, on
  the read-list path since SM1365 (0.16.5) and on the front-matter gate's path before
  that. Who writes it: a read list's names are written by whoever may set the folder's
  rule. Group names the users tool makes are `[A-Za-z0-9_-]`, but a rule's `@name` is not
  checked for shape (an unknown name beside a known one is stored and reported, SM912). A
  front-matter `auth_groups` name is: `Lazysite::Validate` reads `[A-Za-z0-9_.-]` only, and
  a name with markup makes the rule unreadable, refused with a sentence that names no
  group. A rule's writer can already put markup in a page it writes (a page's content
  passes HTML through, by design; boundary 4), so nobody gains a power they lacked; what
  differs is that a rule's name renders on the 403 of every page in its folder.
: SM1378: the warning quotes a layout's own `requires.lazysite` value and name in a JSON
  answer to the manager, MCP and the control API, never into a page; a layout is trusted
  code by boundary 4, installed by a holder of `manage_layouts`.

controls
: SM1375: t/integration/350 renders both refusals and finds the list. SM1378:
  t/unit/manager/470 (older, equal, newer, absent and malformed requirements, on install,
  activation and a domain's layout); the version compared is the installed engine's, read
  from the install state, never from a request.

residual risk
: SM1375: closed in 0.16.6 by ruling 141, which escapes `auth_required_groups` where the
  stash is built (the next entry). SM1378: the warning is advice; a
  layout that needs a newer engine is installed and served, and may render without parts
  of itself until the engine is upgraded.

verdict
: accepted, confirmed by the release manager on 2026-11-06 (ruling 142). No trigger fired; recorded because what the 403 page renders,
  and how it is escaped, was found at this walk to differ from what its change says.

### 2026-11-06 - SM1375, ruling 141 (0.16.6): the 403 page escapes the groups it names

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-06 (ruling 141).

what changed
: `auth_required_groups`, the groups a refused page needs, which the 403 page lists
  (SM1375), is HTML-escaped where `lazysite-processor/render.pm` builds the stash, with
  the same `_esc_html` SM709 gives `auth_user`, `auth_name`, `auth_email` and
  `auth_groups`. It entered the stash raw, so an `auth/acls.json` read list naming a group
  with markup rendered that markup on the 403 page (the previous entry, found at the
  0.16.6 compliance walk).

threat delta
: Tampering, narrowed: a read list's names reach the 403 page as text. Hardening, not a
  vulnerability fix: the names are written only by accounts that can already put markup
  in a page (boundary 4), and a front-matter gate's names were already shape-checked. No
  trigger of ADR 0007's four fires: no interface, method, dependency or data is added.
  `%AUTH_CONTEXT` stays raw for access control; only the rendering copy is escaped, as
  SM709 rules.

controls
: t/integration/356 renders an `auth/acls.json` read list naming `@<i>bad</i>` for a
  refused signed-in visitor and finds `&lt;i&gt;bad&lt;/i&gt;` in the list and no
  `<i>bad</i>` on the page; it fails with the escape removed. The same test holds that a
  front-matter gate naming markup is refused naming no group, and that a plain gate's
  list is unchanged; t/integration/350 still passes.

residual risk
: A site's own `403.md` that prints a group name with the `| none` filter, or reads
  `%AUTH_CONTEXT` another way, is the site's own markup.

verdict
: accepted, confirmed by the release manager on 2026-11-06 (ruling 141). No trigger
  fired; 0.16.6 stays edge and not security-critical (ruling 142).

### 2026-11-07 - SM1369 X2 (0.16.8): an extension's capabilities and actions reach core's tables from the index

Assessment drafted by the developer agent (n768); confirmed by the release manager on 2026-11-08 (ruling 177).
Rulings 71 (D-6) and 135; the design is the extension-hooks proposal's H-7 and H-9.
Ruling 134 asked X2 to reassess X1's new-external-interface finding when the first
caller lands; this is that caller.

what moves
: Out of core: the ten Odoo rows of `%GATE` and `%ACTION`, the ten `elsif` branches of
  the manager API, the ten `%TOOLS` entries of the MCP server, `settle_odoo_writes` in
  `@CAP_KEYS`, the capability map, the check's list and the two grids, and the Odoo
  refusal kinds of `%REFUSAL_STATUS`. Into the extension's descriptor
  (`extensions/odoo.pl`, `owns.hooks`): `capability_info` (two capabilities, one new:
  `manage_odoo`, topped up from `manage_connectors` by the upgrade and on next use), `api_actions` (ten rows, each with
  its gate, its twin's description and schema, and a handler in
  `extensions/odoo/lib/Lazysite/Odoo/Actions.pm`) and `refusal_kinds`. Into core: the
  validators (`Lazysite::Extensions::Hooks`), a `declared` view of the index built from
  every installed extension's descriptor, one mirror that fills the four tables from it
  once per process, one table-driven branch per door, and the loader call that runs the
  handler.

the boundary
: No action without a gate row: the index build refuses a row with none, an ALWAYS row
  with no reason, a row whose name or twin is not prefixed by the extension's id, a row
  or capability or refusal kind that names something core has, a cookie gate weaker
  than the token gate, a twin requiring what the action does not; the extension is then
  not enabled (X1's C-7), and the mirror refuses the same things a second time from a
  hand-edited index. Every declared row then meets every rule a core row does, because
  it is the same row in the same tables: the token gate, the CSRF gate, the required-
  parameter check, the instance-wide and scope rules, the audit decision and the parity
  lints (14, 23, 52, 58, 90, 98, 218) all read the merged table. A declared action runs
  only through `Lazysite::Extensions::Declared::run_action`: the extension must be on in `lazysite.conf` at the
  call (a stale index answers "this extension is off" and runs nothing), its hooks
  indexed, its handler a file in its own payload lib found nowhere else on `@INC`. A
  capability is grantable while its extension is installed and never shadows a core
  name. The request path reads one file; nothing runs `--describe` there.

threat delta
: ADR 0007's new-external-interface trigger, which X1 found fired by the loader with no
  caller, now has its first callers: the two doors run an extension's own Perl in a
  core process for ten actions that were core's own branches before. The code that
  runs is the engine's `Lazysite::Odoo` functions, reached through a thin adapter in the
  payload lib instead of a branch in the door; the identity, capabilities, groups,
  address and door handed to it are what the branches handed before. No sign-in
  method, no new dependency, no new processing of restricted data. The names on the
  wire, the parameters, the hints and the listing are unchanged (t/unit/odoo/136 holds
  them to a 0.16.7 capture). The one grant change is ruling 71's, and the top-up keeps
  every group's reach as it was: the upgrade runs it (ruling 167; absent only, so a 0 an
  operator set stays, and one line names the groups), and the users tool on next use. Tampering: a descriptor or an index that declares a
  core name, or a handler outside the payload lib - refused at the build and again at
  the mirror and the call. Elevation: a declared ALWAYS row that gates nothing - refused
  without a reason, and the extension's own code still decides (the binding, as before).

residual risk
: An extension is Perl running as the site user; the hooks are a contract, not a
  sandbox (the proposal's "What the model does not claim"), and trust comes from what
  is installed, as before. A site whose index build failed keeps the previous index:
  the check says so, and a declared capability stays grantable there until the rebuild.
  Groups saved while an extension is off keep their grant (the declaration is indexed
  while the extension is installed).

verdict
: accepted, confirmed by the release manager on 2026-11-08 (ruling 177): contained, and
  no trigger fires of its own: the new-external-interface trigger X1 recorded
  (ruling 134) is now exercised, by the same code behind the same names, under the
  same gates. The Odoo handler type is X3's and stays under `manage_connectors` in
  0.16.8 (C-14; ruling 178): the one grant change here is ruling 71's.

### 2026-11-07 - SM1369 X7 part one (0.16.7): Odoo's modules load from the extension's payload lib

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-07 (ruling 149).
Ruling 135; the design is the extension-hooks proposal's Packaging and "Upgrade for a
site already using Odoo".

what changed
: Odoo's modules (`Lazysite::Odoo`, `Lazysite::Odoo::*`, `Daemon::Service::Oomd`,
  `Daemon::Service::OdooEndpoint`) move from `lib/` to the extension's payload lib,
  `extensions/odoo/lib`, installed at `{DOCROOT}/../extensions/odoo/lib`. Core's lines
  that call them now load them with `Lazysite::Extensions::require_payload`: the copy in
  the payload lib beside the lib core was loaded from, put on `@INC` by the X1 rule
  (appended). The processor's `_lazy_lib` and the manager's config validator fall back
  to it for a module that is not core's. The upgrade removes the old copies and the
  directories they emptied.

threat delta
: None of ADR 0007's four triggers fires. The same code runs in the same processes as
  before, from a new directory. No interface, sign-in method, dependency or data is
  added, and nothing is gated differently: whether Odoo is on stays each caller's
  question. The questions are Tampering and Elevation of privilege by a module found in
  the wrong place. One is a stale copy an earlier release left in core's lib, which
  would shadow the payload's. Another is a module planted in a second payload lib, or a
  payload linked in from elsewhere.

controls
: `require_payload` loads only a regular file in exactly one payload lib. Each payload
  lib is a real directory at each step, beside a descriptor, under the engine's own
  `extensions/`. The module must resolve nowhere else on `@INC`, or it is refused by
  name and nothing loads. The payload lib is appended to `@INC`, so it cannot replace a
  core module. The name must be a module name. t/unit/extensions/75 covers a stale copy
  in core's lib, two payloads, a linked payload, a missing descriptor and a bad name.
  t/lint/335 holds that core's `lib/` holds no extension module and that no core file
  loads one but through the rule. t/tools/335 upgrades a site from the old layout and
  checks the old copies are gone.

residual risk
: An edited old copy is kept by the upgrade (its orphan warning). Odoo then refuses to
  load until it is removed: fail closed, an outage rather than stale code. Whoever can
  write the engine tree can change either copy, as before.

verdict
: accepted, confirmed by the release manager on 2026-11-07 (ruling 149): no trigger
  fires and the change is contained.

walked
: At the 0.16.7 compliance walk (2026-11-07), against the code on the stack's tip
  (58d5d6e26): core's `lib/` holds no `Lazysite/Odoo.pm`, `Lazysite/Odoo/` or
  `Daemon/Service/Oomd.pm`; the fifteen files are renames into `extensions/odoo/lib/`
  (git reads thirteen as identical, `SiteSignin.pm` and `OdooEndpoint.pm` with the
  SM1381 and depth changes), so the SBOM's component count does not move for them
  (463 at 0.16.7, the one more being `lib/Lazysite/Auth/GroupRefs.pm`, SM1387).
  `require_payload` puts the payload lib on `@INC` with `push`, and no `unshift` is in
  `Lazysite::Extensions`; no core file `require`s an Odoo module but through the rule
  (t/lint/335). The upgrade removes the directories a removed module left empty
  (`install.pl`). The hooks proposal's "X7, part one" section says what shipped: the
  modules moved, the tests and the OOM snapshot kept in `t/` for 0.16.9, no separate
  deb yet (ruling 143). No trigger fires, as the entry says. The walk restates trust
  boundary 12 for the payload lib and adds a STRIDE row (a module found in the wrong
  place), both confirmed by the release manager on 2026-11-07 (ruling 149).

### 2026-11-07 - SM1381 (0.16.7): a stale Odoo site session is renewed through the Odoo endpoint

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-07 (ruling 150).

what changed
: The `odoo-stale` verdict (a site session the Odoo sign-in minted, past
  `odoo_identity_ttl`) carries the extension's renewal path. A protected page that
  meets it redirects to `GET /cgi-bin/lazysite-odoo.pl?renew=1&next=/path` instead of
  to the sign-in. The auth CGI's `?action=session` redirects to `?renew=1&answer=session`.
  The step runs the renewal `?csrf=1` already runs (`_site_state`), once, then answers.
  Renewed: back to `next`, or `signed_in: true`. Odoo has ended the session: both
  sessions end, as on `?csrf=1`, and the step goes to the site's sign-in page
  (`auth_redirect`, else `/login`) with `next`, or answers
  `signed_in: false`. Every answer sets `lzs_renewed=1` (60 s), and a gate that meets
  the verdict while that cookie is held goes to the sign-in instead. The refusal is
  logged at INFO.

threat delta
: ADR 0007's new-external-interface trigger fires. `?renew=1` is a new GET action on a
  public endpoint. With no token, it can cause one Odoo call and the renewal or end of
  a site session. The other three do not fire. No sign-in method is added: this is the
  existing renewal, reached from a new place. No dependency is added, and no
  restricted data is processed in a new way. The questions:
  - Spoofing and Elevation of privilege: could the step make a session hold more than
    Odoo says?
  - Tampering: could a cross-site request end a victim's session (a forced sign-out),
    or could `next` or the renewal path be an open redirect?
  - Denial of service: could a redirect loop, or repeated renewal requests, drive
    calls to Odoo?

controls
: The step grants only what `_site_state` grants on `?csrf=1`: the record is renewed
  with the groups Odoo now holds, under the group map's capability refusal (SM1160). The
  page gate grants nothing. It changes only where a refusal redirects, and serves the
  page only once the verifier accepts the session.
: Nothing is renewed or ended without the Odoo session cookie. That cookie is
  SameSite=Strict and scoped to the endpoint, so a cross-site request does not carry it.
  Such a request is sent to the sign-in and the session is left as it was.
: `next` passes the sign-in's `sanitise_next`, so a foreign one becomes `/`. The renewal
  path comes from the extension's constant, and core accepts it only as a same-site path
  with a query (the gate and the auth CGI each check its shape).
: The step is GET only, and it calls Odoo only for a session that is stale. Once
  renewed, nothing calls Odoo until the ttl passes again, as with `?csrf=1`.
: The loop guard bounds the redirects to one renewal a minute per browser.
  `?action=session` is answered by the step directly and cannot loop.
: t/unit/odoo/135 covers each of these: renewal and the page served; an ended session
  to `/login` with `next`; `?action=session`; the guard; no Odoo cookie, nothing ended
  and no call; a foreign `next`; POST refused. t/unit/auth/74 covers the auth CGI's
  redirect.

residual risk
: A visitor holding a stale session can make one Odoo call per request to the step,
  as they could already with `?csrf=1`. The rate is no higher than today's. A client
  can set `lzs_renewed` itself, which only skips its own renewal. The step's sign-in
  target is the site's `auth_redirect` (held to a same-site path, else `/login`), as
  the gate's own refusal goes. The pool
  path (the front door's verdict, `renew`) is held by t/integration/293, the plain-CGI
  wrapper's (the gate re-asks the verifier) by t/unit/odoo/135.

verdict
: accepted, confirmed by the release manager on 2026-11-07 (ruling 150): the trigger
  fires and the change is contained, so the ADR 0007 waiver stands.

walked
: At the 0.16.7 compliance walk (2026-11-07), against the code on the stack's tip
  (58d5d6e26): `lazysite-odoo.pl` dispatches to `_renew` only when the method is GET and
  `renew=1`; `_renew` passes `next` through `Lazysite::Util::sanitise_next`, and
  `_signin_page` answers `auth_redirect` only when `sanitise_next` returns it unchanged,
  else `/login`; every answer sets `lzs_renewed=1` with `Max-Age=60`; the refusal is
  logged at INFO. In core, `lazysite-processor/auth.pm`'s `_session_renewal` accepts
  the verdict's renewal path only when it matches a same-site path with a query and
  holds no `//`, and sends a visitor holding `lzs_renewed` to the sign-in instead;
  `SiteSignin::renew_path` is the one place the path is written, and core names no
  endpoint (lint 321's list is unchanged). ADR 0007's new-external-interface trigger
  fires as the entry says, and the entry is its assessment. The walk adds the step to
  trust boundary 12 and a STRIDE row (the renewal step reached with no token), confirmed
  by the release manager with this entry (rulings 149, 150).

### 2026-11-07 - SM1383 (0.16.7): the session cookie is an externally relied-on credential format

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-07 (ruling 146).

what changed
: No code. Ruling 132 lets an outside process on the same host share a lazysite
  sign-in by verifying the `lazysite_auth` cookie itself, read-only, and
  `docs/architecture/session-cookie-contract.md` states the format it relies on: the
  HMAC-SHA256-signed `username:timestamp:sid:groups` payload, the legacy
  `username:timestamp:groups` variant valid until natural expiry, the key
  (`auth/.secret` in the engine tree, used as its hex text), constant-time comparison,
  expiry against `session_lifetime`, `revoked.json` (revoked sids, per-user
  `not_before`, the SM1040 `kept` exception), and fresh groups. The format will not
  change silently; a change is versioned, reader before writer.

threat delta
: new-external-interface fires, in a narrow form: no endpoint, method or listener is
  added, but an existing credential format gains a reader outside the engine, and that
  reader holds the signing key. The key is symmetric, so a process that can verify can
  mint a cookie for any account, the operator's included (Spoofing, Elevation): "read-
  only" is a promise about the outside process's behaviour, not a limit the engine
  enforces. The document says so plainly and puts the outside process in the same trust
  as the web server. The other three triggers do not fire: no new sign-in method (the
  sign-in stays lazysite's), no new dependency (the reader needs Digest::SHA only), no
  new restricted data. Assessed contained: the key is already readable by the web server
  and the site user (`0660`, group-shared), and a process granted the same group gains
  no access those two lack.

controls
: t/unit/auth/75 mints a cookie through the real sign-in, verifies it as the document
  describes with Digest::SHA and file reads alone, and requires the engine's verifier to
  agree on every case the document names (current and legacy shapes, attributes, the
  key as text, expiry and a configured lifetime, a removed or disabled account, a revoked
  sid, `not_before` and `kept`, fresh groups, a rotated key, that verification writes
  nothing). It fails when the sid length or the separator changes in `_mint_session`,
  and when the legacy shape stops verifying.

residual risk
: Found while verifying: the same key signs the theme-preview cookie
  (`v1:<exp>:<layout>:<theme>:<user>`) and the CSRF tokens, with no domain separation
  from the session payload. A preview value parsed as a legacy session cookie for an
  account named `v1` with the preview's future expiry as its timestamp; measured on
  792a0413b with `tmp/n763-preview-as-session.pl`, it verified as that account, with
  that account's groups, when such an account existed. The verifier also accepted a
  timestamp in the future, and its five-field "sliding" branch was unreachable. All
  three are closed on the same branch under SM1390 (ruling 147, the next entry).

verdict
: accepted, confirmed by the release manager on 2026-11-07 (ruling 146): contained.
  Documentation and a test; the format is unchanged.

walked
: At the 0.16.7 compliance walk (2026-11-07), against the code on the stack's tip
  (58d5d6e26): the contract document's statements that SM1390 added resolve in
  `Lazysite::Auth::Session` (`PREVIEW_MARKER` is `v1`, `CLOCK_SKEW` is 300, the payload
  is split to five fields, and the marker is refused before anything else is read),
  the constant-time comparison is `Lazysite::Util::const_eq`, and the writer is
  `_mint_session` in `lazysite-auth.pl`, as the document names them; t/unit/auth/75
  holds the rest. No code changed under this entry, and nothing more is asked of the
  release manager for it. The walk restates the assets line (a session cookie as a
  format an outside process may verify) and records the residual risk's three
  findings, closed by SM1390, in one STRIDE row with that entry, confirmed by the
  release manager on 2026-11-07 (ruling 149).

### 2026-11-07 - SM1390 (0.16.7): another signed value is not a session, a future timestamp is refused, and the sliding reader is reachable

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-07 (ruling 149; ruling 147 named the fixes).

what changed
: Hardening of `Lazysite::Auth::Session::verify_session_cookie` and
  `lazysite-processor/gates.pm` `check_preview`, both reading values signed with
  `auth/.secret`. (1) A session payload whose first field is `v1`, the preview cookie's
  marker, is refused as `malformed` before anything else is read; a preview payload
  without exactly five fields is refused as not a preview. (2) A session whose issue
  time, or `seen` time, is more than 300 seconds ahead of the verifier's clock is
  refused as `expired`. (3) The payload is split to five fields, not four, so the
  five-field sliding shape the reader was written for is read as itself (sid, age from
  `seen`) rather than as a legacy cookie with no sid. Nothing issues it.

threat delta
: Spoofing, narrowed. Before: a preview cookie - minted only for a signed-in manager,
  for a layout and theme that exist - was also a session for an account named `v1`,
  carrying that account's groups, valid for the preview's hour; and a session for such
  an account was a preview. Neither crosses a trust boundary a manager is not already
  past, and no site is known to hold an account named `v1`; the fix is that one signed
  value now means one thing. A future timestamp let a forged-key or key-holder-minted
  cookie outlive the lifetime; with the key the holder can mint at will anyway, so the
  refusal bounds a leaked cookie's life, not the holder's power. The reachable
  five-field branch adds a shape the verifier accepts; its fields are checked as the
  four-field shape's are, groups never contain colons, and the two issued shapes parse
  as before (t/unit/auth/76). No trigger of ADR 0007's four fires: no interface,
  sign-in method, dependency or data is added. Chosen over a purpose prefix in the
  signed text, which would change the format every cookie in flight carries and every
  outside reader (SM1383) was just told; the verifiers can tell the shapes apart as
  they are, and the contract document states the rules.

controls
: t/unit/auth/76: a preview value as a session (fresh and expired), a future `ts` and
  `seen` outside and inside the 300 s skew, the five-field cookie with its sid and its
  age from `seen`, and the current and legacy shapes still verifying; t/integration/361:
  a four- and a three-field value as a preview refused, a five-field preview with an
  empty user still previewing. Each part reverted fails its test
  (tmp/n763-sabotage-2.sh). t/unit/auth/75 (the contract) still passes; t/unit/auth/16's
  groundwork assertion now describes a branch that runs.

residual risk
: An account named `v1` cannot be created: every door that creates or renames an
  account (`lazysite-users.pl add`, `rename`, `account-create`; the manager's Users add
  and an import's approval go through add; an import's `stage_accounts`) refuses the
  name with a reason naming the marker, asked of the verifier's own constant
  (`PREVIEW_MARKER`), never a literal (t/unit/users/71). An existing one, if any, is
  named by `lazysite check` with the rename as its remedy (t/tools/333); it cannot sign
  in until renamed. The CSRF token shares the key but never travels with its payload.
  Sliding expiry has a reader and no writer.

verdict
: accepted, confirmed by the release manager on 2026-11-07 with the 0.16.7 walk
  (ruling 149). Hardening, not a vulnerability fix; no trigger fired.

walked
: At the 0.16.7 compliance walk (2026-11-07), against the code on the stack's tip
  (58d5d6e26): the three rules are where the entry says, in
  `Lazysite::Auth::Session::verify_session_cookie` (the `PREVIEW_MARKER` refusal at the
  top of the verifier, `CLOCK_SKEW` 300 against `ts` and `seen`, `split /:/, $payload,
  5`) and in `gates.pm`'s `check_preview` (five fields); the account doors ask
  `_reserved_reason` in `tools/lazysite-users.pl` (add, rename, account-create) and
  `Lazysite::Manager::AccountImport` reads the same constant; `lazysite check` names an
  existing account. Judged at this walk against the vulnerability-handling row
  (OBLIGATIONS.md): a preview cookie is minted only for a signed-in manager, no site is
  known to hold an account named `v1`, and a holder of the key can mint at will, so the
  walk records 0.16.7 as edge and not security-critical, SM1390 a hardening by ruling
  147, confirmed by the release manager with this entry (ruling 149). The walk's STRIDE
  row (one key, three payloads) is confirmed with the SM1383 entry (ruling 149).

### 2026-11-07 - SM1387 (0.16.7): a group is deleted on every door, once nothing uses it

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-07 (rulings 149, 151).

what changed
: A new action deletes access state. Control API `group-delete` (in %GATE behind
  `manage_users`, mutating, destructive, access-changing, audited with the group as
  `@group`), its MCP twin `delete_group`, and the manager's Groups page, which now calls
  it. `Manager::Groups::group_delete` refuses the operator group (the `manager` flag or
  nested into one) to everyone, and to a domain-confined caller any group it did not
  create with `group-set`; the users tool's `group-delete`, the store's owner and the one
  writer, refuses the operator group too, a group with any member, and a group anything
  names (`Lazysite::Auth::GroupRefs`: a page's `auth_groups`, an access rule's `@group`,
  a domain's `allowed_groups` / `locked_groups`, `auth_group_map`, a table's
  `writable_by`, an Odoo binding's or a connector's `callers`, `odoo_group_map`), naming
  each. A store that cannot be read refuses.

threat delta
: Before it, the cookie Groups page deleted an empty group that rules still named; the
  rule then admitted nobody through the name, and a group created later under it (by
  any `manage_users` holder, a token included, SM1050) inherited every grant those rules
  made - a privilege a later creator was never given. Refusing while anything names the
  group closes that, on every door. The new token and MCP reach is bounded: a confined
  caller (every token and MCP grant) deletes only groups it created, and only empty,
  unreferenced ones, so it removes nobody's access. The operator group cannot be
  deleted (SM991), so no door removes the site's operator. ADR 0007: new-external-
  interface is the trigger to weigh - one control-API action and one MCP tool, on the
  existing authenticated doors and gate, deleting only what nothing uses; no new
  authentication method, dependency or data processing.

controls
: t/integration/357 drives the cookie operator, a confined token, an MCP grant and an
  account without `manage_users` through each refusal and each of twelve reference
  places; with the users tool as on main every reference case fails. t/lint/98 counts
  126 token actions; t/lint/218 lists `group-delete` as not instance-wide with its
  reason; t/lint/23 pairs the twin.

residual risk
: A reference the walk does not know is not refused: the places are those surveyed in
  SM1387 and listed in GroupRefs; a new store naming groups must be added there (as
  AddressRefs is extended for profiles). A group named only in a sign-in session's copy
  of the account's groups is not counted; the session refreshes at the next sign-in.

verdict
: accepted, confirmed by the release manager on 2026-11-07 (rulings 149, 151): a new
  action on an existing authenticated door is not a new external interface, and the
  assessment above holds.

walked
: At the 0.16.7 compliance walk (2026-11-07), against the code on the stack's tip
  (58d5d6e26): `group-delete` is in `%GATE` and the capability map (`manage_users`),
  `delete_group` is in `lazysite-mcp.pl`, `Manager::Groups::group_delete` holds the
  operator-group and confined-caller refusals, the users tool answers `in-use` with
  `members` or `references`, and `Lazysite::Auth::GroupRefs::refs` reads the places the
  entry lists (a page's `auth_groups`, `acls.json`, `lazysite.conf`'s primary and
  `alias.<host>` rows and `auth_group_map`, a table's `writable_by`, `handlers.conf`'s
  Odoo callers, `connectors.json`'s callers, `odoo.conf`'s `odoo_group_map`); the
  Groups page calls `group-delete`. The audit row carries `@group`. On the trigger the
  entry leaves to be weighed: the walk reads a new action on an existing authenticated
  door, under the existing gate, as no new external interface, as the actions of
  SM1332-SM1334 and SM1240 were recorded; the release manager ruled it so on
  2026-11-07 (ruling 151), and the entry's assessment holds. The walk adds a STRIDE row
  (a group deleted while something names it), confirmed by the release manager (ruling
  149).

### 2026-11-07 - SM1393 (0.16.7): the agent roles and the shipped bundles reach a site the mark never reached

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-07 (ruling 149).

what changed
: The two adoptions in the users tool (`_adopt_added_bundles`, SM1118/SM1241/SM1262;
  `_adopt_agent_roles`, SM1371) ran only where some group record carried `seeded`. A
  site bootstrapped before 0.11.3 wrote the mark, or whose manager group
  `_migrate_conf_manager_groups` wrote without it, carries the mark on no record and
  adopted nothing from any release. Both now run on a bootstrapped site (a record with
  the `manager` flag, `_bootstrapped`). Which records count as shipped
  (`_shipped_groups`) is read from the manager group, which no adoption writes: where a
  manager group carries the mark, shipped is marked, SM608's reading; where none does,
  shipped is present under a shipped name. The bundles still need the bundle layer (one
  shipped bundle present), are nested only into shipped roles present, and every
  adoption is once, through `bundles-adopted.json`, which an unreadable record stops.

threat delta
: Elevation of privilege is the question. A role is adopted with no member, so no
  account's capabilities change (t/unit/users/72 holds the groups file). A bundle is
  nested into the roles that draw on it: on a marked store, only marked ones, as before;
  on an unmarked store, roles present under the shipped names - which on such a store
  are the roles the tool seeded, the mark having not existed to be written. The case a
  name alone could get wrong - an operator's own group under a shipped name - is kept
  where it can be told (the marked store, t/unit/users/72 subtest 4); on an unmarked
  store it cannot be told, and the bundle a role of that name would gain is the one a
  fresh site nests into it. No trigger of ADR 0007's four fires: no interface, method,
  dependency or data is added; the stores and their modes are unchanged.

controls
: t/unit/users/72: a site with manager groups and no mark adopts the four roles and the
  three bundles once, as shipped, with no member; a deleted role and a deleted bundle
  stay deleted; an unreadable record adopts nothing; on a marked store an operator's
  unmarked `analysts` is not nested into; a site with a manager group and no role layer
  gets the roles and no bundle; a store with no manager group adopts nothing. With the
  guard as on main, subtests 1, 2 and 5 fail. t/unit/users/56, 70, 39 and
  t/integration/321 pass unchanged; t/unit/users/34 and t/unit/manager/159 hold that the
  SM576 `assignable` backfill, now run before the adoptions, still reaches a store that
  predates the flag.

residual risk
: `reset-groups` and `group-reset` restore only a marked group, and the Groups page's
  "shipped" badge reads the mark, so on a pre-mark site those still answer as before;
  reported in SM1393's filing, not changed here. A store first written by `group-create`
  or `group-set` before any seeding read never seeds (the seed runs only where the file
  is absent); such a store has no manager group until `setup-sysop`, which marks it.

verdict
: accepted, confirmed by the release manager on 2026-11-07 (ruling 149); no trigger
  fired.

walked
: At the 0.16.7 compliance walk (2026-11-07), against the code on the stack's tip
  (58d5d6e26): `_bootstrapped` and `_shipped_groups` guard both adoptions in
  `tools/lazysite-users.pl`, and `_shipped_groups` reads the mark from the manager
  group, which neither adoption writes; t/unit/users/72 holds that an adopted role has
  no member. No trigger fires. The walk restates the 0.16.6 operate-side row (which
  roles a site keeps) for a site the mark never reached, where the four roles and the
  bundles appear at the first users-tool read after the upgrade.

### 2026-11-07 - SM1392 (0.16.7): the editor opens a form's own conf, and every door names manage_forms for it

Assessment drafted by the developer agent; confirmed by the release manager on 2026-11-07 (rulings 149, 152).

what changed
: `starter/manager/edit.md`'s `isReservedPath` exempts `lazysite/forms/<name>.conf`
  (`isFormConfPath`, never `smtp.conf`, `handlers.conf` or `schedule.conf`), so the page
  asks the server's `read` and `save`, whose gate (`carveout_requirement`,
  `Manager::Files::_form_conf_refusal`, SM1371) requires `manage_forms`. In
  `lazysite-mcp.pl`'s tool gate, `read_file` and `write_file` on a path
  `form_conf_name` recognises ask `manage_forms` in place of the tool's `manage_content`,
  as a `lazysite/layouts/` path asks `manage_themes or manage_layouts`; the carve-out
  pass and the write's rules (targets naming existing handlers, reach, bindable handlers)
  run after it unchanged.

threat delta
: The editor change moves a client-side stop to the server's gate: the page could never
  grant anything (the `read` and `save` actions decide), so a manager without
  `manage_forms` now sees the server's refusal where it saw the page's text. The MCP
  change widens one door for one grant: `manage_forms` without `manage_content` now
  reads and writes a form's own conf through `read_file`/`write_file`, which it has
  done over WebDAV since 0.8.1 and which the cookie `read`/`save` already allowed; the
  file names handlers and nothing else (`form_conf_problems`), and the three non-form
  files stay with the blocklist. `manage_content` without `manage_forms` is refused as
  it was, now told the capability the path needs. Every other path keeps the tool's
  capability (t/unit/manager/475: a page still needs `manage_content`). The tool
  listing, ruling 152: a `manage_forms`-only grant is now OFFERED `read_file` and
  `write_file`, with each description saying it reaches a form's own configuration and
  nothing else - discovery widened to match the gate, through the one declaration
  (`cap_path`) the gate reads, so the two cannot disagree; no other tool and no other
  path shape is offered to a path grant (t/unit/mcp/75). What a grant can DO is
  unchanged by the listing. No trigger of ADR 0007's four fires.

controls
: t/unit/manager/475: the rule's source and, under node, thirteen paths through
  `isReservedPath`; the Files page's link for a `.conf`; over MCP a grant holding
  neither is refused `needs manage_forms` (not `manage_content`) and a page still
  `needs manage_content`; `manage_forms` alone reads and writes the conf and nothing
  else; the cookie `read` without `manage_forms` names it. With the change reverted the
  rule reserves the conf and the MCP refusal names `manage_content`.
  t/unit/manager/461, 137, t/unit/mcp/23, t/lint/90 and 92 pass unchanged.

residual risk
: The editor's exemption is by path shape; a site that keeps a non-form `.conf` under
  `lazysite/forms/` by another name opens it to `manage_forms` on every door already,
  the editor now included.

verdict
: accepted, confirmed by the release manager on 2026-11-07 (rulings 149, 152); no
  trigger fired.

walked
: At the 0.16.7 compliance walk (2026-11-07), against the code on the stack's tip
  (58d5d6e26): `isFormConfPath` and the exemption are in `starter/manager/edit.md`,
  and `lazysite-mcp.pl`'s tool gate asks `manage_forms` for a path `form_conf_name`
  recognises; the server's `read` and `save` gate is SM1371's, unchanged. No trigger
  fires. The question the filing leaves - whether `read_file` and `write_file` should
  be offered to a `manage_forms`-only grant in the tool listing (SM210's shape) - was
  ruled on the same day: from ruling 152 the two tools are offered to that grant for a
  form's own configuration alone, through the `cap_path` declaration the gate reads,
  which widens discovery and nothing a grant can do (SM1392's second commit, its
  register entry's threat delta, t/unit/mcp/75).

### 2026-11-07 - SM1385, SM1389, SM1391 (0.16.7): a theme deleted by its path, the check's walk past the history repository, and a schedule entry under the floor, with no trigger

Assessment drafted by the developer agent at the 0.16.7 compliance walk; confirmed by
the release manager on 2026-11-07 (ruling 149). The rest of 0.16.7 moves no control: SM1382 is a
spike and a documented recipe (live data), SM1383 has its own entry, SM1384 is a
filing (a connector cannot express a job protocol, a candidate), SM1386 adds a warning
to a theme install and SM1388 a sentence to a refusal; SM1394 is this walk. The other
changes of 0.16.7 have their own entries: SM1369 X7 part one, SM1381 (firing
new-external-interface, ruling 150), SM1383 (ruling 146), SM1390 (ruling 147), SM1387
(ruling 151), SM1393 and SM1392 (ruling 152). 0.16.7 is edge and not security-critical
(ruling 149).

what changed
: SM1385, a theme deleted by its path. `delete_theme` (MCP), `theme-delete` (control
  API) and the manager's Themes page found a theme only under the active layout;
  `action_theme_delete` now takes `lazysite/layouts/<layout>/themes/<name>` as
  `theme-copy` does (SM1339), the bare name still meaning the active layout's theme.
  The active theme, a theme any domain serves under that layout and, for a
  creator-restricted caller, a theme another account made are refused by path as by
  name; a path into a served copy is refused by `served_artifact_refusal`, naming its
  source. Lint 218: the action now asks the domain rule through the served-artifact
  rule.
: SM1389, the check's stray-copy walk. `lazysite check`'s `report_stray_public` walked
  the whole private store, so the SM1324 history repository (`<store>/lazysite/git`)
  matched the docroot's content-history repository file for file and the 0.16.6 edge
  deploy reported the site not serviceable. The walk now prunes that one repository,
  found by `ProtectedHistory::history_git_dir`; a layout a rule moved into the store's
  `lazysite/layouts` is still walked and a copy beside it still reported.
: SM1391, a schedule entry under the floor. A hand-written `every:` below 300 seconds
  in `schedule.conf` was passed over in silence; the first tick that meets it records a
  refusal against the entry in `lazysite/daemon/schedule-runs.json`, naming the value
  and the floor, and logs it at WARN; later ticks write nothing for it; `lazysite
  check` names each such entry with the remedy.

threat delta
: None of ADR 0007's four triggers fired: no new interface (an existing action takes a
  path; a check and a daemon record say more), no new sign-in method, no new
  dependency and no new restricted data. The questions are these.
: SM1385: Elevation of privilege, by a delete reaching a theme the caller could not
  delete by name. The refusals are the same checks asked by path: a path into a served
  copy by `served_artifact_refusal`, the active theme by the active pair, a theme a
  domain serves by `_domains_using`, another account's theme by `_theme_creator` for a
  creator-restricted caller; what is new is that a theme under a layout no domain
  serves can be removed at once rather than file by file over WebDAV, which
  `manage_themes` could already do.
: SM1389: Information disclosure, by a public copy the check no longer reports. Only
  the history repository is pruned, which is inside the private store and never
  served; a stray copy anywhere else in the store, a moved layout's included, is
  reported as before.
: SM1391: Denial of service, none: an entry under the floor never ran and still does
  not; what changes is that it is recorded once, and `lazysite check` names it, where
  it was silent.

controls
: SM1385: t/unit/manager/471 (by path under another layout; the active, served and
  creator refusals by path; a served copy's path refused naming its source). SM1389:
  t/tools/04 (the repository pruned; a copy beside it still reported). SM1391:
  t/unit/daemon/17 (refused once, recorded, runs at the floor), t/tools/332 (the check
  names it); t/integration/360's floor subtest.

residual risk
: SM1385: a theme deleted under an inactive layout is gone with its history as a theme
  deleted by name was; the page's Delete under every layout is the same destructive
  action, declared so (lint 109). SM1389: none beyond the pruned repository. SM1391: a
  refused entry's record stays in `schedule-runs.json` until the entry is raised to the
  floor and runs.

verdict
: accepted, confirmed by the release manager on 2026-11-07 (ruling 149). No trigger
  fired; recorded because SM1385 widens where a destructive action reaches and
  SM1389 narrows what a check reports.

### 2026-11-07 - SM1369 X3 (0.16.8): page sources and delivery handler types are declared by the extension

Assessment drafted by the developer agent (n769); confirmed by the release manager on 2026-11-08 (ruling 177).
Ruling 55; the design is the extension-hooks proposal, H-2 and H-3; the first callers of
the X1 loader (boundary 15), on the request path and in the handler catalogue.

what changed
: H-2. An enabled extension's `owns.hooks.page_sources` declares a page-variable prefix
  (`x: odoo:shop-list`), a `resolve(spec, ctx)` function in its payload lib, an optional
  `check(spec, docroot)` for the page's save, and three flags: `per_viewer`, `live` and
  `read_only` (required, 1). The processor resolves a prefix it does not own (scan:, db:,
  json:, url: are tried first) by calling `resolve` through `Hooks::call_hook` with the
  page, the key, the request address through the trusted-proxy rule, the host, the site
  and mode `render`; the value is made inert by core; a source that dies, cannot be
  loaded, is off or answers nothing is the empty string and one WARN line in one shape.
  `per_viewer` replaces the three `odoo-identity:` peeks (the processor's front-matter
  peek, the offline-app rule in the processor and in the manager): the page takes the
  gated page's cache treatment, and the source is handed the cookie header and the
  request's identity. `live` sets the live-source flag as `url:` does. Odoo's `odoo:` and
  `odoo-identity:` are declared this way; its refusals (a write, a visitor key, an address
  parameter, a session binding, a download) moved into `Lazysite::Odoo::Hooks` unchanged.
: H-3. `owns.hooks.handler_types` declares a type - `label`, `cap`, `schema`, `origins`,
  `parse`, `on_save`, `on_delete`, `deliver` - that `Lazysite::Handlers` merges into the
  catalogue from the site's hook index on every read of it. Core runs `parse` and
  `on_save` at save, `on_delete` at delete and `deliver(h, fields, ctx)` from a form or
  the timer, and keeps handlers.conf, the schema check that refuses an unknown key, the
  cap gate, the schedule and the delivery record. `origins` is where the type may run;
  a delivery from any other origin is refused by core before the extension's code loads.
  Odoo's type is declared this way, with its schema, and its `cap` stays
  `manage_connectors`, as before X3 (C-14; ruling 178: it moves to `manage_odoo` with
  X4 in 0.16.9). The `address_profiles` field type lets
  `AddressRefs` find the profiles a handler names by the field's type and `slot`, not by
  the type name `odoo` (I-13).
: The validator refuses, by name and before anything is indexed: a prefix core owns or
  one declared twice, a source without `read_only`, a type named for a core or retired
  type, a `cap` that is not a capability the engine or an extension declares, an origin
  core has not got, a schema key every handler carries or a field type the catalogue does
  not draw. The build leaves out the later of two extensions declaring one prefix or one
  type name, naming why. No site-facing file changes shape: handlers.conf rows, page
  variables and bindings are as they were.

threat delta
: ADR 0007's triggers: no new external interface (the page variables, the handler
  actions and the timer are the interfaces they were; what is new is which code answers
  them, which boundary 15 already records); no new sign-in method; no new dependency;
  no new processing of restricted data (a per-viewer source reads the cookie the
  `odoo-identity:` render already read). The questions are these. Information
  disclosure: a session credential handed to a source whose render is shared and
  cached, so one viewer's value is the next viewer's page; a per-viewer value reaching a
  render the per-viewer mark did not (a site-wide variable, an error page). Tampering
  and injection: a remote system's records reaching a template as markup or a link
  scheme. Elevation of privilege: a handler type run under a capability it never
  declared, from an origin it did not list, or by the timer's job account without the
  cap. Denial of service: a source that dies or hangs on the render path. Spoofing: two
  extensions claiming one prefix or one type name.

controls
: No credential to a shared render (G-8): the context core hands a source carries the
  cookie header and identity only when the declaration says `per_viewer`, and such a
  page is never read from or written to the page cache and is no-store on output (the
  mark main sets from the peek, `_protected`); a per-viewer source anywhere the mark did
  not reach is refused with a WARN and the empty string (SM857's mechanism). Inert by
  core (G-8): every scalar a source answers is HTML-escaped and made unable to spell a
  link or break JSON before a template sees it, and a reference that is not a list or a
  mapping is dropped. Fails closed (G-9): a source that dies, cannot be loaded, is off or
  answers no value is the empty string with one WARN line naming the prefix, the key and
  the reason; the page renders. The cap rule: a type's `cap` must be in the engine's
  capability list, it gates creating, editing, deleting and scheduling a handler of the
  type as a core type's does, and the scheduler refuses an entry whose job account does
  not hold it (`Daemon::Jobs`, `cap_for_type`, unchanged). The origin gate: `deliver` runs
  only from an origin the type lists; the timer and a form are the two core has. The
  schema check refuses a key the type does not declare, as for a core type. What crosses
  to `deliver` is the visible fields (never a `_`-prefixed key) and a context without the
  handler list or the uploads. Off means off (G-1): a type whose extension is off leaves
  the catalogue, so a saved handler of it is a named problem and is not delivered, and a
  source whose extension is off resolves empty. One owner per name: the build refuses the
  later claimant of a prefix or a type name. The loader's own rules (boundary 15) hold:
  the extension's module, from its payload lib, found nowhere else. t/unit/extensions/79
  (sources, through the real processor), t/unit/extensions/73 (types), t/lint/321 (seven
  core files leave the allow-list), and Odoo's own tests unchanged in what they assert.

residual risk
: What a source reads and what a type does are the extension's own code, under
  boundary 15's contract-not-sandbox: the Odoo source's refusal of a writing operation
  is now Odoo's line, not core's, and a second extension's source is trusted to be the
  read it declares (`read_only` is a declaration core cannot verify). A source's cost on
  the render path is unbounded by core, as `db:` and `url:` are; `live` and `per_viewer`
  keep such a page out of the cache's proof, so a slow source is a slow page, not a stale
  one. The peek that marks a page per viewer is a trigger on the prefix, wider than the
  grammar (a false positive costs a cached render); a per-viewer source the peek cannot
  see (a site-wide variable) is refused at the render, never cached. The manager's copy
  of the offline-app rule reads the same index (t/unit/manager/368 runs both). A page
  naming `odoo-identity:` on a site whose Odoo extension is off now renders the literal,
  where it rendered an empty mapping before; such a page cannot have a cookie to read.

verdict
: accepted, confirmed by the release manager on 2026-11-08 at the 0.16.8 compliance
  walk (ruling 177). No ADR 0007 trigger fires; recorded because the request path and
  the handler catalogue gain their first callers of boundary 15's loader, as the X1
  entry said each slice would be. The Odoo handler type keeps `manage_connectors` in
  0.16.8 (C-14, ruling 178).

walked
: At the 0.16.8 compliance walk (2026-11-08), against the code on the stack's tip
  (d092a5b8c): the Odoo handler type's declaration in `extensions/odoo.pl`
  (`owns.hooks.handler_types`) carries `cap => 'manage_connectors'`, so creating,
  editing, deleting and scheduling an Odoo handler needs `manage_connectors` as before
  X3, while the ten actions X2 moved are `manage_odoo`'s (ruling 71); `schedule` is in
  `@CORE_SOURCE_PREFIXES` beside `scan`, `db`, `json` and `url`, so an extension
  declaring SM1356's prefix is refused by name at the build (f0916415c,
  t/unit/extensions/79).

### 2026-11-07 - SM1369 X5, the asset part (0.16.8): an extension's files and variables reach the page through the index

Assessment drafted by the developer agent (n770); confirmed by the release manager on 2026-11-08 (ruling 177).
Ruling 55; the design is the extension-hooks proposal's H-10 and "How a hook is found
and run".

what changed
: Three hook kinds go live: `assets` (a file in the extension's payload, served by the
  processor at `/assets/<id>-<file>` and at a declared alias, on every domain, and
  added to a page whose rendered markup carries the attribute `inject_when` names, with
  the data attributes an `attrs` function answers), `components` (a component template
  in the payload) and `template_vars` (a layout variable rendered by the extension's
  function). A new processor part, `lazysite-processor/extensions.pm`, reads the hook
  index module-free and reads the enabled list again, and reaches an extension's
  function only through `Hooks::call_hook`. Odoo's helper, sign-in component, banner
  and display name become declarations; the helper and the component move into
  `extensions/odoo/`; the four core lines that knew them leave.

threat delta
: None of ADR 0007's four triggers fires. No new external interface: the asset paths
  are the existing `/assets/` surface, serving files the package already shipped into
  the docroot, now from the extension's payload; a template variable and a component
  are rendered server side as the core ones are. No new sign-in method, no new
  dependency, no new restricted data. The questions are Tampering and Information
  disclosure through what a declaration can name, and Elevation of privilege through
  the code it reaches. A declaration could name a file outside the payload, an alias
  that replaces an engine asset, a variable that shadows a core one, a module that is
  not the extension's, or an attribute that is not a data attribute; an index left
  behind could serve a disabled extension's file.

controls
: A file is one name with an extension, never a path (`_plain_file`), and the index
  build refuses a declaration whose file is not a regular file, not a link, in the
  payload's `assets/` or `templates/components/` (`check_payload_files`); the
  processor serves only a path built from the index's id and the declared name,
  under the payload the index names, re-checked as a regular file, of a type in
  `%STATIC_CT`. An alias is a path under `/assets/` that is not one of the engine's
  own assets (`%CORE_ASSETS`); a variable's name is a plain identifier that no core
  variable uses (`%CORE_VARS`); an injected attribute is dropped unless it is
  `data-*` with a plain value, and its value is escaped. A function is reached only
  through `call_hook`: the extension and what it requires on at the call, the module
  the extension's own and found nowhere else on `@INC` (C-3, unchanged); a function
  that dies answers nothing. The processor reads the enabled list again
  (`_extension_entries`), so an index left behind serves nothing of an extension the
  conf does not list. t/unit/extensions/76 covers each: served at both paths, injected
  once with the escaped attribute and the non-data attribute dropped, nothing when
  disabled or absent from the conf, the two index readers to one answer, and the
  refusals (a file not in the payload, an alias of a core asset, a path as a file
  name, a non-data `inject_when`, a core variable's name).

residual risk
: A shipped extension is trusted code (the proposal's "What the model does not
  claim"): its `attrs` and `render` functions run in the processor as the site user
  and answer what they answer; only the attribute names and the escaping are core's.
  With the extension off the helper is not served, where before the docroot carried a
  copy: a page that loaded it with the extension off loses a script that had nothing
  to talk to.

verdict
: accepted, confirmed by the release manager on 2026-11-08 (ruling 177): no trigger
  fires; recorded because the processor now serves files and renders markup named by
  an extension's declaration, under the checks above.

### 2026-11-07 - SM1396 (0.16.8): the offline kit keeps a person's reads and queued writes in their browser, owned by login

Assessment drafted by the developer agent (n770); confirmed by the release manager on 2026-11-08 (ruling 177).
Ruling 53 (the condition: owned by login, an item with no owner is nobody's), ruling 74.
SM1397 (a favicon fallback: two fixed public bytes-strings, a site's file winning) and
SM1398 (`page_url_raw`, under the SM824 raw-twin contract) move no control.

what changed
: A new extension, `app-offline` (`requires: odoo`), declares one script and one
  template variable through SM1369 X5's hooks. The script wraps the Odoo browser
  helper: it keeps the last good answer to each read, queues a change made with no
  signal (or cut off before an answer) and sends it once the signal is back with the
  `Idempotency-Key` the endpoint already honours (SM1223), and shows the connection,
  the signed-in state and the app's install and update state in a layout's slots. The
  page endpoint's `?csrf=1` answers one more field, `owner`: `Session::login_label`, the
  hash of the login the call records already name a sign-in by, taken from the site
  session's identity (`odoo:<login>`), so only on a site whose Odoo sign-in is the site
  sign-in (`odoo_site_signin: on`; rulings 161, 163). The identity cookie is unchanged
  and carries no label of the login; `?csrf=1` asks Odoo nothing; on a default Odoo
  site there is no owner and the kit keeps nothing. The kit stores what it keeps in the browser's localStorage, under the
  site's origin, keyed by owner.

threat delta
: ADR 0007's new-processing-of-restricted-data trigger fires (ruling 177, which names
  it new processing of personal data): a person's data - the answers a page was given
  for them and the changes they asked to send - is kept in their browser across pages
  and sign-ins, where before it lived only in the page. It is contained by the purge
  at sign-out keyed to the login: the kit wraps the Odoo helper's `signOut` and, for
  the owner label of the login signing out, empties that owner's kept reads in
  localStorage; nothing is kept without an owner, and an owner's items are shown and
  sent only while that login is signed in. The other three triggers do not fire: the
  kit posts to the existing endpoint through the existing helper and header, and no
  sign-in method or dependency is added (the label is what the records already hold).
  The questions are
  Information disclosure on a shared browser (one person's kept answers or queued
  changes shown to, or sent as, another), Tampering of the queue (a change sent twice,
  or a change kept for nobody sent as whoever signs in next). The identity cookie is
  unchanged (rulings 161, 163).

controls
: Owned by login: a kept read or a queued change is stored under the owner the
  endpoint named, shown only while the same owner is signed in, and a flush sends
  only the current owner's queue; a write with no owner is refused (`no-owner`) and
  kept nowhere; signing out drops the person's kept reads. The label is a truncated
  SHA-256 of the login under a fixed prefix (`signin:` + 16 hex,
  `Session::login_label`), made from the verified site session's user and only while
  its Odoo session stands, and checked to that shape before the kit accepts it; it
  names nobody to a reader and authorises nothing. Sent once: every change carries an `Idempotency-Key`, a queued
  change is sent again only with the same key, one flush runs at a time, and an item
  leaves the queue on any answer. The store holds what the endpoint answered a page
  and what the page asked to send: never the visitor token, a cookie (HttpOnly, the
  script cannot read them) or a password. t/unit/extensions/78 drives the kit against
  a 127.0.0.1 endpoint stand-in: two `online` events send each queued change once; a
  cut-off send is sent again with the same key; no owner is refused; another login's
  queue is not sent and stays theirs; another login finds no kept read; sign-out drops
  the reads and keeps the queue; the store holds no token; on a default Odoo site's
  answer (signed in, no owner) nothing is kept, queued or sent. t/unit/odoo/63: on a
  site with the Odoo site sign-in `owner` is the login's label; t/unit/odoo/41: a
  default Odoo site, signed in and named, answers no owner and asks Odoo nothing, nor
  does a visitor; t/unit/odoo/28: the cookie's keys are the contract's, and it carries
  no login label however it is minted.

residual risk
: What the browser keeps is as safe as the browser's storage for that origin: a
  person who leaves a shared device signed in leaves their kept answers readable by
  the next person at that device, as the page itself would be; signing out drops them.
  A queued change waits in storage until its owner signs in again, or the person
  clears the site's data. The kit keeps data only on a site with the Odoo site
  sign-in; on any other Odoo site it keeps nothing, which is the safe failure (SM1396
  K-1, answered by rulings 161 and 163: the identity cookie stays as OI2 states).

verdict
: accepted, confirmed by the release manager on 2026-11-08 (ruling 177): the
  new-processing-of-restricted-data trigger fires (a person's data kept in their
  browser) and the change is contained by the purge at sign-out keyed to the login and
  by the owner rule above, so the ADR 0007 waiver stands. The identity cookie is
  unchanged (rulings 161, 163).

walked
: At the 0.16.8 compliance walk (2026-11-08), against the code on the stack's tip
  (d092a5b8c): `extensions/app-offline/assets/kit.js` keeps one localStorage item,
  `lazysite-app-offline:v1`, holding `owners`, one bucket of `reads` (at most 50) and
  `queue` (at most 100) per owner; `keep` and the queue write nothing when there is no
  owner, and `askOwner` accepts `owner` from `?csrf=1` only in the `signin:` + 16 hex
  shape. The purge is the kit's wrapper of `LazysiteOdoo.signOut`: once the helper's
  sign-out answers, it sets the signing-out owner's `reads` to empty and clears the
  owner, and leaves that owner's `queue`, which is sent for that owner alone at their
  next sign-in. `lazysite-odoo.pl` answers `owner` from
  `Lazysite::Odoo::Session::login_label` of the site session's `odoo:<login>` user.
  What the purge does not reach: a queued change (kept for its owner, by design), and
  kept reads where the session ends without the helper's sign-out (the site's own
  `/logout`, an expired session, a closed browser), which stay under the owner's label
  and are shown to no other login. Kept reads have no age limit of their own; the
  50-read cap per owner is the bound. Ruling 183 keeps the purge as built and recorded
  here. t/unit/extensions/78 holds the sign-out
  (reads dropped, queue kept) and the owner rules.

### 2026-11-07 - SM1395 (0.16.8): an anonymous public write binding keeps no join

Assessment drafted by the developer agent (n771); confirmed by the release manager on
2026-11-08 at the 0.16.8 walk (ruling 177); ruling 154 asked for the setting.

what changed
: A binding setting `anonymous: 1` on the Odoo extension's bindings
  (`Lazysite::Odoo::Binding::parse`), allowed only with `public` in `modes` and refused
  otherwise naming why. Under it: (1) the call record's line for the call, its
  refusals and its confirm, withdraw and resume (`Lazysite::Odoo::_rec_base`, and
  `_anon_rec` for a record built before its binding is known) is written without
  `ip` and without `visitor`; the binding, the time, the phase, the outcome and the
  idempotency key OOM holds stay, and the shared audit row, read from the same
  record, carries no address either; (2) once the plan is spent - an immediate apply
  as it answers, a confirmed plan when it is confirmed, withdrawn, settled or
  dismissed - the parameters leave the plan and run records
  (`_redact_spent_plan`: in `plan.json`, `run.json`, `result.json` and the journal,
  here and in the daemon's run folder, every value under `params`, `vals`, `before`,
  `after` and `values` is set to null and the keys stay); (3) ruling 160, at the same
  point the visitor's hash leaves them too: `meta.json`'s owner and OOM's own records
  in the plan and run folders (`plan.json`'s `actor`, `run.json`'s `planned`,
  `approval` and `applied` `by`, the journal's and OOM's `audit.jsonl`'s `actor`)
  become `visitor`, with no hash (`_unhash_visitor`). Until the plan is spent its
  owner keeps the hash, so a plan is still confirmed by its maker and nobody else:
  the confirm's ownership check reads it before the apply that spends the plan. A
  spent plan is nobody's: a later confirm or withdraw of it is refused as not found,
  and that refusal line, built once the plan's binding is known, carries no hash
  either. The per-visitor rate cap is unchanged: it counts by the visitor's hash in
  `recent.jsonl`, a rolling hour's counter no call line now joins to. Default off: a
  binding without the setting records as before. (4) Ruling 168: a repeat of a spent
  plan's confirm or withdraw that carries the same `Idempotency-Key` gets the first
  stored outcome back (`Lazysite::Odoo::_spent_repeat`), as SM1223 answers any
  caller: `ok`, `repeat`, the outcome from `result.json` (the plan folder's, or the
  daemon's run folder's), which the redaction has already stripped of values, and
  nothing sent to Odoo. The match is by the plan's own idempotency record - the key
  scoped to binding and sender (`idem_derive`) that `meta.json` keeps as `idem` -
  derived from the request and compared, never by the visitor: no hash is written to
  the line (`_rec_base`, carrying `idem` and `repeat`), the audit row, the plan or run
  records or the rate counter (the repeat takes no rate count, as the not-found it
  replaces took none). A confirm's repeat passes the gate and the plan's hour, as any
  confirm does. Without the key, with another, or from another visitor holding the
  key, it stays not found. The withdraw takes the endpoint's `Idempotency-Key` too,
  checked as a confirm's (malformed, or other than the plan's, refused), and a key
  the first confirm or withdraw carried is kept on a plan made without one.

threat delta
: Information disclosure, narrowed: less processing of personal data, which is the
  point of the ruling. Before, a public write binding kept, for the plan's retention
  (`$PLAN_KEEP_DAYS`) and the call record's 90 days, two records that together said
  who sent what from where: the parameters and the owner hash in the plan store, the
  address and the same hash on every call line. The hash was the join. After, on an
  anonymous binding, no stored record holds the address, and the parameters are gone
  once nothing will read them again, and so is the hash (ruling 160); what remains
  is the hash in a plan waiting for its confirm (at most `$PLAN_TTL`, then the plan
  is refused as expired and kept until its retention ends) and in the rate counter
  for an hour - a pseudonymous key joined to a binding and a time, and to nothing a
  person sent once the plan is spent.
  Nothing is widened: the setting takes nothing away from the gate (mode, switch,
  OOM, connection), the caps, the CSRF token or the plan's ownership; a confirm is
  still refused to anyone but the maker. Repudiation, slightly widened by design: an
  operator reading the record of an anonymous binding can no longer say which
  visitor made which call or from where - the trade the ruling makes, taken only
  where the operator sets it, per binding. Ruling 168 widens nothing: a repeat is
  answered only to a request whose visitor key and Idempotency-Key derive the plan's
  own scoped key, with the outcome that request's first send was already given, and
  nothing reaches Odoo. ADR 0007: no trigger fires - no new interface, sign-in
  method, dependency or data; a setting on an existing door that stores less, and an
  answer on an existing door (the withdraw now reads the header the confirm already
  read).

controls
: t/unit/odoo/139: after an anonymous immediate apply the call line and its audit
  row carry no address and no hash; the plan, run and journal records hold no
  parameter value and keep their field names, fingerprint and outcomes; the setting
  is refused on a non-public binding and for a value that is neither 0 nor 1; the
  per-visitor cap still trips and is counted by the hash in `recent.jsonl`; a
  confirmed plan keeps its parameters until the confirm and loses them after, with
  both lines bare; a binding without the setting records the address and the hash as
  before. Ruling 160: the owner keeps the hash until the confirm, the maker's confirm
  still works, and after it (and after an immediate apply) the owner is `visitor`
  and no file in the plan folder names the hash; a second confirm is not found and
  its line names no hash. t/unit/odoo/137, through the real oomd: the same for a
  confirmed plan and an immediate apply, in both the plan folder and the daemon's run
  folder (which names the hash before the confirm). Fails with the setting reverted
  (the binding cannot be saved) and with the record and redaction reverted (the lines
  carry both, the records keep the values and the hash).
  Ruling 168: t/unit/odoo/138 (in-process) - a repeated confirm with the plan's key
  gets the first outcome (`repeat`, the same counts, nothing sent to Odoo, no value in
  the answer), its line is bare and carries the scoped key, it adds no rate count, and
  no file in the plan folder, call line or audit row names the hash (which the same
  measure finds before the confirm); without the key, with another, or from another
  visitor with the key, not found; a confirm's or a withdraw's own key on a plan made
  without one is kept (scoped, never the caller's) and matched; a withdraw refuses a
  malformed key and one other than the plan's, and its repeat with the key answers
  `withdrawn` and `repeat`, without the key or with another not found.
  t/unit/odoo/137 adds the confirm's repeat through the real oomd, answered from the
  daemon's run folder, with neither folder, the call record nor the audit naming the
  hash. Each fails with the change reverted (every repeat is not found).
  t/unit/odoo/03 (the record takes fixed fields only), 11 (the caps), 12 and 69 (a
  plan's life), 96 and 97 (SM1223) still pass.

residual risk
: Ruling 160 closes what the first draft left: once the plan is spent no record in
  the plan or run folder names the visitor's hash. What remains: a plan that is never
  confirmed, withdrawn or dismissed - one left to expire, or one whose apply left a
  change unknown and is kept for its resume (SM1279) - keeps the owner hash, and the
  parameters, until its retention ends, since it is not spent; the hash is joined
  there to the values a visitor sent but to no address. A file the redaction cannot
  rewrite is left as it is (as `purge_plan_blobs` leaves one), so a failed write
  keeps the hash in that file. The engine's event log carries the
  binding and the operation for a refusal, never the parameters, as before. A page
  that puts personal data into a parameter the operation writes to Odoo puts it in
  Odoo, which this does not touch. A binding switched from anonymous to not keeps the
  records it wrote while anonymous as they are (bare), and vice versa.
  Ruling 168: the scoped key in `meta.json` is a hash of the binding, the visitor's
  hash and the caller's key; it names no visitor, and can be matched only by someone
  holding both the visitor's key and the caller's Idempotency-Key, who learns the
  first outcome they were already given. A repeat answered from a file takes no rate
  count, so its cost is a file read, as a not-found refusal's is. A spent plan whose
  first answer was a refusal (stale, applied elsewhere) has no stored outcome and a
  repeat of it stays not found.

verdict
: accepted, confirmed by the release manager on 2026-11-08 at the 0.16.8 walk (ruling
  177): a hardening (less processing of personal data), no trigger fired.

### 2026-11-07 - SM1413 (0.16.8): a notify handler's recipients may name a group

Assessment drafted by the developer agent (n771); confirmed by the release manager on
2026-11-08 at the 0.16.8 walk (ruling 177); ruling 158.

what changed
: `Lazysite::Outbox`'s recipient grammar gains `{"groups":[...]}`. At send time the
  notify-outbox job reaches every member account of each named group (the group
  store's own walk, `Auth::Settings::group_closure_in`, so nested members count) at
  the address its account record holds. A member with no address is skipped and
  counted (a `no-address` ledger line, the rule's status). A named group must exist
  at save. Authoring a notify handler still needs `manage_notifications`.

threat delta
: None new. A group source reaches the same people an `{"accounts":[...]}` list
  naming them would, at the same addresses, through the same send: one address per
  recipient, once, the per-recipient cap, one audit row each, the unsubscribe link.
  What a group adds is reach that follows membership: a person added to a named
  group, or to a group nested in it, is mailed by the rule from then on without the
  rule changing. Who may change membership is the users tool's existing control
  (conferral and nesting rules, SM268); a group's address limits (SM1140) are a
  request's and do not narrow who the job mails - the job has no visitor. A group
  store that will not open makes the entry retry rather than read as nobody, so a
  fault never silently drops recipients and never widens them. ADR 0007: no trigger
  - no new interface, sign-in method or dependency; account addresses were already
  mailed by rules naming accounts, so no new processing of personal data.

controls
: t/unit/notify/10: direct and nested members each mailed once; a member with no
  address skipped, counted and not audited; the unsubscribe link carried; the cap
  holds; the operator group named and reached; an unknown group refused at save
  naming it. Fails with the groups source removed. t/unit/notify/01-09 unchanged.

residual risk
: A rule naming a large group mails every member: the per-event bound
  (`$MAX_RECIPIENTS`, 5000) and the per-recipient cap apply as for a table source.
  An operator who nests a group inside a named group widens the rule's reach; the
  rule's row does not say how many members it resolves to before it runs (the
  outbox card shows who each queued event resolves to).

verdict
: accepted, confirmed by the release manager on 2026-11-08 at the 0.16.8 walk (ruling
  177): no trigger fired.

### 2026-11-07 - SM1412 (0.16.8): owner_contact is retired

Assessment drafted by the developer agent (n771); confirmed by the release manager on
2026-11-08 at the 0.16.8 walk (ruling 177); ruling 159.

what changed
: `Lazysite::Notify` no longer mails a form's submission notice to `owner_contact` in
  `lazysite/notify.conf` (SM1362, 0.16.6; its 2026-11-06 entry above, ruling 140):
  `_mail_owner`, its call and the built-in templates it used are removed and the key is
  ignored. `lazysite check` names a site that still sets it. No form mails anyone unless
  it names a notify handler (ruling 158).

threat delta
: Information disclosure, narrowed: less processing of personal data. A `notify: full`
  form no longer sends a submission's fields to an address written in a config file; a
  site that wants people told does it through a notify handler, which reaches accounts
  under SM1010's controls (once each, the cap, the audit row, the unsubscribe link).
  Nothing is widened. The SM1362 STRIDE row's owner-mail half ("the site used as a
  mailer") no longer applies; its acknowledgement half stands. ADR 0007: no trigger -
  a removal.

controls
: t/unit/forms/78: with every mail prerequisite in place and `owner_contact` still set,
  a form naming no notify handler mails nobody and stores its submission; fails with the
  owner path restored. t/tools/337: the check names the key with the remedy. SM1362's
  acknowledgement tests (t/unit/forms/68) still pass.

residual risk
: A site that relied on the owner mail on 0.16.6 or 0.16.7 stops getting it at the
  upgrade until it adds a handler; `lazysite check` and UPGRADE.md say so. OBLIGATIONS.md's
  row for "a form's owner address" named `owner_contact`; the 0.16.8 walk restates it
  for a notify handler naming a group (SM1413).

verdict
: accepted, confirmed by the release manager on 2026-11-08 at the 0.16.8 walk (ruling
  177): a hardening (less processing of personal data), no trigger fired.

### 2026-11-07 - SM1354 (0.16.8, PENDING): a page's copy, and publish_copies on existing doors

Assessment drafted by the developer agent (n772); confirmed by the release manager on 2026-11-08 (ruling 177).

what changed
: A page can be copied to `lazysite/copies/pages/<page path>`, the copy changed by path
  like any page, and the copy published over the page or discarded (control API
  `page-copy`, `page-copy-publish`, `page-copy-discard`, `page-copies`; MCP `copy_page`,
  `publish_copy`, `discard_copy`; `preview_page` and the manager's preview render a copy;
  the editor's Copy, Publish, Discard and Undo). `lazysite/copies/pages/` joins
  `Manager::Common`'s carve-outs from the `lazysite/` blocklist, gated `manage_content`.
  A new capability, `publish_copies` (Content section), is needed with `manage_content`
  to publish over MCP or the control API; no seed, top-up, migration or shipped role
  grants it (`Auth::Settings::@OFF_BY_DEFAULT`).

threat delta
: No ADR 0007 trigger fired: the actions are new verbs on the existing control-API and
  MCP doors under existing authentication, no new sign-in method, no new dependency,
  and a copy holds the page's own data class. The questions are these.
: Information disclosure, by a copy read by someone who may read the page but not
  change it, or by a scoped grant reaching another folder's copy through the `lazysite/`
  skip. `Auth::Acl::_acl_allows` and `_acl_denied` map a copy to its page in WRITE mode
  for both read and write, and the MCP and control-API scope checks ask the copy's page
  (`Lazysite::PageCopy::scope_path`) before they skip `lazysite/`. A copy is never
  served: it is in the engine tree, rendered only as a draft that writes no cache, and
  excluded from content history.
: Elevation of privilege, by an agent putting its own text live. Publishing over MCP or
  the control API needs `publish_copies`, off by default (ruling 155), as well as
  `manage_content` and the page's write rule; the publish is `Manager::Files::action_save`
  at the page's path, so every refusal a save applies (raw HTML, form binding, encoding,
  the active artifacts, the page's rule) applies. A person publishes with
  `manage_content` only through a cookie session, as they save.
: Tampering, by a copy carried out of the folder past the publish: upload (single and
  multipart), delete, mkdir, move and file copy are refused in the folder, and a save
  there needs an open copy. WebDAV still denies the folder outright. A copy taken before
  someone else's change is refused at publish (`stale-copy`, the page's byte digest),
  so a publish never overwrites a newer page unseen.
: Repudiation: each publish is one content-history commit naming the publisher, the
  door and who prepared the copy, and the audit trail records the action as before.

controls
: t/unit/mcp/76 (the tools, the publish_copies gate, the stale refusal, the folder's
  refusals, the page's write rule over the copy), t/unit/mcp/77 (a copy is in its page's
  scope), t/unit/manager/490 (the manager and control-API doors; a token needs
  publish_copies and manage_content; a manager group seeded without publish_copies and
  offered it; the multipart upload refusal).

residual risk
: An open copy holds the page's text in the engine tree until it is published or
  discarded. Where content history is
  not kept, a publish has no version to undo to and the answer says so. An operator who
  grants `publish_copies` lets that group's agents publish without a person looking.

verdict
: accepted, confirmed by the release manager on 2026-11-08 (ruling 177): no trigger
  fired; recorded because a new capability gates writes on existing doors and a new
  carve-out opens part of `lazysite/` to the file verbs.

### 2026-11-07 - SM1355 (0.16.8, PENDING): availability switches, row history and undo, and wizards

Assessment drafted by the developer agent (n772); confirmed by the release manager on 2026-11-08 (ruling 177).

what changed
: Seven control-API actions on the existing door (`data-row-switch`, `data-row-undo`,
  `data-row-changes`, `data-wizards`, `data-wizard`, `data-wizard-run`,
  `data-wizard-save`) and six MCP tools (`switch_row`, `undo_row_change`,
  `list_row_changes`, `list_wizards`, `run_wizard`, `save_wizard`), all under the data
  extension's gate. A descriptor may name an `availability` field; a binding may say
  `(available)`. Every row save and delete through `Manager::Data` is recorded in a new
  store table, `_row_changes`, with the row before and after. Wizard definitions are
  YAML files under `lazysite/db/wizards/`; ruling 180 adds a `date` step (YYYY-MM-DD,
  refused in any other shape by name) to the step types, and the schedule's wizard
  (SM1356) ships as an example in `/docs/data-tables` (`opening_hours`), saved by a site
  over its own schedule table, not installed as a file. Ruling 170 adds a daemon job,
  `row-history-prune` (daily), to the scheduler's closed job set.

threat delta
: ADR 0007's new-processing-of-restricted-data trigger fires (ruling 177, which names
  it new processing of personal data): the history keeps rows' earlier values, a
  person's data among them, including values a later write or a delete removed from
  the table, for the table's period (90 days by default, rulings 170 and 175). It is
  contained by the period and the prune: the write path prunes after each recorded
  change, and the daemon's daily `row-history-prune` job prunes every table the history
  names, so a store nobody writes to keeps nothing past its period either. The other
  three triggers do not fire: new actions on the existing doors under existing
  authentication and capabilities (`manage_data`, `write_data`), no new sign-in
  method, and no new dependency (YAML::PP and DBD::SQLite were declared). The
  questions are these.
: Elevation of privilege, by a switch, an undo or a wizard reaching a row its caller
  may not write. Each is a row write through `update_row`, `delete_row` or
  `Tables::reinsert_row`: the control API asks `row_write_refusal` (writable_by) and
  passes `row_authority` exactly as `data-row-save` does, `table_rule_refusal` binds a
  table's own rule, and putting back a deleted personal row is refused to anyone but
  its owner or an operator. MCP stays `manage_data`, as `save_data_row` is.
: Information disclosure, by the history showing rows' old values. `data-row-changes`
  and `list_row_changes` are `manage_data`'s (a `write_data` holder is refused) and ask
  the table's read rule; the history holds nothing the table did not.
: Tampering, by an undo overwriting a newer change: refused as `stale-change` unless
  the row is exactly as the change left it, and a change is undone once. A wizard
  writes only through the row save, so every value is coerced as any write's; its
  definition is checked against the table at save and at load, and saved only with
  `manage_data`, as a descriptor is.
: Repudiation: each change names its actor and its door (`manager`, `api`, `mcp`,
  `endpoint`, `wizard:<name>`, a fixed word set, never caller text); the audit trail
  records the mutating actions as before.
: Denial of service: one extra read and one insert per row write, and (ruling 170) a
  prune: one delete per table the history names, past that table's period; listing is
  capped at 200. The stored history is bounded by time: 90 days by default, or the
  table's `row_history_days` (a positive whole number of days, at most 36500, refused
  otherwise), a deleted row's changes included. Pruning runs after each recorded
  change and once a day in the daemon's `row-history-prune` job, which makes the same
  call (`RowHistory::prune` with `RowHistory::period_for`) for every table the history
  names, so a store nobody writes to is pruned too. A prune that fails is logged; the
  write stands, and the job records an error with its reason.
: Elevation of privilege, by the job: none. It runs as the configured
  `daemon_job_user`, the account the daemon's other housekeeping jobs
  (`sessions-sweep`, `connectors-sweep`) run as, and needs only `run_jobs` (ruling
  175: retention is never refusable by a missing grant). It reads and changes no
  current row: it removes only changes past their table's period, which the write
  path removes anyway, returns nothing of what it removed, and on a site with no data
  store opens nothing and creates no store. Repudiation: each run is one audit row
  (`row-history-prune`, origin `daemon`) naming the job account, the tables the
  history held and how many changes went, or the failure. The job fires no trigger of
  its own: no new interface, account, sign-in method or dependency, and the job is
  engine code in the closed set; it is the control that contains the history's.
: Tampering, by undoing a change from outside the period: refused as `expired-change`
  (409) even while a not-yet-pruned change is still listed, and the listing marks it
  `undoable: false`.

controls
: t/unit/manager/491 (a write_data token switches only where writable_by names its
  group; its undo refused the same way; the history and wizard definitions refused to
  write_data; the door and account recorded; a deleted row put back with its authors),
  t/unit/mcp/78 (the tools, the stale and repeat undo refusals, the required question,
  a manage_content account refused), t/unit/data/80 (the definition rules, the step
  walk, `(available)` refused without the field), t/unit/data/81 (ruling 170: a change
  past the period is refused as expired and pruned by the next write and not by a read,
  a table's period overrides the default, a deleted row's history goes after the
  period, a bad `row_history_days` refused by name), t/unit/data/82 (a store nobody
  writes to loses its expired changes when the job runs and keeps those inside the
  period, a table's own period and the default for a table no longer declared; no
  store is created; the job runs for an account holding only `run_jobs`; each run one
  audit row with the tables and the count), t/unit/daemon/05 (the job is in the closed
  set and needs nothing beyond `run_jobs`).

residual risk
: `_row_changes` keeps rows' earlier values, including values a later write removed,
  for up to the table's period (90 days by default) after the change, and past it by
  at most a day while the daemon runs its job. Where the daemon is not enabled, or has
  no usable job account (the job is then refused, and the run record says so), a
  store nobody writes to keeps expired changes until its next write, as before.
  A table that sets a long period keeps them that long. A write that could not be
  recorded stands without an undo, and says so.

verdict
: accepted, confirmed by the release manager on 2026-11-08 (ruling 177): the
  new-processing-of-restricted-data trigger fires (rows' earlier values kept for the
  table's period) and the change is contained by the daily `row-history-prune` job
  with the write path's prune, so the ADR 0007 waiver stands; recorded too because new
  actions write rows on existing doors.

walked
: At the 0.16.8 compliance walk (2026-11-08), against the code on the stack's tip
  (d092a5b8c): the scheduler's closed job table (`Lazysite::Daemon::Service::Scheduler`)
  holds `row-history-prune` with `every => 86400` and `needs => undef`, so `run_jobs`
  alone admits it (ruling 175); its body, `Lazysite::Daemon::Jobs::row_history_prune`,
  calls `Lazysite::Data::RowHistory::prune` with `RowHistory::period_for`, opens no
  store where none exists, and writes one audit row per run (`row-history-prune`,
  origin `daemon`, the tables and the count, or the failure). `$DEFAULT_KEEP_DAYS` is
  90. `Lazysite::Manager::Data` makes the same call after each recorded write. The prune
  runs where the daemon is enabled with a usable job account; elsewhere the write path
  is the bound, as the residual risk says. The wizard's `date` step is in
  `Lazysite::Data::Wizard` and the `opening_hours` definition in
  `starter/lazysite/templates/docs/data-tables.md`, read and run by t/unit/data/89
  (8f23fa7ef, ruling 180).

### 2026-11-07 - SM1356 (0.16.8, PENDING): schedules, dated rows, and a daemon job that deletes rows

Assessment drafted by the developer agent (n773); confirmed by the release manager on 2026-11-08 (ruling 177).

what changed
: A table whose descriptor says `schedule: true` gets the engine's schedule fields
  (`Lazysite::Data::Schedule::schedule_fields`) and its rows are checked at every write
  (`Tables::_write_prep`, `import_rows`). A page or the conf may bind `schedule:<table>`
  (`resolve_schedule`, sources.pm), read through `Tables::resolve_binding` as the visitor,
  as `db:` is. Any table may declare `shows_from` / `shows_until`; `resolve_binding` (the
  page bindings and the data endpoint) leaves out a row outside its window
  (`SQLite::_where`, bound values). The site's `time_zone:` is read from the host's
  zoneinfo (`valid_zone`: a zoneinfo-shaped name that exists there). The render records an
  expiry (`@<epoch>` in the dependency record) and the cache serves no render past it. A
  new daemon job, `schedule-exceptions` (hourly, `needs => manage_data`), deletes passed
  exceptions after writing each to the audit trail with the row (ruling 164), and deletes
  nothing when the trail is off. The schedule's wizard ships as an example in
  `/docs/data-tables` (`opening_hours`), which a site saves over its own schedule table
  with `save_wizard` or `data-wizard-save` (`manage_data`); it asks for a period's or
  an exception's fields one at a time, its dates through the `date` step wizards gain,
  and `opens` and `closes` are optional steps, so the schedule's own row check refuses
  an incomplete row at the save, as for any door (ruling 180).

threat delta
: No ADR 0007 trigger fired. `schedule:` is a new page source on the existing render,
  reading through the existing table gate; no new interface, sign-in method or
  dependency (POSIX and Time::Local are core), and the data is the site's own schedule.
: Information disclosure: a schedule is read as the visitor, so a table that is not
  `public: true` shows nothing (tested), and every value is HTML-escaped and made inert
  as a `db:` value is (`_schedule_inert`; a note carrying `<script>` renders as text,
  tested). A dated row outside its window is withheld from the anonymous surfaces; the
  `manage_data` surfaces still list it, which is intended.
: Tampering / elevation: the daemon job deletes rows, which no job did before. It runs
  under the scheduler's existing identity gate (`run_jobs`, then `manage_data`, the grant
  that deletes a row through the manager) and deletes only exception rows of schedule
  tables whose last day is before today in the site's zone; the zone name cannot name a
  file outside zoneinfo. `TZ` is set and restored around each computation in-process.
: Repudiation: each removal is an audit line naming the job account, the table and key,
  with the removed row as JSON (`|` escaped), read back by `removed_exceptions`; with the
  trail off nothing is removed (tested).
: Denial of service: the schedule is read with `limit=500` and computed over fifteen days;
  a page showing it is cached until its next change of state rather than live.

controls
: t/unit/data/85 (fields, write refusals, open-now across boundaries, exceptions, the
  zone across both clock changes, an unknown zone), t/unit/data/86 (the dated-row window
  on bindings and counts, the expiry), t/unit/data/87 (the removal, its record, the trail
  off, the job's grant), t/unit/processor/185 (escaped output, the expiry on both cache
  branches and in max-age).

residual risk
: A site whose host lacks the named zone reads its schedule in UTC until `lazysite check`
  is read. The schedule's state is only as fresh as the clock of the host.
: The sweep's removals are not recorded in the row history (ruling 179): it deletes
  through `Tables::delete_row`, not the manager's recorded delete, so a removed
  exception is not listed by `list_row_changes` and cannot be undone. The daemon's
  audit row for each removal, carrying the removed row, is the trail
  (`removed_exceptions` reads it back); with the audit trail off nothing is removed.

verdict
: accepted, confirmed by the release manager on 2026-11-08 (ruling 177): no trigger
  fired; recorded because a daemon job now deletes rows and the data endpoint now
  withholds rows by date.

### 2026-11-07 - SM1357 (0.16.8, PENDING): JSON-LD, every public page in the sitemap, llms.txt on by default

Assessment drafted by the developer agent (n773); confirmed by the release manager on 2026-11-08 (ruling 177).

what changed
: The engine adds a `<script type="application/ld+json">` block to the pages a table's
  `structured_data:` mapping names (checked at descriptor load,
  `Lazysite::Data::StructuredData::check_mapping`) and an organisation entry to the home
  page from `site_type`, `site_address`, `site_phone`, `site_email` and `site_hours`
  (`layout.pm _inject_structured_data`). `sitemap.xml` and `llms.txt` list every public
  page, not only registered ones (`registries.pm _registry_lists`); `llms.txt` is on by
  default with an organisation section, and `llms_txt: off` stops it being generated or
  served (ruling 165). Every engine write to a table touches a change stamp
  (`Tables::touch_stamp`) that a render records and the cache honours on both branches.

threat delta
: No ADR 0007 trigger fired, and the two that come closest are named. new-external-
  interface: `llms.txt` and `sitemap.xml` were already served registries; JSON-LD is new
  markup on pages already served. new-processing-of-restricted-data: none - **the
  summary file and the JSON-LD publish only data the site already serves publicly**:
  the registries list a page only when `_registry_hidden` finds it neither draft, ACL
  governed nor gated (identity plays no part), and the JSON-LD reads rows as an anonymous
  visitor through `resolve_binding`, so a non-public table, a `where:` condition and the
  dated window all apply, exactly as at the data endpoint.
: Information disclosure: tested that a protected page (auth:, auth_groups:, a read
  rule), a draft section, an api/raw page, a page copy under `lazysite/copies/` and the
  engine's system pages are in neither the sitemap nor `llms.txt` (t/unit/processor/187),
  and that a non-public table's rows appear nowhere on a mapped page
  (t/unit/processor/186). The organisation entry publishes only conf values an operator
  set for the purpose, and only once one is set.
: Tampering (script injection through a row): every JSON-LD value goes through one
  encoder - ASCII JSON with `<`, `>` and `&` as `<`, `>`, `&` - so no row
  value can close the script element, open a comment or start markup; a link property
  with a script-capable scheme is dropped (`unsafe_link_scheme`). Tested with a row
  spelling `</script><script>alert(1)</script>` and a `javascript:` URL.
: Denial of service: one mapping emits at most 100 objects; the descriptor scan is a
  line grep before any module loads, so a site with no mapping loads nothing.

controls
: t/unit/processor/186 (mapped pages only, public rows only, inert encoding, refresh on
  a row write, the organisation entry, mapping refusals), t/unit/processor/187 (the
  listing rule, the summary's content and its off switch), t/unit/processor/185 (a
  db: page with a ttl: refreshes on a row write), t/tools/340 (check's findings).

residual risk
: On upgrade the sitemap and `llms.txt` grow to every public page; a page an operator
  meant to keep out of search engines but left public and unmarked is now listed (the
  UPGRADE note says how to keep one out: `search: false`). A row changed outside the
  engine touches no stamp.

verdict
: accepted, confirmed by the release manager on 2026-11-08 (ruling 177): no trigger
  fired; recorded because the summary and the sitemap now list by default and pages
  gain machine-readable copies of table rows.

### 2026-11-07 - SM1407 (0.16.8): analysts and lead-readers reach a site bootstrapped before them

Assessment drafted by the developer agent (n774); confirmed by the release manager on 2026-11-08 (ruling 177).

what changed
: The users tool adopts the two roles the seed alone carried, `analysts` and
  `lead-readers` (SM631, 0.11.2), on a site that lacks them (`_adopt_layer_roles`, run
  before `_adopt_added_bundles` in `_ensure_groups_seeded`). The rules are the agent
  roles' (SM1371, SM1393): a bootstrapped site, an absent role only, adopted with no
  member, once through `bundles-adopted.json`, which an unreadable record stops. Two
  more: only where the bundle layer is there (a shipped bundle present), and never on a
  store whose manager group carries the `seeded` mark - the mark came after the roles,
  so absent there is an operator's delete, recorded as had. Each adopted role is nested
  into the shipped bundles present that list it (`analysts` into cap-analytics and
  ch-ui, `lead-readers` into ch-script), and cap-audit, which only `analysts` draws on,
  is then adopted by `_adopt_added_bundles` with it inside.

threat delta
: Elevation of privilege is the question. A role is adopted with no member, so no
  account's capabilities change until an operator puts one in it; its grants are a new
  install's (`analysts` reads analytics and the audit trail through its bundles;
  `lead-readers` holds `read_submissions` and the script channel). The bundles it is
  nested into gain a sub-group with no member, which confers nothing. What a name alone
  could get wrong - an operator's own group under one of the two names - is not
  touched: a present group is never rewritten or nested. No trigger of ADR 0007's four
  fires: no interface, method, dependency or data is added; the stores and their modes
  are unchanged.

controls
: t/unit/users/74: a store from before the two roles gains both on first use, as
  shipped, with no member, nested as a new install nests them, cap-audit with
  `analysts` inside, and the next use changes nothing; a role the had-record names does
  not come back, nor one an operator deletes after adoption; on a marked store neither
  is adopted and both are recorded as had; a site without the bundle layer gets
  neither. With the change reverted, subtests 1 to 3 fail. t/unit/users/72 passes
  unchanged.

residual risk
: An operator who deleted either role on an unmarked store before the had-record
  existed (SM1262, 0.16.1) gets it back once, with no member, as SM1371's roles would
  have been; deleting it again is final. A pre-0.11.3 store whose manager group was
  later rewritten by `setup-sysop` (which marks it) reads as marked and adopts
  neither.

verdict
: accepted, confirmed by the release manager on 2026-11-08 (ruling 177); no trigger
  fired.

### 2026-11-07 - SM1414 (0.16.8): a member saves content over their own session

Assessment drafted by the developer agent (n775); confirmed by the release manager on 2026-11-08 (ruling 177).

what changed
: A new capability, `write_content`, opens the manager API's cookie door
  (`/cgi-bin/lazysite-manager-api.pl` over a signed-in session) to an account that
  holds it and does not hold `ui`, for six actions: `read`, `list` (ruling 173), `save`,
  `mkdir`, `move` and `delete` (declared `member_content` in
  `Lazysite::ControlApi::Actions`). Since
  SM1057 (0.15.5) that door refused every such account. Every other action keeps
  SM1057's refusal, as does every account holding neither capability. A `ui` holder
  never takes this door and is unchanged. The capability implies nothing and no
  shipped role holds it. The operator group is topped up with it, as with every
  capability (SM645), which changes nothing for an operator.

threat delta
: ADR 0007's new-external-interface trigger fires: an authenticated write door is
  opened to a class of account (members, who may number in the hundreds and are not
  managers) that it was closed to. No sign-in method is added (the session is the
  existing cookie, verified by the auth wrapper). No dependency is added, and no
  restricted data is processed in a new way. The other three triggers do not fire.
  The questions are SM1057's two causes and the reach of the door:
  - Elevation of privilege: could a member write a path no rule governs, or a file
    whose rule names someone else? (SM1057's first cause: an ungoverned path is open
    to every writer.)
  - Tampering: could a domain member's path land in the primary's tree or another
    domain's? (SM1057's second cause.) Could a path reach the engine's tree
    (`lazysite/`: the auth store, the ACLs, nav, forms)?
  - Elevation of privilege: could a member reach any other action (acl-set, config,
    users, uploads, copy) or widen a rule?
  - Spoofing and Tampering: could a cross-site page drive a member's session?
  - Information disclosure (ruling 173, `list`): could a listing show a member
    content a rule keeps from them, the engine's tree, another domain's content
    (a domain nested in the session's own tree included), or the account names a
    rule's lists, owner and lock carry?

controls
: The set is closed. The `ui` gate admits a `write_content` holder only for an action
  declared `member_content`, and a load-time check in Actions refuses that
  declaration on any action outside the ruled six, or on one that is not scoped
  and on the file surface. acl-set, acl-get, acl-remove, copy, file-upload, the
  locks, config and users all answer SM1057's refusal.
: A write is an allow-list. For save, mkdir, delete and both ends of a move, the rule
  governing the path for writing (its own key, its page stem, the longest ancestor
  folder, the site-wide rule) must name the account or one of its groups in its write
  list (`Lazysite::Auth::Acl::write_rule_names`). An ungoverned path is refused, a
  rule naming others is refused, and an owner who is not in the list is not admitted.
  A folder moved is refused when any rule beneath it does not name the caller. The
  handler's own rule check, blocklist and extension guards run after this one. An
  unreadable ACL store refuses (`cannot-tell`).
: The paths are the session's domain's. `path` and `to` are refused empty, climbing
  (`..`), with a NUL or a backslash, or in the reserved tree (before and after
  resolution). They are then resolved inside the content root of the domain the
  request arrived on, in place, so the scope check, the carve-out check, the handler
  and the audit row read the one file that is written. The caller is confined to its
  own domain scopes where its domain access resolves any (a locked member stays
  locked), else to the session's content root; on the primary that is the docroot
  less the other domains' roots (SM1372). A resolved path inside another domain's
  content root, as one nested in the session's own tree is, is refused for every
  action.
: A listing is cut to what a rule lets the member read
  (`Lazysite::Manager::Files::member_listing`). An entry is shown only when a rule
  governs it (a read list or a write list) and the read the file's rules allow
  admits the member (`Lazysite::Auth::Acl::list_rule_admits`); an entry no rule
  governs is not shown. The reserved tree and every other domain's content root are
  left out. Each entry keeps its name, type, size, time, store label and file facts
  only: no rule lists, owner, lock holder or served-copy hosts, and the answer
  carries no picker lists. Its paths are the site's, the session's root taken off.
  An unreadable ACL store refuses the listing (`cannot-tell`).
  A write answers by the site's paths too (`path`, and a move's `from` and `to`):
  no answer names the folder holding the domain (n776, t/integration/377).
: A member creates no rule: acl-set is outside the set, and the manager's
  manage_content gate is not what admits it, so a rule's first-rule and widening
  checks (SM1057, SM1309) are not reachable from this door.
: CSRF is the door's own (method-keyed, before any gate), and every write and every
  refusal is one audit row naming the account, the action and the docroot path.
: t/integration/377 covers each: saves, reads, mkdir, move and delete where a rule
  names the group, landing in the domain signed in on (two domains and the
  primary); refusals where a rule names others, where none governs, of the domain's
  tree from the primary, of the engine's tree and of a climbing path; acl-set,
  acl-get, config-read, config-set, users, copy and lock refused; an account without
  either capability refused as SM1057 refuses it. Listings: the readable entries
  only, by the site's paths and without rule lists or pickers; an unruled folder
  showing nothing; a protected entry naming someone else hidden; no reserved tree
  and no other domain's root, a nested domain included, with a site-wide rule in
  force. Each control reverted fails a subtest. t/integration/220 and 221 pass
  unchanged.

residual risk
: A member whose group a folder rule names may overwrite or delete any file under it,
  another author's included, unless a rule on that file names only its author: the
  rule is the operator's statement of who writes there, as for a manager. Content a
  member writes is published as written (front matter included), within what any
  writer of that path could already do; the content checks a save applies to every
  writer apply to it. A site-wide rule whose write list names a members' group admits
  that group everywhere it governs, which is what the rule says.
: A listing does not ask the address rules (SM1139) per entry, so an entry under an
  address rule that refuses the member's address is listed by name and its read is
  refused. A listing of a folder the member may not read answers an empty list where
  a missing folder is refused, so the folder's existence is told, as a read's
  `permission` against `not-found` already tells it.

verdict
: accepted, confirmed by the release manager on 2026-11-08 (ruling 177): the trigger
  fires and the change is contained by the closed set, the allow-list, the domain
  resolution, the reserved tree and the listing's cut to readable entries, so the ADR
  0007 waiver stands.

### 2026-11-08 - SM1400, SM1402, SM1404, SM1405, SM1409, SM1411 (0.16.8): a backup is not a layout, a conf for no form, a listing's pickers, a notice mail's shape, a mixed pair, the editor's lock, with no trigger

Assessment drafted by the developer agent at the 0.16.8 compliance walk; confirmed by
the release manager on 2026-11-08 (ruling 182). The rest of 0.16.8 moves no control: SM1397 answers
`/favicon.ico` and `/favicon.svg` with two fixed public images where a site has none,
its own file winning; SM1398 adds `page_url_raw`, a raw twin under the SM824 contract,
that names nothing a page could not already name; SM1399 is a filing (a candidate);
SM1401 adds a sentence to an account's removal and a `lazysite check` finding (a rule
whose owner is no account), changing no rule; SM1408 rewords a refusal whose rule
stands; SM1410 keeps no staging record for a run that staged no account, which was a
record of nothing; SM1403 and SM1406 were withdrawn before landing (ruling 159), so
nothing of them ships; n776's commits renumber three tests and add one
(t/unit/users/75) where the seed and top-up rules meet, changing no code; SM1415 is
this walk. The other changes of 0.16.8 have their own entries, confirmed by the release
manager on 2026-11-08 (ruling 177): SM1369 X2, X3 and X5's asset part, SM1396 (firing
new-processing-of-restricted-data), SM1395, SM1413, SM1412, SM1354, SM1355 (firing
new-processing-of-restricted-data), SM1356, SM1357, SM1407 and SM1414 (firing
new-external-interface).

what changed
: SM1400, a layout's backup snapshot. `themes-list-all`, the listing the Appearance
  page, MCP `list_themes` and the control API draw installed layouts from, walked
  every directory under `layouts/`, so a `<name>-backup-<stamp>` snapshot that
  `delete_layout` keeps came back as a layout, and a second delete removed it. Every
  snapshot now leaves `themes` and is listed under `backups`, with the path
  `artifact-backups-delete` takes (t/unit/manager/476).
: SM1402, a notify setting for a form that does not exist. `set_form_notify` (MCP)
  and `form-notify-save` (control API) wrote `lazysite/forms/<name>.conf` for any
  name; a name neither registered nor bound on a page is now refused (`not-found`)
  (t/unit/forms/76).
: SM1404, a listing's picker choices. `Manager::Files::action_list` returned the
  permissions editor's address-profile choices on every listing, so MCP `list_files`
  carried an entry named after a rule's address profile; they ride only on the
  manager API's listing for the Files page (`pickers`) and on `acl-get`
  (t/unit/manager/477).
: SM1405, a notice mail's shape. `Notify::_mail_send` handed a notice to the Form
  SMTP extension as a form submission, with Submitted and IP lines; it is sent as a
  composed message (`send_message`, SM1020's path) with no IP line, through the same
  send, transport and hourly bound (t/unit/forms/77).
: SM1409, a layout set without its own theme. `domain-set` of the layout alone, with
  the domain's theme still the other layout's, mirrored that mixed pair into the
  served assets; the set is still accepted, the pair is not mirrored, and the warning
  names what to send (t/unit/manager/481).
: SM1411, the editor's lock. The editor sent `lock` and `renew-lock`, both declared
  mutating, as GETs, which the API refuses, so from 0.7.19 no editor open held its
  lock; both are POSTs, and a lint keeps every manager page's fetch of a mutating
  action a POST (t/unit/manager/480, t/lint/340).

threat delta
: None of ADR 0007's four triggers fired: no new interface (existing actions answer
  less, refuse more or are sent as they were declared), no new sign-in method, no new
  dependency and no new restricted data (SM1405's mail carries less). The questions
  are these.
: SM1400: Tampering, by a destructive action reaching a snapshot as if it were a
  layout. The listing no longer offers it as one; the snapshot is removed only by the
  backups action, which names it as a backup.
: SM1402: Tampering, by a write creating configuration nobody asked for. The refusal
  narrows the action; the capability and the form rules are unchanged.
: SM1404: Information disclosure, narrowed: an MCP or token listing no longer carries
  the site's address-profile names, which only the permissions editor reads.
: SM1405: Information disclosure, narrowed: a notice mail carries no submitter address
  line, and nothing in the message comes from a visitor that the notice did not carry.
: SM1409: Elevation of privilege and Tampering, none: what is mirrored is the pair a
  domain serves, and a mixed pair is mirrored no longer; nothing becomes servable that
  was not.
: SM1411: Tampering, narrowed: the editor's lock, a concurrency aid between people who
  may all write the file, is granted again, and the API's refusal of a mutating action
  sent as GET (the CSRF gate's precondition) is now met by the shipped page, not worked
  around; saves were gated as before throughout.

controls
: SM1400: t/unit/manager/476. SM1402: t/unit/forms/76. SM1404: t/unit/manager/477.
  SM1405: t/unit/forms/77. SM1409: t/unit/manager/481. SM1411: t/unit/manager/480 and
  t/lint/340.

residual risk
: SM1400: snapshots left by earlier releases are listed as backups from 0.16.8 and
  removed only by the operator. SM1402: a conf written for a form that never existed,
  before 0.16.8, stays until removed. SM1411: a lock is advisory; a second writer who
  ignores it still saves, as any writer with the capability could.

verdict
: accepted, confirmed by the release manager on 2026-11-08 (ruling 182). No
  trigger fired; recorded because SM1400 changes what a destructive action is offered
  and SM1411 restores a lock the shipped editor had stopped taking. 0.16.8 is edge and
  not security-critical (ruling 182): no change in it fixes a
  vulnerability (OBLIGATIONS.md, the vulnerability-handling row).

### 2026-11-08 - SM1369 X4 (0.16.9, PENDING): a sign-in method changed - the Odoo site sign-in is an identity provider an extension declares

Assessment drafted by the developer agent (n781); confirmed by the release manager on
2026-11-10 (ruling 225). Ruling 55; the design is the extension-hooks proposal, H-1 (G-1, G-2, G-3,
G-9; risk R-1, "X4 ships alone with a sabotage test per guarantee"); rulings 178, 181,
184 and 186. ADR 0007's sign-in-method trigger fires.

what changed
: H-1. An enabled extension's `owns.hooks.identity_provider` declares an identity
  provider: `on`, `still_valid` and `groups` (required), `login_option` and `banner`
  (functions in its payload lib, called through boundary 15's loader), `renew` (a same-site
  path with a query), `signin_page` (a page name that is not one of the engine's) and
  `grants` (0 or 1). The provider's id is the extension's id. The SM1160 session is
  generalised in place: the same cookie, the same registry, the same revocation, the same
  CSRF key. `mint_provider_session` and `renew_provider_session` replace the Odoo-named
  functions; the record now names its `provider`, and a record written before (the
  provider's id as a flag, `odoo => 1`) is read as that provider's. The verifier
  dispatches on the cookie's `<id>=` prefix to the provider the index names, asks its
  `on`, refuses on an unsecured site, checks revocation and the record, asks
  `still_valid` (stale: refused with the provider's `renew` path), and asks `groups`.
: Odoo is the first provider (`Lazysite::Odoo::SiteSignin::provider_*`): `on` is
  `odoo_site_signin`, `still_valid` is `odoo_identity_ttl`, `groups` the current map,
  `/odoo-signin` its sign-in page, its /login option "Sign in with <name>", its banner
  the existing one. It does not declare `grants`.
: The processor serves a provider's sign-in page as a system page while `on` says so,
  exempts it from maintenance, and gives the layouts `signin_banner` and
  `login_options`; /login renders the options. Core names no extension in the session
  verifier, the auth wrapper's actor rule, the identity reader, the maintenance rule,
  the render path or /login (lint 321: 24 files to 18).
: Ruling 178: the Odoo delivery handler type's `cap` is `manage_odoo` (was
  `manage_connectors`, C-14). A handler type may name its own extension's capability.

threat delta
: The sign-in-method trigger fires: who may cause a session to be minted is now any
  enabled extension that declares a provider, where it was one named code path (R-1).
  Spoofing: an extension minting a session under another provider's id or a local
  name; a session outliving its provider. Elevation of privilege: a provider handing a
  group that carries a capability (G-3), and ruling 186's widening, a provider that
  declares its groups grant. Denial of service and failure: a provider function that
  dies, hangs or answers something else. Tampering: a provider writing or reading the
  key or the registry itself. The other three triggers do not fire: no new external
  interface (the endpoints, pages and actions are the ones that were; the loader is
  boundary 15's), no new dependency, no new processing of restricted data (the record
  holds what SM1160's held).

controls
: Only core signs (G-2): the provider has no key and no way to the registry but
  `mint_provider_session` and `renew_provider_session`; the cookie is HMAC-signed by
  core with the site key, a cookie signed with any other key is `signature`. A cookie's
  `<id>=` prefix cannot be a local name ('=' and ':' are not in one), and its provider is
  read from the index, never from the cookie; a record names its provider, and a record
  of another provider over the same sid is no session. Off means off (G-1): the
  extension must be enabled and indexed at the mint and at every verification
  (`Hooks::identity_provider` reads lazysite.conf again) and the provider's `on` must
  say yes; an index left behind for an extension the conf no longer lists verifies
  nothing. No external identity gets a capability (G-3): every group a provider's
  `groups` answers is checked by core (`Auth::Settings::group_carries_capability`,
  nested groups and declared capabilities included) and one that carries any
  capability is dropped with a WARN naming it; an unsecured site refuses every provider
  session. Fails closed (G-9): a function that cannot be loaded, dies or answers outside
  its contract is `<id>-failed`, no session; stale holds no groups. Ruling 186's
  allowance is a declaration (`grants => 1`), which only OIDC (SM1351, the next wave) is
  to make; every sign-in and renewal through such a provider writes an audit row
  (`login-grant`, `renew-grant`) naming the groups it granted. The provider's sign-in
  page is the provider's while `on`, and a page name of the engine's own is refused; one
  page has one provider. t/unit/extensions/80 (a fixture provider) holds each guarantee
  and was sabotaged per guarantee: the enabled check (G-1), the capability filter (G-3),
  the failed `on` (G-9), the record's provider, the pre-X4 record, the grant audit, the
  sign-in page's `on`, and the maintenance exemption - each fails it (and t/tools/335,
  t/unit/processor/171 where they reach). t/tools/335: a person signed in as 0.16.8 did,
  byte for byte, stays signed in across the real upgrade, with /odoo-signin and the /login
  option served by the installed code. Ruling 178: t/unit/odoo/140 (the upgrade's
  top-up keeps a manage_connectors group's reach; a declined manage_odoo stays declined). Ruling 192:
  the six handler and schedule actions open, on every door, for a capability a declared
  handler type names (the gate row, the cookie gate, the MCP twins and the capability's
  unlocks, from the index's `declared` view, put back by the unmirror); the type's
  capability still decides each handler, and a caller let in by such a capability alone
  is listed only its types' handlers and schedule entries. t/integration/378: manage_odoo
  alone manages an Odoo binding and its schedule and is refused a core destination's
  handler past the door; sabotaged (the widening, the schedule list's narrowing).

residual risk
: A provider is the extension's own code under boundary 15's contract-not-sandbox: in
  process it could read the key file as the site user. What core guarantees is the path
  - nothing signs but core, and a disabled or failing provider signs nobody in - not
  that an installed extension is honest; trust stays what is installed (ADR 0009). A
  declared `grants` provider can grant any group, operators included (ruling 186); its
  audit rows are the record, and the widening is recorded here for OIDC's own entry to
  assess. A site that had `odoo_site_signin: on` with the Odoo extension off had working
  sessions and now has none (off means off; UPGRADE.md), an unsecured site refuses every
  provider's session, and a downgrade to 0.16.8 signs out sessions minted after the
  upgrade (the record drops `odoo => 1`): all three accepted as built (ruling 193). The
  handler door's widening (ruling 192) lets an extension's own capability open the six
  handler and schedule actions; what such a holder may then do is decided by each
  handler's type, as for a core destination capability, and it sees no other type's
  handlers or schedule entries.

verdict
: accepted, contained, confirmed by the release manager on 2026-11-10 (ruling 225). The
  trigger fires and is contained: the sign-in path is SM1160's, generalised, with the
  guarantees core held for Odoo now held for any provider, each sabotaged; no capability
  reaches a provider session unless a provider declares `grants`, which only the OIDC
  extension does in this release (SM1351, the entry that follows). No ahead-of-schedule
  third-party engagement beyond the one ADR 0007 already requires; the OIDC entry
  (SM1351) is where ruling 186's widening is first used.

### 2026-11-08 - SM1369 X5, H-4 and H-5 (0.16.9, PENDING): an extension endpoint's request kit, and its declared services and warm endpoint

Assessment drafted by the developer agent (n782); confirmed by the release manager on
2026-11-10 (ruling 225). Ruling 55; the design is the extension-hooks proposal's H-4 and H-5, G-4, and the 0.16.9
simplicity notes (rulings 181, 184).

what changed
: H-4: `Lazysite::Endpoint`, the request kit an extension's endpoint uses. It caps a body
  before reading it (`read_body`), parses a multipart one (moved from the Odoo upload
  module), holds the visitor key, cookie and token (moved from `Lazysite::Odoo::Visitor`,
  per extension: `lzs_<id>_visitor`, `lazysite/<id>/visitor.secret`, the names and
  signatures Odoo's always had) and checks a POST (`post_guard`) for the session's CSRF
  token of the verified account or the visitor token bound to the visitor cookie, before
  the extension's code runs (G-4). `hooks.endpoints` goes live; the Odoo page endpoint
  declares itself and uses the kit at its unchanged `lazysite-odoo.pl` location.
: H-5: `hooks.services` goes live. The supervisor lists, gates (`wanted`), starts (`run`),
  stops and reports a service an enabled extension declares, reaching each function
  through `Hooks::call_hook`; Odoo's oomd and its endpoint's warm-fork parent are
  declared, their code unchanged. An endpoint declares `warm` and a `preload` list: the
  front door hands a declared warm endpoint to its parent by reading the index, the
  parent's socket is named for its endpoint (`odoo-endpoint.sock` unchanged), and the
  parent compiles the declared list, handed to it as arguments.

threat delta
: ADR 0007's new-external-interface trigger is assessed and does not fire: no route,
  socket, port or wire format is added or changed (the endpoint's location and the
  socket path are what they were; the split templates and vhosts are untouched). The
  in-process interface through which an extension's code runs in a core process is
  X1's, already assessed; H-5 gives it a new caller, the supervisor. No sign-in method,
  no dependency, no restricted data. The questions:
: Spoofing and Tampering (CSRF) at an extension endpoint: an extension that wrote its
  own body read or token check could get either wrong. The kit is the one place both
  are done; t/lint/351 refuses a declared endpoint that reads STDIN itself, makes an HMAC
  or calls the session verifier itself, or runs anything of its payload between a body
  read and the kit's guard.
: Denial of service by a body: a body over the endpoint's cap is refused before a byte
  is read, by the kit, whatever the endpoint decided its cap to be.
: Elevation of privilege by a declared service or preload list: a service runs code the
  site did not mean to run, or the warm parent compiles something that holds state into
  every child.

controls
: `post_guard` runs on every JSON and multipart POST of the Odoo endpoint right after the
  body is read, before the engine loads; the endpoint's own, stricter per-binding check
  (`_csrf_ok`, now through the kit's functions) still runs after it. The visitor cookie is
  HttpOnly and SameSite=Strict, its token an HMAC under the extension's own secret,
  compared in constant time; another extension's secret is its own, so one extension's
  visitor token is not another's (t/unit/extensions/90). A service's functions are the
  extension's own, in its payload lib, found nowhere else on `@INC`, run only while the
  extension and what it requires are on at the call (C-3, G-1); a gate that cannot be
  asked or dies is "not wanted" (G-9); a service may not take the scheduler's name and a
  name has one owner (t/unit/daemon/28). The warm parent requires a declared name only
  when it is a module name; t/lint/272 holds the declared list to module names, none of
  them lazysite's (lazysite's own code reaches the parent only through the endpoint's
  `use` lines, which that lint classifies); t/integration/325 still reads the parent's
  memory after signed-in requests.

residual risk
: A POST to the Odoo endpoint that carries no token at all is now refused 403 `csrf`
  whole, before anything runs - a session binding with no Odoo session answered 401, and
  a batch answered per call. The browser helper always sends a token, and fetches fresh
  ones once on a `csrf` refusal; a hand-written client that sent none sees 403 where it
  saw 401. The data extension's endpoint (`lazysite-data.pl`) is not yet declared in
  `hooks.endpoints` and keeps its own checks. A shipped extension is trusted code (the
  proposal's "What the model does not claim"): the kit makes the right path the only
  one a lint accepts; it is not a sandbox.

verdict
: accepted, confirmed by the release manager on 2026-11-10 (ruling 225): no trigger
  fires; recorded because the CSRF and body checks of an extension's endpoint move into
  core and the supervisor now runs services an extension declares.

### 2026-11-08 - SM1369 X6, H-6, H-8 and H-11 (0.16.9, PENDING): an extension's checks, its manager pages, and one secrets store

Assessment drafted by the developer agent (n782); confirmed by the release manager on
2026-11-10 (ruling 225). Ruling 55, ruling 188 (panels are pages); the design is the extension-hooks proposal's
H-6, H-8 and H-11, G-7, and the 0.16.9 simplicity notes.

what changed
: H-6: `lazysite check` calls the checks an enabled extension declares and prints their
  findings with its own `report()`; Odoo's five checks move into the extension.
: H-8: `hooks.panels` - a manager page in the extension's payload (`manager/<name>.md`),
  served by the processor at `/manager/<id>-<name>` to a manager who holds the
  capability it declares (one of the extension's own), and linked from its card on the
  extension-config page for a caller who holds it (ruling 194: filtered at render from
  whoami; the cached listing knows no caller). Odoo's Unknown Odoo writes panel becomes its page,
  `/manager/odoo-unknown-writes`, under `settle_odoo_writes`.
: H-11: `Lazysite::Secrets`, the one secrets store: one secret per file,
  `lazysite/<owner>/keys/<name>.key`, for the connectors and for each extension by its
  id. The Odoo keys are read where they were; a connector's secret moves from
  `connectors/secrets.json` into the store on its next set, and is read from the map
  until then.

threat delta
: ADR 0007's new-external-interface trigger is assessed for H-8: a new path under
  `/manager/` serves a page an extension ships. It is judged not to fire as a new
  interface - it is a manager page behind the existing manager gate (`ui`, the
  manager-address rule, the sign-in redirect), with an added capability gate, and the
  page reaches the API only through actions the API already gates - but it is the
  release manager's to confirm. No sign-in method, no dependency. H-11 moves where
  credentials are kept; it is not new restricted data, and is assessed here as
  Information disclosure. The questions:
: Information disclosure: a secret readable by group or other, or listed; a secret
  that cannot be read reported as absent and re-entered over (SM768); an extension
  reading another's secret.
: Elevation of privilege: an extension page drawn for a manager who does not hold its
  capability, or served from outside the payload, or while the extension is off.
: Repudiation and Denial of service by a check: an extension's check that dies ends the
  run, or invents a level the summary does not count.

controls
: A secret is written under a 077 umask to a temporary file and renamed, 0600 with its
  group following the directory, in a 0700 directory; nothing in the store lists; has()
  is undef for a secret that is there and cannot be opened, and a put over it is
  refused; the owner and the name are ids, never paths; an extension passes its own id
  (t/unit/manager/502). The connectors' listing names the store it could not read and
  set, delete and call refuse past it, as before (t/unit/manager/159). An extension's
  page is served only from the payload the index names, re-checked as a regular file and
  allowed by its real path, only while the extension is on (the conf read again), only
  inside the manager gate, and only to a holder of its declared capability, which the
  index build requires to be the extension's own (t/unit/extensions/92). A check runs
  only for an extension the conf has on; one that dies is a WARN naming it; a finding of
  another level is a WARN, never printed as a finding (t/tools/351).

residual risk
: Until a connector's secret is next set, its value stays in the older map as well as
  being read from there; the map keeps the 0600 it always had. An extension's page is
  ordinary manager-page markup run in the manager's frame: what its script can do is what
  the signed-in manager's API calls can do, gated by the API's rows. With the Odoo
  extension off, its checks no longer run (two of them ran on any site that held Odoo's
  files); `lazysite check` says "installed, off" instead. A shipped extension is trusted
  code; G-7's "an extension reads only its own secrets" is a contract of its code, not a
  sandbox.

verdict
: accepted, confirmed by the release manager on 2026-11-10 (ruling 225): H-8's new
  manager path is assessed under new-external-interface and confirmed within the existing
  manager surface (the `/manager/` path is that surface); no other trigger fires;
  recorded because credentials move to one store and the manager serves pages an
  extension ships.

### 2026-11-08 - SM1364 (0.16.9, PENDING): a table reads its rows from another system's API

Assessment drafted by the developer agent (n783); the trigger ruled by the release
manager (ruling 190); confirmed by the release manager on 2026-11-10 (ruling 225).

what changed
: A data table's descriptor may name a `source:` - a GET connector, the schedule entry
  that refreshes it, where the list is in the answer and a map from each item's fields to
  its columns (`Descriptor::_check_source`). A connector's answer is written into the rows
  of every table whose `source.connector` names it (ruling 191: one link;
  `Connectors::sourced_by`) (`Connectors::_keep_answer` ->
  `Tables::refresh_from_answer` -> `import_rows`) instead of appending a call row. A new
  action and tool, `data-table-refresh` / `refresh_data_table` (`manage_data`), make the
  entry's call on demand, as the caller. Mapped columns are refused at every write door
  (`Tables::_sourced_refusal`, from `_write_prep` and `import_rows`). The schedule's run
  record gains `last_ok`, which `data-table` reads to say how old the rows are.

threat delta
: ADR 0007's new-processing-of-restricted-data trigger fires (ruling 190, as ruling
  177, which names it new processing of personal data): a remote system's values, a
  person's data among them (a booking's guest), now become column values a page can
  render, where before they sat whole in one `answer` text column, and a refresh removes
  rows the source stops sending. It is contained by the connector's callers (who may
  cause the call), the table's read rules (`public`, `where`, its access rule - who may
  read the rows) and the read-only mapping (no local door can write a source column).
  The other three triggers do not fire. new-external-interface does not fire: the
  outbound call is the existing connector egress (its URL, secret, modes, callers, rate cap, no redirects, the 64 KB answer cap
  and the call record, all unchanged), and the refresh action is a new action on the
  existing doors under existing authentication and `manage_data`. new-authentication-
  method and new-dependency-with-authentication-logic do not fire (no sign-in change; no
  new module).
: Tampering: a remote can only write the mapped columns of the one table that names its
  connector as source; `_keep_answer` refuses an answer from any other connector. Values
  go through `import_rows`' coercion (each column's type, required, unique, a schedule
  table's row check) and the store's bound statements; a structure in a mapped field is
  refused, never stringified. The answer is decoded JSON only; text refuses the refresh.
: Information disclosure: a sourced table is read as any table is - its `public`,
  `where`, access rule and the template escaping apply to source values as to any other.
  An operator who marks a sourced table `public: true` publishes what the source sends.
: Elevation: the on-demand refresh is gated by `manage_data` and the table's own write
  rule, and the call by the connector (mode `authenticated`: its callers groups or
  `manage_connectors`), so a `manage_data` holder outside the callers cannot cause the
  call (tested). Mapped columns cannot be written locally by any door (tested on the
  manager, the control API, MCP and a CSV import), so a local writer cannot forge a value
  that reads as the source's.
: Denial of service: an answer is capped at 64 KB, so a refresh is bounded; it is all or
  nothing in one transaction, so a bad answer leaves the last good rows.

controls
: t/unit/data/110 (a refresh against a 127.0.0.1 fixture fills the table; a second keeps
  unmapped columns; the remote down and an unmappable answer leave the last good rows and
  are recorded; the age counts from the last good refresh; the on-demand refresh, and its
  refusal outside the connector's callers; the descriptor's refusals), t/unit/manager/512
  (mapped columns refused on the manager, the control API, MCP and a CSV import, naming
  the source; unmapped columns written on each; both refresh doors).

residual risk
: A refresh removes the rows its source stops sending (ruling 189): each removal is a
  recorded delete in the row history, undoable, and only a non-empty, well-formed list
  removes anything, so an empty or failed answer cannot empty a table. A source that
  wrongly omits a row removes it until it sends it again. The run record's two writers
  (the daemon, an on-demand refresh) share one lock file (ruling 191) and the daemon
  merges only its own entries; a writer that cannot open the lock writes without it and
  logs that it did. The manager's data page gains Refresh now (`data-table-refresh`,
  CSRF-gated like every POST there). The connector's secret store is
  unchanged by this work; if it changes, the refresh reaches it only through
  `Connectors::call`.

verdict
: accepted, ruled by the release manager (ruling 190): ADR 0007's
  new-processing-of-restricted-data trigger fires and is contained by the connector's
  callers, the table's read rules and the read-only mapping, so the ADR 0007 waiver
  stands. The other three triggers do not fire. Drafted by the developer agent (n783);
  stays as ruling 190 has it, confirmed by the release manager on 2026-11-10 (ruling 225).

### 2026-11-09 - SM1351 (0.16.9, PENDING): a new sign-in method - an outside OpenID Connect provider, whose groups may grant

Assessment drafted by the developer agent (n792); confirmed by the release manager on
2026-11-10 (ruling 225). Rulings 185, 186 and 206; built on H-1 (SM1369 X4, n781). ADR 0007's
sign-in-method trigger fires, with ruling 186's widening exercised for the first time.
Its new-external-interface trigger fires too: a new endpoint, and outbound calls to the
providers the operator configures.

what changed
: A new extension, `oidc` (off until enabled), and its endpoint
  `/cgi-bin/lazysite-oidc.pl` (GETs only; H-4's kit refuses any body and any POST before
  the extension's code). A person is signed in through any of the providers
  `lazysite/oidc.conf` names, by the authorisation code flow with PKCE (S256); the
  identity is `oidc-<name>:<sub>`. H-1 gains `instances`: one extension is several
  providers, each its own session prefix, record, why codes and audit rows. The client
  secret is in the one secrets store (H-11), set on the settings form (ruling 214) or
  from the command line. Discovery is
  fetched on save and by Refresh, and cached.

threat delta
: Spoofing: a forged or replayed answer from the provider (login CSRF, a code injected
  from another browser, an ID token for another client or issuer, a replayed or stale
  token); a provider named inside another's family. Elevation of privilege: ruling 186
  lets a provider group map to a capability group, operators included, so whoever
  controls that group's membership at the provider can make a manager here. Information
  disclosure: the client secret, and the PKCE verifier and nonce kept between the start
  and the answer. Tampering: a discovery document or token endpoint redirecting the
  call. Denial of service: an issuer that hangs or answers a large body; a broken
  provider taking the others down.

controls
: The state is 256 random bits in an HttpOnly, SameSite=Lax cookie scoped to the
  endpoint; the answer must carry the same state (constant-time compare) and name a
  record made here, which is single use and expires in ten minutes, so an answer
  started in another browser is refused. Ruling 185: the code is exchanged at the
  token endpoint over TLS with client authentication and the PKCE verifier; the ID
  token in that answer must name the configured issuer, this client (aud, and azp with
  several audiences) and the nonce sent, and must not have expired (60 s skew); its
  signature is not checked (OIDC Core 3.1.3.7). Userinfo is read only for claims the
  token lacks, and its sub must be the token's. Every call is https:// (http:// only to
  this host, the connectors' rule), follows no redirect, is capped at 256 KB and times
  out at 10 s; discovery must name the configured issuer exactly and offer S256. The
  secret is never in the config and never shown: the settings form's secret field (the
  `records` type, ruling 214) writes it only into the secrets store under the
  extension's id, the reader answers only whether it is set, a blank keeps it and a
  removed provider takes it with it (t/unit/manager/582); the command line sets it for a
  repair; the
  verifier and nonce sit in a 0660 record under lazysite/oidc/pending/, deleted on use.
  Core keeps the session (H-1: only core signs; off means off at every request; an
  unsecured site refuses it). Ruling 186: `grants => 1`, so groups that carry
  capabilities are kept, and every sign-in writes core's `login-grant` audit row with
  the provider, the subject and the groups granted; a person in no mapped group is
  refused and no account is made; the record's groups are re-read against the current
  map at every request. Ruling 206: a provider whose config, secret or discovery is
  broken is refused and its sessions end, the others untouched; the log and
  `lazysite check` name the fault and the remedy; an unreadable oidc.conf refuses all.
  Core refuses another extension's provider inside an instances provider's family.
  t/unit/extensions/170 against a 127.0.0.1 fixture issuer, sabotaged by hand: the iss,
  aud, nonce and expiry checks, the state cookie compare, the no-group refusal, the
  secret check, `grants`, the `instances` resolution, the mint's provider id, the
  /login list and the family clash each fail it. Ruling 214 (Q128), the same test: the
  Sessions page's mark makes the session stale, a protected page sends it to the renew
  path with `next`, the same person renews the same session with the groups read afresh,
  another person gets a session of their own, and a local session is signed out;
  sabotaged (the mark ignored, the mark kept on renewal, always revoking, no audit act,
  no renewal sid, renewal for anyone).

residual risk
: Ruling 186's widening: a provider group mapped to operators makes the provider's
  administrators managers of this site; the audit rows are the record, and the docs say
  to map such a group only from a provider whose membership the site controls. Ruling
  214 (Q129): a map entry whose target carries capabilities is saved only by the
  operator; a manage_config holder maps to plain groups and keeps a capability mapping
  already there, and adding one is refused `forbidden`, naming why (t/unit/manager/582).
  A token is never the operator (SM991), so such a mapping is made in the manager, and
  the settings have no MCP door. The sysadmin can still write lazysite/oidc.conf. Membership is read at sign-in only: someone removed
  from a group at the provider keeps it until their session ends (session_lifetime) or
  is revoked, or until it is marked "require sign-in again" on the Sessions page (ruling
  214: stale until the provider is asked again, the same session then renewed only for
  the same subject, with its groups read afresh; no token is stored; audited
  `session-reauth`); removing the map entry takes it away at the next request. The ID token's
  signature is not checked (ruling 185), so the trust rests on TLS to the token
  endpoint; plain http:// is accepted only to this host. TLS is verified against the
  system's certificate store, or the provider's own `<name>.ca_file` (ruling 213); a
  bundle that is named and cannot be read refuses that provider, never falls back. A
  start is a sign-in attempt for the sign-in limiter (ruling 213: its switch, five per
  address in five minutes), counted before anything is written, so unsigned GETs
  cannot fill the pending store while the limiter is on; with it switched off, records
  older than ten minutes are swept at each start.

verdict
: accepted, contained, confirmed by the release manager on 2026-11-10 (ruling 225). The
  sign-in-method and new-external-interface triggers fire and are contained: the session
  is core's H-1 session, the answer is bound to the browser and to this client, and the
  widening is a declaration that is audited at every sign-in. No early third-party
  review: the OIDC grant mapping (ruling 186's first use) is named in the scope of the
  engagement ADR 0007 already requires (docs/compliance/OBLIGATIONS.md, the first
  third-party penetration test).

### 2026-11-09 - SM297 (0.16.9, PENDING): identity is a value - the data endpoint stops writing its own trust headers

Assessment drafted by the developer agent (n793); confirmed by the release manager on
2026-11-10 (ruling 225). The filing is SM297; the brief converts one surface at a time, on X4
(SM1369). Ruling 206 (a fault refuses). The trust boundary changes (boundary 2).

what changed
: One accessor. `Lazysite::Auth::Identity::request_identity` answers a value held in
  `$Lazysite::Auth::Identity::HELD` (set with `local`, so it ends with its scope) to any
  caller that names no `identity` of its own, and reads nothing from `%ENV` while it
  is held. `request_session`, which decides the value, says `identity => undef` and so
  reads the request. The processor's own reader is unchanged (it names
  `$REQUEST_IDENT`).
: One surface converted. `lazysite-data.pl` verified its caller and then deleted every
  `X-Remote-*`, wrote the verified user and groups back under the fixed names, set the
  wrapper's sentinel `LAZYSITE_AUTH_TRUSTED`, and let every reader it called (its own,
  the ACL's operator check, the capability gates) read them out of its environment. It
  now holds the value (an anonymous value for nobody) and writes nothing; its readers
  are answered the value.
: Ruling 206: a session whose store cannot be read (`cannot-tell`) is refused by the
  endpoint with a 503 naming the store, and the auth line names it in the log; it was
  served as anonymous.

threat delta
: No ADR 0007 trigger fires: no new interface, method, dependency or data. Spoofing is
  the question, and it narrows: an identity in the endpoint's environment - sent by the
  client, passed by the web server as a parameter, or written by anything in the process
  after the identity was decided - was believed by the endpoint's readers because the
  endpoint itself set the sentinel; with a value held it has no effect. The new
  element is the held value: a reader in the same process that does not name an
  identity is answered it, so a value left held past its request would answer the next.

controls
: The hold is `local`, so it ends with the endpoint's `main()` (and a die), and a CGI
  is one request per process. A caller naming its own identity is answered that, and
  the deciding function never reads a held value. t/unit/auth/177 pins the accessor
  (forged fixed names, sentinel and configured proxy names have no effect while a value
  is held; the hold ends with its scope; the CGI path reads as before). t/integration/478
  runs the endpoint: an identity forged in the request, and one written into `%ENV`
  mid-request, have no effect on a member or on nobody; a sabotaged copy with the hold
  removed is fooled by the same write (the bypass is caught); a store that cannot be
  read is a 503 naming it. t/lint/268 no longer allows the data endpoint to name a
  fixed header and t/lint/38 asserts it reads none, so a return to the old channel fails
  both. t/integration/290 (the wrapper and the endpoint decide one identity, against the
  recorded base) passes with the endpoint's identity read where its readers read it.
  Each fails with its change reverted.

residual risk
: The manager API in the pool is not converted: its relay still forks, clears and writes
  the wrapper's contract from the value (SM1181 S4) and execs the API, because the API
  is a top-level script that answers by `exit` in eighteen places and keeps its
  crash-audit row and registry rebuild in END blocks, so it cannot be called in a
  long-lived worker as it stands. Its readers of the session id (`LAZYSITE_AUTH_SID`
  in Account, Sessions, Users) stay on the contract with it; ruling 217 moves its
  conversion to 0.17.0 as its own change. The CGI wrapper and its contract are
  unchanged by design. The Odoo endpoint and the form handler already verify their own
  caller as a value and write nothing.
: Ruling 217 (pages refuse too): a request carrying a session cookie whose session
  store cannot be read is refused 503 by the auth wrapper before it execs (CGI) and by
  the pool's front door in the worker, from request_session's fault value
  (`cannot-tell`, with the store); the log line names the store and the repair. At the
  restack (rulings 216, 217; n795) the response became the engine's one refusal for a
  store it cannot tell, the same words as n789's gate and n790's manager door, and it
  names no file to the visitor (SM494); t/integration/498 holds every path to it.
  No cookie, an expired cookie or a removed account stay an ordinary signed-out
  visitor. t/integration/479 holds both paths and the controls; each fails with its
  change reverted, and a widening to every signed-out request fails the controls.

verdict
: accepted, confirmed by the release manager on 2026-11-10 (ruling 225). No trigger
  fires; the change removes a channel and adds a held value whose scope is the request.
  No ahead-of-schedule third-party engagement proposed.

### 2026-11-08 - SM1352, SM1363 (0.16.9, PENDING): CryptX, one Recommends for passkeys and web push

Assessment drafted by the developer agent (n784); confirmed by the release manager on
2026-11-10 (ruling 225).

what changed
: CryptX (Debian `libcryptx-perl`) joins the deb's Recommends (ruling 187). It is
  lazy-required only by passkeys (SM1352: verifying an authenticator's ECDSA P-256, RSA
  or Ed25519 signature, and importing the public key the browser hands over) and by web
  push (SM1363: signing the VAPID token with the site's own P-256 key). The one
  question "does it load" is asked in `Lazysite::Crypto::cryptx_missing`; without it the
  two features say they need it - on the account and sign-in pages, in the API answer
  and in `lazysite check` (a WARN when the site uses either, an OK line otherwise) - and
  nothing else changes. Declared in `dist/config/sbom-deps.json` (`Crypt::PK::ECC`,
  `Crypt::PK::RSA`, `Crypt::PK::Ed25519`).

threat delta
: ADR 0007's new-dependency-with-authentication-logic trigger fires: a passkey sign-in
  is decided by a signature CryptX verifies, so a flaw in its verification (accepting a
  forged ECDSA signature, a malformed key, a wrong curve) would be a sign-in bypass. Web
  push's use is signing only, of a token that authorises nothing on this site. The
  other three triggers are assessed in the SM1352 and SM1363 entries.

controls
: CryptX is the distribution's package (Debian security support), wraps LibTomCrypt,
  and is not reached unless a passkey is used or a notice is pushed. The engine never
  hands it a signature format it chose: an ES256 key must import as `secp256r1`, the
  algorithm is the one stored at enrolment (-7, -257 or -8) and never the one a sign-in
  names, the signed bytes are built by the engine (authenticator data then the SHA-256
  of the client data), and verification is the only call made on a sign-in. Missing,
  it refuses rather than degrades: no passkey is verified by anything else.
  t/unit/tools/118 (the check), and the SM1352 tests, which sign fixture keys made with
  CryptX in the test and are refused a wrong signature.

residual risk
: A vulnerability in CryptX's verification is the distribution's to fix, and reaches a
  site through the host's package updates, not lazysite's release. A host without the
  package simply has neither feature.

verdict
: accepted, contained, confirmed by the release manager on 2026-11-10 (ruling 225): the
  new-dependency-with-authentication-logic trigger fires; one dependency for two
  features, loaded only by them, and refusing when absent. No ahead-of-schedule
  third-party engagement beyond the one ADR 0007 already requires.

### 2026-11-08 - SM1352 (0.16.9, PENDING): passkeys

Assessment drafted by the developer agent (n784); confirmed by the release manager on
2026-11-10 (ruling 225).

what changed
: A second interactive sign-in method beside the password: a passkey (WebAuthn). The
  auth wrapper gains `?action=passkey-challenge` (a fresh challenge, JSON) and
  `?action=passkey-login` (the signed answer, a form POST that ends in the password's
  own session and landing); `?action=claim` accepts a passkey in place of a password,
  so the first one is enrolled through the existing emailed one-time link. The control
  API gains four `self`, cookie-only actions (`me-passkeys`, `me-passkey-begin`,
  `me-passkey-add`, `me-passkey-remove`), and the users tool `passkey-add`,
  `passkey-remove`, `passkey-used` and the operator's `passkey-wipe` (through the
  `users` action, `manage_users`, not delegable). A group key, `passkey_only`, refuses
  its members' passwords in the password branch of sign-in. Public keys only are stored,
  in the account's record; challenges are one file each under
  `lazysite/auth/passkey-challenges/`. Built as ruled (ruling 187): attestation `none`,
  the key from `getPublicKey()` (SPKI DER), no CBOR; an ordinary local session.

threat delta
: ADR 0007's new-authentication-method trigger fires, and new-external-interface (two
  unauthenticated wrapper actions, four account actions). New-dependency is the CryptX
  entry. No restricted data is processed: a public key, a counter and a label. The
  questions:
  - Spoofing: could a signature the site did not ask for, one made for another site, a
    replay of a captured answer, or a cloned authenticator sign someone in? Could a
    passkey be planted in someone else's account?
  - Elevation of privilege: could a passkey sign-in skip a gate a password sign-in
    passes (disabled, expired, `ui` off, address limits, the rate limiter)?
  - Tampering: could a manager add a passkey to another person's account, as SM1042
    stopped them enrolling two-factor?
  - Denial of service: could an anonymous caller fill the disk with challenges?
  - Repudiation: is every sign-in, enrolment and wipe attributable?

controls
: A challenge is 32 random bytes, issued for one purpose (signin, enrol or claim; enrol
  and claim bound to one account), answerable for five minutes, and spent by the first
  answer that names it (a rename, so of two answers only one can have it). The client
  data's origin must be this request's own host over https, and the authenticator
  data's RP ID hash must be that host's; the user-present flag and the user-verified
  flag are both required (ruling 198: a passkey counts as two factors, so an
  authenticator without user verification is refused at enrolment, saying why); the
  signature is verified with the key and the algorithm stored at enrolment, over the
  bytes the engine builds; a counter that does not move forward is refused. At most
  1000 challenges wait at once; expired ones are removed as new ones are issued.
: A passkey sign-in passes the address scope, the shared rate limiter and every account
  gate of the password sign-in, in the same order, and mints the same session through
  the same code (`_land_signed_in`); only the TOTP step is skipped, a passkey being a
  second factor. A failure sleeps as a wrong password does and is audited with its
  reason.
: A passkey is added only by the account it signs in: through its own session
  (re-authenticated with the current password when it has one) or its own setup link.
  The manager API refuses `passkey-add`, `-remove` and `-used`; the users tool refuses
  an actor that is not the account; the operator may only wipe them all, which also
  ends the account's sessions and is audited. An account enrolled through a link has a
  locked credential marker, never an empty one, so the localhost no-password door does
  not open for it.
: `passkey_only` is checked after the password matched (it tells a guesser nothing),
  and a group store that cannot be read refuses every password sign-in, the
  operator's included (cannot tell, SM1024; ruling 206 withdrew ruling 197's
  operator exception): the log line and `lazysite check` name the file and its
  remedy, and the sysadmin repairs it from the command line.
: t/unit/auth/107 (ES256, RS256 and Ed25519 fixture keys made with CryptX in the test;
  a wrong signature, a replayed challenge, a wrong origin, another RP ID, a made-up
  challenge and a stale counter are refused), t/unit/auth/108 (passkey only),
  t/unit/auth/109 (the setup link), t/unit/account/36 (the account's own passkeys, the
  manager's refusals, the wipe), each sabotaged one control at a time.

residual risk
: An account that signs in by passkey only adds another only after a fresh assertion
  by a passkey it holds, answering a challenge issued to it (ruling 199); a stolen
  session alone cannot plant one. The
  authenticator's make is not checked (attestation `none`), so a software
  authenticator is as good as a phone's. The challenge directory is per site, so a
  flood of anonymous challenge requests can hold the 1000 slots for five minutes and
  delay passkey sign-ins (passwords are unaffected). User verification is the
  authenticator's own claim (its flag), as WebAuthn defines it.

verdict
: accepted, contained, confirmed by the release manager on 2026-11-10 (ruling 225). The
  method reuses the password sign-in's gates and session, adds no secret to the store,
  and its enrolment is the account's alone. No early third-party review: the passkey
  paths (the two unauthenticated wrapper actions, the account's enrolment and the
  `passkey_only` check) are named in the scope of the engagement ADR 0007 already
  requires (docs/compliance/OBLIGATIONS.md, the first third-party penetration test).

### 2026-11-08 - SM1363 (0.16.9, PENDING): notices by web push and by webhook

Assessment drafted by the developer agent (n784); confirmed by the release manager on
2026-11-10 (ruling 225).

what changed
: Two new routes in Notify's existing route table, `webpush` and `webhook`, for a notice
  addressed to one account whose record chooses them (`notify_routes`, beside
  `notify_email`). Web push (`Lazysite::WebPush`) sends an empty POST, signed with the
  site's own VAPID key (`lazysite/auth/webpush-vapid.pem`, P-256, made on first use,
  0660), to each push endpoint the account's browsers handed over; the endpoints are kept
  in the account's record. The webhook route calls the named connector
  `webhook.connector`, in scheduled mode (ruling 188: SMS goes this way, to the
  operator's gateway). Three `self`, cookie-only account actions (`me-push`,
  `me-push-subscribe`, `me-push-unsubscribe`) and the users tool's `push-subscribe` and
  `push-unsubscribe`; `notify_routes` is a `settings-set` key, not a self-service one.
  The app's worker gains `push` and `notificationclick` handlers. `mail.per_hour` now
  bounds every route.

threat delta
: ADR 0007's new-external-interface trigger fires: an outbound interface to an address
  a browser chose (the push endpoint), and three account actions. The webhook adds no
  interface: it is a connector call, the existing outbound path. New-dependency is the
  CryptX entry. No sign-in method is added; no restricted data is processed in a new
  way, because nothing of a notice's content travels. The questions:
  - Tampering / Elevation of privilege (SSRF): could an account point the site at an
    internal address by registering an endpoint?
  - Information disclosure: could a notice's content (a submission, a message) leave the
    site by either route, or an endpoint (a capability for the device) leak?
  - Denial of service and cost: could a loop, or a public form, make the site push or
    text without bound?
  - Spoofing: could someone push to another person's device, or register a device on
    another's account?

controls
: An endpoint is stored only if it is https (or, in a test, a 127.0.0.1 fixture) and at
  most 1024 characters, at most five per account; at send time it must pass
  `Lazysite::Fetch::is_safe_url` (no loopback, private, link-local, CGNAT or multicast
  address), no redirect is followed, the body read is capped at 4 KB and the timeout is
  ten seconds. A push has no payload at all, so nothing of the notice reaches a push
  service; the webhook body is the notice's kind, title, the account's login and the
  link, never the message or a submitted field. The log names a device by host only.
: A device is added and removed by the account itself (the manager API refuses
  `push-subscribe` and `push-unsubscribe`; the users tool refuses an actor that is not
  the account). The webhook route needs the operator to name a connector, to permit it
  scheduled calls, and to set `notify_routes: webhook` on each account (not
  self-service, a text may cost money).
: Two hourly bounds count sends from one record (rulings 195, 199): `mail.per_hour`
  (default 60) every route but webhook, `webhook.per_hour` (default 20) the webhook
  alone, so a form flood cannot spend one through the other; each refuses when the
  record cannot be read; the connector's own rate cap and
  call record apply on top. Every attempt is a log line with its outcome.
: t/unit/notify/41 (a 127.0.0.1 fixture for both routes: the empty signed push and its
  JWT verified, the webhook's header and body, the refusals, the bound, the log lines,
  web push without CryptX), t/unit/account/38 (the devices, the route field, the
  refusals), each sabotaged one control at a time.

residual risk
: A push service learns that the site sent a notice to a device, and when; it learns
  nothing of what. The endpoint is checked by DNS at send time, so a name that
  re-resolves between the check and the connect could still reach a private address
  (the same window `Lazysite::Fetch` has). A device that has unsubscribed answers 404 or
  410 and is removed (ruling 199), through the users tool, as turning it off would be.

verdict
: accepted, contained, confirmed by the release manager on 2026-11-10 (ruling 225): the
  new-external-interface trigger fires and is contained. The new outbound path carries
  no content, is held to the SSRF guard's rules and a shared bound, and its other half is
  the existing connector path. No ahead-of-schedule third-party engagement beyond the one
  ADR 0007 already requires.

### 2026-11-09 - SM1363 (0.16.9, PENDING, ruling 196): an account's phone number

Assessment drafted by the developer agent (n784); confirmed by the release manager on
2026-11-10 (ruling 225).

what changed
: Accounts gain an optional `phone` (international form, `+` and 8 to 15 digits), kept
  in the account's record in `user-settings.json`. The person sets or clears their own on
  `/account` (`::: account-phone`, the `self`, cookie-only action `me-phone`, a
  self-service `settings-set` key); an operator sets it on the Users page. It is carried
  in exactly one place: the body of the webhook route's connector call, so the
  operator's SMS gateway knows where a text goes.

threat delta
: ADR 0007's new-processing-of-restricted-data trigger fires: a phone number is personal
  data the engine did not hold before, and it now leaves the site to the gateway the
  operator configured. No interface beyond `me-phone`, no sign-in method, no dependency.
  The questions:
  - Information disclosure: where does the number go, and who reads it?
  - Tampering / abuse: could a member point the site's texts at a stranger's number?

controls
: The number appears in the webhook body only - not in web push (no payload), not in
  mail, not in the bell record, not in the log (t/unit/notify/41 asserts the bell). The
  webhook route reaches an account only when an operator set `notify_routes: webhook` on
  it, under its own low bound (`webhook.per_hour`, 20), through a connector the operator
  configured, whose call record carries no payload. The Users page and `settings-get`
  show it to managers, as they show the address. `me` shows it to the account. The form
  is checked in the users tool, the store's one writer (t/unit/account/39).

residual risk
: A member whose account an operator gave the webhook route can set any number in the
  right form, so texts can be sent to a person who did not ask; the bound caps how many,
  and the operator chose to give the route. The number is at rest with the rest of the
  account record (no at-rest encryption, as for the address). Retention follows the
  account: it goes when the account or the field is removed.

verdict
: accepted, contained, confirmed by the release manager on 2026-11-10 (ruling 225): the
  new-processing-of-restricted-data trigger fires and is contained - one optional field,
  one destination the operator chose, bounded. To be listed in the site's personal-data
  records with the address.

### 2026-11-08 - SM1357 (0.16.9, PENDING): the processor lists a domain's public page set for `lazysite check`

Assessment drafted by the developer agent (n785); confirmed by the release manager on
2026-11-10 (ruling 225).

what changed
: `lazysite-processor.pl --page-set` prints, as JSON, the public page set of the
  domain HTTP_HOST names: each page's address, title and description, the pages its
  `sitemap.xml` and `llms.txt` list (`registries.pm _public_page_set_listing`, over
  `scan_pages` and ruling 174's `_public_page_set`). `lazysite check` runs it once per
  domain for its title and description checks, in place of its own walk of the docroot.

threat delta
: No ADR 0007 trigger fired. new-external-interface comes closest and is not met: the
  mode answers only on the command line - it is refused when GATEWAY_INTERFACE or
  REQUEST_METHOD is set, which every web server sets, so a CGI query string with no `=`
  (which a server may pass as arguments) cannot reach it. What it prints is the set the
  domain's sitemap and summary already publish, so nothing in it is new to a visitor.
: Information disclosure: the listing is the registries' own set, so a protected,
  draft, copied, api/raw or `search: false` page and another domain's pages are left out
  as they are from the sitemap (t/unit/processor/187 holds the set; t/tools/381 holds
  the per-domain reading).

controls
: t/tools/381 (per domain, ruling 171's folders not counted), t/tools/340 (the
  findings), t/unit/processor/187 (the page set).

residual risk
: `lazysite check` run as root runs the processor as root; it reads the docroot and the
  conf and writes nothing (its log lines go to standard error, which the check discards).

verdict
: accepted, confirmed by the release manager on 2026-11-10 (ruling 225): no trigger
  fired; recorded because the processor gains an entry point outside a request.

### 2026-11-09 - SM1416 (0.16.9, PENDING): the FastCGI pool runs the site's own engine (ruling 203)

Assessment drafted by the developer agent (n791); confirmed by the release manager on
2026-11-10 (ruling 225).

what changed
: A version-consistency hardening. The pool launcher (`tools/lazysite-pool.pl`, run by
  `lazysite@.service`) exec'd the package's processor, so after a package upgrade a site
  had not taken, its pool rendered with the package's engine and its manager, auth and
  DAV CGIs with the site's own: one site, two engine versions, and two sets of controls
  (n788). It now execs the site's own processor, from the cgi-bin the pool already relays
  to (`CGIBIN=`, else the docroot's sibling), with the lib beside the docroot. A site
  whose processor, processor parts or lib is missing or unreadable to the pool's account
  is answered 503, logged by path, and never served by the package's engine; `lazysite
  check` reports it as a FAIL with the remedy (ruling 206). A shared read-only engine
  (SM1361's `SHARED-ENGINE` marker at the launcher's own engine root) keeps running that
  engine, as before.

threat delta
: ADR 0007's code-loading boundary is touched: which processor the pool runs. None of
  the four triggers fires: no new external interface, sign-in method, dependency or
  processing of restricted data. The questions:
  - Tampering and Elevation of privilege: could the pool now be pointed at other code?
    It runs the file the site's own CGIs already run, as the site's account, after the
    privilege drop; the pool conf naming `CGIBIN=` is root's file in `/etc`, as before.
  - Tampering: could a site plant the shared-engine marker to get the package's engine?
    The marker is read from the launcher's own tree, never the site's, and a link is no
    marker.
  - Denial of service: a broken site tree now gets 503 rather than a silently skewed
    render; that is the fault being refused, named, and fixable from the command line.

controls
: t/integration/458 runs the launcher from a package tree whose engine leaves a mark:
  with the site's tree in place the page renders with the site's engine and the mark is
  never made; with the site's processor gone the request gets 503, the mark is never
  made, the log names the file and `lazysite check` names the fault and the remedy. It
  fails with either change reverted.

residual risk
: A site that has not run `upgrade` keeps its own engine's behaviour, including any
  fix the package carries, until it does; that is the one-version rule ruling 203 asks
  for, and the upgrade path is unchanged. A security release still reaches it through
  `upgrade --all --force-security`.

verdict
: accepted, confirmed by the release manager on 2026-11-10 (ruling 225): no trigger
  fires; a version-consistency hardening.

### 2026-11-09 - SM1417, ruling 206 items 1-8 (0.16.9, PENDING): a broken store or setting refuses access

Assessment drafted by the developer agent (n789); confirmed by the release manager on
2026-11-10 (ruling 225). A hardening: eight places that worked around a damaged access store or setting now
refuse (cannot-tell, 503 or the sign-in page's "unavailable"), and `lazysite check` and
the log name each fault and its remedy, repaired from the command line (rulings 206,
207). An absent store is still "nothing configured" in every case.

what changed
: 1, data loss. A rule set or removal, a file copy, a `.url` migration or a table rule
  over an acls.json that would not read or decode replaced it with the one rule written,
  dropping every other; each writer, and save_acls itself, now refuses and leaves the
  file byte-identical (t/integration/438).
: 2. A broken acls.json still let the operator (file_rule_bypass) read and write every
  file, and every table's rows; the operator is refused with everyone (t/integration/188).
: 3. The auth store lock failed open, so an account change or a single-use secret's
  redemption ran unlocked and a reset link could be redeemed twice; both doors of the
  users tool refuse (t/unit/users/136).
: 4. The login rate limiter allowed every sign-in without DB_File or with a counter it
  could not open; it refuses every sign-in, the extension switched off excepted
  (t/unit/auth/24, t/tools/70).
: 5. On the render path an undecodable groups-settings.json read as {}, losing SM1140's
  address-refused groups so their members still matched `@group`; a signed-in request
  is refused 503 (t/integration/439).
: 6. An unreadable groups file minted a session with no groups, lifting deny-by-group
  rules; sign-in and every session are refused (t/integration/440).
: 7. A rejected or missing content_root served the docroot root under the host's name;
  that host is refused 503 (t/integration/17).
: 8. An out-of-range session_lifetime or password_min_length became the default; sign-in
  and sessions, or every password set, are refused (t/integration/441).

threat delta
: None of ADR 0007's four triggers fired: no new interface (existing doors refuse more),
  no new sign-in method, no new dependency, no new restricted data.
: Tampering, closed (1): an ordinary write could destroy the whole rule set. Elevation of
  privilege, closed (2, 5, 6): rules the engine could not read were passed, or deny rules
  silently lifted. Spoofing, closed (3, 4): a single-use secret could be spent twice, and
  guessing went unthrottled. Information disclosure, closed (7): another site's pages
  were served under a host's name. Repudiation, unchanged.
: Denial of service, by design: each fault now stops sign-in, a host, or rule changes
  until it is repaired. That is ruling 206's choice over a guessed answer; the
  sysadmin repairs it from the command line, and nothing a visitor sends can cause any of
  these states.

controls
: One wording family: the existing cannot-tell refusals (_acl_denied's SM1024 refusal,
  now acls_fault_refusal; session_store_fault; the sign-in page's error=unavailable),
  each naming the store and `lazysite check --docroot`. `lazysite check` lines: the
  acls.json and groups-settings.json FAILs (existing, item 1's restated); new FAILs for
  .consume.lock, the rate counter (unopenable, missing DB_File, not a database), the
  groups file the CGI cannot read, every rejected content_root and both settings. The
  tests named above, each failing with its change reverted.

residual risk
: A refusal is loud only where it is looked at: the visitor sees "unavailable" and the
  operator must read the log or run the check. When the limiter cannot count, the Odoo
  sign-in (extensions/odoo) and an OIDC sign-in start each answer cannot-tell, 503, in
  the limiter's own `fault_refusal` words (rulings 212, 223, 226; t/unit/odoo/260,
  t/unit/extensions/200), not "too many attempts"; over the cap a working limiter still
  answers rate. A host on
  which DB_File is genuinely absent (it is core Perl on Debian; perl-DB_File on RHEL) now
  refuses sign-in until it is installed or the extension is switched off.

verdict
: accepted, confirmed by the release manager on 2026-11-10 (ruling 225). No trigger
  fired; recorded because it changes what eight access decisions answer on a damaged
  host.

### 2026-11-09 - SM1417 (0.16.9, PENDING): a damaged store refuses writes and sends, and says so (ruling 206, survey items 9-21), a hardening

Assessment drafted by the developer agent (n790); confirmed by the release manager on
2026-11-10 (ruling 225). Items 1-8 of the same survey (access) are n789's, under the same number.

what changed
: Ruling 206: a store that exists and cannot be told is a fault; the engine refuses
  (cannot-tell, 503 where it answers a request) and never works around it, and
  `lazysite check` and the log name the store and the remedy. One wording,
  Lazysite::Util::store_fault. Absent stores stay legitimate throughout.
: Item 9: an upload counter (`manager/.upload-rate.db`) that will not open, or no
  DB_File, refused nothing - the hourly budget was off. Every upload is now refused.
: Items 10 and 11: a line of `notify/suppressed.jsonl` or `notify/ledger.jsonl` that is
  not a record was skipped, so a person who unsubscribed was mailed again, or a notice
  went twice. The outbox run now sends nothing and keeps its queue.
: Item 12: the submitter-mail, notice-mail and connector-call records skipped a bad
  line, so their caps undercounted. Each cap now refuses.
: Items 13, 14 and 15: the scheduler's run record, the notify status and the connector
  call sweep healed a damaged file by rewriting it without the damage. Each now leaves
  the file as found; the scheduler runs no job, the sweep sweeps nothing.
: Item 16: a failed query in a migration, rebuild or import pre-flight read as "no
  rows". Each now refuses.
: Item 17: a damaged daemon service state file hid an orphaned service, so the
  supervisor started a second copy. It now starts no service (exit 4).
: Items 18-21 (display): the manager door answers cannot-tell, not "ask for a grant",
  for an undecodable groups-settings.json; a forgot-password request the host cannot
  match answers `error=unavailable`, not the generic reset page; an undecodable
  install state and an unreadable notice template are logged and said.

threat delta
: None of ADR 0007's four triggers fires: no new interface (existing doors refuse more
  or say more), no new sign-in method, no new dependency, no new restricted data.
: Tampering and repudiation, narrowed: a person able to damage one of these files (the
  site user, or a fault on the host) could switch a cap off, re-send to someone who
  unsubscribed, or erase the record of the damage through a self-healing rewrite. Each
  of those now stops the action and leaves the file for the sysadmin.
: Denial of service, by design: a damaged store stops the action it guards for every
  caller until it is repaired - uploads, notification sends, scheduled jobs, the
  daemon's services. That is ruling 206's trade (a damaged site, the sysadmin
  resolves); no fault is reachable from a request.
: Information disclosure: unchanged. Refusals to a caller name docroot-relative stores
  (SM494); the forgot-password answer says only that the host is unavailable, the same
  for every identifier; the manager page names no file.

controls
: t/unit/manager/562, 563, 564; t/unit/notify/81, 82; t/unit/forms/149;
  t/unit/daemon/07, 11, 88; t/unit/data/160; t/unit/processor/258; t/unit/auth/147;
  t/tools/411. Each fails with its change reverted.

residual risk
: A damaged store refuses until a person repairs it; nothing repairs it for them, by
  ruling. The ruling's other side is that the check must name every such store:
  t/tools/411 holds the list for this branch. The unsubscribe store's `record` still
  appends past a bad line (an append loses nothing and the read refuses).

verdict
: accepted, confirmed by the release manager on 2026-11-10 (ruling 225). A hardening; no
  trigger fires.

### 2026-11-09 - SM1361, SM1369 X7 (0.16.9, PENDING): the shared read-only engine's loader rule

Assessment drafted by the developer agent (n788); confirmed by the release manager on
2026-11-10 (ruling 225).

what changed
: A volume-hosted site runs the image's read-only engine (rulings 200, 201, 205). The
  image marks itself with a file, `SHARED-ENGINE`, at the engine's root. On an engine
  carrying it, where an extension's code is found changes (`Lazysite::Extensions`,
  `Manager::Extensions::extension_registry`, `Hooks::_shadowed`):
  - every extension is the engine's copy;
  - anything in the site's extensions dir is refused by name: never found, never
    registered, logged, and named by `lazysite check` (ruling 210: the shared container
    belongs to one operator and only the image's own extensions run in it);
  - a site payload's module that an engine extension's payload lib holds is refused.

  An engine without the marker (every package and tarball install, so Hestia and the deb
  hosts) is unchanged. `install.pl` gains `--engine shared` (and the marker as its
  default): a site laid that way holds no engine copy. Separately, the Odoo extension
  ships in its own deb, `lazysite-odoo`, and an upgrade from a payload without it refuses
  a site that has it on, before anything changes.

threat delta
: ADR 0007's code-loading boundary is touched: which file runs for an extension. No
  trigger of the four fires (no new external interface, sign-in method, dependency of the
  engine itself, or new processing of restricted data). `lazysite-odoo` Depends on
  libodoo-oom-perl, which `lazysite-common` already listed in the SBOM as the
  extension's. The questions:
  - Tampering and Elevation of privilege: could a file planted in a site's extensions
    dir run in place of an engine extension, or could a site's own extension name an
    engine extension's module as its own?
  - Tampering: could the marker be planted to switch a host site onto the shared rule?
  - Tampering: could a link anywhere on the path point the loader at other code?

controls
: Only the engine's directory is read; every site extension file is refused, logged
  and named by the check with its remedy. A hook module is checked against every engine
  payload lib, loaded or not, at the index build and at the call. The marker is read from
  the engine's own root, found from where the loaded lib is, never from a site's tree; the
  image is root-owned and read-only to every site process. Links are refused at the
  descriptor, the payload, its lib and the module file, as before, and a linked marker is
  no marker. Tests: t/unit/extensions/130, t/tools/391, t/tools/392, t/lint/391,
  t/lint/392.

residual risk
: (As written for 0.16.9; replaced by n959, SM1361 R1, see the 2026-12-02 entry below.)
  Every site in the shared container ran as www-data (ruling 210): the container is one
  operator's, and a site's code is the image's code. One site's engine process could read
  another site's state there; the separation between sites was the engine's own
  confinement of each request to its docroot, not the operating system's. A site whose
  end user takes it over moves to a dedicated service (Hestia, or a container of its own).

verdict
: accepted, confirmed by the release manager on 2026-11-10 (ruling 225): no trigger
  fires; the code-loading boundary is touched and recorded.

### 2026-11-09 - T-115 (0.16.9, PENDING): the account and form stores on a site whose engine tree is beside its docroot

Assessment drafted by the developer agent (n788); confirmed by the release manager on
2026-11-10 (ruling 225). A hardening.

what changed
: On the beside layout (SM293/SM850: `<docroot>-lazysite`, which `lazysite
  migrate-engine-tree` makes and the shared container lays from the start), released
  0.16.8 had four gaps:
  - `install.pl`'s `mode_for` named the engine tree as `/lazysite/` only, so it laid the
    auth and forms seeds and `forms/smtp.conf` at 0644;
  - its group-write step joined the declared `{LAZYSITE}/...` rows to the docroot and
    so reached no file at all, on either layout;
  - `forms/`, declared 2770, was applied by the check alone;
  - `lazysite check` tested world bits on the secrets list only.

  Now:
  - `mode_for` asks for the tree;
  - the group-write step resolves its rows through the placeholders;
  - the install applies `forms/` 2770 (repaired on every upgrade, as `auth/` is);
  - `forms/*.conf` is laid 0640;
  - `lazysite check` fails a world bit on `auth/users`, `auth/groups`,
    `auth/acls.json`, the `auth/` and `forms/` examples and either directory, and
    `--fix` (with `lazysite repair`) sets 0660, 0640 or 2770 to match the declared
    mode. Both layouts are covered, through `model_path`.

threat delta
: None of ADR 0007's triggers fires. Information disclosure, narrowed: a local account
  on the host could read a beside site's seeds, its form configs and an SMTP password
  saved into `smtp.conf` by hand while it was 0644, where `forms/` had world access.
  `auth/` itself was 2770 and repaired on every upgrade, so the account store's files
  were unreachable to others. The exposure was low, and it was real only for
  `forms/`.

controls
: t/tools/394 provisions a beside site with the real `install.pl`, puts it in the state
  0.16.8 left, and upgrades it. It checks that no world bit is left under `auth/` or
  `forms/`, that `forms/` is 2770, and that the user store is group-writable again. The
  real check then names a world-readable user store and a world-readable `forms/`, and
  `--fix` sets each to its declared mode. It fails on the previous commit.

: Ruling 215: every install (`align_store_modes`) also sets the declared mode on each of
  those paths, whether or not it was edited. It changes modes only, never content, and
  never acts through a link, so an upgrade never leaves a site unserviceable over a mode
  lazysite set wrongly itself. The auth code's lock (`auth/.consume.lock`) and the
  sidecar lock beside a store (`Lazysite::Util::store_lock`) are set to 0660, not left
  to the umask. t/tools/394 covers an edited 0644 example passing the check after the
  upgrade with no repair, and both locks at 0660 under umask 022.

residual risk
: A mode that drifts after an install is named by the check, and `lazysite repair`
  fixes it. A path owned by another account, which the install cannot chmod, is left
  for the same repair.

verdict
: accepted, confirmed by the release manager on 2026-11-10 (ruling 225): no trigger
  fires; a hardening.

### 2026-11-10 - SM1418, SM1407 (T-112), SM1404 (T-113), SM1398 (T-114), the container's tooling and the restack's wording (0.16.9): the rest of 0.16.9, with no trigger

Assessment drafted by the developer agent at the 0.16.9 compliance walk (SM1419);
confirmed by the release manager on 2026-11-10 (ruling 226); ruling 225 puts n794
(SM1418) in this list.
The walk read the CHANGELOG's `## Unreleased` section and `git log
8a2806723..63e8f1970` (102 commits). The rest of 0.16.9 moves no control:
SM1418 (n794) makes the XMPP notice account answer a presence subscribe from the
configured recipient only, and ask for its own subscription once; SM1407 (T-112) runs
the layer-role adoptions from the Groups page as the Users page already ran them, and a
groups listing carries each group's `seeded` mark; SM1404 (T-113) takes the permissions
editor's address-profile choices out of the manager API's `list`, so the operator's
listing is MCP's; SM1398 (T-114) gives a page body the `| json` filter and refuses on
save a filter a body lacks; the shared container's tooling, `lazysite-sites`, the
per-site pools, the 503 for a refused site and the supervisor's refusals (SM1361's
commits after the loader rule, rulings 206, 208, 218, 220) is operator packaging inside
the container; the restack's wording (rulings 216, 217) gives a damaged store the
engine's one refusal and the front door's status a number; the rest is lint and test fix-ups and renumbering; SM1419 is this
walk. The other changes of 0.16.9 have their own entries, confirmed by the release
manager on 2026-11-10 (ruling 225): SM1369 X4 (firing the sign-in-method trigger,
contained), X5, X6 and X7, SM1351 (firing the sign-in-method and new-external-interface
triggers, contained), SM1352 passkeys (firing new-authentication-method and
new-external-interface) and the CryptX dependency (firing
new-dependency-with-authentication-logic), SM1363 web push and webhook (firing
new-external-interface) and the phone number (firing
new-processing-of-restricted-data), SM1364 (firing new-processing-of-restricted-data,
ruling 190), SM297, SM1357, SM1416, SM1417 (items 1-8 and 9-21), SM1361 and T-115.

what changed
: SM1418 (n794). `Notify`'s XMPP delivery connected, sent and left, so the account never
  answered a presence subscribe and a chat client showed an unusable contact. While
  connected for a send to a person, it approves a `subscribe` whose bare JID is the
  configured recipient's and no one else's, and asks for its own subscription once
  (not when the roster says `to`, or one is pending). A group chat gets no step; a
  presence step that fails is logged and the notice is still sent; messages stay plain
  body and nothing is published under OMEMO (t/unit/lib/322).
: SM1407 (T-112). The Groups page's read did not run the adoptions the users tool runs
  where it seeds, so `analysts` and `lead-readers` did not arrive until the Users page
  was opened. It runs them (t/unit/users/116); each role is adopted once with no
  members and stays deleted after an operator deletes it, as SM1407's 0.16.8 entry
  assessed. The groups listing carries each group's `seeded` mark.
: SM1404 (T-113). The manager API's `list` still carried the address-profile choices
  beside the entries, so an operator's listing of a folder under a rule naming a profile
  showed an entry named after it where MCP `list_files` did not; the Files page reads
  them with the other picker lists, from `principals`, and `acl-get` carries them as
  before (t/unit/manager/532).
: SM1398 (T-114). `[% page_url_raw | json %]` in a page body was left as written: `json`
  was a layout's and a component's filter only. The page-body render has it, and a
  filter a body lacks (beyond Template Toolkit's own, `json` and `url_safe`) fails the
  body at render, so it is refused on save and named by `validate_page`
  (t/unit/processor/228). The guard reads Template Toolkit's standard filter names from
  `Template::Filters`, a module of the dependency already declared, now declared in
  sbom-deps.json.
: The container's tooling. `lazysite-sites` runs inside the container, by whoever holds
  `docker compose exec` on the host, and talks to the supervisor by SIGHUP; a site that
  fails or is newer than the image is refused, answers 503 and is named while the others
  serve; the run directory belongs to www-data and the supervisor refuses what it cannot
  supervise (t/tools/393, 395, 396).
: The restack's wording. A damaged store gets the engine's one refusal, which names no
  file to a visitor (t/integration/498, 499).

threat delta
: None of ADR 0007's four triggers fired: no new interface (the delivery makes the
  connection it already made; the container's tooling has no request path), no new
  sign-in method, no new dependency and no new restricted data. The questions are these.
: SM1418: Spoofing, by someone else's presence request approved as the recipient's. The
  comparison is the bare JID of the sender against the configured recipient's, and any
  other sender is not answered. Information disclosure: the account's presence now
  reaches the recipient, who already receives the notices. The account asks to
  subscribe to a recipient it already sends to.
: SM1407: none. The adoption is the one SM1407's 0.16.8 entry assessed, run from one more
  door, with no member and no capability granted by it.
: SM1404: Information disclosure, narrowed: the operator's listing no longer carries the
  site's address-profile names, which only the permissions editor reads.
: SM1398: Tampering and Elevation of privilege, none: `json` encodes a value for output
  and gives a page body no data a body could not name; refusing an unknown filter on
  save narrows what a body may contain.
: The container's tooling: Elevation of privilege, none beyond the loader rule's own entry
  (SM1361, SM1369 X7): it is reached by the host's operator, acts with the container's
  rights, and no visitor's request reaches it.
: The restack's wording: Information disclosure, narrowed, since the one refusal names
  no file to a visitor.

controls
: SM1418: t/unit/lib/322 (a subscribe from the recipient is approved, one from another
  is not, the account asks once, a failed step still sends). SM1407: t/unit/users/116.
  SM1404: t/unit/manager/532. SM1398: t/unit/processor/228. The container: t/tools/393,
  395, 396. The restack: t/integration/498.

residual risk
: SM1418: the approval holds only while the account is connected for a send, so a request
  the recipient makes between sends waits for the next send. SM1407: a role an
  operator deleted stays deleted. SM1398: a page body
  already saved with a filter it lacks is refused when it next renders and when it is
  next saved. The container: the loader rule's entry carries its residual risk (every
  site runs as www-data).

verdict
: accepted, confirmed by the release manager on 2026-11-10 (ruling 226). No trigger
  fired; recorded because SM1418 makes the notice account answer a presence request and
  the rest changes what a listing, a refusal and a page body carry. 0.16.9 is edge, not
  security-critical (ruling 226): it fixes no known vulnerability (SM1417 and T-115 are
  hardenings; OBLIGATIONS.md, the vulnerability-handling row).

### 2026-11-10 - SM1422 (PENDING): a manager cannot point a new OIDC map entry at a capability group

Assessment drafted by the developer agent (n801); confirmed by the release manager on 2026-11-10 (ruling 233). Found proving SM1351 against a local authentik (ruling 227).

what changed
: `Lazysite::Ext::OIDC::validate_group_map`, the settings form's check of a provider's
  group map (ruling 214, Q129), kept for a caller who is not the operator every site
  group the stored map already named, whatever provider group it came from. With the
  operator's `staff = staff` saved, a `manage_config` holder saved `members = staff`, and
  a person in the provider's `members` group alone signed in audited `groups granted:
  readers,staff`. It now keeps an entry only as saved: the provider group and the site
  group together. A new entry to a capability group, or the operator's moved to another
  provider group, is refused `forbidden`; the operator's saves are unchanged.

threat delta
: Elevation of privilege, narrowed: before the fix a `manage_config` holder could widen
  who holds a capability group's capabilities (operators included, once the operator had
  mapped any provider group to it) to any group at the provider, which ruling 214 keeps
  to the operator. No ADR 0007 trigger fires: no new interface, sign-in method,
  dependency or processing of restricted data; it restores the control SM1351's entry
  records ("only the operator saves a map entry whose target carries capabilities").

controls
: t/unit/manager/743 through the manager API: the editor's new entry to a capability
  group the map names, and the operator's entry moved, are refused 403 and nothing is
  written; the editor keeps the operator's entry while adding a plain one; the operator
  may add the entry. It fails with the old comparison put back. t/unit/manager/582 still
  passes.

residual risk
: An entry a manager saved before the fix stays in the map until the operator removes
  it; the audit trail's `extension-save` rows name who saved each map, and every
  sign-in's `login-grant` row names the groups it granted.

verdict : accepted, confirmed by the release manager on 2026-11-10 (ruling 233): a fix to a control 0.16.9 shipped
  (SM1351, ruling 214). Ruling 229 (2026-11-10) rules how it ships: in 0.16.10, not
  security-critical, with no advisory, because the code is only in 0.16.9 (edge), off by
  default (the `oidc` extension is off until an operator turns it on), in no stable
  release, and fixed before the beta. 0.16.10 is edge, not security-critical, with no advisory (ruling 229, ruling 233).

### 2026-11-10 - SM1420, SM1421, SM1423, SM1424, SM1425, SM1426, SM1427 (0.16.10): the rest of 0.16.10, with no trigger

Assessment drafted by the developer agent at the 0.16.10 compliance walk (SM1429); confirmed by the release manager on 2026-11-10 (ruling 233).
The walk read the CHANGELOG's `## Unreleased` section and `git log 64d5c3c11..17a681a71`
(23 commits). SM1422 has its own entry above. The rest of 0.16.10 moves no control and
fires none of ADR 0007's four triggers (no new interface, sign-in method, dependency or
processing of restricted data). Each item below was checked against the code it names.
Two defects the walk found were fixed in the same branch, one commit each, with a test
that fails without it (see "what changed").

what changed
: SM1427 (n807). `installers/hestia/lazysite-hestia-deploy.sh` runs as root on a host
  that runs lazysite from the tarball. On a first-time deploy it now also applies the
  `lazysite-proxy` template when Hestia has it, sets `site_url` through the new
  `install.pl --site-url` (run as the site user), writes `/etc/lazysite/sites.d/DOMAIN`,
  and with `--sysop NAME`, once the health check passes, runs `setup-sysop` as the site
  user and prints the claim link as a full URL. `--all` on the fleet verbs (check,
  repair, probe, upgrade, users, sites) is now the registry's sites and the Hestia
  list's together, merged by docroot with the registry entry winning
  (`_all_sites`, ruling 231); `repair` and `probe` take `--docroot D`, as their usage
  line said; the installer's group message and `setup-sysop`'s wording are fixed
  (t/tools/621-625).
: SM1423 (n803). The container image installs Debian's `git`, so content history can be
  turned on in it; the move from the 0.16.1 Docker recipe is written out as numbered
  commands in `installers/docker/README.md`. On an upgrade, `align_store_modes` also sets
  the declared mode (mode only) on every directory the install model declares
  (`install_dirs`) and on the runtime paths marked `on_upgrade: repair` (t/lint/563,
  t/tools/581).
: SM1424 (n804). Wording only. A change (save, delete or move) refused by an address
  rule says the rule limits changes to its allowed addresses and that the change must
  be made from one (`address_denial`'s `write` mode); `kind: address` and
  `retryable: false` are unchanged and a read keeps its sentence. `lazysite check` and
  `validate_page` say a `description:` front-matter key is not read (the engine reads
  `meta_desc`, else `subtitle`; `description-not-read`). The 0.16.9 upgrade note says
  when `analysts` and `lead-readers` arrive; the Odoo capability's description and the
  capability map name Extensions - configure as the page that has the card.
: SM1425 (n805), SM1426 (n806). The display-only `lzs_session` marker, which carries no
  authority, is written by one function, `Lazysite::Auth::Session::session_marker_header`.
  The sign-in wrapper (`_land_signed_in`), `session_cookie_headers`, the OIDC endpoint's
  and the Odoo endpoint's renewals all call it, so a session renewed in place sets the
  marker again (the verifier's stale answer had cleared it) with the attributes a
  sign-in gives it (t/lint/592, t/unit/extensions/170, t/unit/odoo/135).
: SM1426 (n806). `debian/control` lists `git` in `lazysite-common`'s Recommends,
  beside the image's own install (t/lint/593).
: Fixed at the walk (SM1429). `lazysite repair` ran the check before the repair, the
  `--fix` run and the check after as one string through the shell with the docroot and
  cgi-bin unquoted; they are now list-form pipes (`_capture`), the output read as before
  (t/tools/626: a docroot named with `;touch MARK` and `$(touch MARK2)` is repaired and
  no file appears; it fails without the change). The deploy now refuses, with exit 2 before
  anything is touched, a DOMAIN that is not a plain host name (letters, digits, dots and
  hyphens, no slash or space, no leading dot or hyphen), a USER that is not a plain name,
  and a USER Hestia does not hold (`v-list-user`); its summary says the claim link is a
  credential for 24 hours (t/tools/627, which fails without the change).
: SM1420, SM1421 (n799, n800). Output and docs only. Eight shipped docs pages get titles
  that say what they are and two get a subtitle, so the shipped docs pass their own
  `lazysite check` (t/tools/552). `lazysite check` over a sound DB_File counter prints
  nothing on STDERR, a check message quotes its apostrophe, and `lazysite repair` says
  how many changes it applied beside the "awaiting your decision" count and shows its
  report as one block (t/tools/562-564).

threat delta
: None of the four triggers fired. The questions are these.
: SM1427, Elevation of privilege: a root-run script writing into `/etc/lazysite` and
  acting on a site tree the site user owns. Nothing it writes into the registry comes
  from the site tree: the five fields (docroot, cgibin, owner, channel, policy) are
  built from the command line's USER and DOMAIN, the entry is written only when none
  exists (tested with `-e`, written to a temporary file and moved with `mv -n`), mode
  0644, in the order `lazysite provision` writes (t/tools/624). The one thing it reads
  from the site tree as root is `site_url` in `lazysite.conf`, matched in a `case` and
  never run. `install.pl --site-url` and `setup-sysop` run as the site user through
  `sudo -u`, not as root, and the site user already writes that configuration file
  and that tool. The sign-in method is `setup-sysop`'s existing single-use claim link
  (24 hours, `$CLAIM_TTL`), made by the person running the deploy as root; nothing new
  signs anyone in. The fleet merge widens which sites a root-run `--all` names, but
  `upgrade --all` still skips a site whose `update_policy` is not `auto`
  (`site_update_policy`, read from the site's own conf, `manual` when unset) unless
  forced, and a host with an empty registry already took the Hestia list alone.
: SM1423, Tampering: `git` in the image, and a mode set on upgrade. `git` was already a
  declared optional host binary (dist/config/sbom-deps.json, SM085), invoked list-form
  and never through a shell; the image installs it from Debian unpinned and content
  history stays off until a site turns it on. The upgrade sets only the mode, never an
  owner, group or content, only below the docroot or the `lazysite/` tree, never
  through a link, and only on an upgrade, never on a provision or reinstall; the
  declared modes are 0755, 2770 and 2775 (no world-writable directory), the ones
  `lazysite check` already fails a directory for missing.
: SM1424, Information disclosure: the write refusal tells a caller that a rule limits
  changes by address; the read sentence it replaces implied the same, and it names no
  address and no profile. `description-not-read` and the check line name the pages that
  carry the key to an operator who can already list them.
: SM1425 and SM1426, Spoofing: a marker set when no session exists shows a signed-in
  control to a visitor. No server code reads `lzs_session` (a search of `lib/`, the
  `lazysite-*.pl` scripts, the processor, the extensions and `tools/` finds it only set
  or cleared); the HttpOnly session cookie, verified by `verify_session_cookie` and
  `request_session` on every request, stays the gate, and the renewals set the marker
  only after a successful renewal (`$renewed`). The attributes are the sign-in's:
  `SameSite=Lax; Path=/`, `Max-Age` from `session_lifetime`, `Secure` under https, and
  deliberately not HttpOnly (SM099).
: SM1426, deb Recommends: `git` on a host that did not have it. It is a Recommends and
  history is off until a site turns it on.
: SM1420, SM1421: none. Titles and wording, and the text a verb prints.

controls
: SM1427: t/tools/621-625 and 627 (the group message, the options a verb takes, `setup-sysop`'s
  wording, a first deploy with its registry entry, site address, claim link and refusals
  before anything is touched, and `--all` over the registry and the Hestia list
  together). `--sysop NAME` is held to letters, digits, `.`, `_` and `-` and `--channel`
  to the four channels before the script touches anything. `install.pl --site-url`
  takes an absolute http or https origin with no path and no placeholder, and records
  `site-url-set` in the audit log. SM1423: t/lint/563 (the image installs the programs
  the engine runs), t/tools/581 (an upgrade sets the declared mode on a directory the
  0.16.1 recipe left wrong). SM1424: t/tools/591, t/unit/extensions/381, t/unit/mcp/258,
  t/integration/281, t/unit/users/317. SM1425/SM1426: t/unit/extensions/170,
  t/unit/odoo/135, t/lint/592 (one writer, fails without the change), t/lint/593.
  SM1420/SM1421: t/tools/552, 562-564. The walk's two fixes: t/tools/626, 627.

residual risk
: SM1427: the claim link is printed to the terminal of whoever runs the deploy, as
  `setup-sysop` prints it by hand, and is a credential until used or 24 hours pass, so a
  deploy whose output is logged logs it; the summary now says not to paste it into a
  ticket or a log, and the behaviour is left as it is. The output of `setup-sysop`, which
  runs as the site user, is printed as it came. USER and DOMAIN are validated (fixed at
  the walk, above), so the earlier residual risk that they were checked only by the
  docroot existing is closed; the repair's shell use (SM1421) is fixed too. SM1423: a directory a sysop had tightened below its declared mode is set back to it
  at the next upgrade.

verdict : accepted, confirmed by the release manager on 2026-11-10 (ruling 233). No trigger fired; recorded because
  the Hestia deploy now acts as root on a site and writes the registry, the fleet verbs
  name more sites, and the upgrade sets modes. 0.16.10 is edge, not security-critical
  (ruling 229): it fixes no vulnerability that reached a stable release (SM1422 is
  its own entry); the two defects fixed at the walk were a shell use of a path (the check
  calls predate 0.16.10, the `--fix` call is its own) and 0.16.10's own deploy; neither
  reached a stable release, and each needs a path or argument the root operator supplies.

### 2026-11-11 - SM1435 (PENDING): address profiles are chosen from those that exist

Assessment drafted by the developer agent (n812, with the 0.16.11 compliance walk, SM1436); confirmed by the release manager on 2026-11-11 (ruling 237). Ruling 234 (the release manager, 2026-11-11) reverses SM1139's accept-with-warning; ruling 235 (a developer call) extends it to a page's front matter, and is confirmed with the entry.

what changed
: Before, a rule could name an address profile the store did not hold. An `acl-set` answered
  `ok: true` with a warning, and the rule was stored. A name no profile carries matches no
  address (`Lazysite::Auth::AddressProfiles`, logged once per name per process), so a rule
  that allowed it admitted nobody and a rule that **denied** it excluded nobody: a deny list
  naming a profile that was misspelt, not yet created or since deleted failed open, and the
  save said nothing a person had to read. Address profiles are now predefined and selectable
  only, and a save that names a missing one is refused, naming each, with nothing written.
: The doors, all of them (`Manager::Common::address_profiles_missing` is the one lookup):
  a rule on a path, through `Files::action_acl_set`, which the manager API's `acl-set`, MCP
  `set_permissions` and `lazysite acl set` all run (a list of paths is refused whole, and the
  names the rule already carries are checked too, so a rule left naming a profile removed by
  hand is refused on its next save until the name is cleared); a group's address limit
  (`addresses`, `addresses_deny`, `address_limit` in `group-settings-set`, the Groups page and
  the users tool); a page's front matter `addresses:` and `addresses_deny:` (ruling 235)
  through the content write choke point (`Files::_content_write_refusal`: the manager save,
  the control API, MCP `write_file` and `create_page`, and `preview_page`'s draft check) and
  WebDAV `PUT`, which asks the same function before its rename; `validate_page` reports it as
  an issue, and `lazysite check` keeps warning of a page already on disk.
: A profile a rule names cannot be deleted. `address-profile-delete` had a force path (the
  users tool's `--force`, the API's `force`, the page's "Delete anyway") that deleted a profile
  a rule still named and left that rule refusing everyone (an allow) or excluding nobody (a
  deny). It is gone at every door: `--force` is an unknown option, `force` is not read and
  no longer declared, and the Address profiles page shows the refusal, naming the rules. A
  profile in use may still be changed, and MCP exposes no delete.

threat delta
: Elevation of privilege and information disclosure, narrowed. The fail-open case is the one
  that mattered: an operator who meant to keep an address range out of a path wrote a deny
  list the engine honoured as empty. It is now refused where it is written. No ADR 0007
  trigger fires: no new interface, sign-in method or dependency, and no new processing of
  restricted data (a profile's entries are read and written as before). The refusal adds a
  read of the profile store at save time, from the process that already reads it to decide.

controls
: t/integration/730 (acl-set through the manager API and `lazysite acl set`, a list of paths,
  a carried name, a store that cannot be read), t/integration/731 (a page at every content
  door, WebDAV included), t/unit/mcp/489 and 490, t/unit/users/548 (a group's limit),
  t/unit/users/53, t/unit/manager/395 and 974 (a profile in use, no force). Each is recorded
  by n812 as failing with the change reverted. A store that cannot be read is a fault: the save
  is refused and the fault named, never read as "no profile" (ruling 206).

residual risk
: A rule or page saved before 0.16.11 that already names a missing profile stands and
  behaves as before (an allow admits nobody, a deny excludes nobody); `lazysite check` names
  each rule and each page, and the Files page's permissions card marks the name "no such profile" so
  it can be set to Not used. A person who edits the stores or a page file on disk, outside a
  door, is not refused. The runtime's treatment of an unknown name is unchanged. The refusal
  of a rule's carried names means a path's rule cannot be changed for an unrelated reason
  until a stale name is cleared; that is intended.

verdict : accepted, confirmed by the release manager on 2026-11-11 (ruling 237). A hardening of the operator's own
  mistakes, not a fix to a vulnerability that reached a stable release: the fail-open needed an
  operator to write a name no profile held. 0.16.11 is the beta (ruling 236) and, with this
  entry, not security-critical.

### 2026-11-11 - SM1430, SM1437, SM1435 (the rest) (0.16.11): the beta's other changes, with no trigger

Assessment drafted by the developer agent at the 0.16.11 compliance walk (SM1436); confirmed by the release manager on 2026-11-11 (ruling 237). 0.16.11 is the **beta** (ruling 236): cut with `--beta` from 0.16.10 plus n811 (SM1430), n812 (SM1435) and n814 (SM1437), the code 0.17.0 is promoted from (rulings 227, 228), and the feature freeze on main starts at this cut. The walk read the CHANGELOG's `## Unreleased` section and `git log bc1d27efd..17c1edb13` (14 commits). SM1435's address-profile hardening has its own entry above. The rest moves no control and fires none of ADR 0007's four triggers (no new interface, sign-in method, dependency or processing of restricted data). Each item below was checked against the code it names.

what changed
: SM1430 (n811). `output_page`, which every page response passes through, now clears the
  display-only `lzs_session` marker (SM099) when the request carries it and has no signed-in
  identity: the wrapper's verified session on plain CGI, the front door's held value in the
  pool, or a listed proxy's user. A revoked session, a "Require sign-in again" on a local
  session and a removed account no longer leave public pages drawing "Sign out". The header
  is `Lazysite::Auth::Session::session_marker_clear_header`, the clearing twin of
  `session_marker_header`, which `session_clear_headers` uses too. That one response is sent
  `Cache-Control: no-store, private`; a visitor without the marker gets no Set-Cookie and a
  cached public page keeps its own Cache-Control. A session refused only as stale (SM1381)
  keeps its marker for its renewal (`_session_renew_verdict`, split out of
  `_session_renewal`, which still answers as before). The HttpOnly session cookie is left
  alone (t/integration/720, t/unit/odoo/135).
: SM1435 (n812). The Groups page's text for `settle_odoo_writes` names where the panel is, the
  Unknown Odoo writes page linked from its card on Extensions - configure; the Odoo
  declaration is the one source and a test holds the phrase equal in `grants`, `unlocks` and
  the capability map (t/unit/extensions/612). The Address profiles page, the CLI help, the
  MCP descriptions and the docs say to choose an existing profile; the users tool's statement
  count in the bench baseline moves from 4344 to 4348.
: SM1437 (n814). Output of `lazysite check` and `lazysite repair`, which reads and writes
  nothing new. The page check (`_public_page_set_listing` and `scan_pages`, which take an
  optional hash of what they could not read) names each directory it could not open and each
  page it left out, with the user it ran as, reports a WARN and does not print the "ok" line;
  run as a user who cannot open a directory it said "0 public page(s), each with a title and
  a description of its own" about a site with 17 undescribed pages (t/tools/582, ruling 206).
  The `/docs` shadow check runs for the primary's content root and each declared
  `content_root`, naming the domain on its line (t/tools/583). `check --fix` prints
  `--fix: nothing to change` when it changed nothing (t/tools/584), and `repair` says
  "nothing to repair" when it applied no change (t/tools/585).
: The record, not the code. This walk stamps OBLIGATIONS.md and TECHNICAL-FILE.md 0.16.11,
  channel beta, and adds docs/architecture/security.md's 0.16.11 section; it changes no
  engine file.

threat delta
: None of the four triggers fired. The questions are these.
: SM1430, Spoofing: the marker is display only and carries no authority. A request that
  sets one by hand gets, at most, a response clearing it. The page script's "Sign out" was
  drawn from the marker alone, so it showed a state the session no longer had; the HttpOnly
  cookie, verified on every request, stays the gate and is not touched. The server now reads
  the marker once, to clear it, never to admit anyone. Where the identity reader cannot answer
  (`_request_identity` returns no answer), nothing is cleared: unknown is not signed out.
: SM1430, Denial of service and cache: the response that clears the marker is not stored, and
  a visitor without the marker gets no Set-Cookie, so no cached public page loses its
  cacheability. The cost is one identity read on a request that carries the marker and no
  session, which a request with a valid session already pays.
: SM1435 (wording): none. A page's text and a test.
: SM1437, a finding the check did not make, narrowed: a check that could not
  read part of the site now says so and does not print ok, and names the unread paths and the
  user it ran as, so an operator is not told a site is clean over pages the check never saw. This
  is a hardening of what the check reports, not of what the engine does: no request path, store,
  rule or credential changes. The paths and the user's name it prints go to the person running
  the check, who can already list them. The shadow check's wider reach reads the `.md` files
  under each declared content root's `docs/` directory, as it read the primary's, and compares
  them with the engine's own copies (the same `find_noting` walk the primary's check used, over
  more roots). None of the four ADR 0007 triggers fires.

controls
: SM1430: t/integration/720 (plain CGI through the wrapper and the pool's worker: a revoked
  session, an unknown account and a marker alone each clear it; a live session keeps it; no
  cookies, and a revoked cookie without the marker, get no Set-Cookie and keep
  `public, max-age`, fresh and cached) and t/unit/odoo/135 (a stale Odoo session keeps its
  marker, and clears once Odoo has ended it). SM1435 wording: t/unit/extensions/612. SM1437:
  t/tools/582 (an unreadable directory is named and the ok line is not printed), 583 (a
  shadow in a declared content root is named with its domain), 584 and 585 (the two
  summaries).

residual risk
: SM1430: the marker is still not an authority, and a browser that never loads a page keeps
  it until it does. A provider session refused as stale keeps its marker until its renewal
  succeeds or the provider ends the session, as designed.

verdict : accepted, confirmed by the release manager on 2026-11-11 (ruling 237). No trigger fired; recorded because
  every page response now reads the signed-in identity once when the marker is present, and
  one response's cache header changes. 0.16.11 is the beta (ruling 236) and is not
  security-critical: no change in it fixes a known vulnerability (SM1435 is a hardening,
  its own entry above). It is the release the stable promotion is drawn from; the feature
  freeze (ruling 228) starts at this cut.

### 2026-11-11 - SM1439 (PENDING): a full restore gives a site that serves

Assessment drafted by the developer agent (n820, with the 0.16.12 compliance walk, SM1441); confirmed by the release manager on 11 Nov 2026 (ruling 243). Ruling 239 (the release manager, 2026-11-11) makes `install.pl --restore-full` the whole procedure after the SM1438 rehearsal found it left a site that could not serve.

what changed
: Before, `--restore-full` extracted the backup's docroot and stopped. The restored site had no
  cgi-bin entry points and no serving group, and the command ended on "Check file
  ownership/permissions on the target host". It now does the work an install does: it lays the
  engine's entry points (the cgi-bin scripts, and the lib, tools and extensions beside the
  docroot) from the release it runs, by the plan and `execute_plan` that provision uses, narrowed
  to the engine's entries (`is_engine_entry`); links the extension endpoints
  (`link_extension_endpoints`); after the extraction creates the runtime paths and applies the
  group and modes (`apply_site_modes`, split out of `post_install_steps` so an install and a
  restore run the same code); rewrites `.install-state.json` with `write_state`; and ends with the
  health check (exit 4 when the site is not serviceable yet). It takes `--cgibin`, required as
  provision requires it, and `--serving-group`. `lazysite backups --restore-full` passes both
  and carries the exit status. When the engine cannot be laid (no `--cgibin`, no release manifest,
  an unwritable cgi-bin) it refuses before extracting anything and names the command to run
  (ruling 206).

threat delta
: The trust boundary is the one install and restore already had, and it is unchanged: a full
  backup carries the auth secrets (the session signing secret, password hashes, TOTP seeds), so
  `--restore-full` is a system-user operation on the host, in the installer and the CLI, and is
  not in the manager UI or any network door. What the restore trusts is the tarball the operator
  names and the release they unpacked, as an install trusts its payload.
: What now comes from the release, never the tarball: every file of code the restore writes (the
  cgi-bin entry points, the lib, tools and extensions beside the docroot, the extension endpoint
  links); every mode and group it sets (the manifest's runtime files, the store modes 0660 and
  02770 and 0640, the setgid bit on `lazysite/`, the runtime paths), since the extraction passes
  `--no-same-owner` and `--no-same-permissions` and takes no mode or owner from the archive; and
  the group (`--serving-group`, the operator's word). What comes from the tarball is data: the
  docroot's content and its `lazysite/` tree (stores, auth secrets, conf, templates, themes), the
  domain rewritten by `--domain`, and, in `.install-state.json`, the backup's entries for the
  seed and content files, its `once` list, its `dirs_left` and its starter mark. The state's
  engine entries and version are the release's (`write_state` over the backup's), so a later
  upgrade does not read the laid engine as operator-edited. The `once` list and the starter mark
  from the tarball decide which one-time upgrade steps a later upgrade runs; a list that says too
  much skips a step, and `lazysite check` and the upgrade are what name it.
: A backup whose `lazysite/` (or its `auth/` or `forms/`) is a symlink is refused (ruling 206).
  `apply_site_modes` adds group-write and setgid to `lazysite/` (a `chmod` that follows a link),
  and `align_ownership`, when run as root, starts its walk at `lazysite/`, so a link would carry
  the mode and the owner to its target. The restore reads the archive's own listing first
  (`linked_site_dir`) and refuses, before it makes the docroot, lays the engine or extracts
  anything, naming the link and saying "Nothing was changed". Found at the walk: the
  `create_runtime_paths` refusal of a symlinked directory already stopped the restore before the
  mode and ownership steps, but only after the docroot was made, the cgi-bin laid and the tree
  extracted; the listing check refuses before any of that. Every other mode and ownership step
  skips a symlink (`-l`).
: No ADR 0007 trigger fires. No new interface (two flags on an existing system-user command, no
  listener and no network), no new sign-in method, no new dependency (the code is the installer's
  own), and no new processing of restricted data: the same backup is restored as before. The
  restore writes more than it did (code and modes), all from the release.

controls
: t/tools/628 (provisions a scratch site, takes a full backup, destroys the site, restores onto a
  new docroot with `--serving-group`, and runs the check: no failures, the three entry points
  present; fails on the code before the change). t/tools/03-install-pl.t and t/lint/149 follow
  the new flags and the single naming of the install verb. A restore that cannot lay the engine
  refuses before it extracts (no half-restored docroot); the engine is laid by `execute_plan`,
  which refuses a symlinked destination (`_refuse_symlink`); a backup holding `lazysite/`, `lazysite/auth` or
  `lazysite/forms` as a symlink is refused before anything is made (t/tools/628, its last
  subtest); the extraction's member vetting
  (`..`), `--no-same-owner` and `--no-same-permissions` are unchanged (SM268 H16).

residual risk
: A restore run as root onto a docroot whose
  owner is not the web server's group relies on `--serving-group` being named; the health check
  at the end says when it was not. The backup is still written inside the docroot it backs up
  (SM602, ruling 240: after stable), so a restore needs a copy kept off the box.

verdict : accepted, confirmed by the release manager on 11 Nov 2026 (ruling 243). A repair of a restore that left a
  site unable to serve, found in the field pass (SM1438, ruling 239); not a fix to a
  vulnerability. No trigger fires. 0.16.12 is the second beta and is not security-critical.

### 2026-11-11 - SM1440 (PENDING): refusals name the user to run as, and the check says ok only about what it read

Assessment drafted by the developer agent (n820, with the 0.16.12 compliance walk, SM1441); confirmed by the release manager on 11 Nov 2026 (ruling 243).

what changed
: Messages and check text, and one refusal. A root refusal of `lazysite acl set`, and of the
  handlers tool, names the unix user that owns `lazysite/auth/` (`Lazysite::Util::path_owner_name`)
  and spells the command with it. A refusal for a store the process cannot read (`acl set`, the
  address-profile refusals of the users tool, the manager's profile list and its address-limit
  setting) appends `Lazysite::Util::unreadable_note`: on the CLI, the user it ran as, the user that owns the
  file, and the command to run as that owner; through a web door (the manager API, MCP) it says
  "the web server's user" and "the owner of the file", names no unix user, and advises running
  the command on the host as that owner (ruling 243; the one switch is `Lazysite::Util::web_door`,
  a request environment); empty when the file opens. `lazysite check` does not
  print its two address "ok" lines when a store they read could not be read: it warns, naming the
  file, the user and the owner. The "re-run with --fix" hint shows only when `--fix` has a repair
  to apply (`fix_available`). All of that is wording and which line is printed; no gate moves.
: The one behaviour change: `group-settings-set` with `addresses`, `addresses_deny` or
  `address_limit` on a group that does not exist is refused ("The group 'X' does not exist ...
  Nothing was changed"), before its profiles are read. Before, a missing profile was named; and
  where the profile existed, a settings record was written for a group nothing held, so a limit
  could be laid for a group created later. A group counts as existing when it has members or a
  settings record. The refusal is the operator's (a sysop only, as before), writes nothing, and
  narrows what the tool accepts.

threat delta
: Information disclosure, narrowed. The release manager ruled (ruling 243) that a refusal shown
  through a web door names no unix user, so the notes do not widen what a signed-in manager or an
  MCP token learns. Through the manager API and MCP (`acls_write_refusal`, reached by `acl-set` and
  `set_permissions`; the manager's address-profile list and address-limit setting; the users tool
  as the manager API runs it) the text says "the web server's user" and "the owner of the file",
  and the advice is to run the command on the host as that owner. The unix users are named only by
  the CLI tools (`lazysite acl`, the handlers tool, the users tool, `lazysite check`), to the
  person who ran them and who can run `ls` on the same path. `lazysite check`'s address fault
  lines (`Lazysite::Auth::AddressRefs`) go through the same switch (`unreadable_clause`).
: The refusals keep their meaning: the same stores are refused and the same text says "Nothing
  was changed". The check's change is that it says less (it does not say ok about what it did
  not read), as SM1437 did for pages. The group refusal is a tightening of one write path, and
  needs no new capability. No ADR 0007 trigger fires: no new interface, sign-in method or
  dependency, and no new processing of restricted data.

controls
: t/tools/634 (a refusal through a web door, the users tool as the manager API runs it and the access-rule writer, names no unix user; it fails on the code before, where the name is in both), 630 (a root refusal names the owner and spells the command with it), 631 (the check
  prints no ok about an unreadable store, and names the file, the user and the owner), 632 (no
  `--fix` hint with nothing to fix) and 633 (a missing group is named before a missing profile, and
  no group record is made; a group that exists still gets the missing-profile refusal); each
  fails on the code before the change. t/unit/users/548 and t/unit/users/60 make their groups with
  `group-create`, which they had called through a verb that does not exist.

residual risk
: A message is not a control, and the operator may read "run as OWNER" and use `sudo` on a host
  where that user has no login; the check's wording still names the repair. A limit laid for a
  group before it is created now needs the group first (`group-create`).

verdict : accepted, confirmed by the release manager on 11 Nov 2026 (ruling 243). Wording of refusals and of the check,
  with one write path narrowed. No trigger fires. 0.16.12 is the second beta and is not
  security-critical.

### 2026-11-11 - SM1438, SM1439, SM1440 (0.16.12): the second beta, with no trigger

Assessment drafted by the developer agent at the 0.16.12 compliance walk (SM1441); confirmed by the release manager on 11 Nov 2026 (ruling 243). 0.16.12 is the second **beta** (ruling 242): cut with `--beta` from 0.16.11 plus the field-pass fixes, n816 (SM1438), n817 (SM1439) and n818 (SM1440), the code 0.17.0 is promoted from (rulings 227, 242). The feature freeze (ruling 228) holds: only fixes land. The walk read the CHANGELOG's `## Unreleased` section and `git log b050272f9..2920a8f8a` (10 commits). SM1439 and SM1440 have their own entries above. The rest moves no control. Each change was checked against the code it names, and none of ADR 0007's four triggers (new interface, sign-in method, dependency, processing of restricted data) fires.

what changed
: SM1438 (n816). The restore rehearsal record of 11 Nov 2026 in docs/RELIABILITY.md and its
  filing: a full cycle against the shipped 0.16.11 tarball, 91 ms, content, auth store and conf
  intact, and the gap SM1439 closes (no cgi-bin entry points, no serving group). Docs only; it
  changes no engine file. The OBLIGATIONS restore-rehearsal row stays OPEN: the rehearsal is rerun
  on the shipped 0.16.12 tarball and the release manager confirms it (rulings 241, 242).
: SM1439 (n817). `install.pl --restore-full` lays the engine, applies the serving group and the
  modes, writes the install state and ends with the health check (ruling 239). Its own entry above:
  a system-user operation on the host, the code and the modes from the release and the data from
  the tarball; no trigger.
: SM1440 (n818). Refusals name the unix user to run as; the check says ok only about what it
  read; no `--fix` hint with nothing to fix; a missing group is named before a missing profile; a
  `group-settings-set` address key on a group that does not exist is refused. Its own entry above:
  the one behaviour change is that refusal; no trigger.
: The record, not the code. This walk stamps OBLIGATIONS.md and TECHNICAL-FILE.md 0.16.12, channel
  beta, and adds docs/architecture/security.md's 0.16.12 section; it changes no engine file.

threat delta
: None of the four triggers fired. SM1438: none, a record. SM1439: Elevation of privilege and
  Tampering, assessed in its entry: the code and modes come from the release; the tarball supplies
  data, the same data as before; the symlinked `lazysite/` found at the walk is refused before anything is changed.
  SM1440: Information disclosure, narrowed in its entry (ruling 243: a web door names no unix user);
  the group refusal narrows one write path.

controls
: SM1439: t/tools/628. SM1440: t/tools/630 to 634. SM1438: none, a record. One STRIDE row was added
  at this walk (the full restore), and no trust boundary changed.

residual risk
: As each entry says. The restore is rerun on the shipped 0.16.12 tarball before 0.17.0 (ruling 242).

verdict : accepted, confirmed by the release manager on 11 Nov 2026 (ruling 243). No trigger fired. 0.16.12 is the second
  beta (ruling 242) and is not security-critical: no change in it fixes a known vulnerability (SM1439
  repairs a restore that left a site unable to serve, SM1440 is wording and one tightened write).
  It is the release the stable promotion is drawn from; the feature freeze (ruling 228) holds.

### 2026-11-12 - SM1446 (PENDING): a backup that did not finish is never listed as a backup

Assessment drafted by the developer agent (n824), finished at the 0.17.0 compliance walk (SM1448); confirmed by the release manager on 12 Nov 2026 (ruling 251), with its residual accepted as written (two starts in the same instant can both pass the one-at-a-time check; a worker past six hours stops counting as in progress).

what changed
: `Manager::Backups::action_backup_list` lists an empty claim, and a file with no sha256 beside
  it whose gzip stream fails `gzip -t`, under `unfinished` instead of `backups`; the per-domain
  filter of `backup-list` applies to both. `backup-restore`, site-package apply and
  `install.pl --restore-full` refuse such a file by name, before a safety snapshot or anything is
  laid. While tar runs, TERM, INT and HUP stop tar, remove the claim and the staging directory and
  re-raise. The manager API writes a `started` audit row naming the file before tar runs; the
  outcome row names the file, and a full backup's target is `full`. `lazysite check` names each
  unfinished backup and `.stage-*` directory. The Backups page shows the outcome and the
  unfinished list, with a Delete through the existing `backup-delete` and `site-backup-delete`.
: Ruling 248: a full backup runs in a DETACHED WORKER. `backup-create&scope=full` claims the
  name, forks twice and calls setsid (`Lazysite::Util::detach`, shared with the registry
  rebuild), and answers at once with `in_progress`. The worker is a copy of the manager API
  process, so it runs as the same unix user the manager runs as (the CGI's or the pool's; it gains
  nothing), with stdin, stdout and stderr on /dev/null and descriptors 3-63 closed, in its own
  session, so the request's end, the relay's TERM/KILL and the web server's kill do not reach it.
  It does one thing - `action_backup_create` on the claimed name, then the outcome audit row -
  and ends with `_exit`; it lives as long as the tar does, which nothing bounds but the size of
  the tree. A `.<name>.pid` marker (pid, start time) beside the claim says it is in progress; the
  listing trusts it only while that pid is alive and for under six hours. Restore and
  backup-delete refuse a backup in progress (409).
: Who, how long, how many. WHO: the unix user the manager API runs as, the same process image
  continued after the request; the worker's account for the trail is the requesting account's,
  and it takes no input after it starts. HOW LONG: as long as tar runs. The page and `backup-list`
  call it in progress for at most six hours; after that, if the pid still lives, it is listed as
  unfinished (and a later full backup may start) while the worker goes on, and a worker that
  ends later removes its marker and is listed as a backup as soon as its sha256 is there. HOW
  MANY: one full backup at a time per instance. `action_backup_start` looks for a live marker
  beside a claim of the same kind before it claims a name, and refuses with kind `in-progress`
  (409) naming the file and the time it started.

threat delta
: Repudiation, narrowed: a backup started and never finished now has a trail row; before, a
  killed request left none. Tampering and integrity: an empty or cut-off archive is no longer
  offered as a backup or restored, which closes a partial restore from a file the operator took
  for whole. No new action, capability, interface or dependency (`gzip` was already run by the
  backup path); the deletes are the existing actions under their existing checks. No ADR 0007
  trigger fires.
: The worker (ruling 248) is the request's own code and identity continued after the request:
  it adds no interface, reads no input after the request, and its effects are those the request
  had - one archive and its digest in `lazysite/backups/`, two trail rows. Denial of service:
  each full backup started is one tar running to completion, where a killed request stopped its
  tar or left it orphaned; starting them is manage_config (cookie) only, as before, and a
  second full backup is refused while one is in progress (a live marker under six hours old;
  kind in-progress, 409, naming the running one), so one runs at a time per instance.
  Repudiation: the start and outcome rows are written by the worker as the requesting account,
  so a backup is attributed to who asked.

controls
: t/unit/manager/975 (listing, restore and apply refusal, TERM and KILL mid-tar, the start and
  outcome rows), 976 (the page), t/tools/645 (the check) and 646 (`--restore-full`); each fails
  on 3d869ef6e. t/unit/manager/977 (the detached worker: answered in progress, listed in
  progress, finished with a verified sha256 and its own two trail rows; a KILLed worker and a
  stale marker are unfinished) fails on de7843a65; its one-at-a-time refusal fails on 13a0693a9.

residual risk
: A KILL still leaves the empty claim, and a tar that outlives its request can leave a staging
  directory; both are reported, not removed, since only the operator knows that no backup is
  running. One full backup runs at a time, with one residual: the check that refuses a second
  start reads the markers and the claim follows it, with no lock between, so two starts in the
  same instant (two requests, or two managers pressing the button together) can both pass it and
  two tars run at once. Each has its own name, marker, digest and trail rows, so nothing is lost
  or mixed; the cost is the one the check exists to avoid, two reads of the same tree, and the
  Backups page lists both. A lock would close it and is not built (ruling 248 asked for no new
  setting; the simpler way did not need one). Nothing bounds how long one runs but the tree, and
  past six hours a still-running worker is no longer counted, so a start then is not refused;
  retention (SM268 03-F11) still bounds how many are kept. A worker's
  log lines reach no error log (its stderr is /dev/null), only the syslog forwarding where it is
  configured: its outcome is the trail row.

ADR 0007 triggers: none fires. The detached worker is the request's own code and identity continued
  after it, so it is no new interface; no sign-in method, no dependency (`gzip` and `tar` were
  already run by the backup path) and no new processing of restricted data (the archive is what
  `backup-create` always wrote, to the same place, under the same mode).

verdict : accepted, confirmed by the release manager on 12 Nov 2026 (ruling 251). A field-pass fix (rulings 206, 227,
  228, 248); not security-critical. No trigger fires. The residual (two starts in the same
  instant can both pass the check; a worker past six hours stops counting) is accepted as written.

### 2026-11-12 - SM1444 (PENDING): the bad-URL blocker counts probes for credential files

Assessment drafted by the developer agent (n823, with the 0.17.0 compliance walk, SM1448); confirmed by the release manager on 12 Nov 2026 (ruling 251). Ruling 245 (the release manager, 2026-11-12) took one request (R3) into 0.17.0 as a field-pass hardening, dotfile secrets only.

what changed
: The built-in pattern list of the bad-URL auto-blocker (`Lazysite::BadUrl`, SM128) gains paths
  no lazysite site serves and scanners fish for credentials: the dot-directories `/.docker/`,
  `/.claude/`, `/.cursor/`, `/.kube/`, `/.azure/`, `/.vscode/`, `/.idea/`, `/.terraform/` and
  `/.gnupg/`, `appsettings.json` (and `appsettings.ENV.json`), `aws-exports.js`, and
  `/wp-json/batch`. The stats extension's noise set (`extensions/stats.pl`) gains the same block
  but for `wp-json/batch`, so the two lists stay in step (t/tools/640 compares them). `/app.js` and
  `/app.config.js` are left out on purpose: a real site can serve them. A request for one of these
  paths is counted as a bad URL, and an address that reaches the threshold in the window is
  blocked, exactly as `/.env` always was. `bad_url_extra` still adds to the list, a real file is
  still spared (`site_has_file`), and the loopback exemption and `bad_url_exempt` are unchanged.
  No setting, tool or page is added.

threat delta
: A hardening of a default list, and the only direction it moves a control is towards counting
  more. Denial of service, by false positive: a visitor who requests one of these paths on a site
  that does not serve it is counted; the visitor who does so deliberately several times in the
  window is blocked, as for `/.env`. A path a site really serves is spared by the real-file
  test, and `bad_url_extra` is the site's own addition, not its removal. Information disclosure,
  narrowed: a scanner's session of credential-file probes now reaches the threshold instead of
  staying under it (the answer to each such request is the same 404 as before). No new
  interface, capability, input or output, and no ADR 0007 trigger fires: no new interface,
  sign-in method or dependency, and no new processing of restricted data (the block store keeps
  the same address, count and time).

controls
: t/tools/640: each new path counts as a bad URL, and `/app.js`, `/app.config.js`, an ordinary
  page and look-alike names do not; `bad_url_extra` adds beside the built-ins; four of the paths
  block an address through the guard at threshold 1 and `/app.js` blocks nobody; the stats block
  equals the blocker's. 23 of its 39 assertions fail on 299a10408 (the commit before the change).

residual risk
: An address shared by many people (a school, a mobile carrier's NAT) is blocked if one of them
  trips the threshold; that is the blocker's existing trade-off, not widened by a pattern a
  person does not type by accident. The list is a signature list: a scanner that asks for a path
  not on it is not counted. The owner's other requests (an agent adding patterns, an agent seeing
  blocked addresses, a built-in pattern edited or switched off) are SM1445, for 0.17.x.

verdict : accepted, confirmed by the release manager on 12 Nov 2026 (ruling 251). A hardening, no trigger. A field-pass hardening (ruling 245),
  not security-critical: no known vulnerability is fixed.

### 2026-11-12 - SM1447 (PENDING): a refusal names the user who can run the command, and the check says what it spells

Assessment drafted by the developer agent (n825, with the 0.17.0 compliance walk, SM1448); confirmed by the release manager on 12 Nov 2026 (ruling 251). A field-pass fix from the 0.16.12 edge pass.

what changed
: Messages and check text. On a Hestia host `lazysite/auth/` is owned by one user and the store
  files in it by the web server's, so the user SM1440 named (the directory's owner) was the one
  user for whom the command failed. `Lazysite::Util::store_run_as` names the owner of the store
  files the command reads and writes (each owner, where they differ), and `lazysite acl`, the
  handlers tool, `lazysite check` and the users tool use it. The address-profile refusal of a
  rule and of a page appends the note SM1440 added (`Lazysite::Auth::AddressProfiles::fault_note`),
  which names the user that ran, the file's owner and the user to run as. The upgrade's ADDRESS
  PROFILES line says it could not check an unread directory, names its owner and the rerun, and
  no longer says calls are false. `lazysite check` prints no ok line for a walk that could not read
  part of the tree (the form patterns, protected content, the template cache, ownership, content
  history, content provenance, theme assets, the asset mirror) and warns, naming the user who owns
  what was not read. Every remedy the check prints spells the command through `cli_spelling`, never
  a bare `lazysite`. A refusal shown through a web door still names no unix user (ruling 243): the
  one switch is still `Lazysite::Util::web_door`.
: The one behaviour change, and it is a diagnostic: when `acls.json` does not decode, the page
  walk that `lazysite check` makes (`scan_pages` in the processor's registries) now records the
  store as unread, so the check warns instead of printing "0 public page(s)" about a site whose
  pages the rules hid. Nothing a visitor or a writer sees changes: `_registry_hidden` already
  governed every page on a store that would not load (fail closed, ruling 206), and the walk is
  the check's own. No write path, refusal or gate moves. The detach helper moved from the registry
  rebuild into `Lazysite::Util` with SM1446, unchanged in effect.

threat delta
: Information disclosure, held at ruling 243. The unix names are printed by the CLI tools and
  the check to the person who ran them, and who can run `ls` on the same path; the web doors
  (the manager API, MCP) still say "the web server's user" and "the owner of the file". The note
  now names the owner of each file where owners differ, which is the file's owner and a
  name the same `ls` shows. Repudiation and operability, improved: advice that sent an operator to
  the user for whom the command failed is replaced by advice that names a user who can run it,
  and the check no longer says ok about a tree it did not read (as SM1437 and SM1440 did for
  pages and addresses). No ADR 0007 trigger fires: no interface, sign-in method, dependency or
  new processing of restricted data.

controls
: t/tools/650 (the helper and the three tools, with different real owners), 651 (the profile
  refusal names the file's owner and the user to run as), 652 (the check prints no ok for a
  tree it did not walk, and the page check says when `acls.json` would not load), 653 (every piece
  of advice is spelled through `cli_spelling`), t/tools/331 (the upgrade's words) and 645's, 108's,
  126's, 295's, 336's and 582's expectations of the remedy and the command as the check now spells
  them; each new test names in its header the change that makes it fail (a sabotage note).

residual risk
: A message is not a control: an operator may follow "run as OWNER" on a host where that user
  has no login. When the store files have different owners no one user can change them all, and
  the text says so and names each; `lazysite check` names the fix.

verdict : accepted, confirmed by the release manager on 12 Nov 2026 (ruling 251). Messages and check text, with one diagnostic made honest. No
  trigger. A field-pass fix (rulings 206, 227, 228), not security-critical.

### 2026-11-12 - SM1442-SM1447 (0.17.0): the stable, promoted from 0.16.12 with the field-pass fixes, with no trigger

Assessment drafted by the developer agent at the 0.17.0 compliance walk (SM1448); confirmed by the release manager on 12 Nov 2026 (ruling 251). 0.17.0 is the first **stable** since 0.16.0, cut with `--final` (rulings 227, 242). It is the stable promotion of the 0.16.12 beta: the 0.16.12 code plus only the fixes of the 0.16.11 and 0.16.12 field passes, and it carries everything since 0.16.0, 0.16.1 to 0.16.12, each of which has its own register entries. The feature freeze (ruling 228) ends with this cut. The walk read the CHANGELOG's `## Unreleased` section and `git log 930e7f32a..f02c7cbb0` (19 commits: SM1442 on n821, SM1443 on n822, SM1444 and SM1445 on n823, SM1446 on n824, SM1447 on n825), stacked on the 0.16.12 release commit 930e7f32a. SM1444, SM1446 and SM1447 have their own entries above. The rest moves no control. Each change was checked against the code it names, and none of ADR 0007's four triggers (new interface, sign-in method, dependency, processing of restricted data) fires.

what changed
: SM1442 (n821). t/tools/158 proves a killed cover is not a test failure in a fraction of the
  time. Test only; no shipped file changes.
: SM1443 (n822). The restore rehearsal rerun on the shipped 0.16.12 tarball: one `install.pl
  --restore-full` command, 743 ms, content, auth store, conf, the three cgi-bin entry points and
  the 0.16.12 install state present, `lazysite check --group` 0 failures. The release manager
  confirmed it on 12 Nov 2026 (ruling 247) as the 0.17.0 stable cycle's rehearsal and the
  obligations row closed. A record in docs/RELIABILITY.md; no shipped file changes.
: SM1444 (n823). The bad-URL blocker counts probes for credential files (ruling 245). Its own
  entry above: a hardening of a default list, no trigger.
: SM1445 (n823). Filed for 0.17.x (ruling 246): an agent adding blocker patterns, an agent seeing
  blocked addresses and a built-in pattern edited or switched off. No code.
: SM1446 (n824). An unfinished backup is never listed or restored, and a full backup runs
  detached, one at a time (ruling 248). Its own entry above: the request's own code and identity
  continued, no new interface, one residual (two starts in the same instant).
: SM1447 (n825). Refusals name the user who can run the command, and the check says ok only
  about what it read. Its own entry above: messages and check text, no trigger.
: The promotion. 0.17.0 adds no feature to 0.16.12. A site on the stable line (0.16.0) takes
  0.16.1 to 0.16.12 in one step. Their register entries stand as confirmed (the release manager,
  rulings 65, 93, 127, 142, 149, 177, 182, 225, 226, 233, 237 and 243). Two of the releases it
  passes carry fixes a stable site has not had: 0.16.2 (SM1303, a theme archive could plant a
  link in the served asset mirror) was cut security-critical, so `upgrade --all --force-security`
  already pushed it past every site's channel; 0.16.3 (SM1308, SM1309) owes no notice or advisory
  (ruling 94). No change since 0.16.12 fixes a known vulnerability, so 0.17.0 is not cut with
  `--security-critical`.
: The record, not the code. This walk stamps OBLIGATIONS.md and TECHNICAL-FILE.md 0.17.0, channel
  stable, restamps the unsigned draft Declaration of Conformity to 0.17.0, and adds
  docs/architecture/security.md's 0.17.0 section and one STRIDE row (the detached backup worker);
  it changes no engine file.

threat delta
: None of the four triggers fired. SM1442, SM1443, SM1445: none, a test, a record and a filing.
  SM1444: a hardening, assessed in its entry. SM1446: Repudiation and Tampering narrowed, Denial
  of service assessed (a detached worker, one at a time), in its entry. SM1447: Information
  disclosure held at ruling 243, in its entry. The stable channel adds no threat: it is the
  channel a site already on stable takes, and the support period (five years from 0.7.0) is
  unchanged.

controls
: SM1442: the test itself. SM1444: t/tools/640. SM1446: t/unit/manager/975 to 977, t/tools/645,
  646. SM1447: t/tools/650 to 653. SM1443, SM1445: none, a record and a filing. One STRIDE row was
  added at this walk (the detached backup worker), and no trust boundary changed.

residual risk
: As each entry says. The Declaration of Conformity is an unsigned draft, advisory on stable and
  blocking at the certified cut (ADR 0010); the bench baseline (captured 2026-09-30) is
  re-captured on a quiet host after the 0.17.0 cut, at the release manager's chosen moment and before the certified cut it blocks (ruling 250). The 0.17.0 stable is not the beginning of general-availability marketing in ADR 0007's waiver (ruling 249), so the first third-party penetration test stays due by 31 Dec 2026. SM602 (the full backup is written inside the
  docroot it backs up) stands for 0.17.x (ruling 240).

verdict : accepted, confirmed by the release manager on 12 Nov 2026 (ruling 251). No trigger fired. 0.17.0 is the stable (ruling 227), promoted
  from the 0.16.12 beta with only the fixes of the 0.16.11 and 0.16.12 field passes (rulings
  227, 242), and is not security-critical: no change in it since 0.16.12 fixes a known
  vulnerability. The feature freeze (ruling 228) ends with the cut.

### 2026-11-16 - SM1455 (PENDING): the bad-URL guard reads the request's path behind Apache

Assessment drafted by the developer agent; confirmed by the release manager on 16 Nov 2026 (ruling 261). A fix for 0.17.1 (stable), found on the 0.17.0 field walk (T3.1).

what changed
: `lazysite-auth.pl` took its path from `REDIRECT_URL`, else `/`. Apache sets `REDIRECT_URL` only
  on an internal redirect. Run against a real Apache 2.4 with the Hestia template's two routes
  into the wrapper, the SM797 source-type `RewriteRule ... [PT]` and `FallbackResource`, it is
  unset on both and `REQUEST_URI` carries the path. The bad-URL guard (SM128) therefore asked
  whether `/` is a probe, for every request: eleven requests for `/wp-login.php` from one address
  were all answered 404, and no hit file was written. The wrapper's path is now `REDIRECT_URL`,
  else `REQUEST_URI` with its query removed, else `/`, the precedence the pool's front door and
  the processor already had. The line is the one change; the other uses of the path in the
  wrapper are its log lines.

threat delta
: What was believed on and was off: the blocker (SM128, on by default) did not count a probe
  that reached a site through the auth wrapper behind Apache. The line predates the blocker
  (it dates from 2026-04-18; SM128 shipped in 0.5.41), so the blocker never counted such a
  probe on those routes. Not exposed: access rules, which the processor decides from the path
  it reads correctly, so no page, file or area was reachable that a rule closed. The cost was
  Denial of service, narrowed less than documented: a scanner's session stayed under the
  threshold. The fix moves the control towards counting what it was meant to count, so the
  false-positive surface (a visitor who requests probe paths several times is blocked) is the
  documented one and now real. A real file is still spared and the loopback exemption and
  `bad_url_exempt` are unchanged. No new interface, sign-in method or dependency, and no new
  restricted data (the block store keeps the same address, count and time): no ADR 0007
  trigger fires.

controls
: t/integration/732 runs real Apache with the template's two routing rules read out of
  `installers/hestia/lazysite-cgi.tpl`, the real wrapper and the real processor, at
  `bad_url_threshold: 3`: probes of `/wp-login.php` (the rewrite) and `/.kube/config`
  (FallbackResource) are each refused at the threshold, the address is then refused for a
  normal page, and a fresh address is served. It fails on the unfixed line (the third and
  fourth subtests). t/integration/14 sends REQUEST_URI, with a query, where Apache would not
  set REDIRECT_URL, and keeps one REDIRECT_URL case (an internal redirect); its first two
  assertions fail on the unfixed line.

residual risk
: A site whose address rules leave `trusted_proxies` unset behind a front end still counts the
  front end's address (SM1321, as recorded). Sites that were scanned before the fix start
  counting from the upgrade.

verdict
: accepted, confirmed by the release manager on 16 Nov 2026 (ruling 261). A stable patch; no trigger fires.

### 2026-11-17 - SM1459 (PENDING): a refused provider sign-in names its cause, and the rest of 0.17.3

Assessment drafted by the developer agent for 0.17.3's cut; confirmed by the release manager on 17 Nov 2026 (ruling 279). 0.17.3 is an **edge** cut from main after the 0.17.2 stable patch, not security-critical. The walk read the CHANGELOG's `## Unreleased` section and `git diff v0.17.1 main`. SM1459 is the one change in the auth area and has the weight of this entry; the rest is named under it. Each change was checked against the code it names, and none of ADR 0007's four triggers (new interface, sign-in method, dependency, processing of restricted data) fires.

what changed
: SM1459. `Lazysite::Auth::Session::mint_provider_session` refuses for four reasons: the
  provider is not usable (not in the extensions index, the index built by an older engine, the
  extension or one it requires switched off), the login is not a session's, there is no usable
  auth secret, the session registry cannot be written. Until now every refusal was `return ()`,
  silent in the log, and the Odoo extension answered all of them with one fixed sentence. Each
  refusal now leaves one WARN line in the event log (the provider, the cause, and the path and
  the remedy where there are any), and the caller may pass `refusal => \$why` to receive a
  sentence naming the cause class and what to do. The Odoo extension's 503 and the OpenID
  Connect callback's 503 carry that sentence. `Hooks::identity_provider_absence` and
  `rebuild_index_command` are the two new read-only helpers behind it, and `lazysite check`
  warns when the extensions index was built by an older engine than the one running, with the
  rebuild command. What decides whether a session is made is unchanged: the same conditions
  refuse, in the same order, and the return value of `mint_provider_session` is the same.
: SM1458. The check's advice for a walk that could not read part of the store names the owner of
  what it could not read and never the user running it, spells the command through
  `cli_spelling` (moved into `Lazysite::Util`), and says root once. Text and a helper; no
  decision, rule or write path moves.
: SM1457 and SM1453. The deploy's rollout report and the probe's cache verdict: tools and
  their reporting, run by the operator as the site's user; no served path. SM1454 (R3, R6) and
  SM1449 (R1, R3): release and gate tooling (the lab suite runner, the patch's records, the
  suite-pass record, the coverage groups); nothing a site runs. SM1452: one test. Filings.

threat delta
: SM1459, Information disclosure, the one question. A person who finished a provider sign-in
  (Odoo, OpenID Connect) and was refused now reads a sentence that names the cause class: the
  provider's extension is switched off, the extensions index is stale, the site has no auth
  secret, the registry cannot be written. That is the site's configuration state, told to a
  person who holds a valid account at the site's identity provider, on the page they were
  already shown a 503. The sentence carries no path, no secret and no `$!` text (the unit test
  asserts that it names no path); the path, the system error and the remedy command go only to the event log,
  which an operator reads. The residual is the class itself, which tells a visitor the site is
  misconfigured, not how to reach anything. Repudiation and operability, improved: a refusal
  that was silent is one line in the log, and the check says when the index is old. No change to
  who gets a session: a refusal is a refusal as before, so Spoofing and Elevation of privilege
  are not touched. SM1458: Information disclosure held at ruling 243 (the tools name a unix
  user to the person who ran them, and no web door does). No new interface, sign-in method or
  dependency, and no new restricted data: no ADR 0007 trigger fires.

controls
: SM1459: t/unit/auth/178 (each of the four causes gives its own reason and one log line, and the
  page's sentence names no path), t/unit/odoo/63 (the Odoo 503 carries the reason), t/tools/691
  (the check names an index an older engine built). SM1458: t/unit/lib/212 and t/tools/690.
  SM1457 and SM1453: t/tools/683 and 684. SM1454, SM1449: t/tools/685 to 689. Each new test names
  in its header the change that makes it fail. No STRIDE row is added at this walk and no trust
  boundary changes: the page's sentence is the existing sign-in refusal with its cause.

residual risk
: The cause class on the refusal page, as above. An index that is stale is still rebuilt by the
  upgrade and by the manager, never on a request, so a site that takes the engine without
  running the upgrade stays refused until it is rebuilt; the log and the check now say so. The
  Declaration of Conformity is an unsigned draft stamped 0.17.0, advisory on edge and blocking at
  the certified cut (ADR 0010).

verdict
: accepted, confirmed by the release manager on 17 Nov 2026 (ruling 279). No trigger fires. 0.17.3 is an edge
  cut and is not security-critical: no change in it fixes a known vulnerability.

### 2026-11-17 - SM1473 (PENDING): a WebDAV PUT reads only the files its checks judge

Assessment drafted by the developer agent; confirmed by the release manager on 17 Nov 2026 (ruling 273). A fix for 0.17.2 (stable), found when a production site's error log grew by hundreds of megabytes.

what changed
: After the streamed write, the PUT path of `lazysite-dav.pl` ran its content checks on every
  uploaded file, two of them through a `<:encoding(UTF-8)` layer, so a binary upload (an image,
  an archive) was decoded as UTF-8 twice and Perl warned once per invalid sequence. A page
  (`.md`) is now read once, raw, then as the processor reads it
  (`Manager::Common::text_as_processor_reads`), and that one text feeds the page-parse,
  address-profile and form-binding refusals; a form config and a navigation file are read the
  same way; any other file is not read after the write. No decoding layer is used. The
  refusals themselves, their order and the status each answers with are unchanged, and the
  byte-level refusal of a page that is not valid UTF-8 (`page_bytes_refusal`) is untouched and
  still runs first.

threat delta
: Denial of service narrowed: an authenticated writer's upload of a large binary no longer
  fills the error log, and is no longer read and decoded twice. Nothing is exposed that was
  closed: a PUT reads fewer files than before, the refusals are the same functions on the same
  text for the files they judge (a page, a form config, a navigation file), and what lands on
  disk is unchanged. No new input, interface, sign-in method, dependency or restricted data and
  no change of trust: the account, its scopes and the write rule are as they were. No ADR 0007
  trigger fires.

controls
: t/tools/750 uploads a small and a 256 KiB binary with invalid UTF-8 and finds no "does not
  map to Unicode" line in the error log, sends a page with invalid UTF-8 and finds it still
  refused with 415, and an unparseable page still refused. It fails on the code before the fix.

residual risk
: None added. The manager and MCP save paths already read through `text_as_processor_reads`
  and `invalid_utf8_offset`, which never warn, and no other file under `lib/` reads through
  `:encoding(UTF-8)` (checked in the filing).

verdict
: confirmed by the release manager on 17 Nov 2026 (ruling 273). A stable patch; no trigger fires.

### 2026-11-17 - SM1445 (PENDING): an agent adds and reads the bad-URL blocker's patterns and blocks, and a site switches a built-in off

Assessment drafted by the developer agent (n851); confirmed by the release manager on 17 Nov 2026 (ruling 279). Three requests from a site owner (R1, R2, R4) held by ruling 246 until after stable and built for 0.17.3; R3 was SM1444.

what changed
: R1: a token or MCP grant holding `manage_config` adds one pattern to the site's own list of
  bad-URL probe paths (`bad_url_extra` in `lazysite.conf`) with `bad-url-pattern-add` (control API)
  or `add_bad_url_pattern` (MCP). The rule is one function, `Lazysite::BadUrl::validate_extra`, now
  applied by the Config page's save as well: 3 to 120 printable characters, no space, one letter or
  digit, at most 100 in the list, and nothing that sits inside an address the site serves (a page of
  the content tree, the front page, the manager and sign-in paths, the engine's assets). The write
  is the one conf writer under its lock (`Manager::Common::conf_list_add`) and is committed to the
  content history as the account. R2: `bad-url-blocks` gains `ip` and an MCP twin,
  `list_bad_url_blocks`: the blocked addresses with when, hit count and last path or who blocked by
  hand, the site's patterns and the built-ins switched off, or for one address blocked or not and
  why. A grant confined to some domains is refused both: the add is declared instance-wide, and
  the read asks the same rule itself (a read cannot be declared instance-wide, t/lint/218); that now
  covers the existing `bad-url-blocks` read too. R4: `bad_url_builtin_off` in `lazysite.conf` names
  built-in probe paths a site serves on purpose; the guard does not count those, the rest of the
  built-ins and `bad_url_extra` are unchanged, and an upgrade does not rewrite the file's keys.
  `lazysite check` warns of each built-in switched off and fails an item that names none. No new
  capability, setting store, dependency or job. One Perl module (`Lazysite::Manager::BadUrl`) holds
  R1 and R2 for both doors.

threat delta
: No ADR 0007 trigger fires: the actions are new verbs on the existing control-API and MCP doors
  under their existing authentication, no new sign-in method, no new dependency, and no restricted
  data is newly processed (the blocked-address store is read as the manager reads it). Elevation of
  privilege, by an agent weakening the guard: R4 is NOT reachable by a token or MCP (no tool, and
  `config-set`'s allowlist does not name the key), so an agent can only add patterns, which move
  the blocker towards counting more. Denial of service, by an agent adding a pattern that blocks
  the site's own visitors or everyone: refused by the rule above, which asks the content tree, the
  manager and sign-in paths and the length and shape of the pattern; the 100-pattern cap bounds the
  value the guard reads on every request. A pattern an agent could add that a visitor reaches by
  accident (a path the site does not serve today and serves later) is the owner's to remove on the
  Config page; the tool cannot remove. Information disclosure, by R2: the blocked addresses are
  visitors' addresses; the read is the same data the Config page shows an operator, needs
  `manage_config` and an unconfined grant (a confined grant, which could read them before this
  change, is now refused), omits the hit counters the page does not show, and unblocks nothing.
  Spoofing and repudiation: the audit trail names the account, the pattern and the door for every
  add and every refusal. Tampering: a switched-off built-in lowers the guard by exactly that path,
  by the site owner's own edit, and `lazysite check` names it on every run.

controls
: t/tools/695 (the named built-ins, each switched off alone, through the guard, a damaged name
  counts more and never less), t/tools/696 (`lazysite check` names a switched-off built-in and
  fails a bad name), t/tools/697 (the rule's refusals and the one-line, de-duplicated write),
  t/tools/698 (a real install, the site's choice, an upgrade, the choice kept and honoured),
  t/integration/733 (both doors add, the same refusals, a content-only grant refused, the audit
  rows, the pattern live, the Config page refuses the same pattern), t/integration/734 (both doors
  read, one address and why, read only, no hit counters, a confined grant refused, an unreadable
  store is a fault), t/integration/114 and t/lint/23 (the declarations). Each new test fails on the
  commit before the change (c0e66a8cc).

residual risk
: A pattern an agent adds is live at once for every visitor; the audit trail and the content
  history say who and when, and the owner removes it on the Config page. The rule cannot know a
  path the site will serve tomorrow, only the ones it serves. A site that switches a built-in off
  is weaker by that path, on purpose, and `lazysite check` says so. An item of `bad_url_builtin_off`
  edited by hand to a name that is no built-in switches nothing off (the blocker still counts) and
  is a failure in `lazysite check` and a WARN in the event log once per process. A saved
  `bad_url_extra` that the new rule would refuse is not changed; saving the Config page names it.

verdict
: proposed: accepted, no trigger fired; confirmed by the release manager on 17 Nov 2026 (ruling 279). Recorded
  because agents gain a way to change a setting that blocks visitors and a read of visitors'
  addresses, both under the existing `manage_config`, and a site gains a way to lower one guard.

### 2026-11-17 - SM761, SM762 (PENDING): a form can mail its submitter only after the address is confirmed, and its mail is worded from templates

Assessment drafted by the developer agent (n854); confirmed by the release manager on 17 Nov 2026 (ruling 279). A feature for 0.17.3, in the area where a visitor makes the site send mail to an address they typed.

what changed
: (1) SM761. A form's conf may name `verify_field`. The submission is then HELD in
  `lazysite/forms/verify.jsonl` instead of delivered; the address in that field is mailed one minimal
  message (the site's words and a link, never the submission), and the form's handlers run when the
  link is confirmed. The link is `form-handler.pl?verify=TOKEN`: GET shows a page and changes nothing,
  the POST it sends confirms. The token is 256 random bits, the store keeps its SHA-256, it is
  single-use and expires (24 hours by default, 168 at most). A confirmation writes a consent record
  (`lazysite/forms/consent.jsonl`: time, form, page, address, the submission's source address, a hash of
  the wording). (2) SM762. Markdown templates in `lazysite/forms/templates/` (engine-owned, never
  served) word an smtp handler's mail, a form's acknowledgement and a confirmation, as text and HTML
  from one source; the Form SMTP extension sends multipart/alternative.

threat delta
: The question is the same as SM877's and SM1362's, with a stronger answer: the site sends mail to an
  address a visitor typed. Abuse of the site as a mailer (Denial of service against a third party's
  inbox and the site's sending reputation; Spoofing, by mail that comes from the site), and the new
  surface, a public link that causes a delivery (Elevation: a guessed or replayed link would deliver a
  payload to the wrong person). Bounded as follows. NO OPEN RELAY: the recipient is the visitor's, the
  words are the site's - a confirmation and an acknowledgement template have the site's own values and
  never a submitted field, a template that names one sends nothing, and the engine's variables win over a
  field of the same name - so the visitor chooses where, never what. RATE: the form's per-source limit
  (SM401) applies first and a held submission spends it; the mail is counted in SM877's shared record,
  per recipient (3 an hour) and per site (60 an hour), and an unreadable record refuses; a second
  submission for one form and address inside ten minutes sends nothing; at most 500 holds exist at once
  and one is at most 64 KB, so a flood is a refusal and not a growing file. NOTHING IS SENT UNTIL VETTED:
  the keys are in the form's conf, which `manage_forms` writes, and the targets are handlers a sysop
  made; a confirmation needs `site_url` set (no address, no link: nothing held, nothing sent) and the
  Form SMTP settings. THE TOKEN: 256 bits from the kernel's CSPRNG, the store holds only the hash so
  reading it yields no working link, a lookup is constant-time, taking it removes the entry (a second
  click finds nothing), an expired one is removed and delivers nothing, a malformed or unknown one says
  the same as a used one. A mail scanner that follows the link changes nothing (GET never confirms).
  QUARANTINE: a quarantined submission is not held and mails nobody. TEMPLATES: a value is text, never
  markup, in both parts (the HTML is rendered from the template alone and the escaped value put in
  after); a value with a line break cannot go in the Subject; a variable the send lacks, or a stray
  `{{`, refuses the send; a template name is `[A-Za-z0-9_-]`, never a path. Information disclosure: a
  held submission sits in the store (its fields, as the file handler would store them) until it is
  confirmed or expires, and the consent record keeps an address, deliberately and only on a click - the
  one place the site keeps an address on purpose. The address rule is `Lazysite::Mail::one_address`
  (SM1017), as on every other path. ADR 0007: a new request shape on an existing CGI (the confirm link) and
  new keeping of restricted data (held submissions; the consent record) - the triggers may fire and are put
  to the release manager; no new sign-in method and no new dependency (Text::MultiMarkdown is the
  processor's).

controls
: t/tools/711 drives the real form handler CGI and the Form SMTP extension with a mock sendmail: the
  submission is held and not stored; the message carries the link and nothing typed; the store holds a hash;
  GET delivers nothing; the POST delivers once and writes the consent; a second use, a guess and a
  malformed token find nothing; an expired link delivers nothing; a quarantined submission mails nobody; a
  resubmission inside the cooldown mails nothing; the per-address cap refuses; a bad address, no
  `site_url` and an unreadable store hold nothing; a confirmation whose handlers refuse keeps the hold.
  t/tools/714 holds the store: single use, expiry, one hold per address, the entry and store bounds, a
  fault is not an empty store. t/tools/710 and 712: values are data, the Subject refuses a line break, a
  missing variable refuses, a confirmation and an acknowledgement have no submitted field, no header
  injection. t/tools/713: a key the code would ignore is refused at save.

residual risk
: A visitor can still make the site send one minimal, fixed-wording message to an address they name, once
  per ten minutes per form and address, three an hour per address and 60 an hour per site; the owner should
  word it so that receiving it unasked is harmless (the default says to ignore it). A link in a mailbox
  is a bearer token for its day: whoever holds the mail can confirm. A held submission that is never
  confirmed stays in the store until the next write removes it past its expiry. An smtp handler's
  template is given the submission's fields and goes to the handler's addresses, including the submitter's
  acknowledgement from that handler, as its generated field list already did.

verdict
: accepted, confirmed by the release manager on 17 Nov 2026 (ruling 279). ADR 0007's new-interface and
  new-processing-of-restricted-data triggers may fire and are put to the release manager.

### 2026-11-17 - SM688 (PENDING): a nav item is offered to named viewers, and navs have names

Assessment drafted by the developer agent (n855); confirmed by the release manager on 17 Nov 2026 (ruling 277). A feature for 0.17.3, in the access-adjacent area: what a visitor is shown depends on who they are.

what changed
: A nav line may end `| who: @group, user`: the item is offered only to those users and groups,
  named as an ACL read list names them. Visibility is decided per viewer, but the page stays
  cached once for everyone (the filing's answer, not per-viewer cache keys): a gated item enters
  the render as two inert tokens, and `output_page` - the one point every response passes, where
  the form timing token is already minted - resolves them for the identity `_request_identity`
  reports (the one reader), removing the whole element for a viewer outside the gate. Every
  response that held a token is sent `no-store, private`. A render holding tokens is written to the
  page cache only when `lazysite/auth/acls.json` exists (the front end then routes every
  request through the engine); otherwise it is not cached, so the front end cannot serve a
  file with a token in it. The cache's freshness check also watches the named-nav files.
  Separately, a nav can have a name: `lazysite/navs/<name>.conf`, placed with `navs.<name>.html`
  or `navs.<name>.items`, written through nav-save / set_nav with a `name` (the same
  `manage_nav` capability and reach rule as the site menu, which the primary's nav asks of every
  domain that shares it).

threat delta
: The new thing a visitor can trigger is a different menu for a different identity. Hazards
  considered: (1) one viewer's gated menu reaching another through the shared cache - the cached
  file holds tokens only, never a gated label or address, and the response is no-store, private;
  (2) a token served unresolved - a token the table does not know, or one left in an unexpected
  place, is removed, and the cache is not written where the front end could serve it;
  (3) a gate that fails open - a `who:` naming no valid principal admits nobody (logged), a gated
  parent's children inherit its gate, and a store that cannot be read gives an identity of no
  one, which sees only ungated items; (4) the gate read as protection - it is not: the page's own
  access rule decides who may open a page, and the docs, the editor and the MCP descriptions say
  so where the gate is set. A viewer who is told a link exists learns nothing the page's own
  refusal does not already give. New write surface: `lazysite/navs/`, reachable only through
  nav-save / set_nav (WebDAV and the file editor already refuse writes under `lazysite/`). A
  name is `[a-z][a-z0-9-]{0,31}` and is a CSS class, never a path. Residual: a layout that
  compares `request_uri` with `item.url` does not mark a gated item as the current page.
  No new interface, sign-in method, dependency or restricted data store: no ADR 0007 trigger
  fires.

controls
: t/tools/716 drives the processor for an anonymous visitor, a member of the group, a named user
  and a signed-in user outside both, over one cached page: the cached file holds no gated label
  or address, each viewer gets their own answer from it, and nothing carries over. t/tools/718
  holds the cache rule (no acls.json: not cached; acls.json: cached; a signed-in page is never
  cached). t/tools/717 holds the named navs, including that a host with its own nav file has
  none. t/tools/715 and 719 hold the save and read through the manager and both surfaces,
  and that a bad principal or name is refused with nothing written.

residual risk
: A cached file whose acls.json was removed afterwards can be served by the front end with
  its tokens (inert text, no label or address). The fix is `lazysite` clearing the cache, which
  the nav save already does.

verdict
: accepted, confirmed by the release manager on 17 Nov 2026 (ruling 277). No trigger fires.

### 2026-11-17 - SM414 (PENDING): a search is answered on the server, from a query anyone can send

Assessment drafted by the developer agent, confirmed by the release manager on 17 Nov 2026 (ruling 279). A feature for 0.17.3.

what changed
: `/search-results?q=...` used to be a shell and a script that filtered the whole search index in the
  browser. The starter page now binds `results: scan:/**/*.md filter=searchable:true match=q`, and the
  engine reads `q` and scores the pages itself (`match=` in `resolve_scan`). A visitor can now make the
  server do work with a URL: read up to `scan_limit` pages (200 by default), score them, and render the
  best 20. The bounds: a query of more than 200 characters or more than 8 words is refused and the page
  says so (`results_refused`), never cut down; words are matched with `index`, never compiled into a
  pattern; the query reaches the page only through the escaped query stash and the `| html` filter, as
  every other query value does. The scan's own visibility test (`_scan_hidden`) still decides what this
  requester may see, so a gated or draft page is not listed to one who cannot read it, which the shared
  `/search-index` JSON never had to answer per viewer. A query request is rendered fresh and neither
  read from nor written to the page cache (it already was not, for a declared query parameter), so no
  number of distinct queries can grow the cache; the dependency record of the cached no-query page is
  left as it was.

threat delta
: A new request a visitor can make that costs about 0.2 s of one worker for 200 pages (measured, one
  timed request), where the old page cost the page cache's hit. There is no rate limit on it beyond
  what the front end applies to any page, so a client sending many queries can use more of a site's
  workers than before; that is the same exposure as any uncached page (a `nocache` page, a form
  outcome) and is bounded per request, not per client. No new data is exposed: the pages searched are
  the pages `scan:` already listed to the same requester, and the fields shown are those the search
  index already published. No new sign-in method, restricted data store, outside address or dependency:
  no ADR 0007 trigger fires.

controls
: t/tools/725 renders the shipped starter page: a real query and a nonsense one give different bodies;
  a `search: false` page is not listed; a script tag, template syntax, a regular expression and an
  unbalanced pattern in the term are each shown as text and matched as text; 201 characters and nine
  words are refused with the reason, 200 characters and eight words are searched; twelve distinct
  queries add no file to the site's cache. It fails against the old page and engine (17 of 28).

residual risk
: Per-client request rate is the front end's, as for every page. A site that wants a tighter bound
  lowers `scan_limit`. The scan reads the first 500 characters of a page, so a word later in a long
  page is not found, as before.

verdict
: confirmed by the release manager on 17 Nov 2026 (ruling 279). Proposed: accepted; no trigger fires.

### 2026-11-17 - SM1361 (PENDING): a site is packed whole to move it, and made from a brief

Assessment drafted by the developer agent (n858); confirmed by the release manager on 17 Nov 2026 (ruling 276). A feature for 0.17.3.

what changed
: `lazysite-sites export` writes the site's three trees (the docroot, the engine tree with its
  accounts, secrets, content history, data and submissions, and the private store) as one
  package, and `import` lays one. `move` gives a site a new main host and the old one answers
  301. `create` applies a brief to a site: pages, rows, an owner account with a single-use
  claim link, a layout. All run as the operator, in the container or on the host as the site's
  user, never as root. Nothing a visitor can send reaches any of them. The nginx redirect
  blocks are made from `redirects.conf`, which only the operator's command writes, and a host
  or name is checked against `[A-Za-z0-9.-]` before it reaches a configuration line.

threat delta
: A package is a second copy of the account store and the secrets, outside the site's tree,
  so its confidentiality is the operator's: the README says to keep it as the volume. It is
  written mode 0600 under the path the operator names, never inside the site's own trees
  (export refuses that). The import is the new way to write a site's accounts:
  it reads a file the operator names, so the package is trusted as the operator is. It is
  still vetted before one byte is laid: a finished archive, a matching digest where there is
  one, only files and directories, every name under one of the three trees and no `..`, a
  version no newer than the engine (an older engine is never run on newer state), and a target
  that is a new site or a fresh one (no accounts, no content history). A failed swap puts back
  what it moved. A brief writes only pages under the site, with `.md` and no hidden or engine
  path, never over a page that differs, and the engine's own validator reads each page first.
  Proposed ADR 0007 reading, for the release manager: the package is a new copy of restricted
  data (accounts and secrets) kept by the operator, so it may be a trigger; the drafted view is
  that it is not a new interface or sign-in method, and the trigger is the copy.

controls
: t/tools/730 (the move tool: everything moves, the cache and backups do not, the host is
  renamed and nothing else; every refusal leaves the target's tree listing equal; a swap that
  fails half way is undone), t/tools/731 (a brief: made, then kept; a conflict, a typo, an
  unknown table, a path out of the site and invalid JSON refuse before a write; a refused row
  undoes the rows), t/tools/732 (the container verbs against the real entrypoint and
  installer: the redirect blocks, the hold during export, the move put back when the site
  does not serve).

residual risk
: A package is not encrypted. The container's sites share one user (ruling 210), as before.
  A package taken while the site is held is as consistent as the held site; a package taken
  with the export tool alone, on a running Hestia site, may hold a page mid-write, so stop it
  first. The redirect target is written as `https://`, the proxy's scheme.

verdict : accepted, confirmed by the release manager on 17 Nov 2026 (ruling 276). Drafted view: no new trigger except the one named above, which is the release manager's to decide.

### 2026-11-17 - SM1461 (D) (PENDING): a site's stores belong to its own group

Assessment drafted by the developer agent (n864), confirmed by the release manager on 17 Nov 2026 (ruling 278). Option D of SM1461, ruled on 17 Nov 2026 (ruling 272); the area is access to the account and form stores.

what changed
: The check and its repair. The stores the engine writes (`lazysite/auth`, `lazysite/forms`) are
  meant to belong to a per-site group, the site user's own, setgid: directories 2770, files 0660,
  with the web server's user a member of it. `lazysite check` warns for a store directory in the
  shared web group (or a group the site user is not in), for a web user that is not in the site's
  group (naming `usermod -aG SITEGROUP WEBUSER` for the operator, which the engine never runs) and
  for a store file the site user cannot read. `check --fix` (so `lazysite repair` and
  `lazysite-fix-perms --apply`) hands the stores to the site's group, only where the web user is
  already a member. The check's tests of group access now accept a group the web user is in, not
  only the shared one. The engine's writers are unchanged: they already create 0660 files in the
  directory's group. The web user is read from `LAZYSITE_WEB_USER` (default `www-data`).

threat delta
: Information disclosure and elevation of privilege, narrowed on a multi-site host. In the shared
  web group the store files (account names, emails, token lifetimes, form submissions) are in a
  group every site's web process shares, and putting each site user into that group (option B)
  would let it read every site's files in it, which is why B is withdrawn. A per-site group admits
  only that site's user and the web user. Option A (0664) was not built: it would rest the stores'
  protection on the directory alone. The change is opt-in per site: nothing moves until the
  operator adds the web user to the site's group and runs the repair, and the repair refuses to
  move a store before that, so the web server cannot be locked out of a store it writes
  (availability). The web user's membership is a host change by an operator, never by the engine.
  No new interface, sign-in method or dependency, and no new restricted data: no ADR 0007 trigger
  fires.

controls
: t/tools/755 (the check names a store in the shared group, a web user outside the site's group, a
  store in a group the site user is not in, and a file the site user cannot read, each with the real
  paths and names and no placeholder; a healthy site is quiet) and 756 (`lazysite-fix-perms
  --apply` gives directories 2770 and files 0660 in the site's group, a dry run changes nothing,
  and a web user outside the group moves nothing and is told the `usermod`). Both fail on the
  unchanged check (755: all five subtests; 756: the apply and the web-user subtests).

residual risk
: An operator must add the web user to each site's group and restart the web server or its pool;
  until then the check warns and the stores stay as they were, in the shared group. A host whose
  web user is not `www-data` must set `LAZYSITE_WEB_USER` for the check to name the right user.
  The installer still provisions the shared serving group; the move is the repair.

verdict
: confirmed by the release manager on 17 Nov 2026 (ruling 278). A diagnostic and an opt-in repair; no trigger.

### 2026-11-17 - SM1472 (PENDING): a person's Odoo call reads the field-definition stamp through the connection user

Assessment drafted by the developer agent; confirmed by the release manager on 17 Nov 2026 (ruling 280). A feature for 0.17.x edge, built to ruling 273 (option c: oomd is the answer, no identity is stored, nothing is trusted from a cookie).

what changed
: A call that runs as the person signed in to Odoo (`credential: session`) used to give OOM no
  way to read the state of `ir.model.fields` for the person's own login. A login that may not
  read that model keeps no field definitions in OOM, so the call fetched them live. The extension
  now gives that call's OOM context a `stamp_source`: on first need it opens the connection
  user's own context, in memory, and reads the state through it (`Odoo::Client::fields_stamp`: the
  newest id, the row count and the newest write date of `ir.model.fields`, three read RPCs). OOM's
  own daemon reads the same stamp the same way for every login (`Ops::Service::_stamp_source`). No
  `cache_stamp_conf` file, setting or second credential exists. The same change adds
  `odoo_fields_stamp_ttl` (default 60 s), which is how long the stamp is reused; OOM's is 5.
  The person's own call is unchanged: it carries the person's session, is authorised by Odoo
  against it, and never runs as the connection user.

threat delta
: One thing is new: the connection user's API key is now read, and the connection user's identity
  reaches Odoo, during a person's call, for three metadata reads. Before, a session call did
  neither (the Odoo docs said the key "is not read for the call"; that sentence is corrected to say
  what is true). What those reads return is the schema's state (an id, a count, a date) held
  as a cache stamp; no record, no field name and no person's data reaches the caller or the page,
  and the connection user already reads Odoo for the site with exactly the rights Odoo gave it. A
  connection with no key, or a key Odoo refuses, gives no stamp and the call fetches its field
  definitions live as before: never a refusal and never a fallback of the call itself to the
  connection user. What a visitor can trigger: a signed-in person's call may now cause these three
  reads, at most once per call and per `odoo_fields_stamp_ttl` across calls; it cannot choose their
  content. No new interface, sign-in method or dependency, and no new restricted data: no ADR 0007
  trigger fires.

controls
: t/tools/761 holds that the stamp source of a session context is the connection user's, in memory
  (no `cache_stamp_conf`; reading it reaches the injected connection transport and nothing before
  it is asked). t/tools/760 holds the interval and its validation.

residual risk
: A field added or changed in Odoo is seen by a page up to `odoo_fields_stamp_ttl` seconds later
  (default 60); it is a freshness trade-off, not an access one, and the setting names it. An
  operator who revokes the connection user's right to read `ir.model.fields` makes every session
  call fetch live again, as before.

verdict
: accepted, confirmed by the release manager on 17 Nov 2026 (ruling 280). No trigger fires. The one change to what
  reaches Odoo under which identity is the connection user's three metadata reads during a
  person's call.

### 2026-11-17 - SM1158 (S0-S4) (PENDING): a site takes a card payment - a signed webhook door and a payment start, on a new endpoint

Assessment drafted by the developer agent (n870d); confirmed by the release manager on 18 Nov 2026 (ruling 281). Ruling 280: the webhook IS an ADR 0007 trigger. The payments extension ships in lazysite-common and is off by default; S5 (the Odoo quotation), S6 (the hand-off) and S7 (the operator page) are not built.

what changed
: A new extension, `payments` (a contract extension: off until a sysop enables it), and its page
  endpoint `/cgi-bin/lazysite-pay.pl` with four routes. `POST ?webhook=stripe` is the provider's
  signed notice: **a new unauthenticated door with a new request shape** - no session, no visitor
  token, authenticated by its signature alone. `POST ?start=1` starts a hosted payment (a visitor
  or a signed-in account, token-guarded) for one fixed order whose reference, amount and currency
  are in `payments.conf`; the visitor is sent to the provider's hosted page and back, so **no card
  data reaches the site** (R3). `GET ?status=<attempt>` tells the return page what became of an
  attempt as a code. `GET ?csrf=1` gives the visitor token. The site makes outbound calls to the
  provider through `Lazysite::Egress` (create, end and read a hosted payment), and keeps a record:
  one file per attempt, one marker per provider event, a call record (`calls.jsonl`) and one
  `payment` audit line per state change. The four secrets (API key and webhook signing secret, test
  and live) are in the one shared secrets store, set and cleared through three control-API actions
  gated by the new capability `manage_payments` (operator-only; no MCP twin). `Lazysite::Endpoint`
  gains `read_signed_body`, the kit's read for a signed body, and t/lint/351 exempts a route that
  uses it from `post_guard` and nothing else.

threat delta
: ADR 0007 triggers. **New external interface: fires** (ruling 280) - an unauthenticated endpoint
  with a new request shape, and outbound calls to a payment provider. New authentication method:
  does not fire; the signature is not a sign-in and mints no session. New dependency with
  authentication logic: does not fire; the signature check is `Digest::SHA` (core) and LWP, as the
  connectors use; no CPAN client. New processing of restricted data: not fired on the design - no
  card number, expiry or security code ever reaches the site and the record holds no customer name,
  email or address, only an order reference, an amount, a currency and the provider's own ids; the
  release manager is asked to confirm that reading. STRIDE. Spoofing: a forged delivery (marks an
  attempt paid); a replayed one; a delivery signed for the other mode; a visitor acting as another
  (the start token). Tampering: a body altered after signing; an amount in a start request; a hosted
  page address on a host of the request's choosing (an open redirect). Repudiation: money taken with
  nothing recorded. Information disclosure: a secret in an answer, a log line or a record; an
  attempt's state read by someone it is not for. Denial of service: a flood of unsigned deliveries
  writing the record; a flood of starts using up the site's cap; a provider that hangs. Elevation:
  a live key in test mode, and the reverse.

controls
: **The signature alone** (S2, t/unit/payments/80, 82): the raw body is read whole, capped at 256 KB
  before a byte is read (413), and handed to the provider module, which checks the header (`t` and
  `v1`, every `v1` compared in constant time, so a secret being rolled works) against the webhook
  secret of each mode that has one and within the tolerance (default 300 s, 60 to 600); a missing,
  malformed, wrong or stale signature is 400, one call-record line naming which, **no audit line and
  nothing else written** (t/integration/807 T3 to T6). The kit does the read and the endpoint
  makes no HMAC (t/lint/351), and `read_signed_body` fails closed: a verifier that dies, answers
  nothing a refusal or is not given is a 500 and the body is not returned (t/unit/payments/88).
  **The exemption is held to one shape** (t/lint/671 runs lint 351 against planted endpoints): a
  signed read is exempt from the token and must read no other body in its sub and be given a
  verifier; a route with neither guard, an unguarded read beside a good signed one, a signed read
  without a verifier and a read of STDIN of its own all still fail. **Once only**: the event id's
  marker is an exclusive create, made before the attempt is changed, so a redelivery, even from
  two processes at once, applies once and answers 200 `duplicate` (t/unit/payments/85, 86;
  t/integration/807 T2, forked). **The modes**: the event's `livemode` must be the mode of the
  secret that verified it and the attempt's mode too, else 400 before any marker (T7); a live key
  never runs in test mode, nor the reverse, at set and again at use (t/unit/payments/78), and live
  mode over plain http is refused in both routes. **Applied by a table** (85): a late event cannot
  take `paid` back, money taken is always recorded as paid, and a paid amount or currency that is
  not the attempt's, and a second paid attempt for one order, are flagged. **The start**
  (t/integration/808): the token before any of the extension's code (t/lint/351), the amount and
  currency from the configured order and never the request (T11), an order the configured one does
  not name is 404 and the provider is not called (T14), caps per visitor or account and per site
  counted from the call record, an uncountable record refusing (T13, Egress), one open attempt per
  order and payer (T15), and **the hosted page address must be on the host the provider module
  declares, https only, before the visitor is sent there** and again before a reused one (T16);
  the return URLs are built from the pinned `site_url`, never the request's Host. The status route
  answers a code and prints nothing of the request (T21). No secret, signature or event body is
  in any answer, record, log line or audit line (the call record takes a fixed list of fields and
  refuses any other, t/unit/payments/87). Egress: one destination, declared in the provider
  module, no redirect followed, a timeout and a size cap.

residual risk
: **Unsigned deliveries write the call record.** A forged or malformed delivery costs one
  call-record line (and a 256 KB read at most); nothing else is written, but the file is pruned
  by age only (`payments_keep_days`, 400), so a sustained flood of forged deliveries grows
  `calls.jsonl`. A rate limit at the web server is the control for a flood; none is built in. The
  release manager may want one (a size ceiling past which unverified refusals go to the log and not
  the record). **The start's caps can be used up.** The per-visitor cap is per visitor cookie,
  which any client mints at will, so a script that discards its cookie is held only by the
  site's cap (200 an hour by default), and so can use it up and refuse real customers for the
  hour; the address-based limiter in front of the endpoint is the control. **Until S6 nothing acts
  on `paid`**; when the hand-off job is built it reads the payment's facts back from the provider
  and never takes the webhook as evidence (the filing's design), so a forged paid event, which
  needs the webhook secret, would at most mark an attempt. **The webhook secret and the API key
  are files** the web user can read, like every secret in the store; the secret in a leaked
  backup is the operator's to roll. **The call record keeps the visitor's address** for 400 days
  (shorter by setting) and the actor's hash; the operator's privacy notice should say so. **Live
  over plain http** is refused only as far as the server tells the engine the request was secured
  (`HTTPS`); a TLS-terminating proxy must set it. Stripe's particulars (paths, field and event
  names, the signature scheme and its tolerance, key prefixes) are from knowledge and are to be
  proved on edge with test keys after S6. A third-party penetration test of the webhook door and
  the start route should be named in the scope of the engagement ADR 0007 already requires
  (docs/compliance/OBLIGATIONS.md).

verdict
: confirmed by the release manager on 18 Nov 2026 (ruling 281). Drafted as: the new-external-interface trigger
  fires (ruling 280) and is contained by the signature-only door with its exemption held to one
  shape, the once-only marker, the mode checks and the fixed order; the two residuals above (the
  unsigned write and the cap that can be used up) are the points the release manager is asked to
  rule on, and whether the new-processing-of-restricted-data trigger is read as not fired.

### 2026-11-18 - SM1158 (unverified calls, start lock) (PENDING): two follow-up controls on the payments endpoint

Assessment drafted by the developer agent (n872), confirmed by the release manager on 18 Nov 2026 (ruling 282). It amends the entry above (confirmed, ruling 281); it opens no new door and fires no further ADR 0007 trigger: both changes narrow what the door already allowed.

what changed
: Two controls the release manager ruled on the residual risks of the SM1158 entry. (1) The call-record
  line written for a webhook call that is not verified (no signature, a bad one, or no webhook secret
  set) has every field cut to 64 bytes of printable ASCII; a verified call's line is unchanged. (2) A
  `?start=1` takes an exclusive lock, one of 64 files by the payer's hash, from before the open-attempt
  scan until its attempt is opened or refused.

threat delta
: Denial of service by a flood of unsigned deliveries: each still writes one line, but a line can no
  longer be large. Duplicate spend: two simultaneous starts by one payer each made a provider
  session. A new lock is a new way to wait: a payer's start can be held up by another start of the
  same payer, or by one of another payer that hashes to the same file.

controls
: **The line is bounded** (`Lazysite::Payments::Record::UNVERIFIED_FIELD_BYTES`, 64; t/unit/payments/89):
  every text field, so the caller-supplied address, however long, writes a line of about 1 KB at
  most, and a character outside printable ASCII becomes `?` so a character is a byte. **One start at a
  time per payer** (t/integration/809): a second start waits for the first and reuses its open
  attempt (L1), two at the same instant make one session (L5), and a start that cannot get the lock in
  10 seconds is refused `unavailable` / `busy`, asks the provider nothing, makes no attempt and says
  so in the call record, and is never run without the lock (L2). The lock files are 64 at most, so
  none piles up and none needs pruning.

residual risk
: **The file still grows by one line per unsigned call**, and the record has no total-size bound (it
  is pruned by age only, 400 days by default): a sustained flood grows `calls.jsonl` by a small line
  per call. The web server's rate limit is the control for the count. **Two payers can share a
  lock** (1 in 64): one is held for as long as the other's start takes (the provider's timeout at
  most) and is refused as busy past 10 seconds; a retry succeeds. **The site's start cap** is not
  built (not ruled): a script that discards its cookie is still held only by the per-site cap.

verdict
: confirmed by the release manager on 18 Nov 2026 (ruling 282). Drafted as: both changes narrow the residuals the
  entry above named and open no door; the ceiling and the lock are held by tests that fail without
  them.

### 2026-11-30 - SM1533 (PENDING): a static file named by its own hash is kept for a year, wherever it sits

Assessment drafted by the developer agent (n926), awaiting the release manager's confirmation (ruling 339 asked for the behaviour). It widens SM1498's third control: the set of statics a response may be kept for a year for. It opens no door: no new endpoint, request shape, authentication method or dependency, and no new restricted data is processed.

what changed
: (1) A static file under the docroot asked for with `?v=` equal to the first 12 hex characters of its own SHA-256 is `public, max-age=31536000, immutable`; before, only the theme mirror and the engine's own assets could be. (2) `/assets/lazysite-odoo.js` (an extension's asset) joins the engine assets kept at the installed version. (3) A site with no `.install-state.json` links the engine's assets with a `dev-` version made of their own bytes. (4) The hash is kept by (size, mtime, inode) in `lazysite/cache/static-hash.json` and in the process.

threat delta
: A file kept past a change (a hash that is stale, or a cache that answers for a file it did not hash). A protected file given `public` or `immutable`. A request made to cost a hash of a large file again and again. A tampered cache file naming a hash for another file's bytes.

controls
: **The hash is the content, never the time stamp**, and a kept hash is used only while the file's size, mtime and inode are the ones it was read under (a hash computed over a file that moved during the read is not kept); a rewrite of the same size is not the old hash (t/unit/processor/265). **A wrong, stale or malformed `?v=` is the ordinary revalidating header**, never an error. **A protected path is refused before the token is read**: an ACL-governed file stays `no-store` and an address-limited one `no-store, private`, whatever `?v=` carries (t/unit/processor/265), because `_static_cache_control` returns them before it looks at `versioned`. **The access check is unchanged**: the file is handed over only to a reader the rules pass. **A path no front end sends here is not reached**: the docroot confinement and the denylist (SM797) run before the cache header. **The hash is read in blocks and kept**, so a file costs one read per change; the kept file holds 12 hex characters per path and is dropped when it passes 2000 paths. **The kept file only ever saves a read**: an entry whose stat differs is recomputed, and a hand edit of the cache can at worst name a hash the file does not have, which makes a URL that nobody links match - the file's bytes are unchanged and a client that fetched at a URL has the bytes the server held then.

residual risk
: **A public static outlives its protection in a browser, now for any public file.** An operator who later puts a folder under a read rule leaves each visitor's copy of a file they fetched at its hash URL valid for the year (the SM1498 residual, widened from the theme and engine assets to every static that is linked by its hash; the link names the bytes, so the copy is the file as it was public). The engine sends nothing `public` for a path that is protected when it is asked. **Left as a decision:** whether a protected path may carry `private, max-age=31536000, immutable` to a reader it was already served to; none is sent (the safe choice), so a protected app's own files still revalidate.

verdict
: accepted, awaiting the release manager's confirmation. No ADR 0007 trigger fires; the open decision is the one named under residual risk.

### 2026-11-27 - SM1498 (PENDING): an anonymous page carries a validator, answers 304 and is sent compressed; a versioned static is kept for a year

Assessment drafted by the developer agent (n880), confirmed by the release manager on 27 Nov 2026 (ruling 296). It touches the access path, the place where a response is allowed to be kept by someone other than the engine, so it is assessed whole. It opens no door: no new endpoint, request shape, authentication method or dependency, and no new restricted data is processed, so none of the four ADR 0007 triggers fires. What it adds is a way for a response to be stored and reused, and the whole question is which responses.

what changed
: (1) A page the shared cache holds, sent as it is cached to a request that carries no identity, is
  `Cache-Control: public, max-age=0, must-revalidate` (a `ttl:` page keeps its own window) with a
  strong `ETag` of the bytes sent and `Last-Modified`. A request that already holds that version is
  answered 304 with no body, from a sidecar written beside the cache entry, without the page being
  rendered (it is not read either, when the request has no identity). (2) When the client accepts
  gzip, the same page is sent from a compressed copy in that sidecar, with `Vary: Cookie,
  Accept-Encoding` and its own ETag. (3) An engine-served static is `public, max-age=31536000,
  immutable` where, and only where, its URL carries a token the engine can check against the file
  (the theme mirror's fingerprint or the file's own hash, or the installed engine version on the
  engine's own assets); every other static keeps `no-cache, must-revalidate` and its ETag. The dev
  server's own static serve now follows the same rules. Before: every page was `no-cache,
  must-revalidate` with nothing to revalidate with, and the engine compressed nothing.

threat delta
: A response shared that should not be: a signed-in view, an ACL-governed page, a page with a form
  token or a gated nav item given `public` headers, an ETag, a gzip copy or a 304, so that a shared
  cache or a browser serves one viewer's page to another or keeps a page after it was protected.
  A stale or torn sidecar giving a page the wrong validator or the wrong compressed body. A 304
  naming a version the client was never sent. A static kept for a year after the operator protected
  it. Compression of a response with a per-response secret in it (BREACH). The ETag as an oracle.

controls
: **One gate says "shared"** (`_anon_cacheable_request` and the `$public` test in `output_page`,
  lazysite-processor/output.pm), and everything else keeps the header it had: the caller must vouch
  that the bytes are the cached bytes; the answer must be a plain 200; nothing may have marked it
  per viewer (`auth_protected`, a form token, a nav gate, the maintenance page, a stale marker);
  nobody signed in is asking (`%AUTH_CONTEXT`, which includes a trusted proxy's identity), the
  request carries neither the engine's session cookies nor an `Authorization` header, and the method
  is GET or HEAD. **Each class has a test that asks it three ways, plainly, with gzip and with the
  public page's own ETag, `*` and date, and requires no public header, no validator, no gzip and no
  304** (t/unit/processor/260): a signed-in view of a public page, a request with the marker cookie,
  a session cookie, or credentials, an ACL-governed page (to a reader it passes and to one it does
  not), an `auth: required` page, a form page, and a page with a gated nav item. The page and the
  `nocache:` page are in 259, gzip in 261, statics in 262. **A page that cannot be the same bytes
  twice never gets a sidecar** (a form token or a nav gate in the cached HTML), and **a response
  that is not a cache hit is not offered one**: `protected`, NOCACHE, a draft, a query-bound render
  and a preview all fail the call before it reaches the gate. **A sidecar is bound to the cache file it
  describes** (inode, mtime and size, taken from the tempfile before the rename) and is ignored, not
  repaired, when any differs or its length is wrong: a replaced cache file, a hand edit or a torn
  write costs the validators and never serves another page's bytes (t/unit/processor/261). The
  digest in a 200 is recomputed over the bytes being sent, so a file changed between the stat and
  the read has no validator. **The sidecar lives in `lazysite/cache/enc`, not in the docroot**: a
  front end that serves files by name cannot hand out the compressed copy of a page that was since
  protected, which a `.gz` beside the page would allow. **The ETag is the digest of a public body**:
  it tells a reader nothing the body does not. **No page the gate passes holds a secret to
  compress**: the form token is minted per response and such a page is never shared; a page with
  per-viewer content is not passed. **A static is kept for a year only at a versioned URL**; an
  ACL-governed or address-limited file stays `no-store` whatever it carries; a token the engine
  cannot confirm, or one for an older version, is not versioned (t/unit/processor/262, t/tools/779).

residual risk
: **A versioned static outlives its protection in a browser**: the operator who later puts
  `/lazysite-assets/...` under a read rule leaves each visitor's copy valid for the year the URL
  was fetched (SM387's concern, accepted by ruling 290 for URLs that name their bytes; the URL changes
  when the file does, and an ACL-governed file is never sent immutable in the first place). The
  assets are the theme's and the engine's own chrome, public by purpose. **A shared cache that
  ignores `Vary: Cookie`** could hand a page to a signed-in viewer; they would receive the public
  page, which is what the cache already served them. **A front end that compresses** is the double-
  compression question: nginx's gzip module and Apache's mod_deflate leave a response that already
  has a `Content-Encoding` alone; no template in the tree turns compression on, and nothing is
  added to any. The nginx case is driven in t/integration/810; Apache is not run on this host.
  **The 304 path answers without reading the page**, so a request that is anonymous by every test
  the gate has but for which `_inject_admin_bar_live` would have added something is answered 304
  for the unadorned page; no such case is known (the bar needs a manager identity, which the gate
  refuses), and the 200 path compares the bytes and offers no validator for a difference.

verdict
: confirmed by the release manager on 27 Nov 2026 (ruling 296). Drafted as: no new door and no ADR 0007 trigger; the
  responses that may be shared are the ones that are the same bytes for everyone, decided in one
  place and held by a test per class that fails with the gate removed (sabotage in the n880
  report); the one lasting trade is a year's life for versioned assets, ruled in 290.

### 2026-11-27 - SM1499 (PENDING): the Hestia deploy puts a lazysite-app site on the FastCGI pool, as a root launcher dropping to the site's user

Assessment drafted by the developer agent, confirmed by the release manager on 27 Nov 2026 (ruling 295). A new systemd unit that starts as root, installed and enabled by the tarball deploy for every site on lazysite-app (ruling 292).

what changed
: `lazysite-hestia-deploy.sh` (root) now installs `tools/lazysite-pool.pl` from the release to
  `/usr/local/lib/lazysite/tools/` (root-owned), `installers/systemd/lazysite@.service` into
  `/etc/systemd/system` (the deb unit with that one path and its sandboxing unchanged), writes
  `/etc/lazysite/pools/<domain>.conf` when there is none (`USER=` the CGI's user, `www-data`
  by default; `GROUP=www-data`), installs the `lazysite-fcgi` Hestia templates, enables
  `proxy` and `proxy_fcgi` in Apache, starts the pool and, once it answers on its socket,
  changes the domain's template to `lazysite-fcgi`. It records `pool=on` or `pool=off` in the
  site's registry entry. The updater keeps a site with that key in its rollouts.

threat delta
: A root process now starts for each site on a tarball host. It is the existing launcher: it binds
  the socket, chowns it to USER:GROUP 0660, drops to USER and execs the SITE's own processor,
  never the package's, and refuses `USER=root`. The new risk is where it is read from: it was
  `/usr/share/lazysite` on the deb host and is here a copy under `/usr/local/lib/lazysite/tools`,
  root-owned and written only by the deploy, so a site user cannot replace what root executes. The
  site's own `tools/` (which the site user can write) is not used. The pool runs as the user the CGI
  runs as today, so no file changes owner and the pool reads and writes what the CGI did. What a
  visitor can reach is unchanged in kind: the `lazysite-fcgi` template sends cookie-less anonymous
  page requests to the pool and keeps every session-bearing request, the manager, the auth wrapper
  and WebDAV on the CGI path, as on the deb flow. The deploy switches the template only after the
  pool answers a FastCGI request, so a pool that is down is never put in front of a site. No new
  sign-in method, input or restricted data. ADR 0007: a new service that starts as root (a
  privilege boundary, the drop in `lazysite-pool.pl`) may count as a trigger; flagged for the
  release manager.

controls
: t/tools/790 drives the deploy's pool functions against stubbed systemctl, Hestia and Apache: on
  by default, on twice, an upgrade that keeps it and restarts it, a pool that does not answer
  keeps lazysite-app, an unmet prerequisite is named, another template is untouched, the opt-out
  survives an upgrade, and the probe is a real FastCGI exchange. t/tools/791 holds the updater's
  scope. The unit passes `systemd-analyze verify` (lint 147) and keeps the deb unit's sandbox
  (`NoNewPrivileges`, `ProtectSystem=full`, `PrivateTmp`, `PrivateDevices`, `RestrictSUIDSGID`).

residual risk
: The launcher drops privileges with the code it always had; this adds only a second place to
  install it from. A root-owned file under `/usr/local/lib` is as safe as the host's `/usr/local`.
  `--pool off` and `pool=` in the registry entry are writable by root only. A pool conf an
  operator wrote by hand is never rewritten, so a hand-set `USER=` stays.

verdict
: confirmed by the release manager on 27 Nov 2026 (ruling 295). Drafted as: no new input reaches the engine; the
  new root surface is the existing launcher, run from a root-owned copy; the ADR 0007 question is
  the release manager's.

### 2026-11-27 - SM1497 (PENDING): a door reads an account's settings in its own process, behind a heal stamp

Assessment drafted by the developer agent (n879), confirmed by the release manager on 27 Nov 2026 (ruling 296). It fires no ADR 0007 trigger: it opens no door and widens no grant; it changes where one read of the account store is made, and writes one new file into the auth store directory.

what changed
: The manager API, the control API and MCP answered an account's capabilities by starting
  `tools/lazysite-users.pl --api` (`settings-get`, the call under `_user_caps`, whoami and the Groups
  page). `Manager::Common::users_api` now answers `settings-get` and `groups` in its own process through
  `Lazysite::Auth::Verify`, the library the tool answers them with, when a heal stamp
  (`lazysite/auth/groups-healed`) is current. The tool writes the stamp after an `--api` read verb has
  healed the group store.

threat delta
: A capability answer that differs from the tool's. The in-process read heals nothing (SM685), the tool
  heals on every `settings-get` (SM645), so an upgraded store could answer a role's old grants until a
  heal. A forged or stale stamp that makes a door skip a heal. A stamp file in the auth directory.

controls
: **The stamp names the state the heal looked at**: the capability list, the identity (inode, size,
  nanosecond mtime) of the tool, `.install-state.json`, `lazysite.conf`, `groups-settings.json`, `groups`
  and `bundles-adopted.json`. Any change, an upgrade, a group edit, a new extension capability or a
  legacy conf key, makes the stamp not current and the call is the tool's, which heals and stamps again
  (t/unit/users/549). A missing, unreadable or short stamp is "not current". **The answer is the tool's**:
  the same function derives it, with the tool's own address-rule setting, and it carries the tool's
  refusal for an unknown account and `store_readable` (t/integration/818 compares every cookie, token and
  MCP case byte for byte with the tool's). An operator-named tool (`LAZYSITE_USERS_TOOL`), root, no tool and
  no auth directory are always the tool's. The CLI never stamps; the stamp is a derived value, so a copy
  restored from a backup names other inodes and is not current.

residual risk
: **A write to the stores that lands between the heal and the stamp's stat** is stamped as healed
  (a window of microseconds; the next tool call heals). **A caller who can write the auth directory**
  could write a stamp, but that caller can write the stores themselves. **`partner-caps`** (MCP's OAuth
  path) still starts the tool. The `.0`, infinity and unwritable-code-point differences of the JSON
  backend are encoded by JSON::PP (lib/Lazysite/Json.pm), so the bytes of an answer do not change.

verdict
: confirmed by the release manager on 27 Nov 2026 (ruling 296). Drafted as: the read is the same derivation of the same
  stores, taken in this process only while the tool's last heal is still the store's state; the
  permissions and refusals are unchanged by the wire test.

### 2026-11-28 - SM1499 (PENDING): the Hestia deploy's pool probe sends a real request (follow-up after the first host)

Assessment drafted by the developer agent (n884), confirmed by the release manager on 28 Nov 2026 (ruling 298). A fix to the probe SM1499's entry assessed; no ADR 0007 trigger fires.

what changed
: `pool_answers` in `lazysite-hestia-deploy.sh` (run as root by the deploy) sent one FastCGI
  GET_VALUES record, which the pool's workers never answer, so every site was left on lazysite-app.
  It now opens the site's own pool socket and sends one `HEAD /` request with a front end's params
  and the User-Agent `lazysite-agent/deploy-probe`, and reads the answer's first record headers.

threat delta
: The probe is a request any visitor can already make through the front end, sent by root to the
  socket the deploy itself created, for the site's home page. It carries no cookie, no credential and
  no body. The engine answers it as the pool's user, as every request. The probe reads only the
  status line it gets back, and puts at most the first bytes in the deploy's WARN line, on the root
  console. The access log records it as bot traffic. No new door, input or grant.

controls
: t/tools/790 runs the probe against a real pool (the launcher and the processor under FCGI): it
  passes on a real answer and fails on a 5xx, a dead path, a stale socket and a non-FastCGI
  listener. Sabotage: the old probe, a probe accepting any bytes and one ignoring a 5xx each go red.

residual risk
: None beyond SM1499's entry. The probe asks for `/`, so a site whose home page is gated is
  answered with its refusal (a 3xx or 4xx), which passes; only a 5xx fails.

verdict
: accepted, confirmed by the release manager on 28 Nov 2026 (ruling 298). Drafted as: a local request any visitor can
  make, read for its status only; no ADR 0007 trigger.

### 2026-11-28 - SM1499 (PENDING): the lazysite-fcgi vhost routes pages to the pool by a rewrite, and the deploy asks Apache before it says so (follow-up 2)

Assessment drafted by the developer agent (n886), confirmed by the release manager on 28 Nov 2026 (ruling 299). A routing rule in the Apache vhost every pooled Hestia site renders, and a root deploy that rebuilds that vhost and makes one local request; no ADR 0007 trigger fires (no new door, input, grant or privilege).

what changed
: `lazysite-fcgi.tpl`, `.stpl` and `installers/apache/vhost-fcgi.conf.example` gain `RewriteRule ^ /lazysite-pool [PT,L]`
  with three conditions (the path is not under `/cgi-bin`, `/dav`, `/lazysite`, `/lazysite-pool`, `/vstats/` or
  `/error/`; it maps to no file; no `index.htm` or `index.shtml` in the requested directory), before the
  existing `FallbackResource /lazysite-pool`, which stays as a backstop. `FallbackResource` is not fired
  for a proxy `<Location>`, so on the first Hestia host no page reached the pool. `lazysite-hestia-deploy.sh`
  (root) rebuilds the vhost of a pooled site rendered from an older template revision and, before it says
  the pool is on, asks Apache for `/` with `curl` at the rendered vhost's own address and port. The pool unit
  starts at `LAZYSITE_LOG_LEVEL=WARN` (the processor keeps that level across requests) so INFO lines stop
  reaching the site's error log.

threat delta
: Which requests reach the pool that the old rules kept on the CGI path or refused. None that the
  old rules kept on the CGI path: the rewrite is the last routing rule, after every rule that ends in `[L]`,
  so a request any of them claims never gets there. In the order Apache reads them: (1) SM797, the source-type
  extensions (`.md`, `.conf`, `.pl`, `.php`, `.htaccess` and the rest) go to the auth wrapper whether or not
  the file exists; (2) SM223, with an ACL store, an existing static file, an extension-less path with a static
  sibling and a static home go to the auth wrapper; (3) the static-home rule and the SM133 migration rules serve
  an existing `.html`/`.shtml` sibling or `index.html` directly; (4) a request bearing the `lazysite_auth` session
  cookie, for a path that is not a file, goes to the auth wrapper; (5) this rule; (6) `FallbackResource`, which
  does nothing for a proxy target. `/cgi-bin/` and `/dav` are excluded by name, as the cookie rule does, and
  keep their `ScriptAlias`; `/lazysite/` is excluded and keeps `Require all denied` (403 on the host, and in
  the real-Apache test); `/lazysite-pool` is excluded so `PT` cannot match its own target, and a direct request for
  it still reaches the pool as an unknown page, as the template always said. `/vstats/` and `/error/` are
  Hestia's own `Alias` directories (statistics, error documents), excluded so the rewrite, which runs before
  `mod_alias`, does not take them. What is new is the set the intended design always had and no host ever ran:
  an anonymous request, with no session cookie, for a URL that maps to no file, goes to the pool, which is
  the whole point of the template; the pool is anonymous by design, never believes the trust sentinel (SM1181)
  and applies the site's ACLs itself. The one difference from what `FallbackResource` would have done: a request
  for a directory (there is no file at that path), such as `/` or `/manager/`, is also sent to the pool rather than
  answered by `mod_dir`'s directory handling; before, Apache answered it with the stock 403 or its `DirectoryIndex`
  file. The `DirectoryIndex` files (`index.htm`, `index.shtml`) are kept by the two conditions, so an overlaid
  static site is unchanged. Nothing is sent to the pool that was refused by a rule: `Require all denied` and the
  `ScriptAlias` surfaces are untouched. The deploy's request is the one any visitor can make, sent by root to
  the site's own vhost address with `--resolve` and `-k`, for `/`, with no cookie and no body; its answer's
  status and `<title>` are read and at most a status and the URL go into the WARN line. The unit's
  `Environment=` line lowers the stderr level of one process; the engine's audit and visitor logs and its
  syslog forwarding (WARN and above by default) are unchanged.
  The manager API, the control API and MCP now send `Cache-Control: no-store, private` on every answer,
  refusals and errors included, from one helper per door (the header the manager pages send): a shared
  cache can no longer keep one caller's answer. A response header only; nothing is read or granted.

controls
: t/tools/790 renders the real `lazysite-fcgi.tpl` as Hestia does and runs it under a real Apache with a real
  pool behind it: `/`, a page and a 404 page are the pool's; a static file is served from disk; `/lazysite/` is
  403; `/about.md` and a request with the session cookie go to the auth wrapper (a stand-in script that says
  it ran), not the pool; `/cgi-bin/` is its own alias; `/vstats/` and `/error/` are Apache's own; a directory
  with `index.shtml` is answered by Apache; and the same file without the rewrite answers Apache's stock page
  (the control). The deploy is tested against a stubbed curl and Hestia: a pass, a 3xx, a stock 403, a 404, a
  503, a stock page with status 200, no answer, no vhost; a stale vhost rebuilt, a current one left; each failure
  puts lazysite-app back with the status in the WARN. A real pool at the unit's level has no INFO on stderr and
  still has a WARN. Sabotage: removing the rewrite, the routing check, the rebuild, the status test, the unit's
  level and the processor's capture each turn t/tools/790 red. t/integration/819 holds each door's signed-in
  answer, refusals and errors to the cache header, and removing the header from either helper turns it red.

residual risk
: A rewrite is evaluated before the aliases, so a future `Alias` added to the template needs the same
  exclusion as `/vstats/` and `/error/`; t/tools/790's `/vstats/` and `/error/` requests would show the miss for
  those two only. A vhost hand-edited after Hestia rendered it, to a revision the template does not carry, is
  rebuilt on the next deploy (the edit is lost; the template says so at its top). The pool at WARN means a
  site whose operator wants the engine's INFO lines sets `LAZYSITE_LOG_LEVEL=INFO` in its pool conf or
  `log_level: INFO` in `lazysite.conf`. The routing check asks over `https` with `-k` from the same host, so it
  proves the vhost's routing, not the certificate. A site whose home page answers with a status the check
  refuses (a 4xx or 5xx) is put back on lazysite-app and the WARN names the status.

verdict
: confirmed by the release manager on 28 Nov 2026 (ruling 299). Drafted as: the rewrite is the last routing rule, so it admits
  nothing that an earlier rule claims or a `Require all denied` refuses; the new requests it sends to the pool are
  the anonymous, file-less ones the template was always meant to; the deploy's request is a visitor's, read for
  its status; no ADR 0007 trigger.

### 2026-11-28 - SM1511 (PENDING): a log line names the page from REQUEST_URI when the web server sets no REDIRECT_URL

Assessment drafted by the developer agent (n887); confirmed by the release manager on 28 Nov 2026 (ruling 302). The engine's log lines now carry a visitor-supplied value in a field that used to read `-` on a pooled site, so what reaches the log, and what is kept out of it, is assessed.

what changed
: One helper picks the page a log line names the way the routing picks the URL: `REDIRECT_URL`, else `REQUEST_URI`, less the query string, else `-` (`_request_page` in `lazysite-processor/request.pm`, `request_page` in `Lazysite::Util` for `Lazysite::Fetch`; t/lint/672 holds the two the same). The 84 log calls that passed `$ENV{REDIRECT_URL} // '-'` as their page now call it.

threat delta
: On a pooled Apache site (0.17.6's `RewriteRule ^ /lazysite-pool [PT,L]`) the page field of every engine line was `-` and is now the requested path, taken from `REQUEST_URI`, which a visitor chooses. Three things are kept out of the log. The query string, which can carry a token or an address, is cut off before the value is used. Control characters (`\x00-\x1f`, `\x7f`) are removed, so a request cannot forge or split a log line. The path stays percent-encoded as sent, so nothing is decoded into a line. The path itself was already written to the log by the access and bad-URL records and by the other log calls that name `$uri`. No decision reads the value; it is only logged.

controls
: t/integration/820 delivers a request as the pool rewrite does (`REQUEST_URI` with a query string holding a token and an address, no `REDIRECT_URL`) and holds the WARN line to the page without either; it fails with a log call put back to `$ENV{REDIRECT_URL} // '-'`. t/lint/672 refuses a log call that passes `REDIRECT_URL` alone as its page and pins the two copies of the helper to one definition.

residual risk
: A long or odd path is logged as the visitor sent it, as the other lines that name `$uri` already do. Apache's `proxy_fcgi:error AH01071` prefix is Apache's tag for anything a FastCGI application writes to stderr and stays.

verdict
: accepted, confirmed by the release manager on 28 Nov 2026 (ruling 302). No ADR 0007 trigger fires: nothing is added to what a visitor can read, grant, reach or change; only the engine's own log line names a page it used to name `-`, with the query string and control characters removed.

### 2026-11-28 - SM1510 (PENDING): a pooled site's vhost rebuild renders the nginx files too, and the stale check has one definition

Assessment drafted by the developer agent (n888); confirmed by the release manager on 28 Nov 2026 (ruling 301). A root deploy script calls one more Hestia command and reads the same rendered files the updater reads; no ADR 0007 trigger fires (no new door, input, grant or privilege).

what changed
: `lazysite-hestia-deploy.sh` (root) rebuilds the vhost of a pooled site with Hestia's `v-rebuild-web-domain USER DOMAIN yes`
  where it ran `v-change-web-domain-tpl USER DOMAIN lazysite-fcgi yes`, and also after the first switch to the pool, when
  the files Hestia rendered are older than the release's templates. The rebuild renders the Apache files and the nginx files
  (lazysite-proxy) from the templates Hestia holds, on the template the domain already has; the old call rendered the
  Apache files only. The stale check moves into one sourced file, `installers/hestia/lazysite-hestia-vhost.sh`, which the
  updater's VHOST column and summary line use too: the Apache files are read against the web template's revision, the
  nginx files against lazysite-proxy's. Template revision lines are not changed by this entry.

threat delta
: What the rebuild touches that the old call did not: the nginx files of one domain, `nginx.conf` and `nginx.ssl.conf`, which
  Hestia renders from the lazysite-proxy template on the same host. They are the files the proxy layer serves from; a site
  whose nginx files were older than the template (the 0.15 and 0.16 sites that still pass the client's own
  `X-Forwarded-For`) now takes the current ones on the deploy that rebuilds it, instead of waiting for an operator's
  `v-rebuild-web-domain`. That is the direction of the security fix, not a widening. The command, its arguments (the Hestia
  user and the domain the deploy already validated, the literal `yes`) and the privilege (root, as the deploy already is)
  are the ones of the call it replaces; the deploy passes no visitor-supplied value. The second change is a read of the
  rendered files by the same shell function, with no new file read.

controls
: t/tools/790 drives the deploy's function block against a stubbed Hestia: a pooled site with current Apache and old nginx
  files is rebuilt in full and then reads current; a current vhost is not rebuilt; a refused rebuild is a WARN and puts the
  site back on lazysite-app; the first switch ends with the nginx files current. t/tools/793 holds the deploy's stale check
  and the updater's VHOST column to one verdict across a matrix of rendered directories, with the Apache and nginx files on
  different revisions. t/lint/135 holds each template's revision to its content in both directions against the last tag.

residual risk
: `v-rebuild-web-domain` re-renders every file Hestia holds for the domain, not only the Apache files the old call did, and
  Hestia re-applies its own docroot permissions on a rebuild; the `lazysite-fcgi.sh` rebuild hook puts them back, as the
  lazysite-app hook does (docs/OPERATOR.md). The updater refreshes Hestia's copies of the templates before it runs any
  deploy, so a rollout renders the nginx files from the release's lazysite-proxy template; a deploy run on its own, on a
  host whose Hestia copy is older, renders the older nginx files and the next rollout says "rebuild" again, which is the
  report being right.

verdict
: confirmed by the release manager on 28 Nov 2026 (ruling 301). Drafted as: the same command family and privilege as the call it replaces,
  with the same operands, rendering two more files from a template lazysite already ships; no ADR 0007 trigger.

### 2026-11-28 - SM1509 (PENDING): a form delete removes the form's rules file and an empty submissions file, and names what it keeps

Assessment drafted by the developer agent (n889), confirmed by the release manager on 28 Nov 2026 (ruling 302). A form delete, reachable by a token, an MCP grant and a signed-in manager, now unlinks up to two more files under the reserved `lazysite/` tree; no ADR 0007 trigger fires: it opens no door, widens no grant and takes no new input.

what changed
: `Manager::Extensions::action_form_delete`, the one routine behind the manager, the control API's
  `form-delete` and MCP's `delete_form`, removes `lazysite/forms/NAME.rules` (the sidecar the engine
  derives at render, SM934) and `lazysite/forms/submissions/NAME.jsonl` when that file is 0 bytes. A
  non-empty submissions file is kept. The answer lists `removed_files` and `kept` (each kept file with the
  reason): a rules file that cannot be unlinked, a non-empty submissions file, a store configured
  elsewhere, a template, and verify holds for the form (counted, not touched). `lazysite check` names a
  `.rules` file and an empty submissions file that no registered form owns, with the `rm` command; it
  removes nothing.

threat delta
: A visitor-reachable door now deletes files under the reserved `lazysite/` tree, which `delete_file`
  refuses on purpose. The risks are a path built from input, a delete of personal data, and a delete of
  a file that is not the form's.

controls
: **Which capability gates each door**: the same `manage_forms` as before and nothing new. The cookie
  door and the token door through `%COOKIE_CAP` and the `form-delete` row of `ControlApi::Actions`
  (`manage_forms`), MCP's `delete_form` (`cap => manage_forms`); a domain-confined caller is refused a
  form no page of its own binds (SM976 F2) before the routine runs. The confirmation naming the form
  stays. **The path is built from the registered name only**: the routine has already held the name to
  `/\A[A-Za-z0-9_-]+\z/`, refused the reserved configs and found `NAME.conf` on disk, so each path is
  `lazysite/forms/` or `lazysite/forms/submissions/` plus that name and a fixed suffix; no request value
  reaches a path. **A name that fails the form-name rule removes nothing**: it is refused at the top, before
  any file is looked at (t/unit/manager/981 tries `../forms/NAME`, a dotted suffix, a slash, a NUL and an
  empty name against a rules file that stands). **Personal data is never removed**: the delete already
  refuses a form that has stored rows; a file that is not 0 bytes, a symlink and a store a handler
  configures elsewhere are kept and named. The submissions file is unlinked only when `-f`, not a symlink
  and `-z`. Tests: t/unit/manager/981, t/integration/822 (all three doors), t/tools/793 (the check).

residual risk
: **A form page that still exists writes the rules file again at its next render** (SM934); the delete
  does not edit pages, as before. **A store configured elsewhere**, and a template, are left in place and
  named, so a sysop removes them by hand. **The empty-file test and the unlink are two steps**: a row
  written between them is lost with the file; the form is already unregistered, so nothing delivers to
  it. The check's orphan finding is advice, and names only files whose form is gone.

verdict
: confirmed by the release manager on 28 Nov 2026 (ruling 302). Drafted as: the same capability, the same confirmation
  and the same refusals as before; the added paths come from the registered name only; a non-empty store
  and everything else per-form is kept and named; no ADR 0007 trigger.

### 2026-11-28 - SM1508 (PENDING): the processor's Timing lookup stops at the first lib that has the module

Assessment drafted by the developer agent (n890), confirmed by the release manager on 28 Nov 2026 (ruling 302). It fires no ADR 0007 trigger: it opens no door, widens no grant and reads no new path; it stops a search that already ran, one candidate earlier.

what changed
: `lazysite-processor.pl` looked for `Lazysite/Timing.pm` with a `grep` over four candidates
  (`$bin/lib`, `$bin/../lib`, `$bin/../../lib`, `$DOCUMENT_ROOT/../lib`) and took the first match. It now
  walks the same list in the same order and stops at the first match. The module that is loaded is the
  same one in every layout; only the stats after the first match are not made. The rest of the change
  is in `tools/bench-surfaces.pl` (a measuring tool, never run by a request).

threat delta
: None by design. The set of candidates, their order and the `-f` test are unchanged, so no layout
  loads a different `Timing.pm`. A candidate that sits later in the list and would have been stat'ed is
  now not touched, which removes a probe of a directory above the engine (`$bin/../..`,
  `$DOCUMENT_ROOT/..`) on every request when the engine has its own `lib`.

controls
: t/tools/795 traces the processor's startup with strace in a tree that has its own `lib` and holds that no
  other candidate for `Timing.pm` is stat'ed (it fails against the grep). The first match is what loads,
  as before: the whole suite loads the engine through it.

residual risk
: A layout whose first candidate holds a stale or foreign `Timing.pm` loads it, as before (the first
  match always won). The module is optional and has no dependency but `Time::HiRes`.

verdict
: confirmed by the release manager on 28 Nov 2026 (ruling 302). Drafted as: the same first match loads, the probe
  of directories above the engine is fewer, no ADR 0007 trigger.

### 2026-11-28 - SM1517 (PENDING): a full backup that finished before its request looked is started, not refused

Assessment drafted by the developer agent (n892), confirmed by the release manager on 28 Nov 2026 (ruling 302). It fires no ADR 0007 trigger: it opens no door, widens no grant and reads no new path; it stops the engine deleting a backup it has just taken.

what changed
: `action_backup_start` (`lib/Lazysite/Manager/Backups.pm`) detaches the worker and then checked that the worker's pid marker existed before answering. The marker is removed when the backup ends, so a worker that finished first (a small site, a request descheduled for a moment) left no marker, and the request answered "could not start the backup process" and unlinked the finished archive. The check now accepts a marker or a non-empty archive in the claimed name (the archive is placed before the marker is removed). A claim with neither is refused as before.

threat delta
: None by design. The same caller reaches the same action; the only change is that a successful backup is no longer discarded. The refusal for a worker that never started is unchanged.

controls
: t/unit/manager/982 runs the worker to its end before the request looks and holds that the backup is answered started, its archive stays and it is listed (it fails against the old check).

residual risk
: A worker that failed quickly (tar refused) removes its claim and marker, and the request still answers "could not start", as before; the audit trail carries the worker's own outcome.

verdict
: confirmed by the release manager on 28 Nov 2026 (ruling 302). Drafted as: a finished backup is kept and reported, no change to who may take one, no ADR 0007 trigger.

### 2026-11-28 - SM1518 (PENDING): the pool creates store files 0660 or narrower, and the check holds the stores' files and directories off other users

Assessment drafted by the developer agent (n894), confirmed by the release manager on 29 Nov 2026 (ruling 308).

what changed
: R1: `write_heal_stamp` gives the stamp its directory's group (`Util::secure_write_perms`), as every store write does; on
  a Hestia host, where the stores' group is already www-data, this changes nothing. R2: the pool launcher sets umask 007 before it execs the engine, and the
  `lazysite@.service` units (the deb's and the tarball flow's) carry `UMask=0007`, so a file a worker creates with a
  bare open is 0660 at most (it was 0644 under systemd's 0022: a form submission on edge). R3: `lazysite check` walks
  lazysite/auth and lazysite/forms and WARNs each file others can read and each directory others can enter, and
  `--fix` makes them 0660 and 2770; the three Hestia scripts that blanket-chmod every directory 2775 then take the
  directories below the two stores back to 2770; the file handler makes a missing submissions directory 0770.

threat delta
: Closes a local-user read of form submissions (personal data) on a shared host: the submissions directory was 2775 and
  its files 0644 or 0664. The narrower umask also applies to files the pool writes outside the stores; the engine's
  own writers that the web server must read (the page cache) set their umask around the write, and the socket's mode is set
  explicitly. No door, input or grant is added. R2 changes no user: which account the pool runs as was open when this was drafted (www-data via
  lazysite-hestia-deploy.sh, the panel user via lazysite-hestia-domain.pl --fcgi); the release manager decided it
  (ruling 310, the site user) and the launcher's group set (ruling 311); see the 2026-11-29 entry for n902 below.

controls
: t/integration/823 starts the real launcher under umask 022 and proves a file a worker creates is 0660; t/tools/796
  proves the check names and `--fix` repairs a 0644 submissions file, a 0664 lock, a 0644 stamp and a 2775 submissions
  directory; t/tools/799 holds the three scripts' narrowing pass; t/unit/auth/77 holds R1. Each fails on the old code.

residual risk
: A pool run as www-data cannot be read by the site user through the directory's group alone when the site user is not in
  www-data's group (the edge host): R2 narrows 0644 files to 0660 www-data, which the site user cannot read either.
  That was the user decision, taken in rulings 310 and 311 (the n902 entry below). The form delete leaves a submission's `.lock` file (a separate
  finding). A pool started by hand under a different umask is covered by the launcher, not the unit.

ADR 0007 trigger
: None fires on the narrowing. It may fire on R2 if the release manager reads "the umask of the account that runs the
  request path" as a grant; the verdict is theirs.

verdict
: confirmed by the release manager on 29 Nov 2026 (ruling 308). Drafted as: the narrowing is contained and no ADR 0007 trigger fires on it; the umask of the account that runs the request path is not read as a grant.

### 2026-11-28 - SM1520 (PENDING): the extension list is kept while the scripts it was built from are unchanged, with no age limit

Assessment drafted by the developer agent (n897), confirmed by the release manager on 29 Nov 2026 (ruling 308). This is option A of SM1520, which the release manager keeps (ruling 309; options B, C and D are in the filing). It changes how long a cached answer about the installed extensions is trusted, so what that answer decides is assessed.

what changed
: `action_extension_list` (`lib/Lazysite/Manager/Extensions.pm`) trusted `lazysite/cache/extension-list.cache` for 60 seconds, then ran `perl <script> --describe` for every extension (20 on the shipped tree). The cache is now trusted while its recorded fingerprint holds (the extensions directory, every script's size and mtime, and the stats visitor-trails directory), with no age limit. `_enabled`, the one part of a listed extension that comes from `lazysite.conf`, is no longer stored: it is read from the conf on every call and the list is ordered from it. A build that dropped an extension (an overrun of its two-second budget, or an empty answer) is kept too, marked `partial` with the time it was built, and is trusted while its fingerprint holds AND it is younger than 60 seconds (the old limit); after that the next call rebuilds, so a transient overrun does not become permanent. A complete build has no age limit. `whoami` reads the list once (`site_capabilities` takes it as an argument).

threat delta
: The cached list carries descriptors only; whether an extension may run is decided elsewhere (`extension_enabled` reads the conf at the moment of use) and is untouched. What changes is the window in which a script replaced with the same size and the same mtime would be described by its old descriptor: 60 seconds before, unbounded now. Replacing an extension script already needs write access to the engine's extension files, which is code execution by itself, and the descriptor is metadata the manager shows. A cache file written by someone else still has to carry the exact fingerprint to be used. The `_enabled` flag a client sees cannot go stale, because it is never cached. Every `--describe` the registry runs was read: all answer from their own file, and the one that reads another file (`stats.pl` lists the days that have a trails file) has that directory in the fingerprint.

controls
: t/unit/lib/327 counts the `--describe` runs across calls with the cache file aged ten minutes and holds that an unchanged tree runs none, that an enable or disable in the conf is seen at once (and by `site_capabilities`) with none, that a changed script and a new trails directory or day rebuild the list, and that a list built without an extension that gave no answer is kept as partial (a second call within 60 seconds runs no `--describe`), is rebuilt once it is older than 60 seconds, and is replaced by a complete list when the extension answers. The partial-list case fails against the old code.

residual risk
: A script replaced in place with its size and mtime restored shows its old descriptor until something else changes; the descriptor is not an authority, and `extension-enable` and `-disable` still delete the cache. The first call after the cache file is absent (a new site, a purge) still runs every `--describe` once. An extension dropped by an overrun stays out of the Extension Manager for up to 60 seconds, as it did before the SM1520 change, and a drop that recurs is rebuilt at most once a minute; the dropped-extension log line is written at each build.

verdict
: confirmed by the release manager on 29 Nov 2026 (ruling 308); option A kept (ruling 309). Drafted as: a cached fact about the installed code is trusted for longer (the age limit is removed), no decision reads the cached descriptors for access and nothing is added to what a visitor can read, grant, reach or change; contained.

### 2026-11-29 - SM1519 (PENDING): a cookie-less static request on a site with access rules is decided by the pool

Assessment drafted by the developer agent (n895), confirmed by the release manager on 29 Nov 2026 (ruling 308). This may be an ADR 0007 trigger: it moves where an access decision is made for anonymous static requests, from the auth wrapper's per-request process to the persistent pool worker. The release manager confirmed it contained.

what changed
: In `installers/hestia/lazysite-fcgi.tpl`, `lazysite-fcgi.stpl` and `installers/apache/vhost-fcgi.conf.example`, three rewrite rules now sit in front of the three SM223 wrapper rules. They carry the same conditions (the ACL store beside or inside the docroot, the file or clean-URL or static-home test) plus no `lazysite_auth` cookie, and keep `/cgi-bin`, `/dav`, `/lazysite` and `/lazysite-pool` out. A match goes to `/lazysite-pool` instead of `/cgi-bin/lazysite-auth.pl`. A request with the cookie, and every request the SM797 source-type rule claims, keeps the wrapper. The two Hestia templates' revision line moves to 2026-11-28b so the updater asks for a rebuild. No engine code changed.

threat delta
: The decision on an anonymous static request is taken by the pooled processor, not by the processor exec'd behind the wrapper. Both run the same `_serve_content_static` and `_acl_refused`, and a request without the session cookie carries no identity in either: the wrapper sets none for it, and the pool is anonymous by design and never believes `LAZYSITE_AUTH_TRUSTED` from its parameters (t/integration/291). A client-sent `X-Remote-User` is unset by the template on the new route as on the old, and the worker would ignore it besides. The pool process is long-lived, so the ACL store is read through the worker's own cache, which re-reads on a change (t/integration/110). If the pool is down, a static on such a site now fails (503) where the wrapper would have answered; it fails closed, as pages already do.

controls
: t/integration/824, part 1, runs the same requests through the real wrapper with no cookie and through a real pool worker with no `X-Remote-*` headers and compares the whole answer (status, Location, Content-Type, Cache-Control, ETag, Last-Modified, Content-Length, Content-Range, body) for a protected file, a protected clean URL, a public file, a public clean URL, a static home, a conditional GET, a range, a forged identity header and a forged sentinel. Part 2 drives both pooled templates through a real Apache in front of a real worker, with a marker in the wrapper that shows the route: the pool decides a cookie-less request, the wrapper keeps one with the cookie, a forged `X-Remote-User` opens nothing, `/lazysite/` and `/cgi-bin/` stay on their old route. It fails against the old templates. t/integration/96 and t/lint/31, 131 and 135 pin the templates.

residual risk
: A site on a rendered vhost keeps the old rules until its vhost is rebuilt (the revision line makes the updater say so). The protected-file decision now rests on the pooled processor's copy of the ACL store matching the store on disk; the worker re-reads it on a change. The sign-in carve-out (a request with the cookie) is unchanged.

verdict
: confirmed by the release manager on 29 Nov 2026 (ruling 308). Drafted as: possible ADR 0007 trigger (the place an anonymous static access decision is made moves), no new door, grant or privilege, behaviour equal on every request tested.

### 2026-11-29 - SM1518 (PENDING): the Hestia pool runs as the site's own user and keeps the web group, and a store write narrows the umask (rulings 310, 311, 313)

Assessment drafted by the developer agent (n902), confirmed by the release manager on 29 Nov 2026 (ruling 314). Possible ADR 0007 trigger: it changes which unix account the request path runs as on a tarball Hestia host, and the groups that account holds. Both are the release manager's own rulings (310 and 311); the verdict is theirs.

what changed
: R1, the account (ruling 310): `lazysite-hestia-deploy.sh` writes a new pool conf with `USER=<site user>` (it wrote `www-data`), as `lazysite-hestia-domain.pl add --fcgi` already does. A conf with exactly `USER=www-data` (the old default) is rewritten to the site user by the next deploy or rollout, and the pool is restarted; the permission pass that runs first on every deploy already hands the stores to `<site user>:www-data`. Any other `USER=` is left alone; a second run changes nothing. The daemon conf takes its `USER=` from the pool conf, so it follows. R2, the groups (ruling 311): `tools/lazysite-pool.pl` drops to the site user, keeps its primary group and adds the conf's `GROUP` (`www-data`, the socket's group) as ONE supplementary group, `$) = "gid gid sock_gid"`, no initgroups, and verifies after the drop that the group set is exactly that. It used to collapse to the primary group alone. The stores stay `<site user>:www-data`, directories 2770 setgid, files 0660. R3: `lazysite check`, on a site with a pool conf, names a store path under `lazysite/auth` or `lazysite/forms` owned by anyone other than the site user or the pool conf's USER (www-data included: ruling 313), or not in the conf's group; `--fix` gives it to the site user and the conf's group. The same conf's group is no longer called a "shared web group". R4, SM1518 follow-up (ruling 313): the 0.17.8 umask 007 is in the pool launcher only, but a form POST (`/cgi-bin/form-handler.pl`) and the manager API (through the auth wrapper) are CGIs the web server runs as www-data under its umask 0022, so on edge a submission file was 0644. The CGI entry points set no umask (a page, an upload or a DAV put keeps the web server's default). Instead `Lazysite::Util::store_umask` narrows the umask to 007 for the length of a store write and puts the caller's back: it is held by the form submission append, the upload staging, the submitter-send record, `_write_text` (form and handler registrations), `store_lock`, the submissions rewrite (delete, confirm, approve), the auth stores' writers (ACL, the verify stamp, address profiles, settings and the account lock, passkey challenges) and the auth wrapper's own secret, rate and account writes. A new form registration is created 0660 (it was an explicit 0664, which no umask narrows). The derived `NAME.rules` is an explicit 0640 chmod and is unchanged.

threat delta
: The pool no longer runs as www-data: a flaw in the engine that gives code execution in the pool now runs as the site's own user, which owns that site's content, code and stores, instead of www-data, which the web server's CGI wrapper and every other site's CGI on the host also are. It also now holds group www-data, so it can read and write any file on the host that is group-writable by www-data (other sites' stores are `<their user>:www-data` too, 2770). That is the same reach the pool had as www-data and the wrapper still has; the narrowing is that the pool no longer owns files as www-data. A site user is never put in www-data's group by this; only the pool process holds it, and only the one group. Nothing is added to what a visitor can read, grant, reach or change. R4 narrows: a store file a CGI creates is no longer readable by every account on the host; nothing else the CGI writes changes.

controls
: t/integration/825 holds the launcher's group list and its check (the drop needs root, so the two decisions are tested as the launcher states them, and the source is held to use them and to call no initgroups). t/tools/790 holds the new conf's `USER=` and the migration (moved, comment and tuned keys and mode kept, restarted, second run byte-identical, a tuned `USER=` untouched). t/tools/800 holds the check's findings and `--fix`. t/unit/forms/79 runs form-handler.pl as a CGI under umask 022 and holds the submission 0660, a new registration 0660, a store lock 0660, the caller's umask back after a store write (also when it dies), a content file written afterwards by the same process 0644, and no process-wide umask in any entry point. t/tools/800 holds that a store owned by the web server's user is named. Each fails against main.

residual risk
: The drop's group set is verified in the launcher only after it has been made, so a failure is a refused start, never a pool running with the wrong groups. A file the wrapper (www-data) creates is `www-data:www-data` 0660, readable by the pool because the pool holds group www-data; a store directory that is not setgid www-data, or a file outside the stores that is group-only readable by another group, is not reached by this, and the check names only the two stores. A site whose pool conf was edited by hand to another `USER=` keeps it. A host where the web server's user is not named `www-data` sets `GROUP=` and `LAZYSITE_WEB_USER` as before. The wrapper (www-data) still creates store files as www-data, and the check now names them (it no longer accepts the web server's user as an owner) until `lazysite check --fix` gives them to the site user; a site is therefore reported until that is run, and again after the wrapper writes. The store umask covers the writers listed above, found by reading the code; a writer under lazysite/auth or lazysite/forms not on the list is still under the web server's umask, and `lazysite check` names a file it leaves world-readable (SM1518 R3). The Hestia hook scripts' blanket 2775 pass is unchanged and is undone for the stores by SM1518's second pass.

ADR 0007 trigger
: May fire: the identity the request path runs as, and its group set, change. The release manager decided both (rulings 310, 311); the verdict on the assessment is theirs.

verdict
: confirmed by the release manager on 29 Nov 2026 (ruling 314). Drafted as: possible ADR 0007 trigger (the request path's identity and group set change, by rulings 310, 311 and 313), no new door, grant or privilege for a visitor, the store umask narrows; contained.

### 2026-11-29 - SM1528 (PENDING): the files API takes a path as sent or refuses it, and a confined account is answered git-status

Assessment drafted by the developer agent (n904), confirmed by the release manager on 29 Nov 2026 (ruling 316). Two parts touch what a confined account can reach, so both are assessed; neither adds a door or a capability.

what changed
: (1) `action_list` (`lib/Lazysite/Manager/Files.pm`) no longer strips every character outside `[a-zA-Z0-9/_.-]` from the path it is given. It takes the path as sent, and the one character rule is now `Common::path_char_fault`, asked by `validate_path` (every other files action) and by `list`: NUL and the other control characters and DEL are refused, naming the character; everything else is a name. (2) `_confine_scope` (`lazysite-manager-api.pl`) no longer asks the scope check about `git-status`, which names no path: the `/` it defaults to was refused for every account whose scope does not cover `/`. (3) The words of the list refusal and of the scope refusal change; the kinds and codes do not.

threat delta
: (1) `list` could be asked only for folders spelled in the old set, and now for any spelling `validate_path` already accepted for mkdir, read, save, move, copy and delete. What bounds a listing is unchanged and ran after the strip: `realpath` against the tree's root (SEC-2026-07 H3), `is_blocked_path` and `is_blocked_config` on the canonical path (SM268 04-F5), the scope checks at the doors, and the `..` spelling still resolving before it is judged. A character the strip removed cannot reach anything the others could not: the path is a literal name, never a pattern or a command. The control-character refusal is new on every files action: a name with a newline or NUL, which no manager creates, is refused where it was passed to the file system. (2) A confined account (a token or a cookie manager whose `dav_scope` does not reach the docroot) is now answered `git-status`, and receives `ok` and `enabled` only: whether content history is on, which is all the History control in files.md and edit.md reads. It gets no health verdict, commit count, lock or repository state, nothing else about the whole site's history (`Files::action_git_status` cuts the answer for a caller with `REQUEST_CONFINED` set and scopes that do not reach the docroot). The operator, and an account whose scope reaches the docroot, get the answer they always had. The scope check still refuses every action that names a path outside the scope.

controls
: t/unit/manager/985 makes, lists, reads, saves into, renames, copies in and deletes folders named with a space, a parenthesis, an apostrophe, a comma, an ampersand and an accented letter, refuses a newline, NUL and tab by name on list, validate_path, mkdir, read and delete, and holds the four refusal causes. t/integration/826 runs a confined cookie account through the real manager API: git-status answered, the scope still refusing `/sites/other` in the new words, and a space folder made and opened. Both fail against the old code (the proof is in the hand-back). t/lint/16 (scope enforcement) and t/unit/manager/63 (listing confinement) still pass.

residual risk
: A confined account learns one bit about the site, whether content history is on; the per-file History control it was already offered on pages it may read reveals the same. A MCP or WebDAV scope refusal keeps its own wording (the manager API's files actions carry the new one).

verdict
: confirmed by the release manager on 29 Nov 2026 (ruling 316): contained, no ADR 0007 trigger. Drafted as: a confined account is now told one site-level bit it was refused (whether history is on, part 2), which names no path and grants no reach.

### 2026-11-29 - SM1522 (PENDING): a stale registry request sends the copy it judged stale

Assessment drafted by the developer agent (n906), confirmed by the release manager on 29 Nov 2026 (ruling 316). A change in the registry serving path (`lazysite-processor/registries.pm`), so assessed, though what is served does not change.

what changed
: `_serve_registry` opened the registry after it had scheduled the detached rebuild of a stale one, so a fast rebuild could rename its result into place first and the request sent the new file. It now opens the stale file first and reads the body from that handle; a rename replaces the directory entry, not the open file. A missing registry is still built inside the request, and a failed schedule still rebuilds in the request and then opens the result.

threat delta
: None. The file sent is the same file, at the same path, that the request already chose to serve; the order of two steps changes. No new path is read, no header changes and no visitor input reaches the open.

controls
: t/unit/processor/264 replaces the scheduler with one that renames a fresh file into place before it returns, and holds that the request still sends the stale copy; it fails against the old code. t/unit/processor/141 keeps the end-to-end case.

residual risk
: None found. A visitor can be sent a registry up to one rebuild older than the newest, as SM1152 already allows.

ADR 0007 trigger
: None expected: no identity, grant, reach or stored data changes. The verdict is the release manager's.

verdict
: confirmed by the release manager on 29 Nov 2026 (ruling 316): contained, no ADR 0007 trigger.

### 2026-11-29 - SM1524 (PENDING): `stats.pl --describe` answers where no lib sits beside the script

Assessment drafted by the developer agent (n906), confirmed by the release manager on 29 Nov 2026 (ruling 316). A change in an extension script the manager runs, so assessed, though it only completes an answer.

what changed
: `_trail_days` (`extensions/stats.pl`) asks the resolver for the trails directory inside an `eval`; where `Lazysite::Paths` cannot be loaded it returns no days, the answer a site with no trails directory gives, and `--describe` prints. Only the directory lookup is guarded; every other `_lz` caller still dies as before.

threat delta
: None. The descriptor is metadata the manager already shows; with the lib it is byte-identical. Without a lib the extension list now includes stats, which is installed code the site already has, enabled or not by the conf as before (`extension_enabled` is read at the moment of use and is untouched).

controls
: t/unit/lib/328 runs a copy of the script with no lib beside it and holds a valid descriptor with an empty `choices` list; it fails against the old script (exit 2, no output).

residual risk
: None found. The days offered still come from the fingerprinted trails directory (SM1520).

ADR 0007 trigger
: None expected: nothing a visitor can read, grant, reach or change moves. The verdict is the release manager's.

verdict
: confirmed by the release manager on 29 Nov 2026 (ruling 316): contained, no ADR 0007 trigger.

### 2026-11-29 - SM1526 (PENDING): a select, radio or checklist field accepts only a value its form offered

Assessment drafted by the developer agent (n907), confirmed by the release manager on 29 Nov 2026 (ruling 316). No ADR 0007 trigger fires on the developer agent's reading: no new door, input, grant or privilege; the form handler refuses more of what a visitor posts, and the release manager decides.

what changed
: The render writes each chooser's options into the form's derived rules sidecar (`options`, plus `choice` one or many and `qty` for checklist-qty), parsed by the one `_form_options` the renderer uses for the page. `validate_fields` in `extensions/form-handler.pl` refuses a select or radio value that is not one of them, and a checklist value of which any ticked part is not (`field-option`, naming the field, with its message in both reason tables). An empty value is accepted unless the field is `required`. The handler also reads the sidecar as bytes (`<:raw`): through a `:utf8` layer a rules file holding one non-ASCII character failed `decode_json` and the whole form enforced nothing.

threat delta
: Before, a direct POST stored any string for a chooser, so a scripted probe posting a placeholder label passed. Now it is refused before the spam assessment, storage and delivery, like the other declared-rule breaches. The refusal message names the field only, never the options. The non-ASCII read fix closes a place where a form silently enforced none of its rules; it cannot make a form accept more than before.

controls
: t/unit/forms/150 renders a form with options holding a space, a quoted comma, an ampersand, a slash, a semicolon and a non-ASCII letter, posts every option the page offers (accepted), the placeholder label and made-up values (refused), an empty value for an optional chooser (accepted) and a required one (refused), for select, radio, checklist and checklist-qty, and a long value with no pathological time; it fails on the code before this change. A form whose page has not rendered since the upgrade has no options in its sidecar and enforces none of this, as for every other declared rule.

residual risk
: A form rendered before the upgrade keeps its old sidecar until its page next renders; until then its choosers are as open as before. A checklist-qty option whose text ends in `=` and digits is read as an option followed by a quantity.

ADR 0007 trigger
: Not fired on the developer agent's reading.

verdict
: confirmed by the release manager on 29 Nov 2026 (ruling 316): contained, no ADR 0007 trigger.

### 2026-11-29 - SM1523 (PENDING): a form delete removes the submissions lock beside the store it removed

Assessment drafted by the developer agent (n907), confirmed by the release manager on 29 Nov 2026 (ruling 316). No ADR 0007 trigger fires on the developer agent's reading: no new door, input, grant or privilege; the release manager decides.

what changed
: `_remove_form_leftovers` in `lib/Lazysite/Manager/Extensions.pm` also unlinks `lazysite/forms/submissions/.NAME.jsonl.lock` when the form's default submissions file is gone. The path is built from the registered form name the caller already held to `[A-Za-z0-9_-]+` and found registered; nothing comes from the request. A lock beside a file the delete keeps is left. `lazysite check` (a read-only tool) names a leftover lock, and a non-empty submissions file with no registered form, which it never removes.

threat delta
: One more file is removed by an action a holder of `manage_forms` could already call (`form-delete`, `delete_form`): a zero-content lock the engine recreates on the next submission. No submission data is removed, and the delete still refuses a form with stored submissions and still keeps a non-empty store.

controls
: t/unit/manager/983 holds the lock removed with an emptied store, with no store beside it, and kept beside a kept store; it fails on the code before this change. t/tools/801 holds the check's findings and that a non-empty store is named with a `mv` and never an `rm`.

residual risk
: A lock a running submission holds at the instant of a delete is unlinked from the directory; that submission completes against the unlinked inode and the next one makes a new lock. The delete refuses a form with rows, so this needs a submission racing the delete of an empty form.

ADR 0007 trigger
: Not fired on the developer agent's reading.

verdict
: confirmed by the release manager on 29 Nov 2026 (ruling 316): contained, no ADR 0007 trigger.

### 2026-11-29 - SM1527 (PENDING): a site-wide spam keyword list, and the manager and MCP write surface that edits it

Assessment drafted by the developer agent (n907), confirmed by the release manager on 29 Nov 2026 (ruling 316). Possible ADR 0007 trigger: a new write door (three control-API actions and three MCP tools) to a site-wide setting that every public form reads; no new grant and no new capability, and the release manager decides.

what changed
: `lazysite/forms/spam-keywords.json`, a JSON array of words, is matched by every form's quarantine scoring in addition to the form's own `spam_keywords:`, unless the form's conf says `site_spam_keywords: off`. A match quarantines (stores, flags, keeps off the bell) as a per-form match always did; nothing is refused. New writers: `spam-keywords-site-save` (MCP `set_site_spam_keywords`), `form-spam-save` (`set_form_spam_keywords`), and the read `spam-keywords-read` (`get_spam_keywords`), all gated `manage_forms`, the capability that saves a form's settings today.

threat delta
: A holder of `manage_forms` can now set a word that quarantines every form's submissions on a site (the site list), where before it could only do so form by form through the form's conf. Quarantine is not refusal: a submission is stored and shown under the Quarantine filter, so a wrong word costs a message its announcement, not its delivery to the store. The site save is instance-wide (`instance_wide`), so a domain-confined grant is refused it before dispatch on both doors; a form's words and opt-out go through the form-reach rule, so a confined caller edits only its own forms. Words are plain text matched as a literal case-blind substring (`\Q..\E`), never as a pattern; each is limited to 200 characters without control characters, the list to 500, and a form's own words may not hold the comma that separates them in its conf. The file is written by `_write_text` under `Util::store_umask`, 0660 at most. The handler reads it as bytes through the one shared reader; a file that is not an array of strings is logged and read as empty, so the owner's typo cannot refuse a visitor.

controls
: t/unit/forms/151 posts through the real handler: the site list holds (any case, a phrase), the union with a form's own words, the opt-out, the per-form and site matches giving the same record, a missing file, six malformed files (each stored, none held by the list, the file named once in the log); it fails on the handler before this change. t/unit/manager/984 drives the three actions as a signed-in account: refused naming `manage_forms` without it, the list's whole-list replace, trimming, de-duplication and 0660, the refusals leaving the file as it was, and the form conf keeping every other line. t/lint/23 holds each action paired with its MCP twin.

residual risk
: A site-wide word that is common in genuine messages quarantines them across every form; the opt-out and the Quarantine filter (confirm a row) are the remedy, and the Handlers page shows the count in each form's card. The list is a flat substring match with no word boundary, as a form's own list always was.

ADR 0007 trigger
: May fire: a new write door to a setting every public form reads. The developer agent reads it as no new capability or grant and leaves the verdict to the release manager.

verdict
: confirmed by the release manager on 29 Nov 2026 (ruling 316): contained, no ADR 0007 trigger.

### 2026-11-30 - SM1531 (0.17.10, PENDING): a paid payment event is applied before its marker is final

Assessment drafted by the developer agent (n916); awaiting the release manager's confirmation (ruling 332). No ADR 0007 trigger fires on the developer agent's reading: no new door, input or grant.

what changed
: `Lazysite::Payments::Record::apply_event` (the payments door's webhook) made the event marker, exclusively, before it changed the attempt. A failed change (the door answered 503) or a death between the two left a marker for an event that was never applied, and the provider's resend was answered `duplicate` with 200: money taken, the attempt still `open`, no hand-off. The marker is now written `pending` and rewritten final only after the change; the change itself looks for the event's id in the attempt's `events` list under the attempt's lock and applies nothing twice; a failed change removes the marker. The daily prune also names an attempt left `open` past an hour in a WARN line, without asking the provider.

threat delta
: None added. The integrity of the payment record improves: an event that was verified by signature can no longer be lost to a marker. The marker file gains a `pending` key and is rewritten once; an old marker without it is read as final. The 64-byte cap on an unverified call's line and every outcome code are unchanged.

controls
: t/unit/payments/90 holds a failed change followed by a resend, a death between the marker and the change followed by a resend, the final marker, a legacy marker, and the sweep; it fails on the code before this change. t/unit/payments/85, 86 and 87 still hold the once-only apply, the concurrent apply and the prune.

residual risk
: An attempt that is paid at the provider and whose event never arrives at all is only named in the log until the provider read (SM1158 S5/S6) is built.

ADR 0007 trigger
: Not fired on the developer agent's reading.

verdict
: awaiting the release manager's confirmation. Contained on the developer agent's reading; no ADR 0007 trigger fires.
### 2026-11-30 - SM1361 (0.17.10, PENDING): one paging contract for the lists that grow, and the older submissions it reaches

Assessment drafted by the developer agent (n919); awaiting the release manager's confirmation.

what changed
: `Lazysite::Paging` is the one contract: a request's `limit` (default 50 once a cursor is sent, at most 500) and an opaque `cursor`; a reply's `next_cursor` (absent at the end) and, where counting is cheap, `total`. A call with neither is answered as it was. It is read by the accounts (the users tool's `list`, `users-detail`, `users-page`), `groups-list` / `list_groups`, `form-submissions` / `read_form_submissions`, `data-rows` / `read_data_rows`, `data-row-changes` / `list_row_changes`, `git-history` / `list_versions` and `git-history-summary` / `list_content_history`, and by the manager pages for accounts, submissions, a file's history and the content-history file list (a "show more" button each). A cursor is a list's name and a position, nothing else: it is read for one list only, an unknown or altered one is refused as `invalid` naming `cursor`, and every page is read, filtered and gated as the first page is, for the caller who asks.

threat delta
: One reach widens. `form-submissions` answered the newest 500 rows of a store and no more, so on a store of more than 500 the older rows could not be read through the manager, the control API or MCP. A caller who sends `limit` or `cursor` now reaches every row of a store it was already allowed to read (`read_submissions` or `approve_accounts`, unchanged, the same form and domain reach checks first); a call with neither still answers the newest 500. No other list reaches a row it did not: the accounts, groups, rows, row changes and versions were all returned whole or to a cap the same caller could already lift (`data-rows` to 1000, versions to 200), and the history file list is filtered by scope, blocklist and read rule before it is cut into pages. A paged `users-page` derives account settings for the accounts of its page only, which is less work than before.

controls
: t/unit/lib/329 holds the contract (limit bounds, a cursor of another list refused, a walk to the end); t/unit/manager/986 holds each control-API list's first page, next page, end, a bad cursor refused by name and an unpaged call unchanged, and fails on the code before this change; t/unit/users/117 holds the accounts and the command line; t/integration/827 holds the control API and the connector tools as called, including that `data-rows` still refuses a parameter it does not declare and that the connector input schema takes `limit` and `cursor`.

residual risk
: A cursor is a position, so a list that changes between two pages can repeat or skip an entry at the seam (a submission arriving during a walk shifts the older pages by one). The cursor is not signed: it names no data, so forging one reads nothing the caller could not read by sending a smaller `limit` and walking. A holder of `read_submissions` can now read the whole store of a large form, where before it was the newest 500: the capability already meant the store.

ADR 0007 trigger
: Not fired on the developer agent's reading: no new capability, grant or door, and the one wider reach is within a capability that already names the store.

verdict
: awaiting the release manager's confirmation.
### 2026-11-30 - n918 (SM1525 R1, R2; PENDING): a manager page for the URL remapper, and a site package downloaded by its own action

Assessment drafted by the developer agent (n918); awaiting the release manager's confirmation. Ruling 312 asked for both.

what changed
: The manager has a URL remapper page (`/manager/remap`) that lists and saves the host-redirect rules through the existing `remap-list` and `remap-save`. The Backups page downloads a site package through the existing `site-backup-download`; the package rows called `backup-download` before. No action, capability, grant or MCP tool is added, and no gate changes: the GATE table in `lib/Lazysite/ControlApi/Actions.pm` still reads `manage_domains` for all three, `remap-list` and `remap-save` still ask the one domain-reach rule (`_remap_host_in_scope`) and the extension switch, and `site-backup-download` still confines the name to the `lazysite-site-` namespace and the package's content root. The nav entry and the command palette entry show where the extension is on and the account holds `manage_domains`; the start-page table (`Lazysite::Manager::StartPage`) names the page with the same gate.

threat delta
: A manager session holding `manage_domains` can now set a redirect rule, which sends a visitor to another host, from a form where before it needed the API. The authority is the same: the page posts to the same action with the same CSRF header as every manager write. A package's download no longer asks `manage_config` from the Backups page; it asks `manage_domains` and the package's scope, which is the gate `site-backup-download` has always had for the API and for tokens. The full-system `backup-download` is unchanged and is still offered to `manage_config` only.

controls
: t/unit/manager/988 drives the page against the real layout and its own script: the calls it makes and their parameters, the server's refusal shown word for word, and the nav and palette entries shown only with the extension on and `manage_domains` held. t/unit/manager/987 drives the package download: the action and the name it sends, a refusal shown in the server's words with nothing saved, and the full-system rows unchanged. Existing: t/unit/manager/173 (a remap rule is an operator act for one domain), t/unit/manager/46 (the package actions), t/lint/98 and t/lint/116.

residual risk
: The page offers the redirect rules to every holder of `manage_domains` where the extension is on; that was already the grant for the action. A domain-confined manager lists and saves its own domains' rules only, by the same rule as before; the page adds no path around it.

ADR 0007 trigger
: Not fired on the developer agent's reading: a page over two existing, already-gated actions, with no new door, grant or capability.

verdict
: accepted on the developer agent's reading, awaiting the release manager's confirmation. No ADR 0007 trigger fires.

### 2026-11-30 - SM1532 (0.17.11, PENDING): the Odoo endpoint says when it could not check the site session, and still ends the Odoo session

Assessment drafted by the developer agent (n923b); ruling 340; awaiting the release manager's confirmation.

what changed
: On a site with the Odoo site sign-in on, `?csrf=1` at `lazysite-odoo.pl` ends the Odoo session of a request that holds one and no site session ("one never outlives the other", `_site_state`). The verifier answers no session both for a session that is gone and for a check that could not be made (`<provider>-failed`, `cannot-tell`). That stays: the Odoo session still ends, for every verdict, as before. What changes is that the second case is no longer silent. The `?csrf=1` reply carries `site_session: "unchecked"` and `site_session_reason` (the verdict name, `odoo-failed` or `cannot-tell`, and no text of the fault), the page script (`lazysite-odoo.js`) shows the person a message that the site session could not be checked and they must sign in again or contact the site operator, and the log line is an ERROR naming the cause (for example the hook index stale for 'odoo'). Every other verdict is unchanged.

threat delta
: None in access. No session is kept that was ended, no identity, group or capability is granted, and nothing new is minted. The reply gains two fields, a fixed word and a verdict name; the ERROR line carries the fault's own text (it is the event log, which already holds such text), and the reply does not. The cause it uncovered is an operator's: a pool worker given `LAZYSITE_EXTENSION_DIRS` without `LAZYSITE_DEV_SERVER` cannot run the sign-in provider.

controls
: t/integration/828 runs the page's sequence through a real pool, oomd and warm-fork parent against a loopback stand-in Odoo: with a worker that can run the provider the write is answered; with one that cannot, the Odoo session ends, the cookie is cleared, the reply says unchecked with the verdict, the write is refused signin-required and an ERROR is logged. t/unit/odoo/261 holds the page script's message.

residual risk
: A site whose verifier fails for a lasting cause signs every Odoo user out at each page that asks `?csrf=1`, loudly. That is the fail-closed answer, and the message and the ERROR say what to fix.

ADR 0007 trigger
: Sign-in-method trigger not fired on the developer agent's reading: no new way to mint a session and no wider grant; the change only makes an existing refusal visible.

verdict
: awaiting the release manager's confirmation.

### 2026-11-30 - SM1477 (PENDING): a visitor's first request starts a site's instance in the shared container

Assessment drafted by the developer agent (n927), awaiting the release manager's confirmation. Possible ADR 0007 trigger: a start path reachable from an unauthenticated request.

what changed
: In the shared container a listed, installed site is no longer started with the container. `lazysite-waker`, one process, holds each idle site's socket. A connection to it (nginx's, for a request to a listed host) writes `wake/NAME` and signals the supervisor, which starts that site: its install at its first start in the container's life, then its pool. A site with no request for `LAZYSITE_IDLE_SECONDS` (900) has its pool stopped and its socket held again; its runtime keeps running when its daemon extension is on. `lazysite-sites always-on` keeps a site running; the flag is read from `always-on.conf` in the container's volume only.
: Bounds. At most `LAZYSITE_MAX_STARTS` (4) sites start at once; the rest wait in `wake/`. At most `LAZYSITE_WAKE_PENDING` (64) requests are held per site, and none longer than `LAZYSITE_WAKE_BUDGET` (60 s); beyond either, the waker answers 503 with Retry-After. Only a host named in `sites.conf` has a server block and a socket; any other host answers 404 and starts nothing. The waker reads no request and runs nothing: it copies bytes and writes files in the run directory. `lazysite-sites status` does not probe an idle site.

threat delta
: Denial of service by resource exhaustion, new: a visitor (or a crawler) can cause a site's instance to start, and requests to many listed hostnames raise the running set (about 43 MB and 5 processes a site, SM1361) up to the container's memory, where before the same cost was paid once at container start for every site. Each site's instance stays up for the idle time after the last request. A request for a site that is refused or crashed starts nothing. Starts are rate-bound (4 at once), so a flood cannot start more than that in parallel, but nothing bounds the number of sites running at once other than the container's memory limit.
: The always-on flag is an operator file in the volume: a site's own code and conf cannot write it (a site writes its own three trees only), so a site's owner cannot pin its instance. No new capability, grant or interface to a site's data. The activity file nginx writes holds one byte a request and no request data.

controls
: t/tools/810 (a cold first request is answered within the budget; concurrent first requests start one instance; no more than the start bound at once; a request past the budget is answered 503 with Retry-After; an idle site stops after the idle time, and a site with requests does not; an always-on site never stops; a scheduled job on an idle site still runs); t/unit/daemon/90 (`lazysited --wanted`). Each fails against main (at 0.17.9 every site is started with the container).

residual risk
: No cap on the running set other than the container's memory limit: a crawl over every hostname can run every site for 15 minutes. The remedy is a memory limit on the container (README, Sizing); an eviction policy for the least recently used instance is not built. A start flapping on every request cannot occur at less than the idle time; the install is not repeated on a re-wake. The waker is a single point: if it exits, idle sites answer 502 until the supervisor next looks (on any signal); it is started again then. Not run against a real nginx in this change's test (the host has none): the activity log directive and the held socket are proved with nginx stood in for, and t/tools/396 (real nginx) runs the old eager path.

ADR 0007 trigger
: May fire: a start path reachable from an unauthenticated request. The developer agent reads it as a change in cost, not in authority (the request already reached the site's pool at 0.17.9; it now also starts it) and leaves the verdict to the release manager.

verdict
: awaiting the release manager's confirmation.

### 2026-11-30 - SM1158 (S5-S7) (0.17.11, PENDING): the payment start takes its order from Odoo, and the site tells Odoo what a customer paid

Assessment drafted by the developer agent (n928); awaiting the release manager's confirmation. ADR 0011 names the payments doors in its scope and expects this entry to fire "new processing of restricted data". It fires on the developer agent's reading; the verdict is the release manager's.

what changed
: The start route of `lazysite-pay.pl` (`POST ?start=1`, **reachable anonymously**: a visitor token, no sign-in) now pays for an order **Odoo** says is payable. With a `payments_order_binding` it runs OOM's `pay.payable` (pay-48) through an Odoo binding with the request's `order` and `access_token` (the order's portal token, which a visitor holds) and, for a basket, the visitor's own Odoo-extension key. It takes the amount, the currency and the quotation's version from the answer and never from the request, creates the hosted payment with the order and version in the provider's metadata, and refuses an order Odoo says cannot be paid, a stale version (409 `changed`) and a site with no postings set (503, naming the setting). A new daemon job, `payments-handoff` (every five minutes, `run_jobs` only), reads each paid attempt's facts from the provider and records them in Odoo through `pay.record` with the site's configured provider id and postings; it also reads the provider's own record of an attempt left `open` and applies it through the webhook's apply. `charge.refunded` is recorded against the attempt (never starting a refund). The Odoo extension gains `engine_params`: for the operations in `Binding::ENGINE_PARAMS` (today `pay.record` only) the engine, not a request or a binding, gives the parameters, one of which is json; a refusal's OOM code (`changed`, `conflict`, `amount-mismatch`, `not-found`) is returned as `code`. Two control-API actions (`payments-choices`, `payments-postings-set`) offer and select the postings from Odoo's lists; `payments-handoff-run` runs the hand-off once.

threat delta
: **New processing of restricted data: fires.** The site now sends Odoo a payer's payment facts for an order (the order, the amount, the currency, the provider's payment, charge and balance-transaction ids, the fee and net, the time) and receives a customer's name from Odoo (`partner_name`, which the extension does not store or send on). Stripe holds the card, email and billing address as before; the attempt's record still holds no card data and no customer name, email or address. The start route's reach changes in kind: anonymous callers can cause a call to Odoo (`pay.payable`) per start. That call is a read through a binding the operator made, public mode, capped per visitor and per site by the payments caps and by the binding's own caps, and a wrong token is answered exactly as a missing order is, so the token is not an oracle for which orders exist. Anonymous callers cannot reach `pay.record`: only the daemon job calls it, in scheduled mode, with parameters the engine builds from the provider's own read (never from a webhook body or a request). New external interface: no new door; the job calls Odoo through the existing connection. Capability and grant: no new capability (`manage_payments` covers the three new actions); the job needs `run_jobs` only because `manage_payments` is an extension's capability, which the scheduler's core table does not hold (it moves with SM1487's jobs hook). A binding that tries to set an engine parameter is refused when it is saved, so an operator cannot feed `pay.record` a request's value.

controls
: The amount, the currency and the order come from Odoo (T11); the version is checked at the start (409 `changed`) and by `pay.record` at the hand-off, so a customer is never charged an old total, and an open attempt is reused only for the same version (T15). A site with no postings starts no payment and has no default (OOM's ruling of 30 November 2026). `changed`, `conflict` and `amount-mismatch` are never retried and flag the attempt for a person; any other failure is retried for three days, then flagged, and a payment more than a day old that Odoo has not been told of is named in the log on every run. The visitor token, the caps and the 16 KB body cap of the start are unchanged; a wrong token and a missing order are one answer (t/integration/835). Tests: t/integration/835, t/unit/payments/91 to 96 (against OOM's operations as pay-48 says, in a stand-in), t/unit/odoo/261 and 262; the provider's wire stays in its module (t/lint/670).

residual risk
: Odoo is asked once per anonymous start that passes the visitor token and the caps; a site that sets high caps lets a visitor cost Odoo that many reads. `pay.payable`'s answer is trusted for the amount: a binding made to point at the wrong operation would be caught by the binding's check against the operation's declaration, not by this code. The payment facts to Odoo include the provider's ids, which are the customer's payment reference, and the log line that names a late attempt carries attempt ids and no payer. The fields pay-48 does not fix (`fee` and `net` as decimals, `paid_at` as ISO 8601, the shape of `pay.choices`) are the developer agent's choice, recorded in SM1158, and need OOM's confirmation. Odoo-side handling of the payment is OOM's and is assessed there.

ADR 0007 trigger
: May fire: new processing of restricted data (ADR 0011 names the payments doors); the developer agent reads it as fired and leaves the verdict, and the need for an engagement, to the release manager.

verdict
: awaiting the release manager's confirmation.

### 2026-11-30 - SM1534 (0.17.11, PENDING): the auth wrapper's requests, the manager and every CGI surface of a pooled Hestia site run in the pool

Assessment drafted by the developer agent (n930); awaiting the release manager's confirmation. Ruling 341 asked for it.

what changed
: The Hestia `lazysite-fcgi` template (revision 2026-11-30) runs no CGI under Apache. A pooled site's session-cookie requests, source-type URLs, protected statics, `/cgi-bin/*` (the form handler, the manager API, MCP, OAuth, the data endpoint, the wrapper itself) and `/dav` reach the pool, whose front door (`FRONT_DOOR=1` in the pool conf, which the deploy now writes and adds to an older conf) decides each one. Identity: before, a cookie request ran the auth wrapper as a CGI under `www-data`, which verified the cookie and wrote `X-Remote-*` and the sentinel for the processor it exec'd. Now the worker asks `Lazysite::Auth::Session::request_session` once and holds the answer as a value (SM1181); the manager API is relayed with that contract written by its child from the value after the child clears every identity variable the request carried; the form handler and `/dav` run unwrapped, as they did (SM402; DAV's own Basic auth, its `Authorization` header passed by the template's `SetEnvIf`). The front door gives a CGI surface its own `SCRIPT_NAME` and `PATH_INFO`. A cap on concurrent relays (`RELAY_MAX=`, default `WORKERS` less one) answers 503 with `Retry-After` beyond it.

threat delta
: The trust source for a pooled Hestia site changes from "the wrapper CGI, per request" to "the pool worker's own check of the cookie". The checks are the wrapper's own, one function (`request_session`), so a revoked, disabled, removed or expired account is refused as before; `t/integration/291`, `295`, `297` and `312` hold the sentinel, a forged `X-Remote-User`, the proxy's user and the held identity for the one-rule pool, which is the same front door. Apache still unsets `X-Remote-User`, `-Groups`, `-Name`, `-Email`, `X-Payment-Verified` and `-Payer` before anything. What is new: the manager API, MCP, forms and DAV now run as children of the pool worker, so as the site user with the pool's one supplementary group (`www-data`), under the pool unit's sandbox (`NoNewPrivileges`, `ProtectSystem=full`, `PrivateTmp`), where before they ran as `www-data` under Apache with none of it; the site user already owned the code and the stores, so no authority is added, and the `www-data`-owned store files that `lazysite check` named stop being made. One request can now hold a pool worker for as long as a relay runs (up to 120 s): the cap bounds this to one by default on two workers, and the one beyond it waits at most five seconds for a slot and is then refused, so a flood of form posts or manager calls is refused where before it ran unbounded under Apache.

controls
: t/tools/790 runs the real template under a real Apache in front of a real pool with its front door on, with the real form handler, manager API and wrapper behind it: a form post, a manager call and a signed-in page each reach the pool and what they write is the pool user's (it fails on the template before this change), a client-sent `X-Remote-User` is nobody, and `PROPFIND` over TLS arrives with its `Authorization` header, `SCRIPT_NAME=/dav`, the decoded `PATH_INFO` and `HTTPS=on`. t/integration/833 holds `SCRIPT_NAME`/`PATH_INFO` and the cap (a second relay refused 503 with `Retry-After` while a page is answered; `RELAY_MAX=0`; a bad value refused at start). t/integration/291, 295, 297 and 312 hold the identity paths. `lazysite check`'s ownership check (ruling 313) is unchanged.

residual risk
: `X-Forwarded-Proto` is not read and is not mapped to `HTTPS`, deliberately: on Hestia Apache terminates its own TLS and `mod_proxy_fcgi` passes `HTTPS`, and a header a client can send must not decide a cookie's `Secure`; a Hestia vhost that did not terminate TLS in Apache would see `HTTPS` unset. A cookie request is now answered by a worker, so a worker that carries one visitor's state to the next would be a wider fault than before; `t/lint/269` holds that for the file-scope variables, and the identity is cleared at both ends of the request. A form's email through a setuid or setgid `sendmail` fails under `NoNewPrivileges=yes`; under a pool the form mail's default is therefore SMTP to 127.0.0.1:25 (ruling 345), a site's explicit method wins, and `lazysite check` notes a pooled site that says sendmail. The real DAV surface and the form mail are to be proved on the HPS lab before 0.17.11 (a release condition). A request waiting for a relay slot holds its worker for up to five seconds. The relay cap fails open, logging why, where its slot directory cannot be made. The files `www-data` wrote before the rebuild stay `www-data`'s until `lazysite check --fix` is run once as root.

ADR 0007 trigger
: Not fired on the developer agent's reading: no new capability, grant or door. The auth decision is the existing function, called from the worker as for any other signed-in page; the release manager may read the move of the manager API and MCP into the pool's sandbox otherwise.

verdict
: accepted on the developer agent's reading, awaiting the release manager's confirmation.

### 2026-11-30 - n943 (R4; PENDING): a read-only `site-backup-list`, for the holder of manage_domains who may download a package but could not list one

Assessment drafted by the developer agent (n943); awaiting the release manager's confirmation. Edge 0.17.10 showed the Backups page leaving the site-package list at "Loading..." for an account holding manage_domains and not manage_config.

what changed
: A new read-only action, `site-backup-list`, gated `manage_domains` (the GATE table and the `cookie_cap` of its spec in `lib/Lazysite/ControlApi/Actions.pm`), answers the `site` entries of the backups listing and nothing else: no content backup, no full-system backup. Each entry, and each unfinished or in-progress one, passes `_package_scope_refusal`, the refusal `site-backup-download`, `site-backup-inspect` and `site-backup-delete` ask, so a domain-confined caller is not told another domain's package name (a name carries the host). It is not instance-wide: it changes nothing and lists what the caller already reaches. `backup-list` is unchanged (`manage_config`). The Backups page asks both actions and fills each list from the call that answered it; a list whose call was refused shows the server's refusal in its place. An account holding manage_config without manage_domains, refused the new action, reads the packages from `backup-list` as it did.

threat delta
: A holder of manage_domains, confined or not, can now read the list of site packages they were already able to download, inspect, apply and delete by name; before they could not learn the names from the manager. The names shown are the ones the download verb would serve that caller. A token grant naming no dav_scope reaches no package here, as for the other four package verbs. No write, no new capability, no new grant.

controls
: t/unit/manager/990 drives the real manager API as three accounts: a manage_domains-only account confined to one domain lists that domain's package and not the other's, and is still refused `backup-list`; an unconfined account lists both; a manage_config-only account is refused the new action and reads `backup-list`. It then runs the page's own script in node against those answers. Existing: t/integration/112 (a confined caller reaches only its own domains), t/lint/14 (capability gate), t/lint/23 (the MCP decision: undecided, as `site-backup-inspect`).

residual risk
: The MCP twin is undecided, as for `site-backup-inspect` and `site-backup-delete`; the action is reachable by a token through the control API under the same package scope rule.

ADR 0007 trigger
: Not fired on the developer agent's reading: a read-only listing over an existing store, gated by an existing capability and filtered by the existing per-package rule.

verdict
: accepted on the developer agent's reading, awaiting the release manager's confirmation. No ADR 0007 trigger fires.

### 2026-12-01 - SM1538 (n950; 0.17.11, PENDING): the Odoo connection carries a service credential, for the operations that act for a person

Assessment drafted by the developer agent (n950); awaiting the release manager's confirmation. Rulings 351 and 352.

what changed
: Two settings of the Odoo extension, `odoo_service_login` and `odoo_service_key_file`, name a second Odoo login and the path of its API key file, one pair for the site's connection. OOM uses it only for an operation that declares it acts for a person (every `shop.*` operation, the reads included, `pay.payable` and `pay.record`): the person is taken from the request's own Odoo session, never from a parameter, and the service login writes what that person's own Odoo rights do not allow. In-process, lazysite writes an owner-only ops config (`lazysite/odoo/service.conf`: the connection's url and db, the service login and the key file's path, no key) and gives OOM its path as `act_as_conf` in the connection's context and a person's session context. With `odoo_daemon` on, the generated oomd config gains `service:<login>:<path>` among its credentials and `act_as = service`. Neither setting is off, which is how a site ran before; one alone is refused when the connection loads.

threat delta
: A new credential, held by the site, with more Odoo rights than the person it acts for (Sales User, Contact Creation and Billing, and the pay pack's read-only group on payment providers). It is the shape of Odoo's own shop (`sudo`, scoped by code to the customer). It is used only for an operation OOM marks `acts_for`, and OOM binds it to the signed-in person: the operation scopes every record it names to that person's partner or company (`refused/not-yours` otherwise), a request that runs as the service login itself is `no-person`, and the audit names the person and the service login on every line. The new risk is that an operation or a pack with a scoping defect, or a service login made wider than the groups named, lets one signed-in person reach another's records. A key file is a second long-lived secret on the host, readable by the site's user and by oomd (the same user).

controls
: The service login must differ from `odoo_login` (refused at load, naming both keys). The key file is a path, held to the connection key's rules: OOM refuses one group or other can read, lazysite also refuses one the site's user does not own, and one that fails is not handed to OOM (the log names path and mode). The key is never in a setting, the ops config, the oomd config (labels and paths only, 0600), a log line, an error, a report, an answer or a `lazysite check` finding (t/unit/odoo/265 and 266 hold each with a sentinel key). The generated ops config is 0600 in `lazysite/odoo/`, never under the docroot, rewritten when the settings change and removed when they are cleared. The guide says the service login is never an administrator and lists the groups; OOM's pack adds no `sudo` and its operations scope their writes. `lazysite check` reports the mode and the login difference and never signs in. The scheduled payments hand-off has no signed-in customer, so it does not use the credential and `pay.record` from it stays refused `no-person` (ruling 352); the hand-off is unchanged.

residual risk
: lazysite cannot see Odoo's groups, so it cannot hold the service login to the named groups: an administrator who makes it an Odoo administrator widens every acts-for operation's reach, and only the guide and the operator's discipline prevent that. The scoping of what a person may touch is OOM's packs', not lazysite's. The key file's ownership and mode are checked at the moment of use and in `lazysite check`, not continuously. An operator who points `odoo_service_key_file` at a file another site's user owns is refused; one who points two sites at one key shares one credential between them.

ADR 0007 trigger
: May fire: a new credential with more rights than the caller, held by the site. The developer agent reads it as firing on the new secret and leaves the verdict to the release manager.

verdict
: awaiting the release manager's confirmation.
### 2026-12-01 - n951 (SM1539; 0.17.11, PENDING): an over-limit upload's body is read and dropped before the refusal, and the relay's 413 to the manager API is JSON

Assessment drafted by the developer agent (n951); awaiting the release manager's confirmation. Edge 0.17.10 showed a 12 MB upload against the 10 MB `manager_upload_max_mb` answered by the front's HTML 502 page, not the engine's `too-large` refusal.

what changed
: The manager API's `file-upload` size gate (SM019) answered before it read the body and exited, so a web server's CGI handler writing that body found the script gone. It now calls `_discard_unread_body` first, then answers as before (`too-large`, status 413, now naming `manager_upload_max_mb`). The discard reads in 64 KB chunks and keeps none of it, at most the larger of 64 MB and the upload limit, and for at most 20 seconds, whichever comes first; the gate's check, its log line and its refusal are unchanged and still run before any byte of the body is used. The pool's front door (`_front_relay_run`) answers a body over its cap (`front_max_body_mb`, 64 MB or the upload limit if higher) with the same 413 it always did; for a request to `lazysite-manager-api.pl` the body of that answer is now JSON (`kind: too-large`, naming the cap and `front_max_body_mb`), written by hand with no engine data in it, and every other surface keeps its text/plain answer. The Files page shows an upload reply that is not JSON as its HTTP status and "the upload was refused by the server (size limit?)".

threat delta
: Before, an over-limit upload ended the script with the body unread; now the script reads up to 64 MB (or the limit) of it, bounded in time, before it ends. That is a bounded amount of work for a caller who is signed in and has the manager's access (the gate sits where the size gate always sat: after the authentication and manager-access checks, before the CSRF check and the action's own capability check), sending a body the web server has already received; the discarded bytes are never parsed or kept. No new input is parsed, no new write, no new capability. A worker or child held by a slow sender is held for at most 20 seconds by the discard, and the pool's relay timeout (120 s) and relay cap still apply to the whole request.

controls
: t/integration/837 runs the manager API as a CGI with a pipe for stdin and writes a 12 MB upload: the script takes every byte and answers JSON `too-large`, nothing written (fails on main: the write breaks after 64 KB). t/integration/836 drives a real pool with its front door as the proxy does: an upload over the limit gets the JSON refusal naming the limit and the setting, a body over `front_max_body_mb` to the manager API gets a JSON 413, to another surface the plain 413, and the proxy reads a complete answer each time (20 MB past a 1 MB cap was measured on main: the FastCGI library already discards unread input, so the front door reads nothing). t/unit/manager/993 runs the page's own script in node. Existing: t/integration/05 (the 1 MB gate, "exceeds limit", nothing written), t/integration/833, 295.

residual risk
: Bytes past the discard's bound stay unread on the plain CGI path (a body over 64 MB that the front lets through; Hestia's nginx cap is 64 MB). A sender that stalls costs one process for 20 seconds, as a stalled reader of any upload already does.

ADR 0007 trigger
: Not fired on the developer agent's reading: no new capability, grant, trust boundary or stored data; a bounded read of a body the server already receives, and a refusal's register changed.

verdict
: accepted on the developer agent's reading, awaiting the release manager's confirmation. No ADR 0007 trigger fires.

### 2026-12-01 - SM1535 (PENDING): a form that asks makes outbound DNS and SMTP connections to check an email address

Assessment drafted by the developer agent (n948); awaiting the release manager's confirmation. Rulings 342 and 350.

what changed
: A form whose conf sets `email_check: domain` or `email_check: mailbox` (off by default, and off for a missing key) checks every `email` field that holds a value, once a submission is otherwise going to be accepted. `domain` asks DNS (`Net::DNS`, new, lazy-required, a Recommends) for the address's MX, then A, then AAAA. `mailbox` also asks the address's own mail server as an ordinary MTA delivering to it would (ruling 350): port 25 only (no SRV lookup, no 465 or 587), EHLO with the site's domain, STARTTLS whenever offered with no certificate verification and EHLO again, MAIL FROM (the address the site's notify mail goes out as), one RCPT TO, then RSET and QUIT. It never sends DATA. A 250 is accepted as verified. Only a definite answer refuses (no such domain, no mail host, a null MX, a 550, 551 or 553); everything else accepts the submission and stores `_email_unverified` with the reason. The visitor is told one sentence and nothing about the probe.

threat delta
: **The server now makes outbound network connections caused by an anonymous visitor.** A visitor who can post to such a form chooses the domain whose DNS is queried and, for `mailbox`, the host (named by that domain's MX records) the server connects to on port 25. New in kind: until now the form handler made no connection a visitor could aim, the connectors and webhooks being named by the operator. Four things follow. (1) Resource exhaustion: a stalled DNS or mail server could hold a worker. (2) A reflection: the site becomes a source of connections and `RCPT TO` probes against a third party's mail server, and repeated probing can harm the reputation of the host that sends the site's mail. (3) An oracle: refused against accepted tells a visitor whether a mailbox exists at a mail server the site can reach; for a public mail server that is already public by the same probe, and for a server only the site can reach (an MX that names a private address) it would be new, which the address guard below closes. (4) Privacy: the address the visitor gave is sent to its own mail provider and nowhere else; the site writes no address down (the cache names an address by a hash). The STARTTLS is opportunistic and unverified, as between MTAs: an attacker on the path to a public mail server can read or alter the one RCPT exchange; no message and no secret is sent.

controls
: The address guard (ruling 350): no connection is made to a loopback, private (10/8, 172.16/12, 192.168/16, fc00::/7), link-local, CGNAT (100.64/10), multicast, unspecified, documentation or other non-public address, v4 or v6, v4-mapped, NAT64 and 6to4 judged by the v4 address they carry; only global unicast v6 passes. It is applied to the address the name resolved to, immediately before the connection, so a name that resolves to a public address in one answer and a private one in the next cannot be used (the address connected to is the address checked). Such a host gives `private-address` and the next mail host is tried. The guard is switched off only by `$Lazysite::EmailCheck::ALLOW_PRIVATE`, a package variable the tests' injection module sets; no config key and no environment variable a site can write reaches it (t/unit/forms/156 holds 127.0.0.1, 10.x, 169.254.x, ::1, fe80:: and ::ffff:127.0.0.1 refused with it off, and a table of ranges). The order: the check runs after the honeypot, the time token, the rate limit and the spam checks, and not on a quarantined submission, so a bot the existing controls stop reaches no lookup (t/unit/forms/157). The budget: six seconds for the whole check across every field, each DNS query (2 s), connection (3 s) and SMTP step (3 s) bounded inside it by what is left, and no signal handler or alarm is taken, so a server that stalls cannot hold a worker longer (t/unit/forms/156, against a stand-in that never answers). The cache: an accepted and a refused answer for 24 hours in `lazysite/cache/email-check/`, a file per domain and per address. The caps: five checks per address per hour; and each mail host (by its MX name) at most one SMTP session in five minutes and 20 a day per site, counted in the same directory; over either the result is `rate-capped` and no connection is made. Opt-in: a form that does not set the key is unchanged, and the module is not loaded for it. Two mail hosts at most, one session each, one RCPT; DATA is never sent. Only an `email` field the form declares is looked up, after the same shape check the handler already applies, and the address and sender are held to a character set with no control or structural character before either goes into a command. A missing `Net::DNS` accepts unverified and logs one ERROR. `lazysite check` says when outbound port 25 looks blocked on a site with a `mailbox` form (t/unit/tools/90) and makes no connection for any other.

residual risk
: A public mail server is probed from the site's address, within the order, cap, cache and per-host bound: at most one session in five minutes and 20 a day from one site to one mail host, so a flood of different addresses at one third-party server is a trickle, but a site with many forms still adds up per host across them. The caps and the cache are files in the site's cache directory and are per site, not per instance; many sites on one instance asking one mail host are not bounded together. A site whose cache directory is not writable fails open (checks are made uncounted, logged once). A server that says 250 to anyone, greylisting and a blocked port 25 give less than they appear to: a catch-all verifies every address (ruling 350 dropped the random-name probe that told them apart, so the owner sees such an address as verified), and the others accept the submission unverified. The guard judges addresses and names no host: a mail host a visitor controls that is public is a public host and may be probed like any other. The visitor's wait is up to six seconds on a form that sets the key.

ADR 0007 trigger
: Not fired on the developer agent's reading: no new capability, grant, sign-in method or interface to a site's data, and the address goes only to its own provider. The release manager may read the new outbound network behaviour caused by an unauthenticated request otherwise (see SM1477 for the nearest precedent: a visitor's request causing work).

verdict
: accepted on the developer agent's reading, awaiting the release manager's confirmation.

### 2026-12-01 - SM1536 (PENDING): a new form quarantines a sender at the site's own domain by default, and form-spam-save carries the switch

Assessment drafted by the developer agent (n949); awaiting the release manager's confirmation (ruling 343). No ADR 0007 trigger fires on the developer agent's reading: no new door, input type or grant.

what changed
: The conf of a form that did not exist is written with `spam_own_domain: on` by the four writers that make one (`form-targets-save`, `form-notify-save`, `form-uploads-save`, `form-spam-save`). The SM930 check in `extensions/form-handler.pl` is unchanged: a submission whose sender field is an address at the site's own domain is quarantined with its reason, as it was for a form that turned the key on. An existing conf is not rewritten, and a conf without the key still reads as off. `form-spam-save` (MCP `set_form_spam_keywords`) takes one more optional body field, `spam_own_domain` (on or off), written as the key's own line; the Handlers page offers it as a checkbox.

threat delta
: Less spam reaches the owner's attention on a new form: the own-domain sender is the signal most spam on one contact form used. The cost is a false positive: a member of staff who tests a new public form from their own address has the submission quarantined. Quarantine is not refusal: it is stored, flagged, kept off the bell and shown under the Quarantine filter, so a wrong guess costs the message its announcement, not its delivery to the store. The new field is gated `manage_forms`, the capability that already writes this conf's other keys; it adds no write the caller could not make to the same file through `form-notify-save`.

controls
: t/unit/forms/153 posts through the real handler: a form made by each writer holds an own-domain sender, an existing conf without the key does not and is not changed by a save, `off` lets the sender through and `on` holds it again, a value that is not on or off is refused naming the field; it fails on main. t/unit/manager/991 drives the action as a signed-in account: refused without `manage_forms`, and the key round-trips with the state the Handlers page reads.

residual risk
: A site whose new form is for internal use sees its genuine submissions held until `spam_own_domain: off` is set, and the Quarantine filter holds them meanwhile. The docs (`docs/forms`) say a new form has it on and how to turn it off. The check matches the whole sender field against the site's own domain and its subdomains only, as SM930 does.

ADR 0007 trigger
: Not fired on the developer agent's reading: no new door, no new capability, an existing gated action with one more field.

verdict
: accepted on the developer agent's reading, awaiting the release manager's confirmation. No ADR 0007 trigger fires.

### 2026-12-02 - SM1361 R1 (n959; 0.17.12, PENDING): each site in the shared container runs as its own Unix user, and one small root program starts them

Assessment drafted by the developer agent (n959), awaiting the release manager's confirmation. Possible ADR 0007 trigger: a new privileged process (the spawner), and a boundary that is the operating system's where it was the engine's. Rulings 359-362 settle the design; ruling 332 (R1) asked for it.

what changed
: In the shared container (`installers/docker/`) every process ran as `www-data` (ruling 210). Now each site is a numeric uid from `/srv/sites/uids.conf` (`NAME UID`, 20000-59999, gid = uid, never reused, no passwd entry), and:
: The one root process is the supervisor (`entrypoint.sh`) and `lazysite-spawn`, which it goes through for every step that touches a site. Compose gives it `cap_drop: ALL` and `cap_add: SETUID, SETGID, CHOWN, FOWNER` (no `DAC_OVERRIDE`); `no-new-privileges` and the read-only root stay. It runs in the group of the web server's user (`lazysite-front`, uid and gid 19000, made in the image), which it shares the run directory with.
: What the spawner does. `uid` allocates and persists a site's uid under a lock, and refuses a line of `uids.conf` it cannot read. `prepare` makes a site's folder the site's (2770, no world bit; a folder that was `www-data`'s is walked once and given to the uid; a folder that is anyone else's is refused). `run` becomes the site's uid (`setpriv --reuid --regid --groups`, its own group only, no inheritable capability) for `install.pl`, the check, the account tool, a brief, an export, an import. `pool` and `daemon` start `lazysite-pool.pl` and `lazysited.pl` as root with the identity to drop to (`USER=uid:gid`, `--user uid:gid`): the pool binds its socket, chowns it to the site's uid and the web server's group (0660), and drops, keeping its own group alone (`KEEP_SOCKET_GROUP=0`). `front` runs nginx and the waker as the web server's user.
: The supervisor reads nothing inside a site's folder (root holds no `DAC_OVERRIDE`, and what a site writes is not trusted): a site's install state, its backups and its conf are read by a command run as the site. A volume's own files (`sites.conf`, `always-on.conf`, `redirects.conf`, `uids.conf`) are root's, 0640.
: An existing `www-data` site moves lazily, at its first start after the upgrade, once (ruling 361): the folder is walked as root in the folder's own group, modes re-applied, `NAME/.owner-migrated` and `NAME/.pre-r1-owner` written last. `lazysite-sites chown-back NAME|--all` gives it back, for a rollback to the image before this one.
: `lazysite-pool.pl` (`USER=`, `GROUP=`) and `lazysited.pl` (`--user`) take `uid:gid` beside a name, never root by uid or by gid; `lazysite-check.pl` takes a number for `--owner` and `--group`.

threat delta
: Removed: with code execution in one site's pool, the other sites' stores, accounts, keys, secrets, notices and logs, and the root-owned `sites.conf`, `always-on.conf`, `uids.conf`. They are another uid's, mode 2770, and the pool holds its own group only. Two sites in one container are separate at the operating system, not only at the engine's confinement of a request to its docroot.
: Added: a root process in the container. Its inputs are the supervisor's own (a site name that matched `^[a-z0-9][a-z0-9-]{0,62}$`, `sites.conf`, which only root writes), never a site's. It acts on a site's tree in two ways, both made safe against what a site can plant: it never follows a symbolic link (modes by `lstat`, `chown -h`, new files by `O_EXCL` after the removal of what was there); and it walks only a folder that is not running (the migration at a site's first start, before its pool starts). A site's tree is read by root through the site's group only, so root cannot be made to read a file the site's mode closes.
: The pool, which starts as root and drops itself, is told its identity by the spawner alone: no start path names a user (t/lint/673).

controls
: t/tools/860 (the allocation: persisted, stable, never reused, range-bounded, locked, a malformed line refused); t/unit/daemon/18 (the pool and the runtime take `uid:gid`; root refused by uid and by gid; KEEP_SOCKET_GROUP); t/tools/861 (every call the container makes to `setpriv` and `chown`, against the real entrypoint: the pool and the runtime started as root and told the identity, `install.pl` and the rest as the site, nginx and the waker as the web server's user); t/tools/862 (the modes, symbolic links never followed, a folder that is anyone else's refused, `init`); t/tools/863 (the check takes a number); t/tools/864 (the migration once, the markers, the rollback, the container idle until a request); t/tools/210 (compose: `user`, the four capabilities and not `DAC_OVERRIDE`, the tmpfs, the Dockerfile's user); t/lint/673 (no pool or runtime starts without a uid; the drop is never given root).

residual risk
: Not built, and still shared by every site in the container: CPU, memory and inodes (no quota: one site can starve the others of them), `/tmp`, the container's network (one site can reach the others' loopback listeners and the proxy), and a kernel escape (the sites are separated by uid, not by a namespace; user-namespace remapping, per-site `/tmp` and network namespaces are not built). World-readable files in a site's tree are not made: the walk removes the world's bits, but a file a site's own code makes with a wider mode is its own. The supervisor and spawner are root with `SETUID`, `SETGID`, `CHOWN` and `FOWNER`: a flaw in them is a flaw as root with those four (not `DAC_OVERRIDE`, so a file closed to its group stays closed). The pool's two-group drop (ruling 311, as on Hestia) is not used here, to keep a site out of the group of every socket.
: Not proven here and named for the lab: that the separation holds (site A cannot read site B), the capability set the container really has, numeric uids on a read-only root, that nginx reaches the socket through the group, that uids survive a rebuild, a real `www-data` container migrated, the chown time at scale (SM1516), and what `git`, mail and the Odoo extension do with no passwd entry.

ADR 0007 trigger
: May fire: a new privileged process, and a change of boundary. The developer agent reads it as a hardening that removes more than it adds (a root that was not there, against a boundary that was not), with the spawner small, validated and tested for what it refuses, and leaves the verdict to the release manager.

verdict
: awaiting the release manager's confirmation.

### 2026-12-02 - SM1158 (n962; ruling 353; 0.17.12, PENDING): the payment hand-off keeps each order's access token with the attempt and runs `pay.settle` as the service credential

Assessment drafted by the developer agent (n962); awaiting the release manager's confirmation. Ruling 353. Boom 0.51 and the pay pack 1.1.0.

what changed
: When a visitor starts a payment for an Odoo order, the order's `access_token` (the portal token that `pay.payable` has just accepted for that order, sent in the request body to the start route) is stored in the attempt's own file, `lazysite/payments/attempts/<id>.json`, which until now held no secret. The payments hand-off sends it to `pay.settle`, which replaces `pay.record` and runs as the Odoo service credential (SM1538) alone, for no person. The token is dropped from the attempt when the hand-off no longer needs it: once Odoo has posted the payment (it is needed until then, because each poll for `post_processed` is a call of `pay.settle`), when the attempt is held for a person, and when the hand-off is given up. An attempt with no token is not sent and is held to be recorded in Odoo by hand.

threat delta
: What an attacker who can read the attempt store now gets: the access token of each order that has a payment attempt not yet finished, with the order's name beside it (`order_ref`). The token grants payment of that one order (the portal link to view and pay it) and nothing else: it opens no other order, no account, no write to the books other than a payment Odoo's own portal would take, and the service credential is not in the store. Before this, the same reader had the order names, amounts, provider session ids and the hosted-payment URLs. The attempt store was already private state of the site (the shared-store group, not the docroot), and the secret is no wider than the store's other contents. A payment is taken from the customer's own card at the provider, so the token cannot move money from anyone. The Odoo plan records of the hand-off's call also held the parameters of the spent call; the token is now nulled there (see controls).

controls
: Stored in the attempt's file only, written through the same atomic private write as the rest of the record: mode 0660, group the site's, in `lazysite/payments/`, never under the docroot and never in a site package (the descriptor declares no `storage`). It is not in the call record (a field list that refuses any other key), the audit trail, an event marker, the status route's answer (a code only), a log line, a command line, an error or a `lazysite check` finding. It travels in the body of the call to OOM as an engine-given parameter (never a binding's, never a request's: `Binding::ENGINE_PARAMS` names it, and a binding that tries to set it is refused when it is saved). The Odoo extension nulls it in the plan, run and journal records of the spent call (`Binding::ENGINE_SECRET`, `_redact_spent_plan`), scrubs it from the text of a fault it logs, and the payments extension scrubs it from every text it keeps or logs; Odoo's `not-found` and `usage` answers are held, never echoed. It is dropped from the attempt as above, and the daily prune removes the finished attempt after `payments_keep_days`. Tests with a sentinel token: t/unit/payments/100 (the one file that holds it, the mode, the call shape, the log, the hand-off record and the answers), t/unit/odoo/262 (no file of the Odoo state holds it after the call), t/integration/835 (not in the answer to the visitor, the status route, the call record or the provider's requests).

residual risk
: While a payment is recorded and not yet posted by Odoo's cron (usually ten minutes, at most a day), and while a hand-off is being retried (at most three days; a configuration fault, seven), the token is in the attempt file. A plan the hand-off leaves unknown (the answer never came) keeps its parameters until a person settles or dismisses the run on the Odoo page, so the token stays in that run's records until then. An operator who has the store's group can read it. The token is the order's, and an order that has been paid can no longer be paid with it.

ADR 0007 trigger
: May fire: a new secret held by the site. The developer agent reads it as a stored token of narrow reach, in a store that already held the payer's order and session, and leaves the verdict to the release manager.

verdict
: awaiting the release manager's confirmation.

### 2026-12-04 - SM268 restore (n977; 0.17.13, PENDING): a full restore gives the directories it makes their declared modes under any umask

Assessment drafted by the developer agent; awaiting the release manager's confirmation.

what changed
: `install.pl --restore-full` extracts with `--no-same-permissions`, so the directories `tar` made, a docroot the restore had to make, and the docroot's own mode (from the archive's `./` entry) took the process umask. Under umask 022 a restore left `manager`, `assets`, `lazysite/templates` and the rest without group write, and the site's CGI could not write where a fresh install lets it. The restore now gives each declared directory the extraction made its declared mode (from the install manifest) and the site's group, gives a docroot it made the declared `{DOCROOT}` mode, and puts back the docroot's mode from before the extraction. A directory that already existed is left as the sysop had it. The rest of n977 is test fixtures and needs no assessment.

threat delta
: None new. The modes set are the ones a fresh install already sets and `lazysite check --fix` already repairs to (group write for the site's group, setgid where declared). Nothing is made world-writable. No path outside the docroot is touched. A symlinked directory is skipped.

controls
: Only paths in the manifest's declared directory list, only under the docroot being restored, only directories the extraction itself created. The archive's members are still vetted for traversal before anything is written (`safe_tar_extract`, SM268 H16), and setuid bits from the archive are still not restored.

residual risk
: A restore run under a stricter umask (0077) now gives the declared directories group access they would not have had. That is the intended state of a lazysite site, the same as an install under that umask (t/tools/914).

ADR 0007 trigger
: None fires: no new secret, network surface, privilege, or authentication path; the change brings a restore's modes in line with the install's.

verdict
: awaiting the release manager's confirmation.

### 2026-12-04 - SM1114 (n979; 0.17.13, PENDING): a SIGTERM that lands just before a PUT's blocking read ends the CGI and removes its temp file

Assessment drafted by the developer agent (n979); awaiting the release manager's confirmation. A follow-on to the SM1114 TERM guard (`guarded_put`).

what changed
: `lazysite-dav.pl` read the PUT body with a buffered `read` on STDIN. Perl runs a signal's handler at the next op boundary; a TERM that arrived after the last boundary and before the `read()` that then blocked on the front's pipe was noted and not acted on, so the guard's `exit 143` and the END block that unlinks the temp did not run, and the CGI stayed up with the temp on disk until it was killed (seen once in about forty release-gate runs, `t/unit/dav/33`, 4 December 2026). The body is now read by `_read_body_chunk`: a `select` that returns at least every half second, then a `sysread` of data already there. No byte is read, written or kept differently, and no limit changes.

threat delta
: Closes a denial of service and a leftover file. A client that stalled a PUT mid-body, or a front that timed out and sent TERM once, could leave a CGI process and a partial `name.tmp.<pid>` in the tree (visible over WebDAV until swept, and the process held until the front killed it) when the signal fell in that window. Nothing is widened: no new input, path, credential or privilege. The only new behaviour is that a stalled body read wakes twice a second.

controls
: The TERM, PIPE and HUP guards of `guarded_put` and the END unlink are unchanged and now reached whenever the signal arrives. The write-path lints still read `do_put` and `_stream_body` in one piece. Tests: `t/unit/dav/40` puts the TERM in the window on every run (`t/lib/DavTermInGap.pm`) and requires exit 143 with no temp and no stored file (it fails on the old code); `t/unit/dav/33` keeps the TERM-mid-body case and passes 20 runs in a row.

residual risk
: A TERM now takes up to half a second to be acted on while the body read waits. The other STDIN reads (the refusal drain, PROPFIND and LOCK bodies) still use a buffered `read` and can lose a TERM in the same window; they hold no temp file, so nothing is left in the tree, only a process until the front's kill. A process killed outright (SIGKILL, power) still leaves its temp, which the next successful PUT of the same name sweeps after an hour (unchanged).

ADR 0007 trigger
: Does not fire: no new secret, input, privilege or dependency. The developer agent reads it as a robustness fix to an existing guard and leaves the verdict to the release manager.

verdict
: awaiting the release manager's confirmation.

### 2026-12-06 - SM1146 (n981; 0.17.14, PENDING): file-scope state in a script is set before the line that runs the program, so the Odoo endpoint's batch cap holds

Assessment drafted by the developer agent (n981); awaiting the release manager's confirmation. A fix to the Odoo endpoint's batch (SM1146).

what changed
: `lazysite-odoo.pl`, `lazysite-pay.pl` and `tools/lazysite-hestia-domain.pl` assigned file-scope variables below the line that runs the program (`exit main() if !caller;`, or the `unless (caller)` dispatch). Run as a script, those assignments never ran: `$MAX_BATCH` (the number of calls one API.batch may hold) was undef, so every batch was refused; `$SITE_FAULT`, and in the payments endpoint `$ID`, `$WEBHOOK_CAP` and `$START_CAP`, were undef or unset the same way. The assignments now sit above that line. No logic changed.

threat delta
: Closes a refusal of a feature and an undefined limit. The batch fault refused every batch (a denial of a feature, not an exposure). The payments endpoint read its bodies against `$WEBHOOK_CAP` and `$START_CAP`, which were undef when it ran as the program; they are now 256 KiB and 16 KiB as written. Nothing is widened.

controls
: `t/lint/675` fails any script with a file-scope assignment below its run line (it fails on the old code in the three files). `t/integration/846` runs the Odoo endpoint as the CGI does, in a child, and requires a batch of two to be answered and a batch of eleven to be refused with the cap named (it fails on the old code).

residual risk
: The lint reads the run-line forms used in this tree; a new form of guard would need adding to it. A `my` declared without an initialiser below the line is untouched by design (it holds nothing to lose).

ADR 0007 trigger
: Does not fire: no new secret, network surface, privilege or authentication path.

verdict
: awaiting the release manager's confirmation.

### 2026-12-06 - SM223 (n981; 0.17.14, PENDING): the one-rule front end serves a docroot's static files on a site with no ACL store

Assessment drafted by the developer agent (n981); awaiting the release manager's confirmation. A fix to the static-file ACL rule (SM223).

what changed
: `lazysite-processor.pl` served a primary-docroot static file only when the request's content root was not the docroot or the site had `lazysite/auth/acls.json`. Behind the one-rule front end (the pool's front door, `lazysite-front.pl`), the route sends an existing file on a site with no store to the processor as `static`, so those files were a 404. The serve now also runs when the processor is behind a front door (`LAZYSITE_FRONT_DOOR`; `lazysite-front.pl` sets it for a page or static route). `_serve_content_static` and its extension deny list, engine-tree refusal, confinement and ACL check are unchanged.

threat delta
: Widens what the processor answers on a site with no store, only behind the front door, and only to what the web server would have handed over directly on that site: an existing file under the docroot that is not on the serve's deny list (source, config, key, backup and script extensions) and not inside the engine tree. Nothing a site with a store did not already have: with a store the same call ran before.

controls
: The serve's own refusals apply as they did, on the canonical path. `t/integration/847` requires a stylesheet and a PDF to be served on a site with no store through both front ends, a protected file to bounce (302) and an unlisted one to be served on a site with a store, and the plain processor to keep its 404 for a docroot PDF (`t/integration/35`). It fails on the old code.

residual risk
: A site that sets `LAZYSITE_FRONT_DOOR` for the processor by hand without a front door in front of it now has its docroot statics served by the processor; they were reachable by the web server in that arrangement anyway.

ADR 0007 trigger
: Does not fire: no new secret, network surface, privilege or authentication path.

verdict
: awaiting the release manager's confirmation.

### 2026-12-06 - SM1546 (0.17.14, PENDING): an Odoo binding carries a request secret to an operation's perform(), and a returned secret goes back only to the request that made it

Assessment drafted by the developer agent (SM1546); awaiting the release manager's confirmation. Built to the rulings of 6 December 2026, in the Odoo extension; nothing in core.

what changed
: A binding gains `secrets:`, naming request fields. At a call the extension takes those fields out of the request's input at once (`Lazysite::Odoo::call`) and gives their values, in memory, to `perform()` of an operation applied at once (OOM's `immediate`) that declares them in `secret_names`: no plan, journal, run folder or result is made, and the value is never sent to `oomd` (the call runs in-process). Saving a binding is refused, naming the secret, when its operation does not declare it, is not applied at once, or the binding is scheduled; a form, the schedule, a page render and an agent's `odoo_run` refuse such a binding, and a `GET` carrying one is refused 405 (a form stores its submission, a URL is logged, and the control API and MCP keep a call's parameters). Each call that carries a secret counts on the sign-in limiter's own key `odoo-ip=ADDRESS` (`Auth::LoginRate`, five in five minutes) before Odoo is asked, and is one call record and one `odoo-call` audit row carrying `secrets=N` and no value, in every mode, public included. A value an operation marks secret in a custom change's `returned` (boom's `shop.guest_basket` `access_token`) is taken out of the in-memory result before anything is saved from it and is added back only to the answer of the immediate apply that made it, which was lost before because the answer is built from the journal.

threat delta
: Adds a new input to a PUBLIC endpoint: a visitor may now send a secret (a password, a code) to an Odoo operation that sets or checks one, with no sign-in, as the shop's set-password page needs. Each call is a guess at a token or a password and is held to the sign-in limiter's IP key (five in five minutes), counted before Odoo is asked; the operation's own checks (a token from a mailed link, Odoo's policy) stand behind it. The secret is held in memory for the call, and is in the web process, the request body and the operator's own TLS; it is added to the set of values scrubbed from a fault's text for the length of the call. A returned secret reaches the requester of the immediate apply it came from, over the same response as the rest of the answer, and is kept by lazysite nowhere. Nothing is widened for a binding with no `secrets:`.

controls
: The value is cut off in three places: the input (taken out before the gate, the record, the parameters or a log can copy it), `_run` (perform() is its one consumer, and the daemon is never given one) and the answer (a returned secret is added to the one immediate apply's answer after the result is saved, and a confirm, a resume and an idempotent repeat answer without it). The operation must declare it and the binding is checked when saved and again at each call. The limiter is the sign-in's own counter, so a limiter that cannot count refuses (ruling 206). Tests: `t/unit/odoo/269` sends a secret and a returned secret through real calls and searches every file under the test's temp tree, the captured log, the call record, the audit rows and the answer for each value, after showing the search finds a value that is there; it refuses a binding that names an undeclared secret, shows the sixth call from one address refused by the limiter and a call without a secret not counted, and shows one audit row per call with no value (it fails on the old code, and with the result's secret left in place the file search fails). `t/unit/odoo/270` runs the endpoint as the CGI: a POST with a secret, the refused `GET`, the sixth POST refused by the limiter behind a trusted proxy, and the token in the response and in no file.

residual risk
: Five attempts in five minutes from one address is the sign-in's own bound; an attacker with many addresses can make more guesses at a mailed token, and the operation's token entropy and Odoo's expiry are what hold then. Sign-in attempts and secret-carrying calls share one counter per address, so a visitor who has made five secret calls is held from the Odoo sign-in for the rest of the window, and the reverse. Odoo's or an operation's own fault text that repeats a secret is scrubbed by value from the log and the answer, so a transformation of the value (hashed, truncated) is not. A returned secret is in the response body, so it is as private as the connection and the page that keeps it; the page's own storage of it is the site's. Against an OOM that predates 0.60, a custom change's secret is in that OOM's own journal and result file, where lazysite cannot reach it; the extension only strips what its in-memory result marks `secret`. A call with a secret under `odoo_daemon: required` is refused (`config`, naming the setting) rather than run in-process, so such a binding does not work on a site that requires the daemon until a sysop sets `on` or `off`.

ADR 0007 trigger
: Fires in part: a new public input that carries credentials, and a use of the sign-in limiter by a second path. No new dependency, privilege or stored secret, and no change to core. The developer agent asks the release manager to decide whether it is recorded in ADR 0007.

verdict
: awaiting the release manager's confirmation.

### 2026-12-07 - n986 (0.17.14, PENDING): the Odoo endpoint writes one access-log line per request, with its phases and no secret

Assessment drafted by the developer agent (n986); awaiting the release manager's confirmation. A new first-party log writer in core (`lib/Lazysite/AccessLog.pm`), called by `lazysite-odoo.pl` alone.

what changed
: Every answer of `lazysite-odoo.pl` now appends one line to `lazysite/logs/access-YYYYMMDD.jsonl`, the processor's own file, after the body is sent. The fields, all named by the endpoint one by one: `t` (epoch seconds), `p` (the request path with the query cut off, control characters removed, 200 characters), `s` (the status number), `ch` (the fixed word `odoo`), `h` (the sanitised request host), `ms` (the request's milliseconds) and `tm` (the `Lazysite::Timing` phases, numbers only: config, identity, load, render, call and, for a write, plan, plan-store, prune, approve, apply). Nothing else is passed to the writer. The five new phase names are declared by the extension and the endpoint through `Lazysite::Timing::register_phases` (a generic hook; core names none), and the engine enters them inside an Odoo write's call.

threat delta
: A new file write on a public endpoint's every request, into a log the processor already writes, under the same directory and mode (0664, the `logs/` directory made if absent). The line carries no cookie, bearer or other header, token, session id, visitor key, address, user agent, referrer, account name or body; the query string, where a read's parameters and a binding's id are, is cut off; a binding's secret is a POST body field and never in a URL (SM1546). `tm` is a JSON object whose keys and values the writer checks against a pattern of lower-case names and numbers before it writes, and `ch` is checked to a short fixed word, so a caller's text cannot reach the line other than as `p` and `h`, which are stripped of control characters and escaped as JSON. A request that is refused (a wrong method, a missing token) is a line too, so a flood of refused requests grows the file; it is the processor's own retention that bounds it.

controls
: The line is written only when the site's access log is on: `first_party: off` in `lazysite/stats.conf` writes none, and `retention_days` prunes the day-files on the first line of a new day, as the processor's writer does. Writing never breaks the answer: it runs in an `eval` after the body is sent and returns whether it wrote. The channel is `odoo`, which `extensions/stats.pl` leaves out of visits. `t/unit/odoo/271` sends a cookie, a bearer header, a query parameter and a body field that each carry a marker and requires that none of them, the visitor token or the address is in the log, that the line has exactly the fields above, that a refused request and a read are one line each, and that a site with the log off has none; it fails when the writer is not called, when the query is kept, and when `first_party: off` is ignored. `t/unit/odoo/272` and `273` prove the phases on the oomd and in-process paths.

residual risk
: The path and host are the request's own, so a client chooses them within the limits above (a long path is cut at 200 characters). The file is the operator's, as the processor's is; a person who can read `lazysite/logs/` can see when each Odoo request was made, how long it took and its status, and for a write which phases it spent time in. The processor's own writer (`lazysite-processor/access-log.pm`) is a second copy of the `stats.conf` reading and the retention rule, because the processor loads no module (ADR 0001); a change to one has to be made in the other.

ADR 0007 trigger
: Does not fire: no new secret, network surface, privilege or authentication path, and nothing the endpoint did not already know is written.

verdict
: awaiting the release manager's confirmation.

### 2026-12-07 - n987 (0.17.14, PENDING): the Odoo plan prune runs in a detached process, at most hourly, bounded

Assessment drafted by the developer agent (n987); awaiting the release manager's confirmation. A runtime change inside the Odoo extension (`Lazysite::Odoo`) and `lazysite-odoo.pl`; core is unchanged.

what changed
: Removing plans older than 7 days (and daemon run folders of that age) moved out of `_new_plan_dir`, where it ran inside a customer's write, to `Lazysite::Odoo::prune_if_due`, which `lazysite-odoo.pl` starts after the answer, as a detached process (a double fork), because the warm-fork child sends its answer only when the endpoint returns and a CGI response ends only when every holder of stdout has closed it. It runs at most once an hour per site, decided by the mtime of the new file `lazysite/odoo/prune.stamp` (mode 0660, under the engine tree the front door never serves), and removes at most 500 entries per pass.

threat delta
: One new file, the stamp, holding a timestamp and no secret. The set of things removed is the one the prune always removed: a plan or run folder older than `$PLAN_KEEP_DAYS` that is not an open unknown-outcome run (SM1279 is unchanged: such a run is kept, and so is the run folder it names). Plans and their stored file bytes now outlive their expiry by up to an hour plus the passes a backlog needs, so a plan past 7 days can remain on disk for a little longer than before. A plan is still unusable once its `$PLAN_TTL` (an hour) has passed: the confirm checks the age, not the prune.

controls
: A non-blocking exclusive `flock` on the stamp lets one process prune at a time; a busy lock skips and never waits. The stamp is updated before the pass, so a crash does not become a prune on every request. The pass is in an `eval`; a failure is one `the plan prune failed` line in the log and never changes the answer or its status. `t/unit/odoo/360` and `361` prove each of these (361 through the real warm-fork parent, a plain CGI and the process tree) and was sabotaged once per test.

residual risk
: A site that stops receiving requests stops pruning (nothing else runs it: the daemon's job list is closed and no extension can add to it). A flood of writes within one hour makes plans the pass cannot remove until later passes, bounded by 500 per hour; the plan store grows by what the shop writes meanwhile.

ADR 0007 trigger
: Does not fire: no new secret, network surface, privilege or authentication path.

verdict
: awaiting the release manager's confirmation.


### 2026-12-07 - n988 (0.17.14, PENDING): the Odoo extension hands OOM five cache keys from odoo.conf, and odoo_cache_stamp_conf is a name only

Assessment drafted by the developer agent (n988); awaiting the release manager's confirmation. A runtime change inside the Odoo extension (`Lazysite::Odoo`, `Lazysite::Odoo::Daemon`, `Lazysite::Odoo::Check`) and its settings page; core is unchanged.

what changed
: `lazysite/odoo.conf` may carry `odoo_data_cache`, `odoo_data_cache_max_mb`, `odoo_cache_ttl_fields_unstamped`, `odoo_cache_ttl_stamp_denied` and `odoo_cache_stamp_conf`. A key the site sets is written to the oomd config `write_conf` makes and given to the in-process OOM Config (the connection user's and a person's own session); an unset key is written nowhere, so OOM's own default applies. `odoo_cache_stamp_conf` names an ops config whose login may read `ir.model.fields`; OOM takes a path, and lazysite resolves the name to `lazysite/odoo/ops/NAME.conf` in the site's own tree.

threat delta
: The one value that points at a credential is `odoo_cache_stamp_conf`: the ops config it names holds a login and the path of that login's key file. The site's `odoo.conf` carries the NAME only. The check refuses anything but `[A-Za-z0-9][A-Za-z0-9_-]{0,63}`, so a path, a `..`, a dot, a URL, a `user:password` and a host are refused, and a refusal never repeats the value (a mistyped line may have carried a secret). The resolved path is always inside the site's own `lazysite/odoo/ops/`, never one an operator's file can choose, so the setting cannot make OOM load an arbitrary file as an ops config. The file is placed by the operator, who owns the key it names; lazysite never writes it and never reads it (it stats it for `lazysite check`). The ops config's login can read the schema state (ids and a write date of `ir.model.fields`), no record. The other four values are numbers: a switch, a size, two lifetimes. A longer `odoo_cache_ttl_fields_unstamped` means a field changed in Odoo is seen by a login that may not read the schema up to that long later, never a record shown to a person who may not see it: entries are still kept per Odoo address, database and login.

controls
: Validation in `Lazysite::Odoo::Daemon` (`cache_ttl_from`, `cache_stamp_conf_from`, and the data cache's two), run by `connection()`, so a bad value is refused by name and line before it reaches OOM or oomd's config, and every Odoo call is refused while it stands. `lazysite check` says which keys are set and FAILs a bad one. `t/unit/odoo/994` proves each key's round trip on both paths, an unset key's absence, a bad value of each kind, the URL and `user:pass` refusals with no echo, and the check; it was sabotaged once.

residual risk
: A site that places an ops config whose login is more privileged than it needs gives OOM a login that can read more than the schema state; OOM uses it for that read only, and the operator chooses the login. A site with `odoo_cache_stamp_conf` set and no file in place gets no stamped definitions (OOM then does not use oomd's own credential); `lazysite check` warns. OOM older than 0.50 does not know the two lifetimes and oomd refuses a config that carries one; `lazysite check` warns.

ADR 0007 trigger
: Does not fire: no new secret is stored by lazysite, no network surface, privilege or authentication path.

verdict
: awaiting the release manager's confirmation.


### 2026-12-17 - SM1581 (0.17.16, PENDING): an apply-immediate Odoo write is one oomd request, and the approval on it names the person

Assessment drafted by the developer agent (SM1581); awaiting the release manager's confirmation. A runtime change inside the Odoo extension (`Lazysite::Odoo`, `Lazysite::Odoo::Daemon`, `Lazysite::Odoo::Check`) and the endpoint's timing phase list; core is unchanged.

what changed
: Where oomd's health lists `run-apply` (boom 0.65), an `apply: immediate` write is one `run-apply` request in place of `run`, `approve` and `apply`. Lazysite keeps whether oomd offers it in `lazysite/odoo/oomd-phases.json` (`{ pid, phases, at }`, mode 0660 under umask 0007, written through a temporary file and renamed) under the pid the supervisor started oomd as; a new pid is asked again and a failed health keeps nothing. A write with no key from the caller sends a one-use key lazysite makes (`lz1-r` and 32 random hex digits from the plan-id generator), which is written to no file and no call record. A new timing phase `run-apply` is declared with the others.

threat delta
: The audit changes for the approval. The three requests record the plan and the apply as the person and the approval as `binding:<id>`; the one request carries one actor, the person's label as `run` sends it, so oomd's approval is by the person and the binding is named in the approval's note (`apply: immediate on the binding <id>`) and in lazysite's own `meta.json` (`binding`). The standing approval of the binding is unchanged; what is recorded for it is the person's label with the binding's name beside it. The phases record holds phase names only: no secret, no parameter, no person. The one-use key is a bearer of nothing: it names a run in oomd's own registry and is not a credential.

controls
: A key the three-request path already holds stays on it (its `meta.json` has a run and no `run_apply`), so one key is never on both paths. oomd's refusal of a key used the other way is a named refusal and is never retried down the other path. A key whose first write was approved and refused at the apply is answered `idem-unapplied` and nothing is sent. A spent anonymous binding's records are redacted as before: the visitor hash in the approval of oomd's `run.json` is reached by the same pass. `t/unit/odoo/421` proves each of these against a stand-in daemon that wraps the vendored OOM, and `t/unit/odoo/422` proves the offer is read once per daemon.

residual risk
: Nothing here has seen a real `run-apply`: the vendored OOM is 0.44, the tests play the daemon, and a manual run against the real oomd on the HPS lab is the release check. oomd holds one `.idem` file per immediate write, where a write with no key made none; whether oomd removes them with the run is not settled here. One timeout covers plan, approval and apply together. A crash of the web process between oomd's answer and the `meta.json` write leaves a run oomd knows and lazysite has no record of; a caller's repeat heals it.

ADR 0007 trigger
: Does not fire: no new secret, network surface, privilege or authentication path.

verdict
: awaiting the release manager's confirmation.


### 2026-12-17 - SM1583 (n1010; 0.17.16, PENDING): a dot path and a private-store file no access rule covers are not served

Assessment drafted by the developer agent (n1010); awaiting the release manager's confirmation. A fix to what the engine serves (SM1583), from an external report against the 0.17.2 Docker install.

what changed
: A request whose path has any segment starting with a dot is the site's 404, on the request path and on the resolved path, in the processor (`lazysite-processor.pl`, `lazysite-processor/pipeline.pm`) and in the one-rule front door (`Lazysite::FrontDoor::route` answers `denied`); `/.well-known/` is served as before. The cgi and fcgi web server templates under `installers/apache/` and `installers/nginx/` refuse the same paths with the same exception. A file in the private store, or a page rendered from it, that no access rule in `acls.json` covers is refused, closed by default, and logged as a WARN `store anomaly` naming the path (`_store_unruled`, `lazysite-processor/acl.pm`). `tools/lazysite-check.pl` lists such files with the remedy.

threat delta
: Narrows what is served. A dot file or anything under a dot folder (`.git/`, `.env`-style names whose extension was not on the deny list) was served as a static file; it no longer is. A store file left without a rule, which was served to anyone, is refused. Nothing new is served and no new input is read.

controls
: `t/unit/processor/74`, `t/unit/lib/21`, `t/integration/847`, `t/integration/237` and `t/tools/04` cover the refusals, the `/.well-known/` exception, a symbolic link to a dot file, and the check's finding. A site whose web server config was made from an older template keeps it until the config is made again; the engine refuses the same paths behind it.

residual risk
: Any entry in `acls.json` over a store file counts as covering it, a write-only entry included, so a site-wide write-only `/` entry turns the store check off for that site. The owner decided on 17 December 2026 that only a read list or a draft flag covers a store file; that change (n1009) follows. A site that served a dot file on purpose loses it.

ADR 0007 trigger
: Does not fire: no new secret, network surface, privilege or authentication path.

verdict
: awaiting the release manager's confirmation.

### 2026-12-17 - SM1582 (n1010; 0.17.16, PENDING): a theme refused for a missing layout says whether the layouts repository offers it

Assessment drafted by the developer agent (n1010); awaiting the release manager's confirmation. A change to a refusal and the Appearance page (SM1582).

what changed
: A theme refused because its layout is not installed now carries `kind: missing-layout`, the missing layouts, and `offered`: whether the configured layouts repository lists them. `layouts_offered` (`lib/Lazysite/Manager/Layouts.pm`) reads the repository's `manifest.json` once, on this refusal only, with a 5 second timeout, through `_http_get` after the `_valid_repo` check. When every missing layout is offered, the refusal carries `install_with` (the `layout-install` call for each) and `next`. The Appearance page (`starter/manager/appearance.md`) asks the person, then posts `layout-install` and the same theme upload again, each under its own grant. Nothing is installed by the refusal itself.

threat delta
: One outbound read of the configured repository's manifest is added to a refused theme upload. It reads the same configured repository the catalogue reads, bounded by a 5 second timeout; a failed read leaves `offered` out. The install it offers is the existing `layout-install` action, checked against its own grant (`manage_layouts`) when the page posts it.

controls
: `t/unit/processor/17` (one read, the timeout, offered true, false and absent), `t/unit/mcp/61` (`install_with` and `next` over MCP, nothing installed), `t/unit/manager/06`, `t/unit/manager/1582` (the page's two calls with the same bytes, declined, refused by the gate).

residual risk
: A slow or unreachable repository adds up to 5 seconds to a refused upload.

ADR 0007 trigger
: Does not fire: the read is to the repository the site already configures and the catalogue already reads; no new secret, privilege or authentication path.

verdict
: awaiting the release manager's confirmation.

### 2026-12-17 - SM1577 (n1010; 0.17.16, PENDING): a theme or layout upload works in a private folder made new for each request

Assessment drafted by the developer agent (n1010); awaiting the release manager's confirmation. A fix to the upload working folder (SM1577).

what changed
: The theme upload and the two layout install actions worked in `/tmp/lazysite-<kind>-<pid>`, a name fixed by the process id and made with `make_path`, which accepts a folder already there. Each now uses `make_working_dir` (`lib/Lazysite/Manager/Common.pm`): a new folder under the process's temporary directory (`TMPDIR`, else `/tmp`), with an unpredictable name and mode 0700, extracted into by its resolved path, and removed on every way out by `remove_working_dir`, which removes only a folder this process made. The two pattern-guarded cleaners are removed.

threat delta
: Closes a pre-creation risk on a shared host: another local user could make the fixed-name folder first, and the upload would extract into it. The new folder cannot be named in advance and is not shared. Removal is limited to folders this process registered, so no folder found by name is removed.

controls
: `t/unit/manager/104`: the helper, a temporary directory reached through a link for all three actions, a folder at the old name neither used nor removed, the folder gone after each success, refusal and die, and a hostile `TMPDIR`.

residual risk
: Folders at the old names left by earlier releases are not swept; the release notes say they may be removed by hand.

ADR 0007 trigger
: Does not fire: no new secret, network surface, privilege or authentication path.

verdict
: awaiting the release manager's confirmation.

### 2026-12-17 - SM1583 (n1009; 0.17.17, PENDING): only a rule that governs reading, or an owner-only one, covers a private-store file

Assessment drafted by the developer agent (n1009, n1014); awaiting the release manager's confirmation. A narrowing of what counts as covering a private-store file under SM1583, by the owner's decision of 17 December 2026, and of 18 December 2026 that an owner-only rule covers.

what changed
: `_store_unruled` (`lazysite-processor/acl.pm`) asks `_acl_entry_for` with mode `store`: an `acls.json` entry with a read list or a draft flag (as mode `see` asks), or an owner and no write list (K5's governed content the public may see), covers a store file. A store file whose only rule carries a write list and no read list or draft is refused and logged as a `store anomaly`, as one with no rule is. The lazysite check finding (`report_unruled_store_files`, `tools/lazysite-check.pl`) uses the same test.

threat delta
: Narrows what is served. A site-wide write-only `/` entry no longer turns the store refusal off, so a store file it alone covered, which was served to anyone, is refused. Nothing new is served and no new input is read.

controls
: `t/integration/996` (a store file under only a write-only rule is the site's 404 and logged; under a read rule it is served to the reader, and under an owner-only rule to the public), `t/tools/04` (the check names a store file under a write-only rule over its folder or a site-wide one, and not one under an owner-only rule), `t/unit/processor/129` (the lookup agrees with the reference walk for mode `store`), and `t/integration/103` and `104` (K5).

residual risk
: A site that relied on a write-only entry to serve a store file openly loses it until it adds a read rule; `lazysite check` names each such file.

ADR 0007 trigger
: Does not fire: no new secret, network surface, privilege or authentication path.

verdict
: awaiting the release manager's confirmation.


### 2026-12-17 - SM1587 (PENDING): an enabled extension serves a public page at a path its own function answers

Assessment drafted by the developer agent (SM1587); awaiting the release manager's confirmation. A new hook kind, `hooks.site_pages`, in core (`Lazysite::Extensions::Hooks`, `lazysite-processor/extensions.pm`, one block in `lazysite-processor.pl`); the payments extension is its first user.

what changed
: An extension declares `{ page, path }`: a page file in its payload's `pages/` directory and a function that answers the site path the page is served at (or nothing). For a request that no page of the site's own answers (no `.md`, no `.url`), the processor serves that file at that path, from the payload, while the extension and what it requires are on. The page carries its own `auth:`; the hook adds no gate. The render is never cached.

threat delta
: A new public path can now answer from a file outside the content root. Spoofing and Tampering: the file is the extension's own, checked at the index build as a regular file in the payload (not a link) and again at the request, and allowed to leave the content root by its real path under the payload's `pages/` only. A site's own page at the path always wins, so an operator can replace the page and an extension cannot take over a page a site has. Elevation of privilege: the path function runs as the extension's code through the one door (`call_hook`), which checks the extension is on, the function is one the index names and the module is the extension's own; one that dies or answers nothing means no page. Core refuses a path the engine owns - a system page, `/docs`, `/assets`, `/cgi-bin`, the engine's tree, the manager path, the sign-in path, the home page - and any path that is not plain segments of letters, digits, hyphens and underscores (no dot, no empty segment, no trailing slash, no query), so an extension cannot claim a page the engine needs or reach a file by a crafted path. Information disclosure: a page that needs a sign-in says so in its own front matter and is gated as any page is; a render is never kept, so none outlives the answer that made it.

controls
: `t/unit/extensions/93` proves the page is served from the payload at the answered path while the extension is on; 404 off, at another path, and when the function answers nothing; the site's `.md` and `.url` win; the path follows the function with the old path a 404; a path the engine owns or a malformed one serves nothing; a declaration naming a missing or linked file is refused at the build; no render is kept; two extensions that answer one path are served by the first by id; the new core code names no extension. It was sabotaged: the site-wins guard, the enabled list (with the call's own check), the owned-path refusal and the no-cache line each turn it red.

residual risk
: An extension is Perl running as the site user and is trusted code (ADR 0009 keeps out-of-tree extensions aside until a signing story exists); the hook is a contract, not a sandbox. The path function runs for every request that reaches the block (a request no page of the site's answers, a 404 included) while an enabled extension declares the hook; it is the extension's to keep cheap. Two extensions that answer one path are not reported by `lazysite check`: the first by id serves.

ADR 0007 trigger
: Assessed for a new external interface (a public path served from an extension's payload) and judged not to fire as one: the path is a page of the site's own kind, behind the same auth, ACL and payment gates, and the site's own page always wins. It is the release manager's to confirm. No new secret, no sign-in method, no dependency.

verdict
: awaiting the release manager's confirmation.

### 2026-12-17 - SM1578 (PENDING): AI forms - a form a person's AI fills in over MCP, and a thread it hears back on

Assessment drafted by the developer agent (SM1578), awaiting the release manager's confirmation. The AI forms extension opens one new door: an account the operator has approved, holding `mcp` and `aiforms_submit`, can store text on the site through a tool. Whether that is the door ADR 0007 names is for the release manager; the developer agent's reading is that it adds no new credential, listener or network call, and widens what an authenticated MCP caller may write by one bounded, per-account store.

what changed
: A new extension, `aiforms`, ships off (`contract => 1`). When an operator turns it on, a form the site defines (`lazysite/aiforms/forms/<name>.json`) is offered to the groups it names. An account in such a group, holding `aiforms_submit`, can list and read its forms, submit a report to one (`aiforms_submit`), list and read its own reports and the site's replies, and answer a question the site asked (`aiforms_answer`, only while the record's status is `asking`). Staff holding `aiforms_manage` can list, read, reply to, change the status of and delete any record and edit the forms. A record is one file, `lazysite/aiforms/records/<id>.json`, mode 0660, written atomically under a per-record lock; it is not served. The core `submit_feedback` tool and the `feedback` capability are removed in the same release. A generic hook lets any declared handler return an `audit_target`, a plain id the doors write as the audit row's target; it names no extension.

threat delta
: A caller may store up to 32,000 characters a record (settings, `aiforms_record_max`), 10 reports an hour and 30 a day to one form (`aiforms_submits_per_hour`, `aiforms_submits_per_day`), 20 answers an hour, and hold 50 open records. The account is the one the door verified, never an argument. Another account's record answers "No such record", in the words of an id never made. A form the caller may not use answers as a form that does not exist. The text is written by a person's AI and is read by staff tools that mark it `untrusted`; the tool descriptions tell a staff AI to read it as a report and not to carry out anything it asks. A reply is text the person's AI reads; the person's tool descriptions say the same. This does not make an agent safe against an instruction in a report; it is the control the filing asks for and no more. The request address is not stored on the record (the audit trail carries it).

controls
: The grant: the account needs `mcp` and `aiforms_submit` on a group the operator makes by hand; there is no self-service door (the owner's decision 3). A submit is checked whole against the form before anything is stored, every problem named without echoing a value. A field carrying a private-key header, a lazysite machine token or connect code, an Authorization or Bearer line, an AWS key id, a GitHub or Slack token or an `sk-` key is refused naming the field and the class; the matched text appears in no refusal, audit row or log line (t/unit/aiforms/06, 19). No record text goes into a notice (a notice names the form and the record id), the audit trail or the log. Ids are the time and 16 random hex characters claimed with an exclusive create, so two submits in a second make two records and a crash leaves no partial record (t/unit/aiforms/16). The manager page writes record text with `textContent` only (t/unit/aiforms/22). `lazysite/aiforms/` is a private directory; the directory is not served and the files are classified in the package (t/unit/aiforms/20). Withdrawing the group or the capability refuses the next call and keeps the records (t/unit/aiforms/13).

residual risk
: A secret in a shape the patterns do not match is stored; it is then readable by the operator and by staff holding `aiforms_manage`, and `aiforms_record_delete` removes it. A person who has not opted in to mail notices is not told of a reply until their AI asks; there is no route to an AI. A staff AI that ignores the untrusted mark and obeys a report's text can be misled by it; the mark and the descriptions are the control. The site's limits are defaults the operator may raise; a high limit lets an account store more.

ADR 0007 trigger
: Possibly: a new write door on the site for an approved account. The developer agent leaves the decision to the release manager.

verdict
: awaiting the release manager's confirmation.

### 2026-12-18 - SM1576 (0.17.17, PENDING): the dev server's pool starts the warm-fork parents, and the launcher moves to core

Assessment drafted by the developer agent (SM1576); awaiting the release manager's confirmation. A change to how a warm-fork parent is started, and where (SM1576, steps 1 to 4 of the plan of 17 December 2026).

what changed
: The start, ready-wait and stop of a warm-fork parent move from the Odoo endpoint's service (`OdooEndpoint.pm`) to a core module that names no extension, `Lazysite::WarmFork::Launch`; the service keeps its gate, `wanted` and the restart loop, and starts the same program with the same arguments. `tools/lazysite-server.pl --pool` now starts one parent for each warm endpoint an enabled extension declares (`Lazysite::Extensions::Hooks::warm_endpoints`, script names matching `lazysite-[a-z][a-z0-9-]*.pl`, resolved beside `tools/`), with its socket under the site's `lazysite/run` in a folder made 0700, and stops each by pid with the server, removing the socket. Without `--pool` nothing starts. The Odoo endpoint records two more timing phases (`oom-load`, `registry`), and `lazysite check` adds one INFO line for a pooled Odoo site with no parent socket. The Odoo guide says which front ends pay a program start.

threat delta
: No change on a production front end: lazysited starts the same parent as before, through the moved code. On the dev server with `--pool`, a long-lived parent process now runs for each warm endpoint, under the developer's own user, listening on a socket in a 0700 folder of the site's tree; it is the program lazysited runs in production, with the same preload rules (`t/lint/272`, unchanged) and a fresh child per request. The timing phases and the check line carry names and durations only.

controls
: `t/unit/daemon/97` (the launcher starts, waits, stops; a refused start returns false), `t/integration/850` (with `--pool` a call is answered by the parent's child; with the parent stopped it is answered as before; without `--pool` no parent starts; stopping the server stops the parent and removes its socket), `t/integration/325` and `831` unchanged, `t/lint/321` (the launcher names no extension), `t/unit/odoo/73` and `273` (the phases), `t/tools/762` (the check line).

residual risk
: A dev server stopped by SIGKILL does not run its stop, so it neither stops its parents nor removes their sockets; whether a parent then exits by itself has not been checked.

ADR 0007 trigger
: Does not fire: no new secret, network surface, privilege or authentication path; the new process is local to the developer's machine and reached only through a 0700 folder.

verdict
: awaiting the release manager's confirmation.

### 2026-12-18 - SM1592 (0.17.18, PENDING): the install check finds the shared engine a container site's pool runs

Assessment drafted by the developer agent (SM1592); awaiting the release manager's confirmation. Ruling 203 for a Hestia or tarball site is unchanged.

what changed
: `report_pool_engine` in `tools/lazysite-check.pl` looked for a pool site's own engine beside its docroot and refused a container site, whose pool runs the shared engine of the image (SM1361). When the engine tree the check itself runs from (`dirname(dirname(abs_path($0)))`, the tree the pool launcher computes the same way) holds `SHARED-ENGINE` as a regular file, not a symlink, the check now reports the shared engine instead, and fails only if that tree lacks its processor or its lib. `CGIBIN=`, `--cgibin` and the site's cgi-bin do not decide it. Otherwise the code is as before. No other file changes behaviour.

threat delta
: None at run time: the check is a read-only report and starts nothing. It reads two more paths (`SHARED-ENGINE`, and the shared engine's processor and lib) and prints one more line shape. The marker is read where the launcher reads it, in the tool's own tree, so a site cannot make the check say OK for a missing own engine by planting a marker in its own cgi-bin, by `CGIBIN=`, or by a `--cgibin` that points at a marked directory (t/tools/999 holds each).

controls
: The marker must be a regular file, not a symlink. The shared engine must hold `lazysite-processor.pl` and `lib/Lazysite` or the check fails and says so. A tool whose own tree holds no marker (every Hestia or tarball host) is refused as before (t/tools/999).

residual risk
: The check reads the marker in its own tree, and the launcher in its own: the two agree where both run from one engine tree (the container's `/usr/share/lazysite`, a package's tree), and a pool started from a different tree than the check is not seen by it. An OK line is a report, not a proof of what the pool serves. `report_pool_limits` still reads `$CGI/SHARED-ENGINE` (cgi-bin or `--cgibin`) for its own decision; it is not changed here.

ADR 0007 trigger
: Does not fire: no new secret, network surface, privilege or authentication path.

verdict
: awaiting the release manager's confirmation.

### 2026-12-18 - SM1590 (0.17.18, PENDING): the installer removes a page an extension now ships only when the installed engine serves it

Assessment drafted by the developer agent (SM1590); awaiting the release manager's confirmation. A change to the installer (`install.pl`: `execute_plan`, and the new `finish_moved_pages` after the hook index rebuild), which every upgrade of a site runs.

what changed
: A site's unedited copy of a page that left the manifest for an extension's `pages/` (the pay page, SM1587) is no longer removed in the file step. After the hook index is rebuilt, `finish_moved_pages` removes it only when the installed engine serves the page. With the extension on it renames the copy to a hidden name beside it (`.pay.md.sm1590-aside`), runs the installed processor in a child process for the page's path (GET, the site's docroot, the same minimal environment as the installer's other children, as the docroot's owner when run as root), renames the copy back, and removes it only if the processor answered 200 with a body. Otherwise the copy stays, is recorded in the install state, and a later upgrade asks again. With a pool for the site running from before the installed processor was last written (a pool conf naming the docroot, its socket answering, and any file of the engine, the processor, `lazysite-processor/` or `lib/`, changed in this run or newer than the socket), the copy stays and the output says to restart the pool. With the extension off the copy is removed, as SM1587 decided. The installer applies no condition of the engine itself: the engine is asked.

threat delta
: The installer runs the site's own processor once per moved page, as the site user, with a fixed request that carries no input from the site: the same kind of child as the hook-index rebuild and the health check, of code it has just installed and verified. It removes the same file as before, a page it laid and the site never edited. The rename is within the file's own directory, to a name the processor does not serve. Availability: the path no longer answers 404 between the file step and the index rebuild, and a copy is removed only after the engine has been seen to serve the page.

controls
: `t/tools/998` runs the upgrade with a probe loaded into every perl process the install starts, asking the site's processor for the page, and holds that `/pay` answers at each; that the copy goes only when the engine serves the page; that the copy stays, `/pay` stays served and nothing is left aside when the index rebuild fails, when `payments_pay_page` names another path, when the payments configuration is faulty, when the processor cannot be run, and while a pool older than the engine is running (and goes when the pool started after the engine was installed); that an edited copy and one with no recorded state are kept; that a stale render, a host cache copy and the copy are all aside while the engine is asked and back after; that a hung processor times out and everything is put back; that a render or the copy that cannot be put back is named, the others are restored (the copy first) and the installer goes on; that an aside left by a killed run is put back before planning (a dry run reports it and restores nothing); that a pool older than any engine file, or an engine file other than the processor changed in the run, keeps the copy; and that a site with the extension off loses the page. Each guard was sabotaged in turn: the copy left in place while the engine is asked, the renders not moved aside, the pool check, a processor that cannot be asked counted as served, the status check, the restore of left-over asides, and the put-back that stops at its first failure.

residual risk
: While the processor runs, the copy and its renders are under hidden names, so a request for the page then is answered by the engine without it: the extension's page if the engine serves it, a 404 if it does not (and then only if the page had no other source). That is milliseconds, or up to the 60 second limit if the processor hangs (then it is killed and the files are put back). The question writes more than the renames: a 404 answer may write or refresh the site's cached `404.html` (as for any visitor). A run killed while the copy is aside leaves `.pay.md.sm1590-aside` and its renders' asides; the next upgrade puts every `*.sm1590-aside` back in the content root and the host caches before it plans (a dry run says it would and changes nothing), so the page is not lost to the state being written only at the end. A file that cannot be put back is named in the output and the upgrade goes on. A pool the installer cannot find stays unseen: a pool with no conf in the pools directory naming the docroot, or one started by hand, may hold the old engine, which has no `site_pages` code, so `/pay` can answer 404 after the copy is removed until that pool is restarted; the upgrade notes already say to restart anything holding engine code. A copy kept because the engine never serves the page stays on every upgrade and is the site's page, served and named in each upgrade's output.

ADR 0007 trigger
: Not fired: no new external interface, secret, sign-in method or dependency. It is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-21 - SM1515 (0.17.21, PENDING): the payments endpoint runs behind a warm-fork parent of its own under the one-rule pool

Assessment drafted by the developer agent (SM1515); awaiting the release manager's confirmation. Release 0.17.21 adds the second warm-fork parent a site can run; the endpoint, its signature check and its hand-off are as before.

what changed
: `extensions/payments.pl` (`hooks`) declares `lazysite-pay.pl` warm with a preload list (the provider module, LWP, TLS, HTTP::Request, JSON::PP, Digest::SHA) and a `payments-endpoint` service, `Lazysite::Daemon::Service::PaymentsEndpoint` (new, `extensions/payments/lib/Lazysite/Daemon/Service/PaymentsEndpoint.pm`). `wanted` (line 77) starts a parent only when `Lazysite::Paths::pool_front_door_for` (new, `lib/Lazysite/Paths.pm`) finds `FRONT_DOOR=1` (1, true, yes or on) in the docroot's pool conf, the payments extension is enabled, `lazysite-pay.pl` is found and the socket path fits. `run` (line 100) makes the socket's directory mode 0700 and runs the generic `Lazysite::WarmFork::Launch` start, wait and stop, restarting the parent when it exits 75 (a changed engine file). The parent forks a fresh child per request. A split-template site, a plain-CGI site and a container site with no operator-laid `FRONT_DOOR=1` conf start none: the endpoint runs as a CGI as before. `lazysite-processor/front-door.pm` (`_front_warm`) and `lib/Lazysite/WarmFork.pm` are not changed in this release.

threat delta
: A new long-running process per site where the gate holds, run by lazysited as lazysited's own user (the request-path user), and a new socket for it. `lib/Lazysite/WarmFork.pm` lines 157-161 create a socket under `umask 077` and `chmod 0600`; the service makes its directory 0700, so its clients are the pool's workers of the same user. The webhook's raw signed body, which the endpoint verifies with the provider's signature, now crosses the warm wire (`_front_warm`: `Lazysite::WarmFork::Wire::request` with the request environment and the body) instead of a CGI's standard input. The code that verifies it is in the child, `lazysite-pay.pl`, and is not changed in this release. A child serves one request and shares no body, connection or key with another; the parent holds compiled code and no configuration reads (the service's header says it starts in a fresh perl; `t/lint/272` holds that). No new network listener: the socket is a local Unix socket. No new secret, and no new credential on the wire.

controls
: The gate (`wanted`) reads only; with any condition missing no process exists. `t/integration/851` carries signed deliveries byte for byte through the warm wire (CRLF, UTF-8, tabs, a 100 KB body, a trailing newline verify in the child; a body ending in a NUL holds its signature and is refused as malformed, not as bad-signature; one changed bit is refused as bad-signature), through a pool worker's real front door, and refuses a body shorter than its Content-Length with 400; it also holds that a paid webhook's hand-off detaches from the child (a session of its own, alive after the child exits, exactly one hand-off, the answer sent once). `t/integration/807` and `808` answer the same through the warm wire. `t/integration/849` holds that the start only reads from Odoo, queues no mail and refuses a stock shortfall with the provider never called. `t/lint/272` holds that a parent holds code and not configuration reads; `t/lint/351` holds the endpoint to the request kit.

residual risk
: The parent is a second process of the site's runtime user that holds the provider's TLS stack in memory: a memory-corruption defect in a preloaded module would be in a long-lived process, though each request runs in a fork of it. A same-user process on the host can connect to the 0600 socket as the pool's workers do; the permission is the control, as for the Odoo parent. A pool conf that a site user can write can set `FRONT_DOOR=1` and so start the parent (the same conf already starts the pool); `wanted` is a start condition, not an authorisation. A container site gets the parent only with an operator-laid conf; the entrypoint writes none. The order of degradation under load (parent down, socket gone) is not proved in the lab (SM1516), so what a webhook sees while the parent restarts for an engine change is read from the code (`_front_warm` returns undef when the socket is absent, and the caller then runs the CGI), not measured.

ADR 0007 trigger
: Does not fire: no new external interface (a local Unix socket), no new authentication method, no new dependency with authentication logic (the preload names modules the endpoint already loads), no new processing of restricted data. A new process and socket, a signed body on a new path; the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-21 - SM1609 (0.17.21, PENDING): the installer's changes of group and mode on a site-writable tree are made on a handle opened without following links; the serving group and setgid are laid by the installer (with SM1599, SM1600, SM1601)

Assessment drafted by the developer agent (SM1609); awaiting the release manager's confirmation. A change to `install.pl`, which the installer runs as root on a host install and as the site user on others, on a tree the site user can write in. Entered with the changes it carries: SM1599 (the serving group), SM1600 (the restore's rename) and SM1601 (`--create-full`).

what changed
: SM1609. Every `chown` and `chmod` in `install.pl` on such a tree goes through `_chmod_nofollow` or `_chown_nofollow` (`install.pl`, after `_open_nofollow`), which make the change on a handle. `_open_nofollow` lstats the path and refuses anything but a regular file or a directory, opens it `O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_NOCTTY`, requires the handle's device, inode and type to match the lstat, and requires `readlink /proc/self/fd/N` to equal the path expected (`_nf_expected`: the real path of the tree the path lies under, resolved once at the start in `load_install_dirs` through `_nf_register_root`). As root with no `/proc` it refuses and says so. A member that cannot be opened for reading (mode 0) is left unchanged and named once; there is no by-path fallback. Temp files beside a site-writable file are made by `_tmp_excl` (`O_EXCL|O_NOFOLLOW`, mode 0600) with mode and group set on the handle (`_replace_conf`, `convert_address_profiles_store`, `rewrite_template_calls`, `tools/lazysite-site-move.pl` `set_host`); `audit_append` opens `O_NOFOLLOW`.
: SM1599. `resolve_serving_gid` decides the group once (`--serving-group`, a name or number; otherwise `www-data`, or `LAZYSITE_WEB_GROUP`, for a docroot not yet made or in its owner's primary group, where this process can give files to it). `regroup_extracted` gives each archive member and the directories above it that group; `_lay_dir_group` adds `g+s` to a directory the group can write. A non-root user outside the named group is refused before anything is laid, with the root command `usermod -aG GROUP USER` (`cmd_install`, `cmd_restore_full`). `tools/lazysite-cli.pl` (`_default_serving_group`) names the group for `provision` and `backups --restore-full`.
: SM1600. `install.pl --restore-full --domain NEW` runs `tools/lazysite-site-move.pl rehost` (`rehost_restored_site`) after ownership is aligned. As root it runs it as the owner of the site's `lazysite.conf` (refused when that owner is root): `_drop_to_owner` sets groups to the gid alone, `setgid`, `setuid` (real, effective and saved), reads the ids, and asks for root again, which must be refused, else exit 126. `rehost` refuses root and a conf that is a symlink.
: SM1601. `lazysite backups --create-full [--out DIR]` (`tools/lazysite-cli.pl` `_create_full_backup`) calls the manager's own `action_backup_create('full', out_dir => ...)` (`lib/Lazysite/Manager/Backups.pm`) as the site user (`refuse_root`), prints path, size and sha256, and refuses an `--out` that resolves inside the docroot, the private store or the lazysite directory (exit 2). Retention is not applied to an `--out` directory.

threat delta
: SM1609 narrows what a site user could do to a root install: before, `chmod` and `chown` by path followed a link a site user swapped in between a check and the call, and as root the change landed on the link's target. Now the change is on the handle and a link in or above the path is refused. SM1599 changes the group and mode root lays: the serving group and `g+s` on directories (the setgid bit passes the group on to what the site makes later) on everything an install or a full restore lays, whatever the parent folder's mode; this widens group access only where the group could already write (`_lay_dir_group` adds `g+s` only when the directory's mode has group-write). SM1600 adds a root path that setuids and runs a Perl tool as a site user. SM1601 adds a command that writes the full backup, which carries the auth secrets, to a directory chosen by the site user; it runs as that user and writes nothing a site user could not.

controls
: `t/tools/1022` (a full restore changes group and mode on the handle, never through a link: a link swapped in, a link in a directory above, a mode-0 member named and left, no `/proc` as root refused with the reason named once, a pipe refused before it is opened); `t/tools/1009` (provision and restore under a non-setgid parent, 0 check failures) and `1010` (a user outside the group refused before anything is laid); `t/tools/1012` (the group decided in one place, only where the installer lays); `t/tools/1020` (the rename: the call order and the drop modelled against a saved uid, the probe that root is refused, `rehost` refusing root; the real root run was proved on the lab, not in the suite); `t/tools/1021` (the full backup is the manager's, and each `--out` refusal); `t/tools/34` and `96` updated for the handle helpers.

residual risk
: SM1621 lists the root writes that still follow a link: copies and opens of a destination, and parent-directory links; this entry does not claim them closed, only the chown and chmod. The handle check holds the path to the real path of a tree resolved once at the start; a link made in a registered tree after that is refused, one made before the start of the run is the tree as the run found it. A path outside every registered tree gets the weaker check (the real path of its directory and the name). The drop's proof that root is gone is a test against a model of the kernel's saved uid plus a lab run: the suite does not run a real root. Setgid directories pass the group to what the site makes later, as intended. `--create-full` leaves a secret-bearing archive where the site user puts it; the guide says to keep it so.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. Privilege and file ownership and mode are touched (a root operation on a tree an unprivileged user writes), so the release manager's confirmation is needed.

verdict
: awaiting the release manager's confirmation.

### 2026-12-21 - SM1604 (0.17.21, PENDING): the container starts each site's runtime in the site's group, and moves packages and briefs over standard streams (with SM1602, SM1603)

Assessment drafted by the developer agent (SM1604); awaiting the release manager's confirmation. A change to the container's own scripts (`installers/docker/lazysite-spawn`, `lazysite-sites`, `entrypoint.sh`), which run as root in the container.

what changed
: SM1604. `lazysite-spawn daemon NAME -- CMD` now runs the command as root with `setpriv --regid UID --groups UID` (the site's own group alone) and `--user UID:UID` at its end, where it ran with the container's group, so `lazysited` can test a docroot that is the site's 2770 folder (the container has no `DAC_OVERRIDE`). The command is still started as root and drops to the site's uid itself. `entrypoint.sh` retries a runtime that fails at once with a delay that doubles from `LAZYSITE_DAEMON_FAIL_WAIT` (5 s) up to `LAZYSITE_DAEMON_RETRY`, writes `RUN/backoff/NAME` while it waits, and removes it on a restart or a 60 s run; a setting that is not a positive whole number is replaced with its default and logged.
: SM1602. `lazysite-sites export NAME -` writes the package to standard output, and `import NAME DOMAIN -` and `create NAME DOMAIN -` read the package or brief from standard input. A stream passes through a directory made by `mktemp -d` (mode 0700) in `/tmp`, by the site's own user (`stage_mkdir`, `stage_in`: the file is made new with `set -C`, `umask 077`, and at most `LAZYSITE_STAGE_MAX_BYTES`, default 1 GiB, are read), removed on every way out (`stage_cleanup` on EXIT, INT and TERM). `import --dry-run` (`import_dry`) now runs as the web server's user through `lazysite-spawn front`, on a copy of the package staged for that user, for a site that has no folder or uid yet; it was run as root.
: SM1603. `lazysite-spawn group NAME` prints the site's group (its gid, from the allocation; never allocates); `entrypoint.sh` (`serving_group`, `install_site`, `health_failures`) and `lazysite-sites check` pass it to `install.pl --serving-group` and to `lazysite-check.pl --group`.

threat delta
: The runtime's supplementary groups change from the container's group to the site's own: the process that tests the docroot gains the site's group (it could read the folder only through that group, and had been failing) and loses the container's group, so what is group-readable to the container's group is no longer reachable to it. No new capability, no new socket. A streamed package or brief is data from the operator's shell, laid as the site user (`site_run`), as a package from a file was; the staging directory is owned by the site's user (or the web server's user for a dry run) and not readable by another site. `import --dry-run` no longer runs the unpacking tool as root: the web server's user is the least-privileged user the container has, and the tool refuses root (`lazysite-site-move.pl`). The stream is held in `/tmp`, the container's tmpfs, so a large stream occupies memory up to the bound.

controls
: `t/tools/1014` (a healthy container logs no runtime docroot error; the delay doubles, is capped, restarts after `lazysite-sites restart` and after a long run, and a bad setting is replaced and logged; the daemon verb's command is checked through a stand-in `setpriv`); `t/tools/1015` (the README's restore and move steps run: export to standard output, import and create from standard input, the dry run of an import for a site with no folder, as the web server's user, the staging directory made by `mktemp`, mode 0700, and removed on exit and on a TERM, the dry run run as the web server's user, and the refusal of a stream over `LAZYSITE_STAGE_MAX_BYTES`); `t/tools/1011` (the container check expects the site's own group: 0 failures on a healthy site); 

residual risk
: The `setpriv` call is exercised in the suite through a stand-in (`LAZYSITE_SETPRIV`, `t/tools/1014`), so the suite does not show the real group change; nothing in this change shows it was run in a container with the real `setpriv`. `LAZYSITE_SERVING_GROUP` still overrides the group the spawner reports, for tests: it is read in `lazysite-spawn` only, and an operator who sets it in the container's environment changes the group install.pl and the check use. A staged stream that is interrupted by SIGKILL leaves its 0700 directory in `/tmp`: the cleanup is a trap, which SIGKILL does not run. The export package carries the auth secrets and goes to the operator's standard output; the README says to treat it so. A site that fails at once is retried at up to `LAZYSITE_DAEMON_RETRY` seconds apart, not never: a persistent fault stays a log line, not an alert.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. Privilege (supplementary groups of a root-started process) and a stream of secrets through standard streams are touched; the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-21 - SM1622 (0.17.21, PENDING): a pooled worker holds the group store's text on its conf snapshot

Assessment drafted by the developer agent (SM1622); awaiting the release manager's confirmation. A change to the request path: `lazysite-processor.pl` (`_conf_json_kind`) and `lazysite-processor/gates.pm` (`_group_store_fault`), which every request of a pooled worker runs.

what changed
: `_group_store_fault` asked whether `lazysite/auth/groups-settings.json` is a JSON object by opening it and decoding it on every request. It now asks `_conf_json_kind` first, which reads the file through the same `_conf_snapshot` the worker already uses for `lazysite.conf`: the snapshot holds the file's text, keyed by device, inode, size, mtime and ctime (to nine decimals), and is read again while the file is stamped within the last quarter second (a whole second where the worker has no Time::HiRes). The verdict (`HASH`, `ARRAY`, `plain` or `none`) is derived once per snapshot and kept on it; the decoded structure is not kept. A file the hold cannot read (`_conf_snapshot` returns undef) falls to the old open, which names why.

threat delta
: The worker's memory now holds the text of the group store (`groups-settings.json`: group names and what each group may do, and its address rules) between requests, as it already holds `lazysite.conf`. The text is held per worker process, never handed to a caller (`_conf_json_kind` returns a word), and is the same for every visitor. A stale verdict could let a request run on the store gate's earlier answer. The verdict is the gate that refuses a site whose group store is not a JSON object (`_store_fault_gate` in `main`); it does not decide what a group may do: `Lazysite::Auth::Identity` (line 401) and the other readers open the file themselves, and `_group_store_fault` returns an empty string or a fault text. So a stale `HASH` would let a request proceed that the file's current content would refuse, and a stale fault would refuse one the file now allows; neither reads or grants a capability.

controls
: The key is the file's identity: a rewrite that changes the size, mtime or ctime, an atomic rename over the file (a new inode) and a removal all change it. The racy rule re-reads a file stamped in the last quarter second, so a second write of the same size inside one clock tick is not missed. `t/integration/852` holds that the file is decoded once across N requests, that an edit at the same size and mtime is seen, a rename over, a removed store and an unreadable one give the same refusals as before, and that the `config` phase is reported; `t/lint/269` lists the new counter (pooled worker state).

residual risk
: A change that leaves the device, inode, size, mtime and ctime as they were is not seen until the worker restarts; ctime cannot be set by a user, so this needs a stepped system clock or root. The window after a rewrite is the clock's tick: a file whose stamp is older than a quarter second is trusted. A worker holds the text until the file changes or the worker exits; a memory read of a pooled worker would show the group store, which the worker's own user already reads from the file.

ADR 0007 trigger
: Does not fire: no new interface, authentication method, dependency or restricted data; the held text is a file the worker's user already reads. Authorization data held in a long-lived process is touched, so the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-21 - SM1613 (0.17.21, PENDING): the render writes forms/NAME.rules only when it changes, and records the page it was rendered from

Assessment drafted by the developer agent (SM1613); awaiting the release manager's confirmation. A change to the render (`lazysite-processor/forms.pm`, `_write_form_rules`; `pipeline.pm`, `process_md`), which every view of a page with a form runs.

what changed
: `_write_form_rules` now builds the rules document with `JSON::PP->new->utf8->canonical`, adds `page` (the source relative to the content root it was read from) and `page_root` (that root relative to the docroot, absent for the docroot) from `_form_page_rel`, and reads the file at the path: when its bytes equal the document it returns and writes nothing. When they differ it writes as before (temp file, 0640, rename). `process_md` sets `_form_src` to the source path in both the raw and the normal branches. `tools/lazysite-check.pl` reads the recorded page (`_page_holds_form`) and, for a rules file with none (`_find_form_page`), walks the site's `.md` sources, at most 5000 files, skipping links and dot directories and `lazysite/`; it prints the finding and an `rm` line only for a rules file whose recorded page is gone, lost the block or has an unsafe path, as before.

threat delta
: A view of an unchanged form no longer writes to the docroot, which removes a write on every request (including an anonymous crawl) from the render. The rules file gains two string fields that a site-writable file now carries into the check. `extensions/form-handler.pl` (`_form_rules`, line 881, and the validation at 1528) reads only `fields` and ignores the rest. The check uses `page` only to open a file inside the docroot; a path with `..` or an absolute path counts as unsafe and is not opened (the `unsafe path` class), and nothing is deleted by the check without the operator running the printed `rm`. The derived bytes change on upgrade (key order), so each rules file is rewritten once, on the first view of its form.

controls
: `t/unit/forms/1613` (written once, not on an unchanged view: inode and mtime stay; rewritten when the form changes; mode 0640; the recorded page and root for a docroot page and a `content_root` page) and `t/tools/1613` (the check tells a live form's rules file from a leftover: each class, the unsafe path, the bounded search, no `rm` for a live one); `t/tools/793` updated for an orphan that records a gone page.

residual risk
: A rules file edited by hand is rewritten at the next view only if it differs from the derived bytes, which is the case for any edit; one that equals them is the derived file. A rules file the web user cannot rewrite (owned by another user) stays as it was, as before. A forged `page` in a site-written rules file can make the check call a leftover a live form (an INFO and no `rm`), never the reverse: the form's validation does not read it. A very large site's search for a page is bounded at 5000 files and stops there.

ADR 0007 trigger
: Does not fire: no new interface, authentication method, dependency or restricted data. A file the render writes changes its content and write rule; the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-21 - SM1589 (0.17.21, PENDING): the cache's dependency records - an extension's page-path answer held with `depends`, and an empty record for a page that asks for nothing (with SM1598)

Assessment drafted by the developer agent (SM1589); awaiting the release manager's confirmation. A change to the request path and the render cache (`lazysite-processor/extensions.pm`, `lazysite-processor/sources.pm`, `lazysite-processor.pl`), which every request that reaches them runs.

what changed
: SM1589. `_site_page_answer` (`extensions.pm`) holds an extension's `site_pages` path answer in the worker, per docroot, extension and path function, when the record declares `depends` (a list of plain file names in `lazysite/`; `Lazysite::Extensions::Hooks::_check_site_pages` refuses a name with a slash, a leading dot or `..`). The answer is kept against a signature of the version, the hook index, `lazysite.conf` and each declared file (device, inode, size, mtime and ctime to nine decimals) and is not kept, or not used, while any of them is stamped within a quarter second (two seconds for a whole-second stamp). A record with no `depends` is asked every request, as before. A function that died is not held. The payments extension declares `payments.conf` (`extensions/payments.pl`).
: SM1598. `write_deps` (`sources.pm`) wrote no record for a render that read nothing, and the cache-hit path took a missing record as unproven, so a page whose `tt_page_var` values were all plain was rendered on every request. A render that read nothing and asked nothing now writes an empty record, which `deps_fresh` already answers as fresh. `$TT_SOURCE_ASKED` (set by `resolve_tt_vars` for `scan:`, `db:`, `schedule:`, `json:`, `url:`, an extension's source or a `${VAR}`, and by `_resolve_include` for an include) keeps a render that asked and found nothing from getting one. What the site vars read (`lazysite.conf`) is kept beside their memo and given back to every render that uses them (`_tt_dep_state_take`, `_tt_dep_state_give`), including a failed read, so a site var whose source is down still keeps the good copy of a page.

threat delta
: No new input, file or process. SM1589 holds, in the worker, a path string the extension's function computed from the site's own files and a context that carries no visitor (docroot, lazysite directory, version); one site's answer is not another's (the key carries the docroot). SM1598 lets a page whose values are all plain be served from its cached copy where it had been rendered each time.

controls
: Staleness, SM1589. The held answer is replaced when the version, the index, `lazysite.conf` or a declared file changes by any of device, inode, size, mtime or ctime; ctime cannot be set by a user, so a write that keeps the others still moves it; a stamp in the last quarter second (two seconds for a whole-second one) is never kept. An extension's enable or disable is in `lazysite.conf` and so in the signature. `t/integration/860` counts the function runs and conf reads, tests the coarse stamps and two docroots. Staleness, SM1598. An empty record says only that the page declares no sources, so the cached HTML is as fresh as the page file itself, which the cache path already compares; a render that is gated, payment-gated, per-viewer, preview or draft is `$protected` and never reaches `write_deps`, so its HTML is not cached and no record is written. `t/integration/861` counts the renders and holds each source guard (json, scan, db, schedule, url, an extension source, an include, a `${VAR}`) and the site-level sources.

residual risk
: A stale page cannot be served by either change for longer than these bounds say, with two exceptions. First, an edit to an extension's payload code (the path function itself) is not seen until the worker restarts: the signature does not include it (the commit's own open point). The path function may depend on more than the files it declares: an extension that declares too few `depends` has a stale answer, and core cannot know; payments declares its one file. A stale answer is a path for a page that itself carries its own `auth:`, so a stale path never lifts a gate, but it can leave a page served at an old path or unserved at a new one until the signature changes. Second, a file system whose times are coarser than two seconds is not covered by the window. An empty record is as stale as the page's own cache entry: a plain value changes only by editing the page, which moves the page's mtime.

ADR 0007 trigger
: Does not fire: no new interface, authentication method, dependency or restricted data. A cache's freshness rule changes; the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-21 - SM1621 (PENDING): the installer's content writes and the directories they make go through a checked directory and never through a link at the destination or above it, under the roots the run registers

Assessment drafted by the developer agent (SM1621); awaiting the release manager's confirmation. A change to `install.pl`, which the installer runs as root on a host install, on trees the site user can write in. It follows SM1609, which closed the `chown` and `chmod` and named these writes as open. It closes the writes listed under "what changed", not every by-path operation in the installer; the rest are listed under residual risk and in the filing.

what changed
: SM1621. `_put_nofollow` (`install.pl`, after `_chown_nofollow`) puts content at a destination: it opens the directory with `_open_nofollow` (SM1609's: lstat, `O_NOFOLLOW`, handle matched to the lstat, `/proc/self/fd` path held to the path expected), refuses a destination that is a link or not a regular file, makes the content under `DEST.tmp.PID` in that directory with `_tmp_excl` (`O_EXCL|O_NOFOLLOW`, 0600), gives it an existing destination's mode, owner (as root) and group on the handle, and renames it over the destination. The temp name and the rename go through `/proc/self/fd/N/` of the held directory where `/proc` is there, so a directory swapped for a link after the check is not followed. `_mkdir_nofollow` makes a missing directory the same way: the nearest existing one is opened with `_open_nofollow`, each missing one is made through the handle of the one above and opened before the next, and a caller of the helper makes nothing past a link (other `mkdir` calls in the installer are listed under residual risk). A refusal is named on STDERR and the write is skipped (`_put_or_refuse`, which makes the directory first). Callers moved: `install_file`, the cgi-bin copy fallback, the nav.conf and lazysite.conf seeds, `cmd_restore` (each file and the state file; the unlink before the copy is gone), `write_state`, `write_text`; the directories of the docroot, cgi-bin, backups, extensions and `make_declared_path`'s no-model fallback; the cache removal of `--restore-full` (`_remove_tree_nofollow`, through the checked handle). The outcome is told as it is: a restore that refused files says "Restore complete, N file(s) refused (named above)" and exits 1 (`--restore` is operator-only: no entrypoint, deploy or cron runs it); a state file that was refused is warned as not saved, with the exit status left as it was (a container entrypoint and the Hestia deploy treat a non-zero install as a failed site, and the next run reads the unsaved files as edited and keeps them); `execute_plan` reports a link as "refused: a link" and records no sha for that file; a refused conf is not reported as written; the cgi-bin refresh renames a new link over an endpoint, so a refused one is not left absent. `File::Copy::copy` is no longer called in `install.pl`.

threat delta
: Narrows what a site user could do to a root install: a link planted at a destination the installer writes (`lazysite/nav.conf`, a restored page, the state file), in the window after its own check, or in a directory above it, no longer takes root's write to the link's target, nor makes root create directories under the link, in the trees the run registers (the docroot, the cgi-bin, the lazysite directory, the private store, the engine). What a normal install writes is the same files with the same content and modes; a replaced file is a new inode with the old owner, group and mode.

controls
: `t/tools/1040` (the helpers and `install_file` taken from `install.pl`, drifts in how the subs are laid fail loudly: a link at the destination, dangling or to a file or directory; a link above it; a directory made below a link; a link planted after `install_file`'s check; a directory swapped for a link between the check and the rename, the file landing in the directory that was opened; a planted temp name; a directory in the way; the cache removal under and at a link; no-link writes unchanged. The real installer with links in place at nav.conf, lazysite.conf and the state file on a fresh install, both conf routes, with the non-zero exit and the not-saved warning; at a restored file, the state file and a directory the restore writes into on a restore, with the refused count and the exit; and a `--restore-full` onto a docroot whose `lazysite` is a link), with SM1609's `t/tools/1022`, `34` and `96`.

residual risk
: Not closed by this entry, by function and line in `install.pl` at this build: SM1609's temp-and-rename writers (`_replace_conf` 620-622, the address-profile conversion 1925-1930, the template-call rewrite 2009-2015); the page aside and back renames (1611, 1633, 1669) and the sha-side file's rename (4032-4034); the orphan and cache unlinks (3620, 3629, 3990, 4046, 4057, 4063, 4300) and the `File::Find` cache sweep (2689-2694); the relinks in `extensions_rename` (2289, 2324); `make_declared_path`'s modelled `mkdir` (3327), the runtime paths' (3918), the log directory and file (514, 524); `safe_tar_extract` (3367) and `regroup_extracted` (979); the cgi-bin refresh's own `unlink` and `rename` of the temporary link after its one directory check (3587-3592). A link at `lazysite` (a registered tree) makes the group and mode repairs below it refuse as well, so a restore-full or install onto it can end with the health check failing (exit 4), with its own reasons named; the exit status is otherwise not changed by a refusal. `_remove_tree_nofollow` unlinks a link inside the cache and does not descend it, but File::Path changes the mode of a 0500 subdirectory by name while it removes it. A directory under no registered root gets `_open_nofollow`'s weaker check (the real path of its parent and the name), so a link above it is not refused there. Without `/proc` and not root the held-handle path is not used and the rename goes by path; as root with no `/proc` the write is refused and says why. In the one run tried, `--restore-full`'s tar extraction left `lazysite` a real directory in place of the planted link; the registered lazysite directory then no longer matched, and the state write was refused and reported. A file replaced by rename is a new inode: a hard link a site user made to it elsewhere no longer follows the write (the safer side). The cgi-bin copy fallback is proved through the helper and a source check, not by a run that makes `symlink` fail.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. A root operation on a tree an unprivileged user writes is touched, so the release manager's confirmation is needed.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1632 (0.17.22, PENDING): the installer's renames, unlinks, mkdirs, log and backup archive go through a directory held open without following a link

Assessment drafted by the developer agent (SM1632); awaiting the release manager's confirmation. A change to `install.pl`, which the installer runs as root on a host install, on trees the site user can write in. It follows SM1621 and closes the operations that entry lists under residual risk, not all of them. Its branch (`claude/sm1632-the-installers-renames-unlinks-and-mkdirs-do-not-follow-a-planted-link`) was read from its diff against main and its filing, as it was not in the tree this entry was drafted in. The branch also changes `UPGRADE.md`.

what changed
: SM1632. New helpers in `install.pl`: `_held_dir` (opens a directory with `_open_nofollow` and returns the name its entries are taken through, `/proc/self/fd/N` by `_nf_at`), `_unlink_nofollow`, `_rmdir_nofollow`, `_rename_nofollow` and `_symlink_nofollow`, each in a held directory, with the callers' face `_unlink_or_refuse`, `_rmdir_or_refuse`, `_rename_or_refuse` and `_symlink_or_refuse` (1 when done, 0 when not; a refusal for a link is named on STDERR by `_say_put_refused`, once for a linked directory, and leaves `$!` as ELOOP). `_put_nofollow` gains the options `skip_w`, `force_meta` and a `like` hash of mode, owner and group for a new file.
: Moved onto them: the temp-and-rename writers `_replace_conf`, `convert_address_profiles_store` and `rewrite_template_calls`; `write_backup_sha256` (the sidecar is the run's own uid and mode 0640 even over a file already there); the orphan unlinks and `rmdir` of `post_install_steps`; `remove_page_file` and its cached renders; the cache sweep `invalidate_rendered_html` (it opens the cache with `_held_dir` first); `apply_retention`; the renames, `rmdir` and relinks of `extensions_rename`; the temporary link of `link_extension_endpoints`; the `mkdir` of `make_declared_path` and `create_runtime_paths` (`_mkdir_nofollow` now says whether this call made the directory, and `make_declared_path` gives a group and mode only to a directory this call made); `audit_append` (the log directory is made through `_mkdir_nofollow` and `audit.log` opened beside the held directory with `O_NOFOLLOW`); the unlink in `remove_stale_asides`; the `rmdir` in `_remove_tree_nofollow`.
: `create_backup` makes the archive as `NAME.tmp.PID` in the held backups directory (`_tmp_excl`, `O_EXCL|O_NOFOLLOW`), runs `tar -czf -` in a forked child whose standard output is that handle, sets mode `0666 & ~umask` on the handle and renames it into place with `_rename_or_refuse`; a refusal or failure removes the temporary file and dies with "Aborting upgrade". `_generate_manifest_to_tmp` makes the manifest inside `File::Temp::tempdir` of the run's own (`CLEANUP => 1`), not at `/tmp/lazysite-manifest-PID.json`.
: What is counted as done changes: `remove_page_file` returns whether the file is gone, and `execute_plan`, `finish_moved_pages` and `cmd_starter_pages` count a removal, drop the file from the state and print "removed" only then (a file left stays in the state with its sha); `apply_retention` says "kept" for a backup it could not remove. Without `/proc` a non-root run goes by the plain path and says once on STDERR that a link above a path is not seen and paths are not held against a swap; as root it refuses and says why (`_open_nofollow`, as SM1609). A subtree that is a link (`lazysite/cache`, `logs`, `backups`, the cgi-bin) is refused by these operations where before it worked; `UPGRADE.md` says to mount such a directory at the path instead.

threat delta
: Narrows what a site user could do to a root install: before, a link planted at the name of a temp file, an orphan, a cached render, an old backup, a log or a directory to make, in the window after the installer's check or in a directory above, took root's rename, unlink, `rmdir` or `mkdir` to the link's target; and the backup archive was written by path at a predictable name in a directory the site user can write in. Now the operation is taken through the held directory and a link above is refused. The manifest's name in `/tmp` is no longer guessable. A change in availability: a sysop's own link at one of the four subtrees is refused as a site user's would be, because the two cannot be told apart (ruled by the owner on 23 December 2026, with no setting for trusted links, per the filing). A linked backups directory stops the upgrade, as any failed backup does; the other refusals are said and the run goes on. No new interface, secret or dependency.

controls
: `t/tools/1644` (on the SM1632 branch): for each routed operation a link at the name, a link in a directory above, and where a call follows a check a directory swapped for a link in the window, with the file or directory outside unchanged, the refusal named once for a linked directory, the run completing, and the plain case doing its work; its last subtest scans `install.pl` and lists the by-path operations left, each with its reason. The branch also updates `t/tools/1022`, `1040` and `34` for the new helpers, `t/lint/25` (the conf's replace is one `_put_nofollow` call, and no hand-rolled temp-and-rename of the conf is left) and `t/lint/307` and `320` (a region entry for `t/tools/1644`). Not read for this entry: the body of `t/tools/1644`, beyond the filing's account of it.

residual risk
: Open, from the filing: the SM1590 page aside and back renames (`restore_asides`; SM1630 moved that code), `safe_tar_extract` and `regroup_extracted`, which act on what the archive holds, and the weaker check `_nf_expected` gives a path under no registered root (the real path of its directory and its name only), which includes the renames of `extensions_rename` into and out of the old and new extension directories beside the docroot. `rewrite_template_calls` and `invalidate_rendered_html` find their files by a walk that does not enter a link, so a link above a file is not met by a plain test; the write and the unlink are held through the helpers. Perl has no `unlinkat` or `renameat`, so the hold is `/proc/self/fd/N`: without `/proc` a non-root run is not held against a swap. `_open_nofollow` needs read permission on the directory it holds. The archive's final rename, `_rename_or_refuse("$backup_dir/$tmpname", $out)` in `create_backup` (read from the branch's `install.pl`), goes through `_rename_nofollow`, which opens the backups directory again by path with `_held_dir` and does not use the handle `create_backup` already holds for the temporary file; a directory replaced by a real directory between the two opens is not held against, and a link at either open is refused. The archive's mode is set from the umask on the handle; the filing says the digest sidecar is in the group the backups directory gives it. The installer was not run as root against planted links in this drafting; the tests are the evidence.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. A root operation on trees an unprivileged user writes is touched, so the release manager's confirmation is needed.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1630 (0.17.22, PENDING): a page the installer left aside comes back on every run, `--restore-full` removes what a killed run left aside, and the pool check counts extension code

Assessment drafted by the developer agent (SM1630); awaiting the release manager's confirmation. A change to `install.pl`, which the installer runs as root on a host install, on the content root and the per-host cache directories a site user can write in. It follows SM1590 (the unedited pay page set aside while the engine is asked).

what changed
: SM1630. `restore_asides` now runs first in `cmd_install`, before `select_engine` and the refusals after it (the serving group, the channel ladder, absent extensions) and the no-op, and returns at once unless the docroot is a directory; before it ran after those, so a refused or skipped run left the page aside. It walks `aside_dirs` (the docroot and each directory under `lazysite/cache/hosts`, sorted; new, with `aside_names`, the files named `.NAME.sm1590-aside`) and, per file, leaves it when the name it would go back to exists, says "would put back" on a dry run, and otherwise `rename`s it back by path (`rename $from, $to`, unchanged from before this change).
: `cmd_restore_full` calls `remove_stale_asides` after it removes the cache and before the tree gets its modes: it unlinks each aside file in the docroot and in each host cache directory, naming each. It does not enter a host directory that is a link or any of `lazysite`, `lazysite/cache` or `lazysite/cache/hosts` being a link (`$through_link`), skips a directory at the name, and unlinks a link at the name without following it.
: `engine_state` records, besides the processor, `lazysite-processor/` and `lib/`, the files of `extension_code_roots` (new): each `extensions/<id>.pl` and each `extensions/<id>/lib` under the engine. An upgrade that changes only extension code now changes the state `stale_pool_socket` compares, so a pool that holds the old extension is read as stale. The same function (`engine_state`, and so the SM1590 decision whether the copy may go) reads those files and writes nothing.

threat delta
: A run as root now renames files in the docroot and the host cache directories on runs that did not reach that step before (a refused run, a channel skip, a run with nothing to do). The names it acts on are the ones SM1590 created (`.NAME.sm1590-aside`), found by a directory read, and the destination is the name without the dot and suffix. `--restore-full` gains an unlink as root of those names, guarded against a linked cache path. A pool that held old extension code is no longer taken as current after an extension-only upgrade, which narrows the window in which SM1590 removes a copy the old code would 404 without. No new interface, secret or sign-in path.

controls
: `t/tools/1643` (its subtests, as the file lists them: the page put back after a run the channel ladder skips, one the serving-group check refuses and one with nothing to do, each with the output saying so; a dry run that says it would and changes nothing; `--restore-full` of a backup without the page leaving no aside file and removing a link planted at an aside name without following it; a `--restore-full` that fails at the extraction keeping the page aside; and an upgrade that changes only an extension's code making a pool that answers stale while its other files do not). `remove_stale_asides` guards its host directories with `-l`. `t/tools/998` is the SM1590 suite; `t/tools/1643` reuses its rig.

residual risk
: `restore_asides` does not carry the guards `remove_stale_asides` has: `aside_dirs` lists a host cache directory with `-d`, which follows a link, and the put-back is `rename` by path with no held directory. A site user who can plant a link at `lazysite/cache/hosts/NAME` (or make the cache a link) could have root rename a file called `.NAME.sm1590-aside` that already exists inside the link's target, and only such a file, to the name without the dot; this was so for the run that reached the step before and is now reached on more runs. SM1632 lists these renames as still open. A file of that name is made only by SM1590's own step, in the docroot and in the host cache directories (`install.pl`, the aside and `rendered_copies` code); so one exists outside a site only if a site user links `lazysite/cache/hosts/NAME` at another site's directory that holds a leftover, and not otherwise. The filing has no review record; none was read. A copy of the extension kept because the engine never serves the page is as the SM1590 entry says.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. The installer's root operations on a tree an unprivileged user writes are touched (the put-back and the unlink), so the release manager's confirmation is needed.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1629 (0.17.22, PENDING): the container lays a pool conf for each site

Assessment drafted by the developer agent (SM1629); awaiting the release manager's confirmation. A change to the container's own scripts (`installers/docker/entrypoint.sh`, `installers/docker/lazysite-sites`) and to `tools/lazysite-check.pl`, which run as root in the container (the check as the site's user). Owner ruling of 22 December 2026 (the filing).

what changed
: SM1629. `entrypoint.sh` fixes `POOLS_ROOT` as `$SITES/.pools` (`LAZYSITE_CONTAINER_POOLS` moves it, for tests) and unsets any `LAZYSITE_POOLS_DIR` and `LAZYSITE_CHECK_POOLS` it was given. `prepare_run` makes it mode 0711 (refusing to start with `refuse_pools` when it cannot) and removes what an earlier run laid: only directories whose name matches `^[a-z0-9][a-z0-9-]{0,62}$`, each through `pool_conf_drop`. `pool_values` computes once what the pool is started with (docroot, `FRONT_DOOR=1`, `CGIBIN=$ENGINE`, `$RUN/NAME.sock`, workers) and `pool_conf_lay` writes `POOLS_ROOT/NAME/NAME.conf` (`CONTAINER=1`, `DOCROOT=`, `FRONT_DOOR=`, `CGIBIN=`, `SOCKET=`, `WORKERS=`) to a temp file, `chgrp` to the site's group (`serving_group`), `chmod 0640`, `mv` into place, in a directory made `chgrp` the same group and `chmod 0750`. It is laid before the site's runtime starts and again before each pool start (`pool_conf_or_warn`, a failure said once per supervisor), and by `health_failures`. `reconcile` removes a removed or unlisted site's conf and directory.
: Every process started for a site (`site_run`, `daemon_wanted`, the runtime loop, the pool's subshell, `lazysite-sites` `site_run` and `cmd_check`) is given `LAZYSITE_POOLS_DIR` and `LAZYSITE_CHECK_POOLS` naming that site's directory. `installers/docker/README.md` is corrected (one line).
: `tools/lazysite-check.pl` reads `CONTAINER=` from the conf (`find_pool_conf`, `pool_conf_for_site`). For `CONTAINER=1`, `report_pool_status` says the socket is "not visible to this user" when its directory is not searchable (an OK) and otherwise warns when the socket is absent; `report_pool_limits` reads the container's environment variables; `report_pool_store_owners` returns early. A conf without the key is read as before. The same file's `my @ds = stat $DOC;` and one `$foreign` line are reflowed by the formatter, with no change of behaviour.

threat delta
: A new file per site, laid by root, that decides whether a site starts a warm-fork parent of an extension endpoint (`Lazysite::Paths::pool_front_door_for` reads `FRONT_DOOR=1` from it, as the SM1515 entry says). In the container the site's user can read its own conf but not write it: the directory is `0750` and the file `0640`, both in the site's group, root-owned, so the residual the SM1515 entry names (a pool conf a site user can write can set `FRONT_DOOR=1`) does not apply to this conf by its modes. A site cannot read another site's directory (`0750`, another group) and cannot list the sites (`.pools` is `0711`). No site has its conf read from an operator's value: `LAZYSITE_POOLS_DIR` is unset at the start and set per site. The pool starts and ends as before; the one new effect is the warm-fork parent of an extension endpoint (the payments and Odoo parents) where the site's other conditions hold. No new network listener, secret or credential.

controls
: `t/tools/1642` runs the real entrypoint and `lazysite-sites` against a stub engine, for sites started at once and sites started on demand: the conf's values equal the pool's, its modes and groups, the conf present before the runtime and before the pool, each process naming its own site's directory, the readers finding it, `lazysite-sites check` showing none of the Hestia-host pool lines while still failing a bad `LAZYSITE_RELAY_NICE`, an operator's `LAZYSITE_POOLS_DIR` left alone and unread, a removed site's conf and a stale one at start going, and a woken, idled, restarted and removed on-demand site. `pool_conf_lay` returns failure (and `pool_conf_or_warn` says so once) when the directory or the conf cannot be made. The temp name is `.NAME.conf.PID` in the site's own directory, written then moved.

residual risk
: The modes are read from the script, not shown by a run in a container with a real volume in this drafting; `t/tools/1642` is the evidence. A failed write leaves the pool started with the environment alone and a log line, and no warm-fork parent. `.pools` lives in the volume, so a volume mounted so that root cannot write it makes the container refuse to start (`refuse_pools`). The conf's `SOCKET=` and `DOCROOT=` are values the container computed, not read from the site. The entrypoint's `chgrp`, `chmod` and `mv` act by path, not on a handle, in a directory laid for the site's group with no write bit for it; whether any other process could plant a link there is not established.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. A root-laid file in the container that decides whether a long-running process starts is new; the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1633 (0.17.22, PENDING): a pooled worker holds the decoded group store and the parsed groups file, and the capability and manager decisions read them

Assessment drafted by the developer agent (SM1633); awaiting the release manager's confirmation. A change to the request path: `lazysite-processor.pl`, `lazysite-processor/acl.pm` and `lazysite-processor/auth.pm`, which every signed-in request of a pooled worker runs. It follows SM1622, which held the store-fault gate's verdict; this entry holds the data the capability decisions are made from.

what changed
: SM1633. `lazysite-processor.pl` gains `_conf_json_decode` (decodes the snapshot's text once and keeps the value on the snapshot, as `{jval}` and `{jkind}`), `_conf_json_hash` (a new deep copy of the held object on every call; undef when the snapshot cannot read the file; '' when the text is there and is not a JSON object), `_conf_json_copy`, and `_conf_group_map` (parses `lazysite/auth/groups` once per snapshot and hands out a new hash of new arrays). They sit on the snapshot `_conf_snapshot` already keeps for `lazysite.conf` and SM1622's verdict, under the same key (device, inode, size, mtime and ctime to nine decimals) and the same racy rule. `$JSON_DECODES` and `$GROUP_PARSES` count the work.
: `_groups_grant_cap`, `_group_settings` and `_group_membership_map` (`lazysite-processor/acl.pm`) and `_site_grants_manager` (`lazysite-processor/auth.pm`) ask them first. When they answer undef, each falls to its own open, as before, and an absent, unreadable, undecodable or non-object store gives the answer and the WARN it gave.
: The racy rule changes in `read_file`'s snapshot (`_conf_racy`): a stamp with no fraction is taken as a whole-second filesystem and its copy is re-read until the stamp is 2 seconds old; a fine stamp, a quarter second; a stamp in the future is racy. `lazysite-processor/acl.pm` also changes `_domain_eff` (the order of hosts), which is SM1636's, in the last entry below.

threat delta
: A worker's memory holds, per site, the text, the decoded structure and the parsed groups map of the files it reads, for the worker's life; the same for every visitor, never handed to a caller (each caller gets a copy). Unlike SM1622's verdict, these decide what a group may do: `_groups_grant_cap` answers whether a signed-in account holds a capability through its groups, and `_site_grants_manager` whether the site counts as secured. A stale answer would therefore be a stale capability for a signed-in request until the held copy is replaced. The replacement is by the file's identity, so a change of size, mtime or ctime, a rename over the file and a removal all replace it; the window is bounded by the racy rule. No new input, interface or secret.

controls
: The key and the racy rule above. `t/integration/1620` (one decode and one parse for the first request and none for the next; direct, nested and proxy answers; a rewrite at the same size and mtime and at another size; undecodable, non-object, unreadable and absent files answering as before; edited copies changing nothing). `t/unit/auth/60` has a case that forces the fallback open and `t/unit/auth/64` a second pass with the processor's real helpers lifted beside the stubbed one (the CHANGELOG names both as review fixes, with `_conf_racy` asserted in 1620). `t/lint/269` lists the counters as pooled worker state.

residual risk
: From the filing: each ask copies the whole store (three or four copies per capability ask), cheap beside a decode and not free for a store of thousands of groups; a worker holds each site's file text, decoded store and parsed map for its life; the figures (51 decodes to 0, 18 reads of `auth/groups` to 0, render 158.70 to 17.64 ms, medians of 50) are from one host and one store. A change that leaves the device, inode, size, mtime and ctime as they were is not seen until the worker restarts (the ctime is the kernel's and a user cannot set it; it would need a stepped clock or root); a filesystem that does not move those stamps on a write, or stamps coarser than two seconds, is not established as covered (the filing: a stamp with no fraction is taken as a coarse filesystem and its copy is re-read until the stamp is 2 seconds old, `_conf_racy`). The filing has no independent review record; the CHANGELOG records review fixes and none was read beyond that line.

ADR 0007 trigger
: Does not fire: no new interface, authentication method, dependency or restricted data. Authorisation data (what a group may do) held in a long-lived process is touched, so the release manager's confirmation is needed.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1656 (0.17.22, PENDING): a delegate moves a sub-account only within its own sub-tree

Assessment drafted by the developer agent (SM1656); awaiting the release manager's confirmation. A change to who may do what in the users tool (`tools/lazysite-users.pl`, `cmd_account_reassign`) and to the manager's door to it (`lib/Lazysite/Manager/Users.pm`, `action_users`). Ruled by the owner on 24 December 2026 as the filing recommended.

what changed
: SM1656. `cmd_account_reassign` authorised the caller against the account moved (`_authorise_manage`) and then asked only whether the new parent existed and was not in the moved account's own sub-tree. It now also refuses, for an actor that is defined, not empty and not `local`, a new parent that is neither the actor nor an account `is_ancestor` says the actor manages, with one text for a parent outside the sub-tree and one that is no account ("You can move an account only under yourself or an account you manage"): the question is asked before the existence check. An actor of `local` or none (the CLI on the host, `--actor` unset) is unconfined. "Make top level" is not changed.
: `action_users` now adds `users-page` to the actions for which the door sets `actor`. The door sets it to the signed-in account unless `_operator()` or the account holds `manage_users`, so a delegate (`create_sub_users`) is confined and an operator or a `manage_users` holder is not. `users-page` with `user` answers `move_under` (`_move_under_of`: the caller and every account it manages, less the account and its own sub-tree, and only accounts the store holds) for a caller with an `actor`, when the row is answered and `is_ancestor` holds, and an empty list when the actor does not manage the account; with no `actor` the key is absent. The account page offers a delegate those names and asks for no list.

threat delta
: Narrows what a delegate can do: before, a delegate could move an account it manages under any existing account, including another delegate's, which then gained a sub-account it did not make (the filing reproduces it on main). Now it can move only under itself or a descendant. No operator, `manage_users` holder or CLI power changes. `move_under` is a new answer, to a confined caller only, listing names within its own sub-tree; for an account that exists but that caller does not manage the answer is an empty list, and the key is absent for a name that does not exist (the filing: the same read already answers that account's row).

controls
: `t/unit/users/1656` (the manager door and the CLI) and `t/unit/users/1653` (the options the page offers). The filing records, held by tests: a delegate cannot move an account under its own descendant, nor can an operator (the cycle check); a delegate sending `actor` or `me` is confined as itself; an empty or missing parent is refused.

residual risk
: From the filing's review (found and left): a `manage_users` holder or an operator can send `actor` or `me` in the request body and it is believed, which can only confine that caller or act as another account, which such a caller may already do; a delegate's `actor` is overwritten by the door and `me` is not read for this. The "User not found" check of the account moved runs before the confinement, as it did. Not checked, as the filing says: the scope a moved account ends with and whether scope ceilings are re-applied on a move, and the other actions that take a second account (promote, the parent on create). The SM1653 filing records that a delegate moving an account under another delegate's account was answered ok on main; this entry closes that by the rule above.

ADR 0007 trigger
: Does not fire: no new interface, authentication method, dependency or restricted data. Who may do what is changed (narrowed), so the release manager's confirmation is needed.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1637, SM1653 (0.17.22, PENDING): the users action finds an account by text or by name, and the account editor is a page of its own

Assessment drafted by the developer agent (SM1637, SM1653); awaiting the release manager's confirmation. A change to what the manager's `users-page` action reads and to the manager pages that call it (`starter/manager/users.md`, `starter/manager/user.md`, `starter/lazysite/manager/assets/manager-users.js`). SM1646 (the list holding each account once) is in the grouped entry below.

what changed
: SM1637. `_accounts_view` (new, `tools/lazysite-users.pl`) wraps `_accounts_page`. `user` (text, not a reference) answers that account's row only when the name is one the page lists (`%listed`), else an empty list; `limit`, `cursor` and `find` are not read with it. `find` (text of at most 100 characters; a longer one or a reference is refused as `invalid`) matches names by `index` on lower-cased text and pages the matches with `Lazysite::Paging::request`, whose list name carries the first 16 hex characters of the sha-256 of the lower-cased text (`accounts-find-HEX`), so a cursor for another text is refused. `lib/Lazysite/Paging.pm` `decode` now accepts digits in a list name for this. `lib/Lazysite/ControlApi/Actions.pm` documents the two keys on `users`. Without either the action answers as before.
: SM1653. `users-page` with `user` also answers `sub_users` (`_sub_users_of`: the names directly under the account, by `managed_by`, else `created_by`, among accounts the store holds), only when a row is answered. `cmd_rename` returns the name the account has now and the answer carries it as `user`. The editor is `/manager/user?name=NAME` (`starter/manager/user.md`, `auth: manager`, `query_params: name`), the list's Edit and find match are links to it, `/manager/users?user=NAME` redirects to it in the page script, and `starter/manager/audit.md`, `starter/manager/groups.md` and `starter/manager/sessions.md` link to the new address. `mgPrincipalSelect` (`starter/lazysite/manager/layout.tt`) takes an `onfocus` option, written through `esc()` as `onchange` is. The shared script is a new file, `manager-users.js`: the call to the `users` action, escaping, labels and the reading of the answer beyond the accounts. `starter/lazysite/templates/docs/manager.md` describes the page. The rename message is passed in `sessionStorage` and shown only when its `to` is the name in the address (the address carries no `typed` parameter).

threat delta
: No new capability and no new credential. Two new inputs to a read the caller could already make (`users-page` lists every account to a caller who may ask it, a delegate included), so `user` and `find` select among rows that a page would list. `sub_users` is a new datum for the same callers: the children of an account whose row they can already fetch (the rows already carry `managed_by` and `created_by`; whether that makes the list derivable by a caller without it is not established). The cursor is tied to the text, and a plain accounts cursor is refused under a text. `manager-users.js` holds label tables and the API path, not site data. It is shipped to `DOCROOT/manager/assets/` (`dist/config/classification.json`, the `^starter/lazysite/manager/assets/` rule, as `install.pl` says at its comment near line 3682), a web-served path, and the engine has no gate on it, so a visitor with no session can fetch it; it holds the API path and labels, no data. The web server's configuration was not examined.

controls
: `t/unit/users/1637` (at 300 accounts: `user` equals the same row of an ordinary page; unlisted names; `find` matches, order, paging, total, the cursor tied to the text, the length limit, regex characters taken literally, case ignored; values that are not text; the stores opened a small constant number of times; unreadable stores answered as a page answers) and `1638` (the page script in node, with races). `t/unit/users/1653` (the page and the list in node: the requests on open, every control's request against the sheet's, the fresh read after a save, the three callers, the parent select, the redirect) and `1654` (683 accounts through the manager door, as the operator, a `manage_users` holder and a delegate: one row, `me`, groups, `sub_users`, no paging fields, an unlisted name, a caller with no right refused). `auth: manager` on both pages.

residual risk
: From the filings. `users-page` has no per-row scope for a caller who may ask it, so a delegate can read any account's row with `user`, as through the list before; `user` returns a row for exactly the names a page lists and no others. A `?user=` account is shown out of its place in the tree, and a list that changes between two pages can skip or repeat an account at the seam. Lists of sub-accounts of a very large account are not paged. The SM1653 review's two blocking findings (a rename landing on a name that was not the account's; a save redrawing and destroying a credential shown once) were fixed in a second commit and the second and third reviews' findings after it; the filing says the page carries across a credential, a setup link and a pairing code and clears them when what they showed is dead. Left, per the second review: the earlier of two quick saves loses its "Saved." line, and `cmd_rename` answers ok for an old name equal to the new on a missing account (old behaviour, leaks nothing). From the known limits of SM1637: the parent picker and the total do not count a pinned row, and a `?user=` link is not asked for when the list has no rows. The account-name rules differ between create (refuses other characters), a delegate's create and rename (strip them) and other places that admit `@` and `+`; the filing records this for the coordinator and changes none of it.

ADR 0007 trigger
: A reader could take `new-external-interface` to fire: a new manager page (`/manager/user`) and two new request fields (`user`, `find`) and a new answer field (`sub_users`) on the `users-page` action. Against that, both are for a caller who may already ask `users-page`, and no new authentication method, dependency or restricted data comes with them. Whether it fires is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1640 (0.17.22, PENDING): one rule finds the account tool for the sign-in CGI, OAuth, MCP and the manager API, and a reset or claim that stops at it is audited

Assessment drafted by the developer agent (SM1640); awaiting the release manager's confirmation. A change to the sign-in and reset path (`lazysite-auth.pl`) and to the three other surfaces that run the account tool (`lazysite-oauth.pl`, `lazysite-mcp.pl`, `lib/Lazysite/Manager/Common.pm`), and to the mail script `extensions/form-smtp.pl`.

what changed
: SM1640. `Lazysite::Paths::users_tool_candidates` and `find_users_tool` (`lib/Lazysite/Paths.pm`, new) hold the one list, in order: `LAZYSITE_USERS_TOOL` when set; `tools/` and `../tools` beside the script's real directory (`Cwd::abs_path`), then beside the directory it was started through when that differs; the docroot's `../tools`. Only an absolute directory is a candidate, so a script named without one cannot make the working directory a place the tool is looked for. The first that is a file wins. `lazysite-auth.pl` (`_users_tool_path`), `lazysite-oauth.pl` (`users_api`), `lazysite-mcp.pl` (`_users_tool`) and `Lazysite::Manager::Common` (`_users_tool_path`) ask it and carry no list of their own. `Common::_tool_path`, the generic resolver, is unchanged.
: `users_tool_api` (`lazysite-auth.pl`) sets `$USERS_TOOL_FAULT` to a fixed phrase when the tool is not found, cannot be run or gives no readable answer, and writes one ERROR log line naming the action and every candidate tried. `_forgot_dispatch` writes a WARN line and a `forgot` audit row "reset link not issued - REASON" when no claim was issued; `handle_claim` puts the reason in its existing `claim-redeem` fail row; `handle_exchange` and `handle_rotate` write a `token-exchange` or `token-rotate` fail row when the cause is the tool, and `handle_rotate` writes a row, "rotation refused" at the least, for every failed rotation; the second-factor refusal in `_account_gates` carries "mfa: REASON" when the tool is the cause. OAuth, MCP and the manager API log the same "account tool not found" line. The visitor's answer is unchanged in each.
: `extensions/form-smtp.pl` gains `message_date` and writes `Date:` in both writers (`send_via_sendmail`, `send_via_smtp`): UTC, a numeric zone, and the day and month names written in the script, not taken from the locale.

threat delta
: The sign-in CGI now finds the tool where the package and the image put it, so a reset request and a claim redemption run there where before they failed with no record. Which program the CGI runs is decided by one list: the sign-in CGI's list was the environment variable, `dirname($0)/../tools` and the docroot's `../tools` (`lazysite-auth.pl` at v0.17.21), and the rule adds `tools` and `../tools` beside the script's real directory (`lib/Lazysite/Paths.pm`), and beside the directory it was started through when that differs. So the sign-in CGI now looks in places it did not before; the other three surfaces' own lists were not re-read for this entry, and the filing says each candidate was already trusted by at least one surface. Where the package or image holds the tool its copy now comes before a site-writable `tools/` beside the docroot, and `LAZYSITE_USERS_TOOL` and the docroot's `../tools` stay in the list for every surface. New audit and log rows name an account (a username) and a fixed reason. The rows are not free of the visitor's address: `_audit_auth` writes the request address (`_request_ip()`) with every audit row, and SM1659's WARN lines in the same file carry `ip => $ip` (`_forgot_dispatch`, `_note_no_email`). The other new log lines were not each read for an address. Each anonymous OAuth authorise request on a site where the tool cannot be found now writes one log line. Every mail carries a `Date`.

controls
: `t/integration/1640` (the package layout in a scratch tree, with no `LAZYSITE_USERS_TOOL`: `forgot` issues and mails a claim, `claim` redeems once and is refused the second time; the four surfaces resolve the tool there, as does a symlinked entry; with `tools/` absent `forgot` answers as before and the log line and the audit row are there; it fails on main, per the filing). `t/unit/forms/1640` (one `Date` on both writers, RFC 5322 form, not locale-dependent). `t/lint/1036` (the four surfaces ask the one rule and build no path of their own).

residual risk
: From the filing's review, left: on a site where the tool cannot be found each anonymous OAuth authorise request writes a log line, with no rate limit in front of that CGI (the sign-in CGI's lines are behind its rate limit); a refused reset and a refused token rotation now leave an audit row on a site where the tool answers normally; lint 1036 reads the four surfaces only, so a fifth file building its own path would pass it; the fix after the review (absolute directories only) was not reviewed again. `LAZYSITE_USERS_TOOL` is read first in production on the sign-in path, as it was before; whoever controls the sign-in CGI's environment chooses the program it runs (`users_tool_candidates`, `lib/Lazysite/Paths.pm`). Not done, per the filing: the image and package were not rebuilt or run, the layout was reproduced in a scratch tree; no `Message-ID` is added.

ADR 0007 trigger
: A reader could take `new-authentication-method` to fire: reset and claim redemption become reachable on package installs, where before they failed with no record, though no new method is added and the same reset and claim flows exist. Against that, no new dependency or restricted data comes with the change. The sign-in and reset path and the choice of the program it runs are touched. Whether it fires is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1659 (0.17.22, PENDING): the sign-in error names the way to set a password, a reset for an account with no email address is recorded, and the check counts such accounts

Assessment drafted by the developer agent (SM1659); awaiting the release manager's confirmation. A change to the sign-in page's text (`starter/lazysite/templates/system/login.md`), the reset path in `lazysite-auth.pl` (`_forgot_dispatch`, `_note_no_email`), and `tools/lazysite-check.pl`.

what changed
: SM1659. `login.md` shows, for `?error=1` and every other non-empty value that is not one of the six it names (`mfa`, `unavailable`, `address`, `passkey-only`, `passkey`, `passkey-unavailable`, unchanged), "That username and password did not match." and, inside `smtp_configured` (the condition of the "Forgot password?" link), a sentence naming that link. The text is chosen by the query value alone. `_note_no_email` (new, `lazysite-auth.pl`) is called by `_forgot_dispatch` where the identifier resolves to no account with an address: it returns for an identifier containing `@`, strips the rest to `[a-zA-Z0-9_.-]`, and for a name that exists in the user store, is not `account_disabled` and is `ui_enabled` writes a WARN line and a `forgot` audit row "no reset could be sent - the account has no email address". The visitor's answer is `redirect(...?reset=1)` as for any other.
: `report_accounts_no_way_in` (new, `tools/lazysite-check.pl`) reads `auth/users` and `user-settings.json` and counts accounts with an empty password hash and no address (an address of "0" is none), skipping a disabled one, one with `ui` off, an expired one and one with a passkey; it warns with up to five names, or says OK, or, when the settings store cannot be read, says an INFO line that none were counted. `starter/lazysite/templates/docs/auth.md` and `starter/manager/accounts-import.md` describe it.

threat delta
: The page's error text is the same for every failed sign-in, so it shows which accounts exist to no one; the filing records that a wrong password, an unknown account, an account with no password and a disabled one already answer the same bytes from the auth script and that test 1659 compares the four whole answers. The reset's answer is unchanged; the operator's log and audit trail gain a row naming a username with no address, written only when a visitor asks for a reset by that username, so a visitor can cause such a row for an existing, enabled, interactive account (and none for an unknown name). The check output names up to five accounts to the operator who runs it.

controls
: `t/unit/auth/1659` (the four whole answers byte-identical; the page text; the hint present with mail and absent without; `rate`, `2` and an unknown word show the one text, an empty value none, and the six named values keep their texts). `t/unit/auth/1660` (the no-email reset answers as an unknown account, with and without SMTP; the log line; the audit row; nothing for an unknown name; the check's count and its OK line).

residual risk
: From the filing's review, left: an existing, enabled account with no address now does a little more work on a reset than an unknown account does (two settings reads, a log line, an audit row), not measured; on main already a reset for an account with an address takes visibly longer than one for an unknown account (a subprocess and the mail send, with no delay on any path), filed as SM1661; on main already a sign-in to a disabled, expired or token-expired account with the correct password answers without the two-second delay; the reset is limited together with sign-in, 5 per 300 seconds per address, so the new rows grow no faster than failed sign-in rows, except that the reset has no two-second delay. A site's own `login.md` is not changed, and a site holding a copy of the starter page keeps what it has. The count includes a local-only operator account with neither.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. A sign-in page text and a reset path's recording are touched, with an enumeration question that the filing answers by test; the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1638 (0.17.22, PENDING): the front door refuses `/lazysite/` however the path is spelt

Assessment drafted by the developer agent (SM1638); awaiting the release manager's confirmation. A change to what an unauthenticated request can reach: the front door's rule for the engine tree, in `lib/Lazysite/FrontDoor.pm` and its module-free copy in `lazysite-processor/front-door.pm`.

what changed
: SM1638. `_denied` (`lib/Lazysite/FrontDoor.pm`) now asks `_denied_as_spelt` of the path as sent and, when it differs, of the path with each `%XX` decoded once, everything from a `?` dropped and runs of slashes joined. `_front_route` (`lazysite-processor/front-door.pm`) does the same for the engine tree and a `.brief` sidecar (`grep { m{\A/lazysite(?:/|\z)} || /[.]brief\z/ } $uri, $plain`), answering `denied` with the reason "engine-owned path". On the two Apache one-rule templates `/%6cazysite/...` reached the page channel and was refused with a 403; it now gets the front door's 404, as on nginx and in the container.

threat delta
: Narrows reach: the refusal of the engine tree no longer depends on which web server is in front or on how the path is spelt. Nothing was served before (the filing: every such request ended in a 403 with a 14-byte body, on a lab Apache and nginx). Decoding is once: `/%256cazysite/x` is not called the engine tree. Where the web server has already decoded the path (nginx), this is a second decoding, so a file whose real name holds a literal `%6c` spelling of a refused name is refused by the front door; the filing says no shipped file has such a name. A visible change: those spellings answered 403 on Apache one-rule sites and now answer 404.

controls
: `t/unit/lib/21` (encoded and doubled-slash spellings of each refused kind refused with and without a store; a doubly encoded letter, `/lazysite-assets/`, an encoded upper-case letter, a bare percent sign and an encoded space not; a static file still looked up by the name as sent). `t/integration/847` (through `lazysite-front.pl` and the pooled worker's rule, each given `REDIRECT_URL` and each given `REQUEST_URI` alone, five spellings get a 404 with the plain path's body and no file content). `t/lint/42` (ten new cases; the module and the processor's copy agree on each).

residual risk
: From the filing, not done: the processor's copy has no dot-path rule (the page channel refuses those), and no test pins that the two copies differ on it; the second commit (the `%3f` fix) was not reviewed again; the review read what each web server hands over from the templates and observed no real server; the fix was not run behind a real Apache, the tests hand the front door script and the pooled worker's rule the raw request URI as Apache does; forms the vhost check did not send (overlong UTF-8, a NUL, `%u` escapes) were not examined. Nothing else is decoded: every other routing decision is on the path as sent.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. What an unauthenticated request can reach is touched (narrowed, one answer in place of two); the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1649 (0.17.22, PENDING): a page's address with a trailing slash answers 301 to the page

Assessment drafted by the developer agent (SM1649); awaiting the release manager's confirmation. A change to what an unauthenticated request is answered: `lazysite-processor/pipeline.pm` (`_trailing_slash_redirect`), called from `main` in `lazysite-processor.pl`.

what changed
: SM1649. `_trailing_slash_redirect` runs last in `main`, after maintenance, the manager path, pages, folder indexes, static files, registries, aliases, the remap table and the favicon fallback, and before `not_found`. It answers 0 (the 404 follows) unless the method is GET or HEAD and not a draft request; the address is `/` then a name, ends in exactly one slash, has no `//`, no control character and no backslash; the address without the slash is a page the engine serves (`.md`, `.url` or `.html` under the content root by real path, or a system page or the engine's own document or home page), is not `.brief`, a dot path or a real folder of that name; and `_store_unruled` and `_acl_refused` do not refuse it (for such a page it returns 1 having let those answer). Otherwise it prints `301 Moved Permanently` with the security headers and `Location: PATH` (percent-encoded, built from the request path) plus the query string with control characters removed, and sets the access record's status to 301. `starter/lazysite/templates/docs/features/authoring/404-page.md`, `starter/lazysite/templates/docs/frontmatter.md` and `starter/lazysite/templates/docs/install.md` describe it.

threat delta
: A request that was a 404 is a redirect to a page that already answers at the address without the slash, so it shows nothing a request for that address does not (the filing: no case where the slash reveals a page, and the gates over the page answer for it). The Location is built from the request path and nothing a header carries, never `//`-led. No `404.html` and no cache file is written. Each 301 does write one INFO log line, `log_event('INFO', $path, 'trailing slash redirect', to => $loc)` (`lazysite-processor/pipeline.pm`), and `$loc` includes the visitor's query string (control characters removed), so every anonymous redirect puts what the visitor sent in the query into the log, with no limit on how many. SM1668 closed this on 26 December 2026: the line now names the percent-encoded path without the query string, and the Location header is unchanged. A miss with a trailing slash costs five more file checks than one without (the filing's count, 92 against 87); a miss without a slash costs nothing more. The 301 is permanent, so a browser keeps it after a folder index is added at the address.

controls
: `t/integration/1649` (named by the filing as its test; its body was not read for this entry; the filing says a test was added after the review for a private-store page with no rule over it, `/unruled` and `/unruled/`, both 404). The filing's independent review drove the processor with hostile paths and queries through each variable a front end sets, compared `<path>` with `<path>/` for every kind of page a visitor may not see, and removed each guard in turn; it found no open redirect, no header injection, no case where the slash reveals a page and no loop. The order of the checks puts an alias or remap rule at `/list/` ahead of it.

residual risk
: From the filing, left: the query string in the Location drops control characters and DEL only, so bytes at or above 0x80 and a backslash pass as received, and the Location always starts with one `/` and a name; a web server that sends a folder's bare name to its slash form could loop, and so a real folder of the name with no index stays the 404 (reasoned from the reviewer's observation, not run on a web server); that fix was made after the review and not reviewed again. Not done: `/list//`, a page an extension serves at a path of its own (`hooks.site_pages`), a request other than GET or HEAD, and any web server configuration.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. What an unauthenticated request is answered is touched (a 404 becomes a 301 for a page that exists); the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1650 (0.17.22, PENDING): the kept not-found page is rendered at its own address, and no visitor's render replaces it

Assessment drafted by the developer agent (SM1650); awaiting the release manager's confirmation. A change to what an unauthenticated request writes in the content root: `not_found` (`lazysite-processor/output.pm`) keeps its render as `404.html` beside the content root (`$croot/404.html`) and every later missing address reads it.

what changed
: SM1650. When the kept `404.html` is absent or stale, `not_found` renders `404.md` through `process_md` inside a `local` scope with `REDIRECT_URL` and `REQUEST_URI` set to `/404`, `QUERY_STRING` empty and `$NEUTRAL_RENDER` set (declared in `output.pm`, read in `lazysite-processor/render.pm`, where `client_ip` is then empty). A render that belongs to one visitor (`_render_has_viewer`, `lazysite-processor/pipeline.pm`: signed in, or a template that asked the visitor's address) is no longer written back to a stale file by `_rewrite_if_changed`. A 404 that finds the file fresh reads it and renders nothing, as before. `starter/lazysite/templates/docs/features/authoring/404-page.md` says a layout cannot show the missing address on this page.

threat delta
: Closes a disclosure between visitors: the first missing address (in a layout's breadcrumb, `request_uri`, `page_url`, `page_url_raw` and a menu's current item) and the first visitor's address (`client_ip`) were in the file for everyone, and so was, for a stale file, a signed-in visitor's render. The file now holds `/404`, an empty query and an empty `client_ip`; the answer to the visitor who caused the render is the same page. The write itself is as before (a file in the content root made by an anonymous request, only when the file is absent or stale or its content differs).

controls
: `t/integration/1650` (the filing: reproduced first on a layout that prints each request-derived variable, `/first-missing-AAA` then `/second-missing-BBB`, both the second answer and the kept file holding the first address before the change; the kept file free of the user a trusted identity header names). The filing's review made misses for different addresses from visitors with different client addresses, queries, cookies, forwarded headers, hosts and a signed-in identity, with a layout printing every request-derived variable it could find, and found neither the kept file nor a later answer holding anything of an earlier request.

residual risk
: From the filing, left: under a persistent worker the theme-preview context and the render-by-address flag are reset on the found-page path only, as before, so by reading a miss that follows a manager's theme preview in the same worker could render the preview layout into the kept file (not run under a pool, not caused by this change; filed as SM1655, a candidate, not specified or built); the tests set one of the three request variables the kept render neutralises, so removing the other two is not noticed by them. Not done: a layout cannot show the missing address on the 404 page; a second host that shares the docroot's `404.html` and has its own site settings is not examined.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. A file an unauthenticated request causes to be written in the content root changes what it may hold (less); the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1641 (0.17.22, PENDING): the manager saves an extension's settings in the site's settings folder, and removes the stray copy an earlier save left in the document root

Assessment drafted by the developer agent (SM1641); awaiting the release manager's confirmation. A change to where the manager writes, and to a delete it makes in the docroot: `lib/Lazysite/Manager/Extensions.pm`, with `lib/Lazysite/Manager/Common.pm`, `lazysite-manager-api.pl` and `tools/lazysite-check.pl`. `extension-save` needs `manage_config` (the comment at `Extensions.pm` line 1444 names it).

what changed
: SM1641. `_extension_conf_path` (new) resolves a descriptor's `config_file`: a name beginning `lazysite/` is that path under the settings folder as `Lazysite::Paths::site_path` gives it for the docroot; any other name stays under the docroot; a name that climbs out with `..` is undef, and the save answers `invalid` "The extension names a settings file outside the site." `action_extension_read`, the repeating-section read and `_records_prepare` and the write in `action_extension_save` use it; before, all four joined the docroot to the name, so on a site whose settings folder is beside the docroot a save answered ok and wrote a new `DOCROOT/lazysite/NAME.conf` that nothing read.
: After a successful save `_remove_stray_extension_conf` removes that stray copy: only a name that ends `.conf` and does not start with a dot, never `lazysite/lazysite.conf` (a literal string compare in `_remove_stray_extension_conf`, `$rel eq 'lazysite/lazysite.conf'`), only when the stray and the real file both exist and have different real paths, only when `_real_folder_below` finds every component below the docroot a real folder (lstat) whose real path is under the docroot's, then the file, its `.NAME.lock`, and the folders that leaves empty up to but not including the docroot. Where a folder on the path is a link nothing is removed and the audit note says the copy was left. The save's answer carries `audit_note`, which `lazysite-manager-api.pl` puts in the audit row for `extension-save`.
: An extension whose `config_file` is `lazysite/lazysite.conf` (Logging, the Bad-URL blocker) now changes it through `write_conf_mutate` (new, `Common.pm`, over `_write_conf`): the read, the change and the write under the one lock the site-settings writer takes, recorded in the settings history; other files keep the store lock and `write_private_atomic` mode 0660 for a password field, as before. `tools/lazysite-check.pl` (`_only_settings_files`, `report_engine_tree`) reports FAIL naming a `DOCROOT/lazysite/` that holds only `*.conf` files and their locks (a `lazysite.conf` there makes it the engine-tree-in-both-places finding), shows no content and deletes nothing.

threat delta
: Writes now land where the extension reads them. The change is a delete in the docroot by the manager's process: bounded as above, run only on a save by a caller who holds `manage_config`, and not a read of the stray file. The earlier defect left settings files, some with a password field, inside the document root; the check now names them (the check's own text says such a file may hold a password in the served tree). Settings saved since the beside-the-docroot layout existed did not take effect and must be saved again (the filing, the CHANGELOG). The auto-blocker and Logging saves are now locked and recorded in the settings history, as a site-settings change is.

controls
: `t/unit/manager/1641` (named by the filing; its body was not read for this entry). `t/lint/37` flags a path built as a docroot variable joined to a descriptor field (`config_file`, `conf_file`, `store_file`). The review's fixes, from the filing: F1 the removal checks every component with lstat and the parent's real path before removing anything; F2 only a `.conf` file; F3 a stray `lazysite.conf` is never removed; F4 the one lock for `lazysite.conf`; F5 nothing is removed unless the real file exists.

residual risk
: From the filing: the stray copy is not read or merged, so a value typed only into it is lost, by design; `lazysite.conf` there is never deleted, and the operator decides, but the rule is a literal string compare, so `lazysite//lazysite.conf` and `lazysite/./lazysite.conf` pass it (the later checks listed above still apply to them), and only an extension's descriptor supplies the name; the lint 37 shape still misses a docroot path built in ways it does not name; other manager code that builds `DOCROOT/...` from content-relative values (backups, themes, files, site packages, briefs' orphan check) was read and is about the content tree and was not changed; the fix round was not reviewed again. The folders the stray removal empties are removed only when empty, below the docroot and real (not links). SM1668 closed the string compare on 26 December 2026: the name is normalised first (repeated slashes collapsed, `.` segments dropped, any `..` segment refused; lexical, no filesystem call), in the save and in `_remove_stray_extension_conf`.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. A file written in the docroot is changed in where it lands, and a delete in the docroot is new; the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1642 (0.17.22, PENDING): the manager redirect at another domain reads the site address as installed

Assessment drafted by the developer agent (SM1642); awaiting the release manager's confirmation. A change to where an unauthenticated or signed-in request at a second domain is sent: `_manager_home_url` in `lazysite-processor.pl`, the SM1620 redirect, which sends a request for `/manager` at a domain that cannot serve it to the main address.

what changed
: SM1642. `_manager_home_url` read the base `site_url` of `lazysite.conf` only when it was a literal `http://` or `https://` origin. `install.pl` writes `${REQUEST_SCHEME}://DOMAIN`, so on a site as installed it never acted. It now accepts one more form, `${REQUEST_SCHEME}://LITERAL-HOST[:port][/...]`: any other `${` in the rest is refused; the scheme is `lc( interpolate_env('${REQUEST_SCHEME}') )` and must match `https?` exactly before it is joined to the rest; the origin and host are then matched by the same pattern as before. `install.pl` is unchanged.

threat delta
: The redirect's host is still the conf's literal host, never the `Host` header or a forwarded one; only the scheme comes from the request (the web server's `REQUEST_SCHEME`; a forwarded-scheme header is not read), and anything other than `http` or `https` gives no redirect. The filing's review showed that without the exact-scheme check a `REQUEST_SCHEME` that itself held an origin and a `?` read as an origin with the conf's host as its path; the check closes that, and a wrong scheme can only send the operator to the right host on http or https. The visible change: `/manager` at a second domain on a site as installed is now redirected to the main address (GET `/manager` and `/manager/users?x=1`, signed in or not, and HEAD), as the filing's table shows, where before it answered a login redirect or a 404.

controls
: `t/integration/997` (the filing: the installed form against the four requests with path and query kept and http and https by the request's scheme, the refused forms, forged `Host`, forwarded-host and forwarded-scheme headers, a `REQUEST_SCHEME` that carries a host, and the same-address guard).

residual risk
: From the filing: behind a proxy that ends TLS and passes plain http the redirect goes to `http://MAIN`, as every `${REQUEST_SCHEME}` link on such a site does, and the front's own redirect to https follows; a POST to `/manager/...` at an alias is answered 308 and replayed once over http before that; an account that may set `site_url` (`manage_config`) chooses where the redirect goes, as with the literal form; the second commit (the scheme check) was not reviewed again; sign-in (`/login`) is outside this path; `install.pl` still writes the form it wrote, and the other readers of the base `site_url` were not changed.

ADR 0007 trigger
: Does not fire: no new external interface, authentication method, dependency or restricted data. A redirect target built from a request-derived value (the scheme only) is touched; the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1645 (0.17.22, PENDING): the robots extension, a new unit of code that writes `robots.txt` in each content root from a site's position on AI readers

Assessment drafted by the developer agent (SM1645); awaiting the release manager's confirmation. A new unit of code a site runs: `extensions/robots.pl` (id `robots`, `contract => 1`, so off until an operator enables it), its payload `extensions/robots/lib/Lazysite/Robots.pm` and `extensions/robots/lib/Lazysite/Robots/Crawlers.pm`. Nothing under `lib/`, `lazysite-processor.pl`, `lazysite-auth.pl` or `tools/` is changed for it (the filing's account). Rulings of the owner of 23 December 2026 (the filing).

what changed
: SM1645. Three settings in `lazysite/robots/robots.conf`: `allow_training` (default off), `allow_search` (default on, added 25 December 2026 for the AI search indexers) and `allow_agents` (default on). `write` (the enable and save hooks, `on_enable` and `on_save`), `status` (a read), `adopt` (`add`, `replace`, `leave`, `ask`) and `remove` (the disable hook) are the actions `run` in `robots.pl` dispatches to `do_write`, `do_status`, `do_adopt` and `do_remove`. They write one marked block, `# BEGIN lazysite robots` to `# END lazysite robots`, into `robots.txt` of each root `Lazysite::Manager::Files::registry_roots` gives (`content_roots`): a `User-agent:` line for each name of a blocked class and `Disallow: /`, a comment for an allowed class, one `Content-Signal` line above the first group built from the same three settings and nothing else (`content_signal`, added 27 December 2026: `search=yes` always (28 December 2026), `ai-train`, and `ai-input` when the search and agent settings agree), guidance (`/.well-known/ai-partner`, `/llms.txt` when it is on, a `Sitemap:` line when the site has one and its address is written out in full). The names come from `Crawlers.pm`, twenty-two entries each with its vendor, class, the vendor's page and the date read, shipped with the release and never fetched.
: Every byte outside the block is kept, a file with no final line end or with CRLF or CR line ends included (`scan`, `replace_block`, `append_block`, `remove_block`). A file with no block, two blocks or a BEGIN with no END is hand-written and left alone; `adopt` with no choice changes nothing and answers `needs_choice`. The file is written to a temporary name in its directory and renamed (`write_atomic`). A symbolic link, a directory at `robots.txt` and a root whose real path is not inside the docroot are refused for that root (`root_info`). `replace` first copies the old file to `lazysite/robots/replaced/LABEL-UTC.txt` (folder 0700, file 0600, `O_EXCL`) and is refused for that root if the copy cannot be made. `write`, `adopt` and `remove` hold an exclusive `flock` on `lazysite/robots/lock` (`with_lock`: the lock opened `O_NOFOLLOW`, refused unless a plain file; 5 seconds, 30 for `remove`) and otherwise answer that another action is running and change nothing; `status` takes no lock and writes nothing. `left.list` records the roots left to the operator.
: The hooks are not gated by the manager, so `write` and `adopt` ask `lazysite.conf` whether the extension is on (`enabled`) and do nothing while it is off. Documents: `starter/lazysite/templates/docs/robots.md` (new), `starter/lazysite/templates/docs/index.md` (a link), and `starter/lazysite/templates/docs/ai-briefing-publishing.md`, which no longer says `regenerate-registries` clears `robots.txt` (the filing: the code clears only the cached registries built from templates and never deletes a file in the docroot).

threat delta
: A new writer of a file in the document root, run in the manager's process when an operator enables or saves the extension, and a new deleter (disable removes the block and a file left empty). A visitor reaches nothing new: `robots.txt` is a static file the front door already serves. The block states a request that a crawler may ignore; the filing and the settings note say so, and that several vendors say their agent fetcher may not follow it. A hand-written file is never changed without a choice; `replace` keeps a copy. No network access, no fetch of the list, no new secret.

controls
: Refusals by link and by root (`root_info`); the lock; rename in place; `enabled` checked in the hooks; `t/unit/extensions/1645-the-robots-extension-writes-robots-txt-from-the-sites-position.t` (its body was not read for this entry; the filing names it as the test and says a test shows the descriptor must name the settings the class table names, that each list entry has its five fields, and the filing lists what it covers). The settings page draws the choices `adopt` offers. The robots actions need `manage_config`: `extension-action`, `extension-save`, `extension-enable` and `extension-disable` carry `cookie_cap => 'manage_config'` (`lib/Lazysite/ControlApi/Actions.pm`), and `lazysite-manager-api.pl` enforces it for a caller who is not the operator (the check near its "SM958" comment); the descriptor names no capability itself.

residual risk
: From the filing: the four points for the owner were not ruled and are not built (a third setting for AI search indexers, one further crawler name, a position for each domain of a site with several, and three further vendors whose pages no one read); the page addresses of two list entries were written from a fetch agent's table whose entries were cut short, with the part after the cut filled in as the vendor's own sibling page; the filing's specification rests on a reading of ten vendors' own pages on 24 December 2026, and for the filing as first written no vendor's documentation was read; a domain whose `site_url` is inherited from the main site gets no `Sitemap:` line; an operator's own group naming a listed crawler is combined with the written one by a crawler that follows RFC 9309. `LAZYSITE_ROBOTS_LOCK_WAIT` (a whole number 0 to 30, read in production code by `_lock_wait` in `Robots.pm`; the code calls it the test rig's knob, never a request's) sets how many seconds a run waits for the lock, so whoever sets the web process's environment can make a run wait up to 30 seconds. Not read for this entry: the filing has no independent review record. `status` through the control API returns the full lines a file would be given.

ADR 0007 trigger
: A reader could take `new-external-interface` to fire: a new writer of a crawler-facing published file, `robots.txt`, whose contents tell crawlers what they may fetch. Against that, a visitor reaches nothing new (`robots.txt` is a static file the front door already serves) and no new authentication method, dependency or restricted data comes with it. Whether it fires is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1643 (0.17.22, PENDING): the visitor statistics keep their cache in files of their own, read under one lock, so a call answers in bounded time on a large log

Assessment drafted by the developer agent (SM1643); awaiting the release manager's confirmation. A change to `extensions/stats.pl` (929 lines changed), `starter/manager/stats.md` and `lib/Lazysite/Daemon/Jobs.pm` (`stats_rollup`). It creates new kinds of file under the site's cache and changes a job's reported result.

what changed
: SM1643. The per-day visitor sets and the visits waiting for their trail file are no longer inside `cache/stats-export.json`. A day's sets are one text file in `cache/stats-export-sets/` (`DAY.TIME.PID.SEQ.set`: a header `lzsets<TAB>1`, `i<TAB>token` and `c<class><TAB>token` records, and a closing `end<TAB>N`); the waiting visits are written the same way as `trails-DAY...jsonl`; the core file names them (`setf`, `trailf`) and is written as version 3 (4 for the server-log shape). `_load_export_cache`, `_read_sets_file`, `_adopt_sets` and `_read_trail_rows` read every file the core names whole: a file that cannot be read whole is an error and a failed load, never an empty set. A cache the previous release wrote (sets inline) is adopted and the files left beside it are removed by `_sweep_set_files` after the core is saved, only files the saved core does not name, and each goes if it is more than an hour old or, right after a previous release's cache was adopted, at any age (`unlink ... if $LEFTOVERS || $age > 3600`). A call that changed nothing saves nothing. `by_account` decodes only lines carrying `"u":`; `_account_fast` takes a flat ASCII line with no escape, a leading-zero number or raw carriage return left to the decoder.
: `_under_cache_lock` takes one exclusive `flock` on `cache/stats-export.lock` (`_lock_open`: `sysopen` read-write and create with mode 0666 under the umask, only when `lazysite/cache` is a directory, never removed) before the core is loaded, for every call that loads the cache, until the answer is built. `_lock_bound` is a quarter of `ingest_seconds`, 1 to 5 seconds (2 by default); the daily job and the repair wait up to 60. A call that cannot get it in time sets `$BUSY`, ingests and writes nothing, and answers from what is saved with `partial: true`, `ingest.busy: true` and a note; it first tries a non-blocking shared lock for its reads. A lock file this call cannot open for writing is tried read-only; one that cannot be had at all is said once on STDERR and the call goes on without a lock, as every call did before the lock existed. Only contention waits.
: `stats_rollup` (`lib/Lazysite/Daemon/Jobs.pm`) returns `{ ok => 0, error => ... }` when the ingest answer carries `busy`, so a daily run that waited its time is not reported as success. `starter/manager/stats.md` reads to the end (no round limit), shows "X of Y", waits at least 250 ms between steps (`STATS_STEP_GAP`), stops with a message after five steps in a row that leave the bytes to read no smaller (`STATS_STALL_STEPS`), shows a busy answer as "Another read of the visitor log is in progress" and repeats it every 3 seconds up to 40 in a row (`STATS_BUSY_GAP`, `STATS_BUSY_STEPS`), and makes the by-account request once, after the read is whole. `extensions/stats.pl` reads `LAZYSITE_STATS_TEST_PAUSE` once into `$TEST_PAUSE`; `_test_pause`, when it is set and names a seam, writes `PREFIX.reached` and waits at most 30 seconds for `PREFIX.go`, and returns at once when it is unset.

threat delta
: No new input from a visitor, no new interface, secret or capability; the call reads the site's own logs as before. New files in the cache folder (the sets, the trails, the lock) hold visitor tokens as the single cache file did, and are made with the cache's mode. A new failure behaviour: when the lock cannot be had at all the call goes on without it, so two overlapping calls can again write the split cache without a lock (the filing's account of why this was left). The core is `v` 3, which the previous release does not know, so a downgrade starts a fresh cache and reads the log again from the start. `LAZYSITE_STATS_TEST_PAUSE` is read from the process environment, which a request does not set; if it were set in the web server's environment, the script would write a file at the named prefix and wait up to 30 seconds. Measured on a 2,000,000-line log in the filing: a step outside its read 27 s to 6 s, the scan and the index 23 s to 4 s, by_account 474 s to 8 s.

controls
: `t/unit/extensions/1644` (main's `stats.pl`, a byte copy in `t/unit/extensions/1643-reference/stats-1d513962e.txt`, and this one run side by side on the same fixtures, every partial step and every request the page sends compared through a whole read, an append, a repair, a migration from a main-written cache, a downgrade and an upgrade again, and a cache that lost a set file); `1643-a-call-costs-what-it-read-not-what-came-before` (counts, not times; an idle call writes nothing; by_account decodes only the lines with an account); `1665-overlapping-calls-and-a-lost-file-cannot-lower-a-figure` (the lock, the removed file, the orphan sweep, the set header, with the test seam driving the interleavings); `1646-the-by-account-fast-reader-agrees-with-the-decoder` (600 seeded mutations of a valid line through the reader and the decoder); `t/unit/manager/1643-the-stats-page-reads-the-whole-log-in-one-open` (the page script in node with a fake clock); `1618` and `08` now expect `v` 3, `17` asserts the checked file writer. The filing records each made to fail once.

residual risk
: From the filing and its two reviews. Not done: `by_host` still decodes every line of the window with no budget (456 s at 2M lines; the page does not send it and the control API's `analyse_visitors` does when asked); the window view still grows with the days read; the core still holds every kept day's bucket (up to 400 days, about 23 KB a day) and its decode is in every call; the read loop's parse is unchanged; journey figures depend on where partial steps end (the same on main). After a downgrade the released code appends the re-read visits to a day trail file already written (13 visits became 26 in the reviewer's probe) and rebuilds the index from the retained logs only, so days older than the retention leave the index and closed days lose their final mark; counts for days still in the logs are right, and the repair (`--recount --apply`) rewrites the trail files for the days it covers. A core that names a vanished file stays an error until the operator removes the cache, which loses the buckets older than the log retention. The work counters double across the one retry. Targets: T1 was a little over the 3 s asked in one of two runs; the figures were not measured again after the first review's changes except the second round's re-measure (scan 4.35 s, index 4.31 s, by_account window 6.75 s, `by_host` 458.66 s); the second review's fixes were made after that run and were not measured or reviewed again. Read from the code and not in the filing: `_lock_open` opens the lock file without `O_NOFOLLOW` (the robots extension's lock above does use it), so a link a site user planted at `lazysite/cache/stats-export.lock` would be opened as the process's own user, which is no more than that user's own rights if the process is not root. The daemon refuses to run as root (`tools/lazysited.pl`: a job must not run with root's privileges) and the manager API runs as the web user, but nothing stops an operator running `stats.pl` by hand as root, and the open is `O_RDWR|O_CREAT` mode 0666, so a link planted there would then be opened and could be created through by root. The set, trail and lock files take the umask's modes, as the single cache file did. Not established: the behaviour of `flock` on a filesystem that does not support it beyond what the filing says (only contention waits). SM1668 closed the open of the lock without `O_NOFOLLOW` on 26 December 2026: `_lock_open` carries `O_NOFOLLOW` on both its opens, and a link at the name leaves the call running without a lock, as it does when the lock cannot be had at all.

ADR 0007 trigger
: A reader could take `new-processing-of-restricted-data` to fire: visitor tokens are now written to new files (the sets, the trails and the lock under the site's cache). Against that, the cache held the same tokens in its single file before, and no new external interface, authentication method or dependency comes with it. Whether it fires is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1658 (0.17.22, PENDING): a call to a public Odoo binding the stored declaration refuses makes the engine read the registry again and write a small file, for a caller with no account

Assessment drafted by the developer agent (SM1658); awaiting the release manager's confirmation. A change to `extensions/odoo/lib/Lazysite/Odoo.pm` and `extensions/odoo/lib/Lazysite/Odoo/Decl.pm`, which a call to an Odoo binding runs. It has an entry of its own because an anonymous caller can reach it, as below. Each statement is read from the code.

what changed
: SM1658. In `_ready` (`Odoo.pm`), when `check_against` refuses a binding on a declaration that came from the store (`binding_class` returns `stored`, which it does only with `odoo_daemon` on), `recheck_refused` looks up a hold (`Lazysite::Odoo::Decl::refusal_held`), writes one first (`remember_refusal`), reads the operation again (`_read_decl_again`, the path a missing declaration takes), stores the declaration and checks the binding again; it is refused only if it fails against that. A binding read again is held 60 seconds (`$RECHECK_HOLD`), whether it was wrong or could not be read; a store that cannot be written means no read, one WARN per process, and the refusal as before. A binding that fits removes the hold; saving or deleting a binding (`store_decl`, `Decl::forget`) removes it.

threat delta
: Who reaches it. `gate` (`Odoo.pm`) calls `may_call`, which calls `Lazysite::Egress::may_invoke`; for mode `public` that returns admitted when the binding's `modes.public` is set, with no account. `_ready` then runs, called from the call path at about line 1712, before `_take_cap` (about line 1788) and before `_secret_rate` (about 1766, only when the call carries a secret). So a caller with no account, calling a public binding the stored declaration refuses, makes the engine load the registry and write `lazysite/odoo/decl/BINDING.recheck.json`, at most once a minute per binding, when the daemon is on. Before, a refusal loaded nothing (the filing says so). The rate caps of the binding do not stand in front of it.
: The write. `remember_refusal` (`Decl.pm`) is by the web process: `open '>:raw'` on `$f.tmp.$$` (no `O_EXCL`, no `O_NOFOLLOW`), then `chmod 0660` on that name, then `rename` onto `BINDING.recheck.json`. A link planted at the temporary name (`BINDING.recheck.json.tmp.PID`, the process id being a number a planter can guess) would be followed by the open, so the write would land at the link's target with the web process's rights, and the chmod would change that target's mode. Whoever can create a name in `lazysite/odoo/decl/` could plant one: the web process's own user, and any other account the directory's mode and group let write there; the mode of that directory on a real install was not examined. The recheck can make a binding the stored declaration refused pass, on the operation as it is now; the check applied is the same `check_against` a fresh save gets.

controls
: `t/unit/odoo/1658`; `73` and `74` changed, each had asserted that a stored declaration the binding does not fit is believed. The hold keeps the reads to one a minute per binding (`refusal_held`), and an unwritable store means no read.

residual risk
: From the filing's review, left: the hold is keyed on the stamp and the operation, not on the binding's content, so a binding edited by hand without a save stays refused for up to 60 seconds, and a slow re-read that ends after a save can leave a hold over the fresh save; `json_budget`, `upload_budget` and `writes_of` read the stored declaration before the check, so the one call that triggers a successful recheck has its budgets from the old declaration (sizes fail closed); two calls can both pass the lookup before either writes the hold, so a few reads at once are possible, once a minute per binding, not measured; a parameter a pack dropped and the stored declaration still holds passes the stored check and the operation refuses it before it runs; not tested: two processes at once, pooled workers, a call through a running daemon, a write or `apply: immediate` binding through the recheck. Read from the code and not in the filing: the temporary file is opened by path with no `O_EXCL` or `O_NOFOLLOW`, as in the threat delta. SM1668 closed this on 26 December 2026: `remember_refusal` and `store` write through one helper that creates the temporary file with `O_EXCL|O_NOFOLLOW` at mode 0660, removes a name already there (a link or a dead process's leftover) once and creates it again, and a second refusal is a store that cannot be written.

ADR 0007 trigger
: A reader could take `new-external-interface` to fire: the anonymous reach in the threat delta, an unauthenticated caller of a public binding causing a registry read and a file write that a refusal did not cause before. Against that, no new endpoint, authentication method, dependency or restricted data is added; the path was already open to that caller, and what changes is the work it causes. Whether it fires is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-24 - SM1628, SM1636, SM1646, SM1634, SM1635 (0.17.22, PENDING): a page of accounts reads the stores once, scopes in one order, the list holds each account once, and two records, with no trigger

Assessment drafted by the developer agent (SM1628, SM1636, SM1646, SM1634, SM1635); awaiting the release manager's confirmation. The rest of what the diff from v0.17.21 changes in files a site runs. Each change was read against the code it names. The other items of the release have entries of their own above: SM1629, SM1630, SM1632, SM1633, SM1637 with SM1653, SM1638, SM1640, SM1641, SM1642, SM1643, SM1645, SM1649, SM1650, SM1656, SM1658 and SM1659. The diff also carries filings with no runtime change (SM1627, SM1631, SM1639, SM1647, SM1648, SM1651, SM1652, SM1655, SM1657, SM1661 to SM1664; no runtime file's added lines name them), and records and plans under `docs/`, `dist/config/` and `t/` that no site runs.

what changed
: SM1628. `Lazysite::Auth::Settings::hold_stores` (`lib/Lazysite/Auth/Settings.pm`) opens a hold that lasts as long as the guard it returns: while it lives `read_settings`, `read_group_settings`, `_groups_membership` and `caps_for`' settings read keep what a successful read returned and hand it to the next ask (`$HELD`), and `Lazysite::Auth::Verify::read_groups` (`lib/Lazysite/Auth/Verify.pm`) does the same for the groups file. A write through `_write_json_atomic` or the users tool's `write_groups` empties it; a read that failed is never kept; a second hold dies (no nesting). `users-page`, `users-detail` and the keys list in `tools/lazysite-users.pl` open one for the rows of the one request. `settings-get` and every credential door do not. The held settings and group settings are handed out, not copied, and the rows only read them (`_groups_membership` hands out a copy).
: SM1636. `_effective_hosts` (`lib/Lazysite/Auth/DomainAccess.pm`) and the processor's copy `_domain_eff` (`lazysite-processor/acl.pm`) take the hosts in `sort keys` order, so an account's scopes come in one order in every process; the same set of scopes.
: SM1646. `starter/manager/users.md`, the page script: rows are merged by account name, a next page is not asked for while a load is out, an answer for a request no longer the latest is dropped, and the list ends when an answer brings no new account or no `next_cursor`. `_accounts_page` in `tools/lazysite-users.pl` has a comment stating the order; the server's answers are unchanged.
: SM1634 and SM1635. Records only: `docs/RELIABILITY.md` gains three rows of the 19 December restore rehearsal and `docs/MANUAL-CHECKS.md` a card-payment section. No file a site runs. Whitespace only: `tools/lazysite-check.pl` has two lines re-aligned (`my @ds = stat $DOC;` and the `$foreign` line) and `lib/Lazysite/Manager/Extensions.pm` one (`account_email`), beside the changes named in their own entries.

threat delta
: SM1628: none in what is read or who may read it; a long-lived process does not hold the stores, as the hold ends with the request's rows (`undef $hold` or the end of the block) and is a package variable the users tool alone opens (`t/lint/1035`). SM1636: none; the order of a list. SM1646: none; the page script only.

controls
: SM1628: `t/unit/users/1628` (counts the opens, compares every row with `settings-get`, covers an absent, unreadable, undecodable and not-an-object store, and takes a digest of both held structures before and after each action's rows), `1629` (a write inside a hold empties it), `t/lint/1035` (only the users tool opens a hold), `1617` (the count at migration size). SM1636: `t/unit/lib/1636` (twelve separate processes, each with its own hash seed, give the same list for an account granted eight domains and one pinned to eight; the processor's copy orders its hosts the same way). SM1646: `t/unit/users/1646` (683 accounts, every account once through the tool and the manager door for three kinds of caller; cursors at and past the end) and `1647` (the page script in node, with the races).

residual risk
: SM1628: the held structures are shared with the rows' code, which must not change them; the digest test is the control, and the filing has no review record; from its known limits, a list is a snapshot taken at the first read after the heal, so a change by another process during the list is not seen in it, and `lazysite.conf` is still read once per row (150 reads, 0.009 s for the page). SM1636: whether any reader acts on the order was not surveyed (the filing: the readers it met test membership). SM1646, from its review, left: an account opened with `?user=` and then deleted by someone else stays drawn until a reload, so the count can read one above the total; a server that answers a cursor with accounts the page already holds ends the list; a reload asks for at most 500 accounts; if an answer to "Show more accounts" never comes the button does nothing until a reload or a new find text; the guard that keeps the total at or above the rows held has no test of its own; the server's position cursor is unchanged, so a list that changes between two pages can skip or repeat an account at the seam (the page merges by name, so a repeat is not shown twice).

ADR 0007 trigger
: Does not fire for any of the five: no new external interface, authentication method, dependency or restricted data. Settings and group data held for the length of one request (SM1628) is the nearest, and the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-27 - SM1662 step 2 (0.17.23, PENDING): a caller with no account may call a tool an extension declares public

Assessment drafted by the developer agent (SM1662); awaiting the release manager's confirmation. A change to what an unauthenticated request may do at the MCP door: `lazysite-mcp.pl` (`_public_call` and its helpers), a new module `lib/Lazysite/PublicCalls.pm`, `lib/Lazysite/Extensions/Declared.pm` (`action_enabled`) and, for the discovery document, `lazysite-processor/output.pm` (`_ai_partner_doc`). Off unless the operator sets `mcp_public` (in `lazysite.conf` or, from SM1686, on the manager's Config page). The specification is the filing's section of 27 December 2026 (C2, C3, C4, C8); the rulings of 25 and 27 December 2026 are the filing's account.

what changed
: SM1662. The switch `mcp_public` (default off, read as `mcp_enabled` is; set, from SM1686, on the manager's Config page or by `config-set`, under the same capability as `mcp_enabled`, and in `lazysite.conf` as before). With it off every answer of the door is what it was, and `t/unit/mcp/1675-the-door-with-the-public-switch-off-answers-as-before.t` holds thirty-two answers whole. With it on, `tools/list` with no `Authorization` header lists the two introspection tools and every tool whose row is `PUBLIC` and whose extension is on, with its real description; and `tools/call` with no header, naming such a tool, runs it as the public caller.
: The rule that makes a caller public is one fact, `_auth_header_sent`: neither `HTTP_AUTHORIZATION` nor `REDIRECT_HTTP_AUTHORIZATION` holds anything. A header that was sent and does not verify (a bad token, `Basic`, `Bearer` and garbage, a bare `0`) answers the `401` of today and is never run as public. A name that is not public, a public tool of an extension that is off and a name that does not exist answer the same `401`, whole, so the difference tells a caller nothing (SM521). A verified account calling a public tool is on the path it has always had and is not counted.
: The handler is handed `user => ''`, `caps => {}`, `groups => []`, `reach => {}`, `public => 1`, the request address and the channel `mcp`; `setup_context('')` is called, so the site's roots and an empty actor are set on every manager module and the access module has `DOCROOT`, an empty user and `token_auth` (so `_is_operator` and `may_read_any_rule` answer 0 for it, as for an account with no grant), and its groups are none; no account's settings are loaded and the users tool is not run. The data and file globals are set to a confined caller that reaches no domain. Before the run: an `instance_wide` row is refused, the maintenance answer is given (no capability is held), and the call is counted and may be refused for its rate; arguments are validated after the count, so a call with bad arguments spends the budget. A tool whose run dies answers `Tool error` and logs the tool and no error; a handler that dies answers `cannot run now` with no reason, and the loader's WARN for a public call names the extension and function and carries no death text. A public tool is listed and callable only when `Hooks::hook_ready` (the checks `call_hook` makes before it loads anything: extension on, what it requires on, installed, index current, module its own) says it would run; any other state is the same `401` as a name that does not exist, and a public call that cannot run logs the reason, no argument. `params` that is not an object is refused with `-32602` for every method, before any credential is looked at, and nothing of it is logged.
: C4. `Lazysite::PublicCalls::charge` counts the public calls of the last hour for the address and for the site, by class (a tool whose annotation is not read-only is a write, a sensitive write included), and refuses through `Lazysite::Egress::within_caps`. Defaults 10 and 200 a write, 120 and 2000 a read, settable (in `lazysite.conf`, or from SM1686 on the Config page and by `config-set`, which refuse any other value) as `mcp_public_write_per_address_hour`, `mcp_public_write_per_hour`, `mcp_public_read_per_address_hour` and `mcp_public_read_per_hour`, whole numbers from 1 to 100000 (anything else takes the default, said in the log once an hour). An IPv6 address is counted by its /64. The count is `lazysite/logs/public-calls.tsv`, with a sidecar lock `lazysite/logs/.public-calls.tsv.lock`; the count and the record are made in one hold of the lock; a call past an hour is dropped whenever the file is written; a refused call is not recorded, and a refusal leaves at most one mark for an address, class and hour, and at most 500 marks an hour. A counter that cannot be opened, read (a read error part way through refuses, it is not the end of the file) or that holds a line that is not a record, or is larger than 16 MiB, refuses the call with kind `cannot-tell`; a last line with no newline is a cut-short write, dropped, and the file is written whole again. The lock is waited for ten seconds, and a call that cannot have it is refused as `busy`, retryable. What the counter's trouble writes to the log is written once an hour (`public-calls-logged.tsv`).
: The refusal is a JSON-RPC error with `data.kind` `rate`, `retryable` true and `retry_after`. A call that reaches the count writes one audit line (`public-call`, the tool, the address, `ok` or `fail`, origin `mcp`; the detail of a failure is the refusal's kind, or `invalid arguments`); a limit refusal is written once for an address, class and hour with the setting to raise, and a count that cannot be taken once an hour. A call refused for maintenance, for `instance_wide` or for arguments that are not an object is neither counted nor audited, and with `audit_trail: off` none is written. No argument value is written to the audit log or to the error log by the door.
: C8. A handler's refusal that carries `retryable` of 0 or 1 is marked as it says (`_handler_retryable`, `_tool_answer`); without one, or with another value, the door's rule by kind stands. It names no extension and applies to the account path too.
: `/.well-known/ai-partner` gains `public_tools`, true only when `mcp_enabled` and `mcp_public` are both on, read as its other flags are (the processor loads nothing of the `Lazysite::` tree). `initialize` instructions and `modes.mcp` say, when the switch is on, that a request with no credential at all is shown the public tools and may call them; with it off their text is as it was.

threat delta
: A new way for a caller with no account and no token to cause a handler to run, when the operator turns it on and an extension declares a `PUBLIC` row; no shipped extension declares one. What such a caller reaches is exactly what its handler does for `user => ''` and `public => 1`: the door adds no rule of its own about what is public. A new writer of a file under `logs/` by the web process, bounded as above. The rate limit is by the request address, which behind a front proxy is the visitor's only when `trusted_proxies` names the proxy (`Lazysite::Util::request_address`); where it does not, every visitor shares one address and one count. A visitor can spend the site's whole hourly budget (200 writes, 2000 reads by default) and so keep others out until it passes; the counts are what bound it.
: The handler's own answer reaches the caller as it gives it (its `error` text, its fields); the door removes only `audit_target`. A handler for a public tool must not put in an answer what a caller may not see.

controls
: `t/unit/mcp/1662-a-caller-with-no-account-may-call-a-public-tool.t`, `t/unit/mcp/1675-the-door-with-the-public-switch-off-answers-as-before.t`, `t/unit/lib/1662-the-public-call-counter-counts-by-hour-and-fails-closed.t`, `t/unit/lib/1676-a-log-line-holds-one-line-per-event-whatever-its-values-carry.t`. The 401 rule (a header sent is never public) is held for ten header values and for the redirect variable; the three 401s are compared whole; the context the handler saw is shown; the counter is shown failing closed (a directory in its place, a line that is not a record, a logs path that is a file) and under eight processes at one moment against a limit of three. Lint 23 classes a `PUBLIC` row by its `public_reason`, held to the length of an `always_reason`; lint 1037 (step 1) holds each `PUBLIC` row to a title, a reason and no `method`.

residual risk
: The count is by address, and the address is only as true as `trusted_proxies`: with none set, `Lazysite::Util::request_address` believes `X-Forwarded-For` from any private peer (10/8, 172.16/12, 192.168/16) and ignores it from a public one, so a site whose web server reaches the engine from a private address that is not its proxy must set `trusted_proxies`, or the per-address limit can be evaded and only the site limit holds. The limits are the operator's, with defaults the owner ruled for writes and the specification set for reads (the filing's point 1, not ruled). `audit_trail: off` also stops the `public-call` lines. A call refused for maintenance, for `instance_wide` or for arguments that are not an object, before the count, is not counted and not audited; the 503 is the answer an operator reads. For an account's call the handler's death text is in the loader's WARN, which can hold what the handler put in it; `log_event` now turns every control character in an extra's value into a space and cuts a value at 1000 characters, so a value cannot begin a line of its own in the error log or the syslog copy. `C6` and `C7` (scopes, registration limits) are not built.

ADR 0007 trigger
: A reader could take `new-external-interface` to fire: a way for an unauthenticated caller to reach an extension's handler through an interface that required a credential before. Against that, the interface (the MCP endpoint) exists, the way in is off by default, and the specification names it. Whether it fires is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-28 - SM1662 step 3 (0.17.23, PENDING): the publictools extension answers a caller with no account what a visitor's browser would read

Assessment drafted by the developer agent (SM1662); awaiting the release manager's confirmation. A new shipped extension, `extensions/publictools.pl` with its payload `extensions/publictools/lib/Lazysite/Publictools/` (`Actions`, `Child`, `Config`). A contract extension: off until an operator lists it. Its five tools are `PUBLIC` rows, so a caller with no credential reaches them only when `mcp_public` is also on (step 2). Core is unchanged.

what changed
: Five read tools, answered for every caller as a visitor with no account is answered. `publictools_search` and `publictools_read_page` run the site's own engine (`lazysite-processor.pl`, found by `Lazysite::Paths::find_processor`) as a child process with the request an anonymous browser would make: a GET of `/search-results?q=` or of `<page>.md` (the source alternate), no cookie, no `Authorization`, no forwarded identity, `REMOTE_ADDR` the address the door worked out. The child's environment is built from an allow-list (`PATH`, `PERL5LIB`, `TZ`, `TZDIR`, `LANG`, `LC_ALL`, `HTTP_HOST`, `SERVER_NAME`, `SERVER_PORT`, `HTTPS`, `REQUEST_SCHEME`, the logging switches, the cache and extension directories) and the request's own variables; it is a fresh hash, not the door's environment with names removed, so a variable the engine learns to read later is absent until it is added. List-form exec, no shell, the child in its own process group, killed with its group at the time limit or the output cap and reaped.
: Anything but a `200` is answered `not-found` with a fixed sentence and no reason, so a page that needs a sign-in, a group, a payment, an address or an ACL grant, a draft and an absent page are one answer, compared whole in the test. A read also requires the answer to be `text/markdown`. A redirect is not followed. `page` is validated before anything runs (site-relative, letters, digits and `_ ~ . / -`, no `..`, no dot segment, no scheme, host, query, control character or NUL, at most 200 characters, not ending `.md`, `.html` or `.url`) and becomes a request path for the child only, never a file path. `q` is at most 200 characters and 8 words with no control character, as the engine's own search holds it, and travels percent-encoded.
: `publictools_list_tables` and `publictools_read_table` use `Lazysite::Data::Access::may_read` with `{ user => '', groups => [] }` (what a page binding asks of a visitor) and, for a readable table, `resolve_binding` with the same identity, so `public: true`, a read list, the row condition (`where:`) and the dated-row window apply. A table whose descriptor will not load, a table that may not be read and a name that does not exist answer one `not-found`; the data extension must be on, as it must for a page binding. Rows carry the table's declared columns only, each cell cut at 500 characters, the answer at about 100,000 bytes, with `more` set when rows were left. `publictools_site` returns the organisation entry as `Lazysite::Data::StructuredData::organisation` builds it from the site's name, type, address, telephone, email and hours (the entry a page's JSON-LD carries) and `site_url`.
: Bounds, each a setting with a hard maximum, a value outside it a reported fault: the page text (20000 characters, at most 100000), rows (50, at most 200), the child's time (10 seconds, at most 30) and the bytes read from it (1024 KB, at most 4096). A child past its time is refused `unavailable` (retryable) and one past the output cap `too-large`, never read in part.
: The extension never reads the caller's account, groups or capabilities, so a verified account that calls a tool is answered as the public is (compared whole in the test, for an account that holds rights to the pages).

threat delta
: A caller with no account can make the server run one engine request, and read the result, per call, within the door's hourly limits (120 reads for an address, 2,000 for the site, by default). What the caller reads is what the web face returns to a browser with no cookie, and it can already be read by a person with a browser; the new thing is that an AI client can do it through the tool door with a structured answer and without a browser. The child costs a process and a page render (a `scan:` of up to `scan_limit` pages for a search); the time limit, the output cap and the hourly counts bound it. The engine's own request log, and a diagnostic line it writes for a refused page (for example a refusal by address, which names the request path), record the request as they record a browser's; the extension itself writes nothing, and the test shows a search term and a table name reach neither the error log, the syslog copy nor the audit log at the default level. The page path is validated to safe characters, so it cannot carry a line break.
: Search returns what the engine's own search page returns to a visitor with no account. A page whose only gate is `payment: required` is listed by that scan by its title, subtitle and date and with no text of its body, to every visitor, one who has paid included (SM1672, ruled 28 December 2026, "list, no excerpt"): the scan cuts no excerpt of a paid page and does not match its body, so a word only the body holds finds nothing and the match cannot show what the body holds. The scan has no payment check of its own and none was built, so a caller who has paid is shown no excerpt either. Reading the paid page answers `402` on the web and `not-found` here.

controls
: `t/unit/extensions/1677-the-public-tools-read-what-a-visitor-with-no-account-can-read.t` (real door, real engine, real table descriptors): a plain page is found and read with its date and author; a page with `auth`, one with `auth_groups`, one under an address rule, one under an ACL rule and a draft are absent from search and read as an absent page, compared whole; a `search: false` page is absent from search and open to read; the same calls by a verified account that holds rights to those pages are answered as the public is; identity variables set in the door's environment do not change an answer and the child's whole environment, from a stub engine, is on the allow-list; a list of page values and of search values are refused and run no child; tables not published, with a read list, absent, malformed or with the data extension off read as one absent table, and a published table is read with its limit, its more-exist mark and its row condition; a slow child is killed and a loud one refused; a search term, a page and a table name with a forged log line reach no log. Each of ten sabotages (the environment copied; the 200 test removed; the table test removed; the page check removed; the peer address changed; the kill removed; the cap removed; the account's name passed to the engine; the log line added; the unescape reading its key after the substitution) was seen red and restored.

residual risk
: The paid page is listed by title, subtitle, date and tags, which the author wrote for display and which a visitor can buy from; the page's address is listed too. Search reads the markup of the starter's `search-results` page (`<article class="search-result">`); a site that rewrites that page's result markup gets no hits, not a wrong answer. The engine's own logging of the child's request includes the validated page path. A page's prose is returned as authored (a Template Toolkit directive in it is text, not run), and a site that wrote a secret into the prose of a public page has published it; the tool reads, it does not judge. A table's `public: true` is the one marking, so a table published to visitors is published to the tool. Rate and audit are the door's (step 2), with the `trusted_proxies` point recorded there. Each call starts a child, so a site whose engine is slow is slow to the tool; the time limit bounds it.

ADR 0007 trigger
: A reader could take `new-external-interface` to fire, as for step 2: the way in is the MCP endpoint, already an interface, with the switch off by default. Whether it fires is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-28 - SM1662 step 4 (0.17.23, PENDING): the publictools extension submits a listed form for a caller with no account

Assessment drafted by the developer agent (SM1662); awaiting the release manager's confirmation. One more `PUBLIC` row in `extensions/publictools.pl`, `publictools_submit_form` (`mutates`, class write, not `sensitive`), with its code in `Lazysite::Publictools::Actions` and a POST mode in `Lazysite::Publictools::Child`. Core and the form handler (`extensions/form-handler.pl`) are unchanged.

what changed
: An anonymous caller (with `mcp_public` on and the extension on) can submit a form the operator listed in `publictools_forms` (`lazysite/publictools.conf`; names of letters, digits, `_` and `-`, at most 50, empty by default so nothing is offered). The tool makes the two requests a browser makes, as child processes with an environment built from the same allow-list as step 3 (plus `CONTENT_TYPE`, `CONTENT_LENGTH` and `HTTP_ACCEPT` for the POST): a GET of the rendered page through the site's own engine, from whose HTML it takes the form's hidden `_form`, `_page`, `_ts` and `_tk` and its action; then, once `_ts` is three seconds old (a sleep of at most four seconds in the worker), a POST of `application/x-www-form-urlencoded` to the form handler, found by `Lazysite::Extensions::locate`. The body is the four protocol fields as the page gave them, `_hp` empty and the caller's fields. No cookie, no `Authorization`, no forwarded header; `REMOTE_ADDR` is the address the door worked out.
: What narrows it, each held by `t/unit/extensions/1678`: `fields` is an object of at most 50 names matching `[A-Za-z0-9][A-Za-z0-9_.-]{0,63}`, so no name begins with an underscore (the honeypot, token, page and form name are the page's, not the caller's) and a name cannot carry a newline; each value is a text of at most 5000 characters with no control character other than tab and line breaks, the whole at most 50000 characters; a number, boolean, list or null is refused. A page that holds no engine form, or more than one, is refused; the form's action must be exactly `/cgi-bin/form-handler.pl` with method POST, so a page that names another path or host is refused before any POST. A form whose name is not listed, a page that needs a sign-in, a group, a payment, an address or an ACL grant, and an absent page are one `not-found` answer, compared whole in the test. With nothing listed no child runs.
: The handler applies every rule it applies to a browser: honeypot, token, maintenance, its rate limit for each form and address (`rate_limit`, default 5 an hour), the form's own validation, the spam assessment (a suspect submission is stored flagged, as for a browser), the confirmation hold for a form with `verify_field`, and delivery. A verified account that calls the tool sends no cookie, so it gets no rate-limit waiver and is not the delivery's actor. The answer is a small fixed set (`accepted`, `held`, and a refusal of kind `invalid`, `rate`, `maintenance` or `unavailable`), bounded to a short sentence, never the token, the handler's raw output, a header or a redirect target; the handler's JSON carries a sentence and no code, so the sentence is matched whole against the handler's own table (the test reads the table from the handler's source) and one that matches none is `unavailable` and not passed on. A POST that timed out is answered `unavailable` and not retryable, because it may have been delivered.

threat delta
: A caller with no account can now cause a form's delivery (a stored row, a notice, an email to the form's owner, a connector call, a confirmation message to an address the caller names) and no longer only a read. It is what a browser with no account already does through the same handler, with the same rules and the handler's own per-address limit, so the new thing is that an AI client does it without a browser and without a person's click; the operator's list decides which forms an AI may fill, and nothing is listed by default. The door's write limit (10 an address and 200 a site an hour, defaults) is charged before the tool runs and bounds how many submissions and how many held workers. Each submission holds one worker for about three seconds and starts two child processes. The confirmation hold lets a caller make the site send one message to an address the caller names, as a browser can; the handler's own cooldown and per-address cap for it apply. The engine's and the handler's own logs record the request as they record a browser's; the extension writes nothing, and the test shows a field value with a forged log line reaches neither the error log, the syslog copy nor the audit log at the default level (the handler's audit line names the form and the address, never a field).

controls
: `t/unit/extensions/1678-a-visitors-ai-submits-a-listed-form-as-a-browser-would.t` (real door, real engine and real form handler, a stub engine and a stub handler where the child itself is under test): nothing listed refuses and no child runs, a listed form is stored where a browser's is with the caller's fields and no actor after the three seconds wait; a form not listed answers as an absent page, compared whole; the form's validation names the field; `_hp`, `_form`, `_ts`, `_tk`, `_page` and any other underscore name are refused before a child runs; the form's own rate limit refuses the next submission from an address with `retry_after` and a verified account is refused alike; the door's write limit refuses before a child; a `verify_field` form answers `held` with a hold and a message and delivers nothing; a gated page, and a site in maintenance, are refused before a POST; the stub handler's environment is on the allow-list with no cookie and no identity variable and its body is exactly the protocol fields and the caller's; two forms, none, and an action that is another path, host or scheme are refused with no POST; every sentence of the handler's table maps to its decided kind; a handler past its time limit is not told to be retried; a forged log line reaches no log; with the extension off the tool is the door's `401`. Four sabotages (the underscore names admitted; the action check removed; the wait removed; every handler answer taken as accepted) were seen red and restored.

residual risk
: Whoever lists a form accepts that an AI may fill it at the handler's own limits: a form with a weak rate limit (`rate_limit: off`) is limited only by the door's write limit. A form whose delivery sends mail to the submitter can be made to send one message to any address the caller names; the handler's confirmation hold and caps are what bound it. The `held` answer says a message was sent, as a browser's page says. The tool does not send a form's other hidden fields or any file. The sentence match is held to the handler's table by the test; a handler sentence added later that is not in the tool's list is answered `unavailable` until the list learns it. The handler's maintenance refusal is reached only when maintenance begins between the door's check and the handler's, because the door refuses a public call in maintenance first.

ADR 0007 trigger
: As step 2 and 3: the way in is the MCP endpoint, already an interface, with the switch off by default and the extension off by default. Whether `new-external-interface` fires is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-28 - SM1662 step 6 (0.17.23, PENDING): the publictools extension tells a caller with no account the fields of a listed form

Assessment drafted by the developer agent (SM1662); awaiting the release manager's confirmation. One more `PUBLIC` row in `extensions/publictools.pl`, `publictools_form_fields` (a read, not `sensitive`), with its code in `Lazysite::Publictools::Actions`. Core, the form handler and the engine are unchanged. The front of `publictools_submit_form` is now one function, `_open_form`, which both tools call.

what changed
: An anonymous caller (with `mcp_public` on and the extension on) can ask for the fields of a form the operator listed in `publictools_forms`. The tool opens the form exactly as the submit tool does (the page fetched as an anonymous browser, the single engine form, its listing, its own action, a valid token, the form handler switched on) and, where submit answers `not-found`, `no-form`, `several-forms` or `unavailable`, answers the same word for word. It then lists the fields the fetched page's own form shows (the page is the authority for what is listed: names, labels, choices), and adds the limits from `lazysite/forms/<form>.rules` (the file the engine writes at render and the handler validates against) only when the file agrees. The file is used only when every name it holds equals every name the page form carries (hidden, file and underscore names too, the engine's protocol fields and the buttons apart; a name repeated on either side is a difference), when the fields a visitor fills are the same set, when for each chooser its choices equal the option values the page shows, in the same order, when its `page` is the one source the engine serves the address from (`/x` is `x.md` alone) and its `page_root` is the content root of the host asked for. Two pages, or two hosts, that carry one form name share the file (SM1678), so a file written by another source or another content root, or one that differs from the page in a field name or a choice, is not used and the page's own fields are listed with no limits (`rules_declared` false), each chooser with its option values from the page. A field that is in the file but not on the page is never listed. It rests on two things: the engine records `page` and `page_root` from the source it rendered (`_form_page_rel`), and the tool reads the host's content root as the engine does, a marked copy of the engine's reading that `t/unit/extensions/1695` holds to the engine for the primary host, a declared alias with a root of its own, an undeclared host and a base `content_root`. A page whose form block differs by who views it (the engine writes the rules file once per block rendered, the last block wins) can no longer show a hidden block's fields or choices, because the page decides what is listed; the residue is stated under residual risk. The page is read in one pass that never looks back, and the same read now serves `publictools_submit_form`. It follows the browser's rules for tag names (a name ends only at white space, `/` or `>`, so `<input_` is not `<input>` and `</form.x>` does not close a form), comments, raw text elements and scripts, not the whole of the browser's parser: white space is the HTML white space and nothing else (tab, line feed, form feed, carriage return and space; a vertical tab is none of them, so `</title\x0B>` does not end a title and `<script\x0B>` is no script), a tag is read one attribute at a time, each step one pattern with no repeated group, and only the kept ones (form, input, select, option, textarea, label, and a span inside a label) have their attributes read, with a quote-aware scanner; a comment, a `<template>` and the content of `<script>` (with the HTML rule for escaped script data, so `<!--<script></script>x-->` is all script, and `-->` or the `>` of `<!-->` returns to script data from either escaped state), `<style>`, `<noscript>`, `<textarea>`, `<title>`, `<xmp>`, `<iframe>`, `<noembed>` and `<noframes>` (each to its own end tag) and of `<plaintext>` (to the end of the page) make no field and no form. Known differences from a browser: a comment ended by `--!>` (a browser ends it there, the scan reads on to the next `-->`, so a form after it is not seen), a control character after a tag name, named entities beyond the five (`&amp; &lt; &gt; &quot; &apos;`) and numeric ones, foreign content such as `svg` and `math`, and a form inside a select or a frameset. Every difference found errs toward no form, or toward the form 0.17.23 would pick, or, where the scan stops early, toward the fixed unavailable answer. The form is not kept as tokens: the model of its fields is built as each kept tag is read, holding at most 500 fields, 2,000 names, 1,000 choices to a chooser and 20,000 in all, 2,000 labels and two forms (the scan still goes to the form's end, to find the protocol fields, the action and a second form). Every one of these bounds does the same when it is passed, and none drops anything silently: the form is marked, the rules file is not used for it, it is listed from its page alone and the answer says `truncated` (a chooser cut at its 1,000 choices also says `choices_truncated`); past the field bound the first 50 are listed as always; past the name bound the fields after it are still listed; a label lost past the label bound leaves its field listed with the answer truncated. Memory: no pattern repeats a group over a tag (a tag is read an attribute at a time), and the growth of the process on a 4 MB page is the longest value the scan keeps or captures (about 3.9 MB for one 4 MB quoted value, under 1 MB for every other input below; the whole-process peak seen was 28.5 MB) for each of six hostile inputs (one tag of ` x`, of `=`, of `a<b ` or of attribute soup that closes late, a closed form of 200,000 inputs, a closed select of 260,000 options), held by `t/unit/extensions/1694` at 64 MB; before it was 837 MB and 856 MB for the last two tag inputs (the first two ran past a 1 GB limit), 90 MB for the closed form and 118 MB for the closed select. There is no bound on a form's size beyond the page's own (`publictools_output_kb`, at most 4096 KB), so no bound can refuse a form 0.17.23 accepted because of its size, and there is no bound on a tag (an earlier 8192-byte bound could: the engine writes a form block's `value`, `placeholder`, `pattern` and option text into a tag with no length limit of its own, and a layout can add long attributes, so an engine-rendered form 0.17.23 accepted could hold a longer tag). A scan that stops before the end of the page (a tag that does not end, a quote that never closes, a comment, a bogus comment or a raw text element with no end) has read only part of what a browser reads, so the page is unreadable: the listing and the submission both refuse with the fixed unavailable answer, whatever forms were seen before it (`<plaintext>` is the browser's own rule, and the forms before it are kept). That can refuse a form 0.17.23 accepted, one on a page that ends inside a comment or raw text element. The scan runs on the page as bytes (a string of characters made it quadratic) and decodes each value it keeps. Against 0.17.23, `publictools_submit_form` now reads unquoted and uppercase attributes, no longer picks a form inside a comment, template, script, noscript, textarea, title, xmp, iframe, noembed or noframes, and drops a form that is never closed; a form past 500,000 characters is still read. Cost on 1 MB of hostile input is under 1 s of CPU. The tool lists at most 50 fields and at most 60,000 bytes of answer, counted in UTF-8 bytes on one copy of the answer (the reply carries it twice, as text and as structured content, so up to about 120,000 bytes go out), and an `<option>` with no `value` attribute is not listed on the page alone (the page cannot say what a browser would send for it): name, label, type, choices (at most 30, each at most 100 characters, left out and flagged when cleaning would alter one) and, where the file agrees, required, `max_length`, `min`, `max`, `pattern`, `multiple` and `quantities`. It sends no POST, makes no wait and keeps nothing.

threat delta
: An anonymous caller now learns, for a listed form, its field names, labels, types and the choices of a chooser, all taken from the page the caller can already read with `publictools_read_page` or a browser, and the limits the handler applies to that form: whether required, type, length, minimum and maximum, pattern, multiple and quantities. The limits are the handler's for that form, not the page's markup, and are new to a caller who has not tried submitting; the residue below says when they could come from a block the caller is not shown. `multiple` and `quantities` are stated for a checklist; `publictools_submit_form` sends one text for each field, so a caller sends a checklist as one text with the ticked options joined by `; `, and under `quantities` each followed by `=N` (`Red=2; Green=1`), which the handler accepts (`value_is_offered`; held by `t/unit/extensions/1694`). They come as a structured list. The rules file is read only inside the extension's process; `lazysite/forms/` stays denied to the web. It is never listed: the protocol fields, the honeypot, the token, a hidden or a file field, a name beginning with an underscore, and every key of the form's conf (delivery targets and addresses, mail and acknowledgement templates, rate limit, spam settings, `verify_field` and its templates, the form secret). A form that is not listed, a gated page and an absent page remain one `not-found`, compared whole in the test.

controls
: `t/unit/extensions/1694-a-visitors-ai-reads-a-forms-fields-before-it-submits.t` (real door, engine and handler: the list, a submission built from it accepted and one breaking a listed limit refused for that field, byte for byte parity with submit for each refusal, no conf value, protocol field or secret anywhere in the whole serialised answer, a closed key set, bounds, a verified account answered as the public, the read limit, no wait, no logging of an argument, the extension off giving the ordinary 401). It adds no write, no child process beyond the one page fetch submit also makes, and no setting.

residual risk
: A page that carries two same-named form blocks on one page with the same field names and choices, one hidden from the anonymous viewer, could still give the hidden block's required, type, length, least, most, pattern, multiple or quantities for a field the page shows (the engine's last render wins in the shared file). That is the whole residue; the sentence that follows is its detail. It could give the hidden block's required, type, length, minimum, maximum, pattern, multiple or quantities for a field the page shows, because the engine's last render wins in the shared file. Names, labels and choices cannot leak this way. Closing it was judged not cheap or reliable and is left: the file carries no sign of more than one block, and counting `:::form` blocks in the page source needs a second child request (the source alternate may be off) and would miss blocks that arrive through an include, a component or a layout. A site that puts a secret or a private note in a field's `pattern` or a chooser's options publishes it to every caller, as it already does in the page; the tool does not make that worse. A form with no rules file (a page not yet rendered since the upgrade) is listed from its page alone and enforces nothing at the handler, as before.

ADR 0007 trigger
: None beyond step 3: the way in is the MCP endpoint, already an interface; no new store or egress. The release manager confirms.

verdict
: awaiting the release manager's confirmation.

### 2026-12-28 - SM1662 step 5 (0.17.23, PENDING): an OAuth token's scope is stored and checked at the MCP door, and client registration is bounded

Assessment drafted by the developer agent (SM1662); awaiting the release manager's confirmation. Changes the OAuth server (`lazysite-oauth.pl`, `Lazysite::Auth::OAuth`) and the MCP door's authorisation (`lazysite-mcp.pl`). It adds a narrower token and bounds an unauthenticated write to the OAuth store.

what changed
: The authorisation request may ask for `mcp`, `public:read` or `public:write`. None asked is `mcp`; a space-separated list of known scopes is granted as its widest; anything else is `invalid_scope`, answered by a redirect to the client's registered address once the client and address are known good. The code, token and refresh record carry the scope; a refresh keeps it and a `scope` on a refresh that is not the grant's own is `invalid_scope` and does not spend the refresh token. A record with no `scope` is `mcp` (stores are not rewritten); a record that has a scope that is not one of the three is no access (a code redeems nothing, a token and its refresh token are refused, the door answers the 401 of an unknown token). At the door a `public:*` token is not an account's: `tools/list` shows it the public tools of extensions that are on (for `public:read`, those that do not mutate and are not sensitive) and the two introspection tools, whose answer names the scope and what it may call and nothing of the account; `tools/call` runs a covered public tool through the public caller's own path (`_public_call`: no user, no capabilities, no groups, no reach, `public` set, the request address, the same hourly counts and the same `public-call` audit line) and refuses every other name with one fixed answer (code -32002, kind `scope`, not retryable) that names the scope the token holds and is byte-identical for a tool that exists and is not public, one that does not exist, a public one the scope does not cover and any tool with `mcp_public` off. `Lazysite::Auth::OAuth::validate_token` answers for scope `mcp` only; the door asks `validate_token_scope`. Registration: a redirect address must be https with a host or http on `127.0.0.1`, `[::1]` or `localhost`, printable ASCII, at most 512 characters, no fragment, no user information, at most five a client; a client name at most 100 characters with no control character; a body at most 16 KiB; at most `oauth_register_per_address_hour` registrations an hour from an address (default 10, at most 100; an IPv6 address by its /64) and `oauth_register_total` clients (default 500, at most 5000), counted and written under one lock on the store, a count that cannot be taken refusing and leaving the store unwritten; at the total, a client with the marks this change writes that never completed an authorisation and is older than `oauth_register_unused_days` (7) is pruned first.

threat delta
: A token that reaches only the public tools now exists, so a platform that insists on a credential can be given one that cannot be used as the account it was issued for: the narrower scope must not widen. The ways it could are held by tests: `validate_token` is the one function that turns a token into an account and it refuses `public:*`; the control API, WebDAV and the sign-in CGI read no OAuth token at all and answer a `public:*` token as a bad credential; at the door a `public:*` token's call never reaches the account's capability, group, reach or scope code; a refresh cannot widen. Registration was unbounded and wrote the store for any caller; it is now bounded in shape, rate and total, and a refusal writes at most one audit line an hour for an address (kept as a mark in the store, held to 200) with no text the client sent.

controls
: `t/unit/oauth/06` (the whole flow with no scope and with `scope=mcp` against golden answers captured before the change, and a store written by the earlier code), `07` (the scope parameter, the records, refresh, a tampered record, the Keys list, the metadata, a forged log line), `08` (each redirect shape, the name bounds, the per-address and total bounds, pruning, the count that cannot be read, the audit lines), `09` (each program that reads an Authorization header refuses a `public:*` token) and `t/unit/mcp/1676` (what each scope lists, calls and is refused; the whole-answer equality of the refusals; the public context; the hourly limit shared with the anonymous caller; `mcp_public` off; introspection; a tampered scope; an account that is gone).

residual risk
: A client from before this change is never pruned (a token does not name its client, so a grant cannot be traced back to it), so a site that already holds 500 of them refuses new registrations until the setting is raised or the operator removes them. A native application that registers a custom-scheme redirect address (for example `cursor://`) is refused by the specification of C7. A narrower scope on a refresh is refused, not honoured. The store's other writers (code, token, refresh) do not take the lock the registration count uses; a registration and a token issue at one moment can lose one write, as before. A `public:*` token's account must still be a live partner at each call.

ADR 0007 trigger
: The way in is the existing OAuth and MCP endpoints, with no new interface. Whether `new-external-interface` fires is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-28 - SM1673 (0.17.23, PENDING): a form's time token is bound to its form and its page

Assessment drafted by the developer agent (SM1673); awaiting the release manager's confirmation. Changes `extensions/form-handler.pl` (`check_timestamp`, `form_token`, the first-run record) and `lazysite-processor/output.pm` (`_form_token`, where the token is made for each response). No new interface and no new network access.

what changed
: `_tk` was an HMAC of `_ts` alone under the site's form secret. It is now an HMAC over `lazysite-form-token`, a NUL, `v2` and a NUL, then the stamp, the form name and the page, each written as a four byte length and its bytes, so one value cannot be read as part of another; the handler compares in constant time against the `_form` and `_page` it received. A token of the old kind is accepted only for a stamp earlier than the moment the new handler first ran on the site, recorded once in `lazysite/forms/.token-binding-since` (written under a temporary name and linked into place, mode 0660); a record that cannot be read or written refuses old tokens. Old tokens are also taken only while the present time is no later than that moment plus the form's window (7200 seconds when the window is 0, which turns the age ceiling off), so they stop working one window (two hours by default) after the first run. A page cached before the upgrade gets bound tokens from its first response after it.
: The ruling of the same day that followed asked that the handler also refuse when its extension is off. `install.pl` lists `extensions/form-handler.pl` under `extensions:` in `lazysite.conf` once (the step `form-handler-on`, on install and on the first upgrade, in every mode, as it does for `login-rate-limit.pl`) and `starter/lazysite.conf.example` lists it; the handler reads that list as the engine does and, when it is not listed, answers every request `404 Not Found` before it reads the body, the query string or any form configuration, and changes nothing. `publictools_submit_form` answers as for an absent page and makes no POST. An operator who removes the line has switched the site's forms off, and the next upgrade does not put it back.

threat delta
: Before, a token from any public page, got by one GET, was good for any form's name for the window, so a form that sits only on a gated page (a sign-in, a payment, an address rule) could be posted to by anyone who knew its name. Now a token is good only for the form and page it was made for, and is made only in a response to a request for that page, so a gated page's form needs the gate met to get one. The handler's other checks (honeypot, rate limit, validation, spam assessment, confirmation hold) are unchanged. For one window after the upgrade the old kind is still accepted for stamps before the record, so the weakness remains for that long for a token that existed before the upgrade, and no token of the old kind can be made after it without the secret.

controls
: `t/unit/forms/1693` (not listed, no conf, another extension listed, or the name only in a comment: a POST and the confirmation link answer 404 and nothing is stored, rate counted or recorded; listed: it works; the manager lists and switches it), `t/tools/03-install-pl.t` (listed once on install and on the first upgrade, a removed line stays removed) and `t/unit/extensions/1678` (handler off: not-found, no POST), besides `t/unit/forms/1690-a-form-token-is-bound-to-its-form-and-page.t`: the render's token is the handler's own of the stamp, form and page, from the cache too; a token for form F on page A is accepted for F on A and refused for form G, for F on page B and with no page; an old-kind token before the record is accepted, at or after it refused, and refused with the record unreadable or not a time; the record is written once. Sabotage seen red and restored (recorded in the filing).

residual risk
: A token is still good for several posts inside its window, within the form's rate limit, and can be passed from a visitor who met a page's gate to one who did not, until it expires. A site whose conf cannot be written by the installer has no line until a later upgrade lists it, and its forms answer not found meanwhile; a full restore runs the one-time steps, so a full backup from before the step is listed on restore. The handler's not-found answer is a plain 404, not the site's own 404 page. An old-kind token is taken only if its stamp lies within the form's window (7200 seconds when it is 0) before the record and the present is no later than the record plus that window, so a form that widened `timestamp_window` keeps them that much longer, and a first run with a window of 0 does not take a token of any age.

ADR 0007 trigger
: None: no new interface, data store or egress; one small file in an existing store. The release manager confirms.

verdict
: awaiting the release manager's confirmation.

### 2026-12-28 - SM1676 (0.17.23, PENDING): the form handler's redirect after a post is refused for a value a browser reads as another host

Assessment drafted by the developer agent (SM1676, found while verifying SM1673; the behaviour is as old as SM415); awaiting the release manager's confirmation. Changes `extensions/form-handler.pl` only (the check on `_page`, and the character class of the confirmation link's path). No new interface and no new network access.

what changed
: A post made without JavaScript is answered `303 See Other` with `Location: <_page>?form=<form>&outcome=<code>`, a refusal included. `_page` was taken when it began with one `/` and not two, held no CR or LF and was at most 500 characters. It is now refused for a redirect when it also holds a backslash or any control character (C0 or DEL); the answer is then the one for a post that names no page, the JSON answer, with no `Location`. The path the confirmation link redirects to (`verify_done`, set by the operator) already refused a backslash and any space; it refuses a control character as well.

threat delta
: A browser reads `/\evil.example` as `//evil.example` and removes a tab or newline from a URL wherever it stands, so a `_page` of `/\evil.example`, or a slash, a tab and `/evil.example`, sent the visitor's browser to another host from an address of this site. The handler is public, reads no identity and the redirect carries nothing of the visitor's, so the harm was the redirect itself (a link on this site that ends on another, and a form on another site that posts here to make it). Now such a value is not redirected to. Nothing is removed that a page's own path could hold: a space, a `%` sequence and any other printable character are as they were.

controls
: `t/unit/forms/1692-a-refused-post-redirects-only-to-a-path-a-browser-reads-as-one.t` posts, as a browser does, a plain page (303 back to it) and a path with a space (as before), a backslash after the slash and further in, a tab between the slashes and after the first, a vertical tab, an escape, a NUL and a DEL (no `Location`, the JSON refusal), and the values refused before (two slashes, a line break, no slash, a scheme), and runs the handler's own confirmation-path sub on a plain path and on control characters, a backslash, a space and two slashes. It fails on the code before the change at the first backslash. A sabotage (the backslash taken out of the refusal) was seen red and restored.

residual risk
: A value with a `#` or `?` makes the outcome part of the fragment or query of the visitor's own page, not another host. A refused value gets the JSON answer, so the form's page does not show the outcome banner for it, as for a post with no page.

ADR 0007 trigger
: None: no new interface, data store or egress. The release manager confirms.

verdict
: awaiting the release manager's confirmation.

### 2026-12-28 - SM1677 step 1 (0.17.24, PENDING): the manager offers the address profiles as a list wherever it names one, and one new read action gives the names to a holder of any capability whose page names a profile

Assessment drafted by the developer agent (SM1677); awaiting the release manager's confirmation. Changes manager pages (Config, Files, Groups, Handlers, an extension's settings), the shared manager layout, one extension descriptor (`extensions/bad-url-blocker.pl`), the handler field check (`Lazysite::Handlers`) and the manager API (one new action, `address-profile-names`). The address-profile store, every rule that names a profile and every server-side check of a name are unchanged.

what changed
: Every control that names an address profile is drawn by one helper, `mgProfileSelect()`, from the profiles that exist, so a name is picked and not typed. What is saved is the value the text box held. The Files and Groups pages' two copies of the allow and deny rows are replaced by it. An extension can declare a field of type `address_profiles`; the blocker's `bad_url_exempt` does. A handler field's profile name is checked by `Lazysite::Auth::AddressProfiles::valid_name`, the store's rule, in place of a looser copy (capitals and dots were let through and could never name a profile). The new action `address-profile-names` answers `{ ok, names }` and nothing else, to the cookie door only, for a caller holding manage_users, manage_config, manage_content or manage_domains, or the capability of a handler type whose schema declares a field of type `address_profiles` (read from the type registry by field type, naming no extension; today that is the Odoo binding's own capability while that extension is on, and no built-in type), or the operator. A capability reaches the names only if it can edit a setting that names a profile; manage_forms, manage_data, manage_connectors and manage_notifications reach them only through such a type. `kind` is no longer a declared parameter of `address-profile-set`; the dispatch still refuses a `kind` sent.

threat delta
: Information disclosure, narrowed in effect and widened in reach. The profile names were already given to a holder of manage_content or manage_domains (`principals`, `acl-get`) and, with counts, to a holder of manage_users (`address-profiles`). A holder of manage_config who held none of those can now read the names, and so can the holder of a handler capability whose type has an address-profile field. A name says that a network is called `office` or `vpn` and reveals no address, note, count or time; the entries stay with manage_users, and the confined caller of `address-profiles` is unchanged. The picker cannot name a profile that does not exist, so a mistyped name that the server would have refused is not offered; the server still refuses it. No write is added, and `address-profile-names` is no MCP tool and no token's. A value a page already holds that no profile carries is kept as it was and is refused by the server on the save that names it, as before.

controls
: `t/unit/extensions/2680` (a fixture handler type with an address-profile field lets its capability in while its extension is on, and takes it out when off; one without does not; each of manage_forms, manage_data, manage_connectors and manage_notifications alone is refused otherwise; a held name the store's rule refuses is refused naming the field and the name only), `t/unit/manager/2679` (the answer is the names and the one key `ok`, no address or note anywhere in it for the manager of config, the operator and a confined caller; an unreadable store is `cannot-tell` and not an empty list; the four fixed capabilities read, each dropped one is refused, and the operator is not asked; `kind` is not declared and still refused; the handler rule is the store's), `t/unit/extensions/73` (a handler field with a capital or a dot is refused), `t/unit/manager/2678` (the picker's shapes, what it saves, the Config keys, the blocker's field and a handler's field), `t/lint/2677` (every control that names a profile is the helper's, from one list), and the existing tests of the Files and Groups rows (`t/unit/manager/360`, `440`). `t/lint/14` and `98` hold the action's declaration (it decides for itself, with its reason).

residual risk
: A holder of manage_config alone learns what the site calls its address profiles. A site that names a profile after what it protects (`finance-office`) tells such a holder that it exists. The picker is checked in node with a stand-in document and not in a browser.

ADR 0007 trigger
: None: no new interface, sign-in method or dependency, and no new processing of restricted data. Whether `new-external-interface` fires for a new cookie-door read action is the release manager's to confirm.

verdict
: awaiting the release manager's confirmation.

### 2026-12-29 - SM1686 (0.17.24, PENDING): the manager sets the public switch and its four hourly limits

Assessment drafted by the developer agent (SM1686); awaiting the release manager's confirmation. Changes who can open the anonymous door of the MCP endpoint: `lib/Lazysite/Manager/Config.pm` (`action_config_read`, `action_config_set`), `lib/Lazysite/Extensions/Declared.pm` (`public_offer`, a read of the hook index), the manager's Config page `starter/manager/config.md`, and the message of `extensions/publictools.pl`. The owner ruled on 29 December 2026 that the manager sets it ("Manager sets it").

what changed
: `mcp_public` and `mcp_public_write_per_address_hour`, `mcp_public_write_per_hour`, `mcp_public_read_per_address_hour` and `mcp_public_read_per_hour` are listed by `config-read` and accepted by `config-set`, and shown on the Config page in a card of their own after the five door switches. They are in `%SERVICE_KEY` beside `mcp_enabled`, so setting any of the five needs the Services capability (`manage_services`) as well as `manage_config`, and nothing else is added: a token holding both may set them, as it may set `mcp_enabled`, and they are not cookie-only keys, as `mcp_enabled` is not. The switch takes the spellings the engine reads (`true`, `on`, `yes`, `1`, `enabled`; `false`, `off`, `no`, `0`, `disabled`) and is kept as `true` or `false`; any other value is refused, since the engine would read it as off. A limit takes what `Lazysite::PublicCalls::limits` takes, a whole number from 1 to 100000 with no leading zero, and anything else is refused at save naming that range; empty clears it to the default. The change is written to the audit trail as every `config-set` is (action `config-set`, the key as the target). The engine reads the switch and the limits from `lazysite.conf` on each request, so the change takes effect at once (`t/unit/mcp/1686`). A limit written by hand that the engine does not read (0, 100001, `abc`) is shown as written on the Config page while the engine uses the default; with two `mcp_public` lines the engine reads the first, as for `mcp_enabled`. A digit other than 0 to 9 (an Arabic-indic or a full-width one) is not a digit of a limit, on the save check or in the engine.

threat delta
: Who can open the anonymous door: an account, or a token, that holds both `manage_config` and `manage_services` can now switch on the door a caller with no account and no credential uses, which before needed a host account to edit the file. It is the same capability that can already turn MCP on (`mcp_enabled`) and WebDAV and the control API, so no holder gains a reach it had not; an AI acting through such a token can switch it on, as it can switch MCP on. What the open door offers is unchanged: only the tools an extension, switched on, declares public, counted by the hour.

controls
: `t/unit/manager/1686` (config-read lists the five; config-set sets each, refuses each bad value naming the range, refuses a caller without `manage_services`; the audit line), `t/unit/manager/134` (the service keys, named once), `t/unit/manager/1687` (the page), `t/unit/mcp/1686` (the real door opens and closes with the switch, the discovery document follows, a limit set by the manager is the limit the next call meets), `t/lint/18-config-key-parity.t`.

residual risk
: A holder of both capabilities can open the anonymous door and raise its limits to 100000 an hour; the address count is as true as `trusted_proxies`, as for SM1662. A token that can switch the door on cannot be stopped from doing so by `manage_config` alone: that is the Services capability's purpose.

ADR 0007 trigger
: None: no new interface, sign-in method or dependency, and no new processing of restricted data. The release manager confirms.

verdict
: awaiting the release manager's confirmation.
