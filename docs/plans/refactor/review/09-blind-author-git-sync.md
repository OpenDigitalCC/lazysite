# 09 Blind author: `git-sync` from the specification alone

Author: a Claude agent (Sonnet 5.5) given only `spec/` (not `WORKED-EXAMPLE.md`
or `examples/` until the draft was done), the current code
(`extensions/git-sync.pl`, `lib/Lazysite/Git.pm`) and the validator in `tmp/`.
Date: 11 Dec 2026. Module: `tmp/blind3/git-sync/`.

## Summary

1. Built `git-sync` 1.0.0 as MODULE-MAP defines it (bundled, isolated, W4, depends `history`): manifest, 4 packages (776 lines), 5 actions, 2 config validators, i18n, README, CHANGELOG, SECURITY, one extra doc, 4 test files.
2. The manifest validates (`tmp/blind-validate.pl`: PASS); `perl -c` clean on all five packages; 86 unit tests pass; 75 harness checks pass against real git on throwaway repositories (no network).
3. The kit tests (`t/20-actions.t`, `t/30-security.t`) and the generated `t/00-conformance.t` are written to the spec but could not run: the kit is not built (they skip, as the spec requires of non-conformance files).
4. The map row for `git-sync` cannot be built as written. Its capability list has no way to reach the site content, and `history`'s repository is another module's storage (D-6). I added `content.read`, `content.write` (elevated, needs a policy entry the map does not list), and `identity.read`, and gave the module its own mirror repository.
5. Five entries are blocking (G-01 to G-05): the map row cannot be built as written, and for a module that runs a program with credentials and network the `git` exec profile is unspecified, `exec->run` has no way to pass a credential, `isolation.egress: direct` cannot be declared without a Perl `io_deps` entry, and the spec does not say who runs the exec child given that the worker has no view of the site tree.
6. 34 entries in the guesses log: 5 blocking, 16 material, 13 minor.
7. Authorability rating: **5 / 10** for this module (about 7 for an in-process module of the same size). Reasons in section 6.

## 1. What I built

Files (all under `tmp/blind3/git-sync/`):

| File | Content |
|---|---|
| `module.json` | id `git-sync`, class `bundled`, `legacy_key` `extensions/git-sync.pl`, `depends` history, `deps.bins` git (profile `git`), `io_deps` `Git`, `isolation` direct/direct/2, 8 capabilities (2 elevated), 3 config keys, 1 secret, 1 import from `git-sync.conf`, egress from `git_sync_remote_url` port 443, 2 storage areas, 5 actions, 4 refusal kinds, `api.action` budget 20 ms, `files_sha256` |
| `lib/.../GitSync.pm` | entry, `$VERSION` |
| `lib/.../GitSync/Rules.pm` (181) | pure: remote and branch validation, failure classification, path classes, `git` output parsers, credential line |
| `lib/.../GitSync/Git.pm` (105) | the only `exec` use: `run`, `net` (credential file written then removed), `ensure` (repository settings) |
| `lib/.../GitSync/Sync.pm` (376) | `snapshot` (content to mirror), `do_test`, `do_push`, `do_pull`, `apply_changes` |
| `lib/.../GitSync/Handlers.pm` (114) | 5 actions, 2 validators, result shaping, confined-caller refusal, lock |
| `i18n/en.json` | 33 keys |
| `README.md`, `CHANGELOG.md`, `SECURITY.md`, `docs/exec-profile.md` | operator steps, generated interface table, breaking changes, 10-row threats table, what the module needs from the `git` profile |
| `t/00-conformance.t` | the GT-1 text, byte for byte |
| `t/10-rules.t` | 86 unit tests of the pure package |
| `t/20-actions.t`, `t/30-security.t` | kit tests: configuration, gate, schema, off-means-off, hostile strings, canary, real-isolation cases |

Author's tools (outside the module, because the spec's tools are unbuilt):
`tmp/blind3/digest.pl` (PV-1), `gen-interface.pl` (DOC-1), `lint-lite.pl` (regex
approximation of the 17.1 source scan), `check-all.sh`, and the standalone harness
`tmp/blind3/harness/` (`FakeCtx.pm`, `run.t`: a fake `$ctx` whose `exec` runs real
git with the remote rewritten to a local bare repository).

### Design in one paragraph

The module keeps its own repository (branch `mirror`) in the `repo` area. Before
a push or pull it copies the site content into it (through the content service,
skipping `lazysite/`, `lazysite-assets/`, `*.html`, names the storage service
cannot hold, empty files) and commits. Push fetches, refuses if behind, pushes
`HEAD:refs/heads/<branch>`, never forces. Pull fetches, then: fast-forward,
merge with a choice (`keep_mine` / `take_theirs`, `-X ours|theirs`), or, for
histories with no common ancestor (a remote filled by the old extension or
another site), an `--allow-unrelated-histories` union that never deletes. A tag
`lazysite-pre-pull-<epoch>` marks the mirror before anything is applied; changed
files are then written through `content->write` / `delete` (the one save path),
and the mirror is reset if any write fails. The token is never on a command line
or in an environment: it is written for one git call to a `git credential-store`
file in the `cred` area and removed after it (also after a timeout). The token
file is named by `credential.helper` as a relative path (`../cred/cred.store`).

### Checks run

| Check | Result |
|---|---|
| `perl tmp/blind-validate.pl .../module.json` | PASS |
| `perl -c` on 5 packages | OK |
| `lint-lite.pl` (regex scan of 17 F-rules) | 2 false positives: the exec result field is named `exit` (F-05 `exit` token); no other finding |
| `prove t/10-rules.t` | 86 tests PASS |
| `prove t/20-actions.t t/30-security.t` | skipped, kit absent |
| `harness/run.t` (real git, fake `$ctx`) | 75 checks PASS |
| `digest.pl` | `files_sha256` written over 14 files |
| Registry-builder cross-field rules R-1 to R-29 | checked by hand against the manifest (no builder exists); I found no violation, except where noted in the log (G-03, G-26) |
| Lint optree pass, conformance C-01 to C-35, bench | not run: tools not built |

What the harness proved: push of 3 pages only (engine tree, dot files, `.html`,
spaced and empty names stay home); second push up to date; empty site pulls
everything; UTF-8 intact; fast-forward both ways; both-changed names the page and
touches nothing without a choice; keep mine and take theirs; deletes travel; a
hostile remote commit (engine config, dot files, `.html`, a symlink) writes
nothing outside the content and no symlink reaches site or mirror; an apply
failure rolls the mirror back and the next push loses nothing; binary files stop
a pull and are named; a slow remote is reported and the credential file is
removed; a concurrent sync is refused; the token is absent from every argv, log
and the repository config.

## 2. Guesses log

Severity: **B** blocking (could not be built as specified; I invented a mechanism),
**M** material (a guess that changes behaviour or that another author would
likely make differently), **m** minor.

| Id | Spec location | Unclear point | Choice | Suggested fix | Sev |
|---|---|---|---|---|---|
| G-01 | MODULE-MAP row `git-sync`; MODULE-SPEC D-6, 5.8.2, 9.5 | The row gives `process.exec`, `secrets.own`, `egress.operator`, `storage.own`, `action.serve`, `jobs.run`, and depends on `history`. With those, the module has no access to the site content, and `history`'s `git`-kind area is another module's storage (D-6); the worker has no view of the site tree; `exec` runs in the module's own area | Own mirror repository in an own area, content copied in and out through `content->read/write`; added `content.read`, `content.write` (elevated), `identity.read`. The `depends: history` has no technical use left; I kept it because the row says so | Rewrite the row from what the feature needs: content read/write, and decide whether `history` offers a service (a shared repository, or a `bundle` export) or git-sync is independent. Add `content.write` to the elevated list in MAP section 7 | B |
| G-02 | 9.5, schema `deps.bins[].profile`, `exec->run` (8.6) | The `git` exec profile's content is not given: allowed subcommands and argument shapes, how repository identity and settings are set when `-c` is refused, whether `--author=`, `-X`, `--allow-unrelated-histories`, `-z`, `--no-renames` are allowed, the fixed cwd, the environment | Wrote `docs/exec-profile.md` listing the 20 subcommand shapes used, and used `git config --local` instead of `-c` | Publish the git profile (it is core policy, `exec-profiles.json`) in the spec, as the schema for the manifest is published | B |
| G-03 | 8.6 `exec->run($bin, \@args, stdin =>, timeout_s =>)`, 9.5 | No way to pass a credential: no environment parameter, the profile builds the environment, `GIT_ASKPASS` and `-c credential.helper` are out. The old code passed the token in the environment through a transient helper | Token written with `storage('cred')->write_text` to a `git credential-store` line, named by the repository setting `credential.helper=store --file=../cred/cred.store` (relative to the exec cwd), removed after each call. Assumes git resolves the relative path against the cwd, that the two areas are siblings, and that core does not forbid `credential.*` | Give `exec->run` a declared credential channel (a `secret =>` option that core exposes to the child as a file or a descriptor, never on argv) and say so in 9.5. Credentials for programs is a general need (pandoc has none; git, rsync, psql do) | B |
| G-04 | 10.3 T-2, 5.8.4, 9.5 | Who runs the exec child in the isolated tier: the call child (which has no site tree and no write rule, so cannot use a cwd "inside the module's own area") or core on the worker's behalf (CX-6 says every service is a `svc` call)? "the worker's OS egress limit applies to the child" implies the worker | Assumed core runs the program in the area directory as a `svc`, with the worker's egress policy applied | State it in 9.5 and CORE 5.8.4: where the child runs, as which uid, with which mount view | B |
| G-05 | R-17, schema `isolation.direct_reason`, `io_deps` | `egress: "direct"` needs `direct_reason` (enum: two library reasons) and at least one `io_deps` entry, and `io_deps` is for Perl libraries. A program with network has no valid declaration: `brokered` gives it no network, `none` is refused (`egress.*` held) | `egress: direct`, `direct_reason: library_opens_own_socket`, `io_deps: [{module: "Git", ...}]` naming the program as a pseudo-library | Add `program_opens_own_socket` to the enum and let a `deps.bins` entry with a network profile count in place of an `io_deps` entry | B |
| G-06 | schema `isolation.dns`, 10.3 T-2 | `dns: brokered` means the worker has no resolver, but the git child must resolve the remote's name. I first wrote `brokered`, then found the contradiction; the spec calls `dns: direct` "only with an io_deps library that resolves names itself" | `dns: direct`, stated as a residual in SECURITY.md | Say in 9.5 that a program with a network profile resolves through the profile's resolver (or that core pre-resolves and passes `--resolve`-style options) | M |
| G-07 | MODULE-MAP row, U-2, 5.11 | Row lists `scheduler.job` and `jobs.run`; U-2 says "may go". The code (`git-sync.pl:5-14`) is on demand only (two actions and a probe) | Dropped the job and `jobs.run`; documented in the CHANGELOG | Resolve U-2 in the map (evidence is in the old header comment) | M |
| G-08 | 6.2, 7.2, 9.3 EG-3 | Deadline of an action that does network: cold class "the route's `timeout_s` (default 30 s)"; actions have no `timeout_s`; the egress caps (10 s sum) are for `$ctx->http`, not `exec`. The old code allowed 120 s | `timeout_s` 25 for network git calls and 20 for local ones; exec timeout assumed to die `egress_timeout` (no exec error kind exists in CX-4) | Add `timeout_s` to actions, an exec error kind, and say whether exec waits count against EG-3 | M |
| G-09 | 8.4 `content->read/write/list`, 5.10 | Path form (`/a/b.md` or `a/b.md`; root of `list`), return type of `read` (characters or octets), `write($path, $text)` for binary files, whether reads/writes in an action run as the caller or as core | Leading-slash paths, `list('/')`; octets out of `read` (encoded if flagged), characters into `write` for valid UTF-8, binary refused and named | State the content API's data types (text only? then say binary files are not module-writable) and the identity it runs under in actions | M |
| G-10 | 8.4 content service ACL | Reads and writes "under the caller's ACL". A user with `manage_config` and path ACLs would snapshot a partial tree and a push would delete the rest on the remote | `instance_wide: true` and an explicit `identity->confined` refusal; residual (path ACLs for a non-confined caller) documented | Offer a service identity for module actions that need the whole tree (with an elevated capability), or make `instance_wide` imply a full-tree read | M |
| G-11 | 8.4 storage `$rel` rules | `[A-Za-z0-9_.-]+` segments, no leading dot, empty file refused: content files named `.htaccess`, with a space, or empty cannot be mirrored; `list` does not tell files from directories | Skip and count them (`skipped`); use `git ls-files -z` for the tree | State the limit for modules that mirror content, or add a bulk tree copy service (`content->export($area)`) | M |
| G-12 | 8.4 `content->write` | Does the content service route a write into a protected folder to the private store (the old SM881 relocation, `git-sync.pl:440-550`)? The old extension did it itself | Assumed yes; stated in SECURITY.md "Controls the module cannot enforce"; no test possible | Say so in CORE 5.10 and add a conformance check | M |
| G-13 | `git-sync.pl:414-429` (Backups `prerestore`), MODULE-MAP | The safety snapshot used the Backups machinery. A module has no service for it (`backups` provides none; `fs.backup` is elevated and belongs to `backups`) | A tag on the mirror's head, plus the history module recording every written page | `backups` should `provides_service` `snapshot` (callers `git-sync`, `history`) | M |
| G-14 | 7.5 CF-6, schema `config.actions` | A button carries no parameter, so the old "Keep mine / Take theirs" choice cannot be offered from the generic form | Two extra actions `git-sync-pull-keep-mine` and `git-sync-pull-take-theirs` as buttons, besides `git-sync-pull` with a `choice` param | Add `choices` (or `params`) to `config.actions` | M |
| G-15 | 7.2 AC-1, `legacy_name`, 7.1 RT-6 | Today the extension actions run through one generic action `extension-action` (`script`, `action_id`, `params`; `Actions.pm:845`). How legacy callers reach `git-sync-push` is not defined: `legacy_action` exists on routes only, `legacy_name` on params only | Did nothing; noted in CHANGELOG as an API rename | Define a legacy mapping for `extension-action` (module id + action id to the new name) | M |
| G-16 | MIGRATION 12.4, `imports` | The import can map `remote_url`, `branch`, `auth_token`, but cannot refuse or convert the ssh shapes the old validator allowed (`git@host:path`, `ssh://`); value maps match whole values | Imported as is; the config validator is not run on imports (not stated), so a legacy ssh address is stored and refused at run time with a clear message | Say whether `validate` runs on import; allow a pattern map | M |
| G-17 | 9.5, 10.3 | SSH keys: no way to hand a private key to the git child (no env, `core.sshCommand` refused, no key facility). The old code relied on the site user's own keys | Accepted `https` remotes only (BREAKING, in CHANGELOG and README) | Same fix as G-03, with a file-typed secret | M |
| G-18 | `git-sync.pl` first-run behaviour; MODULE-MAP | The old extension pushed the history repository, so remote and local share a root. A module with its own repository does not; an existing remote then has an unrelated history | Added an unrelated-histories union merge (no deletions; collisions named, choice asked) and, for an empty mirror, a plain adoption; both beyond the spec | Decide in the map whether `history` exposes its repository; if not, record the history break as an owner decision | M |
| G-19 | 8.6, 9.5, kit 14.1 | No exec fake in the kit (`fake_http`, `fake_net`, `stub_io_dep` only) and C-17 forbids the network: remote paths of this module cannot be tested black-box | Wrote my own `FakeCtx` harness outside the module (the spec says never to) and kept the kit tests to what happens before git starts | Add `fake_exec(%profiles)` to the kit (a recorder with scripted results, plus an option to run a local program in a sandbox) | M |
| G-20 | 14.1 kit signatures | Return types not given: `hostile_strings($ctx)` list or arrayref (the example uses a list); `set_conf` return on refusal (hash with `kind`?); `module_calls` key form (`"<point>:<handler>"` with the short handler name per the example, full name per the spec text?); `log_lines` list or arrayref | Guessed from the second example after the draft; the first draft had the opposite guesses for two of the four | Give signatures with return types, as for core calls | m |
| G-21 | 3.1, `gate` vs `cookie_cap` (AC-1) | Whether `cookie_cap` is needed besides `gate` for session callers. Both worked examples set both | Set both to `manage_config` (today's `extension-action` row) | Say in AC-1 that `cookie_cap` defaults to `gate` | m |
| G-22 | 7.4, CORE 5.5 | No list of core user capabilities; R-7 needs the name to exist. `manage_config` comes from today's `Actions.pm:845` | `manage_config` | Add the list (generated) to the spec or the kit's `describe-capabilities` | m |
| G-23 | AC-6, 7.2 `mutates` | Is a connection test that writes a transient credential file `mutates: true`? An exec call is not in AC-6's observed list | `mutates: true` for all five actions | List exec in AC-6's observed effects | m |
| G-24 | 12.1, schema `storage[].kind: "git"` | What kind `git` means is nowhere defined (backup handling, whether the storage service treats `.git`), nor whether `rebuildable` can apply to a repository | `kind: git`, `backup: none`, `rebuildable: true` for the mirror (rebuildable from site and remote) | Define `git` areas (who runs git in them; backup rules) | m |
| G-25 | 10.5 PV-1 | The digest: canonical JSON definition, whether a newline follows it, whether the hash is over one concatenated stream, the treatment of the `t/` tree in the source digest | `JSON::PP->canonical` without newline; sha256 of the concatenation of canonical JSON and the `<sha> <path>\n` lines for all other files including `t/`; written by my own script | Give a reference implementation or test vectors (the contact-relay example's digest is one) | m |
| G-26 | MODULE-MAP section 7 vs section 2 | The map's elevated column for `git-sync` is `process.exec` only; the module needs `content.write` too, so policy entry and a ruling are missing | Declared `content.write`; flagged in SECURITY.md | Fix the map (see G-01) | M |
| G-27 | DOC-1, DOC-4 | The "interface table" generated between markers: columns and layout not defined | Wrote `gen-interface.pl`: actions, config keys, storage, secrets, capabilities, refusal kinds | Specify the table or ship the generator in the kit | m |
| G-28 | 11.2 P-5, schema `budget.hooks` | No way to measure a budget without the bench; exec child CPU: counted in "own work" or not? Config `validate` handlers have no point and no ceiling | `api.action` 20 000 us, `compile_cpu_ms` 20, `rss_kb` 3072: author's estimates, unmeasured; the spec's own ceilings are 50 000, 30, 4096 | Say that exec children are excluded from the CPU budget (they have `timeout_s`) and give validators a ceiling | M |
| G-29 | 17 F-05, F-07, F-23 | Several lint boundary cases: a hash key named `exit` (the exec result field is `exit`) may trip the source scan; `die $err` rethrow shape; whether `utf8::is_utf8`, `sprintf`, `Scalar::Util::blessed` are allowed (list says `utf8`, `Scalar::Util` by package: yes); `->kind` on a lexical is allowed (17.1) | Kept `$r->{exit}` once, otherwise `status`; no string `die`; rethrows only of `$@` | Say the source scan ignores hash keys and quoted words | m |
| G-30 | 13 I-1, I-2 | No plural form in `$ctx->t` (`%{name}` only) | "change(s)" and two separate keys avoided | Add a plural convention | m |
| G-31 | 13 C-18 | Message keys built at run time (`'git-sync.msg.' . $code`): covered by the kit trace only if every code is exercised; the lint cannot check | One key per code in `en.json`; the harness's `t` returns the key for a missing one, and no key was returned in any scenario | Allow a declared key family in `i18n` (`prefixes`) | m |
| G-32 | 6.3 `scheduler.job` vs `api.action` | Operations that may take 25 s on a request: spec's advice is "longer work MUST enqueue a job" (6.2 background) but a site without the daemon runs no jobs (CORE 5.11) | Kept synchronous actions (as today) | State the rule for actions that wait on a remote | m |
| G-33 | 4.1 install, 12.4 | The import runs "in the pre stage of the upgrade that first installs"; whether a re-run of `git-sync.conf` import after an operator edits it is possible; `after: keep` leaves the token on disk in the old file (0660) until phase 9 | `after: keep` (default) | Offer `after: rename` earlier for secrets | m |
| G-34 | AUTHORING-GUIDE 3, `lazysite module new` | The generator, validate, lint, conform, bench, digest, review tools are specified, not built; I wrote my own stand-ins and a hand-made skeleton | Hand-made | Phase 1 of MIGRATION builds them; until then give a skeleton in the repo | m |

Count: B 5 (G-01 to G-05), M 16, m 13; total 34.

### Contradictions found (not only gaps)

- MODULE-MAP row `git-sync` (no content capability, depends `history`) against MODULE-SPEC D-6 and 9.5: the module cannot reach what it is to sync (G-01).
- `isolation.dns: brokered` default against a program that resolves names itself; `egress: direct` needs a Perl library entry (G-05, G-06).
- CX-6 says every service of an isolated module is a core `svc`; 9.5 says the program runs with "the worker's OS egress limit applying to the child" (G-04).
- AUTHORING-GUIDE 1.3 tells the author to stop and file a point when the catalogue has a gap; here the gaps are in capabilities, exec profile and kit, not in the point catalogue, and the guide has no step for them.

## 3. Missing pieces (catalogue, context API, capabilities, kit)

| Needed | Where it is missing |
|---|---|
| A credential channel for programs (secret as file or descriptor, never argv or env visible to `ps`) | `exec->run` (8.6) |
| The `git` exec profile text | 9.5, `exec-profiles.json` |
| `program_opens_own_socket` direct reason; a network profile in place of an `io_deps` entry | schema `isolation`, R-17 |
| An exec error kind and a place for exec timeouts in the egress budget | CX-4, EG-3 |
| Content service: a bulk export/import of a tree, binary file support, a statement of the identity it runs as in actions | 8.4, 5.10 |
| A backup/snapshot service of `backups` | MODULE-MAP, `provides_service` |
| `config.actions` parameters or choices | schema `config` |
| Legacy mapping for `extension-action` | 7.2, MIGRATION |
| `fake_exec` in the kit | 14.1 |
| `timeout_s` on actions | schema `action` |
| A file-typed secret (SSH key) | `secrets` |
| Skeleton generator, digest tool, README generator, lint, bench | unbuilt tools (phase 1) |

## 4. Comparison with `WORKED-EXAMPLE.md` and `examples/` (read after the draft)

What matched without help: namespace and naming rules (`git-sync-*`, `git_sync_*`,
`git-sync/` paths), manifest shape and the whole of the schema's required set,
the pure-package-plus-thin-handlers structure, `$ctx->decline` and
`$ctx->refuse(invalid => ..., field => ...)` in validators, secrets and password
keys (`secret` field), the isolated-tier checklist, `files_sha256` per PV-1,
the generated conformance file, `t/10` pure unit test with only Test::More.

Where the examples showed what I had guessed wrong or could not know:

- `hostile_strings('param')` is used as a list in `contact-relay/t/30-security.t`; my first draft treated it as an array reference. `module_calls` keys are `"request.route:send"` (short handler name); my first draft used the full package name. `secrets => { '<id>/<name>' => ... }` and `conf =>` belong in `test_site(...)`; my draft set them afterwards. I corrected all four after reading.
- Both examples set `cookie_cap` beside `gate`; I had left it out (G-21). Corrected.
- `contact-relay` is the only isolated example and it has `brokered` egress only. Neither example shows a program, `deps.bins`, `io_deps`, `direct` egress, an exec profile, a storage area written by a program, a job, `imports`, `legacy_key`, `depends` or a `config.actions` button. The module I was asked to write uses all of them, so the worked examples did not help with the hardest parts (G-02 to G-06).
- `contact-relay/SECURITY.md` is shorter than mine and has no "Controls the module cannot enforce" section; the spec does not ask for one, I added it because G-12 and G-02 need a home.
- The example summary says "Illustrative module for the second worked example" inside the production `summary` field; mine is a production summary. Neither is wrong under the schema.
- The examples' tests run through both adapters (`for my $mode (qw(cgi pool))`); mine do too for the kit file.

## 5. Where I stopped to ask versus guessed

AUTHORING-GUIDE 1.2 says "stop to ask if you think one [map value] is wrong". I
could not ask, so I recorded the deviations (G-01, G-07, G-26) and built to the
nearest working design. A real author without a human would have been stuck at
G-01; a second blind author would pick a different design there (the likeliest
alternative is a service on `history`, which needs a manifest I did not have).

## 6. Authorability rating: 5 / 10

For this module. Reasons:

For (what the spec does well):

- The schema plus a validator I could run gave fast, exact feedback; every manifest mistake was caught by the schema or the cross-field list (3.3) that I could check by hand. Two schema errors only, both trivial.
- The procedure in AUTHORING-GUIDE and the sections-by-point table sent me to the right places; the forbidden-pattern table (17) was specific enough to write lint-clean code first time and to build a regex lint of my own.
- The context API table (8) was precise enough to write all the handler code without reading core code; the isolated-tier rule that every `$ctx` call is a core call kept the design honest (no direct file access crept in).
- The security model (tiers, capabilities, namespaced tokens) made the threats table nearly mechanical to write.

Against:

- The hardest parts of this feature (a program, credentials, a network, a repository outside the module's own storage) sit exactly where the spec is thinnest: the exec profile, credentials for programs, and the isolation declaration for programs are each missing or contradictory (G-01 to G-06). Four of the five blocking entries (G-02 to G-05) are in that area.
- The map is trusted by the guide ("use them") but its row for this module cannot be built (G-01, G-26). The guide's escape ("stop and ask") has no channel for an agent working alone.
- The two worked examples cover no program, no direct egress, no import, no job, no dependency: an author of `git-sync` gets no model for most of the manifest's extra blocks.
- The kit cannot test a module that runs a program (no exec fake, no network, C-17). A third of the module's behaviour (the remote paths) was verified only by a fake `$ctx` of my own, which the spec says an author must never write.
- Most tools the guide's procedure names (`module new`, `lint`, `conform`, `bench`, `digest`, `review`) do not exist yet, so budgets, lint, conformance and the digest are unverified; I could check shape, not conformance.
- A feature move of this size also needed behaviour decisions the spec does not own (mirror versus shared history, adoption of an old remote, dropping ssh, binary files). I made them and listed them (G-16 to G-18, G-09, G-11, G-17); a spec cannot remove all of these, but the map could say which are intended.

For comparison, an in-process module with the same amount of logic and none of the program/credential/network needs (for example `link-audit`) would have been about 7 / 10: the same strengths, none of the blocking gaps, and the unbuilt tools as the main residual.

## 7. Recommended spec changes, in order of effect

1. Rewrite the `git-sync` row of MODULE-MAP (and `history`'s, if a service is wanted) so the module can reach what it syncs (G-01, G-26, G-07).
2. Publish the exec profile format and the `git` profile, and add a credential channel to `exec->run` (G-02, G-03, G-17).
3. Resolve how a program declares its network need: a direct reason and a `deps.bins` network profile in place of a Perl `io_deps` entry, and the DNS rule (G-05, G-06) and say where the exec child runs (G-04).
4. Add `fake_exec` to the kit and give the kit's return types (G-19, G-20).
5. Add a third worked example that is a program module (`pandoc` is the smallest map row with `process.exec`; `git-sync` itself is the hardest).
6. Define the content API's types and identity (G-09, G-10, G-11, G-12), and `config.actions` choices (G-14).

## 8. Files

- Module: `tmp/blind3/git-sync/`
- Harness and author's tools: `tmp/blind3/harness/`, `tmp/blind3/{digest,gen-interface,lint-lite}.pl`, `tmp/blind3/check-all.sh`
- This report: `review/09-blind-author-git-sync.md`

Not run, and why: `lazysite module lint|conform|bench|review` and the kit (not built);
a real isolated worker (needs the gate host); anything against a real network or a
real repository (instruction). Throwaway repositories lived under
`tmp/blind3/harness-run/` and `harness-run-dbg/`.
