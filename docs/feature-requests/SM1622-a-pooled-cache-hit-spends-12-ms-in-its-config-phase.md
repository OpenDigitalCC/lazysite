---
id: SM1622
title: "SM1622: a pooled cache hit spends 12 ms in its config phase"
subtitle: "On the phase-0 bench machine a pooled anonymous cache hit costs 14.5 ms, 12.1 ms of it in the Server-Timing phase config, with no extension enabled. The repo's own CGI bench puts the machine at about 3.9 times the reference host, which would make the hit about 1.6 ms."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - the store-fault gate decoded groups-settings.json on every request (9.6 of the 10.8 ms config); the worker now holds the verdict by the file's identity (_conf_json_kind). Probe, 50 requests: config 10.76 to 1.12 ms, hit 12.32 to 2.60. t/integration/852."
raised: 2026-12-21
raised-by: "lazysite developer agent, refactor phase 0 measurements on aidev-lzp0-bench, 21 December 2026"
area: performance
---

# What was measured

Host: aidev-lzp0-bench, Debian 13, 4 vCPU (Xeon E5-2680 v3 under KVM), main 4264d9491 (0.17.20), a scratch site installed with install.pl. Bench scripts: `tools/bench/phase0/` on the phase-0 bench branch (commit 6fceec64f).

| Measure | Tool | Result |
|---|---|---|
| CGI cache hit, extension-free fixture | `tools/bench.pl`, unchanged | 241 ms p50 (reference host: 62.2 ms, `docs/FEATURES.md:2107`) |
| Pooled page hit, no extensions | `tools/bench-surfaces.sh --surface page`, unchanged | 14.5 ms median; Server-Timing phases: config 12.1, identity 0.2, other 1.2, render 1.0 |
| Pooled page hit, 20 extensions | the same | 14.7 ms median |
| Pooled anonymous cache hit, worker CPU | phase-0 bench | 11.8 ms p50 (20 extensions), 10.6 ms (none) |

The CGI ratio (241 / 62.2) puts this machine at about 3.9 times the reference host. At that ratio the reference's 0.4 ms pooled hit (`docs/FEATURES.md:2107`, `:3718`) would be about 1.6 ms. The measured 14.5 ms is about nine times that, and almost all of the difference is the `config` phase. The phase is opened by `_timing_to('config')` (`lazysite-processor/front-door.pm:798`) and runs until the next phase mark.

# What is asked

1. Find what the `config` phase does on a pooled cache hit, and whether the work repeats per request when the configuration is unchanged.
2. If it repeats, keep its result across requests in the worker until the files it reads change, and add a test that a second hit does not repeat it.
3. Re-run `tools/bench-surfaces.sh --surface page` on one host before and after, and record both in the change.

# Order

Measured on one machine only. The reference 0.4 ms is from an older release, so this may have been the same since some release after it; the bisect is part of item 1. It sets the baseline for the refactor's hit ceiling (CORE 5.15: 1.2 times today's pooled hit), so it is wanted before phase 1 fixes that number.
