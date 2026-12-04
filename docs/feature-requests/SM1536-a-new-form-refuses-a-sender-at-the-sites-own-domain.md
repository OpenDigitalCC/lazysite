---
id: SM1536
title: "SM1536: a new form quarantines a sender at the site's own domain, by default"
subtitle: "The own-domain sender check (SM930) exists since 0.15.2 but is off unless a form turns it on. Most spam on one contact form used the site's own domain as the sender."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-30
raised-by: "the developer agent, from the sites agent's ctrl-exec.com observation (2026-11-30); ruled by the release manager (ruling 343)"
area: forms
status-note: "SHIPPED (0.17.12): BUILT on claude/n949-sm1536 (for the release after 0.17.11, pending). The four conf writers write spam_own_domain: on when the conf is new; form-spam-save takes spam_own_domain and the Handlers page offers it. t/unit/forms/153, t/unit/manager/991."
---

# What was seen

On ctrl-exec.com's contact form, 10 of 13 product-spam submissions gave an address at ctrl-exec.com
itself as the sender. The form did not have `spam_own_domain` (SM930) on. With it on, all 10 would have
been quarantined. A real enquiry from someone at the company's own domain, on its own public contact
form, is unlikely.

# What is asked (ruling 343)

R1
: A form created from now on (`create_form`, the manager's new-form path, a `:::form` block with no conf
  yet) is written with `spam_own_domain: on`.

R2
: The opt-out is the existing key: `spam_own_domain: off` in the form's conf. The Handlers page shows it
  beside the spam-keyword opt-out (SM1527).

R3
: Existing forms are unchanged. Their conf says what it says, and a missing key keeps today's meaning
  (off).

# What a build must keep true

- A match is handled as a `spam_own_domain` match is today (quarantined with its reason). No new outcome.
- Test: a new form quarantines an own-domain sender. An existing form without the key does not. The
  opt-out works.

Filed by the lazysite developer agent.
