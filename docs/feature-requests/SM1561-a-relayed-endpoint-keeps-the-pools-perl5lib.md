---
id: SM1561
title: "SM1561: a relayed endpoint keeps the pool's PERL5LIB"
subtitle: "BOOM Lab, 0.17.13 container: the pool relays the Odoo endpoint as a fresh perl whose environment is the FastCGI request's alone, so a site's odoo_packs on PERL5LIB are lost and its own operations are refused. The dev server passes PERL5LIB; the pool does not."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "odoo (BOOM Lab), inbox 2026-12-09-from-odoo-pool-endpoint-loses-perl5lib.md"
area: pool
---

# What happens

- **The site.** It lists extra operation namespaces in `odoo_packs` (for example `Acme::Ops::Orders`). Their modules live in a folder given to the container as `PERL5LIB`.
- **What keeps it.** The processes the supervisor starts (oomd, the warm-fork parent) inherit `PERL5LIB`.
- **What loses it.** The pool's worker relays the Odoo endpoint (`lazysite-front.pl`, `exec {$^X} $^X, $target`, lines 139 and 142; the pool's side in `lazysite-processor/front-door.pm`). The endpoint then runs as a fresh perl whose environment is the FastCGI request's parameters alone, so `PERL5LIB` is gone.
- **The effect.** The endpoint's in-process registry (`registry()`, and the `binding_class` re-check when a stored declaration's stamp no longer fits, for example after an OOM upgrade) knows none of the site's operations.
  - Every such call is refused `no-operation`: "known: account.*, core.*, ...", with none of the site's.
  - The same registry, built with the variable set, finds them.
  - A page whose "who am I" call is such an operation shows the person signed out straight after a good sign-in.
- **Why the dev server differs.** It passes `PERL5LIB` to a relayed CGI as a FastCGI parameter. The pool path does not, so a site that works on the dev server fails in the container.

# What is asked

1. **Reproduce.** On the pool path, with `PERL5LIB` set in the pool's environment and an `odoo_packs` namespace only there, an operation of that namespace is refused. Through the dev server it is accepted.
2. **Fix, one of BOOM Lab's options:**
   - the relay passes the pool's own `PERL5LIB` (and `SSL_CERT_FILE`) to a relayed CGI, as the dev server does;
   - or the relay keeps the pool's `@INC` additions (`exec $^X (map { "-I$_" } @extra_inc) $target`).

   The relay must still not pass a request's own parameters as a library path. Only the pool's environment counts, never a header.
3. **Docs.** Say where `odoo_packs` namespaces must be found. Say that `odoo_pack_dirs` takes OOM packs (`pack.yaml`), not plain namespace folders.

# Meanwhile

BOOM Lab bind-mounts the folder read-only over `/usr/local/lib/site_perl`, which is in every perl's default `@INC` and empty in the image. With that in place, sign-in works. Nothing on their side needs changing.
