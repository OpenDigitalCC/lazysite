---
id: SM1570
title: "SM1570: the install guide's nginx path ends in a site the health check refuses"
subtitle: "Followed as written on a clean Debian 13 with the debs, `lazysite provision` as the site user exits 4: the site's stores are siteuser:siteuser, the CGI runs as www-data, and the guide gives no root step that joins them."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-09
raised-by: "lazysite (SM1556's first deb-smoke run on aidev-ctr-1, 20261209T213701Z-d797665162)"
area: packaging
status-note: "SHIPPED (0.17.14): BUILT on claude/deb-install-works-on-a-clean-host: the guide gives the whole root sequence (site user; provision, exit 4 on a clean host; usermod and lazysite check --fix; the registry file; vhost and enable). provision stays site-user only; no new verb. deb-smoke-inside.sh and t/tools/946 follow the guide."
---

# What happens

- **The path.** `starter/lazysite/templates/docs/install.md`, "Apache or nginx without HestiaCP":
  1. `apt install` the Perl modules;
  2. `sudo -u siteuser lazysite provision --docroot ... --cgibin ... --domain ...`;
  3. `lazysite-nginx-vhost add` as root.
- **The run.** `deb-smoke` (SM1556) did exactly that in a fresh `debian:13` container, after `apt-get install` of lazysite-common and lazysite-nginx, with Recommends on. The site user was made with `useradd --create-home`, and the site's parent directory was given to it.
- **The result.** `provision` exited 4: "THE INSTALL COMPLETED AND THE SITE IS NOT SERVICEABLE YET". The health check reported 40 ok, 4 warnings and 15 failures:
  - every store (`lazysite-assets`, `auth`, `backups`, `cache`, `forms`, `layouts`, `logs`, `manager/locks`, `stats`) has group `siteuser`, where `www-data` is expected;
  - `auth/` cannot be traversed by `www-data`;
  - `forms/smtp.conf` cannot be read by it;
  - `nav.conf`, `lazysite.conf` and `logs/audit.log` cannot be written by it;
  - the private store cannot be written by the engine;
  - one warning: "`www-data` is not in the site's group `siteuser`".
- **Registration.** `provision` also said the registry `/etc/lazysite/sites.d` is not writable, so the site is not registered for fleet upgrades. It printed the file the admin is to write.
- **What made it serviceable.** Run as root after `provision`:
  - `usermod -aG siteuser www-data`;
  - `lazysite check --docroot ... --fix`, which then reported 47 ok, 3 warnings and 0 failures.

  With those two steps, the rest of the smoke passed (run 20261209T220244Z-a016e7e050, on the diagnostic branch `claude/sm1556-diag-past-the-site-step`, which is never offered): the vhost, fcgiwrap and nginx, the home page, a static file and `/search-index` (with SM1562's plugin added), and `apt remove` leaving the site's files.

# What is asked

1. **The guide's nginx and Apache paths are made whole.** They name the root steps a clean host needs, in order: the web server's user joins the site's group, `lazysite check --fix` runs as root, and the registry entry is made. The alternative is that a single root command does all three: `lazysite-nginx-vhost add` or a `lazysite provision` run as root with `--owner`.
2. **Which of the two is for the owner.** The guide says provision runs as the site user so that nothing in the site tree is made by root. A root step after it changes only groups and modes. The registry entry is root's work either way.
3. **The smoke follows the guide.** When the guide changes, `tools/deb-smoke-inside.sh`'s `site` step changes with it. Until then the smoke fails at `site`, which is the right result.
