---
id: SM1657
title: "SM1657: a rename and a sub-account create drop characters where add refuses them"
subtitle: "All three keep the same characters in an account name. Adding an account refuses a name with any other; renaming and creating a sub-account silently remove them and go on."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found during SM1653 (24 December 2026). add refuses a name holding a character outside letters, digits, dot, underscore and hyphen; rename and account-create strip such characters and act on what is left, so 'Jo Bloggs' becomes JoBloggs without a word. SM1653 makes the account page say so after a rename. Not specified or built."
raised: 2026-12-24
raised-by: "the lazysite dev agent, from the SM1653 review, 24 December 2026"
area: accounts
---

# What happens

In `tools/lazysite-users.pl` an account name may hold letters, digits, `.`, `_` and `-`. Three paths apply that differently:

- Adding an account refuses a name with any other character, naming the first one (`_username_fault`, line 1071).
- A rename removes every other character and renames to what is left (`$new =~ s/[^a-zA-Z0-9_.-]//g`, line 1132). 'Robert@Example.org' becomes `RobertExample.org`, 'Jo Bloggs' becomes `JoBloggs`, 'a+b' becomes `ab`.
- Creating a sub-account does the same to the name it is given (line 2451).

Before SM1653 the answer to a rename did not say what name was used. SM1653 adds the name to the answer and the account page says which characters were dropped.

# Why it matters

- An operator who types an email address as the new name gets an account under a name they did not type.
- Two different typed names can become the same name ('a.b' and 'a+.b'). What the second caller is then told was not checked.
- A script or agent that creates a sub-account and then acts on the name it sent acts on a name that does not exist.

Other parts of the engine accept wider sets for a signed-in identity (`lib/Lazysite/Auth/Session.pm` keeps `@` and `+` in the cookie's name field; `lib/Lazysite/Git.pm` keeps `@`). None of the three paths above makes an account whose name holds `@`; the tests that use such names write the stores directly. Whether an import can make one was not checked.

# What is asked

1. Rename and sub-account create refuse a name with a character that cannot be held, with the wording `add` uses, and change nothing.
2. The page and the API answers follow: no "renamed to" message is needed once nothing is dropped.
3. One function decides what a name may hold, used by all three.

# Open point

Whether `@` and `+` should be allowed in an account name at all, so that an email address can be one. That is a wider change (every place that writes a name into a path, a header or a cookie) and is not asked here.

# Not checked

- Which characters the account import accepts.
- Every other place a name is taken from a caller (claim, link, token accounts).
