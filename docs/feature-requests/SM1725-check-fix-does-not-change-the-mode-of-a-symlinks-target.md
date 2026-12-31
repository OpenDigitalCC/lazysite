---
id: SM1725
title: "SM1725: check --fix does not change the mode of a symlink's target"
subtitle: "Where a declared runtime directory is a symlink, lazysite check follows it and check --fix changes the mode of whatever it points at. SM1698 closes this for the passkey challenge directory only."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found by the independent check of SM1698 and by its builder's reading, 31 December 2026. SM1698 makes the passkey challenge directory a real directory or a failure that --fix leaves alone. The other declared directories are as before. Shown by a test for the one entry and by reading for the rest. Nothing is built."
raised: 2026-12-31
raised-by: "the developer agent, from the independent check of SM1698, 31 December 2026"
area: tools
---

# What was found

`lazysite check` holds a table of the directories a site needs, with the mode each should have, and `check --fix` sets a mode that differs. The independent check of SM1698 put a symlink to a directory with mode 0755 where the new passkey challenge directory belongs and ran `check --fix`: it printed that it had fixed the mode, and the directory the link pointed at had become 2770. The link itself was left in place.

SM1698 closes that for the one entry it adds: a symlink there is reported as a failure that names it, and `--fix` leaves it alone. Its builder then read the mode loop and reported that the other declared directories take the same path: the loop tests the path with checks that follow a link, and `--fix` changes the mode of the path, so of the link's target. That is by reading. It was tested for no other entry.

# Why it matters

Whoever can create an entry under a site's engine tree can point a declared directory name at a directory elsewhere, and the next `check --fix`, which an operator may run as root, changes that directory's mode. The reach is limited to who may already write there and to the modes the table holds.

# What is proposed

1. For every declared directory, `check` tests the path itself, not what it points at. A symlink where a real directory is declared is a finding that names it.
2. `check --fix` never changes the mode or owner of a symlink's target. It says what it left alone.
3. The installer already refuses to set a mode through a symlink; the two are held to one rule by a test.
4. Where a site legitimately keeps a declared directory on another volume through a symlink, the finding says how to declare that, if the engine supports it. Whether it does is unread.

# What I did not check

Which declared directories a real site may hold as symlinks today (a content root on another volume, a shared cache). A rule that fails them all could turn a working site's `check` red; the design must list them first.

# Points for the owner to rule

None are put here.
