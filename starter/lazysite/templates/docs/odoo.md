---
title: The Odoo extension
subtitle: Pages, forms, the schedule and agents run named Odoo operations through a connection user whose rights are set in Odoo.
register:
  - sitemap.xml
---

## Overview

The Odoo extension lets a site run **named operations** against one Odoo
instance. An operation - list products, add a line to a basket - comes from an
operation pack in OOM (`libodoo-oom-perl`). Lazysite names the operation, binds
its parameters, renders the report it returns, and presents a plan when the
operation changes data. Model names, field names and Odoo's call shapes stay in
the pack; lazysite's code holds none of them.

Every call runs through one function in the engine, which asks, in order:

1. may this caller run this binding here - the mode, the callers, the domain;
2. is the extension enabled;
3. is OOM installed and new enough;
4. is the connection configured;
5. is the connection user's key set;
6. does the operation exist, and does the binding fit what it declares;
7. are the parameters the request sent ones the binding takes, of the declared
   type;
8. is the call within the binding's rate caps.

Only then is Odoo called. Every outcome, including every refusal, is one line
in the call record.

## What it needs

- **OOM 0.03 or newer**, installed as the `libodoo-oom-perl` package (the Perl
  module `Odoo::Ops`). With OOM missing or older, every call is refused with a
  message naming the package and the version found; nothing is sent.
- **The extension enabled** on the Extensions page. It is installed disabled.
  While it is disabled the page endpoint answers `403` (`disabled`) and no
  binding runs. Its configuration can be edited while it is disabled.
- **The Status button** on the Extensions page reports whether OOM is present
  and whether the connection is configured. It changes nothing and never shows
  the key.

## The connection

One connection per site, in `lazysite/odoo.conf`, edited on the Extensions
page:

`odoo_url`
: The Odoo address. `https://` to any host. Plain `http://` only to this host
  (`localhost`, a `127.` address or `[::1]`). Plain `http://` to a private (RFC1918)
  address is refused; reach an internal Odoo over `https://` to its private
  name. A user name or password in the URL is refused.

`odoo_db`
: The database name on that instance.

`odoo_login`
: The **connection user**: a site-level Odoo account. Its rights are set in
  Odoo, by whoever administers Odoo. Lazysite grants it nothing and narrows
  nothing Odoo allows it.

`odoo_ca_file`
: Optional. The full path of a PEM file holding the certificate authority that
  signed your Odoo's certificate, for an Odoo behind a private authority - the usual
  case for an internal Odoo reached over `https://` to its private name. It must
  be a file this process can read, or the connection is refused by name. It is
  the CA bundle for the connection to Odoo only: lazysite hands it to OOM for the
  clients it builds for Odoo, and sets no variable in the server's environment, so
  every other connection the server makes keeps the system certificate store.
  Verification stays on.

`odoo_service_login` and `odoo_service_key_file`
: Optional, and set together or not at all. The **service user** of an operation that
  **acts for a person**: a second Odoo login, with the full path of the file that holds
  its API key. OOM uses it only for an operation that declares it acts for a person, and
  only for what that person's own Odoo rights do not allow (every `shop.*` operation, the
  reads included, `pay.payable` and `pay.settle`, which the payments hand-off runs as this
  login alone, for no person; without it OOM refuses them
  `no-service-credential`, browsing the shop as the visitor too); the person is always the one signed in, taken from
  their own session and never from a parameter. Odoo's own shop does the same. A binding
  needs no setting of its own: the site has one service user, not one per binding.
  Neither set is off, which is how a site ran before. Only one set is refused when the
  connection loads, naming the one that is missing. The login must differ from
  `odoo_login`, or OOM refuses every such call as `no-person`; that too is refused when
  the connection loads, naming both settings. The key file is held to what the
  connection user's key is: a file only its owner can read (`chmod 600`), owned by the
  user the site runs as, and outside the docroot, or inside the site's `lazysite/` directory, which every front denies (best in `lazysite/odoo/keys/`, where the connection's own key is); any other path that resolves under the docroot is refused, naming the setting and the docroot. Only its path is a setting; the key is never in a setting, a
  log, an error, a report or an answer. **The service user is never an
  administrator.** In Odoo, give it Sales User, Contact Creation and Billing, and, for
  `pay.settle`, the group that may read the payment providers (see
  [Card payments](/docs/card-payments)). lazysite cannot see Odoo's groups, so keeping
  it to those is the person who administers Odoo's job. `lazysite check` reports, when
  these are set, that both are there, that the key file's mode is right and that the
  login differs from `odoo_login`; it never signs in. With the daemon on, the same login
  and key file are one of `oomd`'s credentials (the label `service`) and the daemon is
  told it acts as that; without it, lazysite writes an owner-only config of the
  service login beside the daemon's own, under `lazysite/odoo/`, never under the
  docroot.

`odoo_identity_ttl`
: Seconds a page may show who a signed-in person is in Odoo before it is
  asked of Odoo again. 60 to 86400, default 900. Presentation only.

`odoo_daemon`
: `off` (the default), `on` or `required`. **Set it `on` for any Odoo call a person
  waits for.** It turns on `oomd`, a resident OOM that lazysited runs for the site
  (the daemon extension must be enabled, and the `odoo-oom-tools` package installed).
  A call that goes through it takes tens of milliseconds instead of most of a second,
  and `oomd` remembers what an in-process call asks Odoo again every time: who a
  signed-in person is (for 60 seconds, forgotten the moment Odoo says the session has
  ended) and the state of Odoo's field definitions. `on` falls back to the in-process
  path when `oomd` is not running; `required` refuses the call instead. On a site
  behind a pool, `lazysite check` notes it when this is `off`. A binding with
  `apply: immediate` is **one request to `oomd`** from boom 0.65, which offers
  `run-apply` (plan, approve and apply in one), and three requests (`run`,
  `approve`, `apply`) before it. Lazysite reads whether `oomd` lists the phase from
  its health once per daemon, keeps the answer beside the site's Odoo store under
  the supervisor's pid, and asks again when `oomd` restarts; `lazysite check` says
  which it is.

`odoo_daemon_workers`
: How many requests `oomd` serves at once, 1 to 64, default 4. Set it to the number
  of workers your Odoo runs.

`odoo_fields_stamp_ttl`
: Seconds a call reuses what it last learned of Odoo's field definitions before it
  asks Odoo whether they changed. 0 to 86400, default 60 (OOM's own default is 5,
  which suits a batch and not a page a person waits for). It is passed to OOM for the
  in-process path and for `oomd` alike. **The trade-off:** a field added or changed in
  Odoo (a module installed or upgraded) is seen by a page up to this many seconds
  later; 0 asks on every call. The check is read through the connection user, in
  memory, so a person's own Odoo account needs no right to Odoo's field list.

`odoo_data_cache`
: `0` or `1`; unset is off (OOM's own default). On, a binding that says
  `fixed: "max_age=60"` has its read answered from a file for up to that many
  seconds while Odoo's own change signal for the model holds, and the read does not
  reach Odoo. Off, `max_age` does nothing and every read reaches Odoo. It is passed
  to OOM for the in-process path and for `oomd` alike; `lazysite check` refuses a
  value that is not `0` or `1`. The files are kept in the site's own
  `lazysite/odoo/cache` (made `0700`; if it cannot be made the cache stays off and
  `lazysite check` says so), never in a home directory, and an entry is kept per
  Odoo address, database and login, so what one person read is never served to
  another person or to the connection user. **The trade-off:** a page can be up to `max_age`
  seconds behind a change the signal does not show.

`odoo_data_cache_max_mb`
: Most megabytes of cached data kept per login, a whole number above 0; unset is
  OOM's own 200. The oldest files go first. Used only when `odoo_data_cache` is `1`.

The five OOM cache keys are each passed to OOM, in the process and in `oomd`'s
config, only when the site sets them; an unset key is not written, so OOM's own
default applies. Each is read as `odoo_` and OOM's key name (`odoo_data_cache`, `odoo_data_cache_max_mb`,
`odoo_cache_ttl_fields_unstamped`, `odoo_cache_ttl_stamp_denied`, `odoo_cache_stamp_conf`).
A bad value is refused naming the key and its line in `lazysite/odoo.conf`. The first
two are described above; a shop wants `odoo_data_cache` when a wallboard or a catalogue
reads the same data on every refresh and a few seconds' age is fine, and
`odoo_data_cache_max_mb` when the cache must stay small on a shared disk.
`odoo_cache_ttl_fields_unstamped` and `odoo_cache_ttl_stamp_denied` need OOM 0.50: an older
`oomd` refuses a config carrying a key it does not know, and `lazysite check` says so.

`odoo_cache_ttl_fields_unstamped`
: Whole seconds, 0 to 2592000; unset is OOM's 300. How long the field
  definitions of a login that may not read `ir.model.fields` are used before they
  are fetched again. A shop whose connection login is a portal user wants it at
  `3600`, so a quiet spell does not make the next catalogue call fetch every
  model's definitions again. A field added in Odoo is seen up to this long later.

`odoo_cache_ttl_stamp_denied`
: Whole seconds, 0 to 2592000; unset is OOM's 300. How long Odoo's refusal to
  read `ir.model.fields` is remembered. A shop sets it with the key above, to the
  same value.

`odoo_cache_stamp_conf`
: The plain NAME of an ops config (letters, digits, `_` and `-`, at most 64, no
  dot, slash, `:` or `@`), never a path, a URL or a password: a value that is not a
  name is refused, and the refusal does not repeat it. lazysite resolves the name
  to `lazysite/odoo/ops/NAME.conf` in the site's own tree, the file the operator
  places there (mode `0600`) whose login may read `ir.model.fields`; OOM reads
  the schema state through it and keeps every login's definitions until the
  schema changes. A shop wants it when its connection login may not read the schema
  and a changed definition must show at once. `lazysite check` says when the
  file is not there.

`odoo_remember_device`
: Off by default. On, a person whose Odoo account has two-factor authentication is
  offered Odoo's own "don't ask again on this device" at the code step, over
  `https://` only. Odoo issues the device value and decides how long it is
  trusted; the browser keeps it in one cookie for this site (HttpOnly, Secure,
  SameSite=Strict) and lazysite stores nothing. Leave it off where a browser is
  shared: whoever is signed in is responsible for that device. Needs OOM 0.27.

`odoo_timeout`
: Seconds per call. Default 30. A call is made once; a failed call is not
  retried.

`odoo_max_kb`
: The largest answer accepted, in KB. Default 2048. A larger answer is refused
  by name.

`odoo_allow_writes`
: Off by default. While off, a write operation can produce a plan and never
  applies one (`read-only`).

`odoo_packs`
: Perl namespaces of operation packs installed beyond OOM's own, comma
  separated.
  Each namespace must be on the engine's `@INC`: the system `@INC`, or `PERL5LIB`
  given to the pool, which the pool passes to every CGI it relays (the Odoo
  endpoint among them) from its own environment and never from a request.

`odoo_pack_dirs`
: OOM pack directories, comma separated. Each pack in one is a folder
  holding a `pack.yaml`; a plain folder of Perl namespace modules is not a pack
  directory (put its parent on `PERL5LIB` and list the namespace in
  `odoo_packs`).

`odoo_display_name`
: The name a visitor or a manager is shown for Odoo, default `Odoo`: the sign-in
  dialog's labels, the `/odoo-signin` page and its button, the `/login` link to it,
  the browser helper's messages, the errors the page endpoint answers and the
  Unknown Odoo writes page all say it. Empty, they name nothing ("Sign in", "That
  sign-in was not accepted"). The extension, its page, its daemon and these
  settings keep the name Odoo. A page already cached shows the old name until it
  is next rendered.

## The connection user's key

The connection user signs in with an **API key** issued in Odoo, never a
password. The key is set and cleared over the control API or MCP, with
`manage_odoo`:

`odoo-secret-set` / `odoo_secret_set`
: Body `secret`. One line of printable characters, no spaces, at most 512.

`odoo-secret-clear` / `odoo_secret_clear`
: Removes it.

`odoo-status` / `odoo_status`
: The connection without the key, `has_secret`, OOM's state and the installed
  operations.

The key is written alone in its own file under `lazysite/odoo/keys/`, created
`0600` in a `0700` directory, and OOM refuses to read a key file group or
others can read. No action, tool or page returns it, and it is not logged.
`has_secret` is `1` (set), `0` (not set) or `null` - the file exists and this
process cannot read it, which is reported rather than treated as unset.

## Bindings

A **binding** is a handler of type `odoo` (*Run an Odoo operation* on the
Handlers page), configured with `manage_odoo` (a group holding `manage_connectors` is
given it, by the users tool and by the upgrade). `manage_odoo` alone is enough: it opens
the Handlers page and the handler and schedule actions and tools for Odoo bindings, and
for no other kind of handler. It names one operation and
says what a request may set and who may cause it:

`operation`
: The OOM operation, such as `pack.action` or `crm-page.leads`. A name is
  two or more parts joined by dots, in lower case: a letter first, then letters,
  digits and underscores, and a hyphen only between characters (OOM names a pack
  with letters, digits and hyphens, and an operation `<pack>.<operation>`).
  A leading, trailing or doubled hyphen, a capital, a space or a name with no dot
  is refused at save. Saving checks the binding against
  the operation's own declaration when OOM can be asked.

`params`
: `field=parameter`, comma separated - **the only values a request supplies**.
  Each goes into a parameter the operation declares as a plain value (`str`,
  `int` or `bool`), is checked against that type, is at most 1,000 characters
  and carries no control characters. The page endpoint refuses a field the
  binding does not map; a form drops it.

  A parameter the operation declares as **`rows`** (OOM 0.32: a list of small
  rows of plain values, such as a quotation's lines, with a `max` count) takes
  a JSON **array of flat objects** in the request's body, the field's value
  being the array itself:
  `{"binding": "quote", "params": {"lines": [{"product_id": 7, "qty": 3}]}}`.
  Before anything is sent to Odoo each row is checked against the operation's
  declaration (no more than `max` rows, only the declared keys, every required
  key present, each value of its type, no nesting) and each value passes the
  plain-value rule above, **except that a row key the operation declares with its own
  `max`** (OOM 0.38: `note => { type => 'str?', max => 5000 }`, up to 1,048,576
  characters) **may hold that many characters instead of 1,000**; a key that declares
  none keeps 1,000. Any failure refuses the whole call as `invalid`,
  naming the row number and the key (`'lines' row 2: key 'qty' must be int`).
  A form or a query string cannot carry one, since they post text.

  Two declarations are not offered to a request, and saving the binding says
  so by naming the parameter: a `rows` parameter with no `max`, and one whose
  `row` is a description rather than a list of keys (`core.make`'s
  `lines.<field>`, whose keys are known only when the change is planned). The
  operator may still fix either with `fixed:`.

`rows_max`
: Optional. A whole number that lowers the cap on a `rows` parameter for this
  binding; it cannot raise the operation's own `max`.

`file_params`
: `field=parameter`, comma separated - **the request's files** (OOM 0.34 file
  parameters). Each request file field goes into a parameter the operation
  declares as `file` (one file) or `files` (a list, at most the operation's own
  `max`, never more than 10), or into a `set.<field>` of a binary field
  (`core.make`, `core.set`; OOM checks at plan that the field is binary).
  The operations that take one: `core.attach` (`file`), `crm.attach` (`file`),
  `discuss.post` (`files`), `core.make` and `core.set` (`set.<field>`). A file is
  a different source from `params`, `fixed` and `visitor_param`, and a parameter
  has one of them. A plain `params` mapping into a file parameter is refused at
  save. The request carries a file only as a part of a multipart request (see
  *Where a binding runs*).

`file_max_kb`
: **Required when `file_params` maps a file**; a binding that maps one without it
  is refused when it is saved. The most one file may be, in KB. It cannot exceed
  the operation's own `max_bytes` for that parameter (OOM's default is 25 MB) or
  the endpoint's ceiling of **20 MB** (20480) for one file, and saving says which
  it was over. A request whose declared `Content-Length` is more than the binding's
  files can weigh (this cap for each file it can be given, the 64 KB JSON part and
  the multipart framing) is refused `413 too-large`, naming the cap, **before its
  body is read**. A file over the cap inside a body that passed is refused the same
  way.

`file_types`
: Optional: `type/subtype` names, comma separated (`image/jpeg,image/png,application/pdf`;
  no wildcard). The type of a file is **read from its bytes** (OOM's reading of the
  first bytes: JPEG, PNG, GIF, WebP and PDF; any other content is
  `application/octet-stream`), never taken from the browser's `Content-Type` or the
  file's name. With `file_types`, a file whose bytes are of another type is refused
  (`invalid`, naming the type found and those accepted). A type the browser claimed
  that the bytes contradict (a PDF sent as `image/jpeg`) is refused with or without
  `file_types`. Empty: any type, and the operation is told what the bytes are.

`secrets`
: Comma separated names of **request fields that are secrets** (a password, a code).
  A secret is not a parameter and never reaches a plan: it goes, in memory, to the
  `perform()` of an operation **applied at once** (OOM's `immediate`, such as
  `core.credential` or boom's `shop.password`) that declares it in its `secret_names`,
  and to nothing else. It is in no plan, journal, log, answer or stored submission.
  The name is the request field's and the operation's own secret name; it is sent in
  the request's `params` object, a field that is also in `params:` is refused, and a
  field named here that the request does not send is simply absent (the operation
  says what it lacks). Saving the binding is refused when it names a secret the
  operation does not declare (the message names the secret and what the operation
  does take, asked of the binding's `fixed` parameters), when the operation is not
  applied at once, or when the binding is `scheduled`. **A POST body only**: a `GET`
  that carries one is refused `405` before anything runs, and a form, the schedule,
  a page render and an agent's `odoo_run` (the control API and MCP keep a call's
  parameters in their own records) refuse the binding (a form stores its submission). It is
  allowed in every mode, `public` included. The call runs in-process: a secret is
  never sent to `oomd`, so with `odoo_daemon: required` a call that carries one is
  refused (`config`, naming `odoo_daemon`); set it to `on` or `off` for such a binding.
  Each call that carries a secret counts against the sign-in limiter's key for the
  visitor's address (`odoo-ip=ADDRESS`, the one the Odoo sign-in counts on): five in
  five minutes, the sixth refused `rate` (`429`) before Odoo is asked, right or
  wrong. Each is one call record (with `secrets`: how many, never a value) and one
  `odoo-call` audit row (`secrets=N`), whatever the outcome.

`answer`
: `json` (the default) or **`download`**. With `download`, a `GET` of the binding is
  answered with **the document itself**, not the report in JSON: a report
  (`core.report` with `inline=1`, OOM 0.32 and later) fixed to `format: pdf` and
  one record, say, is the PDF. Without it the report comes back as base64 inside
  a JSON answer, which is fine for a small file and wasteful for a large one (a payslip
  of 31 KB is about 42 KB of text; a quotation with images is more). The binding is a
  read: saving one on an operation that writes is refused, and so is one that is
  scheduled. Everything before the answer is the call's own and unchanged: the mode
  and callers (or the session and its sign-in-first answer, or the visitor key), the
  address rules, the rate caps, the call record and the audit. A refusal of any of
  them is the JSON refusal it always was, with its status. It is the same through
  the daemon and in-process.

  The response carries `Content-Type` as OOM reported the document's `mimetype`
  (anything that is not a `type/subtype` name becomes `application/octet-stream`),
  `Content-Disposition` with a safe file name, `Content-Length`,
  `Cache-Control: private, no-store` (it is one person's document),
  `X-Content-Type-Options: nosniff` and a sandboxing `Content-Security-Policy`. The
  file name is the last part of the name OOM gave, cut to ASCII letters, digits,
  `.`, `_`, `-` and space, at most 100 characters; a quote, a semicolon, a
  slash, a line break or a control character cannot reach the header. The operation
  must return exactly one document; any other answer is `invalid`. A `POST` of a
  download binding is refused `405 method`: it is fetched, not posted. A page
  links to it (`<a href="/cgi-bin/lazysite-odoo.pl?binding=payslip&id=12">`), so the
  browser sends its cookies and the same rules decide who gets it. A page binding (`odoo:ID` in `tt_page_var`) cannot name a download binding:
  the validator reports it and a render leaves the variable empty, since the document would
  be the page's base64.

`download_max_kb`
: Only with `answer: download`. The largest document the binding sends, in KB.
  Default **10240** (10 MB, which is also OOM's own `max_inline_bytes`); at most
  **20480**. A document over it is **refused**, `413 too-large`, with a JSON answer
  that names the size and the cap - never cut short. Odoo itself and OOM's
  `max_inline_bytes` (and, through the daemon, its `max_response_bytes`) can refuse
  a large document before this check does.

`download_disposition`
: Only with `answer: download`. `attachment` (the default) makes the browser save
  the file; `inline` makes it show a PDF, an image or plain text. Html is always sent
  as an attachment, whatever is set, since a page of Odoo's own markup must not run
  on this site's address.

`fixed`
: `parameter=value`, comma separated. Set by the operator; nothing a request
  sends overrides one. A value that holds commas goes in double quotes, as in
  `fixed: model=res.partner, fields="name,street,city"`; inside the quotes `\"`
  is a quote and `\\` a backslash, and any other backslash or an unterminated
  quote is refused (a value without quotes is read as it always was). A `json` or `list` parameter can only be fixed (a
  request feeds a list only as a declared `rows` parameter, above). A `path`
  parameter cannot be set by a binding at all.

`visitor_param`
: The parameter that receives the visitor's key (see *The anonymous write
  path*). The server supplies it; a request cannot.

`address_profile`, `address_param`
: Optional, and together. `address_profile` names an address profile (Access,
  *Address profiles*). `address_param` names a parameter the operation declares
  as `bool`. The operation then receives, in that parameter, **only whether the
  call came from inside the profile**: `1` or `0`, never the address. The server decides it from the
  request's address, worked out behind the front ends `trusted_proxies` names (the
  address the call record keeps), so set `trusted_proxies` or every visitor looks
  like the proxy. A request cannot set or override it: the page endpoint refuses a
  field the binding does not map, and the parameter cannot also be in `params` or
  `fixed`. A call with no address, a profile the store does not hold, or a store
  that will not read, is `0`. Membership is all that is asked (the operation
  decides what being inside means), and the profile counts as in use, so deleting
  it is refused while the binding names it. Refused at save on a `scheduled` binding (a timer comes from no
  address); a page variable does not run such a binding (a render is shared).

  **How the operation reads it.** As any parameter: declare it in `params` with
  `type => 'bool'` (a default of `0` keeps the operation usable without the
  binding) and read `$self->param('onsite')`. For the office-network clock-in: on
  `1`, accept; on `0`, ask for the position instead.

  ```
  Handler (type: odoo)
    id: clock-in
    operation: pack.clock_in
    modes: authenticated
    callers: staff
    params: latitude=latitude, longitude=longitude
    address_profile: office
    address_param: onsite
  ```

`modes`
: Who may run it, comma separated: `authenticated` (a signed-in account in
  `callers`, or one holding `manage_odoo`), `public` (anyone - a page, the
  page endpoint, a form), `scheduled` (the schedule). Default
  `authenticated`.

`callers`
: Groups whose members may run it in `authenticated` mode.

`apply`
: `confirm` (default): a write operation returns a plan, which the account or
  visitor that made it applies with a confirm. `immediate`: the write applies
  in the same request.

  The answer to an applied write (immediate, or a confirm) carries `result`:
  `total`, `counts`, `by_bucket`, `verified`, `stopped_by`, and `created` and
  `written`, each a map of model name to the ids this plan made or changed,
  for example `created: {"sale.order": [42]}`. A page can open the new record
  from it without reading it back. Records the plan deleted are not listed.

  Every path that answers a write gives the same: immediate or confirm, in this
  process or through the daemon. A `create` change puts its id in `created`
  whatever its other keys (`ref`, `unique_by`); a change that finds the record
  already there (`skipped`, reason "already exists ... reused") makes nothing,
  so `created` is empty and the change's own `id` in `result.changes` names the
  record. A `custom` change is listed in `created` or `written` only when its
  handler says so (it returns `reported => 'create'` or `'write'`); its `id` is
  in `result.changes` either way.

  `result.changes` says what became of each change, in plan order: `seq`,
  `bucket`, `action`, `model`, `id` (the record, when there is one), `outcome`
  (`done`, `skipped`, `held` or `failed`), `reason` for a held or skipped
  change (why it was held, in the operation's words) and `returned` for a
  custom change (what its handler answered, such as a backorder's name). A
  page can say why a line was held without a second call. Nothing else of a
  change is passed: not its values, its before-image or the journal's path.
  `returned` has no size of its own, so past 4 KB it is cut and ends in
  `...[truncated, N bytes]`. A plan not yet confirmed shows the same `reason`
  on each change in `preview.changes`, so a page can warn before the confirm.

  A change that failed (apply ends `apply-incomplete`) also carries `key`
  (the plan's name for the change), `message` and, from OOM 0.36, `code`. Odoo's
  own words are the message only when Odoo refused the data (a validation or
  user error, such as "You can not enter an attendance in a submitted
  timesheet"); the entry then says `validation: 1`, and the answer's `error` is
  that message, so a page can show the visitor why. A refusal the operation
  itself raised keeps its own sentence. Any other failure (an access error, a
  record gone, anything Odoo's server says) is withheld, since its text can name
  models, groups or internals: the entry says `withheld: 1` with a plain sentence
  in its place, and `error` reads "The change was not saved. Try again, or tell
  the site's operator." A shown message is cleaned and capped at 300 characters,
  and one that holds a host path, a traceback or the name of a secret is
  withheld too. The counts are in `result.counts`, in the journal and in the
  engine's log line for the call. The changes that did apply beside it stay
  `done`.

  A change whose request was sent and whose answer never came (a read timeout, a
  connection closed after sending) is **not known**, which is not the same as
  failed: Odoo may have made it. Such an apply still ends `apply-incomplete`
  (status 207; `ok` is 0, so a page that checks `ok` or `kind` refuses it as
  before), and it says so three ways. The answer carries `unknown: N`;
  `result.counts.unknown` is the number; and each such change's entry has
  `outcome: "unknown"`, `unknown: 1`, `key`, `message` (the transport's, cleaned
  as a failure's is) and `reason` (OOM's sentence: the request was sent and no
  answer came; Odoo may have made this change). `error` reads that it is not known
  whether Odoo made the change. A run with no such change carries none of these.
  The same on the in-process path and through `oomd`, for a confirmed plan and an
  immediate apply. A form bound to the binding is not counted delivered. What a
  page does: say that the outcome is not known, and read the record back in Odoo
  (a read binding for it) before anything is sent again; a write that is not safe
  to repeat is done twice by a retry. A page never offers "try again" on `unknown`.
  The answer is `apply-incomplete` with a flag, not a new kind, so no page that
  already handles `apply-incomplete` changes; one that wants the difference reads
  `unknown`. The answer also names the run (`run`), which is resumed: see *A write
  whose answer never came*.

  A change Odoo did not keep as asked (OOM 0.44 compares each field written with
  Odoo's record afterwards; a value Odoo dropped or reset in the same write) is
  still `done`, and its entry also carries `not_kept`, the names of the fields
  Odoo did not keep, and `note`, a sentence that says so. The values asked and
  found are never in the answer. `result.not_verified` counts the done changes
  that were not confirmed by a read-back: these, and those OOM does not read back
  (a call, a delete). The same for the changes a resumed run carries. The browser
  helper draws each `note` into a `<div data-ls-odoo-not-kept>` when the page has
  one.

`anonymous`
: `1` on a binding with `public` in `modes`: the call keeps no join between
  what a visitor sent and where it came from. Once the call is applied (an
  immediate apply as it answers; a confirmed plan when it is confirmed,
  withdrawn or dismissed) the parameters leave the plan and run records - in
  `plan.json`, `run.json` and the journal each value is redacted to `null` and
  the field names stay, with the fingerprint, the counts and the ids made - and
  the visitor's hash leaves them too: the plan's owner and every record of who
  planned, approved or applied it name `visitor`, with no hash. Until then the
  plan's owner names the visitor's hash, so only its maker can confirm it; a
  spent plan is nobody's, and a later confirm or withdraw of it answers as for a
  plan that does not exist - unless it is a repeat carrying the same
  `Idempotency-Key`: that gets the first outcome back, marked `repeat`, as any
  repeat does, matched by the key's scoped hash the plan keeps and never by the
  visitor (a queue that flushes again is told its confirm or withdraw worked). A
  withdraw takes the `Idempotency-Key` header as a confirm does. The call line (and its audit row) is written
  without `ip` and without `visitor`; the binding, the time, the phase and the
  outcome stay. The
  per-visitor rate cap still counts by the visitor's hash, in the rolling
  counter (`recent.jsonl`) no call line joins to, and an `Idempotency-Key`
  still works (it is hashed with its scope). Refused on a binding with no
  `public` mode, naming why. Default `0`: the records are kept as described
  under *The call record*.

`rate_per_visitor_hour`, `rate_per_hour`
: The rate caps. **The default depends on what the binding does** - see
  *Rate caps: reads and writes* below. Leave them out to take the default.

`domain`
: Optional. A binding with a `domain:` runs only for requests on that domain;
  one without runs for every domain the instance serves (see *Domains*).

### Rate caps: reads and writes

**The default caps depend on whether the binding reads or writes.**

| The operation | Per visitor or account, per hour | Per binding, per hour |
|---|---|---|
| Reads (a look-up, a list, a header on every page) | **2,000** | **20,000** |
| Writes (anything that changes Odoo) | **20** | **200** |

A **scanning page is a read**: each scan of a shelf, lot, package or product is
a look-up, and a warehouse page makes thousands an hour, so it takes the read
defaults without any setting. The same page's writes (a confirmed pick) are
held to the write defaults. A page that reads on every load, such as a shared
header, counts against the read caps the same way.

A binding can set its own caps, in either direction. Give `rate_per_visitor_hour`
and `rate_per_hour` on the binding (in the manager, the two *Cap* fields; leave
a field empty to take the default). A number you give **replaces** the default
for that binding - lower to hold a read tighter, higher to give a write more
room - and there is no ceiling on it. A cap of `0` refuses every call. The
default is chosen at each call from the operation, so a binding that names
no caps follows the operation if it is later pointed at one that writes.

A parameter has exactly one source: a name in two of `params`, `fixed` and
`visitor_param` is refused at save.

## Where a binding runs

The page endpoint, `/cgi-bin/lazysite-odoo.pl`
: A page's own JavaScript. `GET ?csrf=1` returns the tokens for this browser
  (minting the visitor cookie if there is none). `GET ?binding=ID&field=value`
  runs a binding whose operation only reads; a writing binding sent as a `GET`
  is refused (`405`). `POST {binding, params, visitor_token}` runs a binding;
  `POST {plan, confirm: true, visitor_token}` applies a plan this caller made.
  A signed-in caller sends the session token (`X-CSRF-Token` or `token`)
  instead of `visitor_token`. Bodies over 64 KB are refused, **unless the request names
  its binding in the query (`?binding=ID`, as a multipart request does) and that
  binding's operation declares a rows key with a `max` above 1,000**: the body may then
  weigh what the binding's lists can hold - its rows times each key at its declared
  `max`, at six bytes a character, to a ceiling of 20 MB - and a larger one is refused
  `413` before it is read. The larger budget is granted only to a caller the binding admits (its mode, callers,
  groups, domain, sign-in and address rule are decided before the body is read); anyone
  else is held to 64 KB and refused `413` unread. The body's `binding` must be the
  query's. A batch is always held to 64 KB.

  `GET ?csrf=1` also says who is signed in to Odoo. For a person with an Odoo
  session and a current identity cookie the answer carries
  `identity: {name}` - the display name, and nothing else
  about the person - so a page need not call Odoo to show a name. It asks Odoo
  nothing: it reads the signed identity cookie the endpoint already verifies, which
  stays `HttpOnly`. When that cookie has ended (after `odoo_identity_ttl`) there is
  no `identity` until the next call that reaches Odoo freshens it. Presentation
  only: nothing is permitted by it.

  On a site whose Odoo sign-in is the site sign-in (`odoo_site_signin: on`, below)
  the answer also carries `owner` while the person is signed in: a label of their
  login (the hash the call records name a sign-in by, never the login), taken
  from the site session. It is what the offline kit (the `app-offline` extension)
  owns a person's kept data by. A default Odoo site answers no `owner`, and the
  kit keeps nothing there.

  `POST {calls: [{binding, params}, ...]}` runs several calls in one request, so a
  page with several reads pays the endpoint's start-up once. At most **10** calls
  (`invalid` beyond that, before any call is made). The answer is
  `{ok: 1, results: [...]}`, one result per call in the order sent, each the answer
  that call would have had alone plus its own `status`. Each call is checked,
  authorised, rate-counted, recorded and audited exactly as a single call: a call
  that fails does not stop the others, a write plans or applies as its binding says
  (`{plan, confirm: true}` is a call too), and the request's one token is checked
  for each call against what that call's binding needs. A call cannot carry a token
  of its own, and a sign-in or sign-out is not a batch call. If Odoo ends the
  person's session during a batch, the calls after it do not run on it.

  `POST` with `Content-Type: multipart/form-data` and **`?binding=ID`** in the query
  runs a binding with files (a receipt photo, a delivery photo, a signed document).
  The part named `json` is the JSON body above - `params` and the token, at most
  64 KB - and each file is a part named for the binding's file field, with a file
  name (a list repeats the name). The binding is in the query because its
  `file_max_kb` is what the request's `Content-Length` is held to before the body is
  read. It runs through the same checks as a JSON call, unchanged: the token, the
  mode and callers, the address rules, the sign-in-first answer of a session binding,
  the rate caps. **A batch carries no files**, and a confirm, a sign-in and a
  sign-out are JSON requests: a multipart request with any of them is refused by
  name. The operation is given `{name, bytes, mimetype}` per file, in the process or
  through the daemon alike. The bytes are held in memory only: no temporary file is
  made, and nothing is written to the served tree. They are never in an answer, the
  call record, the audit trail or the log: a line of the log says the binding, the
  file's name, size, SHA-256 and type, and that is all. Where the operation keeps the
  file in its plan (OOM keeps an attachment's bytes once, in the plan's `blobs/`
  folder, so that a confirm can apply them), they are in that plan's folder of the
  private store (`lazysite/odoo/plans/`, 0600) until the plan is spent: applied (whole or in part),
  withdrawn (`POST {plan, withdraw: true}` with the token, by its maker), or refused as no longer
  applicable. Then the bytes are removed (OOM's own purge) and the plan record keeps the file's name,
  size and sha256. An unconfirmed plan loses its folder when it expires. A revert of an applied
  attachment after that is refused plainly by OOM, which has no inverse for an attachment.

A page binding, `odoo:ID`
: In `tt_page_var`, for example `stock: odoo:shop-list`, puts the report of a
  reading binding on the page. It runs as `public` with no request input. It
  never runs an operation that writes, never runs a binding with a
  `visitor_param`, and every value in the report is HTML-escaped as a `db:`
  value is. When the operation returns `rows` beside `fields` (descriptors with
  a portable type), the variable carries `fields` (the ones lazysite can draw),
  `refused` (each field it could not, and why) and `rows` cut to the drawn
  columns; a field with no portable type is never guessed at.

A form
: A form bound to the binding runs it as `public`, with the form's fields as
  the request. A binding with a `visitor_param`, or a write with
  `apply: confirm`, is refused for a form. A change that was applied in Odoo but
  whose checks afterwards reported `apply-incomplete` was made, so the form is
  delivered and the visitor is shown the ordinary acknowledgement; the warning is
  in the call record (kind `apply-incomplete`), in the delivery's audit line and in
  the event log, for the operator. A change that failed, or was not attempted, is
  not a delivery and the form says so.

The schedule
: A schedule entry runs it as `scheduled`. The same two refusals apply.

The control API and MCP
: `odoo-bindings` / `odoo_bindings` lists the bindings this caller may run,
  with the fields each takes. `odoo-run` / `odoo_run` runs one, and
  `odoo-confirm` / `odoo_confirm` applies a plan the caller made. A reading
  operation that returns descriptors also answers `fields` and `refused` beside
  `report`. The caller is
  `authenticated`, under the binding's `callers`; it is never a visitor, so a
  binding with a `visitor_param` is not listed or run here.

## Where a call pays a program start

A call is a request to `/cgi-bin/lazysite-odoo.pl`. Whether it starts a fresh perl, and
compiles the endpoint's modules in it, depends on how the site is served.

| How the site runs | A program start per call? |
|---|---|
| Behind a pool, with lazysited running (the daemon extension enabled) | None. lazysited keeps a warm-fork parent of the endpoint, and a fresh child of it answers each call. Nothing of one visitor reaches the next. |
| Behind a pool, without lazysited | One per call, started by the pool's worker. `lazysite check` says so. |
| The development server, `tools/lazysite-server.pl` | One per call, as plain CGI. |
| The development server with `--pool` | None. The server starts the warm-fork parent with the pool and stops it with the pool. |
| Plain CGI | One per call, always. |

The warm-fork parent compiles the endpoint and OOM's client modules once. What a call
still pays after that is its own work: reading the site's configuration, the identity
check and, when `odoo_daemon` is off or a binding's stored declaration is out of date,
the operation registry (`lazysite check` and the call record's `decl` field say which).
With `odoo_daemon: on` and the declaration stored, a call loads no registry.
The access log's `tm` (and `Server-Timing`, where shown) names that work: `oom-load` is
the full OOM check and load, `registry` is a registry build; a call that does neither
shows neither.

## A write sent twice (`Idempotency-Key`)

A page that queues its writes while the device is offline and sends them when the
connection returns cannot know whether the request that was cut off reached Odoo.
Sending it again must not write twice. **An offline queue should send one key per
queued item**, made when the item is queued (a UUID will do) and sent again,
unchanged, with every retry of that item:

```
POST /cgi-bin/lazysite-odoo.pl
Idempotency-Key: 6f1c9e0a-2b7d-4c1e-9a53-0d5f1e8b7a42
{"binding": "expense", "params": {...}, "visitor_token": "..."}
```

With the browser helper: `LazysiteOdoo.write('expense', params, { idempotencyKey: key })`
(and `LazysiteOdoo.confirm(plan, { idempotencyKey: key })`). The helper sends the
header on the call and on its retry for a stale token or a sign-in.

The key is the **`Idempotency-Key` request header** (not a body field), on one call
of a POST, a multipart POST or a confirm. A batch takes none: it is refused `400
invalid` ("an Idempotency-Key is for one call"), so each queued item is its own
request.

Format
: 8 to 128 characters, letters, digits and `. _ : -`, starting with a letter or a
  digit. Anything else is refused `400 invalid` before anything is sent, naming the
  rule. A key sent to a binding that only reads is refused too, and so is a key from
  a caller who is nobody (no signed-in account and no visitor key: there is no one to
  scope it to).

Scope
: The key OOM is given is made from **the binding, who sent the request and your
  key**, hashed (`lz1-` and 64 hex digits); your key itself never reaches OOM or the
  call record. The same key from another person, another visitor or to another binding
  is another key: nobody can collide with or replay anyone else's. "Who" is the
  signed-in account, or the visitor key (as its hash). For a `credential: session`
  binding it is the Odoo user, which OOM adds to its own scope, so a person who
  signs in again is still the same person and their retry is a repeat.

A repeat
: A request with a key that already made a run is answered **as OOM answers a
  repeat**: the first answer again, with `repeat: true` beside it, and nothing sent
  to Odoo again. The plan, while it is unconfirmed (the same `plan` id, not a second
  plan); the result, once it was applied (a failed or partly applied result is the
  first result too: to try the change again, give it a new key). A confirm of that
  plan carries the key with it (the plan keeps it), so a confirm sent twice answers
  the first result instead of `applied`. A plan made without a key takes one at its
  confirm. The same key with other parameters is refused `refused` ("that
  Idempotency-Key was used for a different request"); the key of a withdrawn plan is
  refused too.

How long
: A key lives as long as its run is kept: the plans and runs lazysite keeps for seven days. After
  that the key is free again.

Both paths do this the same way: in-process and through oomd, for an immediate
apply and for a plan with a confirm. The call record has the key OOM holds as `idem`
(never your key) and `repeat` for an answer that was a repeat.

An immediate write through `oomd` of boom 0.65 is one `run-apply` request, and
`run-apply` needs a key. A request with a key sends the key above; a request with
none gets a one-use key lazysite makes (`lz1-r` and 32 hex digits), kept in no
record, so a write without a key has no repeat. **A key belongs to one way of
writing.** A key the three-request path already holds stays on it, and `oomd`
refusing a key used the other way is answered `refused` ("that Idempotency-Key was
used by a write made the other way - give this request a key of its own"). A key
whose first write was approved and then refused at the apply (`stale`, for one) is
answered `refused` when it is sent again, with `code: idem-unapplied`: the first
write was approved and not applied, the data it read may have changed, and **a new
key makes a new request**. `oomd` records the one request's actor as the person's
label, as `run` sends it, and the approval's note names the binding
(`apply: immediate on the binding <id>`). The first run of `run-apply` against the
real `oomd` is a manual check on the HPS lab before a release; the tests play the
daemon with a stand-in.

## A write whose answer never came

An apply that left a change `unknown` (above) is a **run** that can be resumed. The
answer names it: `run` is a 32-character handle (the plan the apply answered with),
and `may_assume: 1` says the caller may also say whether a change was made. The
journal OOM keeps of the run stays on the server; no path is in any answer.

```
POST {run: "<handle>", resume: true, visitor_token}                       check again
POST {run: "<handle>", resume: true, assume_done: ["line:1"], ...}         it was made
POST {run: "<handle>", resume: true, assume_not_done: ["line:1"], ...}     it was not
```

A change is named by its `key` (or its number, `seq`), as the answer lists it.
**OOM reads each unknown change back first**, by its own evidence: a create by the
operation's `unique_by`, a write by the fields it wrote, an unlink by the record's
absence, a call by its `verify`, a custom change by its handler. Found made, it is
journalled done and never sent again; found not made, it is carried. The rest of
the run (what failed or was never reached) is then planned and applied, through
the same path a first apply takes (in-process, or `oomd`), and the answer is an
apply's: `applied`, `result` with its `changes`, plus `resumes` (the run carried
on) and `settled` (each formerly unknown change, its `outcome` now and `how`:
`read` or `assumed`). A resume that leaves a change unknown again names a new
`run`.

Where a change names no read that tells, the resume is refused `unknown-outcome`
(409), with `run`, the `changes` still unknown, and `may_assume`. Nothing is sent.
A person then looks in Odoo and says: `assume_done` (it was made: journalled done,
not sent) or `assume_not_done` (it was not: carried and sent). The decision is
journalled by OOM with the person's name.

Who may do what:

- **Check again** (no assume list): anyone the binding's own gate admits now - its
  modes, callers, domain and switch, as for a call.
- **Assume**: the run's own maker (the account, or the person signed in to Odoo,
  that applied it), or a holder of `settle_odoo_writes`.
- A run of a binding with `public` in its modes is never resumed by a visitor
  (`mode`, 403): an operator holding `settle_odoo_writes` settles it.
- A run of a `credential: session` binding ran as the person, on their Odoo login,
  and only they can resume it, signed in (`not-yours` for anybody else).

A resume needs the token a confirm needs (`csrf`, 403), is counted against the
binding's write caps (`rate`, 429), and is one call record (phase `resume`, with
`run` and `decision`: `check`, or `assume-done:N assume-not-done:M`, never which
keys) and one `odoo-call` audit line naming both. A settled run answers `settled`
(409); a dismissed one `dismissed` (409); a handle that is not a run left unknown,
or not one the caller may resume, `not-found` (404). `odoo-resume` / `odoo_resume`
is the same for a signed-in account over the control API and MCP.

**On the manager.** The Odoo extension's card on the Extensions page links its
**Unknown Odoo writes** page (`/manager/odoo-unknown-writes`, shown to a holder of
`settle_odoo_writes`): each open run, its binding, who made it, when, and each change still
unknown, with **Check again**, **It was made** and **It was not made** for a change,
and **Close run** (a dismissal) for the run. A run a person made signed in to Odoo is offered Close run
alone. Listing (`odoo-unknown-runs` / `odoo_unknown_runs`) and dismissing
(`odoo-dismiss` / `odoo_dismiss`, with an optional one-line `reason`) need
`settle_odoo_writes`, which an operator group holds. A run of a domain the caller
does not reach is not listed.

**A run stays open until it is settled or dismissed**: no hour, as a plan has, and
the plan store keeps it past its seven days, with the daemon's run folder and the
bytes of any file it carries. A dismissal sends nothing to Odoo, keeps who, when and
why, and is one call record (phase `dismiss`) and one audit line; the run then goes
on the plan store's schedule.

## A person's own Odoo account (`credential: session`)

A binding with `credential: session` runs as the **person signed in to Odoo
through the page**, with their own Odoo rights, instead of as the connection user.
Odoo decides what that person may do; lazysite adds nothing to it and narrows
nothing. It is what an app where each person works as themselves is built on.

What the binding is, as saved:

- authenticated mode only: `public` and `scheduled` in `modes` are refused, since
  neither has such a person;
- no `callers` and no `visitor_param` (Odoo decides who may, and the call runs as
  a person, not a visitor key);
- the call is never run as the connection user, and its key is not what authorises it (the
  connection itself - URL, database, login - must still be configured). The one use of the
  connection user in a person's call is a read of the state of Odoo's field definitions, an
  id, a count and a date, which lets OOM keep them (`odoo_fields_stamp_ttl`). A call from someone with no
  Odoo session is refused and never run as the connection user, whose account is
  likely wider than the person's; a read says `signin-required` (`401`).

A session binding may also carry `signin_addresses` and `signin_addresses_deny`
(names of address profiles, as in lazysite.conf), which narrow the site's own
`signin_addresses` and never widen it. The sign-in requests name no binding, so the
site-wide rule is what limits the sign-in itself; a binding's rule is held on that
binding's calls: a call from an address it refuses is answered `address` (`403`).
A connection binding with these fields is not saved.

How a person signs in, on the page endpoint:

`POST {signin: true, login, password, visitor_token}`
: The password goes to Odoo through OOM once and nowhere else: not a log, a record,
  an error or a file. Needs the visitor token (bound to the visitor cookie, which
  `SameSite=Strict` keeps off a cross-site request). Attempts are counted by the
  site's own sign-in limiter, five in five minutes per address and per login
  (`rate`, `429`). A refused sign-in is `signin-refused` (`401`); an account with
  two-factor authentication, which Odoo accepts and opens no session for, is
  `two-factor` (`403`) - it cannot sign in with a password alone here. The answer
  is `{ok: 1, signed_in: 1, identity: {name, login, lang, tz}}` and two cookies.

`POST {signout: true, visitor_token}`
: Ends the session at Odoo and clears both cookies. A person with no session is told
  `ok` all the same.

The two cookies:

`lzs_odoo_session`
: The credential. The Odoo session id, signed with the extension's own secret,
  dated inside the signature (twelve hours, whatever Odoo says), `HttpOnly`,
  `SameSite=Strict`, `Secure` over HTTPS, and scoped to the path of the endpoint so
  nothing else on the site receives it. The id is in no response body, log or
  record; a record names a hash of it.

`lzs_odoo_identity`
: Who the person is, for a page to show: name, language, time zone, companies
  and groups. Signed, `HttpOnly`, `SameSite=Lax`, valid for `odoo_identity_ttl`, and
  refreshed from the session by the next call that reaches Odoo once it has ended.
  Presentation only: nothing in the engine reads it to permit anything.

A call, once signed in:

- a `GET ?binding=ID&field=value` for a reading binding, or a `POST` for one that
  writes, carries the **visitor token** (not the site's session token: a person
  signed in to Odoo may have no account on this site);
- a write with `apply: confirm` makes a plan owned by that session, and only that
  session can confirm it, within the hour;
- the call record names the session by `session:` and a hash, never by its id.
  When the request is also signed in to the site (a local account, or
  `odoo:<login>` where the Odoo sign-in is the site sign-in), the record's actor
  and the audit line name that account, with the hash beside it (`session`, and
  `session=` on the audit row), so a run of calls in one session still groups;
  with no site identity the hash is the actor. The rate caps count per session;
- when Odoo says the session has ended, both cookies are cleared, the call is
  refused `signin-required` (`401`) and nothing is run in its place. The browser
  helper then asks the person to sign in and sends the call once more.

Where it does not run: a page binding (`odoo:ID`), a form and the schedule refuse a
session binding by name, and the control API and MCP neither list nor run one,
because none of them carries a person's Odoo sign-in.

An example, with a generic pack: an operation `pack.my_orders` that lists the
orders of whoever asks, run as that person.

```
Handler (type: odoo)
  id: my-orders
  operation: pack.my_orders
  credential: session
  modes: authenticated
```

```
<p>Signed in as <span data-ls-odoo-name></span></p>
<button data-ls-odoo-signin>Sign in to Odoo</button>
<button data-ls-odoo-signout>Sign out</button>
<ul data-ls-odoo="my-orders" data-ls-odoo-limit="20">
  <template><li><span data-ls-field="name"></span></li></template>
  <p data-ls-empty>No orders.</p>
</ul>
```

The region reads `my-orders` as the signed-in person; with no sign-in it asks for
one and sends the read again once.

## The anonymous write path

A binding with `public` in `modes`, a writing operation and `apply: immediate`
lets a visitor who is not signed in change data in Odoo - for example, add a
line to a basket that Odoo holds as a quotation. What it can change is bounded
by the connection user's rights in Odoo and by the operation's declared scope,
which OOM enforces before any call leaves. The engine adds:

- **The visitor's key.** 256 random bits minted by the server and carried in
  the cookie `lzs_odoo_visitor`, signed with the extension's own secret
  (`lazysite/odoo/visitor.secret`, `0600`). The cookie is `HttpOnly`,
  `SameSite=Strict`, `Secure` over HTTPS, and lasts 30 days. A key the server
  did not mint is treated as no visitor. The key reaches an operation only
  through `visitor_param`, so a visitor reaches only records keyed by their
  own key.
- **A token on every state-changing POST.** The visitor token is an HMAC of
  the visitor's key; a POST needs both the cookie and the token. A cross-site
  POST arrives without the cookie.
- **Plans belong to whoever made them.** A plan's id is 128 random bits. Only
  the account or visitor that made it can apply it, within an hour, through
  the binding as it stands then. Anyone else is told the plan was not found.
- **Rate caps.** Per visitor (or account) per hour, `rate_per_visitor_hour`,
  and per binding per hour, `rate_per_hour` (writes default to 20 and 200, reads to
  2,000 and 20,000; see *Rate caps: reads and writes*). An attempt counts when it is
  admitted, whether Odoo then accepts it or not. When the count cannot be
  read, the call is refused. Over a cap the answer is `429` (`rate`).
- **The record names a hash of the key**, never the key. With `anonymous: 1`
  on the binding it names neither the hash nor the address, and the plan's
  parameters and the hash leave its records once the call is applied (see
  *Bindings*).

## A grant's own Odoo account

By default an MCP grant runs bindings as the connection user. An operator can
give a grant its own Odoo account: `odoo-secret-set` with `grant` (the lazysite
account), `login` (the Odoo login) and `secret` (that login's API key). The key
is stored as the connection user's is, in its own `0600` file named from a hash
of the account. `odoo-status` lists each grant with its login and
`has_secret`; `odoo-secret-clear` with `grant` removes it.

When the grant map cannot be read, the grant's calls are refused rather than
run as the connection user. The control API always runs as the connection
user.

## A scheduled binding's own Odoo login

A binding whose modes include `scheduled` runs from the schedule as the
connection user. An operator can instead give that binding an Odoo login of
its own: `odoo-secret-set` with `scheduled` (the binding id), `login` (the Odoo
login) and `secret` (that login's API key). The key is held as the connection
user's is, in its own `0600` file named from a hash of the binding, and is never
returned or logged. `odoo-secret-clear` with `scheduled` removes it, and the
binding runs as the connection user again.

A scheduled run on its own login is recorded with the actor
`scheduled:<binding>` in the call record, the audit trail and OOM's audit, and
the call record names the Odoo login it ran as. A binding that has a login
configured but no key is refused (`no-key`), never run as the connection user;
a scheduled-accounts file that cannot be read refuses too.

`odoo-status` lists each scheduled key with its binding, login and `has_secret`
(`1`, `0` or `null`), and, where OOM reports it, the key's expiry:

`exact`
: The login has one API key; `expires` is its date, or `never`.

`latest-of`
: The login has several keys and OOM does not say which one lazysite holds;
  `expires` is the latest of their dates, which the held key cannot outlast.

`unknown-which`
: Several keys, one with no expiry: no date can be stood behind.

`not-reported`
: This Odoo series gives a key no expiry date (before 18).

`lazysite check` warns when a key's date is within 14 days, or past. It reads
the date `odoo-status` last recorded in `lazysite/odoo/scheduled-expiry.json`
and makes no call to Odoo, so open the Odoo status page after setting a key
to have its date read.

A person's own key, held behind their site sign-in, is not built: it is
deferred.

## The Odoo sign-in as the site sign-in

On a site whose people are Odoo users, `odoo_site_signin: on` makes the Odoo
sign-in the site sign-in: one login, the person's Odoo login. Off by default; a
site without it behaves as it always did.

- **Who they are.** A person who signs in to Odoo through the extension (the
  password, and Odoo's authenticator code where Odoo asks) is signed in to the
  site as `odoo:<their login>`. No lazysite account is made or needed, so there
  is nothing to provision, and a person disabled in Odoo cannot sign in. The
  site needs at least one group that grants manager access (a secured site); the
  sign-in is refused on one that does not, since there every signed-in person
  would be a manager.
- **What they may see.** `odoo_group_map: sales.group_wholesale = wholesale,
  base.group_user = staff` maps Odoo group xml ids to site groups (at most 50).
  Odoo is asked, as the person, whether they hold each, at sign-in and again at
  each refresh; the held ones become their site groups, which pages
  (`auth_groups`) and file ACLs read like any other. An id Odoo does not know
  grants nothing. Odoo answers it as a group the person does not hold, so it is
  not named anywhere: the Odoo status and `lazysite check` say so, and a
  mistyped id is found by checking each one against Odoo. A site
  group that carries any capability (the manager, the API, anything on the Groups
  page) is refused by name when the map is saved or loaded: a person who signed in
  through Odoo is never given manager rights.
- **How long.** The site session is good until the person signs out, the Odoo
  session ends, or `session_lifetime`, and it grants nothing once Odoo has not
  been asked for `odoo_identity_ttl` seconds (default 900). The page's `?csrf=1`
  call then asks Odoo once and renews it, or ends the site session if the Odoo
  session is gone. A site whose people read for long on one page should raise
  `odoo_identity_ttl`.
- **Signing out** ends the Odoo session and the site session together, and so
  does anything that ends the Odoo session. There is no idle time-out.
- **"Signed in as".** The default layout renders `[% signin_banner %]` on
  every page of such a site: "Signed in as <name>" with a sign-out link, or a
  sign-in link. `[% odoo_signin_banner %]` is the same markup, for a layout
  that already names it. A layout of your own renders the variable, or carries
  `data-ls-odoo-name`, `data-ls-odoo-signin` and `data-ls-odoo-signout` itself.
  Set `auth_redirect` to a page that carries the sign-in link.
- **A ready-made sign-in page.** While `odoo_site_signin` is on, the site has
  `/odoo-signin`: a sign-in page in the site's own layout with a "Sign in with
  your Odoo login" button (Odoo named by `odoo_display_name`) that opens the
  sign-in dialog. Once the person is signed
  in it goes to the page's `?next=` when that is a path on this site (checked by
  the endpoint as `/login` checks its own return), and to `/` otherwise; a person
  already signed in sees who, and a sign-out. `/login` on such a site shows a
  "Sign in with Odoo" link to it, carrying any `next`, beside the local form, and
  it stays reachable while the site is in maintenance, as `/login` does. Set
  `auth_redirect: /odoo-signin` to send a visitor straight there for a page that
  needs a sign-in. It is a system page, like `/login`: write
  your own `odoo-signin.md` to replace it, and deleting yours brings the default
  back. The button is the `::: odoo-signin` component, which you can put on any
  page, and which a layout may restyle with its own `components/odoo-signin.tt`.
  With the switch off, `/odoo-signin` is not found.

## The browser helper

`/assets/lazysite-odoo.js` is the one module a page uses to talk to the endpoint. It
is added to a page whose markup carries `data-ls-odoo`, `data-ls-odoo-signin` or
`data-ls-odoo-signout`, and to no other. It is the extension's own file, served by
the engine from the extension while the extension is on (an asset the extension
declares; the path is its alias, and `/assets/odoo-lazysite-odoo.js` is the same
file). With the extension off, the path is not found.

```
<div data-ls-odoo="shop-list" data-ls-odoo-limit="10">
  <template><li><span data-ls-field="name"></span></li></template>
  <p data-ls-empty>Nothing to show yet.</p>
</div>
<button data-ls-odoo-signin>Sign in to Odoo</button>
<button data-ls-odoo-signout>Sign out</button>
```

`<span data-ls-odoo-name>` is filled, as text, with the signed-in person's display
name when the page loads, from the `?csrf=1` answer above - no Odoo call. A page with
no such element asks for nothing. `LazysiteOdoo.who()` resolves `{name}` or
`null`, and `LazysiteOdoo.batch([{binding, params}, ...])` sends several calls as one
request: a call refused for a stale token, or for want of a sign-in, is sent again
once - those calls only - and the person is asked once.

**When the sign-in completes.** Once a sign-in has succeeded - through
`data-ls-odoo-signin` (after the page's `data-ls-odoo` regions are refreshed) or
a page's own `LazysiteOdoo.prompt()` - the helper dispatches a `CustomEvent`
named `lazysite-odoo:signed-in` on `document`, once per successful sign-in and
never for a failed or cancelled one. Its `detail` is `{name}`, the display name
the helper shows and nothing more: never a credential or token.

```
document.addEventListener('lazysite-odoo:signed-in', function (ev) {
  basketToQuotation(ev.detail.name);   // the page's own work at sign-in
});
```

A sign-in button carrying `data-ls-odoo-next` leaves the page for its `next`
address, so the event fires just before that.

`LazysiteOdoo.write(binding, params)` sends a binding call whose params hold a
`File` or `Blob`, or a list of them, as `multipart/form-data` (the binding must map
that field with `file_params`): the plain params and the token go in the JSON part,
each file in a part named for its field, and the binding in the query. The browser
writes the `Content-Type` and its boundary. A stale token is retried once and a
sign-in asked for once, as for any call, with the whole body built again. A call
with no file goes as the JSON request it always was. `batch` refuses a call that
carries a file, by name, before sending anything.

```
const photo = input.files[0];                 // a <input type="file">
LazysiteOdoo.write('expense-receipt', { amount: '12.50', receipt: photo });
```

**A write whose answer never came.** A page with an element marked
`data-ls-odoo-unknown` gets, there, what a `write()` or `confirm()` left unknown: the
changes, as text, with **Check again**, and **It was made** / **It was not made** for
each change only when the answer says `may_assume`. Each button resumes the run (see
*A write whose answer never came*) and draws the next answer in the same place; the
element's `data-ls-odoo-state` is `unknown`, `settled` or `stale`. A page draws it
elsewhere with `LazysiteOdoo.showUnknown(node, answer)`, or sends its own with
`LazysiteOdoo.resume(run, { assumeDone: [key] })` or `{ assumeNotDone: [key] }`.

```
<div data-ls-odoo-unknown></div>
```

A region runs the binding with the request fields named by its `data-ls-odoo-<name>`
attributes and fills its `<template>` from the rows, as text, for the fields the server
drew. The module fetches the tokens, sends a stale one again once, and when the
endpoint says to sign in, asks the person - and sends the call again once. The
password goes in the body of one request to the page's own endpoint and the box is
cleared before the answer arrives; nothing is stored in the browser.

**Two-factor accounts (OOM 0.27 or later).** When the Odoo account has two-factor
authentication, the password is answered with a second step and the dialog asks for
the 6-digit code from the person's authenticator app; the code is handled like the
password and sent in one request of its own. A wrong code says so and the person
may try again, within Odoo's own limit on tries. The half-open sign-in is carried
between the two requests in a signed, HttpOnly cookie that is good for five
minutes and is not a session. With an older OOM such an account is refused by name
(`two-factor`).

## The basket

A visitor's basket is held by lazysite and read and changed through one small
JSON call on this endpoint. Before the visitor gives a contact it is a list of
variants and quantities in a record on the site, held for at most seven days
from the first line (`basket_hold_days`, 1 to 7). A contact makes the lines an
Odoo quotation; from then on the record holds the quotation's order and the
access token Odoo gave for it (never shown to the browser) and a short-lived
copy of the quotation, which a write, a payment event, a sign-out or its age
(`basket_cache_ceiling`) drops. A signed-in person's lines are moved to their
own Odoo account once, on their first call after signing in, and the account is
the contact.

The call is `GET /cgi-bin/lazysite-odoo.pl?basket=1` (read; it mints the
visitor key and answers the `visitor_token`) and `POST ?basket=1` with the
token and `{op, variant, quantity, rev}` where `op` is `add`, `set`, `remove`
or `contact` (with `name`, `email`, `street`, `city`, `zip`, `country` and, if
wished, `street2` and `phone`), or `match` (see "Matching a guest to a customer"). Every answer is the whole basket: its `state`
(`lines`, `quotation` or `ended`), `lines`, `totals`, `notices`, `units`,
`can_pay`, and a `rev`. A change that names a `rev` older than the record's is
refused `basket-changed` (409) and carries the basket as it is. The other
refusals are `quantity` (422), `stock` (409), `full` (503), `rate` (429),
`expired` (410, a remove on a hold that has run out), `invalid` (400) and
`unavailable` (503).

The page script draws it: `LazysiteOdoo.basket.read()`, `add(variant,
quantity)`, `set()`, `remove()` and `contact(fields)` draw each answer into every
`[data-ls-odoo-basket]` region, as text and with no reload (see the browser
helper above). The region attribute is also what makes the engine add the
script to the page.

### Settings

`odoo.conf` holds the basket's settings: `basket_binding_create`,
`basket_binding_member_create`, `basket_binding_set`, `basket_binding_member_set`,
`basket_binding_read`, `basket_binding_member_read`, `basket_binding_payable`,
`basket_binding_price`, `basket_binding_bands` and `basket_binding_match` name the bindings the basket
calls (a blank one leaves its part unavailable); `basket_hold_days` (7),
`basket_cache_ceiling` (900 seconds), `basket_pay_url` (`/pay`, the Pay link of
the layout component), `basket_max_records` (50000),
`basket_rate_per_visitor_hour` (600) and `basket_rate_per_hour` (20000) are the
bounds. A binding the basket calls should carry `rate_per_visitor_hour` of 240
or more and `rate_per_hour` of 5000 or more: a basket is changed often.
`lazysite check` refuses a number that is not whole or a hold outside 1 to 7 days, and warns of a binding the engine does not know or whose rate caps are too low.

### Without script

A visitor whose browser runs no script has the same actions as forms. An Add
link goes to `?basket=1&view=confirm&op=add&variant=12&quantity=1&next=/shop/rice`,
which mints the visitor key, changes nothing, and shows a small page whose form
carries the token. The form posts to `?basket=1`, runs the same call as the JSON
one, and is answered `303 See Other` to `?basket=1&view=page` or, when `next`
is a path on the same site, to it. `?basket=1&view=page` is the basket as plain
HTML, with a form to change or remove each line and a contact form; a refusal
is shown on it in words. These pages are standalone, not in the site's layout.

### In the site's layout

A page can draw the visitor's own basket in the site's layout, with no Odoo call
when the page is rendered. Name the source in the page's own front matter and
put the component in its body:

    ---
    title: Your basket
    tt_page_var:
      basket: odoo-basket:
    ---
    ::: odoo-basket
    :::

`odoo-basket:` answers from what lazysite holds for the viewer named by their
visitor cookie: the held lines before a contact (unpriced, since a price is
Odoo's and a page view does not ask), or a quotation's cached copy (lines,
totals, currency, notices, `order`, `can_pay`). `basket.state` is:

`empty`
: no cookie, a cookie that does not verify, no basket, or a hold that ended.

`lines`
: held lines, before a contact.

`quotation`
: the cached copy of the quotation.

`ended`
: the quotation was paid, cancelled, expired or is gone in Odoo. There are no
  lines; `basket.match.step` is the guest-match step when one is offered, which is
  after payment only.

`unknown`
: a quotation whose copy is missing, older than `basket_cache_ceiling` or retired
  (an account's basket without its signed-in session is the same), or a record
  that cannot be read as a basket.

The answer also carries `units`, `rev`, `visitor_token`, `post_url`, `pay_url`
and `next` for a form. A render cannot set a cookie, so a visitor with no key sees
an empty basket and no form; the first line is added through an Add link, which
mints the key. A render writes nothing: with no visitor secret on the site yet,
every cookie is treated as none.

The component `::: odoo-basket` draws the count, the total and currency, the
notices, each line with a form to change or remove it, the order name, a Pay link
(shown only when the basket can be paid; it goes to `basket_pay_url`, `/pay` by
default) and, for an `ended` basket that offers it, the guest-match step as
forms. Held lines carry a link to the standalone page for the contact step, which
a source cannot take (the request's query string is not given to it).

The render itself makes no Odoo call. The page script, which the engine adds to
any page carrying the component, reads the basket live through `?basket=1` on
every page load and redraws these parts in place; that read reaches the endpoint
and can call Odoo (a quotation's copy is rebuilt when it is missing or old, which
is how `unknown` is drawn). Without script the forms post to the endpoint and are
answered `303 See Other` back to the page.

A page that draws a basket is made for each visitor: it is never read from or
written to the shared page cache and is sent `no-store`, and the source is
refused outside the page's own `tt_page_var`. A visitor sees only their own
basket. Core escapes every value the source gives, so a layout's own
`components/odoo-basket.tt` must not escape again; keep the `data-ls-odoo-basket*`
attributes for the script to redraw it.

### Paying

For a guest, the payment start takes the order and the access token from the
record and ignores any the request names; it reads the quotation live, so a
line that cannot be had now is refused (`not-payable`, reason `stock`, 409) with
the lines that fell short, and a quotation changed in Odoo since the page was
drawn is refused `changed` (409).

### Matching a guest to a customer

A guest who has paid can have the order moved to the customer who holds the
same email address, so it shows in that customer's account. Odoo's
`shop.guest_match` (boom 0.62) does the move and takes the site's word that the
guest owns the address, so the site proves it first: a code, six digits, mailed
to the address the guest gave. It is good for fifteen minutes and three tries,
and one mail goes to an address in ten minutes (a second is refused `rate`, 429).
The mail goes by the site's own mail path (the Form SMTP extension); set
`basket_mail_from` for its From, or leave it blank for that extension's own.

The match is offered after payment only, on the return page, and never before:
a read of the basket whose payment has been recorded carries a `match` object
(`step` is `send`, `code`, `retry` or `done`), and a basket not paid carries none.
The call is `POST ?basket=1` with the token and `{op: "match"}` to be mailed a
code, then `{op: "match", code: "123456"}` to check it: a right code goes on at
once to Odoo, and the answer carries `match.outcome` (`matched`, `none` or
`ambiguous`) and `match.message`, one plain sentence that names no one. A wrong
code is refused (400) with the tries left; if Odoo could not be reached the
code stays good and `{op: "match"}` asks again (`retry`). It is the same POST
action as `add` and the others, behind the same token and caps, and only for a
guest's paid order (never a signed-in person's basket).

#### The step on the return page

The return page is the site's own page (`payments_return_page`). Put a basket
region on it with a match region inside, and the page script draws the step the
read of the basket carries; the script reads the basket on load with the visitor's
cookie, so the page needs nothing else, and the page needs no change to lazysite.
A read that carries no `match` (an unpaid basket, or any other visitor) leaves
the match region hidden, with nothing drawn in it:

```html
<div data-ls-odoo-basket>
  <div data-ls-odoo-basket-match hidden>
    <div data-ls-odoo-basket-match-send>
      <p>Link this order to your account: we can email a code to the address you gave.</p>
      <button data-ls-odoo-basket-match-ask>Email me a code</button>
    </div>
    <form data-ls-odoo-basket-form data-ls-odoo-basket-match-code
          method="post" action="/cgi-bin/lazysite-odoo.pl?basket=1">
      <input type="hidden" name="op" value="match">
      <label>Code <input name="code" inputmode="numeric" maxlength="6" autocomplete="one-time-code"></label>
      <button>Confirm</button> <span data-ls-odoo-basket-match-left></span> tries left
    </form>
    <div data-ls-odoo-basket-match-retry>
      <p>Your address is confirmed, but linking the order did not finish.</p>
      <button data-ls-odoo-basket-match-again>Try again</button>
    </div>
    <p data-ls-odoo-basket-match-done></p>
    <p data-ls-odoo-basket-match-error></p>
  </div>
</div>
```

Each part is shown for its own step only, and the region carries
`data-ls-odoo-basket-match-step` with the step's name:

- `send`: the `-send` part, with its `-ask` button, which posts `{op: "match"}`
  and mails the code.
- `code`: the `-code` form, a six-digit field and a submit, which posts
  `{op: "match", code}`; `-left` is filled with the tries left. A wrong code
  stays on this step with the refusal's line and one fewer try.
- `retry`: the `-retry` part, one line of the page's own words and an `-again`
  button, which posts `{op: "match"}` and asks Odoo again.
- `done`: the `-done` element is filled, as text, with the server's fixed
  sentence for `matched`, `none` or `ambiguous`. None names a customer.

A refusal (`rate`, `invalid` or `unavailable`) is one plain line in
`data-ls-odoo-basket-match-error`, or in `data-ls-odoo-basket-error` when the
region has no match error element. The calls use the token and the caps of the
other basket calls, and `LazysiteOdoo.basket.match()` and `match(code)` make
them from a script of the page's own.

Without script, the return page cannot draw the step. Give it a link to
`/cgi-bin/lazysite-odoo.pl?basket=1&view=page` (in a `<noscript>`): that plain
page shows the same step as forms that post `op=match` to `?basket=1`, each
answered `303 See Other` to the page, or the page again with the refusal's line
(a wrong code is 400 with the tries left, a second mail too soon 429). A GET of
that page, with any query, mails nothing, checks no code and asks Odoo nothing.

The outcomes:

- `matched`: the order's partner is now the customer, the cached copy is
  dropped, and the guest's address stays as a delivery address in Odoo.
- `none`: no customer holds the address; the guest stays a guest.
- `ambiguous`: more than one does; the guest stays a guest, and the log has a
  WARN line, `a guest order matched more than one customer and stays a guest`,
  naming the order and never the address, so staff can link it in Odoo.

A guest's email is kept in the basket record (mode 0600) from the contact, and
the order's access token under a second name from payment, until the code is
checked or the record is removed (an ended record a day after payment, a
quotation idle for 30 days). A cancelled quotation takes its address with it
and is never offered a match. The code is kept as a hash and is in the mail
alone. Make the binding like this and name it in `basket_binding_match`:

```text
id: match
type: odoo
operation: shop.guest_match
modes: public
apply: immediate
credential: service
fixed: website=1
```

`order` and `access_token` are the engine's: a binding cannot map or fix them.
`lazysite check` warns of a match binding that does not run as the service login.

### Cancelling abandoned quotations

A quotation nobody has paid for or touched is cancelled, never deleted, by
`shop.abandoned` (boom 0.62, shop pack 1.10.0), which the site's schedule runs
once a day. Make a binding for it and a schedule entry:

```text
id: sweep
type: odoo
operation: shop.abandoned
modes: scheduled
apply: immediate
credential: service
fixed: days=30,limit=200
```

and a `schedule.conf` entry with `handler: sweep` and `every: 86400`. The
operation runs as the Odoo service login and refuses a portal or public login, so
the binding has `credential: service` and the site sets `odoo_service_login` and
`odoo_service_key_file` (see below). A scheduled binding with a login of its
own (`odoo-secret-set` with `scheduled`) serves too, when that login is not a
portal user. `lazysite check` warns when the basket makes quotations and no
schedule entry runs it, and when the binding could only be refused. The run
writes one log line, `shop.abandoned cancelled N, skipped M`, with no customer's
name. An order that holds a payment is left alone by Odoo; the payments job warns
when a paid attempt Odoo has not been told of is 25 days old, five days before
the quotation's own thirty.

## The service login as a binding's credential

A binding with `credential: service` runs as `odoo_service_login`, with its key
file, instead of the connection login. Only `shop.abandoned` (scheduled),
`shop.guest_match` and `pay.link` may take it, and each applies at once
(`apply: immediate`). With no service login set the call is refused and names the
two settings. Through `oomd` the call names the daemon's `service` credential.

## The shop read cache

A page that lists products, shows a price or says whether something is in stock
asks Odoo each time it is drawn. The read cache keeps the answer of a read for a
short while and serves it again. It is the extension's own, in files under
`lazysite/odoo/readcache/` (mode 0700, entries 0600), and nothing outside the
extension knows of it.

A binding is kept only when its definition names a class in `cache:` (one or
more of `product`, `price`, `stock`, separated by commas); a binding that names
none runs exactly as it always did. A write is never kept, and a binding
cannot name a class if it takes a visitor's own value (`visitor_param`), a
secret, an address, a person's session, a download, or a stock or sale-order
model: saving it is refused, saying why. The basket's roles and the payment
start never read from the cache whatever their binding says, so a basket and
the stock check at payment are always live; `lazysite check` warns when a
basket role names a class, and when `basket_binding_read` is unset (the stock
check at payment is then skipped).

| Class | What it holds | Kept for |
| --- | --- | --- |
| `product` | name, description, images, category | 3600 seconds |
| `price` | a price on a list or a product page | 600 seconds |
| `stock` | a stock status, never a count | 300 seconds |

An answer that names several classes is kept as long as the shortest. Only a
`public` call looks an entry up; a `scheduled` call reads live and stores (the
refresh), and an `authenticated` call reads live and stores nothing. The entry
is found by the binding and its definition, the operation, the parameters, the
connection and the classes, so editing a binding makes its entries misses. A
request value that is not a whole number, a decimal or a short word of letters,
digits, `_` and `-` is read live and not kept. Of several requests that find an
entry expired, one refills it; the others are given the old entry once, marked
`stale`, or read live when there is none. A kept answer carries `cached` 1,
`cached_at` and `age`; a live one says `cached` 0.

A page's own `ttl:` stacks on top: a page rendered and kept for ten minutes can
show an answer that was already up to its class's time old.

### Stock is a status, from the site's map

No count is ever stored or shown: not `free_qty`, not the levels, not boom's
`band`. A stock row carries a `status` instead: `available`, `low`,
`not-available` or `discontinued`. It is worked out from the free quantity, on
a live read and again when an entry is filled, by the site's stock map.

- The default map, when none is saved: `not-available` at a free quantity of 0
  or less, `low` above 0 up to 5, `available` above 5.
- The map is the site's data (`lazysite/odoo/readcache/stock-map.json`,
  written atomically), a default rule and rules for a product category, a
  template or a variant, each `{ "not_available_max": N, "low_max": N }`. The
  most specific rule wins: a variant, then a template, then a category, then
  the default. A category rule applies to rows that carry their categories (a
  catalogue row does); a variant read through a template takes the template's.
- `discontinued` is Odoo's word, never a number: the row is not orderable and
  its reason is `no-longer-available`, or Odoo does not know the variant.
- `shop.catalogue` carries no free quantity yet. Until it does a row that is not
  orderable for stock is `not-available` and every other row is `available`.
  The day it carries one, the row is mapped like any other.

A manager holding `manage_odoo` edits the map on the extension's own page
(Odoo read cache, in the manager), or with `odoo-readcache-stock-map` and
`odoo-readcache-stock-map-set` (MCP `odoo_readcache_stock_map` and
`odoo_readcache_stock_map_set`). A map that is not well formed is refused and
changes nothing; a saved one moves the `stock` generation, so no status worked
out under the old map is served. The same page and the action
`odoo-readcache-purge` (MCP `odoo_readcache_purge`) purge `product`, `price`,
`stock`, `orders` (the basket's copies of a quotation) or `all`: the
generation of that class moves, so nothing made before is served, and nothing
is sent to Odoo. The core Cache page does not list this purge.

### Settings

`odoo.conf` holds `readcache` (1; 0 makes every read live),
`readcache_ttl_product` (3600), `readcache_ttl_price` (600),
`readcache_ttl_stock` (300; a class set to 0 is off), `readcache_max_mb` (200)
and `readcache_max_entries` (5000). The entry count is provisional until the
measurement SM1516 asks for; the 200 MB cap is OOM's own data cache default.
An entry larger than `odoo_max_kb`, or a fill that would pass either cap, is
answered live and not kept. A sweep, claimed once an hour by the Odoo endpoint
after a request that stored an entry and run detached, removes expired and
purged entries and the oldest beyond the caps, 500 at a time; a file it cannot
read is counted and left alone. `lazysite check` refuses a value the cache
would not take, names the classes that are on, and warns when the directory is
wider than 0700. Server-Timing shows a `cache` phase (`hit`, `miss`, `stale` or
`skip`), and the call record carries `cache` (`miss`, `skip` or `hit`).

## Domains

On an instance serving several domains, a binding with `domain:` runs:

- for the page endpoint, a page binding and a form, only when the request's
  host is that domain;
- for the control API and MCP, only for a caller that reaches that domain - an
  unconfined operator, or a grant confined to that domain;
- for the schedule, always.

Anywhere else the call is refused as `wrong-domain` (`403`) and recorded, and
`odoo-bindings` does not list it. A binding without `domain:` runs everywhere.

## A value the operation returns as a secret

A custom change whose operation marks a value secret (`secret => { access_token => ... }`
in what its `apply_custom` answers, OOM 0.60 and later; boom's `shop.guest_basket`
answers the order's `access_token` so) keeps it out of the journal and the result
file. For a binding with `apply: immediate` it is in **the answer to that one
request**, in that change's `returned` (`result.changes[].returned.access_token`),
and nowhere else: not the journal, a log, a cache, the call record, the audit trail
or a stored result. A request repeated with the same `Idempotency-Key`, a confirm and a
resume answer without it. The page that receives it keeps it for as long as it
needs it (a guest's later calls name it); lazysite keeps nothing.

## The call record

One line per call in `lazysite/odoo/calls.jsonl`, with fixed fields only: when,
the call id, the actor, the visitor hash, the IP, the Odoo login, the binding,
the operation, the mode, the phase (`run`, `plan`, `apply`, and `run-apply` for an `apply: immediate` write sent to oomd as one request), the outcome, the
refusal kind, the duration, and, for a call that carried an `Idempotency-Key`, the
key OOM holds (`idem`) and whether the answer was a repeat (`repeat`), and, for a
call that carried request secrets, how many (`secrets`). Never a parameter value, a secret, a report or a key.
Kept 90 days. `odoo-calls` / `odoo_calls` (`manage_odoo`) reads it,
optionally for one `binding`. Each call is also one `odoo-call` line in the
audit trail. A binding with `anonymous: 1` writes its lines, and their audit
rows, without the visitor hash and without the IP.

## Refusals

A refusal is `{ ok: 0, kind, error }`. Odoo's own fault text is logged and
never returned. The kinds a caller meets most:

| Kind | Status | Means |
| --- | --- | --- |
| `mode` | 403 | this caller may not run this binding in this mode |
| `wrong-domain` | 403 | the binding belongs to another domain |
| `disabled` | 403 | the extension is disabled |
| `csrf` | 403 | the token is missing, stale, or not this visitor's |
| `read-only` | 403 | `odoo_allow_writes` is off |
| `two-factor` | 403 | the account has two-factor authentication and the installed OOM cannot take the code (before 0.27) |
| `signin-refused`, `signin-required` | 401 | the password was refused, or the sign-in (or its pending code step) has ended: sign in again |
| `second-factor` | 401 | Odoo did not accept the code; the person may try again |
| `invalid` | 400 | a parameter is unmapped, of the wrong type, or missing; for a file, of a type the binding does not accept, a name that is not a plain name, or too many files |
| `too-large` | 413 | a multipart request is larger than the binding's `file_max_kb` allows (refused before its body is read), or one file is over the cap; or a JSON body is over 64 KB (or the budget a declared rows `max` gives its binding); or a download over `download_max_kb` |
| `refused` | 400 | OOM refused it before Odoo answered; with an `Idempotency-Key`, that the key was used for a different request (`idem-mismatch`), or its plan was withdrawn, or it was used by a write made the other way (`idem-phase`), or its first write was approved and not applied (`idem-unapplied`); from OOM 0.43, that the account may not read the record (`access`) or that the record no longer exists (`missing`), each with its own sentence |
| `rate` | 429 | a rate cap is reached |
| `method` | 405 | a `POST` to a binding with `answer: download`, or a `GET` of one that writes |
| `not-found` | 404 | no such binding, or no such plan for this caller; or the Odoo daemon no longer holds the plan it made (its run folder is gone): make the plan again |
| `stale`, `edited`, `applied` | 409 | the plan no longer fits Odoo, or was already applied |
| `unknown-outcome` | 409 | resuming a run: a change cannot be read back, and a person must say whether it was made |
| `settled`, `dismissed` | 409 | the run was settled already, or an operator dismissed it |
| `not-yours` | 403 | resuming a run: only its maker, or a holder of `settle_odoo_writes`, may say whether a change was made |
| `expired` | 410 | the plan is older than an hour |
| `unavailable`, `config`, `no-key` | 503 | OOM is missing or too old, the connection is not configured, or the key is not set |

## Not available yet

- The parameter form (`x.form`) on the page binding.
