---
id: SM1482
title: "SM1482: an extension's keys in lazysite.conf have one declaration"
subtitle: "Each key of lazysite.conf that an extension's code reads is declared by that extension's descriptor and by nothing else, and a lint holds it; no code moves."
brand: plain
standard-margins: true
status: candidate
raised: 2026-11-27
raised-by: "the n875 survey, filed by the release manager's ruling 289"
area: extensions
status-note: "CANDIDATE, filed 2026-11-27 (ruling 289). Nothing built."
---

# What is asked

Part of the core-to-extension programme, SM1481 to SM1495 (the n875 survey; ruling 289). This is
step 2. A descriptor's `config_schema`, `config_keys` and `config_file` are the one declaration of an
extension's settings (the extension-config page renders them; `extension-read` answers only declared
keys, SM1373). Some keys that extensions own sit in `lazysite.conf` and are read by core code with no
declaration beside the owner's. This filing lists them, makes each owner's descriptor the single
declaration, and adds a lint.

# What is in core today

- `lib/Lazysite/BadUrl.pm:50` reads the `bad_url_*` keys (`bad_url_block`, `bad_url_exempt` and the
  others in that file) directly from `lazysite.conf`; the blocker is the bad-url-blocker
  extension's (`extensions/bad-url-blocker.pl`, 101 lines).
- `log_level` is read at `lazysite-auth.pl:265`, `lazysite-processor.pl:1276` and
  `lazysite-processor/front-door.pm:608`, each by its own reader.
- The build lists any others it finds by reading every `read_conf_key`, `_conf_value` and
  `$sv{...}` use in core, and records the list in this filing.
- The check for a descriptor reading only its own keys is `t/unit/manager/445`.

# What moves

No code. Each key's declaration moves to, or is confirmed in, its owner's descriptor, with its type
and default, and the readers in core name the key through one shared reader of the declared default.

# What core keeps

Core's own keys, which come from the `--describe` of the processor and auth scripts.

# Guard tests

A new lint: every key an extension owns is declared once, in its descriptor, and core reads no
key that no descriptor and no core `--describe` declares. `t/unit/manager/445` stays green.

# Size, order and dependencies

Size S. Independent of the other filings; SM1494's engine floor and schema version build on the
single declaration.

# ADR 0007

No trigger fires.
