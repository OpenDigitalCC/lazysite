---
id: SM1693
title: "SM1693: a site answers 500 while it is upgraded"
subtitle: "Production sites on a Hestia host were upgraded one at a time to 0.17.23 and a 500 was reported by a visitor during the upgrade. The deploy holds no request and shows no page while the engine's files are replaced and the pool is restarted."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - reported by the owner, 29 December 2026: a visitor saw a 500 during a per-site Hestia upgrade to 0.17.23; the site, address and step are unknown. Read at this commit: the deploy takes no lock, sets no flag and replaces engine files one by one, then restarts the pool. Wait or page, the longest wait, the page and whether the web server templates may change are the owner's to rule."
raised: 2026-12-29
raised-by: "the owner, 29 December 2026"
area: installer
---

# What was reported

The owner, 29 December 2026. Production sites on a HestiaCP host were upgraded one at a time with the per-site deploy (`installers/hestia/lazysite-hestia-deploy.sh USER DOMAIN`), from 0.17.2 and from 0.17.20 to 0.17.23, each after its update channel was moved from stable to edge. A 500 error was reported during the upgrade. The owner's words: "500 error was reported during upgrade, that should not happen, file that there should be some wait or other page shown instead of 500".

Which site, which address and at which step is not known. No log was read for this filing.

# What the code at this commit shows

Read at `f52816993`. Line numbers are of that commit. Nothing was run, and no step was timed.

## The deploy's steps, in order

The shell deploy is `installers/hestia/lazysite-hestia-deploy.sh`; the deb tool's port, `deploy` in `tools/lazysite-hestia-domain.pl`, composes the same steps in the same order (`cmd_deploy`, `:2906`). Line numbers below are the shell's, and the port's sub for each is named.

1. **Channel check**, `:982` (`deploy_channel_check`, `:2608`). Reads `lazysite.conf` and the manifest. Touches nothing.
2. **Web template.** An upgrade leaves the Hestia template as it is, `:1014-1022` (`deploy_template`, `:2628`). Only a first deploy, a removed domain put back, or `LAZYSITE_APPLY_TEMPLATE=1` applies it.
3. **Ownership pass**, `:1034-1038` (`deploy_ownership`, `:2668`). `chown -R` of the docroot, the engine tree, `cgi-bin`, and the sibling `lib`, `extensions` and `tools`.
4. **`install.pl --mode upgrade` as the site user**, `:1069` (`deploy_install`, `:2693`). `cmd_install` (`install.pl:1203`) runs, in order:
   - `restore_asides` (`:1215`), the plan (`:1332`), the backup (`:1369`, which reads the site and writes the backup);
   - **the file step**, `execute_plan` (`:1382`, defined `:2887`). Each file is written to a temporary name in its own directory and renamed over the old one, with the old file's mode and owner copied first (`_put_nofollow`, `:3251-3305`, rename at `:3302`; reached by `install_file`, `:3751`). Files follow the manifest's order, and a file that left the manifest is removed after all the installs (`compute_plan`, `:2749-2775`; the remove step, `:2936`). A new file takes its final mode after the rename (`install_file`, `:3751-3783`);
   - `post_install_steps` (`:1385`), the integrity check (`:1391`), the handler conversion (`:1413`, a child process running the installed tool), the retired conf keys (`:1420`);
   - **`invalidate_rendered_html`** (`:1433`, defined `:2858`) unlinks every cached `.html` under `lazysite/cache`, so each page is rendered again by the new engine on its next visit;
   - the one-time steps (`run_once_steps`, `:1453`, defined `:1140`); the hook index rebuild (`:1468`); `finish_moved_pages` (`:1477`), the pay page, below; the capability top-up (`:1490`);
   - `write_state` (`:1498`). The state records the new version here, at the end, so a run that is killed earlier leaves the old version in the state and a mixture of files on disk.
5. **Verify** the installed code against the manifest, `:1118` (`deploy_verify`, `:2722`).
6. **Cache and permission pass**, `:1150-1178` (`deploy_permissions`, `:2748`). `rm -rf lazysite/cache/tt`, then `chown -RP` and `chmod` (directories 2775, files 664) over the docroot and a moved engine tree, then the stores and secrets are set again.
7. **nginx reload.** Only with `LAZYSITE_RELOAD_NGINX` set, `:1188-1193` (`deploy_reload_nginx`, `:2772`).
8. **The pool**, `pool_sync` (`:1265`; in the port `deploy_runtime`, `:2832-2838`), then `pool_on` (`:857`):
   - the launcher, its defaults and the unit are installed from the release when they differ (`:797-811`), the pool conf is migrated (`:827-828`), the Hestia template is installed when older (`:831`);
   - **the pool is restarted** if it runs (`systemctl restart`, `:865-868`), or started (`:870`), and the deploy waits until it answers on its socket, up to `LAZYSITE_POOL_WAIT`, default 15 seconds (`:873`, `pool_wait_serving`, `:450-458`);
   - a site already on the pool whose rendered vhost is older than the release's templates is rebuilt with `v-rebuild-web-domain` (`:879-881`, `:527-531`); a site on `lazysite-app` is switched with `v-change-web-domain-tpl ... lazysite-fcgi` (`:887`) and rebuilt if stale (`:890-892`);
   - Apache is asked for `/` to prove the vhost reaches the pool (`pool_routes`, `:543-577`).
9. **The persistent runtime** is restarted if it runs, `:1306-1309`. It serves no visitor.
10. **The final check** `lazysite-check.pl --fix` as root, `:1361`, which repairs modes and ownership it finds wrong.

What Hestia does inside `v-change-web-domain-tpl` and `v-rebuild-web-domain` (render the vhosts, reload the web servers) is Hestia's and is not in this repository. It was not read.

## What a request meets, step by step

- **No step holds a request.** `install.pl`, the shell deploy, the deb tool and `lazysite-cli.pl` contain no `flock`, and no lock or flag file that a request reads. No release of the engine reads one, apart from the maintenance switch below.
- **Steps 3 and 6.** Ownership and modes change under a running site. Whether any request fails during them was not examined.
- **Step 4, the file step, is atomic for one file and not for the set.** A reader of one file sees the old or the new. A request can load a processor from the old release and a module from the new, or a file the plan has not yet reached, or (after the installs) a module the old code still asks for that the remove step has taken away. The engine's files sit in four roots, `cgi-bin`, `lib`, `extensions` and `tools` (`deploy.sh:1036`), and no step swaps any of them as a whole.
- **A plain CGI site reads the engine fresh on every request.** `UPGRADE.md:44` says so and says a pooled site holds the previous engine in memory.
- **A pooled site is mixed too.** The worker renders pages with the engine it loaded, but it loads a module on first use from the docroot's `../lib` (`_lazy_lib`, `lazysite-processor.pl:2328-2352`), so a module first needed during the file step comes from whatever is on disk. The surfaces the pool relays (forms, the manager API, MCP, DAV) are run as a new child from the files on disk for each request (`lazysite-processor/front-door.pm:563-585`). Two answers there are a 500 by the code: a script that is not found (`:503-505`, and the auth wrapper `:519`), and a child that sent nothing, which a script that does not compile does (`:653-656`; the warm-fork path `:694`).
- **Step 4, the hook index.** The file step runs at `:1382` and the hook index is rebuilt at `:1468`. In that interval an extension's hooks and pages are served from the previous release's index (the reason SM1590 gives for the pay page).
- **Step 4, the pay page (SM1587, SM1590, SM1630).** When a site's state holds an unedited `pay.md` that the new manifest moved into the payments extension, the plan has a remove step named for the extension (`compute_plan`, `:2749-2765`). `finish_moved_pages` (`:1477`, defined `:1610`) moves the copy and its renders aside, runs the installed processor for the page, and puts them back (`engine_serves_page`, `:1665`). While the copy is aside `/pay` has no source; the processor probe waits up to 60 seconds (`page_status`, default 60 at `:1809`). A run killed in that time leaves a hidden `.pay.md.sm1590-aside`, which the next run puts back first (`restore_asides`, `:1759`). SM1590 settled the 404 between the file step and the index rebuild; SM1630 settled a page left aside. The CHANGELOG puts SM1590 in 0.17.20 (`CHANGELOG.md:173`) and SM1630 in 0.17.22 (`:98`). SM1592, which the request for this filing names with the pay page, is the container's pool conf (`CHANGELOG.md:178`), not the pay page.
- **Step 8, the pool restart.** The unit has `Restart=always`, `TimeoutStopSec=5` and `RuntimeDirectoryPreserve=yes` (`installers/systemd/lazysite@.service`). The launcher removes a stale socket and binds a new one when it starts (`tools/lazysite-pool.pl:211-218`). From the old process's stop to the new bind there is a socket path with no listener behind it; whether a stop removes the path was not read. What Apache answers for a connection to it is not in this repository, and was not confirmed. The deploy's own probe of the socket (`pool_answers`, `:412-448`) is a check that follows the restart. It holds no visitor.
- **Step 8, the vhost.** The rebuild or template switch makes Hestia render the vhosts. Whether the web servers are reloaded, and what a request meets during that, is Hestia's and was not read.
- **Which layer answers which code, as far as the code says.** The pool's front door answers 500, 503 (relay cap, `Retry-After: 2`, `front-door.pm:441-443`), 504 and 413 itself (`_front_fail`, `:337-345`). The launcher answers 503 with `Retry-After: 300` when a site's own processor, processor parts or `lib` are missing or unreadable at the pool's start (`tools/lazysite-pool.pl:388-452`). No shipped template (Hestia's nginx or Apache templates, or the nginx and Apache examples) names an `error_page` for 502, 503 or 504, or a `Retry-After`; the only `error_page` is the internal 418 (`installers/hestia/lazysite-proxy.tpl:132`). So a 502, 503 or 404 from nginx or Apache during an upgrade would be that server's own stock answer, and no run of this repository's code was made to see one.

## What exists today that holds requests or shows a page

- **A maintenance switch, SM1118 (0.16.1; SM1297 let it be cleared).** `maintenance: on`, `maintenance_page` and `maintenance_until` in `lazysite.conf` (`lib/Lazysite/Maintenance.pm:1-40`). The processor's gate (`lazysite-processor.pl:1499-1503`, `lazysite-processor/gates.pm`) sends a page request by 302 to the maintenance page, which answers 503 (`docs/SECURITY.md:1531`); the machine doors answer 503 with `Retry-After` (`gates.pm:89-92`). A request whose account holds `maintenance_access` gets through. The default `Retry-After` is 3600 seconds (`Maintenance.pm:47`). The deploy and `install.pl` do not read or set it. It is the engine's own gate, so it holds only for a request that reaches the engine, and the engine is what an upgrade is replacing.
- **The pool's refusals.** The 503 for a site whose engine is missing at the pool's start (above), and the relay cap's 503 (above). Neither is raised by an upgrade in progress.
- **The container's waker.** In the container, a first request to a site that is not running is held up to `LAZYSITE_WAKE_BUDGET` (60 seconds), then answered 503 with `Retry-After: 5` (`installers/docker/README.md:245`, `installers/docker/lazysite-waker:81`). It is the one place in the code where a request is held while a site is brought up, and it is the container's, not Hestia's.
- **A swap by rename, SM756.** `Lazysite::Manager::Themes::_swap_in` (`lib/Lazysite/Manager/Themes.pm:1553`) stages a theme beside the live one and swaps by rename. It is for a theme directory, and none of the engine's roots is swapped that way.
- **Earlier filings.** A search of the filings and the CHANGELOG for "maintenance", "during the upgrade", "mid-upgrade", "while the installer", "during an upgrade", "while an upgrade", SM1590, SM1592 and SM1630 found no filing that asks for requests to be held or a page shown while the engine is replaced. SM1590 and SM1630 are about the pay page alone. SM1118 and SM1297 are about an operator switching the site into maintenance. `docs/RELIABILITY.md:37` lists "upgrade windows" as the reason the manager and DAV target is 99.5 per cent, and none for page serving.

## Does a jump across releases lengthen the window

From 0.17.2 to 0.17.23, against one release, as far as the code says:

- **The one-time steps.** The steps in `run_once_steps` (`install.pl:1140-1201`) are `extensions-rename` (SM1142, shipped 0.16.4), `login-rate-limit-on` (SM798), `form-handler-on` (SM1673) and `address-profiles-converted` (SM1345, shipped 0.16.5). A step recorded in a site's state is not run again. The first three of those shipped before 0.17.2, and `form-handler-on` is in the CHANGELOG's Unreleased section (`:61`), so it is not in 0.17.23. The sites' state files were not read, so whether any of them still lacks one was not seen. `extensions-rename`, if it ran, moves a directory and rewrites the extensions list in `lazysite.conf` after the file step (`:1453`); its own warning for a conf it could not rewrite says every extension reads as off until it is (`:2514`).
- **The engine tree move.** `migrate-engine-tree` is a separate command (`tools/lazysite-cli.pl:1972`; `UPGRADE.md:1714`: "unrelated ... whenever"). The deploy does not run it; it only finds the tree where it is (`lazysite_dir`, `deploy.sh:80-84`). The move itself is one rename of the tree (`lib/Lazysite/Paths.pm:209`) done by the operator. The brief's reading, that a jump runs it, does not hold at this commit.
- **The pool.** The pool is the default from 0.17.4 (`CHANGELOG.md:635`). A site at 0.17.2 is on `lazysite-app`, so the deploy takes the first-switch branch of `pool_on` (`:887-896`: a start, a template change, a rebuild when stale, a route probe), which a site already on the pool does not take. Whether the 0.17.20 sites were on the pool was not seen.
- **The pay page.** SM1587 moved the page in 0.17.18, so a site that has held an unedited `pay.md` since before it gets the remove-and-probe step above on its first upgrade past 0.17.18. A site at 0.17.20 has had SM1590's code since its own upgrade.
- **More files.** The plan is longer the further the site is from the release. The number of files between 0.17.2 and 0.17.23 was not counted.

No step time was measured, so the length of the window for either jump is not known.

# What was not established

- Which site, which address and which step the visitor met a 500 at; the web server logs and the engine's logs were not read.
- Which layer answered it: the web server for a CGI that failed or a socket with no listener, the pool's front door, or the engine.
- What Apache or nginx answer for a connection to a socket with no listener, for a CGI that ends before it sends headers, and while Hestia reloads. None of it is in this repository.
- Whether `systemctl stop` removes the socket path, and whether `install(1)` replaces the launcher and the unit by rename.
- What Hestia's `v-change-web-domain-tpl` and `v-rebuild-web-domain` do to a running site.
- Any step's time, the sites' install state, and the count of files between the two jumps' releases.
- Whether the deb tool's `deploy` differs from the shell in any way a request meets. It was read in outline (the sub for each step) and not line by line.

# The ways the window could be closed

Not designed, and nothing is chosen. Each is a way the code allows. For each, what it would touch and what it cannot cover.

1. **Requests wait for the installer.** The deploy (and `install.pl`) takes a lock file for the length of the file step and the pool restart, and the engine's entry points wait on it for up to a bound before they run.
   - Touches: `install.pl`, both deploys, and every entry that runs engine code: the processor and its parts, the pool's front door, the relay, the auth wrapper, the form handler, DAV, MCP. The core stays small (ruling 370) and the render path stays free of `Lazysite::` modules (lint 215), so the check would be in the scripts themselves.
   - Cannot cover: a request already running when the lock is taken; a request the web server answers without the engine (static files nginx serves directly); the socket gap of a pool restart, since a stopped pool runs no check; the web server reload. The release that carries the check is not protected when it is installed over one that lacks it, since the old code does not look.
2. **A static page with 503 and `Retry-After`, served by the front door while a flag file stands.** nginx (and Apache) check for the flag and answer from a file, so no engine code runs.
   - Touches: the Hestia templates, `lazysite-proxy` (nginx) and the Apache templates, and the examples under `installers/nginx` and `installers/apache`; the deploy writes and removes the flag; the page is a shipped file. A site's rendered vhost keeps the old template until it is rebuilt (`deploy.sh:502-520`, `pool_vhost_stale`), so a template change reaches a host only after a refresh on that host, and each site on it is rebuilt, which is a web server reload per site.
   - Cannot cover: a request already running; the time before the flag stands and after it is removed; the web server reload itself; a site whose vhost has not been rebuilt.
   - The existing maintenance switch (SM1118) answers the same shape from the engine. It needs no template change and no new release for a site of 0.16.1 or later. It has the limits of the first way: it is the engine's own gate. Its 302 sends a page request to the maintenance page, and its `Retry-After` default is 3600 seconds (`Maintenance.pm:47`).
3. **The engine's files swapped by one rename.** `install.pl` lays the new release beside the old and renames it into place, as `_swap_in` does for a theme.
   - Touches: `install.pl` (the file step and its nofollow writers), the deploys, the pool launcher (which reads the processor, parts and `lib` from `cgi-bin` and `../lib`, `tools/lazysite-pool.pl:404-410`), the template hook and the ownership pass. The engine's files are in four roots, so one rename would need either one directory that holds all four or an indirection such as a link, which the installer's writers refuse by design (`CHANGELOG.md:118`, SM1632). The domain root is mode 0551 (`deploy.sh:1031`), so a rename in it is done as root, not as the site user `install.pl` runs as.
   - Cannot cover: a request already running with the old files open; a pooled worker holding the old engine in memory, which still needs the restart; the socket gap of that restart; the web server reload; the site's own files in those roots (an extension's state, a theme).

The pool restart's socket gap and the web server's own reload are in none of the three. A fourth way would be to start the new pool beside the old and hand the socket over; the unit and launcher bind one path (`lazysite-pool.pl:211-218`), and nothing here is designed for it.

# What is the owner's to rule

- **Wait or page.** Whether a request waits (the first way), is shown a page (the second), or both.
- **The longest wait.** The code has 5 seconds for a relayed request over the cap (`front-door.pm`, `RELAY_WAIT`), 15 seconds for the deploy to wait for a pool (`LAZYSITE_POOL_WAIT`), 60 seconds for the container's waker, and up to 60 seconds for the pay page probe. None was set for an upgrade.
- **The page's text and its status code.** Whether it is a 503 with `Retry-After`, and the value, and what the page says (the maintenance page's default is `/maintenance`, `Maintenance.pm:46`).
- **Whether the web server templates may change.** The standing rule is that nothing is added to nginx beyond the shipped templates, and a template change needs a refresh on every host.
- **Whether the deploy may use the existing maintenance switch**, and so write `lazysite.conf` during an upgrade, and who may get through (`maintenance_access`).
- **Whether the batch updater and the deb tool take the same change**, so the shell and its port stay in step (parity tests hold some of the pair to each other, for example `t/tools/894` for the pool limits, `deploy.sh:633`).

# Related

SM1118 and SM1297 (the maintenance switch), SM1587, SM1590 and SM1630 (the pay page across an upgrade), SM756 (a theme swapped by rename), SM1683 (what an upgrade leaves behind), SM1632 (the installer's writers refuse a planted link).
