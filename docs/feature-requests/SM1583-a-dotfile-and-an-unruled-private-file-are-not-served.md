---
id: SM1583
title: "SM1583: a dotfile, and a file in the private store that no rule covers, are not served"
subtitle: "The engine serves a static file whose name or folder starts with a dot when its extension is not on the deny list, and serves a file found in the private store when no access rule covers it. Both are refused instead: a dot path everywhere, in the engine and in the web server templates, and a private-store file unless a rule covers it."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-15
raised-by: "the owner, 15 December 2026, from an external report against the 0.17.2 Docker install (RI-004), whose follow-up noticed both once statics were served"
area: engine
status-note: "SHIPPED (0.17.16) - all four points built. The engine and the one-rule front door refuse a dot path (404, /.well-known/ excepted); the cgi and fcgi templates do the same; an unruled private-store file or page is refused and logged, and lazysite check lists it. Tests: t/unit/processor/74, t/unit/lib/21, t/integration/847, t/integration/237, t/tools/04."
---

# What happens

`_serve_content_static` (`lazysite-processor/pipeline.pm:700`) refuses a file by extension (`%STATIC_DENY`, `pipeline.pm:511`: `md`, `env`, `key`, `conf`, `htaccess` and others), a file outside the content root and the private store, and a file inside the engine tree. Two cases pass:

1. **A dot path.** A file whose name or any folder of whose path starts with a dot, and whose extension is not on the list, is served: `/.hidden.json`, and anything under a `.git/` or `.well-known`-style folder an operator did not mean to publish. None of the web server templates (`installers/apache/*.example`, `installers/nginx/*.example`) refuses dot paths either, so the layouts where the web server serves files directly behave the same.
2. **A private-store file with no rule.** `_content_abs` (`lazysite-processor/acl.pm:399`) looks for the file in the private store (`<docroot>-lazysite-private/`) as well as in the docroot, and the only gate after that is `_acl_refused`. A file in the private store that no rule covers, for example one copied there by hand, is therefore served to anyone at its docroot URL. Files reach the store when a rule makes them private, so a file there with no rule is an anomaly, and the engine treats it as public.

# What is asked

1. **A dot path is refused** by the engine on the request path and on the resolved path (as SM795 and SM797 check both), unless it is under `/.well-known/`, which is served as now. The answer is the site's 404.
2. **The web server templates refuse dot paths too**, with the same `/.well-known/` exception, so every layout gives the same answer.
3. **A private-store file with no rule covering it is refused**, closed by default (a rule covers it only if it governs reading, a read list or a draft flag as SM1068 defines it; a write-only rule covers nothing - owner, 17 December 2026; an owner-only rule, an owner and no write list, covers - owner, 18 December 2026, n1014), and the refusal is logged as a store anomaly naming the path. `lazysite check` lists such files with the remedy (add a rule, or move the file back to the docroot). The same holds for a page rendered from the store.
4. **Tests:** a dot file and a file under a dot folder, each with a served extension, refused through the processor and the one-rule front door; `/.well-known/` still served; a private-store file with no rule refused and named by `lazysite check`; one with a rule served to the allowed caller as now.

Ruling 370 holds: engine and installer templates only, no new hook. Built after 0.17.14.
