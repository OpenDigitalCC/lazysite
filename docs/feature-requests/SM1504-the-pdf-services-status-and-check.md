---
id: SM1504
title: "SM1504: the PDF service's status and check"
subtitle: "The manager's status shows whether the PDF service answers, its wrapper version and its brands, and lazysite check names a missing connector, secret or unreachable service with the remedy."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n882 review, filed by the release manager's ruling 293"
area: integrations
status-note: "CANDIDATE, filed 2026-11-27 (ruling 293). Nothing built."
---

# What is asked

Part of the PDF-through-a-connector filings, SM1500 to SM1505 (the n882 review; ruling 293). A fault
in the PDF service is a fault to name, not to work around (ruling 206): the sysadmin repairs it from
the command line, and the manager says what is wrong.

# What is in core today

- No place reports on the PDF render. `extension_clear` (`extensions/pandoc.pl:673`) is the only
  maintenance action.
- Extension checks run through `hooks.checks`, which Odoo alone uses (`report_extension_checks`,
  `tools/lazysite-check.pl:4827`; SM1485 moves the other walks onto it).
- A connector's call record shows `unanswered` and `failed` states and names the connector
  (`Connectors.pm:873-884`), but nothing asks whether the connector's secret exists or the service
  answers.

# What changes

- Status reads the `pdf-capabilities` and `pdf-ready` connectors and shows reachability, the
  wrapper version and the brands the service holds (the same list that makes an unknown brand a
  clear message).
- `lazysite check`, through the extension's `hooks.checks` entry, names: a missing connector, a
  connector without its secret, an unreachable service, and an engine set to `connector` on a host
  where the connector is not made; each with the remedy. With `engine: local` the check names a
  missing `md-to-pdf`.
- The two GET connectors send the bearer header to endpoints that want none; the API ignores it
  (an external point, listed to the API project).

# What stays

Every render path and its fixed refusals (SM1502). The check is read-only and makes no render.

# Guard tests

Against the loopback fixture: Status shows an answering service and its version; a missing secret, a
missing connector and a refused connection each produce their own named line and remedy in the check
output; `engine: local` is checked for the program. Fails against the old code, which says nothing.

# Size, order and dependencies

Size S. Order 5. Follows SM1502, and uses SM1485's `hooks.checks` pattern.

# ADR 0007

No trigger fires: the calls are the existing connector calls and send no page content.
