---
id: SM1564
title: "SM1564: retention keeps the newest snapshot taken in the same second"
subtitle: "The manager's snapshot retention ordered a kind's snapshots by whole-second mtime alone. Snapshots taken in one second tied, directory order chose the survivors, and the snapshot just taken could be expired."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "lazysite (SM1560's suite in the build image, run 20261209T114606Z, t/unit/manager/64)"
area: backups
---

# What happens

- **The rule.** `Lazysite::Manager::Backups::_apply_retention` keeps the newest `backup_retention` snapshots of a kind and expires the rest. Its comment says the newest of a kind is never removed.
- **The order.** It sorted the kind's snapshots by `(stat)[9]`, a whole second. Snapshots taken in one second tied, and the sort kept them in `readdir` order, which is the filesystem's.
- **Why the name cannot order them alone.** `_claim_name` gives one second's snapshots one UTC stamp and a sequence (`-2`, `-3` ...), but it takes the first free name. When retention has expired the second's unsuffixed snapshot, the next one taken in that second gets the unsuffixed name back, and by name it is the oldest. A first fix by name alone made `t/unit/manager/64` fail every time for that reason.
- **The effect, measured.** `t/unit/manager/64` takes five manual snapshots in a row with retention 3 and asks that the last is kept. In the build image (SM1560) it was expired. On the slower hosts the five usually fell across seconds, or directory order happened to keep it.
- **Who it reaches.** A site whose snapshots come in a burst: an extension or a job taking several, a restore's `prerestore` snapshot beside another of the same kind.

# What is asked

1. **Order by the sub-second mtime.** `Time::HiRes::stat` gives the filesystem's own sub-second time. A tie that survives it (a filesystem with whole-second times) is broken by the name: the stamp, then the sequence as a number, newest first.
2. **install.pl's rotation** orders by mtime too; its names are its UTC stamp and version, so the name breaks its ties.
3. **Tests that do not depend on timing.** Snapshots given one whole-second mtime, so only the name orders them: the highest sequences stay, and a later stamp beats an earlier one. A reused unsuffixed name given a later sub-second time stays. An older mtime still goes first. `t/unit/manager/64` passes.
