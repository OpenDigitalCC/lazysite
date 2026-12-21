---
id: SM1594
title: "SM1594: the pool-limits check takes the container case only from the engine it runs from"
subtitle: "report_pool_limits decides that a site is a container site from a SHARED-ENGINE marker in --cgibin or the docroot's sibling cgi-bin; the launcher reads the marker only in its own tree, as report_pool_engine now does (SM1592)."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-18
raised-by: "the lazysite dev agent, from the independent review of SM1592"
area: install
status-note: "SHIPPED (next release) - the check's container case is the engine tree it runs from, as the launcher reads it: one helper (own_shared_engine) serves report_pool_limits and report_pool_engine. A marker in the site's cgi-bin or --cgibin no longer makes a limits line. Test: tools/1030."
---

# What happens

`report_pool_limits` in `tools/lazysite-check.pl` (about line 4774) takes its container branch when `-f "$CGI/SHARED-ENGINE" && !-l "$CGI/SHARED-ENGINE"`. `$CGI` is `--cgibin`, or the docroot's sibling `cgi-bin` (line 208).

The pool launcher, `tools/lazysite-pool.pl` (lines 399-405), decides shared mode only from its own tree: `dirname(dirname(abs_path($0)))`. SM1592 moved `report_pool_engine` onto the launcher's rule after a review showed the old test could be fooled. A marker in a site's own `cgi-bin` made the check report on an engine the pool does not run.

`report_pool_limits` still uses the old test. What its container branch reports, and whether a planted marker changes a finding an operator would act on, has not been traced.

# What is asked

1. **Trace it.** What does the container branch report differently, and can a marker in a site's `cgi-bin`, or a `--cgibin` at a marked tree, change it on a Hestia or tarball host?
2. **One rule.** If it can, decide shared mode the way `report_pool_engine` and the launcher do: from the engine tree the check runs from. Share one helper between the two checks.
3. **A test** with a marker planted in the site's `cgi-bin` on an unmarked engine.

# Not asked

- No change to the launcher.

# Order

After SM1592 lands.
