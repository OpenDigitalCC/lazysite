---
id: SM1615
title: "SM1615: the account import applies in one run that is marked only at its end, and its Apply button sits below the rows"
subtitle: "On an import of 682 accounts the page reported a parse error while the apply may still have been running. The mark, the result and most audit rows are written after the last account, so a cut-off run leaves no mark and a second Apply can start beside the first."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - the apply makes at most 25 rows or 10 s a request and answers partial with done, total and run; the first request marks the import started (starter, time, run id, next row) before any account; a second apply without the run id is refused naming the starter; a stale mark shows Continue; audit rows are written as accounts are made. t/unit/manager/1615."
raised: 2026-12-20
raised-by: "the sites agent, sites.lazysite.io on 0.17.2, 20 December 2026"
area: manager
---

# What happens

Seen on a multi-domain instance running 0.17.2, importing 682 accounts. The current code is read on main (0.17.20 and later); the apply is unchanged in the parts below.

1. The operator pressed Apply on `/manager/accounts-import`; the page reported a parse error (the web server in front answers 504 as an HTML page after about 30 s, see SM1616). Whether the run went on behind the error is not known.
2. `Lazysite::Manager::AccountImport::apply` creates the accounts one at a time in a single request (`lib/Lazysite/Manager/AccountImport.pm:413`-`:444`, one `account-approve` call per row, and one claim mail per row when the box is ticked). The import file is marked applied only after the loop (`:459`-`:469`: `$d->{applied_at} = time`, then the write), and the per-account audit rows are returned in `_audit_rows` (`:487`-`:501`) for the dispatcher to write after the reply. So a run cut off part way leaves the accounts made so far with no audit row, the import still showing as not applied, and a second Apply free to start while the first may still be running. The refusal of a second apply (`:398`-`:400`) reads `applied_at`, which is not yet set.
3. On the page, the "Mail each new account its claim link" box and the "Apply this import" button follow the reviewed rows (`starter/manager/accounts-import.md:27`-`:31`; the counts are in `#plan-summary` above the rows). With 682 rows the two controls that matter are a long scroll from the counts.

# What is asked

1. Put the mail choice and the Apply button beside the counts (create, update, skip, invalid), above the rows.
2. Run a large apply so that no single request has to outlast the front end's time limit: as a job, or in batches the page drives, with progress shown.
3. Mark the import as started when the apply begins, and refuse a second apply while one is running (the refusal names who started it and when; a started mark that is old is shown, so an operator can tell a stopped run from a running one).
4. Write each account's audit row as the account is made, not after the last.
5. Tests: a second apply refused while the first holds the started mark; a run stopped after a few accounts leaves an audit row for each account made and an import that reads as partly applied; Apply and the mail box above the rows.

The wording of the page when an answer is not JSON is SM1616.

# Order

Medium. Nothing here changes who may apply or what an apply creates. A migration of several hundred accounts meets it on the first apply.

# Built

The apply runs in batches of at most 25 rows or 10 seconds, marked as started in the import's own file, with the audit row written as each account is made. An account made just before a cut is counted on resume; a fresh claim link is issued only when it has not been claimed since. A cut between the claim mail and the save that clears the in-flight mark sends one more mail on resume; that duplicate is accepted.

A cut between an account's audit row and the save that records it as made can write that account's audit row twice; that is accepted. Each account made costs about three full rewrites of the import file (in flight, made and audited, then cleared with the index advance); a later filing can take that.
