---
id: SM1563
title: "SM1563: an api: page with a template error is not answered 200"
subtitle: "On a template error the processor serves the page's raw body and logs an ERROR. For an api: page that is a 200 with a JSON content type and a body of template source, which a client cannot tell from an answer."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "lazysite (SM1555's build-machine run 20261209T092159Z, t/smoke/02)"
area: processor
---

# What happens

- **The fallback.** `lazysite-processor/render.pm`, `_tt_process_protected`: when `$tt->process` fails, it logs `template error, using raw content` and uses the unprocessed body. For an ordinary page that is deliberate: the reader sees the text, the log names the fault.
- **On an api: page.** The same fallback answers 200 with the page's content type. Measured on `aidev-lzs-build-1` (no `Template::Plugin::JSON::Escape`, SM1562): `/search-index` answered `Status: 200`, `Content-Type: application/json`, body `[% USE JSON.Escape %]` / `[% all_pages.json %]`.
- **Why it matters.** An api: page is read by a program. A 200 says the answer is good; a JSON client then fails on the parse, or a lenient one keeps the text. A cache or a site search keeps the wrong answer as if it were right.

# What is asked

1. **Reproduce.** An `api: true` page whose template fails (a plugin that cannot load, a directive that dies) is answered 200 with its source.
2. **Fix.** An api: page with a template error answers 500 with a short body in its content type (for JSON, an object naming that the page failed, without the template text or the error's detail), and the ERROR log line stays as it is. Ordinary pages keep the raw-body fallback.
3. **Tests.** One api: page with a failing plugin: 500, the body parses, no template source in it, the log line written. One ordinary page with the same fault: unchanged.
4. **Docs.** The api: page section says what a template error answers.
