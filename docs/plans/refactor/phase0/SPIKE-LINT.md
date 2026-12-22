# Phase 0 item 6: the lint spike

`spec/MIGRATION.md` phase 0 item 6: "the `B` optree walk of MODULE-SPEC 17.1 run over today's
`extensions/` and `lib/Lazysite/Remap.pm`, to measure false positives."

Files in this directory:

- `lint-spike.pl`: the walk. It compiles each file in a child perl, walks every sub (named and
  anonymous) with `B::walkoptree`, applies the argument checks of 17.1 that can be written
  against today's code, and writes one row per hit with the source line.
- `lint-spike-judge.pl`: the judgement of each hit, written as rules (the hits were read by
  group before the rules were fixed).
- `lint-spike-hits.tsv`: **every hit**, with `file`, `line`, `op`, `check`, `detail`, `verdict`
  (`TP`, `FP` or `NOTE`), `reason`, and `source` (the source line). 899 data rows (806 hits, 93 `NOTE`
  rows for ops outside the 17.1 list, below) plus a header line.

Reproduce: `perl docs/plans/refactor/phase0/lint-spike.pl --root <checkout> --out hits.tsv`, then
`perl docs/plans/refactor/phase0/lint-spike-judge.pl hits.tsv > lint-spike-hits.tsv`. The walk
read-only compiles the files; it writes nothing else. It ran on ai-dev under the heavy lock
at `nice -n 19 taskset -c 0,1 timeout`, in the foreground, after the checks were written.

## What it walks

60 files: `lib/Lazysite/Remap.pm` and the 59 `.pm` files under `extensions/*/lib/`
(aiforms, app-offline, odoo, oidc, payments). Every one compiled (0 failures). 113,915 ops
in all. The walk and compile of the 60 files took 1,954 ms in total (the `require` is in that
figure; it is not split out). Not walked, and so not counted:

- the 21 `extensions/*.pl` payload scripts (17.1 names module files under `lib/` and
  `migrations/`);
- file-scope code outside any sub (the walk starts at each sub's root, as `p0-mech.pl` does);
- ops inside string evals, which do not exist until run time.

The anonymous subs are walked: the closure's `anoncode` op names a pad entry, and a walk
that starts from named subs only (the bench's `optree.*` rows) misses them. This walk has 4,975
more ops than the bench's 108,940 on the same files (4.6 percent). As a cross-check, the
by-name hits here are 282; the bench's raw by-name count, taken without `require` (which the
argument check removes), is 281 (541 less 260). The difference is one op in an anonymous sub.

## The checks applied

From 17.1: the ops refused by name (`open`, `sysopen`, `open_dir`, `readdir`, `unlink`,
`rename`, `mkdir`, `rmdir`, `chmod`, `chown`, `utime`, `symlink`, `link`, `readlink`,
`truncate`, `glob`, `stat`, `lstat`, the file-test ops, `socket`, `connect`, `bind`, `listen`,
`accept`, `send`, `recv`, `system`, `exec`, `backtick`, `fork`, `wait`, `kill`, `syscall`,
`entereval`); `require` and `do FILE` whose argument is not a constant; `%ENV` in any form
(including `$ENV{x}`, which compiles to `multideref`); reads of `STDIN`; `entersub` of a named
function outside the F-23 lists and the module's own packages; `entersub` of a constant string
used as a name; and `method_named` on a constant class outside the allowlist.

"Own packages" are the packages declared in the same extension's `lib/`, plus
`Lazysite::Module::API`. Today's extensions do not use the `Lazysite::Mod::<Own>` namespace of
F-11, so this stands in for it. An imported function is resolved to the package that defines it
(`JSON::PP::decode_json`, not `Lazysite::Aiforms::Fields::decode_json`). Without that step an
imported name would look like the module's own function and pass.

Not done: regex ops carrying code blocks, and the source scan (pass 2 of 17.1). The F-rules
that are flow properties (F-15, F-17, F-18, F-19) are not in the walk by 17.1's own account.

## Counts

| Check | Hits | True positive | False positive |
|---|---|---|---|
| refused op by name | 282 | 282 | 0 |
| `entersub` of a named function outside the lists | 422 | 412 | 10 |
| `method_named` on a constant class | 91 | 81 | 10 |
| `%ENV` | 9 | 9 | 0 |
| `require` of a non-constant | 2 | 2 | 0 |
| `entersub` of a constant string, `STDIN`, string `eval` | 0 | 0 | 0 |
| **Total** | **806** | **786** | **20** |

**The false-positive rate is 20 of 806, 2.5 percent** (12 of 739 distinct source lines, 1.6
percent: some lines hold two hits). 52 of the 60 files have at least one hit. The eight
without are `Aiforms/Secrets.pm`, `Ext/AppOffline.pm`, `Odoo/Basket/Copy.pm`,
`Odoo/Basket/Lines.pm`, `Odoo/Basket/Pay.pm`, `Odoo/Download.pm`, `Odoo/Name.pm` and
`Payments/Money.pm`. By extension: odoo 546, payments 141, aiforms 60, oidc 48, `Remap.pm` 11.
By op, for the 282 refused by name: `open` 58, `unlink` 40, `ftdir` 30, `sysopen` 20, `stat` 20,
`ftis` 18, `readdir` 17, `open_dir` 17, `ftfile` 13, `rename` 10, `fteread` 9, `kill` 7,
`chmod` 6, `truncate` 5, `ftewrite` 3, `mkdir` 2, and one each of `utime`, `glob`, `ftsock`,
`ftlink`, `fteexec`, `fork`, `exec`.

## How each hit was judged

The definition used: a hit is a **true positive** when the code does what the rule behind the
op forbids, or when the spec sends the same work through a service (the reason names the rule
and the replacement). It is a **false positive** when the code does nothing the rules aim to
stop and the spec names no replacement, so the only fix is to extend the allowlist. Each row of
`lint-spike-hits.tsv` carries its reason.

**How the verdicts were assigned.** `lint-spike-judge.pl` assigns every verdict by rule, per
group, from the hit's check, op and detail; the false-positive rate follows from those rules, so
it is only as good as they are. The rules: a refused op by name, `require`, `%ENV`, `STDIN` and
string `eval` are `TP` (the reason is the F-rule); an `entersub` into a `Lazysite::` package,
`File::Path`, `Cwd`, `Time::HiRes`, `POSIX::_exit`, `JSON::PP` or `Digest::SHA::hmac_sha256_hex`
is `TP` with the F-rule and its replacement; a method call on `JSON::PP`, the OOM library, an
HTTP client, `IO::Select` or `->can` is `TP`; and `File::Basename::*`, `version->parse` and
`Digest::SHA::sha256` are `FP` (pure, not on the F-23 list, no replacement named).

**What was read.** The agent that wrote the spike (not a human reviewer) read: the source line
of all 282 by-name hits; all 9 `%ENV` hits and both `require` hits; the source lines of the
`File::Basename`, `version`, `sha256`, `hmac_sha256_hex`, `POSIX` and `Time::HiRes` hits and of
a sample of the `JSON::PP` hits; and the list of distinct functions and classes in the `entersub`
and `method` groups with their counts. Not read line by line: the 310 core `Lazysite::` hits,
the other `JSON::PP` hits, the OOM-library method hits, `File::Path` and `Cwd` hits. For those
the verdict is the rule's, applied by package. A human check of a sample of those rows
is the sensible next step. The groups:

True positives, 786:

- 282 refused ops are file operations, file tests, directory reads, `kill`, `fork` and `exec`:
  F-01 and F-02. Every source line was read; none is an in-memory `open` (the judge rule for
  that case matched nothing). `-r _` and `-w _` reuse a previous `stat` and are counted as the
  file-test ops they are.
- 310 calls into `Lazysite::*` core packages (58 distinct functions, F-08), led by
  `Lazysite::Util::log_event` 112, `Lazysite::Paths::lazysite_dir` 26,
  `Lazysite::Util::cannot_read` 20, `Lazysite::Util::write_private_atomic` 17,
  `Lazysite::Util::secure_write_perms` 11, `Lazysite::Timing::to` 9,
  `Lazysite::Endpoint::random_hex` 8 and `Lazysite::Util::const_eq` 7. These are true by F-08;
  seven further `Lazysite::Odoo*` calls are from the payments extension into the odoo extension
  (`Payments/Check.pm:56` and `:59`, `Payments/Oom.pm:64`, `:146`, `:160` and `:164`,
  `Payments/Record.pm:467`; four distinct functions: `find_binding`, `confirm_paid_problem`,
  `call`, `order_event`). That is not core: it is true under F-08 and F-23, and the replacement is
  `$ctx->service($id)` of the other module (CORE 6.1), not a core API;
  they are also the list of what `$ctx` and `Lazysite::Module::API` must replace.
- 63 uses of `JSON::PP` (31 function calls, 32 `JSON::PP->new`): F-23 and F-07; the spec's
  replacement is `Lazysite::Module::API` `json_*`.
- 43 calls into the OOM library (`Odoo::Ops::*`, `Odoo::Error`, `Odoo::Client`,
  `Odoo::Transport::Session`): refused until a reviewed `deps.perl` entry names them (F-23).
- 26 `File::Path` calls and 12 `Cwd::abs_path` calls (F-01), 10 `Time::HiRes::sleep` (F-16),
  9 `Time::HiRes::time` (F-21; several are lock-wait polls, also F-16), 4
  `Digest::SHA::hmac_sha256_hex` (keyed hashing goes through `$ctx->crypto`, D33), 3
  `POSIX::_exit` (F-05), 3 `LWP::UserAgent` and `HTTP::Request` constructors (F-03), one
  `IO::Select` (F-03), two `->can` on a class (F-07).
- 9 `%ENV` reads and writes (F-04): `HTTP_HOST`, three reads of a test-delay knob
  (`LAZYSITE_ODOO_PRUNE_TEST_DELAY`), three `local $ENV{...}` around a child's start and two
  writes in the oomd launcher.
- 2 `require $file` of a discovered pack or provider file (F-06).

False positives, 20 (`lint-spike-hits.tsv`, verdict `FP`):

- 10 `version->parse` (Odoo version comparisons in `Odoo.pm`, `Odoo/Check.pm`, `Odoo/Daemon.pm`):
  a pure parse, not on the F-23 list.
- 9 `File::Basename::dirname` and `basename` (path arithmetic on the extension's own location;
  `Payments/Pages.pm:53` nests four calls): pure string functions not on the F-23 list.
- 1 `Digest::SHA::sha256` (`Ext/OIDC.pm:472`, a PKCE challenge): the raw digest is not among
  the four hex and base64 functions F-23 lists, and is as pure as they are.

A judgement call to note: `JSON::PP` (63 hits) is counted as true because the spec names a
replacement; a reader who counts "does nothing forbidden" would move those to false positives,
which makes the rate 83 of 806, 10.3 percent. The two readings are in the file as `TP` with the
reason "F-23 JSON::PP is not allowed", so both counts can be recomputed from it.

## What the walk does not see

- Method calls on a non-constant invocant: 305 in these files, as 17.1 says
  (`$ua->get($url)` after a constant-class `new` is seen only at the `new`).
- Calls through a code reference or a computed name: 190 in these files. None was a constant
  string used as a sub name.
- 93 ops that the F-rules forbid in effect and the 17.1 list does not name, reported as `NOTE`
  rows: `umask` 67, `flock` 19, `waitpid` 6, `pipe` 1. (`sleep`, `exit`, four-argument `select`,
  `chdir`, `chroot`, `fcntl` and `ioctl` were also looked for and are absent from these files.) The
  list names `wait` but not `waitpid`.
- A reported line is the line of the nearest `nextstate` before the op, not always where the
  statement starts: a hit inside a multi-line statement can sit on a continuation line (for
  example `Odoo.pm:766` and `Ext/OIDC.pm:436`, `log_event` calls inside statements that start on
  the line before), and a statement's first line can be reported for ops further
  down it (`Payments/Pages.pm:72`). The `source` column shows the line reported, not the whole statement.

## What 17.1 would need to change

To cut the false positives (20 to 0):

1. Add `File::Basename` (`basename`, `dirname`, `fileparse`), `version` (`parse`, `new`,
   `declare`, comparison) and the raw forms of `Digest::SHA` (`sha1`, `sha256`, `sha512`) to the
   F-23 pure lists. These 20 are the whole false-positive set.
2. Say in 17.1 that an imported function is judged by the package that defines it, not the
   package that imports it. The walk needs the resolution to get any of the 422 right; without
   it every imported function looks like the module's own.

To cut work the true positives cause (not false positives, but the migration cost they show):

3. Give the 58 distinct core functions in use an API: the leaders are logging, path lookup,
   private atomic writes, constant-time compare, timing and random hex. Of the 310 F-08 hits,
   the top eight functions are 210.
4. Decide a `deps.perl` entry for the OOM library before odoo's 43 hits can pass (F-23 says so).

To close gaps in what the walk finds:

5. Add `flock`, `umask`, `waitpid` and `pipe` (and `sleep`, `exit`, `chdir`, `select`) to the op
   list, or say that the source scan covers them. 93 uses are invisible to the list as written.
6. State that anonymous subs are walked (they carry 4.6 percent of the ops here) and by what
   route (`anoncode` and the pad), and say how `$x->m` and `$code->()` are covered: 495 of
   them in these files.
7. State what runs before the walk. 17.1 compiles the file in a separate process and walks it
   "at load, in the process that compiled the module", but `require` executes file-scope
   statements, so a module's top-level code has run before a refused op can quarantine it. A
   compile-only walk would avoid that. The spike ran `require`, so it did not try one.
8. Today's extensions are not in the `Lazysite::Mod::<Own>` namespace; the walk used "packages
   of the same extension" as a stand-in. Phase 1's generated manifests have to say which
   packages are the module's own.

The cost of the walk itself is in `MEASUREMENTS.md` item 11.
