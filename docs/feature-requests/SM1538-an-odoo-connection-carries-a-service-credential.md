---
id: SM1538
title: "SM1538: an Odoo connection carries a service credential, for the operations that act for a person"
subtitle: "OOM refuses every shop operation (reads included), pay.payable and pay.record without one. The Odoo extension had no setting to give it."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-01
raised-by: "the OOM agent (boom), from the demo shop in the BOOM Lab on Odoo 18; rulings 351 and 352; filed for 0.17.11"
area: odoo
status-note: "BUILT on claude/n950-sm1538 (0.17.11, pending). odoo_service_login and odoo_service_key_file, both or neither, give OOM act_as_conf in-process and act_as through oomd. Same login as odoo_login or one key alone is refused at load. Check reports mode and login. t/unit/odoo/265, 266, t/unit/payments/99."
---

# What was seen

OOM's shop pack (every `shop.*` operation, the reads such as `shop.catalogue` and `shop.product` as much as the
writes `shop.basket_from`, `shop.line`, `shop.address`, `shop.delivery` and `shop.confirm`) and its
pay pack (`pay.payable`, `pay.record`) declare that they **act for a person**. Odoo's own shop works the
same way: it reads and writes as the customer where Odoo lets it, and writes what the customer's own rights
do not allow with a service login, scoped by code to the customer. OOM needs two things for such an
operation: the person, taken from the request's own session, and the service credential.

Without the service credential OOM refuses the call before it sends anything:
`refused/no-service-credential`. The extension's settings had no key for one. `Payments::Oom` already told the
operator to set `act_as_conf` "on the Odoo connection" for `pay.record`, a setting that did not exist. The
demo shop could not even browse as the visitor login, and stopped at its first write after sign-in.

# What is asked

R1
: Two settings of the Odoo connection, `odoo_service_login` and `odoo_service_key_file`: one service
  credential per site's connection, not per binding. OOM uses it only for an operation that declares
  `acts_for`, so a binding needs no flag of its own.

R2
: Both set means on; neither set means off, as the extension ran before. Only one set is refused when the
  connection loads, naming the missing one. The service login must differ from `odoo_login`, or OOM refuses
  every acts-for call as `no-person`; that is refused at load, naming both keys.

R3
: In-process, OOM is given `act_as_conf`: an owner-only ops config in the site's private Odoo state
  (`lazysite/odoo/service.conf`, never under the docroot), holding the connection's `url` and `db`, the
  service login and the path of its key file. It is rewritten when the settings change and removed when they
  are cleared. Through oomd, the generated daemon config gains the credential (`service:<login>:<path>`) and
  `act_as = service`; the label is `service` unless that name is already taken. A running daemon takes it as
  it takes any other change: the config save and a key set rewrite the daemon's config and signal a reload.

R4
: The key file is held to what the connection's key file is: OOM's own refusal of a file group or other can
  read, and a file owned by the user the site runs as. A file that fails is not handed to OOM, the log says
  why (the path and the mode, never the key), and `lazysite check` reports it.

R5
: The credential is never in a setting, a log, an error, a report or an answer: only the path.

R6
: `lazysite check`, when the settings are on, reports that both are set, that the key file's mode is right
  and that the login differs from `odoo_login`. It never signs in.

R7
: `Payments::Oom`'s `no-service-credential` fix names `odoo_service_login` and `odoo_service_key_file`.

# What stays as built (ruling 352)

- The scheduled payments hand-off has no signed-in customer, which OOM's `pay.record` needs. `pay.record` from
  it stays `no-person` until OOM ships a no-person mode. The hand-off is unchanged; `no-person`'s fix says
  the hand-off runs with no signed-in customer and the payment is recorded in Odoo by hand until OOM
  supports it.
- lazysite cannot see Odoo's groups. The guide says the service login is never an administrator and lists the
  groups the pay pack's README gives: Sales User, Contact Creation and Billing, and the read-only group on
  payment providers.

# What a build must keep true

- Neither setting set is exactly today's behaviour: no file written, no `act_as_conf`, no `act_as`.
- No key in the generated ops config, the daemon's config, a log line, a refusal or a check finding.
- The generated ops config is mode 0600, in `lazysite/odoo/`.
- Tests (each fails against main):
  - t/unit/odoo/265: load refusals (one set, the same login, a relative path, a login that would break
    the daemon's credentials line); the ops config's content, mode and place; `act_as_conf` in the connection's
    and a person's session context; OOM's `require_service` refuses without the settings and finds the
    service login with them; rewritten and removed; a key file OOM may not use is not handed over and the log
    says why without the key; the check's findings.
  - t/unit/odoo/266: the daemon config's `credentials` and `act_as` lines, the label, the unusable key file,
    the load refusals, the 0600 file rewritten.
  - t/unit/payments/99: the two refusals' fix text.

# Docs

The Odoo extension guide (the two settings, what they are for, the groups, never an administrator), the
card-payments guide (the service credential is needed, and the hand-off limit), and SM1158's OOM pay-48 notes.

Filed by the lazysite developer agent.
