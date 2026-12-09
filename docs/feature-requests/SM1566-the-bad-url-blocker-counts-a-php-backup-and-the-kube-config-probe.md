---
id: SM1566
title: "SM1566: the bad-URL blocker counts a .php backup and the .kube/config probe"
subtitle: "On the 0.17.3 edge walk, 13 requests to /wp-config.php.bak and 12 to /.kube/config were never counted, while /.env.bak was counted and blocked at 10. Today's matcher does not match the first at all, and does match the second, so its miss on edge is still unexplained."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "sites agent, inbox 2026-11-27-results-0173-0172-edge.md (0.17.3 T4); filed on the owner's instruction of 9 December 2026"
area: bad-url-blocker
---

# What happens

- **On edge, 0.17.3 (T4 of the 0.17.3 test plan).**
  - 13 requests to `/wp-config.php.bak` all answered 404; 12 requests to `/.kube/config` all answered 404. Afterwards `list_bad_url_blocks` answered "not blocked" for the address.
  - Control: 12 requests to `/.env.bak` answered 404 seven times, then 403, and the address was "blocked by the bad-URL counter: 10 probe hits, the last on /.env.bak".
  - `bad_url_threshold` was the default. The same two paths were reported as not counted on 0.17.1.
- **On main today (9 December 2026)**, `Lazysite::BadUrl::is_bad_url` with no extras and nothing switched off answers:
  - `/wp-config.php.bak`: not counted. The `.php` rule needs the path to end there or be followed by `?` or `/`, and `wp-config` is in no rule.
  - `/.kube/config`: counted (the dot-directory rule, SM1444).
  - `/.env.bak` and `/wp-config.php`: counted.
- So `/wp-config.php.bak` is a gap in the patterns. `/.kube/config` matches today, and its miss on edge has another cause, which is not known: the edge site's version or config, `site_has_file`, or an exemption.

# What is asked

1. **Count backups of a PHP file.** A `.php` followed by a backup suffix (`.bak`, `.old`, `.orig`, `.save`, `~`, `.swp`) is a probe on a site that serves no PHP. Name `wp-config` too. A site that really has such a file still wins (`site_has_file`).
2. **Find why `/.kube/config` was not counted on edge.** Reproduce it with the 0.17.3 code and the edge site's settings, then with main. Fix it if it is still there, or record the cause if it was the edge site.
3. **Tests.** Each path above is counted, a site file of the same name is not, and the `.php` rule still leaves a path like `/page.phpx` alone.
4. **Recheck on edge** in the next test plan, with the same two paths and the `/.env.bak` control.
