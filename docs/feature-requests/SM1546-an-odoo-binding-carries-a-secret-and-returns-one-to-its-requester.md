---
id: SM1546
title: "SM1546: an Odoo binding carries a request secret to perform(), and returns a secret value only to the requester"
subtitle: "A binding's secrets: field reaches only an operation that declares secret_names; a returned secret goes back to the immediate apply's requester and never to disk."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-04
raised-by: "BOOM Lab (odoo/boomlab), 4 December 2026: inbox note 'odoo binding cannot carry a secret parameter or return a secret'"
area: odoo
status-note: "SHIPPED (0.17.14): Accepted with rulings by the release manager in chat on 6 December 2026 (all four rulings and the guest-token rule as proposed). Built in the Odoo extension; nothing in core. A security-register entry is required."
---

# What was seen

The BOOM Lab demo shop (boom 0.59 shop pack) hit two walls in the binding path:

1. **`shop.password`** is immediate and takes `password` as a request secret (`secret_names`, `perform(%secret)`). A binding cannot send it: `params: token=token,password=password` is refused (`parameter 'password' is not one shop.password declares (it takes: token)`), and nothing in a binding or a POST body reaches an operation's secrets. A set-password page from a mailed link cannot work.
2. **`shop.guest_basket`** returns `access_token` in its custom entry's `returned`, marked `secret => ['access_token']`, so boom keeps it out of `result.json` and the journal. The engine builds a write's `changes` from the journal (`_applied_changes`), so the page never gets the token, and a guest cannot make any later call (`shop.line`, `shop.delivery`, `shop.confirm`, `pay.*`).

SM1232 (`core.credential`) covers a signed-in person; this filing covers a binding on a page, including a visitor with no session.

# Rulings (release manager, 6 December 2026)

1. **Where a secret goes.** A binding gains a `secrets:` field naming request fields. Their values go only to `perform()` of an operation whose `secret_names` declares them. They are never written to the plan, the journal, a log, the answer or a stored submission. A binding naming a secret its operation does not declare is refused when it is saved.
2. **Rate.** Each call that carries a secret counts against the sign-in limiter's IP key: 5 per 5 minutes.
3. **Audit.** Each such call writes an odoo-call audit row that names the binding, the operation and the outcome, with no secret value.
4. **Modes.** Allowed in every mode, public included.
5. **A returned secret.** A value the operation marks secret in `returned` (for example `access_token`) goes back only in the answer to the immediate apply's own request. It is never written to disk: not the journal, a log, a cache or a stored submission.

# What is asked

- The binding schema, its save-time validation and the apply path in the Odoo extension carry the rulings above.
- Tests prove each "never": a secret and a returned secret appear in none of the plan, the journal, the logs, the stored submission or the audit row (search every file written during the test for the value).
- A test proves the limiter counts secret-carrying calls on the sign-in IP key and refuses the sixth within five minutes.
- `docs/SECURITY.md` gets a register entry naming SM1546.

# Not in scope

- Anything in core. If the extension needs a hook, it is filed on its own (ruling 370).
- SM1232's signed-in credential change.
