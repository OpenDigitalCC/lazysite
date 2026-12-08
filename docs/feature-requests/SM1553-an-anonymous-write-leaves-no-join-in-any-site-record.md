---
id: SM1553
title: "SM1553: an anonymous write leaves no join in any site record"
subtitle: "On 0.17.13 ascenta's public feedback send could be joined, from the site's own files, to the visitor id, the address and the signed-in account. SM1395's anonymous binding covers part of this; the access log and the timing join are outside it."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-08
raised-by: "project-ascenta's inbox note of 8 December 2026 (their AS-291 and AS-672); filed at the release manager's word, 8 December 2026 (chat)"
area: odoo
status-note: "Filed from ascenta's finding on 0.17.13. First step: reproduce on a test site with anonymous: 1 set, to tell a gap in SM1395 from a binding that does not declare it. The access log's account beside the address is outside SM1395 either way."
---

# What was found

project-ascenta's feedback page carries a public, immediate write binding (`ascfeedback-send`). The site's rule is that no record may link a submission to a person or an address. A signed-in person uses the same page. On 0.17.13 they sent one submission from a browser signed in through the Odoo site sign-in. The site's files then held:

```datatable
columns: File under lazysite/ | Holds
widths: X | X
---
odoo/runs/<stamp>-<operation>/plan.json, run.json | the submitted text, the second, visitor:<id> as actor
odoo/plans/<id>/plan.json, meta.json | the submitted text; owner visitor:<id>; the run id
odoo/calls.jsonl | for the send: at, visitor, ip, idem
odoo/recent.jsonl | at, binding, who: visitor:<id>
logs/audit.log | the send, with the address
logs/access-<date>.jsonl | 11 s before the send: the page request with u (the account name) and h (the address)
```

So the text leads to the second and the visitor id, the visitor id to the address, and the address to the account name, from files alone. On that site, runs and plans were kept 6 days, and call records and access logs 50 days. After the run is pruned, the Odoo row's creation second, the call record and the access log still join the second to the address and the account.

# How this relates to SM1395

SM1395 (shipped in 0.16.8) added `anonymous: 1` for a public binding:

- no `visitor` and no `ip` on the call line or the audit row;
- a spent plan's values set to null in the plan folder and the daemon's run folder;
- the visitor hash turned to plain `visitor` in a spent plan's records.

Most of the table above is what SM1395 removes when the binding sets `anonymous: 1`. ascenta's note does not say whether their binding sets it. Either their binding does not declare it, or SM1395 no longer holds on 0.17.13, for example for the daemon's run folder under `odoo/runs/`. Two parts are outside SM1395 either way:

- **The access log:** the signed-in page request records the account name (`u`) beside the address (`h`).
- **The timing join:** `recent.jsonl` and the access log keep the second, and so does the Odoo row's creation time, so the second alone joins them.

# What is asked

1. **Reproduce first.** Run a test site on the current release with a public, immediate write binding that sets `anonymous: 1`. Send from a signed-in browser through the daemon, then list every site file that holds the text, the visitor id, the address or the account. Each one still there is a fault in SM1395's coverage, fixed and pinned by a test.
2. **A refusal or a warning when the declaration is missing.** A public write binding whose operation is declared as collecting no person should not run without `anonymous: 1`. Decide which, and say it on the Handlers page.
3. **The access log on a page carrying an anonymous binding.** A page that carries an anonymous binding can be served to a signed-in person without the account name being written beside the address. One way is a page-level setting that drops `u`, or `h`, from that page's access line. The choice of design is open.
4. **The timing join.** For an anonymous binding, `recent.jsonl` and the call line keep time coarse enough that it does not join the Odoo row's creation second to an access line. The per-visitor rate cap must still work.
5. **Document the outcome** in docs/SECURITY.md: what an anonymous binding keeps, where, and for how long, including the access log.

# Not established

- Whether ascenta's binding sets `anonymous: 1`.
- Whether SM1395's redaction runs for the daemon's run folder on 0.17.13.

# Source

- project-ascenta's inbox note, 8 December 2026: their AS-291, and their defect AS-672.
- Their earlier note of 7 November 2026, which led to ruling 154 and SM1395.
