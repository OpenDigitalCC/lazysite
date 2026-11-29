---
id: SM1520
title: "SM1520: the first whoami after the extension cache expires starts twenty processes"
subtitle: "A cache miss in the extension list runs `perl extension.pl --describe` once per extension, one after another, inside whoami's render phase; the 60-second life of that cache makes the miss recur."
brand: plain
standard-margins: true
status: shipped
raised: 2026-11-28
raised-by: "the sites agent's re-measure of whoami on edge.explore at 0.17.7; investigated on n896"
area: performance
status-note: "SHIPPED (PENDING): option A built on n897 (the developer's decision; the release manager may refuse it). R1 no timer, R2 t/unit/lib/327, R3 whoami reads the list once and site_capabilities needs it (see Built). Follow-up n901: a list built with a dropped extension is kept as partial for 60 s (not unlinked), because the bench's stats.pl answers nothing in its site layout and every call rebuilt."
---

# What was seen

On edge.explore at 0.17.7 whoami over MCP: 598 ms median, one call 1682 ms. Over REST: 854 ms
median, one call 2501 ms. One HEAD of `/cgi-bin/lazysite-manager-api.pl?action=whoami` carried

```text
server-timing: config;dur=46.79, identity;dur=72.70, load;dur=180.47, render;dur=1936.93
```

where `action=pages` in the same minute carried `render;dur=240.72`.

# What "render" covers

`lib/Lazysite/Timing.pm` counts a phase from the call that marks it to the next mark. The
manager API marks `render` at `lazysite-manager-api.pl` line 462 (after identity, before the
request is parsed) and moves it to `write` only for a mutating action (line 1623). For whoami
`render` is therefore everything from the parse to the response: the dispatch and
`action_whoami` itself. Nothing else is in it; `load` is module loading and `config` the
configuration read.

# The cause

`action_whoami` (`lib/Lazysite/Manager/Users.pm`) reads the extension list in two places: the
`extensions` array and, through `site_capabilities()` in `Describe.pm`, the `provides` of the
enabled extensions. Both call `action_extension_list` (`Manager/Extensions.pm` line 284).

That function keeps its answer in `lazysite/cache/extension-list.cache`, and uses it only while
the file is under 60 seconds old and its recorded fingerprint (extensions directory mtime, every
script's size and mtime) is unchanged. When it is not, it builds the list by running
`perl <script> --describe` for every extension (`_describe_json`, a backtick call, up to 2 s
each) one after another. The shipped tree has 20.

So any whoami (or `extension-list`, `describe-capabilities`, `capabilities`) that arrives more
than 60 seconds after the last one pays for twenty perl start-ups in its render phase. A client
that calls whoami once per run, as preflight does, is nearly always that first call. `pages`
never asks for the extension list, which is why it does not show the spike.

`extensions=0` does not avoid it: the parameter skips only the `extensions` array, and
`site_capabilities()` still reads the list.

# Evidence

Local, on a `new_site` test site with the repo's 20 extensions, one run at a time under the lock,
`nice -n 19`, the CGI run as a process per request (`tmp/n896-measure.pl`, `tmp/n896-exec.pl` on
the n896 branch):

```text
                                   render (ms)   processes started (strace -f execve)
cold first whoami                      1282
warm whoami (cache present)         713 - 893         3
cache deleted, whoami                  1398          43  (20 x "perl X.pl --describe", 20 x sh -c)
cache aged 120 s, whoami               1177
cache deleted, whoami extensions=0     1145          43
warm whoami extensions=0                691           3
warm pages                              304
```

The miss costs about 40 starts per request (a shell and a perl per extension) and roughly
400 to 600 ms on this host, more on a busier one; on edge the same step took about 1.7 s of a
1.9 s render. The remaining 700 ms of a warm whoami is not this filing.

# Options

The fingerprint already says when the scripts changed, so the 60-second age adds only a bound on
what the fingerprint does not see: `_enabled`, which comes from `lazysite.conf`.

A
: Keep the descriptors in the cache without an age limit while the fingerprint holds, and read
  `_enabled` from `lazysite.conf` on every call (a small file read, already done on a miss by
  `_enabled_map`). Removes the recurring miss. Needs a check that no extension's `--describe`
  output depends on anything but its own file; `extension-enable` and `-disable` already unlink
  the cache (line 1005).

B
: Serve the stale list at once and refresh it after the response (detached, as SM1152 does for
  registries). The first call after an upgrade or an empty cache still pays.

C
: Ship the descriptors as a file built at install and upgrade (beside `release-manifest.json`)
  and read that; `--describe` is then run only for an extension outside the shipped set.

D
: Run the twenty `--describe` calls in parallel. Cuts a miss to one start-up, keeps the
  recurrence.

A is the smallest and removes the recurrence; it leaves the first call after the cache file is
absent (a new site, a cache purge) paying once, which B or C would also remove.

# What is asked

R1
: The extension list is not rebuilt on a timer when nothing it was built from has changed.

R2
: A test counts the `--describe` runs across two calls of `action_extension_list` more than
  60 seconds apart (cache file aged) with the scripts unchanged and proves the second runs none,
  and that an enable or disable is still seen at once.

R3
: `whoami extensions=0` does not read the extension list for the `extensions` array; the
  release manager decides whether `site_capabilities()` also reads from the cache only.

Filed by the lazysite developer agent (n896).

# Built (n897, option A)

The precondition, proved first. Every `--describe` the registry runs (the 20 `extensions/*.pl` and
the two core scripts `lazysite-processor.pl` and `lazysite-auth.pl`) was read along its `--describe`
path (`tmp/n897-audit.pl` and `tmp/n897-audit2.pl` on the branch print every line in those paths
that evaluates something). A run of every `--describe` in two environments
(`tmp/n897-describe-diff.sh`) was written and NOT run: the shared lock was held by an orphaned test.

- Nineteen descriptors are a literal: no read of the conf, the environment, the docroot, the time
  or another file. `odoo.pl` and `payments.pl` call a `hooks()` that returns literals.
- One is not: `extensions/stats.pl` fills the choices of its hidden `trails` action from
  `_trail_days()`, the days that have a file in `<lazysite>/stats/trails`, under the docroot it
  inherits (`$DOCUMENT_ROOT`, as it is run with no `--docroot`). That is a directory, not a file,
  so it is added to the fingerprint (`_extension_list_state`: `trails:<mtime>`, derived the way
  stats.pl derives it). A new day's file moves the directory's mtime and the list is rebuilt then.

R1
: `action_extension_list` trusts the cache while the fingerprint holds, with no age limit.
  `_enabled` is not stored: `_with_enabled` reads it from `lazysite.conf` on every call and
  orders the list by it. The overrun handling (two-second budget, the dropped-extension log line)
  is unchanged; one addition: a build that dropped an extension is kept marked partial and trusted for 60 s, so a
  transient overrun does not stay.

R2
: t/unit/lib/327 counts the `--describe` runs: none across calls with the cache file aged ten
  minutes; none for an enable or disable in the conf (seen at once); one for a changed script;
  one each for the trails directory appearing and a new day in it; a partial list is kept 60 s, rebuilt after.

R3
: `extensions=0` already skipped the `extensions` array. It cannot skip the list: `site_capabilities`
  is the `provides` of the enabled extensions, and those are in the descriptors. What changed is
  that `action_whoami` reads the list once and hands it to `site_capabilities` (an optional
  argument; no argument reads it as before), and that the one read is the kept list, not twenty
  starts. Whether `site_capabilities` should read from the cache only is moot: with no timer it
  does, except on the first call after the cache file is absent.
