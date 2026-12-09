---
id: SM1554
title: "SM1554: every shipped program answers when it is run as deployed"
subtitle: "SM1551 part 1: install into a scratch root, run each shipped CGI as the web server does and each tool in its plain form, and fetch a page, a static file and an API answer."
brand: plain
standard-margins: true
status: candidate
raised: 2026-12-09
raised-by: "the release manager, 9 December 2026 (chat): break SM1551 into sub-tasks"
area: tests
parent: SM1551
---

# Why

- **What n981 showed.** `lazysite-odoo.pl` refused every API.batch in the field, because a file-scope assignment sat below the line that runs `main()`. Every test loaded the file with `require`, so none ran it as the CGI does. t/integration/846 now covers that one endpoint, and t/lint/675 covers that one pattern.
- **What is still open.** No test runs every shipped program the way it is deployed.

# What is asked

1. **One smoke test.** It installs the checkout into a scratch root with `install.pl`, the way a release is installed, and then:
   - runs each top-level CGI (`lazysite-*.pl`) as a child process with a CGI environment, as the web server does, and checks its status line and body;
   - runs each shipped tool in its plain form (`--help`, or no arguments where that is a refusal), and checks its exit status and that it prints something.
2. **The three answers.** Through the installed processor, it fetches a page, a static file and an API answer.
3. **Shipped list.** The list of programs comes from what the install shipped (the release manifest), not from a list kept in the test. A new program is covered without an edit.
4. **Cost.** It is light enough for ai-dev, and it runs in the ordinary suite and in build-run.
