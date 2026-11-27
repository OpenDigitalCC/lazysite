---
id: SM1428
title: "SM1428: trusted_proxies has a Probe now"
subtitle: "The operator presses one button and the engine tests its own front door with a forged X-Forwarded-For, so the trusted_proxies setting is known right rather than assumed."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the 0.17.0 notes' open list (ruling 230), filed by the release manager's ruling 285"
area: security
status-note: "CANDIDATE, filed 2026-11-27 (ruling 285); listed as open since the 0.17.0 notes. Nothing built."
---

# What is asked

A Probe now for the trusted_proxies setting, on the manager's Config page and on the command line.
The engine sends a request to its own front door carrying a forged X-Forwarded-For and reads which
address it was given:

- the forged one: trusted_proxies trusts more than the front end, and a visitor can choose the
  address the engine records and rate-limits;
- the front end's or the visitor's real one: the setting is right for this host.

Each probe records its result with the date, and the Config page shows the last one.

# What is not asked

No "use this address" button (ruling 230): the probe reports, the operator edits the setting.
Until this is built the probe stays manual.

# Why it matters

The address a request comes from (request_address) is read by the sign-in, form, WebDAV, MCP,
Odoo and payments endpoints; the payments call record (SM1158) writes it for an unverified call.
A wrong trusted_proxies setting gives each of them an address a visitor chose.
