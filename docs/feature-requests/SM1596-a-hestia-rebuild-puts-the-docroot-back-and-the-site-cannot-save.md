---
id: SM1596
title: "SM1596: a Hestia rebuild of a domain puts the docroot back to 2751, and a site cannot save until root repairs it"
subtitle: "Hestia's own upgrade or a rebuild of a domain resets the docroot and lazysite/git to Hestia's modes. The manager then cannot save, and a site's AI guesses the cause. The site should repair itself on the rebuild, say what happened when a save fails, and have a narrow fallback for hosts where the repair does not run."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-19
raised-by: "the owner, from a client site on a Hestia host after a Hestia upgrade"
area: install
---

# What happens

On 19 December 2026 a client site on a Hestia host could not save. `lazysite check` on that site showed two failures:

- the docroot was 2751, not group-writable, so the CGI could not create or rename any page;
- `lazysite/git` was 2775, world-accessible.

These are the modes SM1236 recorded after a manual `v-rebuild-web-domain` on three other sites (dhcf.eu, oca-odoo.com and stuartjmackintosh.com). On this host Hestia had just been upgraded; the owner takes the upgrade to be the likely cause. That fits: Hestia re-renders domains on an upgrade, and a re-render sets the docroot's mode.

`lazysite check --fix` run as root repairs both. SM270 made the check report a non-writable docroot as a failure and repair it under `--fix`; SM1236 made every hint that names `v-rebuild-web-domain` also name the repair. Neither stops it happening again. It recurs: after every Hestia upgrade, panel change of a domain's template, SSL or aliases, or manual rebuild.

The site's AI told the client that "the website folder's permissions changed, probably when the page files were last edited under your own login". Editing files as the site user does not change the docroot's mode. lazysite gave it nothing better to go on: a failed save says only that it failed.

# What is asked

1. **The repair runs on the rebuild.** lazysite ships its own Hestia templates (SM1196). Find out, on the Hestia lab host, whether Hestia runs a script that ships with a domain's web or proxy template when it rebuilds the domain (and on an upgrade's rebuild), with what arguments and as which user. If it does, ship one with lazysite's templates that sets the docroot to 2775 and `lazysite/git` to 2770, and nothing else. A test on the lab host: upgrade or rebuild, then save from the manager.
2. **A failed save says why.** When the manager cannot write into the docroot, the answer names the likely cause (the domain was rebuilt, for example by a Hestia upgrade) and the one command that repairs it, so that neither the person nor a site's AI has to guess. The same text in the MCP tool's error.
3. **A fallback where item 1 does not run.** An optional root timer, installed only when the operator asks, that sets only those two modes on lazysite sites and logs what it changed. It changes no owner and nothing else.
4. **The check after an upgrade.** The Hestia upgrade notes in the install guide say to run the check with `--fix` after a Hestia upgrade, until item 1 is proven.

# Not asked

- No change to which modes lazysite expects.
- No change to the 21 warnings on that site about the shared `www-data` group (SM1361 R1 territory); they are separate.

# Order

A fix, so it may land during the feature freeze. Item 2 first (no host needed), item 1 on the Hestia lab, item 3 only if item 1 cannot be made to run.
