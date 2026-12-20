# Changelog - remap

## 1.0.0

- First release as a module under core API 1.0. Behaviour unchanged from the
  `extensions/remap.pl` extension (SM802): same rules file, same actions, same
  manager page, same access-log field.
- One rules parser: the render path's marked copy
  (`lazysite-processor/remap.pm`) and the lint that held it equal
  (`t/lint/129`) are retired with the copy.
- Parse errors are worded through `i18n/en.json`.
- No storage migration: the module's namespace directory is the existing
  `lazysite/remap/`.
- Spec draft 2: the request view core hands the module has core's token
  parameters removed from `query_string` (MODULE-SPEC 8.2), so a redirect no
  longer forwards a claim, reset or OAuth token to another host. Every other
  query parameter is kept as before. The unmatched handler returns
  `$ctx->decline` instead of `undef` (MODULE-SPEC 6.1).
