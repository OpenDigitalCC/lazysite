# Phase 0, items 3 and 4: test classification and the parity corpus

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
