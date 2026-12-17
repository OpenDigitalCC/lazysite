---
id: SM1571
title: "SM1571: the packaged vhost tools cannot find their modules"
subtitle: "/usr/bin/lazysite-nginx-vhost, installed by the deb, dies at startup with Can't locate Lazysite/DomainRewrites.pm: it looks beside /usr/bin and on the system @INC, and the deb puts the modules in /usr/share/lazysite/lib."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-09
raised-by: "lazysite (SM1556's deb-smoke, diagnostic run 20261209T214231Z-9a70fd4774 on aidev-ctr-1)"
area: packaging
status-note: "SHIPPED (0.17.14): BUILT on claude/deb-install-works-on-a-clean-host: lazysite-nginx-vhost, lazysite-apache-vhost and lazysite (its Paths loader) add $bin/../share/lazysite/lib to their candidates, so /usr/bin finds /usr/share/lazysite/lib with an empty PERL5LIB. lazysite-hestia-domain loads no Lazysite module. t/tools/31 stages the deb layout and runs all four; removing the fix fails it."
---

# What happens

- **The failure.** On a clean Debian 13, after `apt-get install` of lazysite-common and lazysite-nginx, `lazysite-nginx-vhost add smoke.test --docroot ...` exits 2:

  ```text
  Can't locate Lazysite/DomainRewrites.pm in @INC (... /usr/bin/../lib /etc/perl ... /usr/share/perl5 ...)
  BEGIN failed--compilation aborted at /usr/bin/lazysite-nginx-vhost line 38.
  ```

- **Why.** `tools/lazysite-nginx-vhost.pl`'s BEGIN block (SM366) tries `$bin/lib`, `$bin/../lib` and `$bin/../../lib`, which for `/usr/bin` means `/usr/lib`. Failing those, it falls back to the system `@INC`, on the comment's premise that a package install puts the modules there. The deb does not: `debian/lazysite-common.install` puts `lib` under `/usr/share/lazysite`.
- **Same shape.** `tools/lazysite-apache-vhost.pl` carries the same three candidates. It also has a `use lib "$FindBin::Bin/../lib"`, which is again `/usr/lib`. `lazysite-hestia-domain` should be checked as well. `/usr/bin/lazysite` (`tools/lazysite-cli.pl`) knows `/usr/share/lazysite` and worked in the same run.
- **With the path given,** that is with `PERL5LIB=/usr/share/lazysite/lib`, the tool wrote the vhost and the site served (run 20261209T220244Z-a016e7e050).
- **Why the tests missed it.** The tools are tested from the source tree, where `$bin/../lib` is right. No test runs them from where the deb puts them.

# What is asked

1. **The packaged tools find the payload.** Each tool the debs install in `/usr/bin` adds `/usr/share/lazysite/lib` to its candidates, or shares one bootstrap with `lazysite-cli.pl`.
2. **A test of the installed layout.** It stages the deb's file list (or `dh_install`'s output) and starts each `/usr/bin` tool with `--help` with an empty `PERL5LIB`. `deb-smoke` catches this end to end; a unit test catches it before a deb is built.
