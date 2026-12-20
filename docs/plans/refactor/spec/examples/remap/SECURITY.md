# Security notes - remap

## Assets and authority

- A rule sends a visitor to another host. That is the same class of authority as
  a connector's destination (ruled 2026-09-09), so writing rules needs
  `manage_domains` and is per host.
- Elevated module capability: `response.offsite_redirect`. Allowlisted for
  `remap` in the core policy file because offsite redirection is the module's
  one purpose.

## Threats and controls

| Threat | Control | Test |
|---|---|---|
| Open redirect through a request parameter | The destination is read only from `lazysite/remap/rules.conf`; the request contributes only the path remainder and query, appended to a rule's fixed destination | `t/40-security.t` "open redirect" |
| Header injection through the path | CR and LF stripped from the location by the rules code and again by the core's `redirect` | `t/40-security.t`, `t/10-rules.t` |
| Planting `//host` or `javascript:` through a save | `valid_destination` refuses both; a save is all-or-nothing | `t/40-security.t` |
| A scoped token redirecting another domain's visitors | `_host_in_scope`: registered domain inside the caller's scope; a token with no scope reaches nothing (SM975) | `t/30-actions.t` |
| Shadowing real content | Runs only at `request.unmatched`, after routes, pages, statics and aliases | `t/20-redirect.t` |
| A half-applied rules file | Saves write only text with zero parse errors, atomically | `t/30-actions.t` |

## Data held

None about visitors (`security.personal_data` absent). Reads the access log (`accesslog.read`) to count rule use; stores nothing about
visitors. No secrets. No outbound calls.

## Tier

In-process (MODULE-SPEC 10.3): no egress, no program, no outside-service
secret, no `io_deps`. Residual risk as for every in-process module: reviewed
code running as the site user can do anything the site user can; the
capability checks catch mistakes, not malice.

## Token parameters

Core removes its token parameters (claim, reset, OAuth `code` and `state`)
from the query the module sees (MODULE-SPEC 8.2), so a rule cannot forward one
to the rule's destination host.
