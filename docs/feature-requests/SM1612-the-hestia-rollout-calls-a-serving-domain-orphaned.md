---
id: SM1612
title: "SM1612: the Hestia rollout calls a serving domain \"orphaned\" and prints the command that deletes it"
subtitle: "The 0.17.20 rollout listed 32 domains on the lazysite template with no registered site as orphaned, said each one's site was deleted, and named v-delete-web-domain as a remedy. The list holds domains that serve a site."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-20
raised-by: "the lazysite dev agent, from the owner's 0.17.20 rollout output on the Hestia host, 20 December 2026"
area: installer
---

# What happens

The rollout's findings ended with:

> [32] orphaned (on the lazysite template, no registered site) - its site was deleted and its web domain was not; change the domain's web template in Hestia (v-change-web-domain-tpl USER DOMAIN default) or delete the domain (v-delete-web-domain USER DOMAIN). This rollout changes neither

The 32 include lazysite.io, sites.lazysite.io, opendigital.cc and ctrl-exec.com. "No registered site" is read from the package's registry; a domain whose site was installed another way (a per-site tarball engine, ruling 203, or anything installed before the debs took Hestia over in 0.17.12) has no entry there and is reported as deleted. Confirmed on the host by the sites agent (20 December): `/etc/lazysite/sites.d/` held one entry, edge itself, written by this rollout. The updater calls a template domain orphaned when the registry is readable, has at least one entry and does not name it, so all 32 others were reported deleted; from outside, 24 of the 32 answered with a lazysite engine version (the other eight were not tested).

The rollout rightly leaves them alone. The fault is the text: it states a cause it has not checked, and an operator who follows it deletes a serving domain.

# What is asked

1. Call a domain orphaned only when its docroot holds no lazysite tree (no engine, no `lazysite/` directory); one that holds a tree but is not registered is its own class, "not registered (installed another way)", with the way it was found (engine path, version if readable).
2. Never print a delete command for a domain whose docroot holds a site; for the unregistered class, name the registration step instead (or say none exists yet).
3. Tests: a registered site, an unregistered tree, and an empty docroot on the template each land in their own class with their own text; no delete command for the first two.

# Order

Small and safety-relevant; before the next rollout on a host with unregistered sites.
