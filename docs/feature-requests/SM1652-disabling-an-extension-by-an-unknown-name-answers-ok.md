---
id: SM1652
title: "SM1652: disabling an extension by an unknown name answers ok"
subtitle: "extension-disable for a script name that is not in the list answers ok with action remove, while extension-enable for the same name answers Unknown extension."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - seen by the testing agent on 0.17.21 (23 December 2026): extension-disable for a name without its extensions/ prefix answered ok, action remove; extension-enable for the same name answered Unknown extension. The code path was not read for this filing. Not specified or built."
raised: 2026-12-23
raised-by: "the lazysite testing agent, lab test of 0.17.21, 23 December 2026"
area: manager
---

# What was seen

In the lab test of 0.17.21, through the manager's API:

- `extension-disable` for a script name that is not in the site's list (the script's file name given without its `extensions/` prefix) answered `ok` with `action: remove`.
- `extension-enable` for the same name answered 'Unknown extension'.

# Why it matters

A caller that mistypes a name, or gives it in the wrong form, is told the extension was disabled when nothing was. An agent or a script acting on the answer then believes a site no longer runs an extension it still runs.

# What is asked

1. `extension-disable` refuses a name that is not a known extension, as `extension-enable` does, with the same wording.
2. A name that is known and already disabled answers that nothing changed, apart from a name that is unknown.
3. Whether the audit row for the refused call is written as a failure, as other refused manager actions are.

# Not checked

- The code path was not read for this filing: whether `ok` came from removing nothing from the list, and whether anything was written to the settings file.
- Whether the other extension actions (settings save, refresh) answer the same way for an unknown name.
