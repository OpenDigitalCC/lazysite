---
id: SM1677
title: "SM1677: address profiles are chosen from a list everywhere, ship with presets, and can hold other profiles"
subtitle: "A review of where an operator still types an address. Every address setting names a profile picked from a list; the product ships localhost and non-routable profiles; blocked remotes and local proxies are profiles; a profile may hold other profiles and may be kept by the system."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - the owner's request of 28 December 2026, with a survey of the code on main (5a6cda483) and a design in five steps. All eight points are ruled. Step 1 (one picker, a lint, an extension field type) is built now; steps 2 to 5 follow SM1663. SM1675 is folded in. Nothing is built yet."
raised: 2026-12-28
raised-by: "the owner, 28 December 2026"
area: security
---

# What the owner asked

On 28 December 2026, in the owner's words: "review the address profiles- make sure that wherevr they are used, the named profiles are offered as a dropdown. the sytem should come with a preset nonroutable profile, local host. blocked remotes shpuld be added to a profile which has sensible default name. local proxies are a list. so we dont need to haave ip addresses manually set, but use named lists which contain one or more lists and may be static r dynaic."

The dev agent's reading, in five parts:

1. Wherever a setting takes an address profile, the operator picks the name from a list of the profiles that exist.
2. The product ships preset profiles: one for localhost, one for the non-routable ranges.
3. Addresses the system blocks are kept in a profile with a default name.
4. The proxies a site trusts are a profile, not addresses typed into a setting.
5. A profile is a named list that may hold other profiles, and is either static (the operator's) or dynamic (kept by the system).

SM1675 (ruled the same day: an existing address profile, governing every per-visitor limit) is the fourth part seen from the visitor limits, and is folded in here.

# What exists, read from the code on main (5a6cda483)

A read-only survey, with the places it found.

## The store

- One store for the instance, `lazysite/auth/address-profiles.json` (`lib/Lazysite/Auth/AddressProfiles.pm`). A profile is a name (`[a-z0-9_-]{1,64}`) and a flat list of entries; an entry is one IPv4 or IPv6 address or range and a note. At most 200 profiles and 1,000 entries each.
- A profile cannot hold another profile. Nothing in the store expires and no code adds to it: the users tool is the only writer, and only the operator may write.
- The store fails closed: unreadable, undecodable or not yet converted from the old address lists, every rule that names a profile refuses.
- No profile ships with the product.

## Lists the system keeps, which are not profiles

- The bad-URL blocker's blocks: `lazysite/cache/bad-url-blocked.json`, one address each, at most 10,000, kept until unblocked (`lib/Lazysite/BadUrl.pm`).
- The login rate limiter and the DAV limiter count by address and keep no list.

## Ranges written into code

- The default of `trusted_proxies`: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 (`lib/Lazysite/Util.pm`, and a pinned copy in `lazysite-processor/request.pm`). An absent or empty value means this default; `none` means trust nobody. A comment in `Util.pm` says an empty value trusts nothing, which the code and lint 205 contradict.
- The blocker's loopback exemption, `127.0.0.0/8, ::1` (`BadUrl.pm`).
- The check for a front end that is every visitor (`Util.pm`), and the outbound-request guards in `Fetch.pm`, `Manager/Domains.pm`, `EmailCheck.pm` and the Odoo extension, each with its own list of private ranges. The outbound guards are a different matter (where the site may connect to) and are outside this filing.

## Settings that take addresses or profiles

```datatable
columns: Setting | Value today | Manager control today
widths: 5.2cm | X | 4.2cm
bold: 1
---
`trusted_proxies` | literal addresses and ranges, or `none`; not checked at save | free text
`auth_proxy_trusted_from` | literal addresses and ranges, or `none` | none (file only)
`bad_url_exempt` | profile names, or `none` | free text
the blocker's blocks | literal addresses | free text and Unblock buttons
`manager_addresses`, `manager_addresses_deny` | profile names | free text
`signin_addresses`, `signin_addresses_deny` | profile names | free text
page and folder rules (`addresses`, `addresses_deny`) | profile names | a list, on the Files page
group limits | profile names | a list, on the Groups page
handler fields of type `address_profiles` (the Odoo binding) | profile names | free text
`visitor.in_profile` in a template | profile name | written by the author
```

- The Files page and the Groups page each build their own list of profiles; there is no shared helper, and no lint asks for one (lint 47 asks for one for people and groups).
- The Config page's own comment says it has no profile chooser, so its four keys are text fields.
- A handler field's name check (`[A-Za-z0-9][A-Za-z0-9_.-]{0,63}`) differs from the store's (`[a-z0-9_-]{1,64}`).
- `address-profile-set` still lists a `kind` parameter in the action table and the generated reference; the action refuses it.

# Proposed design

## A. One picker, and a lint

A shared `mgProfileSelect()` in the manager layout, beside `mgPrincipalSelect()`, and a lint that every manager control naming a profile is built by it. Applied to: the four Config keys, `trusted_proxies`, `bad_url_exempt`, handler fields of type `address_profiles`, and the Files and Groups pages (their two copies replaced). The extension settings page gains a field type `address_profiles`, so an extension declares the field and the page draws the picker; core names no extension. One name rule, the store's.

## B. A profile may hold other profiles

An entry is an address, a range, or the name of another profile. A reference to a profile that does not exist is refused at save; a cycle is refused at save; depth is bounded. Deleting a profile another profile holds is refused, as it is today for a profile a rule names. The matcher resolves a profile to its addresses once for each request.

## C. Preset profiles

Shipped with the product and laid by the installer; shown in the manager marked as presets and not editable, so an upgrade can correct them:

- `localhost`: 127.0.0.0/8 and ::1.
- `non-routable`: `localhost`, the private ranges (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, fc00::/7), link-local (169.254.0.0/16, fe80::/10) and carrier NAT (100.64.0.0/10).
- `private-networks`: the three IPv4 private ranges and fc00::/7 only, which is exactly today's `trusted_proxies` default plus its IPv6 equal.

An operator who wants a different set makes a profile that holds a preset and adds to it, or makes their own.

## D. Kinds: static and dynamic

A profile has a kind: `static` (the operator edits it), `preset` (C), or `dynamic` (the system adds and removes entries; the operator may remove an entry and may add one by hand). A dynamic entry carries when it was added, by what, and, where the writer sets one, when it ends. Dynamic profiles are kept in a file of their own beside the store, so that a busy writer never rewrites the operator's profiles and a fault in it does not close every address rule.

## E. Blocked remotes are a profile

The bad-URL blocker's blocks become the dynamic profile `blocked-remotes`. The blocker reads and writes it; the manager's block list is that profile's page. Because it is a profile, an operator can name it in any deny slot (a folder, the manager, sign-in), and a later item can let the login limiter add to it.

## F. Local proxies are a profile

`trusted_proxies` takes profile names. A profile `local-proxies` is created at install and at the upgrade, static, the operator's to edit:

- on a site with no `trusted_proxies` set, it holds `private-networks`, so nothing changes;
- on a site with literal addresses, they are moved into it once and the setting becomes `local-proxies`;
- `none` stays `none`.

`auth_proxy_trusted_from` (who may assert an identity) takes profile names in the same way, with no default: empty still means nobody.

Since every per-visitor limit reads the visitor's address through the one reader under `trusted_proxies`, this is SM1675 as ruled: the operator narrows `local-proxies` to the real proxy, and every limit follows.

## What must not change

- Fail closed: a store that cannot be read refuses, and a profile named but absent admits nobody.
- The render path stays free of `Lazysite::` modules; the processor's pinned copy of the address reader gains the same resolution.
- Only the operator writes static profiles. A dynamic profile is written by the code that owns it and nothing else.
- The outbound-request guards keep their own lists.

# Order of building

Each its own item, verified separately:

1. The picker, the lint and the field type (A). No change to the store.
2. Nested profiles (B).
3. Presets and the kind field (C, D for presets).
4. Dynamic profiles and `blocked-remotes` (D, E).
5. `local-proxies` and `trusted_proxies` by name (F), with the once-step that moves literal values.
6. `auth_proxy_trusted_from` by name.

Steps 5 and 6 change who a site believes about a visitor's address and identity, so each gets an independent review before release.

# Points for the owner

1. **The preset names**: `localhost`, `non-routable`, `private-networks`. Recommended as written.
2. **Presets are not editable.** Recommended, so an upgrade can correct one; the operator builds on them by nesting.
3. **The name `blocked-remotes`** for the blocker's profile. Recommended.
4. **Whether a block ends.** Today a block lasts until unblocked. Recommended: keep that as the default and add a setting for an end, off by default.
5. **The name `local-proxies`**, and that a site with no setting gets it holding `private-networks`, so no site's behaviour changes at the upgrade. Recommended.
6. **`auth_proxy_trusted_from` by profile name** as step 6. Recommended, after step 5 has been in a release.
7. **Literal addresses in the settings after the move.** Recommended: refused at save with a sentence naming the profile page, and still read from a hand-edited file with a `lazysite check` warning, so a site is never locked out by an upgrade.
8. **A dynamic profile as a general mechanism**, or only `blocked-remotes` for now. Recommended: build the mechanism with one user, the blocker; the login limiter follows as its own item.

Ruled by the owner on 28 December 2026, asked point by point:

- Point 1: the three presets, as named and as listed ("Accept all three").
- Point 2: presets are not editable ("Not editable").
- Points 3 and 4: the profile is `blocked-remotes`; a block lasts until unblocked, with a setting for an end that is off by default ("blocked-remotes, no end").
- Point 5: `local-proxies`, holding `private-networks` where nothing was set, with typed addresses moved in once ("Accept").
- Point 6: `auth_proxy_trusted_from` takes profile names **in the same step** as `trusted_proxies` ("Yes, in the same step"). The dev agent had recommended a later step. Steps 5 and 6 of the order above are therefore one step, with one independent review before release.
- Point 7: a typed address is refused at save, and still read from a hand-edited file with a `lazysite check` warning ("Refuse at save, still read").
- Point 8: dynamic profiles are a general mechanism, with the blocker as the first user ("General, blocker first").
- The order: step 1 is built now; the rest follows SM1663 ("Step 1 now, rest after SM1663").

# Not checked

- How large a resolved profile can be before the per-request cost matters; the limits today allow 200 profiles of 1,000 entries.
- Whether any live site has literal `trusted_proxies` values that are not valid ranges; `lazysite check` reports them and the once-step would have to refuse to move them.
- The outbound guards' lists against each other.

# Related

- SM1675 (folded in), SM929, SM1134, SM1141, SM1321, SM1435, SM1662.
