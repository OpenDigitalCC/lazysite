# lazysite - Operator guide

For someone **running lazysite in production**. Install/first-run is in
[IMPLEMENTOR.md](IMPLEMENTOR.md) and the
[HestiaCP runbook](../installers/hestia/INSTALL-RUNBOOK.md); this is the
day-to-day runbook.

## Layout on disk (per site)

```
<docroot>/                      content (.md / .html cache / assets)
<cgibin>/                       the CGI scripts (provision's --cgibin; the
                                docroot's sibling cgi-bin unless named)
<docroot>/../lib/               the engine's modules (Lazysite::)
<docroot>/../extensions/           extensions (form-handler linked into <cgibin>)
<docroot>/../tools/             the site's tools
<docroot>/lazysite/             state - not web-served
  auth/      users, groups, user-settings.json, .secret, locks (2770)
  cache/     generated HTML
  logs/      application logs
  forms/     form configs + submissions (secrets denied to agents)
  layouts/   layouts + nested themes
  .install-state.json           per-file SHAs (upgrade tracking)
```

## Upgrading

On deb-managed hosts (`lazysite-common` installed - the packaged flow since
0.7.2), one site, **as the site user** (the CLI refuses to run `provision` or
a single-site `upgrade` as root - no root writes into site trees):

```bash
sudo -u <siteuser> lazysite upgrade --docroot <docroot>   # --cgibin from the registry
```

A Hestia host with only the release tarball uses one command, as root, from the
unpacked release (a new site is this one command, the first operator included -
see the runbook's first section):

```bash
sudo bash installers/hestia/lazysite-hestia-deploy.sh <user> <domain> [<stage>] [--sysop <name>] [--channel <c>]
sudo bash installers/hestia/lazysite-hestia-update-all.sh --list   # fleet preview
sudo bash installers/hestia/lazysite-hestia-update-all.sh          # fleet code+content
```

Hestia renders a vhost from its own copy of lazysite's templates, so a release that
changes a template reaches a site only after that copy is replaced and the vhost
rebuilt. The rollout's VHOST column says `rebuild` for each site still on an older
template. One command does both for every site (on a deb host,
`lazysite-hestia-domain rollout --rebuild`):

```bash
sudo bash installers/hestia/lazysite-hestia-update-all.sh --rebuild
```

It keeps each replaced copy beside the new one as `NAME.EXT.bak-TIMESTAMP`. The
release that makes the Hestia templates answer 404 for `/lazysite/` in every
spelling, where they answered 403 (SM1685), needs this once.

Upgrades preserve edited content (the seed/conffile model) and skip unwritable
files non-fatally.

**What the fleet rollout reports.** The quiet report (the default) is the table, the
summary and the deploy's own findings: a failure, a repair that needs a human, a probe
that found an exposure or could not run, a step refused permission (one line per cause,
naming the directory, its owner and "run the upgrade again as root or as OWNER"), a
site whose root did not answer, and a `lazysite check` finding that has CHANGED since
that site's last rollout. A site's standing check warnings are one line, `N standing
check warnings on M sites - unchanged since the last rollout; full list: FILE`; the file
holds every finding. "Changed" is read from `.rollout-check-findings`, which the rollout
writes beside `.install-state.json` in each site's engine tree as the site's own user;
a site with no record yet counts every warning as standing. A record that does not start
with its header line is named as damaged: remove it and the next rollout starts afresh.
Findings that differ only by a number in a count clause or the order of a listed set are
one line, with the numbers by site under it; the line for an unreadable directory names
the checks that could not look. A changed check finding that is a site's own content (a
page with no description, an account called "manager", no app icons ...) is one line,
`N sites have content warnings - lazysite check --domain DOMAIN shows each`; a message
not known to be content stays listed.
`--verbose` prints every phase in full and neither reads nor writes the records.

**Update channel.** Each site has an `update_channel`, and it names the
**minimum maturity the site will accept**. The ladder is
`edge` < `beta` < `stable` < `certified`:

```datatable
columns: Setting | Accepts
widths: 3.0cm | X
bold: 1
tone: medium
---
`edge` | every release, including pre-release builds
`beta` | beta and above; skips edge
`stable` | stable and certified builds - supported software
`certified` | certified builds only: stable-quality releases whose compliance records (signed declaration, restore rehearsal, registers) were walked before the cut (ADR 0010)
---
```

::: widebox
**The default is `stable`, not `edge`** - and this paragraph said the
opposite until 2026-08-19. SM356 changed it: the default used to fail
OPEN, accepting every build when the conf could not be read, when the
line was missing, and when the value was unrecognised - so
`update_channel: stabel` silently meant *the most permissive setting
available*. It now falls to the most restrictive rung, and an
unrecognised value is reported rather than quietly corrected.

The consequence for a rollout: **a site with no `update_channel` line
refuses a beta or edge build.** Before assuming a pre-release reaches
the fleet, check what each site actually accepts rather than what the
default used to be.
:::

Set or move it without hand-editing the conf - one site, one named site, or
the whole fleet:

```bash
lazysite channel stable --docroot <docroot>    # customer rollout
lazysite channel beta   --domain <site>       # bedded-in candidate
sudo lazysite channel edge --all              # every build, every site
```

`lazysite sites` reports what each site is on.

Force one specific out-of-channel upgrade through the policy with `--force`
(audited as `upgrade-forced`).

### Fleet upgrades (the `lazysite` CLI)

Hosts with the `lazysite-common` deb (SM139) manage sites through the site
registry (`/etc/lazysite/sites.d/`, written by `lazysite provision`):

```bash
lazysite sites                          # the fleet: owner/channel/policy/version
sudo lazysite upgrade --all             # upgrade every opted-in site
sudo lazysite upgrade --all --force     # override channel AND policy
sudo lazysite upgrade --all --force-security   # security releases only (below)
```

Two per-site keys in `lazysite.conf` gate `upgrade --all`:

- `update_policy: auto|manual` (default `manual`) - whether the fleet run
  (typically cron-driven) touches the site at all. `manual` sites are skipped
  and logged; upgrade them individually when you choose. Set it with
  `lazysite policy auto --docroot <docroot>` - or `--domain <site>` / `--all`
  (audited as `policy-set`).
- `update_channel` (above) - an `auto` site still takes only a payload its
  channel accepts; the skip is the installer's usual clean exit-3, audited.

**Security releases.** A release built with
`tools/release.sh build VERSION --notes FILE --final --security-critical`, which
passes `--security-critical` to `tools/build-manifest.pl` (SM1305), carries
`"security_critical": true` in its manifest. It is cut on stable - release.sh
refuses the flag without `--final` (SM1314, ruling 45) - so the standard deploy
reaches every site. Only then does
`upgrade --all --force-security` work - it overrides both channel and policy
fleet-wide. Against a payload that does not declare it, the command refuses
before touching any site: the override is only as strong as the release's
own declaration.

`upgrade --all` reaches the sites in the registry. A HestiaCP host has none
(the tarball path never runs `provision`), so its fleet takes a security
release through the Hestia updater, as root (SM1307):

```bash
bash STAGE/installers/hestia/lazysite-hestia-update-all.sh --force-security
```

It refuses the flag the same way for a payload that does not declare
`security_critical`. With it, each site whose `update_channel` refuses the build
is deployed anyway (`install.pl --force-security` through the per-site deploy),
named as forced in the table, the findings and the summary, and audited as
`upgrade-forced`; excluded sites stay excluded. A domain on the lazysite template
with no registered site (its site was deleted and its web domain was not) is listed
as `orphaned (on the lazysite template, no registered site)`, counted on the summary
line and named in one finding with the Hestia remedy (`v-change-web-domain-tpl` to
another template, or `v-delete-web-domain`); it is not installed, it does not fail
the rollout, and the updater changes nothing of it (SM1537). A registry the updater
cannot read stops the run before any install. The updater reads no
`update_policy`, so there is none to override. The release watcher
(`tools/lazysite-deploy.sh`) runs the updater with `--force-security` itself when
the manifest of the release it deploys declares `security_critical` (SM1315), so
such a release needs no hand push. On a Hestia host
`lazysite upgrade --all` names this command instead of reporting no sites.

### Repairing permissions and ownership - the one way

**`lazysite repair`.** It runs the doctor, applies its safe fixes, then checks
again and reports the state AFTER the repair, per site. Before checking again it
gives each manager group the capabilities a release added that the group has no
decision on (SM1273). A capability somebody declined stays declined.

```bash
sudo lazysite repair --all --dry-run           # preview every site, change nothing
sudo lazysite repair --all                     # apply
sudo lazysite repair --domain example.com      # one site, by name
```

It finds the sites itself: the registry at `/etc/lazysite/sites.d/` on a
deb-managed host, falling back to Hestia's own site list when that registry does
not exist (SM329) - which is every tarball deployment, since `provision` is what
writes the registry and the tarball path never runs it. Root is needed for both:
the chown half of the repair, and the Hestia list.

From an unpacked tarball, where `/usr/bin/lazysite` is not installed:

```bash
sudo perl /path/to/lazysite-<version>/tools/lazysite-cli.pl repair --all
```

::: widebox
**There are several doors into this and only one is worth remembering.**
`lazysite-check.pl --docroot ... --fix` is the engine - correct, but per-site and
you supply the paths. `lazysite-fix-perms.pl` is a front-end to the same engine
with no fleet addressing. `lazysite check --all --fix` works by pass-through, but
`check` is the verb that REPORTS; `repair` is the one that fixes and then
re-checks, which is what you want after an upgrade. They are one implementation
behind four entrances, so none of them disagree - but use `repair`.
:::

**On a Hestia host with a pool the stores belong to the pool conf's group (rulings 310, 311).**
The pool runs as the site's own user and keeps one supplementary group, the conf's `GROUP=`
(`www-data`). The stores are `<site user>:www-data`, directories `2770` setgid, files `0660`:
the pool (the user and `www-data`) and the web server's wrapper (`www-data`) both read and write
them, and `lazysite check` takes that group as the model, not as a shared group to move away
from. The paragraph below is the model for a host with no pool conf, and stays as the history
of why the web user has to be in the site's group there.

**A site's stores belong to its own group (SM1461).** The stores the engine writes,
`lazysite/auth/` and `lazysite/forms/`, are owned by a group of the site's own: the site
user's own group, setgid, directories `2770`, files `0660`. The web server's user is a
member of each site's group, and the site user is not put into the shared web group (that
would give it every other site's files in that group on a host with more than one site).
Both users can then read and write the stores, and no other site's user can. Adding the web
user to the group is host setup, which lazysite never does for you: `lazysite check` names
the command, with the real group and user, for example

```bash
sudo usermod -aG SITEGROUP WEBUSER    # then restart the web server or its pool
```

and `lazysite check` warns for a store directory in the shared web group (or in a group the
site user is not in), for a web user that is not in the site's group, and for a store file
the site user cannot read, each with the command to run (the check reads the web user from
`LAZYSITE_WEB_USER`, default `www-data`). `lazysite repair` and `lazysite-fix-perms --apply`
move the stores to the site's group once the web user is in it, and leave them alone before
that, so the web server never loses a store it is writing.

**A symbolic link in the asset mirror is left for you (SM1304).** Before 0.16.2
a theme upload could plant a symbolic link under `lazysite-assets/`, which the
front end then served publicly - whatever it pointed at, `lazysite/auth/.secret`
(the session-signing secret) included. `lazysite check` warns for every link
there, naming it and its target. Neither the check nor the repair removes it,
and the repair counts the site as needing a human, not repaired. Remove the
link, then rotate the secret: the manager's **Sessions** page, "Log out all
users" (`rotate-auth-secret`), writes a new one and signs every session out,
yours included.

**A rule wider than the rule around it is left for you (SM1313).** Before 0.16.3
any account that could write a path inside a protected area could put a rule on a
subfolder admitting people the area's rule does not; by longest match, that rule
then decided the subfolder. 0.16.3 refuses such a rule unless the operator or the
enclosing rule's owner writes it (SM1309), and keeps the ones already stored.
`lazysite check` warns for each stored one whose owner is neither, naming the path,
the enclosing rule and whom it admits beyond it. Neither the check nor the repair
changes it. Review each: keep it if it is meant (it stays in force), or remove it
with the command the warning gives,
`lazysite acl remove 'PATH' --actor local --docroot DOCROOT`.

**A rule whose owner is no account is left for you too (SM1401).** Removing an
account - `lazysite-users.pl remove`, or the manager's account delete - leaves
the access rules it owned with its login as owner. The remove names them, with
their paths; `lazysite check` warns for each stored rule whose owner is no
account. Each stays in force as written, and only the operator can change it:
remove it from the manager's Permissions (the Files page), or re-own it with
`lazysite acl set 'PATH' --owner ACCOUNT --actor local --docroot DOCROOT`. A
token cannot, by design: a rule's writer must be its owner or an operator, and
a token is never an operator.

**When to run it.** After any upgrade, and after anything that rebuilds a vhost
through the control panel. Hestia's `v-rebuild-web-domain` re-applies its own
docroot permissions (`2751`: setgid, no group write) and a rebuild driven from
the panel never reaches the lazysite deploy that repairs that - so an SSL
renewal or an alias change can leave a site the CGI cannot write to.

Since 0.11.2 the manager **says so on its next page load** rather than waiting
for a save to fail (SM270): a banner names the affected directories and the
repair command. That is a safety net, not the cure.

::: widebox
**The cure is to stop needing group write at all.** The permission fight exists
only under the no-suexec CGI, where the engine runs as `www-data` and therefore
needs the site's files to be group-writable - which is precisely the bit Hestia
strips. A site on the **per-site FastCGI pool** (SM142) runs as its OWN user:
the launcher binds the socket as root, chowns it, drops privileges to the site
user, and execs the processor. Owner-write is then enough, `2751` is harmless,
and `v-rebuild-web-domain` cannot break the site however often it runs.

So a site that keeps coming back with permission drift is telling you it should
be on a pool:

```bash
sudo systemctl enable --now lazysite@example.com
```

Identity comes from `/etc/lazysite/pools/example.com.conf` (`DOCROOT=`,
`USER=`); point the web server at the socket - see README.Debian and the
FastCGI pools section below. Sites left on the shared `www-data` CGI keep the
banner and `lazysite repair` as their answer.
:::

### FastCGI pools

Sites on the packaged FastCGI pattern (SM142) run a persistent per-site worker
pool: `lazysite@<domain>.service`, identity from
`/etc/lazysite/pools/<domain>.conf` (`DOCROOT=`, `USER=`, and optionally
`GROUP=`, `WORKERS=`, `MAX_REQUESTS=`, `SOCKET=`), socket at
`/run/lazysite/<domain>.sock`. On Hestia,
`lazysite-hestia-domain add <user> <domain> --fcgi` writes the config and
enables the unit in one step. A pool picks up upgraded site code (or an edited
pool conf) on restart:

```bash
systemctl restart lazysite@<domain>
```

On the Hestia `lazysite-fcgi` template **every dynamic request goes through the
pool** (SM1534, ruling 341; 0.17.11): pages, the auth wrapper's requests (a
session cookie, a source-type URL, a protected file), the form handler, the
manager API, MCP, OAuth and `/dav`. Apache serves static files, refuses
`/lazysite/` with a 404 (SM1685; it was a 403), and keeps Hestia's `/vstats/` and `/error/` aliases; it runs no CGI.
The pool's front door (`FRONT_DOOR=1` in the pool conf, which the deploy and
`lazysite-hestia-domain add --fcgi` write) decides which surface a request is,
and every store file any of them writes is written by the site user, so
`lazysite check` has nothing to name for a store owned by `www-data`. On any
other template (the split FastCGI examples, plain CGI) only the page renders
are pooled, as before.

Two things follow. A surface is told its own `SCRIPT_NAME` and `PATH_INFO`
(`/cgi-bin/<name>`, or `/dav` and the decoded rest of the path), whatever the web
server passed. And a relayed request - a form post, a manager API call, an MCP
call, a DAV request: anything that is not a page rendered in the worker - holds
the worker that took it, so the pool caps them: `RELAY_MAX=` in the pool conf,
default `WORKERS` less one (at least 1), so with the default two workers one is
always free for pages. The request beyond the cap waits up to `RELAY_WAIT=` seconds (default 5, at most 30; `0` is no wait) for
a slot, polling, and is then answered `503` with `Retry-After: 2`; the log says `relay cap reached`. A waiting
request holds its worker, so with three workers and a cap of two, two relays and a waiter fill the pool for up
to the wait. `RELAY_MAX=0` is no cap, and a value that is not a whole number stops the pool at start, naming
the setting. The Odoo endpoint is not counted. A new pool is written with `WORKERS=3` (cap two); an existing
conf's `WORKERS=` is left alone. A site that takes several form posts or manager calls at once should raise
`WORKERS=` (and `RELAY_MAX=`).

Form mail under a pool: the pool's unit runs with `NoNewPrivileges=yes`, which stops a setuid or setgid
`sendmail` (Hestia's Exim) from sending. A site whose form mail has no `method` therefore sends by SMTP to
`127.0.0.1:25` when the request runs under a pool (outside a pool the default is still `sendmail`). A site's own
`method`, `host` and `port` in `lazysite/forms/smtp.conf` win; `lazysite check` notes a pooled site that says
`method: sendmail` (it may not send).

**Limits for a site's pool: CPU, memory and priority (SM1512 R2, n969; on by default, n972, ruling 365).** Three
keys in the pool conf keep a shop's cached pages ahead of an operator's work when the host is busy. **They ship
on, with low defaults.** A key the conf leaves unset (or empty) is the default; the value `off` turns that
limit off for that site. The defaults are in one file, `tools/pool-limits.defaults`, which the pool launcher,
both deploys and `lazysite check` all read; none of them has a copy.

| Key | Default | What it does | Where it applies |
|---|---|---|---|
| `CPU_QUOTA=150%` | `100%` | the pool's `CPUQuota=`: at most this share of one CPU (150% is a CPU and a half) across the manager and its workers | systemd hosts (Hestia, tarball and deb); ignored in the container |
| `MEMORY_MAX=768M` | `768M` | the pool's `MemoryMax=`: a whole number, then `K`, `M`, `G` or `T` (or none, bytes) | systemd hosts; ignored in the container |
| `RELAY_NICE=10` | `10` | `0` to `19`: the nice value the work of a relayed request runs at (a form, the manager API, MCP, DAV and signed-in pages: whatever is not a page rendered in the worker), so the worker's cached pages outrank it. The worker itself is never lowered | systemd hosts and the container |

The values are low on purpose and a limit is raised on request: the values come from what sites meet. A site
whose conf predates this gains the defaults at its next deploy or rollout, and the deploy says so in one line
naming the three values (`pool: limits not set in <conf> take the defaults: CPU_QUOTA=100% (default),
MEMORY_MAX=768M (default), RELAY_NICE=10 (default); ...`). To set one, put a value in the conf
(`MEMORY_MAX=1536M`); to turn one off for the site, put `off` (`CPU_QUOTA=off`); then deploy the site again.

**No swap.** With `MEMORY_MAX` in force the drop-in also carries `MemorySwapMax=0` and a `MemoryHigh=` at 90%
of the limit (`MEMORY_HIGH_PERCENT` in the defaults file, in bytes). The kernel reclaims the pool's cache from
the high mark, and a pool that still reaches the hard limit is killed and restarted by the unit's
`Restart=always` (after `RestartSec=2`), never pushed into swap or disk I/O.

**What the site says when it meets a limit.** On a systemd host `lazysite check` reads the pool's cgroup
(`cpu.stat`, `memory.events`, `memory.peak` in the unit's cgroup directory) and puts it on the `pool limits:`
line. Counters are since the pool last started, and are read, never reset.

To read the counters yourself, ask systemd where the unit's cgroup is; the path differs by host (on a Hestia
host the instances sit under `system-lazysite.slice`), so none is fixed here:

    systemctl show -p ControlGroup lazysite@DOMAIN.service

The answer (`ControlGroup=/system.slice/...`) is under `/sys/fs/cgroup`: read `cpu.stat` and `memory.events`
in that directory.

**A pool that has only just started.** The counters start with the pool, and every rollout restarts it and
clears the rendered pages, so its first minutes are busy and say nothing of its normal load. The check judges
CPU throttling only once the pool has been up `THROTTLE_MIN_SECONDS` (default `300`, five minutes; set in
`tools/pool-limits.defaults`, the one place). Under it the line says `no memory limit met; CPU throttling not judged yet: the pool is too new to judge it
(up 42s, judged after THROTTLE_MIN_SECONDS=300 ...)`: information, not a warning. Memory kills and
the hard limit are still reported at any age. Run the check again after the time has passed.

| The line says | Meaning | What to do |
|---|---|---|
| ok, `the pool has met no limit (throttled in 3 of 9120 periods, peak memory 301M)` | nothing was hit | nothing |
| WARN, `the kernel killed the pool N times ... (memory.events kill counter): raise MEMORY_MAX` | the pool reached its memory limit and was killed | raise `MEMORY_MAX` in the pool conf, deploy again |
| WARN, `the pool reached its hard memory limit N times (max): raise MEMORY_MAX` | the same limit was hit without a kill yet | as above |
| WARN, `the pool was CPU-throttled in N of M periods (over the 5% threshold): raise CPU_QUOTA` | CPU was held back in more than 5% of the scheduler's periods, in a pool up at least `THROTTLE_MIN_SECONDS` | raise `CPU_QUOTA` in the pool conf, deploy again |
| ok, `the pool's cgroup numbers were not readable` | no cgroup files at that path (the pool is stopped, or the host has no cgroup v2) | start the pool; nothing is claimed either way |

`memory.high` events are shown as information, not warned: reclaiming from the high mark is what it is for.
Raising a limit: edit the key in the pool conf, deploy the site again (`lazysite-hestia-domain deploy USER
DOMAIN`, or `lazysite-hestia-deploy.sh USER DOMAIN` from the tarball), and the new value applies when the pool
restarts, which the deploy does. A project that finds a limit a problem asks for the raise.

`RELAY_NICE` is a nice value as systemd's `Nice=` is: a relay already at or beyond it is left, and a nice value
cannot be raised back by an unprivileged process, which is why only the relay's child is lowered, never a worker.
The Odoo endpoint (the shop's own path) is not niced. `MAX_REQUESTS` (worker recycling) is unchanged.

On a systemd host the deploy (`lazysite-hestia-deploy.sh`, or `lazysite-hestia-domain deploy` on the deb) reads the
three keys, refuses a bad one by name (the site stays on plain CGI with the reason, as for any pool fault), and
writes `/etc/systemd/system/lazysite@<domain>.service.d/50-limits.conf` for that site's instance only, holding
`CPUQuota=`, `MemoryMax=`, `MemoryHigh=` and `MemorySwapMax=0`, then runs `systemctl daemon-reload`. With both
`CPU_QUOTA` and `MEMORY_MAX` set to `off` it removes that file and its directory when empty (another drop-in you
keep there is left). **A limit takes effect when the pool next
starts**: the deploy restarts a pool as it always did; editing the conf by hand needs the deploy again and
`systemctl restart lazysite@<domain>`. `lazysite check` has one line, `pool limits: ...`, saying what is set and
whether the drop-in on disk matches the conf, and a WARN naming the deploy when they differ. Nothing is added to
nginx or Apache. The package takeover and the restore never touch a drop-in directory.

In the container (`installers/docker`, no systemd) only `RELAY_NICE` applies, as `LAZYSITE_RELAY_NICE` on the container
(default `10` there too; `off` for none);
`LAZYSITE_CPU_QUOTA` and `LAZYSITE_MEMORY_MAX` are ignored when someone sets them, the pool says so in its log and
`lazysite check` warns; the defaults are not warned about, and nor is `off`. Bound
the container itself instead. The lab proof that these limits change the order in which surfaces degrade is SM1516's.

A pool stops in seconds. `systemctl stop lazysite@<domain>` and `systemctl restart lazysite@<domain>`
send TERM to the whole pool (the manager and its workers). The manager reaps its workers and
exits at once, normally in well under a second. The unit also carries `TimeoutStopSec=5`, so a
pool that has not stopped after 5 seconds is killed; it is not left to systemd's 90-second default
(SM1530). `Restart=always` is unchanged: a crash is restarted after 2 seconds, and a stop you ask
for stays stopped. Before 0.17.10 the manager could be left spinning after a stop (about one stop
in four with 2 workers) until a 60-second alarm ended it, and the site answered nothing meanwhile.
A deb host gets the new unit on upgrade; a tarball host gets it from the next deploy
(`lazysite-hestia-deploy.sh` installs it and reloads systemd).

**What a front end must pass for the Odoo endpoint on a pool (n923).** Where the pool runs its front
door (`FRONT_DOOR=1`: the Hestia `lazysite-fcgi` template and the one-rule examples) nothing: the front
door tells the endpoint its own `SCRIPT_NAME` whatever the web server passed (SM1534). A web server in front
of a pool that runs no front door (the split FastCGI examples) and answers `/cgi-bin/lazysite-odoo.pl` must pass the usual `fastcgi_params` unchanged
(nginx: `include fastcgi_params;`), and in particular `SCRIPT_NAME` as the endpoint's own path,
`DOCUMENT_ROOT`, `CONTENT_LENGTH` and `CONTENT_TYPE` for a POST, and the visitor's `Cookie`
header. The person's Odoo session cookie (`lzs_odoo_session`) is scoped to `SCRIPT_NAME`, so
a front end that passes another path there (a catch-all rule's own script, for one) makes a
cookie the browser never sends back to the endpoint: the person signs in, the page shows them
signed in, and every call that runs as them (a write binding with `credential: session`) is
refused `signin-required`, while a call that does not need their Odoo sign-in still answers. The
check is one line: the sign-in response's `Set-Cookie: lzs_odoo_session=...; Path=` must read
`/cgi-bin/lazysite-odoo.pl`. The same signed-in person's read and write answer alike through the
front door, the warm-fork parent and the relayed CGI (t/integration/831). A pool whose extensions
are not beside the docroot and which names them in `LAZYSITE_EXTENSION_DIRS` must also set
`LAZYSITE_DEV_SERVER=1` (the engine reads the directories only with it), or install the extensions
beside the docroot so neither is needed. Without it the worker cannot run the Odoo sign-in provider:
on a site with the Odoo site sign-in the first `?csrf=1` after a sign-in ends the person's Odoo
session, the page says the site session could not be checked, and the log holds an ERROR naming the
cause (t/integration/828).

`lazysite check --docroot PATH` says which this site is, in one greppable line:
`pool: yes, N workers (<domain>.conf)`, `pool: no (plain CGI)`, or a WARN
`pool: configured, N workers ... but its socket ... is not there` when the conf
exists and the pool is not running (SM1144).

#### A tarball Hestia host: the pool is on by default (n881)

On the tarball flow (`lazysite-hestia-deploy.sh`, and the updater that runs it)
a site on the **lazysite-app** template is put on the pool by every deploy and
upgrade, with no option. The deploy, as root:

- copies the release's `tools/lazysite-pool.pl` to
  `/usr/local/lib/lazysite/tools/` (root-owned, outside every site's tree: the
  launcher runs as root until the socket is bound, so it is never run from a
  directory the site user can write), refreshed on each deploy;
- installs the release's `lazysite@.service` into `/etc/systemd/system` (the
  deb's unit points at `/usr/share/lazysite`, which a tarball host does not
  have);
- writes `/etc/lazysite/pools/<domain>.conf` if there is none: `DOCROOT=`,
  `USER=` (the site's own user, as `lazysite-hestia-domain add --fcgi` writes it - ruling 310; a conf
  an earlier deploy wrote with `USER=www-data` is moved to the site user by the next deploy, any other
  `USER=` is left alone), `GROUP=www-data` (the socket's group, and the pool's one supplementary group - ruling 311),
  `CGIBIN=`, `FRONT_DOOR=1` (SM1534: the template sends the pool every dynamic
  request, and the front door tells the surfaces apart). `WORKERS=3` (ruling 345: the relay cap is
  two); a conf that is already there is not rewritten, so a tuned
  `WORKERS=` survives, but it gets `FRONT_DOOR=1` if it has none (a `FRONT_DOOR=` that
  says no is changed, since the template cannot work with it), before the pool is
  restarted and so before the vhost is rebuilt;
- installs `lazysite-fcgi.tpl`, `.stpl` and the rebuild hook `lazysite-fcgi.sh`
  into Hestia's `apache2/php-fpm` templates when missing or older (the old copy is
  kept as `.bak-STAMP`), and enables `proxy` and `proxy_fcgi` in Apache if they
  are off;
- starts the pool, waits for it to ANSWER on `/run/lazysite/<domain>.sock` (a
  FastCGI management request, not just a socket file), and only then runs
  `v-change-web-domain-tpl <user> <domain> lazysite-fcgi yes`.

On every later deploy of a site already on the pool, the deploy compares the files Hestia rendered
for the domain (`apache2.conf`, `apache2.ssl.conf`, and the lazysite `nginx.conf` and
`nginx.ssl.conf`) with the release's templates, the same way the updater's VHOST column does. When
any is older it runs `v-rebuild-web-domain <user> <domain> yes`, which renders the Apache **and** the
nginx files from the templates Hestia holds (`v-change-web-domain-tpl` renders the Apache files only),
and says so in one line. A site whose rendered files are current is not rebuilt.

A pool that does not start leaves the site on lazysite-app (plain CGI), still serving,
and prints one `FAIL: pool: <domain>: ...` line saying why - a perl module the site's
processor lacks, named with its Debian package, or the unit's last journal lines - and
the deploy ends with exit 6 (SM1540, ruling 356); the next deploy tries again. A
site on any other template is left alone. The switch is recorded as `pool=on` in
the site's `/etc/lazysite/sites.d/<domain>` entry, which is how the updater keeps
a pooled site in its rollouts. `v-rebuild-web-domain` keeps the template (Hestia
re-renders from the `TPL=` in the domain's `web.conf`), and the
`lazysite-fcgi.sh` hook puts the docroot permissions back as the lazysite-app hook
does.

To take one site off the pool, and to put it back:

```bash
lazysite-hestia-deploy.sh <user> <domain> --pool off
lazysite-hestia-deploy.sh <user> <domain> --pool on
```

`--pool off` puts lazysite-app back, stops and disables the pool, removes its conf
and records `pool=off` in the registry entry, so every later upgrade leaves the
site on CGI. `--pool on` clears it. `lazysite check` reports the result on its
`pool:` line.

### Sites that start on their first request (container; SM1477)

In the shared container a site is not started with the container: it starts on its first request
and its pool stops after `LAZYSITE_IDLE_SECONDS` (default 900) with no request (ruling 333). The
settings, the cost and the sizing figures are in `installers/docker/README.md`.

**The always-on flag.** `lazysite-sites always-on NAME on` keeps the site running: it starts with the
container and is never stopped for idleness. `off` removes it; with no arguments the command lists the
sites that have it. Set it for a shop (SM1512 R4), so that a shopper never meets a cold start. The flag is
a line in `always-on.conf`, beside `sites.conf` in the container's volume. It is the operator's: it is read
from that file only, never from a site's `lazysite.conf`, so a site's owner cannot raise their own cost.
A site with the flag counts against the container's memory for as long as the flag is on; thousands of
always-on sites do not fit (the sizing table).

A site with the `daemon` extension on keeps its runtime while its pool is stopped, so its scheduled jobs
and notices run on an idle site. `lazysite-sites status` shows an idle site as `idle` and does not probe it.

### The persistent runtime (lazysited)

Since 0.13.0 a site may run a second per-site process, the persistent runtime
(SM666): a supervisor and, under it, a scheduler that runs the engine's
maintenance jobs on a clock rather than on the back of a visitor's page view -
the hourly statistics rollup (which closes each day whether or not anyone opens
the Stats page, SM343) and the hourly sweep of expired sessions. It is
templated exactly like the pool:

```
/etc/lazysite/daemon/<domain>.conf     DOCROOT= and USER= (and ENGINE=, tarball hosts)
systemctl enable --now lazysited@<domain>.timer
```

On a **deb** host, `lazysite-hestia-domain add <user> <domain> --daemon` writes
the conf and enables the timer; `remove` retires it beside the pool. On a
**tarball** host the per-site deploy (`lazysite-hestia-deploy.sh`, root) does it
on every deploy and upgrade, automatically - conf with `ENGINE=<domain root>`
so the runtime runs the site's own `tools/` and `lib/`, unit and timer installed
into `/etc/systemd/system` from the release, timer enabled, a running runtime
restarted (SM757).

**`USER=` is the unix user the request path writes as - not the panel user
(SM760).** The runtime and the request path share one write plane: the CGI
writes the auth stores the runtime reads (`lazysite/auth/`), and the runtime
writes the pid, state and run records that Status reads. Both write their
files `0660`, so a file one of them creates is closed to the other unless they
are the same user. On the plain CGI flow that user is the web server's
(`www-data`); on a site served by the FastCGI pool it is the pool's `USER=`.
The deploy and `add --daemon` write it from that rule; if you write the conf by
hand, copy the user the site's requests run as. Status carries a `runtime_user`
check that compares the conf with the user Status itself runs as, and the run
record refuses by name (`cannot read lazysite/auth/groups-settings.json:
Permission denied`) rather than as a missing capability when they differ.
This was found on the first real run: every job refused as "does not hold
`run_jobs`" for an account that held it, because `www-data` had rewritten the
group settings and the panel user could no longer open them.

**Two switches, both needed.** The unit and its timer are yours (or the
deploy's); the `daemon` extension is the site's, enabled by its sysop on the Extension
Manager page and born disabled (ADR 0009). The manager has no root, so enabling
the extension cannot start the service - the **timer** does, within five minutes:
while the service is not running it is started every five minutes, reads the
extension, and either runs or exits at once (one short-lived process per five
minutes per disabled site; nothing while one runs). Pressing Enable runs the
Status check and shows beside the toggle whether the host has provisioned the
runtime and whether the job account is set and holds what the jobs need.
Disabling the extension while the runtime is running stops it within ten seconds,
and the toggle line says whether it did ("the runtime is stopped", or "still
stopping (pid N)").
What it says about itself:

```bash
lazysited --docroot <docroot> --status      # desired / verdict / remedy per service
```

**Jobs run as an account, never as root or `system`.** The sysop names a
`daemon_job_user` in the extension's config and gives that account the `run_jobs`
capability plus whatever the job needs (`analytics` for the rollup,
`manage_users` for the sweep; the daily row history prune needs nothing more and
writes an audit row per run) - a purpose account, not a person's. No account,
or one lacking a capability, means the job is refused with the reason in the
run record, `lazysite/daemon/scheduler-runs.json`, which is also where a job's
last outcome and counts are kept - and which Status carries as `runs`, since
no remote grant reaches `lazysite/daemon/` (SM759).

**Cost at rest.** Two Perl processes per site, about 10 MB PSS each after the
shared pages are apportioned (23 MB naive RSS); 300 instances is roughly 3 GB
PSS. The idle loops do no I/O. The rollup is about 0.5 s of CPU per site per
hour once warm (4-5 s once, at first enable, to ingest the existing log).

**Upgrades.** Since 0.13.1 the package runs `systemctl daemon-reload` on
install, upgrade and removal, so a changed unit file is seen at once (before
that, both units being templates, debhelper generated nothing - F8.4 in
`docs/review/0.13.1-daemon/`). A RUNNING instance keeps its old code until
you restart it; the package never restarts one for you, because which sites
restart, and when, is your call. Restart instances after an engine upgrade the
way you restart pools:

```bash
systemctl restart lazysited@<domain>
```

## Logs and audit

- Application logs: `lazysite/logs/`.
- Manager audit trail (who/what/when/where): the manager **Audit** page, and
  per-user from each account's card. Shell user management is on the trail
  too (origin `cli`, attributed to the invoking system user);
  installs/upgrades appear as origin `install`.
- **Diagnostics reach syslog by default, at WARN and above** (SM932). The other
  sink is the CGI's STDERR, and whether that lands in the web server's error log
  is decided by the front end: on an nginx -> Apache -> `proxy_fcgi` arrangement a
  FastCGI child's STDERR may reach nothing, so an engine warning would otherwise
  be unreadable. `forward_diagnostics` takes a level - blank for the default,
  `off`, a level name, or `on` for every level. **If you are looking for a
  warning the engine says it raised, look in syslog before concluding it never
  happened.** `lazysite check --docroot PATH --sinks` sends one marked line
  through the engine's forwarding and says whether the journal or syslog
  received it - or that this account cannot read the log to tell.
- **AI reads, by choice** (SM1325). A successful read is not on the trail (SM943).
  `audit_reads: on` in `lazysite/lazysite.conf` records each successful read of a
  page or a file by an AI as well - MCP `read_file`, `read_page`, `view_version`
  and `preview_page`, and the control API's `git-show` for a token - naming the
  account, the path and the time. Off by default, and any other value is off. A
  signed-in person's reads and WebDAV are not recorded. The Config page switches it
  (Record AI reads) for an account holding Site config and the audit trail switch
  permission, as the trail's own switch needs. The rows go to a file of their own,
  `lazysite/logs/audit-reads.log`, rotated by the same logrotate stanza and forwarded
  as the trail is, and the Audit page shows them under Show: AI reads, apart from
  the changes.
- **A protected folder's history** (SM1324) is kept when its rule says `history`,
  and stays when the flag is cleared or the rule removed. The folder must exist
  before its rule can say `history: true`: create it first (SM1388). To delete it:
  `lazysite acl purge-history FOLDER --docroot D --actor local` (the operator only;
  audited as `history-purge`). The folder's files and rule are not touched.
- Optional syslog forwarding of the audit trail as well: `forward_audit`, a plain
  on/off, default **off**. Both keys and `syslog_facility` are managed by the
  **Logging & forwarding** extension.
- Apache logs: the vhost's usual access/error logs.
- **Where a request's time went** (SM1144). Every surface answers with a
  `Server-Timing` header naming the phases it spent time in (`config`, `identity`,
  `load`, `render`, `call`, `write`; only those that happened). It is shown to a
  signed-in operator, and to anyone when `server_timing: on` is a line in
  `lazysite/lazysite.conf`; it is never sent to an anonymous visitor otherwise,
  because a duration leaks a little (that a page was a cache hit). The processor's
  first-party access log carries the same phases in a `tm` object on each line,
  whatever the setting says. `tools/bench-surfaces.sh` reads them per surface, one
  request at a time, pinned to one CPU at the lowest priority (a development tool, in the source tree, not installed on a site).
  The Odoo endpoint (`lazysite-odoo.pl`) says what its `call` phase was made of, for a
  write: `plan` (oomd's `run`, or the operation run in the process), `plan-store` (the
  plan's folder, `plan.json` and `meta.json`), `approve` and `apply` (an immediate write
  that oomd takes as one `run-apply` request, from boom 0.65, enters `run-apply` and none of
  `plan`, `approve` and `apply`, so the log says which way a write went); `call` is what is left (the
  gate, the binding, the answer). Two more phases say where the rest of a call or a
  read went (SM1576): `oom-load` is the full OOM check and load (`Odoo::Ops` required
  and its version checked), and `registry` is the build of the operation registry, which
  a process builds once per site configuration and then keeps. A phase appears only
  where that code runs: a call answered on a stored declaration shows neither, the light
  daemon check shows neither, and a process whose registry is already built shows no
  `registry`. Both are in the access-log line's `tm`, as every phase is. The phases are in the `Server-Timing` header where that is
  shown, and each endpoint request is now one line of the access log too, in the same
  `lazysite/logs/access-YYYYMMDD.jsonl`: `t`, `p` (the path, no query), `s`, `ch`
  (`odoo`, which the stats extension does not count as a visit), `h`, `ms` and `tm`. It
  carries no cookie, token, session id, address, agent, account or body, follows
  `first_party: off` and `retention_days` in `stats.conf` as the processor's lines do,
  and is written only for a site whose log is on.
  **Old plans are pruned by a detached process, at most once an hour** (n987): a plan older
  than 7 days (and a daemon run folder of that age; an open unknown-outcome run is kept)
  is removed by a process of its own that the endpoint starts after its answer (a double
  fork, so the answer never waits for it on a warm-forked, FastCGI or plain CGI path and
  nothing is left to reap), never inside the write that made a plan. `lazysite/odoo/prune.stamp` holds the hour: one process at a time prunes,
  one pass removes at most 500 entries and the rest wait for the next hour, and a pass that
  fails is one `the plan prune failed` line and changes no answer. The pass logs one line of
  its own, with the entries removed and its milliseconds, to `lazysite/logs/odoo-prune.log`;
  it is in neither `Server-Timing` nor the access-log line's `tm`.

### The visitor log names signed-in accounts (SM1219)

From this release the first-party visitor log (`lazysite/logs/access-*.jsonl`) records the
account name (`u`) on a visit made while signed in. It is the account the engine verified -
the session the auth wrapper checked, or a listed proxy's user - and never a header a client
sent; an anonymous visit has no `u`. A token or MCP caller that fetches pages signed in is
recorded under its own account. The name is kept for `retention_days` (default 90), the same
as the rest of the log, and read through the `analytics` capability (the `by_account` view
and the manager Stats page); a caller confined to some domains sees only the accounts that
visited those domains.

An account name is personal data, and the engine provides the mechanism only. **Telling the
people who sign in that their visits are recorded under their account, what it is used for
and how long it is kept, is the operator's duty** - put it in the site's privacy notice
(this is the SM1010 principle: the engine does not publish a notice on the operator's
behalf, and nothing on a screen or page says it for you). If the site should not keep it,
turn the visitor log off (`first_party: off` in `lazysite/stats.conf`) or shorten
`retention_days`; granting `analytics` grants sight of the names.

## Routine tasks

- **Users/credentials:** the manager Users page, or
  `tools/lazysite-users.pl` on the shell. The operator never sets a user's
  password - issue a setup link or token; the user provisions their own.
- **Start page (SM724):** where an account lands when it signs in without a
  destination - a manager page it can reach, or a chosen page on a domain this
  instance serves. A user sets their own from their name in the manager header
  (the account sheet); a user manager sets anyone's from the Users page or
  `lazysite-users set <user> start_page manager:files`. Unset lands on the
  manager with the account sheet open; a start page that stops being reachable
  lands there too, flagged, rather than on a refusal. A link followed to sign in
  still wins.
- **Sessions:** the manager **Sessions** page (needs the Users & groups
  permission) lists live sessions (user, signed in, IP, device) and signs out
  one session or all of a user's sessions; rotating the signing secret (Users
  page, "log out all users") remains the everyone-at-once option.
- **Themes/layouts:** activate globally from the manager (or an agent does it
  over the control API). Re-activate after editing a theme.
- **Cache:** manager **Cache → Clear** (partial-safe - only generated HTML).
- **A kept page while it re-renders** (SM1559, ruling 375). A page with a `ttl:` is
  rendered again by the one request that finds its copy lapsed; it takes a
  non-blocking lock for the page (a file under `lazysite/cache/lock/`, freed when
  its process ends, never waited on), and every other request for the page, while
  that render runs, is sent the lapsed copy at once. The copy is served that way only
  while it is younger than the hard limit, `kept_max_age` in `lazysite/lazysite.conf`
  (seconds; default 3600; 0 turns the serving off, so every request that finds a
  lapsed copy renders). A copy older than the limit, a missing one, one the page's
  source or the site's settings have outdated, and any per-visitor page, render in the
  request as before. A request served this way says so in its Server-Timing
  (`render;desc="kept-during-render"`). When a page variable's source reports that
  its read failed, the render is not kept over the good copy: the copy is sent and
  left as it was (mtime too), and the log carries one WARN naming the page and the
  source, no data; with no good copy the render is served and not kept.
- **Forms:** submissions land in `lazysite/forms/submissions/`; SMTP delivery
  needs `lazysite/forms/smtp.conf` (operator-only - it holds credentials).
- **Scanner blocking:** the bad-URL auto-blocker (on by default) blocks a source
  IP after repeated scanner-probe hits; review and unblock on the manager **Stats**
  page, and tune the threshold/window under **Extensions -> Configure**.
- **AI forms (SM1578):** a form a person's AI fills in over MCP and hears back on.
  Turn the extension on under **Extensions**. On **AI forms** (`/manager/aiforms-forms`),
  make a form from the lazysite bug-report template (or save your own definition), and
  name the group it is offered to. To approve a person: approve their request, make a
  group that holds `mcp` and `aiforms_submit` and nothing else, add the account to it
  on the Users page, and send them a connect code or pairing key from there (a
  separate step each; there is no self-service door). Reports are files under
  `lazysite/aiforms/records/` (private, never served, not in a site package); reply,
  ask a question (status `asking`), file with a reference or close from the same page.
  A reply tells the sender by an `event` notice; a person who has not asked for mail
  notices hears only when their AI asks. The limits are defaults, each a key in
  `lazysite/aiforms.conf` (`aiforms_submits_per_hour` 10, `aiforms_submits_per_day` 30,
  `aiforms_answers_per_hour` 20, `aiforms_open_records` 50, `aiforms_field_max` 8000,
  `aiforms_record_max` 32000, `aiforms_message_max` 4000, `aiforms_thread_max` 100).
  Delete a record that holds a secret with **Delete record**; withdrawing the group
  or the capability refuses the next call and keeps the records. The core
  `submit_feedback` tool and the `feedback` capability are gone; files an earlier
  release wrote under `lazysite/feedback/` stay where they are, and you may delete them.

## What a site is running, read from outside

`GET /.well-known/lazysite-instance.json` answers without a credential, is
`Cache-Control: no-store`, and describes the **running instance** rather than
the render:

```json
{ "ok": 1, "instance": "<per-install id>", "host": "example.com",
  "version": "0.14.3", "runtime": "cgi" }
```

- **`version`** is the installed release, read from the install state - not the
  `<meta name="generator">` in a page, which records the build that *rendered*
  that page and is correctly older on a cached page (SM434).
- **`runtime`** is `cgi` or `pool`, and it is what the answering process **is**,
  not what the host configured. `pool` means a persistent FastCGI worker
  (`lazysite@<domain>.service`) served the request, so an upgrade does not take
  effect there until it restarts; `cgi` means a fresh process per request, so a
  stale version reading cannot be a held-open worker (SM890).

The persistent runtime (`lazysited@`) is deliberately **not** a value here: it
binds no socket and serves no requests, so nothing it does can answer one. For
whether it is armed on a site, run `lazysite check` on the host, which reports
all four states (SM893).

`x-lazysite-front`, where present, names the **front proxy** template - a
different question, and not a substitute for this one.

## Troubleshooting

| Symptom | Cause |
|---|---|
| `/dav` 404s every method | WebDAV disabled site-wide - Config -> Services, or `webdav_enabled: yes`. |
| connector never asks for the connect code | the OAuth client is set to CIMD (use "register one automatically"), or `oauth_enabled` is off - see `/docs/ai-connector-setup`. |
| add-user "Permission denied" | auth files not group-writable - `sudo lazysite repair --domain <site>`. |
| site shows Hestia placeholder | stray `index.html` shadowing `index.md` - the deploy removes it. |
| login 500 | `lazysite/auth` not writable by www-data (the `.secret` can't be minted) - `sudo lazysite repair --domain <site>`. |

## Backups

Back up the whole `<docroot>` tree; `lazysite/` carries all state (users,
content provenance, ACLs, config). lazysite also writes a timestamped backup
before each upgrade and reinstall; `lazysite backups --docroot <docroot>` lists
them and `--restore` puts one back.

The manager **Backups** page offers two typed kinds:

- **Content** backups - a snapshot of the served content, restorable from the
  page (a prerestore safety snapshot is taken first).
- **Full-system** backups - the whole site including config, accounts and
  themes/layouts. These carry the auth secrets, so they are download-only in the
  manager and restored by a system user from the shell. The shell also takes one:
  as the site user, `lazysite backups --docroot <docroot> --create-full [--out <dir>]`
  makes the same archive as the manager's button (by the same code), prints its path,
  size and sha256, and exits 0. It is written to the site's `lazysite/backups` unless
  `--out` names another directory, which is made if it is missing and is better kept
  outside the docroot. The pair is take, then restore:

  ```bash
  lazysite backups --docroot <docroot> --create-full --out /var/backups/lazysite
  ```

  and, on the new site:

  ```bash
  lazysite backups --docroot <docroot> --cgibin <cgi-bin> \
      --restore-full <file>.tar.gz [--domain <new-domain>] [--serving-group <group>]
  ```

  That one command is the whole procedure. A full backup holds the docroot only, so
  the restore also lays the engine's `cgi-bin` entry points from the release you run it
  from (hence `--cgibin`, or `--installdir <dir>` for `<dir>/public_html` and
  `<dir>/cgi-bin`), gives the tree the group and modes an install gives it
  (`--serving-group` names the web server's group, as on `provision`; it defaults to
  `www-data`), and ends with the health check - the site then serves and passes
  `lazysite check`. The restore gives every path it extracts that group and every
  directory the setgid bit, whatever the group and mode of the folder above the
  docroot. What it needs of the site user: the user running it must be **in the
  serving group**, since a user can give files only to a group it is in. When it is
  not, the restore stops before extracting anything and prints the one root command
  that fixes it (`usermod -aG <group> <user>`, then a new login). Run it from an
  unpacked release tarball; without `--cgibin`, or if the entry points cannot be laid,
  it refuses before extracting anything and says what to run.

  `--domain` rewrites the site's domain on restore - the path for **migrating a
  site to another domain** (build on a temporary domain, then move content, config
  and accounts to the final one), as well as disaster recovery. It sets `domain`
  and renames `site_name` and `site_url` where they name the old host, as
  `lazysite-sites move` does in the container (the same code), and says what it
  changed; a value that does not name the old host is left alone.
