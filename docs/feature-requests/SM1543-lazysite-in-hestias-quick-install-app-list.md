---
id: SM1543
title: "SM1543: lazysite in Hestia's Quick Install App list"
subtitle: "A lazysite entry in the panel's app list for a web domain, as a thin layer over the deb. Declined: the deb's own command is the way (ruling 364)."
brand: plain
standard-margins: true
status: declined
raised: 2026-12-02
raised-by: "the release manager, 2 December 2026"
area: hestia
status-note: "DECLINED, ruling 364 (2026-12-02): the preferred way to turn lazysite on and off for a Hestia domain is the deb's lazysite-hestia-domain command (deploy / remove), not a Quick Install panel app. Kept with its proposal and its open questions, under 'If it is reopened'. The switch-back that makes `remove` a complete off is built in n970."
---

# What is asked

A lazysite entry in Hestia's "Quick Install App" list for a web domain, as a thin layer over the deb: the operator picks lazysite for a domain in the panel and the domain is on lazysite.

# Decision

Ruling 364 (2026-12-02): the preferred way to turn lazysite on and off for a Hestia domain is the deb's `lazysite-hestia-domain` command (`deploy` / `remove`), not a Quick Install panel app.

`lazysite-hestia-domain deploy USER DOMAIN` turns lazysite on for a domain and `lazysite-hestia-domain remove DOMAIN` turns it off. The command is scriptable, runs as root where the host's units and templates need it, and is the one path SM1540 proved on a real Hestia host.

# History

SM139 (archive), increment 4, 2026-07-10, chose the `lazysite-hestia-domain` command over a panel app and named the panel app as a later layer:

> **hook-shaped command** (lazysite-hestia-domain). The command shape needs nothing from Hestia's app framework, is scriptable/cron-able, and exercises the increment-2 provisioning model directly; a panel-native "quick install app" remains a possible future layer that would only wrap the same command.

# If it is reopened

The proposal, kept as the proposal and not as fact:

- **The deb is required on the host,** because it ships the templates, the pool launcher and the units, which need root, and the panel installs as the user.
- **The site is laid as the user,** with `install.pl`, which already runs as the site's user.
- **The domain is switched to `lazysite-fcgi` or `lazysite-app`.**
- **A sysop name in the form** for the claim.

To find out first, on a lab Hestia host (none of these is known yet):

1. Do apps added to Hestia's installer folder survive a Hestia upgrade, or must the deb re-add them?
2. Does a template switch from the panel run the template's script as root, so the pool starts without a separate root step?
3. Can the form carry what `deploy --sysop` does, or is the claim a second step?
4. Is a panel-installed site in the fleet (the `/etc/lazysite/sites.d` registry, channel and rollout) like any other?

It depends on SM1540, the takeover (proved), and on HPS making ctrl-exec available on tenant machines, so that the lab check runs without the owner approving each command.

# A candidate follow-up from this filing

`remove DOMAIN` left switching the domain's web template back to the operator. A complete "off" puts back the template the domain had before the deploy, which the deploy would have to record. The switch-back is built in n970: the first deploy records `prior_template=` (and `prior_proxy=`) in the registry entry, and `remove` sets them back through `v-change-web-domain-tpl` and `v-change-web-domain-proxy-tpl`.

Filed by the lazysite developer agent.
