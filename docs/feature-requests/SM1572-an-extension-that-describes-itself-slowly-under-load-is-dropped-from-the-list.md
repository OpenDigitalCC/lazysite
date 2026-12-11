---
id: SM1572
title: "SM1572: an extension that describes itself slowly under load is dropped from the list"
subtitle: "The extension list gives each extension's --describe two seconds. On a loaded host that is not enough: whole-suite runs on 9 December dropped form-handler, login-rate-limit, odoo, pandoc and payment-demo, and the WARN it writes made t/tools/877's deploy-parity comparison fail."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-11
raised-by: "lazysite (whole-suite runs of SM1555 on the old build machine, 9 December 2026); filed on the owner's instruction of 11 December 2026"
area: extensions
---

# What happens

`Lazysite::Manager::Extensions` lists the extensions by running each one's `--describe` under an alarm. The budget is 2 seconds, or 30 seconds under Devel::Cover (`lib/Lazysite/Manager/Extensions.pm:357-369`). An extension that does not answer in time is left out of the list, and a WARN names it (the SM fix that stopped the silent drop).

Two seconds is enough on a quiet host and not enough on a loaded one. From the kept logs of 9 December 2026:

- **Run `20261209T092159Z-6a7e36302`, whole suite, old build machine.**
  - Within one minute, five extensions were dropped with `no answer within 2s`: `extensions/login-rate-limit.pl`, `extensions/odoo.pl`, `extensions/pandoc.pl` and `extensions/payment-demo.pl`, with others nearby.
  - `lazysite-auth.pl` was dropped with `empty answer`.
- **Run `20261209T062556Z-7e858e55`, whole suite, old build machine.**
  - `t/tools/877-the-deb-deploy-matches-the-script-on-an-existing-site.t` failed its `LAZYSITE_RELOAD_NGINX` subtest. Its deploy-parity check compares the two sides' stderr, and one side's stderr held:

    ```text
    [WARN] [lazysite] [extension-list] an extension did not describe itself in time and is not listed why=no answer within 2s extension=extensions/form-handler.pl
    ```

  - The deploy was right. The comparison failed on the WARN.

Both machines were running the whole suite at the time, which is the load. The same thing can happen on a real host during a deploy, a backup or a busy hour, and then the operator sees an extension vanish from the Extension Manager until the next listing.

# What is asked

1. **The listing does not lose an extension to a slow describe on a loaded host.** Options to weigh in a plan:
   - (a) A larger fixed budget.
   - (b) A budget a site can set.
   - (c) Keep the last good description of an extension whose file has not changed, and use it when a fresh describe overruns. The registry already holds state the cache is checked against (`Extensions.pm:345-347`).
   - (d) Describe the extensions in parallel.

   A slow describe should still be reported. It should not change what is listed when the extension itself has not changed.
2. **t/tools/877 and its deploy-parity siblings stop failing on a load WARN.** The first item cures the cause. Separately, the parity harness (`t/lib/DeployParity.pm:1168`) should decide whether a WARN that depends on timing belongs in the comparison.

# Not asked

- Changing what `--describe` returns, or how an extension is enabled.
- Hiding the WARN. It is the operator's only sign that a listing was short.

# Status

A candidate. No plan yet.
