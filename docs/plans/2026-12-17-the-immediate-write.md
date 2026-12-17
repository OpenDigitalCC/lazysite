---
title: "The immediate write"
subtitle: "SM1581: what an apply-immediate write costs oomd today, request by request, what boom 0.65's run-apply takes and returns, and a design that sends one request where the daemon offers it and three where it does not"
brand: plain
---

# Purpose and scope

This is a design plan. It changes no code and runs no test. It answers the filing SM1581 (`docs/feature-requests/SM1581-an-apply-immediate-write-is-one-daemon-request-where-oomd-offers-run-apply.md`).

It holds:

- what happens today, request by request (section 2);
- what boom 0.65's `run-apply` takes, returns and refuses (section 3);
- the change, how lazysite tells the daemon offers it, and what it does when it does not (sections 4 and 5);
- failure handling and what the caller sees (section 6);
- tests, docs and risks (sections 7 to 9);
- six places where the filing's text needs a correction before it is built (section 10), and the questions for the owner (section 11).

Ruling 370 holds: core stays small, features are extensions, and nothing Odoo-specific goes in core. Every change below is in `extensions/odoo/`, in the Odoo extension's own docs, or in tests. No line of core changes.

# How to read the references

- Lazysite paths are in the worktree `tmp/wt-sm1581`, branch `claude/sm1581-a-plan-for-the-immediate-write`, taken from `main` at `f2b88ee27`. `Odoo.pm` is `extensions/odoo/lib/Lazysite/Odoo.pm`; `Daemon.pm` is `extensions/odoo/lib/Lazysite/Odoo/Daemon.pm`. Each line number was read in that tree.
- boom paths are the working tree of `/srv/projects/odoo/boom` (package 0.65, `1fc607b`), read only. `OPS.md` is its `docs/OPS.md`; `core-67` is its `docs/specs/core-67.md`.
- The test snapshot of OOM in this repository is `t/vendor/oom` and is **0.44** (`t/vendor/oom/lib/Odoo/Ops/Version.pm:6`). It has no `run-apply` and no `phases` (a search of `t/vendor/oom/lib` for both finds nothing). This shapes the test plan (section 7).
- "Not found" means I searched and the thing is not there. "Unverified" means I read it in a document or inferred it from code and did not see it happen. Nothing was run, and no Odoo or oomd was contacted.
- Names that do not exist yet are proposals and are marked new.
- No time saving is measured here. The two figures in the filing (52 ms on series 16, 18 ms on series 19) are odoo's, taken from its note and not checked by me. SM1576 is the measurement through the endpoint.

# 1. What the filing and the rulings say

SM1581 (`docs/feature-requests/SM1581-...md:13-40`) asks six things: use `run-apply` where `health` lists it; give the caller the same answer and still write `meta.json`; never mix the two paths on one key; answer an apply refused after approval as today; keep the refusal kinds; test against a stand-in daemon and name the boom version in the docs. It is built after 0.17.14 and after SM1576 (`:40`).

SM1223 is the idempotency key (`docs/feature-requests/SM1223-a-binding-passes-the-callers-idempotency-key.md`), SM1275 the settle-and-resume of an unknown outcome (`docs/feature-requests/SM1275-an-unknown-odoo-write-is-read-back-and-settled.md`). Ruling 370 is quoted as the constraint in `docs/plans/2026-12-11-the-shop-read-cache.md:39-40`; its own text is not in the tree I read, only its use.

# 2. What happens today, request by request

An `apply: immediate` write that oomd serves goes through `call` and `_run` in `Odoo.pm`. The in-process path is a different code path (`Odoo.pm:2611-2690`) and does not change.

## 2.1 Before any request to oomd

1. `call` checks a caller's key, if one was sent: `idem_problem` (`Odoo.pm:1625`), then `idem_derive` (`Odoo.pm:1628`, defined at `:1461-1468`), which makes `lz1-` plus a SHA-256 of binding, sender and key, and refuses a sender who is "nobody" (`:1463-1465`). The result is `$c{idem}`. **With no caller key `$c{idem}` is unset** (`:1624` is guarded by `defined $idem_in`).
2. The binding's parameters are assembled (`:1634`), the read cache is asked for a binding that names a class (`:1655-1671`), the cap is taken (`:1673`), and `_run` is called in an `eval` (`:1679`).
3. `_run` sends an operation applied at once in-process (`:2591-2602`). Otherwise it asks `_daemon_for($conn)` (`:2603`). `_daemon_for` (`:1100-1111`) returns no client when `odoo_daemon` is `off`, builds one through `Lazysite::Odoo::Daemon::client` (`Daemon.pm:406-418`), and with `on` and no client returns nothing (in-process), with `required` dies `daemon-down`.

## 2.2 The three requests

`_run_daemon` (`Odoo.pm:2699-2767`) builds the request fields once: `credential` and `actor` (`:2701`; `_actor_label` is `:1414-1424`, the person: `account:<name>`, `visitor:<hash>`, `session:<id>`, `scheduled`, `public`). The key is sent only for a write that has one (`:2705-2706`).

1. **`run`** (`:2708`): `$cl->run( operation, params, credential, actor, idem? )`. oomd plans, writes a run folder, and answers `kind: plan` with a Plan object, `run_id` and, on a repeat, `repeat: 1`.
2. Lazysite stores the plan itself: a folder under `plans_dir()` named by `_idem_pid($idem)` for a key (`:2728`) or a random name (`:2736`), `plan.json` and `meta.json` with `binding`, `operation`, `owner`, `created`, `fingerprint`, `run_id` and `idem` (`:2739-2744`). A key whose `meta.json` already carries the same `run_id` reuses the folder (`:2730-2733`).
3. **`approve`** (`:2747`): `$cl->approve( run_id, %req, %ik, actor => "binding:$b->{id}", note => 'apply: immediate on the binding' )`. The later `actor` replaces the one in `%req`, so the **approval is by the binding and the plan is by the person** (the same split is in-process: `:2675`; `t/unit/odoo/40-an-apply-is-approved-by-its-maker-or-its-binding.t:68` asserts `binding:quick`).
4. **`apply`** (`:2749`): `$cl->apply( run_id, %req, %ik )`; its actor is the person.
5. The answer is made by `_applied_answer( $pid, $ar, give => 1 )` (`:2751`, defined `:2778-2784`): `ok`, `applied`, `plan`, `repeat` and `result` from `_result_summary`. An answer with no `result` is oomd's `kind: nothing` and is built from the plan's own changes by `_nothing_to_apply_result` (`:2786-2806`), which **reads the local `plans_dir()/<pid>/plan.json`** (`:2789`).

That is three socket requests and no more: the client is built with `fallback => 0` (`Daemon.pm:414`), so `Odoo::Ops::Client::Daemon::call` makes no health check of its own (`/srv/projects/odoo/boom/lib/Odoo/Ops/Client/Daemon.pm:166-190`), and with no `config` its policy check returns at once (`_policy_agrees`, `:136-139`). I read boom 0.65's copy; the vendored 0.44 copy of `call` is the same except for that policy line (compared by `diff`).

## 2.3 After the answer

- `_finish` records the call (`:2833-2835`) and, for an incomplete result, turns it into `apply-incomplete` with the sentence of `_incomplete_said` or, when a change was sent and never answered, the "unknown" sentence (`:2836-2849`).
- An anonymous binding's spent plan has its parameters and visitor hash redacted from the local and the daemon's run folder (`:1689-1690`; `_redact_spent_plan` `:1984-2037` finds the daemon's folder through `meta.json`'s `run_id`, `:1996-1999`).
- `_note_unknown` (`:1692`, `:2233-2256`) reads `meta.json` and, for a result with unknown changes, writes `meta.unknown`; `resume` refuses any run whose `meta.json` has none (`:2374`). The resume reads the journal in the daemon's run folder (`_run_journal`, `:2284-2290`).

## 2.4 What a failure leaves today

An error in `approve` or `apply` (a refused approval, a stale plan, a timeout) leaves `_run_daemon` through its `eval` (`:2737-2757`); the `unless ($res)` branch removes the local plan folder unless it was reused (`:2758-2765`) and rethrows. The daemon keeps its run, approved and unapplied. A timeout is an `Odoo::Error` of kind `transport` (`/srv/projects/odoo/boom/lib/Odoo/Ops/Daemon/Path.pm:148-149`), which `fault` says as `transport-failure` (`Odoo.pm:662-665`).

# 3. What run-apply offers

From `core-67` (`:19-46`), `OPS.md:4785`, and the code in `/srv/projects/odoo/boom/lib/Odoo/Ops/Service.pm:837-894` (read, not run).

Request
: `{"v":1,"phase":"run-apply","op":NAME,"params":{...},"credential":{...},"actor":A,"note":N,"options":{...},"idem":KEY}`. `idem` is required (`Service.pm:838-840`, `usage` without). The key is 1 to 128 printable characters (`:281-282`).

What oomd does
: Refuses first, before any plan: no key, a read or an operation applied at once (`:845-846`), a config with `allow_writes` off (`:849-850`, `refused/read-only`). Then claims the key, plans as `run` does (`:868`), binds the key to the run with phase `run-apply` (`:872-873`), answers `kind: nothing` with no approval when the plan has no work (`:876`), approves with the note (`:877`), applies with the options (`:878`).

Answer
: On success `kind: result` with `result`, `path`, `dir`, `idem`, plus `run_id`, `fingerprint` and `approval` (`:879`; `_apply` builds the first set, `:772`). **It carries no Plan object and no plan path beyond `dir`.** A nothing answer is `kind: nothing` with `dir`, `run_id`, `fingerprint`, `idem` (`:876`).

One actor
: The request's `actor` is stood in for the process's (`Service.pm:175-176`); the plan's `by` is the context's actor (`:644`) and the approval's `by` is `Trail->resolve_actor` (`:794`), which returns that same option first (`Trail.pm:160`). So the plan, the approval and the apply all carry **one** actor. The note is the only free text on the approval.

A repeat
: With the same key and the same digest (operation, parameters, note, options), `_run_apply_answer` (`:883-894`) answers from the first run: `kind: result` with `repeat: 1` once applied (`_idem_answer`, `:696-714`), `kind: nothing` with `repeat: 1`, or **`kind: plan` with `repeat: 1`** when the run is approved and unapplied. The spec says it does not retry (`OPS.md:4785`; the code at `:711-713` returns the plan and never applies). A repeat sent while the first runs waits on the key's lock (`lib/Odoo/Ops/Runs.pm:234`, `idem_claim`: "waiting for another process that holds it").

Refusals
: A key bound with phase `run`, `approve` or `apply`: `refused/idem-phase` (`Service.pm:858-861`). The same key and another request: `refused/idem-mismatch` (`:862-865`). A key bound before 0.65 has no phase and is named "a run, approve or apply request" (`:859`).

Offered
: `health` answers `phases: [run check apply revert resume approve run-apply]` (boom `lib/Odoo/Ops/Daemon.pm:1078-1079`; `Service.pm:250-258`). `Odoo::Ops::Daemon::Path->health` returns the result hash (`Path.pm:162-167`), so `phases` is at the top of what lazysite's own call to it receives. Lazysite already calls it that way (`Daemon.pm:436-439`). **Not verified at run time**: that a live 0.65 oomd's answer has that shape (I read the code, not an answer).

An older daemon
: Vendored 0.44 answers a phase it does not know as `usage` with the message `unknown phase 'run-apply'` (`t/vendor/oom/lib/Odoo/Ops/Service.pm:250`), before it does anything. Whether every older oomd does the same is unverified.

Not in boom 0.65: a `run_apply` method on the client. `Odoo::Ops::Calls` has `run`, `check`, `apply`, `approve`, `revert`, `resume` (`/srv/projects/odoo/boom/lib/Odoo/Ops/Calls.pm:22-52`) and the client's `call` takes a request hash (`Client/Daemon.pm:166`). Lazysite sends `$cl->call( { phase => 'run-apply', ... } )`.

# 4. The change

All in the Odoo extension.

## 4.1 One branch in `_run_daemon`

For a write with `apply: immediate`, when the daemon offers `run-apply` (section 5), `_run_daemon` makes one request and no other:

```text
$cl->call({ phase => 'run-apply', op => operation, params, credential, actor, note, idem => KEY })
```

and builds the same hash the three-request branch returns. The three-request branch stays as it is, untouched, for a daemon that does not offer it, for a plan that is to be confirmed later (`apply` is not `immediate`), and for the confirm, withdraw and resume flows (`_confirm_daemon` `:2810-2821`, `_resume_daemon` `:2489-2521`), which keep their separate `approve` (the spec says so: `core-67:43`).

## 4.2 The key

`run-apply` needs a key; most immediate writes have none (a caller's key is optional, `Odoo.pm:1624`; `idem_derive` refuses a sender who is nobody, `:1463-1465`, so an anonymous public write cannot have one).

- A caller's key: send the derived `lz1-` key, as the three requests do (`:2705`).
- No caller key: lazysite makes one for this request, `lz1-r` plus 32 random hex digits from the generator `_new_plan_dir` already uses (`Lazysite::Odoo::Visitor::random_hex`, `Odoo.pm:3577-3581`). It is one request's key and is used nowhere else: it is not written to `meta.json`, not put in the call record, and the plan folder is a random one (as `:2736`). So a keyless write behaves as it does today for a repeat: there is none.

The cost is one file per write in oomd's `runs/.idem` registry (boom `lib/Odoo/Ops/Runs.pm:74-75`, `idem_claim`). Whether oomd removes the file when the run's folder goes is **not found** in boom (the only `.idem` code in `lib/` is `Runs.pm`). Lazysite's prune removes old plan and run folders (n987, `docs/OPERATOR.md:659`); I did not find that it names `.idem`. Risk R2.

## 4.3 The actor

One request means one actor (section 3). Today the plan and the apply are the person's and the approval is the binding's. Section 11, question 1, puts the choice to the owner. The recommended build sends the person's label (`_actor_label`, as `run` and `apply` do today) and a note that names the binding, `apply: immediate on the binding <id>`. The note on the three-request approval is `apply: immediate on the binding`; the approval's `by` is what changes from `binding:<id>` to the person.

## 4.4 The local record, written from the answer

After a successful answer lazysite writes the local plan folder and `meta.json` (same fields as `:2739-2744`):

- `fingerprint`: from the answer (`fingerprint`, `Service.pm:879`);
- `run_id`: from the answer;
- `idem`: only for a caller's key;
- `binding`, `operation`, `owner`, `created`: as today.

It does not write `plan.json`: the answer carries no Plan object, the daemon's own `plan.json` is in the run folder (`Service.pm:642`), and a second copy of a visitor's parameters is one more record for `_redact_spent_plan` to reach. Two readers of the local `plan.json` need changing for this:

- `_nothing_to_apply_result` (`:2789`) reads `plans_dir()/<pid>/plan.json`. For a `kind: nothing` answer it reads `runs_dir()/<run_id>/plan.json` instead, the path `_run_journal` and `_daemon_run_gone` already build from `Lazysite::Odoo::Daemon::runs_dir` (`Odoo.pm:1925`, `:2284-2290`), and the `run_id` is held to `\A[A-Za-z0-9][\w.-]{0,127}\z` as at `:1862`.
- `_redact_spent_plan` walks `meta.json plan.json run.json result.json` of both folders and skips a file that is not there (`:2002-2003`), so a missing local `plan.json` needs no change.

If `meta.json` already exists with the same `run_id` (a repeat) it is left alone, as `:2730-2733` does.

The order differs from today: the three-request path writes `meta.json` before approving, `run-apply` can only write it after the answer. So a request that times out leaves no local record, which section 6 covers.

## 4.5 The answer

The answer is the existing `_applied_answer( $pid, $ar, give => 1 )` over what `run-apply` returns: `kind: result` has `result` (a `ref`, `:2782`); `kind: nothing` has none and gets `_nothing_to_apply_result` (`:2780`); `repeat` is carried (`:2783`). Nothing in `_applied_answer` changes. `fingerprint`, `approval` and `run_id` stay in lazysite; none reaches the page (as `run_id` and the approval do not today).

## 4.6 Timing phase

Today the endpoint enters `plan`, `plan-store`, `approve`, `apply` (`Odoo.pm:2707`, `:2726`, `:2746`, `:2748`; registered at `:59`; described in `docs/FEATURES.md:1029` and `docs/OPERATOR.md:649-651`). One request cannot be split into three. Proposal (new): register a phase `run-apply` (`Lazysite::Timing::register_phases` at `:59`) and enter it for the one request, so the access log's `tm` says which path a write took and SM1576's measurement can tell the two apart. Written so as not to touch `t/unit/odoo/272`, which proves the three-request phases against vendored 0.44.

# 5. How lazysite tells the daemon offers it

## 5.1 What is read, and where it is kept

The question is whether `health`'s `phases` lists `run-apply`.

- The endpoint is warm-forked or a CGI: each request is a fresh process, and the parent holds code only (`lib/Lazysite/WarmFork.pm:11-18`). A value held in memory is lost with the request, so "read once per daemon and kept" (SM1581 item 1) needs a file. A pooled page worker persists, and a memo in the process can sit beside the file.
- **New record** `store_dir()/oomd-phases.json` (`store_dir` is `lazysite/odoo`, `Odoo.pm:78`), mode 0660 as the store's other files: `{ "pid": N, "phases": [...], "at": EPOCH }`.
- **New function** `Lazysite::Odoo::Daemon::offers( $root, $phase )`:
  1. read the supervisor's pid for oomd with `Lazysite::Daemon::Supervisor::service_pid( $root, 'oomd' )` (`lib/Lazysite/Daemon/Supervisor.pm:177-183`; `Daemon.pm:395` already uses it): a file read and a liveness check, no socket;
  2. if the record's `pid` equals it, answer from the record;
  3. otherwise ask `health` (`Odoo::Ops::Daemon::Path->health( socket, timeout => 3 )`, as `Daemon.pm:436-439` does), keep `phases` (an empty list when the key is absent) under that pid, and answer;
  4. if there is no supervisor pid (an oomd the supervisor did not start) keep nothing, ask `health` once per process, and answer;
  5. if `health` fails, answer "not offered" and keep nothing.
- `Lazysite::Odoo::Daemon::status` (`Daemon.pm:423-455`) puts `phases` into its `health` hash, so `lazysite check` and the Odoo status page can say it.

A restart of oomd is a new pid, so a daemon upgraded under the same site is asked again. Unverified: that every upgrade of the package restarts oomd through the supervisor rather than leaving the old process; the safety net in 5.3 answers the case where it does not.

## 5.2 Which key decides

The record decides per daemon, not per request. Per request lazysite also checks the key's path (section 5.4).

## 5.3 When it is not offered

The three requests, exactly as now. No file or answer of the current path changes.

A safety net for a record that is wrong (an oomd replaced behind the supervisor's back): when `run-apply` is answered `usage` and the message begins `unknown phase 'run-apply'`, lazysite writes "not offered" under the current pid and sends the three requests for this write. Nothing was planned, so nothing is repeated (verified for 0.44's order of checks, `Service.pm:250` before any work; for other older versions unverified). Any other `usage` answer is a refusal and is not retried.

## 5.4 A key that is already on the other path

SM1581 item 3 says a key a three-request write holds "stays on that path" and that `refused/idem-phase` is "mapped to a refusal that says so". Both can be done:

- Before choosing, `_run_daemon` already reads `meta.json` for the key's folder (`:2729`). New: a `meta.json` with a `run_id` and **without** the new field `run_apply: 1` was made by the three-request path (or by an older lazysite), so the write stays on three requests and `run_apply` is not offered for this key. A `meta.json` with `run_apply: 1` goes to `run-apply` (a repeat). No `meta.json` goes to `run-apply`.
- If oomd still answers `refused/idem-phase` (the key's first write left no local record, or the record was pruned), lazysite maps it to a refusal that says the key was used by a write made the other way and that the request needs a key of its own, and sends nothing else (new entry in `%REFUSED_KIND`, `Odoo.pm:538-554`; today the code has no entry and `fault` would say "the call was refused before {name} answered", `:667-668`).
- A daemon that stops offering `run-apply` after a key was bound by it: the three requests would send `run` with a key whose digest was made for `run-apply` and oomd answers `refused/idem-mismatch` (`Service.pm:584-588`, unverified for the phase column). The caller is told the key was used for a different request. That is rare (a downgrade) and is risk R5.

# 6. Failure handling and what the caller sees

Every row ends in the answer the current path gives for the same event, except where it says otherwise.

| Event | What lazysite does | What the caller sees |
|---|---|---|
| A refusal before anything is made: `usage`, `idem-mismatch`, `idem-phase`, `read-only` | dies with oomd's error; no local record is made (none was written yet) | `invalid`, `refused`, `refused` (the new sentence for `idem-phase`), `read-only`: the kinds `fault` gives them now (`Odoo.pm:540`, `:548`, `:697-709`) |
| A refusal while planning or approving (`Service.pm:868`, `:877`) | the same | the kind `fault` gives that refusal |
| The apply ran and the result is complete | writes `meta.json`, answers | `ok`, `applied`, `plan`, `result` as today |
| **A partial apply**: the result is not `ok` | writes `meta.json` first, then `_applied_answer` returns `ok => 0`; `_finish` makes it `apply-incomplete` (`:2836-2849`) | the same sentence, counts and changes. If a change is `unknown`, `_note_unknown` finds `meta.json` (`:2239`), writes `meta.unknown`, and the answer carries `run` and `may_assume`; `resume` reads the journal in the daemon's run folder (`:2284-2290`) and is unchanged |
| **Nothing to apply**: `kind: nothing` | `meta.json` is written; the empty or held result is built from the daemon's `plan.json` (4.4) | the answer SM1532 made for the three-request path; no approval was made (spec: `core-67:27`) |
| **A repeat of a caller's key**, applied | oomd answers from the first run; `meta.json` is kept | `repeat: 1` and the first result, nothing made twice (as test 97 proves for three requests) |
| **A refused apply after the approval**, first request | oomd raises the apply's refusal; the run stays approved and unapplied (`OPS.md:4785`); nothing local was written | the kind `fault` gives it (`stale` is `Odoo.pm:544`) |
| the same key again | oomd answers `kind: plan` with `repeat: 1` and the approval, and applies nothing (`Service.pm:711-713`) | **differs from today**: the three-request path re-sends `approve` and `apply` for the key. Lazysite answers a refusal that says the first write was approved and not applied, that the data it read may have changed, and that a new key makes a new request (new code `idem-unapplied`, kind `refused`). Question 2 |
| **A timeout** or a closed socket | `transport` error; nothing local was written; no folder to remove | `transport-failure`, the sentence today's timeout has (`Odoo.pm:662-665`). The daemon may have finished: a repeat of a caller's key waits on the key and answers the first answer (`Runs.pm:233-236`), and lazysite then writes the `meta.json` it did not have (4.4: not "reuse" when absent). A keyless write has no repeat, as today |
| The daemon is down | `daemon-down` is recognised as now (`:2607`) and `on` falls back in-process (`:2608-2610`) | unchanged |

Two things are not the same as today and are stated, not hidden:

1. The timeout budget. The client's timeout is `odoo_timeout + 15` seconds per request (`Daemon.pm:414`; `odoo_timeout` is 1 to 120, default 30, `Odoo.pm:271`, `:328`). Three requests have that budget each; one request has it for plan, approval and apply together. Unverified whether any real write needs the difference. Risk R3.
2. A crash of the web process between the request and the `meta.json` write leaves a run oomd knows and lazysite has no record of; today's order leaves the record first. A caller's repeat heals it; a keyless write cannot repeat. Risk R4.

# 7. Tests to add

Rule: no real Odoo, no network. Every Odoo write goes to OOM's fake Odoo (`Odoo::Test::CliFake`) through the vendored 0.44 oomd, started by `t/lib/OdooDaemonTest.pm` (`oomd_site`, `oomd_env`, `oomd_start`, `oomd_up`), as tests 61, 85, 97 and 104 do. Test numbers are chosen at build from numbers free on the branch (`t/unit/odoo` is at 420 on this tree).

## 7.1 The stand-in

The vendored daemon is 0.44 and offers no `run-apply`, so a daemon that offers it has to be played. New `t/lib/OdooRunApplyClient.pm`: an object with the client's `call`, `run`, `approve`, `apply`, `resume` and `health`, wrapping the **real** vendored client so the plan, the approval and the result are made by real OOM against the fake Odoo.

- `health` answers the real health plus a `phases` list the test sets (with `run-apply`, without, or absent).
- `call( { phase => 'run-apply', ... } )` does `run`, `approve` (the request's actor and note) and `apply` through the real client under the same key, and returns what `Service.pm:879` returns: the apply's answer, `run_id`, `fingerprint`, `approval`, `idem`. It records every request the extension makes, by phase, in order.
- Knobs: refuse before planning (`usage`, `idem-mismatch`, `idem-phase`, `read-only`); make the apply refuse after the approval (and then answer `kind: plan`, `repeat: 1` to the same key); answer `kind: nothing`; fail with a `transport` error; answer a partial result.
- The tests install it by `no warnings 'redefine'; local *Lazysite::Odoo::Daemon::client = sub { ... }` (precedent: tests 72, 360 and 362 in `t/unit/odoo` load `no warnings 'redefine'`; I did not read what each redefines). No seam is added to production code.

What it cannot prove: that a real 0.65 oomd answers as the stand-in does. The stand-in encodes what `OPS.md` and `Service.pm` say. Question 3 asks whether to adopt boom 0.65 in `t/vendor/oom` so the real daemon is the stand-in.

## 7.2 The cases

Each is named by what it proves.

1. an immediate write on a daemon that lists `run-apply` makes exactly one request, `run-apply`, and no `run`, `approve` or `apply`, and the fake Odoo has one new record;
2. a daemon whose health has no `phases`, and one whose `phases` lacks `run-apply`, each get `run`, `approve`, `apply` in that order (the recording wrapper over the real 0.44 client), and the existing daemon tests 61, 85, 97, 104 and 272 pass unchanged (they run on vendored 0.44, which offers no `run-apply`);
3. the two paths give the same answer for the same write: `ok`, `applied`, `plan` shape, `result` (`total`, `counts`, `created`, `changes`) deep-equal, `repeat` absent;
4. `meta.json` after a `run-apply` carries `binding`, `operation`, `owner`, `created`, `fingerprint` equal to the daemon's, `run_id`, `run_apply`, and `idem` only for a caller's key; there is no local `plan.json`;
5. a keyless write sends a key that begins `lz1-r`, two writes send two keys, and the key is in no call record and not in `meta.json`;
6. a caller's key sends the derived `lz1-` key; a repeat answers `repeat: 1` with the first result and nothing is made twice;
7. the offered answer is read once and kept: ten writes make one `health`; a changed supervisor pid makes one more; a failed `health` keeps nothing and sends the three requests;
8. a key already on the three-request path (a `meta.json` with a `run_id` and no `run_apply`) stays on three requests although the daemon offers `run-apply`;
9. the stand-in's `idem-phase` refusal is the named refusal, and the stand-in sees no `run`, `approve` or `apply` after it;
10. `usage`, `idem-mismatch` and `read-only` are `invalid`, `refused`, `read-only`, and leave no plan folder;
11. a partial apply is `apply-incomplete` with the same counts; an unknown change sets `meta.unknown`, gives `run` and `may_assume`, and a `resume` through the daemon finds the journal and settles it;
12. a nothing plan answers the empty-or-held result of `_nothing_to_apply_result`, built from the daemon's `plan.json`, with no approval in the run record;
13. an apply refused after the approval is the apply's refusal kind the first time; the same key again is `idem-unapplied` and the stand-in sees no `apply` (two `run-apply` requests and nothing else);
14. a timeout is `transport-failure`, leaves no plan folder, and a repeat of the caller's key writes the `meta.json` and answers the first answer;
15. the answer to an old daemon's `usage` "unknown phase" is three requests for that write and "not offered" kept, and any other `usage` is a refusal;
16. an anonymous binding's spent `run-apply` write leaves no visitor hash or parameter value in `meta.json`, `plan.json`, `run.json` (including the approval's `by`) or the journal of the daemon's folder (`_redact_spent_plan`), whichever actor question 1 chooses;
17. the access log's `tm` for a one-request write has `run-apply` and none of `plan`, `approve`, `apply`;
18. `lazysite check` says the oomd offers `run-apply`, and says which OOM version lacks it.

## 7.3 Lints for the build

02 and 06 on each Perl file, 676 for the new files, 209 (no new module is expected: `Digest::SHA`, `JSON::PP`, `File::Path` are used already), 240, 321, 335 and 391 for the extension's code, 118 and 912 for the new tests, 594 if `docs/SECURITY.md` changes, 199 for the changelog entry, 09, 210 and 244 for the filing's status note.

# 8. Docs to change

- `starter/lazysite/templates/docs/odoo.md`: the `odoo_daemon` entry (`:105-114`) says an immediate write is one request to `oomd` from boom 0.65 and three before; the idempotency section (`:686-741`) says a key belongs to one way of writing and what the new refusal means; the refusal table (`:1487`) gains `idem-phase` and `idem-unapplied`. Names the boom version: **0.65**.
- `docs/FEATURES.md:1029` and `docs/OPERATOR.md:649-651`: the `run-apply` phase.
- `docs/SECURITY.md`: the new `oomd-phases.json` record and, by the answer to question 1, who the approval names (lint 594).
- `CHANGELOG.md`: one entry with `(PENDING)` (lint 199).
- `docs/feature-requests/SM1581-...md`: the status note, and the corrections in section 10 (lint 09, 210, 244).

# 9. Risks

R1. A stand-in only. Until `t/vendor/oom` is 0.65, no test sees a real `run-apply`. The first real run is on the HPS lab, not here (question 3).

R2. One `.idem` file per immediate write, where a keyless write made none. Whether oomd or lazysite removes them is not found. A busy shop's `runs/.idem` grows with its writes.

R3. One timeout covers three steps (section 6).

R4. A crash between the answer and the `meta.json` write leaves an unrecorded run.

R5. A daemon downgraded under a bound key answers the three requests with `idem-mismatch`.

R6. The audit's actor changes for the approval (question 1). Whatever the owner chooses, `docs/SECURITY.md` says it and test 40's twin for the daemon path asserts it.

R7. The record `oomd-phases.json` is a second place that can be wrong. It is keyed by the supervisor's pid and the safety net of 5.3 covers the case where it is. A store that cannot be written is "ask `health` each write", slower, never wrong.

R8. The filing's saving is oomd's fixed cost per request. Nothing in this plan measures it; SM1576 does, through the endpoint.

# 10. Corrections to the filing

1. **"sends one `run-apply` with the request's `idem`"** (`SM1581:33`). Most writes have no `idem`: it is set only when the caller sent a key (`Odoo.pm:1624-1630`), and an anonymous sender cannot (`:1463-1465`). `run-apply` refuses a request with no key (`Service.pm:838-840`). Lazysite must make a key (4.2).
2. **"the binding's actor"** (`:33`). The request has one `actor` and it is the plan's, the approval's and the apply's (section 3). Today the plan and apply are the person's and only the approval is `binding:<id>` (`Odoo.pm:2747`). Sending the binding's actor drops the person from OOM's audit of the write.
3. **"the local plan record ... is still written, from what `run-apply` returns"** (`:34`). `meta.json` can be (`fingerprint` and `run_id` are in the answer). `plan.json` cannot: the answer has no Plan object. `_nothing_to_apply_result` reads the local `plan.json` (`Odoo.pm:2789`) and needs the daemon's (4.4).
4. **"An apply refused after the approval ... is answered as the three-request path answers a refused apply today, and SM1275's resume still works on it"** (`:36`). The first request is answered the same. A repeat is not: the three-request path sends `approve` and `apply` again for the key (`Odoo.pm:2747-2749`); `run-apply` answers `kind: plan` and applies nothing. And SM1275's resume applies only to a run with an unknown change (`Odoo.pm:2374`); a refused apply has no journal to resume. What stays true is that a partial apply with an unknown change is still resumable.
5. **"A key a three-request write already holds stays on that path; `refused/idem-phase` is mapped ... never retried down the other path"** (`:35`). Both hold only if lazysite knows which path wrote a key. It can for a key with a local `meta.json` (5.4); for one without, oomd's refusal is the only signal.
6. **"`usage`, `idem-mismatch` and `read-only` map to the kinds the extension gives for them today"** (`:37`). True, and `idem-phase` has no entry today (`Odoo.pm:538-554`), so it would be said as the generic "refused before answered" unless one is added.

Not a correction: the filing's "oomd lists `run-apply` in `result.phases`" is right in effect. In the answer lazysite receives `phases` is at the top of the health hash, because `Path->health` returns `result` (`Path.pm:166`).

# 11. Questions for the owner

1. Who is the actor on the one request?
   Today oomd's record says the person made the plan and the apply, and the binding approved it. One request has one actor.
   Options: (a) the person's label as `run` sends it, and a note that names the binding (`apply: immediate on the binding <id>`); (b) `binding:<id>` as the filing says, so OOM's audit names the binding for the plan, the approval and the apply and not the person; (c) keep three requests until boom adds a separate approver field.
   Recommended: (a). OOM's audit is for who caused a change (`Odoo.pm:1412-1413`), and (b) removes the person from every immediate write on a shop. The standing approval stays on the record in the note and in lazysite's own `meta.json` (`binding`). (c) delays a saving that is already built. The approval's `by` becomes the person's label, not `binding:<id>`; the redaction of a visitor hash already reaches `run.json`'s approval (`Odoo.pm:2002-2005`) and case 16 tests it.

2. What does a caller see when a key's apply was refused after approval and the key is sent again?
   `run-apply` will not retry (`Service.pm:711-713`); the three-request path does.
   Options: (a) a refusal that says the first write was approved and not applied and a new key makes a new request (`idem-unapplied`, kind `refused`); (b) lazysite sends `apply` for that run with the same key (daemon behaviour for that is unverified: `_idem_bind` takes a key bound by `run-apply` for the same run without checking its phase, `Service.pm:677-683`, but no test or document says so, and it puts both paths on one key); (c) answer it as `stale`, the likeliest cause, without knowing it.
   Recommended: (a). It states what oomd answered, claims nothing about the cause, and keeps the two paths apart as item 3 of the filing asks. (c) says a thing lazysite does not know.

3. How is `run-apply` tested beyond the stand-in?
   Options: (a) the stand-in of 7.1 only, until a later commit adopts boom 0.65 in `t/vendor/oom` with `tools/vendor-oom.sh` (`docs/DEVELOPER.md:293`), filed on its own; (b) adopt 0.65 first, so the real oomd is the stand-in and every daemon test runs on it; (c) the stand-in, and a manual run of the real oomd on the HPS lab before release.
   Recommended: (a), with (c) as the release check. Adopting 0.65 moves every Odoo test from 0.44 to 0.65 and is a reviewable commit of its own (`docs/DEVELOPER.md:293-294`); it must not hide in this change. The cost of (a) is that nothing here sees a real `run-apply` until (c).

4. A write with no key from the caller: a generated key per request, or the three requests?
   Options: (a) lazysite makes a one-use key (4.2), so every immediate write gets the saving, and each makes one file in oomd's `.idem` registry; (b) `run-apply` only where the caller sent a key, which leaves the basket's keyless writes on three requests.
   Recommended: (a). The writes the filing names (the basket and checkout) are the ones with no key; (b) saves nothing for them. R2's file growth is the price and is for the build to measure; if oomd does not remove the files, a prune of `.idem` for runs that are gone belongs in the daemon's side, not in lazysite.

# 12. The owner's decisions

The owner took the recommendation on all four questions on 17 December 2026 ("go with your recommendations on all the plan questions"):

1. The actor on the one request is the person's label, as `run` sends it, with a note naming the binding (`apply: immediate on the binding <id>`).
2. A key sent again after its apply was refused post-approval is answered with a refusal (`idem-unapplied`, kind `refused`) saying the first write was approved and not applied, and a new key makes a new request.
3. `run-apply` is tested with this plan's stand-in; adopting boom 0.65 in `t/vendor/oom` is filed on its own; a manual run of the real oomd on the HPS lab is the release check.
4. A write with no key from the caller gets a one-use key that lazysite makes, so every immediate write takes the one request.
