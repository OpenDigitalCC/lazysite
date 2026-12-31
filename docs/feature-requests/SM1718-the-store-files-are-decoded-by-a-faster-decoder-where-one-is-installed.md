---
id: SM1718
title: "SM1718: the store files are decoded by a faster decoder where one is installed"
subtitle: "Decoding the account settings store with JSON::PP is the largest single cost of an account action on a large site. SM1699 cut how often it is decoded; this is the decoder itself, for store files only."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - the owner agreed on 30 December 2026 that an XS JSON decoder is used for store files only, and that it waits until after the 0.18.0 stable. Nothing is designed or built."
raised: 2026-12-30
raised-by: "the developer agent, from the SM1699 investigation, 30 December 2026"
area: accounts
---

# What was found

The SM1699 investigation measured, at 8,000 accounts, one account action taking 5.5 to 11.3 seconds, most of it JSON::PP decoding the 2.31 MB `user-settings.json` 12 to 31 times in one request. SM1699 brings that to one decode and one write for a change, and has the sign-in gate decode only the records it needs. It names two things it does not build: the splice write, and a faster decoder. This filing is the second.

With SM1699 in place a whole decode of the store still costs what JSON::PP costs. Measured during SM1699 at 2,000 accounts: 0.54 seconds for the whole decode against 0.09 seconds to read one record.

# What is proposed

Where an XS JSON decoder is installed, the store files are decoded with it. Where none is installed, JSON::PP is used as today, and nothing new is required to install or run a site.

# The limits the owner agreed

- Store files only. Request bodies keep JSON::PP (ruling n879).
- After the 0.18.0 stable.

# What I did not check

Which XS decoder, whether the supported distributions package it, and whether its answers equal JSON::PP's for every store file the engine writes or an operator may hand-edit (duplicate keys, large numbers, booleans, invalid UTF-8) are all unread. SM1699's comparison rig (the narrow reader against the whole decode) is the place to prove equal answers before any switch.

# Points for the owner to rule

None are put here. The choice of decoder and the proof of equal answers come to the owner with the design after the stable.
