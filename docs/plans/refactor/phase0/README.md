# Phase 0: the test classification and the parity corpus (items 3 and 4), and the report files

Files for the measurements, the spikes and the report (items 1, 2, 5 and 6):

| Path | What it is |
|---|---|
| `MEASUREMENTS.md` | Item 2: every measurement item with its figure or its status, set against its ceiling; which run each figure is from |
| `bench/results-c4.tsv` | The rows `MEASUREMENTS.md` uses, from the bench's raw results file (host facts once, in the header) |
| `bench/results-main-1d513962e-run1.tsv`, `-run2.tsv` | The two full re-runs of 23 December 2026 on the engine after SM1622, as the bench wrote them (`MEASUREMENTS.md` section 17) |
| `SPIKE-ISOLATION.md` | Item 5: the isolation spike's cases, the crossing against the 6 ms ceiling, socket activation, `cpu.stat`, the deadline kill, and what it confirms or corrects in CORE 5.8.3 |
| `isolation-spike/` | The spike's evidence (logs and result rows), copied from the lab runs |
| `HESTIA-U14.md`, `hestia-u14/` | MODULE-MAP U-14: the isolation spike on a host with Hestia 1.10.11 (23 December 2026), with its result rows and logs |
| `VHOST-STATIC.md` | A static read of the shipped vhost templates for the CORE 5.15 check (input to the check) |
| `VHOST-CHECK.md`, `vhost-check/` | The CORE 5.15 check run against the nine Apache, nginx and container templates on a lab VM (23 December 2026), with its result rows and rendered configurations |
| `SPIKE-LINT.md` | Item 6: the optree walk of MODULE-SPEC 17.1 over today's extensions, with counts, false positives and the changes to 17.1 they point to |
| `lint-spike.pl`, `lint-spike-judge.pl`, `lint-spike-hits.tsv` | The walk, the judgement rules and every hit with its verdict |
| `../PHASE-0-REPORT.md` | The phase 0 Exit criteria one by one, what was not run, the revisions to the spec and the phase 1 decisions |

The rest of this file covers items 3 and 4.

`spec/MIGRATION.md` phase 0: "3. Test classification (2 above): every test file
tagged journey, smoke, black-box, white-box or lint class. 4. A corpus for the
parity runner from the integration tests' requests." D18: "Test-estate
classification in phase 0; white-box tests rewritten or replaced as code
moves."

## Item 3: the classification

Files: `test-classification.tsv` (the result), `test-classification-judged.tsv`
(hand-judged rows laid over the mechanical result), `classify-tests.pl`
(regenerates the result: `perl docs/plans/refactor/phase0/classify-tests.pl`).

Columns: `path`, `class`, `basis` (`mechanical` or `judged`), `reason` (with the
signals found in brackets). Scope: every `*.t` under `t/` except `t/vendor/`
(the pinned OOM snapshot). `t/lib` helpers are not test files.

Class definitions, from the plan:

- journey: `MIGRATION.md` section 2, "Journey tests (`t/journey/`)"; 05, "whole-cycle flows through the CGIs".
- smoke: `MIGRATION.md` section 2, "Smoke tests"; 05, "every starter page renders; every shipped program answers when run as deployed" (`t/smoke/`).
- black-box: 05 section 5, "Anything that sets `DOCUMENT_ROOT`, CGI environment variables and stdin, runs `lazysite-processor.pl`, `lazysite-auth.pl`, `lazysite-manager-api.pl`, `lazysite-mcp.pl`, `lazysite-dav.pl`, `lazysite-oauth.pl`, `lazysite-data.pl` as a child and reads the response, plus `tools/lazysite-users.pl --api`. These need only the CGI contract and the on-disk layout." Extended here to the other CLI and HTTP surfaces driven as a child or socket.
- white-box: `MIGRATION.md` section 2, "files `use` `Lazysite::*` directly"; 05, "`use` or `require` `Lazysite::*` directly", plus the assessment's internals-tied doubles, and (the task's rule) files that `require`/`do` internal subs or read source text.
- lint: `t/lint/` ("static checks over source, docs, templates, parity of tables").

Order of the rules in the script: directory (`t/journey`, `t/smoke`, `t/lint`)
first; then white-box when any of: uses/requires/`use_ok` `Lazysite::*`; loads
engine source in process (`load_processor`, `do` of a program or extension,
`LAZYSITE_*LOAD_ONLY`, an internals-tied double from `t/lib`); calls an
underscore-private sub or patches a `Lazysite::` symbol; reads engine source
text (a code path slurped or opened for read); then black-box when the file
spawns a child or uses an HTTP harness (directly or through a `t/lib` rig);
anything left needs a judged row. A file that spawns a CGI and also reads
source text is white-box: it pins the source layout.

The script is a heuristic over file text, so each trait is an upper bound
(05 says the same of its own counts). The judged file holds the rows it could
not place.

## Item 4: the parity corpus

The plan does not define the parity runner's corpus format (MIGRATION.md
section 2 says only "one recorded request corpus"), so this defines a minimal
one: JSON lines, one request per line, in `parity-corpus.jsonl`.

Fields: `id`, `file` and `fixture` (the test file whose setup the request
needs; sites are built at run time by the test, so a line is a request shape
and not a self-contained replay), `line`, `shape` (`run_processor`,
`run_dav`, `run_script`, `env_child`, `manager_call`), `program` (the CGI),
`method`, `path`, `query`, `headers` (HTTP_* and CONTENT_* as header names;
`manager_call` carries the user as `X-Remote-User`), `env` (other CGI
variables), `body`, `expect` (`status` when a literal status is asserted near
the call, else null; `assertions`, the first lines of the test's own
assertions that follow the call), `dynamic` (true when any value needs the
test's variables, stored as `{"expr": "<perl text>"}`).

`extract-parity-corpus.pl` regenerates it and `parity-corpus-gaps.tsv` (files
with no extracted request, with the reason). Extraction is static, per call
site: a request made inside a loop or a helper sub is one line, not one per
run. Scope: `t/integration`, `t/journey`, `t/smoke`.
