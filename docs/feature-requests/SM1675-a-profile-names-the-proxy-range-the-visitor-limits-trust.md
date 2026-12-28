---
id: SM1675
title: "SM1675: a profile names the proxy range the visitor limits trust"
subtitle: "The per-visitor limits of the public tools read the visitor's address under the site's one trusted_proxies setting. The owner proposes that the operator can choose, by profile, the private range those limits trust."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - filed from the owner's remark of 28 December 2026 on SM1662's per-visitor limits. Ruled the same day: an existing address profile, governing every per-visitor limit. Folded into SM1677, whose step 5 (trusted_proxies by profile name) delivers it."
raised: 2026-12-28
raised-by: "the lazysite dev agent, from the owner's remark on SM1662, 28 December 2026"
area: security
---

# Where this comes from

SM1662 counts public tool calls for each visitor by the visitor's address. That address has one reader, `Lazysite::Util::request_address`, under the site's `trusted_proxies`, whose default believes `X-Forwarded-For` from any private peer. On a host where a party that is not the site's proxy reaches the engine from a private address, that party can change the address it is counted under; the site's own limit still holds.

Asked on 28 December 2026 whether to accept this, the owner answered: "accept and document, however using profiles, the user could choose to modify thir private range for the profile used for visitor limits".

# What exists

- `trusted_proxies` is one setting of the site, read by every consumer of the visitor's address.
- `docs/SECURITY.md` describes address profiles in the bad-URL blocker's settings (SM929: "profile names only, validated at save"). Whether that is the profile the owner means was not checked with the owner.

# What is asked

That the operator can state, by a profile, which private range is trusted as a proxy when the visitor limits read the visitor's address, apart from the site's general setting.

# The dev agent's reading, to be confirmed

A setting of the public door that names an address profile; when set, the per-visitor limits believe a forwarded address only from a peer inside that profile, and when unset they follow `trusted_proxies` as today. This is a reading of one sentence and is not ruled.

# Points for the owner

1. Whether "profiles" means the existing address profiles or the hosting profiles of the installer.
2. Whether the choice applies to the public tools' limits only, or to every per-visitor limit (forms, payments).

Ruled by the owner on 28 December 2026. Point 1: the existing address profiles ("Address profiles"). Point 2: every per-visitor limit, not the public tools alone ("Every per-visitor limit"). Every such limit reads the visitor's address through one reader under `trusted_proxies`, so the ruling is met when that setting names a profile; this is step 5 of SM1677, and nothing is built under this number.

# Not checked

- How address profiles are stored and validated today, beyond the sentence in `docs/SECURITY.md`.

# Related

- SM1662, SM929, SM1141, SM1321.
