---
id: SM1674
title: "SM1674: a client name with an accented letter emptied the OAuth store"
subtitle: "The store was written as characters and read as UTF-8, so a registered client named with a letter such as `é` left a file that no longer decoded, and the store then read as empty: every client and grant on the site was lost."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (0.17.23): CANDIDATE - found on 28 December 2026 by the security read of SM1662 step 5 and shown through the registration endpoint on a scratch site. Fixed on the branch: the store is written as UTF-8. Client registration needs no account, so one request could do it."
raised: 2026-12-28
raised-by: "the lazysite dev agent, from the security read of SM1662 step 5"
area: auth
---

# What was seen

`Lazysite::Auth::OAuth::save_store` encoded the store with `JSON::PP->new->canonical->encode`, which gives characters, and wrote them to a binary handle. `load_store` reads the file with `decode_json`, which expects UTF-8.

A client name whose letters are all below U+0100 with at least one above U+007F (`café`) was therefore written as a single raw byte. That is not UTF-8, the file no longer decoded, and `load_store` answers an undecodable store as an empty one. From that moment:

- every access token was refused and every refresh token answered `invalid_grant`;
- every registered client was unknown;
- the next write replaced the file with a new store holding nothing of the old one.

Dynamic client registration needs no account, so one request with such a name did this to any site with the MCP endpoint on. A name with a letter above U+00FF did not, because Perl then writes the whole string as UTF-8.

# What is changed

`save_store` encodes to UTF-8 (`->utf8`), the pair of the decoder. What is written reads back.

`t/unit/oauth/1674` registers a client, issues a grant, then registers clients named with a letter below U+0100, with Latin-1 letters only, with a letter above U+00FF and with both; after each, the file on disk decodes, the name reads back as the same characters and the grant still works. It fails on the code before the change at the first name.

# Seen and left

- `load_store` answers a store that exists and will not decode as an empty one, in silence, and the next write replaces it. Ruling 206 treats a store that will not read as a fault. SM1662 step 5 adds a strict reader for registration; the other readers are unchanged here.
- A site whose store was emptied this way before the fix has lost those grants; its connectors must be authorised again.

# Related

- SM1662 step 5 (bounded registration), whose security read found this.
- SM1183, SM778: earlier changes to how this store is written and read.
