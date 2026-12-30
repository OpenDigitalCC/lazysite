---
id: SM1696
title: "SM1696: --all names the live sites it skips"
subtitle: "migrate-engine-tree --all reads the registry only, and a live site on the host with no registry entry is passed over with no line. The owner ruled that --all keeps acting on registered sites only and names each one it skips."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found while building SM1682; ruled by the owner on 30 December 2026: \"Name them, skip them\". Read at this commit: migrate-engine-tree --all walks the registry only; upgrade --all starts from it and, with a registry, adds the Hestia-listed sites. Nothing names a live site left out. --all is to act on registered sites only and list the rest. Nothing is built."
raised: 2026-12-30
raised-by: "found while building SM1682, with the owner's ruling of 30 December 2026"
area: installer
---

# What was asked

Found while building SM1682: `--all` acts on the sites in the registry and says nothing of a live lazysite site on the host that has no registry entry. The owner ruled on 30 December 2026: "Name them, skip them".

So `--all` keeps acting on registered sites only. For each live site it skips because it is not registered, it prints a line that names the site and gives the command that registers it.

# What the code at this commit shows

Read at `4000b93a4` in `tools/lazysite-cli.pl`. This tool carries both verbs, `lazysite migrate-engine-tree` and `lazysite upgrade`. Nothing was run.

- **`migrate-engine-tree --all`.** `cmd_migrate_engine_tree` (line 1972) takes its targets from `read_registry()` alone (line 1989). With an empty registry it prints "no sites registered" through `_no_sites_registered` and returns 0. Nothing lists a site that is not in the registry.
- **`upgrade --all`.** `cmd_upgrade_all` (line 1431) reads the registry first (line 1432). With none it fails on a Hestia host, naming the Hestia updater (SM1307), and otherwise prints "no sites registered". With a registry it then replaces the list with `_all_sites()` (line 1456). `_all_sites` (line 607) is the registry entries plus the sites the Hestia lister names (`_discover_hestia_sites`, line 559), merged by docroot (SM1427). So on a host where the lister answers, `upgrade --all` already acts on an unregistered Hestia site and does not skip it. On a host with no Hestia list, a live site with no entry gets no line from either verb.
- **What `_all_sites` is for.** Its comment says registering one site had hidden every unregistered site on the host from check, repair, probe, upgrade, users and sites `--all`. It lists `migrate-engine-tree` in neither place, and the verb reads the registry directly.
- **What registers a site.** `provision` records the site in the registry at `/etc/lazysite/sites.d/` and refuses a site that is already installed (usage text, `lazysite-cli.pl` line 117 on). The Hestia deploy writes `/etc/lazysite/sites.d/DOMAIN` (`installers/hestia/lazysite-hestia-deploy.sh`, header line 26). I read no `lazysite` verb whose only job is to register an existing site, so the command the line should print is not settled by the code.

# What I could not confirm

- **How a live site is found on a host without Hestia.** The only discovery in the tool is the Hestia lister. No other way to tell a live lazysite site from a directory is in the code I read. What counts as a live site for this line is for the build to settle with the owner.
- **The registering command.** As above: `provision` refuses an installed site, and no existing-site registration verb was read.
- **That the brief's premise holds for `upgrade --all`.** The request names both verbs as reading the registry only. For `upgrade --all` that is true of the first read and not of the list it then acts on, as above.

# Points for the owner to rule

1. Where a live site is found from, on a host with no Hestia list.
2. The command the line prints, if no registering verb exists.
3. Whether the line is printed for a Hestia-listed site that `upgrade --all` already acts on. It would not be one the verb skips.

# Not checked

No run, with a registry or without. Other verbs that take `--all` (check, repair, probe, users, sites), which use `_all_sites` through `extract_site_targets` and were not read for what they print. The Hestia updater's own list.

# Related

SM1682 (where this was found); SM1427 (`_all_sites`, the registry and the Hestia list merged); SM1307 (`upgrade --all` on a Hestia host with no registry); SM1537 (`sites --registered`).
