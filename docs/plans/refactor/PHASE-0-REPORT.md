# Refactor phase 0: report

Status of phase 0 against `spec/MIGRATION.md` section 4, "Phase 0: measure and decide", on 22
December 2026. The detail is in `phase0/MEASUREMENTS.md`, `phase0/SPIKE-ISOLATION.md` and
`phase0/SPIKE-LINT.md`. Every figure below is quoted from one of them; each of those names its
file and row.

**In short.** Of the six work items, items 3, 4 and 6 are done, item 1 is done for what blocks
phase 0, and items 2 and 5 are done except for the parts listed in section 2. When this report was written
one of the six Exit criteria rows in the table of section 1 was not met: the budget table and
enforcement defaults were not yet updated from the measurements. The spec edit pass of 24
December 2026 did that (section 1, section 4), so all six rows are met, the isolation spike
row with one check not run (the Hestia vhost templates); the vhost check on Apache and nginx
and the spike on a Hestia host have since been run (section 2). Four findings change
the spec:

- the crossing of an isolated call is 8.8 to 28.6 ms at p95 against a 6 ms ceiling, with and
  without pre-fork (a decision for the owner, section 3);
- today's history commit is 62.4 ms at p95 on this host against the 20 ms `content.changed`
  ceiling; scaled by the host's 3.9 times CPU ratio it would be about 16 ms, under the
  ceiling, so the row is over on this host and to be re-measured on a host of the study
  host's speed (D20 says to prefer a job if over);
- the pooled cache hit that the 1.2 times ceiling is based on is 13.2 ms against the 0.4 ms
  of the spec (about 1.6 ms on this host at the 3.9 times ratio). A defect since fixed (SM1622)
  accounts for part of the gap (its probe: 12.32 to 2.60 ms), not all of it; the baseline
  was re-run on the fixed engine on 23 December 2026: 3.70 and 3.44 ms mean, 5.94 and 3.84 ms
  at p95 (`phase0/MEASUREMENTS.md` section 17);
- the work-area form of CORE 5.8.2 (`StateDirectory=` with `DynamicUser=`) did not start on the
  lab image; the form that runs uses a static user.

## 1. The Exit criteria, one by one

MIGRATION: "Exit: rulings recorded in the decision register; the budget table and the
runtime-enforcement defaults updated from measurement; the isolation and lint spikes reported;
the classification file committed; no runtime change."

| Exit criterion | State | Where, or what it needs |
|---|---|---|
| Rulings recorded in the decision register | Done for what blocks phase 0 and for the order of work; the rest stays open for phase 1 | `DECISIONS.md`: the twelve phase-0 decisions ruled 18 December 2026; "phase 1 follows phase 0" (20 December); the rulings of 21 December on stable and freeze, added with this report. The decisions that block phase 1 are not yet ruled (section 3) |
| The budget table and the runtime-enforcement defaults updated from measurement | **Done on 24 December 2026.** The owner ruled the three values that moved on 23 December (section 3.4), and the edit pass over the spec from the list in section 4 is made: `MODULE-SPEC` 6.2, 11.2 and 11.3 and `CORE` 5.8, 5.15, 5.17 carry the figures; section 4 says where each row landed. Open after the pass: the work-area form (N2), the Hestia vhost templates, and the items listed in section 4 as unsettled | The pass is a documents-only change under `docs/plans/refactor/` (the spec files, `README.md` and `00-viability.md`) |
| The isolation spike reported | **Done, with one check not run** | `phase0/SPIKE-ISOLATION.md`: 123 of 123 cases pass, 4 not covered. The vhost template check on Apache and nginx was run afterwards (`phase0/VHOST-CHECK.md`), and the spike on a Hestia host (`phase0/HESTIA-U14.md`: 123 of 123 after a harness change for Hestia's `/proc` mount). Not run: the Hestia vhost templates (section 2) |
| The lint spike reported | Done | `phase0/SPIKE-LINT.md`, `phase0/lint-spike.pl`, `phase0/lint-spike-hits.tsv`: 806 hits, 20 false positives (2.5 percent) |
| The classification file committed | Done | `phase0/test-classification.tsv` (2,197 rows), `test-classification-judged.tsv`, `classify-tests.pl`; the parity corpus `phase0/parity-corpus.jsonl` (763 lines) and `parity-corpus-gaps.tsv` |
| No runtime change | Done for this report: its diff touches only `docs/plans/refactor/`. The earlier phase-0 commits added `tools/bench/phase0/` and `tools/spike/phase0/`, which are measurement scripts, and SM1622 (a fix found by the bench) | I checked this branch's diff against its base. I did not audit the earlier phase-0 commits for engine changes |

The six work items:

| Item | State |
|---|---|
| 1. Owner rulings on the decisions of 00-viability section 7 | The phase-0 twelve ruled; the rest open (section 3) |
| 2. Measurements | Done for every item that does not need phase 1 code: `phase0/MEASUREMENTS.md`. Nine rows are `needs-phase-1`; one run of the mechanism stages |
| 3. Test classification | Done |
| 4. Corpus for the parity runner | Done |
| 5. Isolation spike | Done except the Hestia vhost templates (the vhost check on Apache and nginx and the spike on a Hestia host have since been run) |
| 6. Lint spike | Done |

## 2. What was not run

1. **The vhost template check of CORE 5.15 on Apache and nginx**: whether each template
   refuses `/lazysite/` before serving a file, so the page cache's new location is never
   served directly. **Run since**: `phase0/VHOST-CHECK.md` holds the result for the Apache and
   nginx templates and the container (the spike's own result files still list it as
   `NOT-COVERED`). The Hestia templates were not run. Input to it was a **static read** of the shipped templates
   (`phase0/VHOST-STATIC.md`, made on main bd8b29e0b on 22 December 2026 by a search of each
   template for its own `/lazysite/` block; no server was run):
   - Templates with their own `/lazysite/` block before any file is served: Apache
     `vhost-cgi.conf.example` (`Location /lazysite/`, line 180) and `vhost-fcgi.conf.example`;
     the Hestia templates (`lazysite.tpl` and `.stpl`, `lazysite-app`, `lazysite-cgi`,
     `lazysite-fcgi`, `lazysite-proxy`); nginx `vhost-cgi.conf.example` (`location ^~
     /lazysite/`, line 57) and `vhost-fcgi.conf.example` (line 62).
   - Templates whose comments say the engine refuses `/lazysite/`: Apache
     `vhost-one-rule.conf.example` (line 93) and `vhost-one-rule-pool.conf.example` (line 98);
     nginx `vhost-one-rule.conf.example` (line 68) and `vhost-one-rule-pool.conf.example` (line
     88); `installers/docker/nginx.conf` has no `/lazysite/` location in the file.
   - So where the page cache moves under `lazysite/cache/pages/`, the one-rule and container
     shapes are safe only while every request reaches the engine first. The check, a request
     for a file under `/lazysite/` against each server, found that no template served a canary
     file in 8,986 requests (nine templates, two site states, 499 or 500 requests each). In the
     four one-rule and container shapes the engine answered every request that reached it with a
     refusal; the limits are in `phase0/VHOST-CHECK.md` (no cookies, so the engine's routes that
     ask for a login answered 401; the container's own layout not built; the Hestia part stays open).
2. **The Hestia host** (MODULE-MAP U-14): the unit set and the templates on one Hestia host.
   The unit set was run on 23 December 2026 on Hestia 1.10.11 (`phase0/HESTIA-U14.md`): 123 of
   123 cases pass, once the harness read the workers from systemd, because Hestia mounts `/proc`
   with `hidepid` and core, as the site user, cannot see a worker there. The work-area form
   failed and started exactly as on the plain lab VM (N2). The Hestia templates are not run:
   no web domain was made on that host.
3. **The nine `needs-phase-1` rows**: `core_dispatch.real`, `counters.real`, `tripwire.real`,
   `optree.walk_at_load`, `page_output.differential_real`, `breaker.slot_real_under_cgi`,
   `rate.real`, `cache_hit.all_mechanisms`; and `crossing.isolation`, which the isolation spike
   measured with stand-in modules. They need the phase 1 code, or for the crossing, real modules.
4. **Smaller gaps**, each stated where it arises: a second run of the mechanism stages;
   memory at 500 requests; request mix and fleet pool status; a trivial FastCGI echo for the
   transport share of a hit; a cold dentry cache for the deny-set; a deadline landing in a CPU
   loop; a per-override test of the tripwire on perl 5.40 (MODULE-SPEC 17.2); the
   `PrivateNetwork` layer alone (`C32-net-privatenetwork@p0a`); another module's work area from
   `p0b` (`C32-read-other-work@p0b`); the resident memory of a worker parent; the lint on the 21
   `extensions/*.pl` scripts; and the pooled hit and the surfaces on the engine after SM1622.

## 3. Decisions still to rule

### 3.1 New from phase 0 (for the owner)

| # | Question | Evidence | Options the evidence supports | Recommendation |
|---|---|---|---|---|
| N1 | The crossing ceiling (P-13, 6 ms p95) | Per call p95 8.83 to 28.64 ms (per-call fork) and 10.67 to 23.26 ms (pre-forked), two runs, two modules; p50 7.22 to 14.83 ms (fork) and 6.22 to 14.77 ms (pre-forked); per `svc` p50 0.60 to 1.40 ms (fork) and 1.23 to 1.69 ms (pre-forked); the same module differs 2.6 to 3.2 times between runs (`SPIKE-ISOLATION.md` section 2) | Raise it to a figure from repeated bench runs; apply 6 ms to a narrower part; reduce crossings per page; drop the pre-fork from the design | Take the second measurement on the bench VM (4 vCPU, a stated load) before ruling. It serves every option. No number is settled here |
| N2 | The work-area form of CORE 5.8.2 | `StateDirectory=` failed to start in every form on the lab image ("Failed to allocate user namespace: Operation not permitted"); a static user with a bound directory started; a dynamic user's name did not resolve in one run (`SPIKE-ISOLATION.md` section 6, item 1) | Find the cause on the image; adopt the static-user `bound` form for modules with a work area; refuse a work area under `DynamicUser` | Find the cause before choosing: the spec's uid-per-unit-lifetime scale argument (V3-M4) does not hold for a static user |
| N3 | D20: the history commit synchronous or a job | 62.39 ms p95 against 20 ms on this host; scaled by the 3.9 times CPU ratio about 16 ms, under the ceiling (`MEASUREMENTS.md` item 5) | D20 says "prefer a job if over", keeping `t/unit/lib/18-git-guarantee.t`'s guarantee. The row is over on this host and may not be over on the study host's speed | Re-measure on a host of the study host's speed before ruling. If it is still over, rule it a job. A job still has to meet the contract of `t/unit/lib/18-git-guarantee.t`: version recording can never silently cease (one commit per write operation, and a failed commit reported in the same state by every surface); how a queued job keeps that is phase 6 work |
| N4 | The baseline of the pooled-hit ceiling (P-1, CORE 5.15) | The 13.15 ms hit included the SM1622 defect; the probe after the fix gives a hit of 2.60 ms; the spec's 0.4 ms is about 1.6 ms at this host's 3.9 times ratio | Keep "1.2 times today's pooled hit" against the fixed engine; or state an absolute ceiling | Re-run `cache_hit.pool.*` on the fixed engine (done 23 December 2026: 3.70 and 3.44 ms mean, 5.94 and 3.84 ms at p95, two runs; `phase0/MEASUREMENTS.md` section 17), then keep the ratio and add an absolute figure set in phase 2 from the first hot-path measurement. The two runs' p95 differ by 2.1 ms, so the ratio should be taken on a mean or the ceiling stated as an absolute figure |
| N5 | A number for core's per-page work (the `page.output` differential, the sanitiser; P-13) | 1.08 ms (5 KB), 1.79 ms (20 KB), 8.45 ms (100 KB) p95 for the regex stand-in alone | A flat figure; a per-KB figure (about 80 us per KB here); a size cap above which the check is skipped or refuses | A per-KB figure, set after the real check exists (phase 5). Record the lower bound now |
| N6 | Wall-clock sampling in the `hot` class (RE-1, CORE 5.17) | The monotonic read costs 0.98 us here against 0.13 us; the sampled overhead is 2.36 us against 0.3 us, which is 4.7 percent of the 50 us `hot` ceiling per call (the measured form, 4.07 us, is 8.1 percent) | Sample the wall clock on the same one call in 16 as the CPU clock for `hot` and `post`; keep it on every call | Sample both on one in 16 for `hot` and `post`, which takes the wall-clock read out of the 4.7 percent. The figure is one run on this host |

### 3.2 Open decisions that block phase 1 (`DECISIONS.md` section 2)

Each is stated in `DECISIONS.md`; the recommendation below is the register's, with what phase 0
adds.

| # | Recommendation | What phase 0 adds |
|---|---|---|
| D4 static JSON manifest | Yes; descriptors generated until phase 9 | The JSON gain is measured: XS first parse 2.1 ms against 141.5 ms for PP on today's 147 KB index |
| D5 vocabulary "module", `extensions:` kept | Yes | None |
| D1 ratify ADR 0008, freeze core API 1.0 when the first modules ship | Yes; additive-only after 1.0 | The 21 December ruling "Continue without freeze" is about product features; D1 is a contract freeze. This report treats them as different and does not revise D1; the owner can say otherwise |
| D22 gates and review owned by core; a second-party reviewer | Yes; the owner or a reviewer the owner names | None |
| D11 who rules on the elevated-capability allowlist | The owner rules each entry | The lint spike lists the 58 core functions today's extensions call (F-08) and four `hmac_sha256_hex` calls: input to the allowlist ruling |
| D35 module code in root-owned versioned directories | Yes | The spike ran the sync and units against root-owned inputs and passed (`SYNC-*`) |
| D42 regex bounded by lint F-24, `RLIMIT_CPU` and review | Accept | `X-rlimit-cpu` passes once `setrlimit` and `prlimit64` are re-allowed (`SPIKE-ISOLATION.md` section 6, correction 2) |
| D33 `$ctx->crypto` with keys core holds | Yes | Four `Digest::SHA::hmac_sha256_hex` calls in today's extensions would move to it |
| D32, D39 CSRF visitor token (`vt2`) for anonymous public POSTs | Yes | None |
| D14 module-defined points for system and bundled modules only | Yes | None |
| D16 no durable writes in a pool page worker | Yes | The lint spike counts 282 file-operation hits in today's extensions (`SPIKE-LINT.md`): the amount of file I/O that has to move behind services |

Not phase 1 blockers, but phase 0 bears on them (`DECISIONS.md` section 3):

| # | Recommendation | What phase 0 adds |
|---|---|---|
| D7 compiled executor | Defer; revisit only if phase 0 shows hot-path CPU or memory binding | No binding on the pooled hot path: the added work of the hit path is 7.4 us p95, core's dispatch floor 24.09 us p95 against the 50 us `hot` ceiling, and the pool worker's RSS is 33.6 to 34.1 MB idle and 35.8 to 38.1 MB after 30 requests on every surface (`MEASUREMENTS.md` items 1, 7, 13). The CGI hit is binding: 404.5 ms CPU, 244 ms of it compile. That compile cost is what the small dependency-free hot-path module (CORE 5.15) addresses, not a second language. Memory at 500 requests was not measured. Recommendation stands: defer |
| D8 no Mojolicious or Dancer2; PSGI adapter only if a host needs it | Yes | Nothing measured bears on it |
| D21 two tiers (as amended by D37) | Rule with D37, which is ruled: yes | The spike exercised the isolated tier (123 of 123 cases pass); the in-process tier rests on the lint, 806 hits and 2.5 percent false positives (`SPIKE-LINT.md`) |

Decisions that fall due in later phases (D27, D24, D31 at phase 3; D10, D15 at phase 5; D12,
D13 at phase 4; D34, D41 at phase 6; D2, D17, D19 at phases 8 and 9) are unchanged. D2 takes
as its input the CGI page row: 404.5 ms CPU mean, 244 ms of it compile (run D).

### 3.3 Rulings of 21 December 2026 (recorded)

"No rush for stable, it can be after the refactor 5" and "Continue without freeze": the next
stable decision is at the end of refactor phase 5, the early-January 0.18.0 stable cut is
dropped, and there is no feature freeze. Recorded in `DECISIONS.md` and in the status line of
`README.md`.

### 3.4 Rulings of 23 December 2026 (recorded)

The owner accepted the recommendations of N1 to N6 in section 3.1 as written, asked as one
question. What follows from each:

- N1: the crossing is measured again on the 4 vCPU bench VM under a stated load before a
  number is ruled. Run the same day, twice, on the idle machine (no applied load): the p95 is
  9.07 to 12.83 ms per-call fork and 7.86 to 11.05 ms pre-forked, the median 7.1 to 7.6 ms and
  5.8 to 6.1 ms. The 6 ms ceiling is not met on 4 vCPU either, and the runs agree far better
  than on 2 vCPU (`phase0/SPIKE-ISOLATION.md` section 2). **Ruled by the owner the same day,
  given these figures: the ceiling is raised to 13 ms p95 per crossing on lab hardware, with
  the pre-forked form used, and the design goes ahead unchanged.** The alternatives put were
  to keep 6 ms and cut the crossings per page, or to decide after a run under an applied
  load; no run under an applied load was made. P-13 and CORE 5.8.4 are to carry 13 ms in the
  spec edit pass.
- N2: the cause of the `StateDirectory=` failure on the lab image is found before a form is
  chosen. Not yet done.
- N3: the lab has no faster core (HPS, 23 December: its compute hosts are VMs on one physical
  machine), so the re-measurement cannot be made there. Asked again with that fact, the owner
  ruled the history commit a job, as D20 says when the figure is over (62.39 ms p95 against
  20 ms on this host). The job keeps the contract of `t/unit/lib/18-git-guarantee.t`; how a
  queued job keeps it is phase 6 work.
- N4: the 1.2 times ratio is kept against the fixed engine, and an absolute figure is added in
  phase 2 from the first hot-path measurement.
- N5: a per-KB figure, set after the real check exists (phase 5). The lower bound of section
  3.1 stands as recorded.
- N6: the wall clock and the CPU clock are both sampled on one call in 16 for `hot` and `post`.

The spec edit pass that carries these into the spec files is done (24 December
2026): N1 in `CORE` 5.8.4 and `MODULE-SPEC` P-13; N3 in `MODULE-SPEC` 6.2,
`MODULE-MAP` U-3 and `MIGRATION` phases 0 and 6; N4 in `CORE` 5.15 and
`MODULE-SPEC` P-1; N5 in `MODULE-SPEC` P-13 and `MIGRATION` phase 5; N6 in
`CORE` 5.17 and `MODULE-SPEC` RE-1. N2 is not decided, and `CORE` 5.8.2 says
so.

## 4. Revisions to the spec

Each row names the statement, what the figure says, and whether it confirms or changes it.
This report did not edit the spec files; the edit pass of 24 December 2026 did, and the list
after the table says where each row landed.

| # | Statement (where) | Figure | Effect |
|---|---|---|---|
| 1 | "pooled cache hit 0.4-0.5 ms mean and page/pool 5.5 ms CPU" (MODULE-SPEC 6.2 basis) | Pooled hit 13.15 ms mean CPU (p95 19.54); page/pool 13.74 ms (run D); the hit was inflated by SM1622 (probe: 12.32 to 2.60 ms) | **Changes** the basis. CPU-bound Perl is about 3.9 times slower on this host (`tools/bench.pl` 241.2 against 62.2 ms), so 0.4 ms is about 1.6 ms here |
| 2 | P-1 and CORE 5.15: pooled-hit CPU p95 at most 1.2 times today's | Added work 7.4 us p95 (0.04 percent); ceiling 23.451 ms on the pre-fix baseline | Confirms the added work is small; **changes** what the ratio is taken against (N4) |
| 3 | CORE 5.15 "added work per hit": decision file, one `stat` of `flags.json`, one deny-set `stat` | 2.0, 2.0 and 1.1 us for flags, decision-file and prefix check; the deny-set `stat` 2.58 us (present) and 1.53 us (absent) at 100,000, no growth from 1,000 | **Confirms**; dentries were cached, cold not measured |
| 4 | RE-1 and CORE 5.17: "0.13 us per monotonic read and 2.1 us per thread-CPU read"; "a sampled hot call pays about 0.3 us and a measured call about 4.5 us" | 0.98 us; 0.80 us; sampled 2.36 us; measured 4.07 us | **Changes** the monotonic cost (7.5 times), the thread-CPU cost (0.38 times) and the sampled overhead (about 8 times). The measured figure holds (N6) |
| 5 | MODULE-SPEC 6.2: `content.changed` 20 ms; D20 | History commit 45.97 ms mean, 62.39 ms p95, git children 37.17 ms; scaled by 3.9 about 16 ms p95 | **Over on this host; to re-measure** on a host of the study host's speed (N3) |
| 6 | P-13: core's per-page work is a core budget "measured in phase 0" | Differential stand-in 1.08, 1.79, 8.45 ms p95 at 5, 20 and 100 KB | **No number exists** to set it against (N5) |
| 7 | P-13 and CORE 5.8.4: crossing 6 ms p95; "a call costs about 1 to 5 ms of wall time plus 0.3 ms per `svc`" | Per call p50: 7.22 to 14.83 ms (fork), 6.22 to 14.77 ms (pre-forked); per `svc` p50: 0.60 to 1.40 ms (fork), 1.23 to 1.69 ms (pre-forked); first call after idle 237 to 307 ms | **Changes** the cost line; the ceiling is a decision (N1) |
| 8 | CORE 5.8.4 pre-fork "so the fork leaves the latency path" | p50 7.6 and 6.2 ms pre-forked against 7.2 and 7.2 fork (c11); no change at p95 | **Not supported** by the rows: the fork is not where the median goes |
| 9 | CORE 5.8.2 work area: `DynamicUser=yes` with `StateDirectory=` | Failed to start on the lab image; static user with a bound directory runs | **Changes** (N2) |
| 10 | CORE 5.8.2 hardening `~@resources` with 5.8.4 per-call `RLIMIT_CPU` | `prlimit64` killed the call child with SIGSYS until `setrlimit prlimit64` were re-allowed | **Changes**: add the re-allow to the unit |
| 11 | CORE 5.8.2 `TasksMax=` four per slot plus two | 10 enough for `p0a`; `p0b` with `git push` needed 24 | **Changes**: the formula needs a term from the exec profile |
| 12 | CORE 5.8.2 `IPAddressAllow=` limits connections | An address outside the list ends in ETIMEDOUT at the probe's 2 s limit | **Adds** that a module sees a timeout, not a refusal |
| 13 | CORE 5.8.2 socket activation, idle exit after 60 s | Cold start 236.84 and 275.38 ms; exit at 60 s; re-start 252.26 and 306.73 ms | **Confirms** the mechanism; **adds** the cold-start cost |
| 14 | CORE 5.8.4: unit `cpu.stat` as the CPU measure | Readable by the site user; 5 calls of a 200 ms spin read 1.17 and 1.19 s | **Confirms** that it is readable and tracks CPU; 17 to 19 percent above the spin |
| 15 | CORE 5.8.4 deadline kill with a concurrent call | Killed 15 to 19 ms after a 1,500 ms deadline; the concurrent call completed (0.83 and 0.84 s); descendants gone | **Confirms** |
| 16 | CORE 5.8.4 `busy` admission | `busy` in 15 and 20 ms | **Confirms** |
| 17 | CORE 5.8.3: isolated modules on a systemd host with a root installer: "documented in systemd 257; not run in a unit (phase 0)" | Run in a unit on systemd 257.13: 123 cases pass | **Confirms**, for the lab VM and, since 23 December 2026, for one Hestia 1.10.11 host (`phase0/HESTIA-U14.md`), where core cannot read a worker's `/proc/PID` |
| 18 | MODULE-SPEC 8.5: `$ctx->rate` "tens of microseconds per `hit`" | 20.71 us mean, 40.73 us p95; 30.19 and 64.64 us with a fresh handle | **Confirms** |
| 19 | CORE 5.17 breaker slot under CGI | First read 119.6 us and flush 69.9 us mean, p95 246.3 and 163.8 us | **Confirms** the cost is small against a 400 ms CGI request; no ceiling is stated to compare with |
| 20 | MODULE-SPEC 17.2 tripwire cost | `require` 2.75 us (depth 3) to 9.21 us (depth 25) added; `open` 3.93 to 10.92 us | **Confirms** a small cost; the per-override test on perl 5.40 is not done |
| 21 | MODULE-SPEC 17.1 load-time walk "measured in phase 0" | 1.74 ms mean, 4.35 ms p95 per file; 1.08 us per op | **Confirms** it fits `compile_cpu_ms` 30; `compile_cpu_ms` itself needs a CPU measure (today's libraries take 49 ms wall) |
| 22 | MODULE-SPEC 17.1 and F-23 allowlists | 806 hits, 20 false (all `File::Basename`, `version->parse`, raw `Digest::SHA`); 93 uses of `flock`, `umask`, `waitpid`, `pipe` not on the op list; imports must be resolved to their defining package; anonymous subs are 4.6 percent of ops | **Changes** the lists and 17.1's text (`SPIKE-LINT.md`, last section) |
| 23 | D9 `Cpanel::JSON::XS` as a hard `Depends` ("65 ms against 0.62 ms") | First parse in a fresh perl 2.10 against 141.5 ms (ratio 67.35); load plus first parse about 10.6 against 172.6 ms | **Confirms** the direction; the absolute PP figure is 2.2 times the quoted one |
| 24 | CORE 5.15: "today a hit compiles the processor and its 21 parts (81 modules, 210 ms CPU on `page/cgi`)" | 86 modules in `%INC`; 404.5 ms CPU mean with twenty extensions (338.8 with none); compile 244 ms of it | **Changes** the figures; the extensions add about 66 ms to a CGI request; a pooled page request shows no measurable change, and a pooled cache hit costs 2.0 ms more mean and 6.0 ms more at p95 (11.14 to 13.15, 13.52 to 19.54 ms; one run, `MEASUREMENTS.md` section 2) |
| 25 | MODULE-SPEC 6.2 basis: "manager and DAV SLO p99 under 2 s" | Manager-api pooled wall p95 951.7 ms; manager-page CGI wall p95 1,511 ms; dav pooled wall p95 771.7 ms | Consistent at p95; p99 was not measured |
| 26 | MODULE-SPEC 11.1 `compile_cpu_ms` cap 30 | `optree.compile` mean 49.16 ms wall per file, p95 94.33 ms | **Unsettled**: wall in a fresh perl including shared engine modules, not CPU of the module's own compile (C-23 measures that) |
| 27 | The hot path's `post` ceiling 300 us | Breaker flush p95 163.8 us under CGI | Within |

Where each row landed (the edit pass of 24 December 2026; section numbers of the files named):

1. `MODULE-SPEC` 6.2, the note after the basis paragraph; `00-viability` section 2 item 4 and
   the runtime table of section 4.
2. `CORE` 5.15, hit-path ceiling; `MODULE-SPEC` P-1; `MIGRATION` phase 2 work item 1.
3. `CORE` 5.15, the measured paragraph; `CORE` 5.16, address deny-set.
4. `CORE` 5.17, clocks; `MODULE-SPEC` 11.3 RE-1; `MIGRATION` phase 0 item 2.
5. `MODULE-SPEC` 6.2 note; `MODULE-MAP` U-3; `MIGRATION` phase 6 and the risks of section 7;
   `00-viability` risks and D20.
6. `MODULE-SPEC` P-13 (no number; a per-KB figure after the real check exists); `MIGRATION`
   phase 5.
7. `CORE` 5.8.4, Cost; `MODULE-SPEC` P-13; `MIGRATION` phase 0 item 5; `00-viability` risks;
   `README`.
8. `CORE` 5.8.4, Cost (the pre-fork stays by the ruling; the claim is no longer stated as
   measured).
9. `CORE` 5.8.2: the view (work-area) bullet was edited and the new work-area bullet added;
   the identity bullet (`DynamicUser=yes`) is unchanged, flagged open under N2. Also the
   5.8.2 scale paragraph and 5.9, stated as open (N2); `MIGRATION` phase 2 work item 3.
10. `CORE` 5.8.2, hardening.
11. `CORE` 5.8.2, `TasksMax=`; `MIGRATION` phase 2 work item 3.
12. `CORE` 5.8.2, network.
13. `CORE` 5.8.2, Units; `CORE` 5.8.4, Cost (first call after idle).
14. `CORE` 5.8.4, Measurement.
15. `CORE` 5.8.4, call child containment.
16. `CORE` 5.8.4, Admission.
17. `CORE` 5.8.2 evidence and 5.8.3 table (including the Hestia run and its `/proc` finding);
    `MODULE-MAP` U-14; `MIGRATION` phase 0 outcome; `README`; `00-viability` risks. The vhost
    check landed in `CORE` 5.15, `MIGRATION`, `README` and `00-viability`.
18. `MODULE-SPEC` 8.5, rate buckets.
19. `CORE` 5.17, shared state.
20. `MODULE-SPEC` 17.2.
21. `MODULE-SPEC` 17.1.
22. `MODULE-SPEC` F-23 (the pure lists) and 17.1 (imports, anonymous subs). Left open: whether
    `flock`, `umask`, `waitpid` and `pipe` join the op list or the source scan covers them;
    `SPIKE-LINT.md` offers both and phase 1 builds the lint.
23. `CORE` 5.6, registry decoding.
24. `CORE` 5.15, the CGI paragraph.
25. `MODULE-SPEC` 6.2 note; `MIGRATION` phase 5 exit.
26. `MODULE-SPEC` P-6 (unsettled until C-23, from phase 2).
27. `MODULE-SPEC` 6.2 note; `CORE` 5.17, shared state.

The rulings: N1 in `CORE` 5.8.4 and `MODULE-SPEC` P-13 (13 ms p95 per crossing on lab hardware,
pre-forked form used); N2 in `CORE` 5.8.2, work area (open, nothing chosen); N3 in
`MODULE-SPEC` 6.2, `MODULE-MAP` U-3 and `MIGRATION` phases 0 and 6; N4 in `CORE` 5.15 and
`MODULE-SPEC` P-1; N5 in `MODULE-SPEC` P-13 and `MIGRATION` phase 5; N6 in `CORE` 5.17 and
`MODULE-SPEC` RE-1.

## 5. What phase 1 starts from

- The measurements and the spike results are in `phase0/`; the spec carries them and the
  rulings N1, N3 to N6 since the edit pass of 24 December 2026 (section 4); N2, the work-area
  form, is not decided.
- The lint spike gives the first work item of phase 1 (`lazysite module lint`): the walk, the
  judge rules and 806 labelled hits are an input corpus, and the list of core functions
  modules call is the first draft of the `$ctx` surface.
- `tools/bench/phase0/run.sh` is the instrument for the baselines. It was re-run twice on the
  engine after SM1622 on 23 December 2026 (surfaces, calibration, the pooled hit and the
  mechanism stages): `phase0/MEASUREMENTS.md` section 17. The history commit was not
  re-measured on a faster host (N3).
