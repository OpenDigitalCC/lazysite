---
id: SM1673
title: "SM1673: a form's time token is bound to no form or page, and the form handler answers with its extension switched off"
subtitle: "The token a page carries proves only a time, so a token taken from any public page is accepted for any form's name, a form on a gated page included; and the handler, run by name, does not ask whether its extension is enabled."
brand: plain
standard-margins: true
status: shipped
status-note: "SHIPPED (next release) - ruled 28 December 2026. The token is bound to the form name and the page, old tokens are taken for one window after the first run, and the handler answers not found when its extension is not listed. The installer lists it once, on install and on the first upgrade, like the login rate limiter; an operator who removes the line has switched forms off."
raised: 2026-12-28
raised-by: "the lazysite dev agent, from the security read of SM1662 step 4"
area: forms
---

# What was seen

Two things about `extensions/form-handler.pl`, each seen by posting to it directly as a visitor with no account. Neither was changed or made reachable by SM1662; its form tool is narrower than a direct POST, since it must load the form's page first.

1. **The time token names no form and no page.** `_tk` is an HMAC of `_ts` under the site's form secret (`check_timestamp`). A token taken from one public page was accepted for another form's name. So a form that sits only on a page behind a sign-in, a payment or an address rule can be submitted by anyone who knows its name, with a token from any public page that holds a form. The handler's other checks (validation, the rate limit, spam assessment, the confirmation hold) still apply.
2. **The handler answers with its extension switched off.** With the form-handler extension disabled in the registry, a POST to the handler program was accepted and stored. The handler does not read the registry, and the installer links it into `cgi-bin` by name. This was seen by running the handler as a program; it was not checked behind a real web server.

# What is not known

- Whether any live site relies on a page's gate to limit who may submit a form.
- Whether a web server configuration in use stops the second case.

# What is asked

A ruling on each:

1. Whether the token should be bound to the form's name (and perhaps the page), so a token is good only for the form it was issued with; and whether a form on a gated page should need the page's gate to be met at submission.
2. Whether a disabled form-handler extension should refuse a POST.

# Ruled

The owner ruled on 28 December 2026: "Fix both". The token is bound to the form name and the page, and tokens of the old kind are accepted for the two-hour window after an upgrade. The handler refuses when its extension is off.

Asked afterwards, on the same day, how "off" is to be told (no site lists the form handler, see "Built"), the owner ruled: "List it on install and upgrade". The installer adds `extensions/form-handler.pl` to `lazysite.conf` once, on install and on the first upgrade, exactly as it does for `login-rate-limit.pl`; after that an operator who removes the line has switched forms off, and the handler answers not found before it reads the body.

# Built

Both ends of the token are in `extensions/form-handler.pl` and `lazysite-processor/output.pm`, and a test holds that they agree (`t/unit/forms/1690`).

- **The token.** `_tk` is an HMAC under the site's form secret over `lazysite-form-token`, a NUL, `v2` and a NUL, then three values (the stamp, the form's name, the page), each as a four byte big-endian length and its bytes (`pack 'N/a*'`). The length comes first, so where a value ends is fixed by the message and not by what it holds: form `ab` on page `c` and form `a` on page `bc` are two messages, as are values that hold a NUL. The message starts with a letter and the old kind's was digits only, so no message of one kind is a message of the other. Text is taken as UTF-8 bytes on both sides. The handler compares in constant time against the `_form` (as it cleans it, letters, digits, `_` and `-`) and the `_page` it received.
- **Where it is made.** One place, `output_page` in `lazysite-processor/output.pm` (`_form_token`), which already made the stamp and token per response. It reads each form's name and page from the four hidden fields the engine wrote (in their fixed order), as the browser reads them (the entities of an attribute value unescaped, `_form_attr_text`), and binds the token to them; a token placeholder not in that shape becomes empty and is refused. `extensions/publictools/lib/Lazysite/Publictools/Actions.pm` makes none: it posts the fields the rendered page gave it. No other code makes a token.
- **Old tokens for one window.** The first request the new handler reads writes `lazysite/forms/.token-binding-since`, a line holding the time, under a temporary name linked into place so two requests cannot overwrite each other, mode 0660. A token of the old kind (HMAC of the stamp alone) is accepted only when its stamp is earlier than that time, no more than the form's window before it, and only while the present time is no later than that time plus the window (7200 seconds when the window is 0, which switches the age ceiling off and must not keep an old token good for ever, nor take one of any age on a first run, when the record is written at that moment). A record that cannot be read, or written, is a fault and old tokens are refused. The new render makes none, so none can be later than the record. Old tokens stop working one window (two hours unless the form sets `timestamp_window`) after the record. Forms open in a browser across the upgrade keep working for that time, and a visitor holding an old page is not asked to reload.
- **A page cached before the upgrade.** The cache holds the page with placeholders, in the same order, and the token is made per response from the cached text, so a cached page gets bound tokens from its first response after the upgrade. Nothing is rebuilt and nothing is cleared.
- **What `_page` is used for.** The redirect back of a post without JavaScript (the value is checked to be a same-site absolute path, as before and now more strictly, see SM1676, and is read before the token is checked, so a refused request is still sent back to the path it named), and the page held with a confirmation request, which is written to the consent record when the visitor confirms (the page they posted from). Neither reads it for access. For an accepted submission it is now the page whose render made the token, so a token made on one page cannot put another page's path into that record.
- **Off means off.** The installer lists `extensions/form-handler.pl` once (the once-step `form-handler-on`, beside `login-rate-limit-on`, run in every mode: provision, upgrade and reinstall) and `starter/lazysite.conf.example` lists it. The handler reads `extensions:` in `lazysite.conf` as the engine does (an entry `extensions/form-handler.pl` under the header, the list ending at the first line not beginning with a space) and, when it is not listed, answers every request, the confirmation link included, `404 Not Found` with a plain text body, before it reads the body, the query string or any form configuration, and changes nothing. The engine's own answer for a path that does not exist is a rendered page of the site, which a program with no layout cannot give simply, so the plain 404 is used. `publictools_submit_form`, with the handler off, answers as an absent page (`not-found`, the same answer as a page that does not exist) and runs nothing. The manager's Extensions page lists the form handler as "Form Handler", shown on or off by the same line, and switches it as it does any extension.
- **Tests.** `t/unit/forms/1690` (red first, then green): the render's token is the handler's own, for its form and page, from the cache as well; a token for form F on page A is accepted for F on A and refused for form G, for F on page B and with no page; an old-kind token with a stamp before the record is accepted, at or after it refused, with the record unreadable or not a time refused (the new kind still works); the first run writes the record once and a second leaves it alone. `t/unit/forms/1691`: a hand-written form whose name holds an entity is signed for the name the browser posts, and an old token ends with the record plus the form's window, a window of 0 included. `t/unit/forms/1693`: with the line the handler works; without it, with no conf, with another extension listed or the name only in a comment, a POST and the confirmation link are answered 404 and nothing is stored, rate counted or recorded; the manager lists and switches it. `t/tools/03-install-pl.t`: listed once on install and on the first upgrade, a removed line stays removed at the next upgrade. `t/unit/extensions/1678`: with the handler off, a listed form answers as an absent page and no POST is made. The existing form tests list the handler through `TestHelper::list_form_handler` before they run it. `t/unit/manager/139`, `t/unit/forms/15`, `16` and `67` make the new kind of token, because they probe the check with stamps of right now. Sabotages seen red and restored byte for byte: the token checked against the stamp alone; the form name left out of the message; old-kind tokens always accepted; the end of an old token's life taken out; the entity left in the form's name; the check for the extension taken out.

# What an operator sees on upgrade

The upgrade summary says `conf: switched on the form handler extension (SM1673)` once, for a site whose conf did not list it, and the conf gains the line `extensions/form-handler.pl` under `extensions:`. Forms go on working. The Extensions page shows Form Handler on. Removing the line there, or by hand, switches the site's forms off (a POST is answered not found), and no later upgrade puts it back. A conf the installer cannot write gives a `FORMS:` warning in the summary, and that site's forms answer not found until the extension is switched on in the manager.

Paths by which the limiter is listed, and the form handler with it: `install.pl` in every mode, which provision, upgrade and reinstall of the Hestia deploy script, the container's entry point and the `lazysite` verbs all run. A full restore (`--restore-full`, also `lazysite backups --restore-full`) did not run the one-time steps, so a full backup from before this change came back with the new handler, no line and no record, and every form answered not found with nothing said; it now runs all of them as an upgrade does (`run_once_steps`, shared with the upgrade), so a backup without the record is listed on restore and one that records the step and lacks the line stays off. A plain `--restore` lays back the tracked files and the install state, not `lazysite.conf` (the site's own), so the conf keeps its line and the state loses the record; the next upgrade finds the line and records the step, and no outage results (`t/tools/03-install-pl.t`). Path that still does not list it: `installers/hestia/install-hestia.sh`, the older script that lays a site without `install.pl` (it names the retired `lazysite-form-handler.pl` and is not reached by an upgrade).

# Seen and left

- **The splice ended no line (found by the second verifier).** `enable_extension_in_conf` put the new entry after the last list entry without ending that entry's line, so a conf whose list ended with no final newline became `  - extensions/login-rate-limit.pl  - extensions/form-handler.pl` (one bogus entry: the limiter and the forms both off) and a bare `extensions:` as the last line became `extensions:  - extensions/form-handler.pl`; the upgrade said "switched on" and exited 0. It now ends that line first, in the file's own line end (CRLF when the file uses it), and reads the conf back with the engine's own reading, reporting a failure, not success, when the entry is not listed. `t/tools/03-install-pl.t` holds four shapes red first, then green. The read-back's failure branch has no test of its own (no conf was found that the splice writes and the engine does not read).
- **A full restore ran no once-step (found by the second verifier).** Built as above.
- **A first run with a window of 0 took an old token of any age (the verifier's observation, so).** The record is written at the first request, so every old stamp was "before" it and the age ceiling being off let it stand for 7200 seconds. The same window now also bounds the stamp's age at the record. `t/unit/forms/1691`, red first.
- **Rig and tests.** `tools/lib/InstallRig.pm` lists the form handler in the conf it writes (the soak and the bench surfaces post to it); neither was run. Four tests that ran the handler on a site not listing it list it now (`t/integration/289`, `t/tools/712`, `t/unit/manager/200`, `t/unit/users/49`), and 289 gains a case for the handler being off.
- The page's own gate is not asked at submission. The token is made only in a response to a request for that page, so a gated page's form needs the gate met to get one, but a visitor who holds one can hand it to another until the window ends.
- A visitor on a page whose address the server rewrites (the value of `REDIRECT_URL` at the render) carries that address; the handler checks the value it was sent, not the address the browser is on.
- A token is still good for as many posts as the form's rate limit allows inside its window; binding it to the form and page does not make it single-use.
- The verifier's report that a form named `a&amp;b` renders signed as `aampb` while the browser posts `a&b` does not reproduce for a form the engine writes: the front matter reader keeps only letters, digits, `_` and `-` of `form:`, so the name in the page is already `aampb` and is posted and signed as that. An entity reaches the page's `_form` only in a form written by hand with the engine's placeholders; the render now reads it as the browser does, and `t/unit/forms/1691` holds that.
- A page at an address with an apostrophe (`/a'b`) gave no form fields because the engine answers `404` for that address whether or not the page has a form (a page with plain text at the same name answers `404` too); that is the engine's reading of the address, which this change does not touch.
- `lazysite check` names a site whose login rate limit extension is not listed; it does not yet name one whose form handler is not.
- The not-found answer of the handler is a plain 404, not the site's own 404 page.


# Related

- SM1662: the public tool set; step 4's section records these under "Seen and left".
- SM501, SM888: the token's window and its shown refusals.
