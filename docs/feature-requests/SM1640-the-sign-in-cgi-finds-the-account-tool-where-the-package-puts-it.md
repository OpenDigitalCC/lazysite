---
id: SM1640
title: "SM1640: the sign-in CGI finds the account tool where the package puts it"
subtitle: "On the package and image layout the sign-in CGI never found tools/lazysite-users.pl, so a password-reset request and a claim redemption failed with nothing recorded. Four copies of the lookup had drifted; there is one rule now. The reset mail carried no Date header."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - One rule finds the account tool (Lazysite::Paths::find_users_tool) for the sign-in CGI, OAuth, MCP and the manager API, and it covers tools/ beside the script. A missing or unreadable tool is logged with the candidates tried, and forgot and claim audit a fail row. Every mail carries a Date header. Tests: integration/1640, unit/forms/1640, lint/1035."
raised: 2026-12-23
raised-by: "the lazysite testing agent, edge test of 0.17.21, 23 December 2026"
area: auth
---

# What happened

In the 0.17.21 container, on a site with Form SMTP listed and its SMTP settings in place:

- `POST /cgi-bin/lazysite-auth.pl?action=forgot` for an account with an address answered 302 `/login?reset=1` and did nothing else: no claim made, no mail, no audit row, no log line.
- `POST ...?action=claim` with a valid unused claim answered 302 `/claim?u=NAME&error=1`, and the log said "claim redeem failed".
- Run by hand as the site's user with `LAZYSITE_USERS_TOOL=/usr/share/lazysite/tools/lazysite-users.pl` set, both worked: the claim was issued, the mail sent and the audit row written; the claim redeemed once and was refused the second time.

Two smaller points from the same report: a reset request that stops at the account tool left no trace anywhere, and the reset mail had no `Date` header.

# Cause

`_users_tool_path` in lazysite-auth.pl tried `$ENV{LAZYSITE_USERS_TOOL}`, then `dirname($0)/../tools/lazysite-users.pl`, then `$DOCROOT/../tools/lazysite-users.pl`. In the image and the Debian package the CGI is `/usr/share/lazysite/lazysite-auth.pl` and the tool is `/usr/share/lazysite/tools/lazysite-users.pl`: the tool is in `tools/` beside the script, which none of the three covers. `users_tool_api` returned undef, and `_forgot_dispatch` and the claim action carried on as if the tool had refused.

Four surfaces ran the tool, each with its own list:

| Surface | Candidates before |
|---|---|
| lazysite-auth.pl | the variable, `<dir of $0>/../tools`, `<docroot>/../tools` |
| lazysite-oauth.pl | the variable, `<real dir>/tools`, `<real dir>/../tools`, `<docroot>/../tools` |
| lazysite-mcp.pl | the same four as OAuth |
| Lazysite::Manager::Common (`_tool_path`) | the variable, `<dir of $0>/../tools`, `<dir of $0>/tools`, `<docroot>/../tools` |

Only the sign-in CGI lacked the tool's own directory.

# What was changed

1. **One rule.** `Lazysite::Paths::users_tool_candidates` and `find_users_tool` hold it, beside `find_processor`, which already answers the same question for the processor. The candidates, in order: `LAZYSITE_USERS_TOOL`; `tools/` and `../tools` beside the script's real directory (`Cwd::abs_path`, as `processor_candidates` reads it); the same two beside the directory the script was started through, when that differs (a symlinked cgi-bin entry); the docroot's `../tools`. The first that is a file wins. lazysite-auth.pl, lazysite-oauth.pl, lazysite-mcp.pl and Manager::Common ask it and carry no list. A shared sub fits all four because each already loads Lazysite::Paths; the module-path rule of SM1078 is a different case, since it is what finds the modules. t/lint/1035 holds the four to it, in the way t/lint/258 holds the processor lookup.
   - Layouts covered: the repository run in place (`tools/` beside the script), the tarball and `install.pl` installs (the docroot's `../tools`, whatever `--cgibin` was), the Debian package and the image (`tools/` beside the CGI), and a symlinked cgi-bin entry.
   - Order: where both `tools/` beside the script and `../tools` exist, `tools/` is now tried first (as OAuth and MCP did); the manager API's module tried `../tools` first.
2. **A tool that is not found or not read is said.** `users_tool_api` writes one ERROR log line naming the action and every candidate tried (paths only), or that the tool could not be run, or that its answer could not be read. `forgot` audits a `fail` row, "reset link not issued - <fixed reason>", and logs a WARN; `claim` puts the same fixed reason in its existing `fail` row. The reasons are fixed phrases: no address and nothing the visitor typed beyond the account name those rows already carry. The visitor's answer is unchanged. The other callers of `users_tool_api` got the same: token exchange and token rotation audit a `fail` row when the cause is the tool, and a second-factor refusal says so in its row. OAuth, MCP and the manager API log the same line when they cannot find the tool.
3. **A Date header.** extensions/form-smtp.pl writes `Date:` in both of its writers (the sendmail pipe and the Net::SMTP DATA), for a form's mail and a composed message alike, in UTC with a numeric zone and with day and month names written out rather than taken from the locale. The closed header list of a composed message does not allow a `Date`, so a message carries one. No existing test pinned the header list.

# Tests

- t/integration/1640: the package layout in a scratch tree (the CGI and `tools/` in one directory, the docroot elsewhere, no `LAZYSITE_USERS_TOOL`): `forgot` issues and mails a claim, `claim` redeems once and is refused the second time; the four surfaces resolve the tool there, as does a symlinked entry; with `tools/` absent `forgot` answers as before and the log line and the audit row are there. It fails on main.
- t/unit/forms/1640: the Date header on both writers, for a form mail and a composed message, exactly one, RFC 5322 form, not locale-dependent.
- t/lint/1035: the four surfaces ask the one rule and build no path of their own.

# From the independent review

- No candidate is new to all four surfaces: each was already trusted by at least one of them, so the set of places a tool may run from is no wider than before. Where the package or image holds the tool, its copy comes before a site-writable `tools/`.
- Fixed after the review: a script named without a directory made `./tools` a candidate, so the result depended on the working directory. Only absolute directories are candidates now. No shipped front end starts a CGI by a relative name.
- Left as it is: on a site where the tool cannot be found, each anonymous OAuth authorise request now writes one log line, with no rate limit in front of that CGI. The sign-in CGI's lines are behind its rate limit.
- Left as it is: a refused reset and a refused token rotation now leave an audit row on a site where the tool answers normally. The visitor's answer is unchanged.
- Lint 1035 reads the four surfaces only; a fifth file building its own path would pass it.
- The fix after the review was not reviewed again.

# Not done

- No change to the visitor's answer to `forgot` or `claim`, on purpose: the operator's side only.
- The image and package were not rebuilt or run; the layout was reproduced in a scratch tree.
- No `Message-ID` is added by this script; only the `Date` was in the report.
- `Manager::Common::_tool_path` (the generic resolver, still exported and covered by t/unit/manager/98) is unchanged; only the account tool moved to the one rule.
