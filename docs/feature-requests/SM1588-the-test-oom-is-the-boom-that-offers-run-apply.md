---
id: SM1588
title: "SM1588: the OOM the tests run is a boom that offers run-apply"
subtitle: "The tests run the OOM vendored in t/vendor/oom, which is 0.44 and has no run-apply phase. SM1581's one-request write is tested only against a stand-in that plays the newer daemon. Adopting the boom release that offers run-apply lets the same tests run against the real daemon code."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-17
raised-by: "the lazysite dev agent, from the owner's decision 3 on the SM1581 plan (17 December 2026): adopting the newer boom in t/vendor/oom is filed on its own"
area: odoo
status-note: "SHIPPED (0.17.18): t/vendor/oom is boom 0.65 (be9f840), taken by tools/vendor-oom.sh with the 0.65 debs. SM747 re-filed. t/unit/odoo/421 now also runs the real oomd run-apply; the stand-in stays for refusals, timeouts and an old daemon. Tests 272, 61 and 994 follow 0.65."
---

# What happens

The OOM under `t/vendor/oom` is 0.44 (`our $VERSION = '0.44'` in `t/vendor/oom/lib/Odoo/Client.pm` and its other modules). Its daemon answers a `run-apply` request with an unknown-phase error.

SM1581 sends an `apply: immediate` write as one `run-apply` request where oomd's health lists that phase. The SM1581 plan names boom 0.65 as the release that offers it. Until the vendored OOM offers it, the one-request path is tested against a stand-in daemon (`t/lib/OdooRunApplyClient.pm`), and a manual run against the real oomd on the HPS lab is the release check.

# What is asked

1. **The vendored OOM is the boom release that offers `run-apply`**, brought in the way earlier OOM updates came in, with its version and its MANIFEST.
2. **The SM1581 tests run against it.** Where a test uses the stand-in only because 0.44 lacks the phase, it uses the real daemon instead. The stand-in stays only for what the real daemon cannot be made to do in a test.
3. **The old-daemon path stays tested**: an oomd that does not list `run-apply` still gets the three requests.
4. **Every test that loads the vendored OOM passes** on the new copy. A change in its behaviour that a lazysite test catches is reported, not hidden.

# Not asked

- No change to what a site's own oomd runs: that is the site's installed boom.
- No change to lazysite's Odoo code beyond what the new copy needs.

# Order

After SM1581 lands.
