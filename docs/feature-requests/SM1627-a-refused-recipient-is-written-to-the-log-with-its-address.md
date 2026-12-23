---
id: SM1627
title: "SM1627: a refused recipient is written to the log with its address"
subtitle: "When the mail server refuses a recipient, the form-smtp extension's error line carries the recipient's and the sender's addresses and the server's reply. For a message to a visitor or an account holder, that puts their address in the site log."
brand: plain
standard-margins: true
status: withdrawn
status-note: "WITHDRAWN by ruling - the owner ruled on 23 December 2026 that the refusal line keeps the full address of the recipient, as SM1109 built it. Nothing is changed in the extension. The log holds the addresses of people the site wrote to; that is the ruled behaviour."
raised: 2026-12-22
raised-by: "the lazysite dev agent, from the build of SM1619"
area: forms
---

# What happens

Read from the code on main (73cddfd24), `extensions/form-smtp.pl`:

- `send_via_smtp` dies with `RCPT TO refused for $to sending as $from: $reply` when the server refuses the recipient (`:650-653`). SM1109 made it name the sender, since the usual cause is a server that will not relay for the sender's domain.
- Both entry points catch that text and write it whole: `log_event( 'ERROR', '-', 'smtp failed', error => $err )` in API mode (`:137`) and in CGI mode (`:183`), which also prints it to stderr (`:184`). Both return it to the caller as `error` in the JSON answer (`:138`, `:188`).
- A successful send logs `email sent` with the recipient as the actor (`:131`, `:173`).

The extension sends a form's notice to the operator, and also messages to people who are not the operator: a submitter's acknowledgement, a claim link from an import, and a password setup or reset mail. For those, the recipient is a visitor's or an account holder's address. SM1619 (on review) words the account door's own audit row as the fixed phrase "the mail server did not accept it", so that row carries no address. The extension's own lines still do.

# What it means for an operator

The site log holds the addresses of people the site wrote to, and of the ones it failed to write to, alongside the server's reply. A log shared for support, or kept longer than the site keeps its accounts, carries that personal data with it.

# Acceptance

1. Decide, as a ruling, what the extension's log lines may carry for a recipient who is not the operator: the address, a marker such as the recipient's domain or a hash, or nothing. Write it down where SM1109's choice is recorded.
2. The refusal still tells the operator what they need to act on: that the server refused the recipient, the sender that was used (SM1109), and the server's reply code.
3. A test sends to a refusing stand-in server and asserts what the log line and the JSON answer carry, for an operator recipient and for a visitor recipient.

# Ruled

Acceptance point 1 asked for a ruling on what the extension's log lines may carry for a recipient who is not the operator. The owner was offered the recipient's domain only, nothing of the recipient, or the full address, and ruled on 23 December 2026: keep the full address. The lines stay as SM1109 made them, so points 2 and 3 fall away and nothing is built.

What follows for an operator is unchanged from "What it means for an operator" above: the site log holds those addresses, and a log shared for support or kept a long time carries them.

# Not asked

- No change to what the operator sees in the manager for a failed notice to their own address.
- No change to SM1619's fixed audit phrase.
