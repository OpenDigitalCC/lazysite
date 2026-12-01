---
id: SM1539
title: "SM1539: an upload over the size limit gets the engine's JSON refusal, not the front's 502 page"
subtitle: "On edge 0.17.10 a 12 MB upload against the 10 MB default limit came back as nginx's HTML 502, and the Files page showed a JSON parse error instead of the limit."
brand: plain
standard-margins: true
status: shipped
raised: 2026-12-01
raised-by: "the developer agent, from a united.explore editor's report and the sites agent's reproduction on edge (2026-12-01); ruled by the release manager (ruling 351)"
area: manager
status-note: "SHIPPED (0.17.11): BUILT on claude/n951-sm1539 (0.17.11, pending). The `file-upload` gate reads and drops the body before its JSON `too-large` refusal (names manager_upload_max_mb); the relay's body-cap 413 to the manager API is JSON; the Files page names a non-JSON reply as a refusal by the server. t/integration/836, 837, t/unit/manager/993."
---

# What was seen

An editor on united.explore uploading a 38.4 MB .mp4 through Files got "Upload error: Unexpected token '<',
"<!doctype "... is not valid JSON". On edge (0.17.10, where `/cgi-bin` still ran as CGI under Apache behind
Hestia's nginx) the same was reproduced with dummy blobs posted to `file-upload` as the Files page does:

```datatable
columns: Size | Status | Time | Reply
widths: 2cm | 1.5cm | 1.5cm | X
---
9 MB | 200 | 2.4 s | application/json: saved
12 MB | 502 | 0.8 s | text/html from nginx: the Hestia "Internal Server Error" page
38.4 MB | 502 | 1.4 s | the same page
```

The 502 came back faster than the 9 MB success: the request was refused before its body was read, and the
connection was dropped.

# What was found

The manager API's `file-upload` size gate (SM019, `lazysite-manager-api.pl`) compares CONTENT_LENGTH with
`manager_upload_max_mb` and answers `too-large` (413) before the body is read, then exits. Under a web
server's CGI handler the server is still writing the body into the script's stdin; the script has gone, the
write fails, and the proxy in front answers with its own 502 page. That is the 0.17.10 path and the plain CGI
path of any non-pooled site.

On 0.17.11 the manager API runs in the pool behind the front door (SM1534). There the relay reads the body
before it forks the API, and the FastCGI library discards what a request leaves unread, so an over-limit
upload within the front's cap already reached the JSON refusal with the proxy reading a whole answer. Two things
on that path were still wrong: the refusal did not name the setting, and the relay's own body cap
(`front_max_body_mb`, 64 MB or the upload limit if higher) answered a request to the manager API with a
text/plain 413, which the Files page read as a parse error.

# What is asked

R1
: An upload over `manager_upload_max_mb` and within the front's own cap gets the engine's JSON `too-large`
  refusal, status 413, naming the limit and `manager_upload_max_mb`.

R2
: Where the gate answers before the body is read (the plain CGI path), it first reads and discards the body, in
  chunks that keep nothing, bounded in size (the larger of 64 MB and the limit) and in time (20 seconds).

R3
: A body over the pool's own cap, in a request to the manager API, gets a JSON `too-large` refusal naming the
  cap and `front_max_body_mb`. Every other surface keeps its plain 413.

R4
: The Files page shows a reply to an upload that is not JSON as its HTTP status and "the upload was refused by
  the server (size limit?)", not a JSON parse error.

# What a build must keep true

- The gate's check, log line and 413 status are unchanged; no byte of a refused body is parsed or kept.
- A body inside the limit is saved exactly as before.
- Tests, each failing on main: t/integration/836 (a real pool with its front door, read as a proxy reads it),
  t/integration/837 (the CGI path, the server's write of the body must not break), t/unit/manager/993 (the
  page script, in node).

Filed by the lazysite developer agent.
