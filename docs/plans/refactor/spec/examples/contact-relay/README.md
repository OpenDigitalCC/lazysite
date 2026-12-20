# contact-relay - contact form relay

An illustrative module (spec draft 4, second worked example). It is not one of
the target modules in `MODULE-MAP.md`: it exists to show, in the smallest
working shape, a public POST route, core's visitor token, a core-held key,
egress core performs, an outside-service secret and a rate limit.

## What it does

- A page author writes `::: contact-relay` and `:::` on a page. The block draws
  a form with name, e-mail address and message. The form, with core's hourly
  visitor token, is baked into the page cache.
- A visitor's POST is checked by core (visitor token, Origin, body cap) before
  the module runs. The module validates the fields, checks the visitor's hourly
  allowance, and sends one JSON POST to the operator's HTTPS webhook with the
  operator's bearer token. It stores nothing.
- The visitor is redirected to `/contact-relay/done`, which says what happened
  and shows a reference (`CR-...`) when the message was passed on. An operator
  can ask whether a reference is genuine (`contact-relay-check`).
- Only a message that was passed on spends the allowance; a refused or failed
  one does not. A filled honeypot is answered like a success and relayed
  nowhere.

## Operator steps

1. Enable "Contact form relay" on the Extensions page.
2. Set the webhook URL (https only), the bearer token and, if wanted, the
   hourly allowance per visitor address (1 to 20, default 5).
3. Add `::: contact-relay` / `:::` to a page.

## Interface

<!-- interface -->
| Kind | Name | Gate |
|---|---|---|
| Route | `POST /contact-relay/send` (public form, visitor token) | - |
| Route | `GET /contact-relay/done` (public) | - |
| Block | `::: contact-relay` (baked) | - |
| Action | `contact-relay-check` | `manage_forms` |
| Config | `contact_relay_webhook_url`, `contact_relay_token` (secret), `contact_relay_per_hour` | operator |
| Rate bucket | `contact_relay_sent` (per visitor address, one hour) | - |
| Key held by core | `ref` (rotated yearly) | - |
<!-- /interface -->
