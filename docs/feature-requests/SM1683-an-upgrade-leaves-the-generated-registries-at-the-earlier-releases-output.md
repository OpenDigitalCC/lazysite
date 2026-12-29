---
id: SM1683
title: "SM1683: an upgrade leaves the generated registries at the earlier release's output"
subtitle: "After the upgrade to 0.17.23 the edge test site's sitemap.xml and llms.txt were byte for byte the copies of 27 December until the registries were cleared by hand. The upgrade drops rendered pages and no registry output."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - raised by the testing agent from the edge test site, 29 December 2026 (0.17.23). Read at this commit: the upgrade unlinks only .html files under lazysite/cache, and the registries are cached there with other names; they rebuild after a four-hour age. Why the edge copies were unchanged at 11:44 was not shown."
raised: 2026-12-29
raised-by: "the lazysite testing agent, from the edge test site, 29 December 2026"
area: installer
---

# What was seen

The edge test site was upgraded from 0.17.20 to 0.17.23 between the testing agent's hourly reads of 10:17 and 11:17 UTC on 29 December 2026. At 11:44 UTC, with every page already rendered by 0.17.23:

- `/sitemap.xml` was 1,419 bytes and byte for byte the copy of 27 December (no `<lastmod>`).
- `/llms.txt` was 1,722 bytes and byte for byte the copy of 27 December (the text with "(SM825)").

The agent then called `regenerate_registries` over MCP. On the next request `/sitemap.xml` was 1,963 bytes with `<lastmod>` on every entry, and `/llms.txt` was 1,770 bytes, the 0.17.23 text. The templates had been replaced (SM1671 holds on the edge test site) and the generated files had not been rebuilt by the upgrade. The agent cleared them 27 to 87 minutes after the upgrade and did not wait longer, so it does not know whether they would have rebuilt by themselves.

The effect: a site that upgrades shows none of SM1665, SM1669 or SM1671 in its registries until a page is saved or the registries are cleared.

# What the code at this commit shows

Read at `31ce57498`.

- **Where a registry is kept.** `_registry_cache_path` (`lazysite-processor/registries.pm:1437`) gives `$REGISTRY_CACHE_DIR/<content root key>/<name>`, and `$REGISTRY_CACHE_DIR` is `$CACHE_BASE/registries` (`lazysite-processor.pl:437`), so `lazysite/cache/registries/<key>/sitemap.xml`, `llms.txt`, `feed.rss` and `feed.atom`.
- **What the upgrade clears.** On an upgrade `install.pl` calls `invalidate_rendered_html` (`install.pl:1432-1434`). That function walks `lazysite/cache` and unlinks a file only when its name ends in `.html` (`install.pl:2858` and the test at `:2874`); its own comment says "Only the rendered .html is dropped, never the whole cache directory". A registry output is named `sitemap.xml`, `llms.txt`, `feed.rss` or `feed.atom`, so none is touched. No other place in `install.pl` names `cache/registries`. The restore path (`install.pl:846-848`) removes the whole cache, but that is a restore, not an upgrade.
- **What clears them otherwise.** `_invalidate_registries` (`lib/Lazysite/Manager/Files.pm:2016`) unlinks the outputs of every content root. It is called from the content actions of the same file (`Files.pm:1282, 1424, 1666, 1746, 1819`; its comment at `:1845` names create, delete and move) and by `regenerate_registries` (`action_regenerate_registries`). This matches the testing agent's reading, "until a page is saved or the registries are cleared".
- **Whether they rebuild by themselves.** Yes, by age. An output is stale when it is missing or its modification time is four hours or more old (`_registry_stale`, `registries.pm:1110-1114`; `$REGISTRY_TTL = 14400`, `lazysite-processor.pl:393`). `update_registries` checks this (`registries.pm:1156-1169`) and runs after a page's render is written (`lazysite-processor/pipeline.pm:1276` and `:1389`); a request for the registry itself checks it too (`_serve_registry`, `registries.pm:1527`). A stale output is served as it is and rebuilt by a detached child (`registries.pm:1178`, `:1529`, `_schedule_registry_rebuild` at `:1583`), so the first request after the age still gets the old text and a later one the new. A missing output is built inside the request (`registries.pm:1163-1166`, `:1523-1525`).
- **A second holder of the old copy.** A registry is sent with `Cache-Control: public, max-age=14400` (`registries.pm:1556`). A shared cache or a browser may hold a copy for up to four hours after the engine has a new one. SM442 recorded the same confound (the plain address served old, the same address with a query string served new).

# What the code does not settle

- Why the edge test site's two files were the 27 December bytes at 11:44. If they had been rebuilt on 29 December before the upgrade, from the earlier template, their age at 11:44 was under four hours and the code leaves them until it reaches four hours (on that reading, up to about 14:30 UTC) and then rebuilds on a request. If they were older than four hours, the first request at 11:44 would have been served the old copy while the rebuild started. Neither reading was checked: the files' modification times were not read, and the agent did not fetch twice before clearing. The edge site's front proxy was not read, so a held copy of the four-hour kind cannot be ruled in or out.
- Whether the edge test site's cache directory is the default one (the processor takes it from `LAZYSITE_CACHE_DIR` when that is set, `lazysite-processor.pl:399`).

# The smallest fix seen

In upgrade mode, beside `invalidate_rendered_html`, unlink the registry outputs under `lazysite/cache/registries` (every content root's directory and the files in it), under the same guard against a linked cache directory (`_held_dir`, `install.pl:2865`). They are then missing, and the first request for any of them builds them in that request, as after a page save. The cost is one scan per content root at the first request after an upgrade; `registries.pm` quotes SM1069's 1.5 to 3 s for an 1,800-rule fixture. Nothing else changes.

A narrower form clears them only when one of the four registry templates changed in that upgrade. It needs the installer to know that, which the plan holds for seeded files (SM1671), but it was not read for this filing.

# For the owner to rule

- Whether an upgrade clears the registry outputs on every upgrade (the simple form) or only when a registry template changed.
- Whether the four-hour public cache lifetime on a registry is meant to outlast an upgrade by up to four hours (not new; named here because it is the other half of what an operator sees after one).

# Seen beside

Four things the same pass saw. They are recorded here and not filed apart.

- **The windowed visitor-statistics call takes 19 to 30 s on the edge log.** The note's figures: `analyse_visitors` over a 30-day window, first call 30.0 s (92 log files, 23,248,054 bytes read, 169 set files written), then 19.2, 19.5 and 20.0 s (with `by_account`). The agent reads this as the `by_host` path, which SM1643 lists under "Not done" and SM1647 files. At this commit `extensions/stats.pl` runs the `by_host` summary only when it is asked (`:934` and `:939`); whether the windowed call the agent made asked for it was not read, so the attribution is the agent's and not confirmed here.
- **No door removes an unused OAuth client.** The test left two (`zz95-plain` and an accented-name one). At this commit `_prune_unused_clients` (`lib/Lazysite/Auth/OAuth.pm:286`) drops a client that carries the registration mark, never completed an authorisation and is older than `oauth_register_unused_days` (7), but only when the store has reached its total (`:349-350`, default 500, `:172`), and it keeps a client from before the marks (`:163-168`). `revoke_partner` (`:584`) acts on a token's partner, not on a client. No action of that kind was found in `lib/Lazysite/ControlApi/Actions.pm`; the manager pages were not searched for one.
- **Enabling the robots extension wrote a `robots.txt` into six other content roots of the instance.** The extension's roots are `Lazysite::Manager::Files::registry_roots` (`extensions/robots/lib/Lazysite/Robots.pm:171-177`), the document root and each domain's content root that is a directory (`Files.pm:1931`), and enabling writes each (`Robots.pm:617`, `_write_root` at `:554`). So the six are the other domains' roots of that instance. Whether those domains are meant to receive the file was not read.
- **The sitemap and the feeds write a space-named page's address with a raw space.** `sitemap.xml.tt:5`, `feed.atom.tt:13-14` and `feed.rss.tt:14,19` write `page.url` through `html` only; `llms.txt` percent-encodes it (SM1669). The agent saw `<loc>https://.../zz95 space</loc>`, which parses as XML. The 0.17.22 entry says the sitemap and feeds are unchanged; this is as built. Whether a space in a sitemap address should be `%20` was not ruled.

# Related

SM1665, SM1669, SM1671 (the templates and the upgrade that replaces them), SM1152 (the detached rebuild), SM442, SM1643, SM1647, SM1684 (the same pass).
