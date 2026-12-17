---
id: SM1562
title: "SM1562: the deb recommends the search index's JSON::Escape plugin"
subtitle: "lazysite-common's Depends and Recommends do not name libtemplate-plugin-json-escape-perl, which the starter's search index needs; install.pl warns when it is missing, the deb says nothing. A host without it answers /search-index with the page's raw template."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-09
raised-by: "lazysite (SM1555's build-machine run 20261209T092159Z, t/smoke/02)"
area: packaging
status-note: "SHIPPED (0.17.14): BUILT on claude/deb-install-works-on-a-clean-host: lazysite-common Recommends libtemplate-plugin-json-escape-perl, t/lint/914 fails when a package print_dep_check names is in none of Depends, Recommends or Suggests, and lazysite check warns, naming the package, on a site with search-index.md and no plugin (t/unit/tools/118)."
---

# What happens

- **The page.** `starter/search-index.md` is an `api: true` page whose body is `[% USE JSON.Escape %]` and `[% all_pages.json %]`. It needs `Template::Plugin::JSON::Escape`.
- **What names the module.** `install.pl`'s `print_dep_check` lists it as optional, with the Debian package `libtemplate-plugin-json-escape-perl`, and the install summary says when it is missing.
- **What does not.** `debian/control`: lazysite-common's Depends, Recommends and Suggests leave it out. A deb install on a host without it gets no word of it.
- **The effect, measured.** On `aidev-lzs-build-1`, which lacks the module, `t/smoke/02` asked the installed processor for `/search-index` and got 200, `Content-Type: application/json`, with the raw template as the body (see SM1563 for the status).
- **Found by.** The build image of SM1560 was assembled from lazysite-common's Depends and Recommends and missed the module for the same reason; it now installs it, and its lint 913 compares the image with `print_dep_check`.

# What is asked

1. **Recommend it.** Add `libtemplate-plugin-json-escape-perl` to lazysite-common's Recommends, beside `libarchive-zip-perl`, with a comment line in the control file's own style.
2. **Hold the two lists together.** A lint that fails when a package `print_dep_check` names is in none of lazysite-common's Depends, Recommends or Suggests.
3. **`lazysite check`.** If it does not already, it names the missing module on a site whose docroot has the search index.
