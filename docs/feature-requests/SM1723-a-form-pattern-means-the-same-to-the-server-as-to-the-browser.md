---
id: SM1723
title: "SM1723: a form pattern means the same to the server as to the browser"
subtitle: "The form handler checks a field's pattern with Perl's meaning, and the browser checks it with its own. For some patterns the two disagree, so a value the browser accepts is refused by the server. A match time limit comes before the stable; the differences of meaning after it."
brand: plain
standard-margins: true
status: candidate
status-note: "CANDIDATE - found by the independent checks of SM1706, 30 and 31 December 2026. The owner ruled on 30 December 2026: 'Time limit now, rest later': a time limit on a pattern match in the form handler before the 0.18.0 stable, and the differences of meaning between the browser and the server after it. Nothing is built."
raised: 2026-12-31
raised-by: "the developer agent, from the independent checks of SM1706, 31 December 2026"
area: forms
---

# What was found

A form field may carry a `pattern`. The browser checks a value against it before it submits, with the browser's regular-expression rules (the `v` flag, anchored at both ends). The form handler checks the same pattern again with Perl. SM1706 settles what happens to a pattern the server cannot handle: it is not enforced, logged and named, and no submission is refused for it. It deliberately enforces nothing that main did not.

The independent check of SM1706 compared 277 patterns over 123 sample values between a browser engine (node 20) and the handler. It found patterns that main already enforces where the two disagree, so a value the browser accepts is refused by the server. The kinds it names:

- `\s` and the characters U+FEFF and U+0085;
- `\w`, `\W`, `\d`, `\D` and `\b` on letters and digits outside ASCII (for example é, ß, 中, the Arabic digit ٣);
- characters newer than the Unicode version of the installed Perl, for `\p{L}`, `\p{Nd}` and similar;
- a `\uD83D\uDE00` surrogate pair, which Perl reads as literal text.

The check's full list is the verifier's working output, not a repository file. The counts above are the verifier's; I did not repeat them.

# What the owner ruled

30 December 2026, "Time limit now, rest later":

1. **Before the 0.18.0 stable: a time limit on a match.** A stored pattern is run against a visitor's value. A pattern that backtracks without bound can hold a worker for as long as the value allows. The handler gives each match a short limit; a match that passes it is treated as not enforced, logged naming form and field, and the submission is not refused for it.
2. **After the stable: the differences of meaning.** Either the server's check is brought to the browser's meaning for the kinds above, or a pattern of a kind where they differ is not enforced and is named by `lazysite check`. Which, per kind, is for the design.

# What I did not check

Whether a time limit can be put on a single Perl regex match without a signal that disturbs the pool's worker is unread; the design must settle the mechanism and prove that no match can outlive it. How long the slowest legitimate pattern in the starter and the shipped layouts takes is unmeasured.

# Points for the owner to rule

None before the build of point 1. Point 2 comes back with a design after the stable.

# Related

SM1706 (a pattern the server cannot handle is not enforced, and nothing new is enforced).
