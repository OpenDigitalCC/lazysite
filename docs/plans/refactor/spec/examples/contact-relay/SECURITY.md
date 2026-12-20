# Security notes - contact-relay

## Assets and authority

- The webhook bearer token (secret `webhook_token`): whoever holds it can post
  into the operator's receiving system.
- The `ref` key, held by core: whoever could use it could mint references that
  pass `contact-relay-check`. The module never sees it; core signs and
  verifies (`$ctx->crypto`).
- Visitors' messages in transit: name, e-mail address and text.
- No elevated module capability.

## Tier

In-process (MODULE-SPEC 10.3 T-1): it holds no socket, program or `io_deps`.
Core makes the HTTPS call to the host named by `contact_relay_webhook_url`, on
port 443, and nowhere else. Residual risk (MODULE-SPEC 10.1): as reviewed Perl
in the site process it could do anything the site user can; a defect reached
by the webhook's answer would run there. The module parses no remote content
itself: it reads only the status of the webhook's answer.

## Threats and controls

| Threat | Control | Test |
|---|---|---|
| Cross-site POST (a third-party page submits the form in a visitor's browser) | Origin / Sec-Fetch-Site checks and core's visitor token (MAC over host, form id and hour) before the handler | `t/30-security.t` "cross-site and token failures" |
| Scripted mass posting | The token is public and only proves freshness; the hourly allowance per address (`$ctx->rate`) and the honeypot are the controls | `t/20-send.t` |
| Open redirect through `return` | Same-site path only (`safe_return`), core's `redirect` refuses other hosts | `t/10-message.t`, `t/30-security.t` |
| Header injection into the webhook body or a mail the receiver sends | Line breaks refused in name and address; control characters stripped | `t/10-message.t` |
| Reflection on the done page | Outcome from a closed set; reference shown only when it parses; every value escaped | `t/30-security.t` |
| Webhook token leaked to logs or visitors | Secret registered with core, redacted from every log; sent only in the Authorization header of the call to the configured host | `t/30-security.t` (canary), C-13 |
| Webhook pointed at an internal service (SSRF) | Host only from the operator's own key, https only at save; core performs the call under its egress policy | `t/30-security.t`, C-17 |
| Forged reference | HMAC with a core-held key, compared in constant time | `t/20-send.t` "reference check" |

## Data held

Nothing in storage. A visitor's name, address and message are passed to the
webhook in the request that received them and dropped. Core's rate bucket
`contact_relay_sent` holds a keyed hash of the visitor address for one hour
(agreeing with `security.personal_data`).
