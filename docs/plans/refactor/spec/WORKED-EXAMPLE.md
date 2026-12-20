# Worked example: the URL remapper (`remap`), and a second one

Status: **PROPOSED** together with `MODULE-SPEC.md` (core API 1.0, spec draft
4). Two complete modules built with the procedure in `AUTHORING-GUIDE.md`. Read it
after your first draft, to compare. The files are in `examples/remap/` and
`examples/contact-relay/` (sections 8 to 13); the
copies below are inserted from them by `tmp/build-guide.pl` and checked equal
by `tmp/spec-check.pl`.

`remap` is the current `extensions/remap.pl` feature (SM802) moved into a
module with no change of behaviour. It was chosen because it is small, already
a contract extension, and still needs core special cases today: the processor
calls it by name before the 404 (`lazysite-processor.pl:2049-2052`), the render
path carries a marked copy of its parser held equal by `t/lint/129`, its two
actions are rows in `ControlApi/Actions.pm:162-163, 617-621` and branches in
`lazysite-manager-api.pl:1910-1913`, and `Manager/Remap.pm` reads request
globals from `Manager::Common`.

## 1. Steps 1 and 2: points, tier and names

| The feature must | Point | Contributes with |
|---|---|---|
| Redirect a request nothing else answered | `request.unmatched` (decide), after `aliases` | `hook.fallback` |
| Let an operator list and save rules | `api.action` (`remap-list`, `remap-save`) | `action.serve` |
| Show its manager page | `manager.page` (`/manager/remap`, the page that exists today) | `ui.page` |
| Record which rule fired, so use can be counted | `log.field` (`rr`, a legacy field name) | implicit |
| Keep its rules file | `storage.area` (`remap/`, the directory used today) | `storage.own` |

Id `remap`, namespace `remap`, class `bundled`, off by default as today,
`legacy_key` `extensions/remap.pl` so existing `lazysite.conf` files need no
edit. The two action names already start with `remap-`; the access-log field
`rr` does not, so it is listed in `legacy_names.log_fields`.

Service capabilities, from the services the code calls: `storage.own` (the
rules file), `identity.read` and `acl.query` (the scope check for scoped
tokens), `accesslog.read` (counting use), `response.offsite_redirect`
(redirecting to another host; elevated, so `SECURITY.md` says why, and the
policy file needs an entry for `remap`). None of them puts a module in the
isolated tier, so `remap` is in-process and has no `isolation` block.

## 2. Step 4: the manifest

<!-- file: module.json -->
```json
{
  "manifest": 1,
  "id": "remap",
  "name": "URL remapper",
  "summary": "Per-domain prefix redirects for a site that replaced another on the same hostname. Answers only when no route, page, static file or alias did. The destination always comes from the stored rules, never from the request.",
  "version": "1.0.0",
  "core_api": "^1.0",
  "class": "bundled",
  "switchable": true,
  "default_enabled": false,
  "legacy_key": "extensions/remap.pl",
  "namespaces": ["remap"],
  "legacy_names": {
    "log_fields": ["rr"]
  },
  "entry": "Lazysite::Mod::Remap",
  "capabilities": [
    "storage.own",
    "identity.read",
    "acl.query",
    "accesslog.read",
    "response.offsite_redirect",
    "hook.fallback",
    "action.serve",
    "ui.page"
  ],
  "storage": [
    {
      "name": "rules",
      "path": "remap/",
      "kind": "files",
      "backup": "full",
      "site_package": false,
      "schema_version": 1,
      "purge_on_uninstall": true
    }
  ],
  "contributes": {
    "hooks": [
      {
        "point": "request.unmatched",
        "handler": "Lazysite::Mod::Remap::Handlers::unmatched",
        "after": ["aliases"],
        "when": { "methods": ["GET", "HEAD"], "storage_nonempty": "rules" }
      }
    ],
    "actions": [
      {
        "name": "remap-list",
        "handler": "Lazysite::Mod::Remap::Handlers::list",
        "description": "Every remap rule the caller may see, with how often each was followed and when it was last used, read from the first-party access log.",
        "gate": ["manage_domains"],
        "cookie_cap": "manage_domains",
        "mutates": false,
        "params": []
      },
      {
        "name": "remap-save",
        "handler": "Lazysite::Mod::Remap::Handlers::save",
        "description": "Replace one registered domain's remap rules. An empty list removes them.",
        "gate": ["manage_domains"],
        "cookie_cap": "manage_domains",
        "mutates": true,
        "params": [
          { "name": "host", "in": "body", "required": true, "schema": { "type": "string", "maxLength": 253 } },
          { "name": "rules", "in": "body", "required": true, "schema": { "type": "array", "maxItems": 500 } }
        ]
      }
    ],
    "manager_pages": [
      { "page": "manager/remap.md", "label": "URL remapper", "capability": "manage_domains" }
    ],
    "log_fields": [
      { "name": "rr", "type": "string", "description": "The prefix of the remap rule that redirected this request." }
    ]
  },
  "performance": {
    "preload": "none",
    "execution": "inline",
    "file_scope_state": "none",
    "budget": {
      "compile_cpu_ms": 15,
      "rss_kb": 512,
      "cgi_modules_hot": 0,
      "execs_per_request": 0,
      "hooks": {
        "request.unmatched": { "cpu_p95_us": 300 }
      }
    }
  },
  "security": {
    "handles_credentials": false,
    "writes_site": false,
    "threat_notes": "SECURITY.md"
  },
  "i18n": { "default": "en", "languages": ["en"] },
  "docs": { "readme": "README.md", "changelog": "CHANGELOG.md", "security": "SECURITY.md" },
  "tests": { "dir": "t", "conformance": true },
  "files_sha256": "a6b325b22c1df368b34d26c7bddc7fa2b9020167974751c2154bef1563f86a14"
}
```
Points to notice:

- The hook's `when` lets the dispatcher skip the module, without compiling it,
  for anything but GET and HEAD and while `lazysite/remap/` holds no file. On a
  site with no rules the module is never loaded.
- The action rows carry the same gate, cookie capability and params as today's
  `%ACTION` rows, plus a JSON Schema for each param, which every door now
  enforces before the handler runs.
- `budget.hooks` gives `request.unmatched` 300 us, the point's ceiling, which
  the schema enforces; `cgi_modules_hot` is 0 because the module has no hot
  handler.
- `files_sha256` is written last by `lazysite module digest`
  (`tmp/tree-digest.pl` here).

## 3. Step 5: the code

The pure rules logic, shared by the hook and both actions (this replaces both
`Lazysite::Remap` and the processor's marked copy):

<!-- file: lib/Lazysite/Mod/Remap/Rules.pm -->
```perl
package Lazysite::Mod::Remap::Rules;

# The remap rules: parse and match. PURE - no I/O, no context, no state - so the
# request hook and the manager actions share ONE implementation. (Today the render
# path carries a marked copy of this parser, lazysite-processor/remap.pm, held to
# Lazysite::Remap by t/lint/129; in the module system there is one copy.)
#
# Rules text, one rule per line, file order is match order, '#' starts a comment:
#
#   <host>  <prefix>  <destination>  [301|302]
#
# THE DESTINATION NEVER COMES FROM THE REQUEST (ruled 2026-09-09, SM802). A
# '?to=' convenience would make every site an open redirect. Do not add one.

use strict;
use warnings;

our $VERSION = '1.0.0';

my $HOST_RE = qr/\A [a-z0-9] (?:[a-z0-9-]*[a-z0-9])? (?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)* \z/x;

# A prefix is a path matched on a SEGMENT boundary: /web matches /web and
# /web/login, never /website-terms.
sub valid_prefix {
    my ($p) = @_;
    return 0 unless defined $p && $p =~ m{\A/};
    return 0 if $p =~ /[\s?#"'<>\\]/;
    return 0 if $p =~ m{(?:\A|/)\.\.(?:/|\z)};
    return 0 if $p =~ m{//};
    return 1;
}

# An absolute http(s) URL, or an absolute path on this site. Never
# protocol-relative ('//host' is another host wearing a path's clothes), never
# whitespace, quotes or line breaks: it becomes a Location header.
sub valid_destination {
    my ($d) = @_;
    return 0 unless defined $d && length $d;
    return 0 if $d =~ /[\s"'<>\\]/;
    return 1 if $d =~ m{\Ahttps?://[A-Za-z0-9.-]+(?::\d{1,5})?(?:[/?].*)?\z};
    return 1 if $d =~ m{\A/(?!/)};
    return 0;
}

# ( \@rules, \@errors ). A rule is { host, prefix, dest, code, line }. An error is
# { line, code, value } where code is an i18n key suffix (see i18n/en.json); the
# caller words it. A line with an error is not a rule.
sub parse_rules {
    my ($text) = @_;
    my ( @rules, @errors, %seen );
    my $n = 0;
    for my $raw ( split /\r?\n/, ( $text // '' ) ) {
        $n++;
        ( my $l = $raw ) =~ s/#.*\z//;
        $l =~ s/^\s+|\s+$//g;
        next unless length $l;
        my @f = split /\s+/, $l;
        if ( @f < 3 || @f > 4 ) { push @errors, { line => $n, code => 'fields', value => '' }; next }
        my ( $host, $prefix, $dest, $code ) = @f;
        $host = lc $host;
        $code //= 302;
        if ( $host !~ $HOST_RE )           { push @errors, { line => $n, code => 'host',        value => $host };   next }
        if ( !valid_prefix($prefix) )      { push @errors, { line => $n, code => 'prefix',      value => $prefix }; next }
        if ( !valid_destination($dest) )   { push @errors, { line => $n, code => 'destination', value => $dest };   next }
        if ( $code !~ /\A30[12]\z/ )       { push @errors, { line => $n, code => 'status',      value => $code };   next }
        $prefix =~ s{(?<=.)/\z}{};    # /web/ and /web are the same prefix
        if ( $seen{"$host $prefix"}++ )    { push @errors, { line => $n, code => 'duplicate',   value => "$host $prefix" }; next }
        push @rules, { host => $host, prefix => $prefix, dest => $dest, code => $code + 0, line => $n };
    }
    return ( \@rules, \@errors );
}

# The first rule for this host whose prefix matches this path on a segment
# boundary, and the Location it sends to (path remainder and query kept).
# Returns ( $rule, $location ) or ().
sub match_rule {
    my ( $rules, $host, $path, $query ) = @_;
    return unless defined $host && length $host && defined $path;
    for my $r (@$rules) {
        next unless $r->{host} eq $host;
        my $p = $r->{prefix};
        my $rest;
        if    ( $p eq '/' )                  { $rest = $path }
        elsif ( $path eq $p )                { $rest = '' }
        elsif ( index( $path, "$p/" ) == 0 ) { $rest = substr( $path, length $p ) }
        else                                 { next }
        ( my $base = $r->{dest} ) =~ s{/\z}{};
        my ( $dpath, $dq ) = split /\?/, $base, 2;
        my $loc = $dpath . $rest;
        my @q   = grep { defined && length } ( $dq, $query );
        $loc .= '?' . join( '&', @q ) if @q;
        $loc =~ s/[\r\n]//g;
        return ( $r, $loc );
    }
    return;
}

1;
```
The handlers:

<!-- file: lib/Lazysite/Mod/Remap/Handlers.pm -->
```perl
package Lazysite::Mod::Remap::Handlers;

# The remap module's handlers. Every function here is named in module.json and
# takes ( $ctx, $args ). Nothing here opens a file, reads %ENV, prints, or names a
# Lazysite:: package outside Lazysite::Mod::Remap and Lazysite::Module::API: the
# context object is the only route to the request, storage, identity, the access
# log and the response (MODULE-SPEC 8, F-01 to F-23).

use strict;
use warnings;
use Lazysite::Mod::Remap::Rules ();

our $VERSION = '1.0.0';

my $RULES_FILE = 'rules.conf';

# --- request.unmatched (decide) ---------------------------------------------
#
# Called only when no route, page, static file or alias answered (the alias
# module is ordered before us by "after": ["aliases"]), only for GET and HEAD,
# and only while the rules store holds a file ("when" in module.json: the
# dispatcher checks both without loading this code). Returns a response, or
# $ctx->decline to let the next handler (and finally the 404) answer. Any other
# return value is a fault (MODULE-SPEC 6.1), so "no opinion" is always said.
sub unmatched {
    my ( $ctx, $args ) = @_;
    my $rules = $ctx->storage('rules')->cached( $RULES_FILE, \&_rules_only );
    return $ctx->decline unless $rules && @$rules;
    my $req = $ctx->request;
    my ( $rule, $location ) =
        Lazysite::Mod::Remap::Rules::match_rule( $rules, $req->host, $req->path, $req->query_string );
    return $ctx->decline unless $rule;

    # The counts and the last-used date are DERIVED from the access log (ruled
    # 2026-09-09): one source, no second store, no extra write on the request path.
    $ctx->log->field( rr => $rule->{prefix} );
    $ctx->log->info( 'remap redirect', host => $req->host, to => $location, code => $rule->{code} );
    return $ctx->response->redirect( $rule->{code}, $location );
}

# Parse callback for the per-process cache: invalid lines are not rules, and a
# request never reports them (a save already refused them).
sub _rules_only {
    my ($text) = @_;
    my ( $rules, undef ) = Lazysite::Mod::Remap::Rules::parse_rules( $text // '' );
    return $rules;
}

# --- scope ---------------------------------------------------------------------
#
# SM975: a token naming no scope is a grant nobody confined, and reaches no host.
# Otherwise the core's one rule for host-addressed actions decides (SM976).
sub _host_in_scope {
    my ( $ctx, $host ) = @_;
    my $id = $ctx->identity;
    return 0 if $id->is_token && !@{ $id->scopes };
    return $ctx->acl->may_reach_domain($host) ? 1 : 0;
}

# --- action remap-list ---------------------------------------------------------
sub list {
    my ( $ctx, $args ) = @_;
    my ( $rules, $errors ) =
        Lazysite::Mod::Remap::Rules::parse_rules( $ctx->storage('rules')->read_text($RULES_FILE) // '' );

    my %stat = map { ( "$_->{host} $_->{prefix}" => { hits => 0, last => undef } ) } @$rules;
    my $scan = $ctx->accesslog->scan(
        has    => 'rr',
        fields => [qw(t h rr)],
        each   => sub {
            my ($rec) = @_;
            my $s = $stat{ ( $rec->{h} // '' ) . ' ' . ( $rec->{rr} // '' ) } or return;
            $s->{hits}++;
            $s->{last} = $rec->{t} if !defined $s->{last} || $rec->{t} > $s->{last};
        },
    );

    my $id     = $ctx->identity;
    my $filter = $id->is_token || @{ $id->scopes };
    my @out;
    for my $r (@$rules) {
        next if $filter && !_host_in_scope( $ctx, $r->{host} );
        my $s = $stat{"$r->{host} $r->{prefix}"};
        push @out, { %$r, hits => $s->{hits}, last_used => $s->{last} };
    }
    return $ctx->ok(
        rules    => \@out,
        errors   => [ map { _error_text( $ctx, $_ ) } @$errors ],
        recorded => ( $scan->{files} ? 1 : 0 ),
        note     => ( $scan->{files} ? undef : $ctx->t('remap.note.no_log') ),
    );
}

# --- action remap-save ---------------------------------------------------------
sub save {
    my ( $ctx, $args ) = @_;
    my $p    = $args->{params};
    my $host = lc( $p->{host} // '' );
    return $ctx->refuse( invalid => $ctx->t('remap.err.host_required'), field => 'host' )
        unless length $host;
    return $ctx->refuse( forbidden => $ctx->t( 'remap.err.out_of_scope', host => $host ) )
        unless _host_in_scope( $ctx, $host );
    my $given = $p->{rules};
    return $ctx->refuse( invalid => $ctx->t('remap.err.rules_list'), field => 'rules' )
        unless ref $given eq 'ARRAY';

    my $store = $ctx->storage('rules');
    my ( $existing, undef ) = Lazysite::Mod::Remap::Rules::parse_rules( $store->read_text($RULES_FILE) // '' );
    my @lines = map { join ' ', @{$_}{qw(host prefix dest code)} } grep { $_->{host} ne $host } @$existing;
    for my $r (@$given) {
        return $ctx->refuse( invalid => $ctx->t('remap.err.rule_object'), field => 'rules' )
            unless ref $r eq 'HASH';
        push @lines, join ' ', $host, ( $r->{prefix} // '' ), ( $r->{destination} // '' ), ( $r->{code} // 302 );
    }
    my $text = "# URL remapper rules (SM802) - host prefix destination [301|302]\n" . join( "\n", @lines ) . "\n";

    # Write only text that parses with no errors: a file the request path would
    # half-apply says it redirects and does not.
    my ( $rules, $errors ) = Lazysite::Mod::Remap::Rules::parse_rules($text);
    if (@$errors) {
        my @words = map { _error_text( $ctx, $_ ) } @$errors;
        return $ctx->refuse( invalid => join( '; ', @words ), field => 'rules', errors => \@words );
    }
    $store->write_text( $RULES_FILE, $text );    # atomic; dies store_unwritable on failure
    $ctx->log->info( 'remap rules saved', host => $host, rules => scalar @$given );
    return $ctx->ok( rules => scalar @$rules );
}

sub _error_text {
    my ( $ctx, $e ) = @_;
    return $ctx->t( "remap.err.parse.$e->{code}", line => $e->{line}, value => $e->{value} );
}

1;
```
What changed against today's code, and why:

| Today | In the module | Rule |
|---|---|---|
| `_remap_redirect` reads `$ENV{REQUEST_URI}`, `$ENV{QUERY_STRING}`, `_request_host()` | `$ctx->request->path`, `query_string` (core's token parameters removed), `host` | F-04, 8.2 |
| reads `$LAZYSITE_DIR/remap/rules.conf` with `open` on every unmatched request | `$ctx->storage('rules')->cached(...)`: parsed once per process per file version | F-01, P-11 |
| prints `Status:`, security headers, `Location`, HTML | `$ctx->response->redirect($code, $location)`; core adds headers, strips CR/LF, escapes the body | F-05, S-12 |
| returns nothing when no rule matched | returns `$ctx->decline` | 6.1 |
| writes `$ACCESS_REC{rr}` (a processor global) | `$ctx->log->field( rr => ... )`, declared in `log_fields` | F-15 |
| `_remap_unit_off` checks the extension switch in each action | core refuses a disabled module's actions (`kind: "disabled"`) | LC-1 |
| reads `$token_auth`, `%token_caps`, `@REQUEST_SCOPES` globals | `$ctx->identity->is_token`, `->scopes`; `$ctx->acl->may_reach_domain` | F-08 |
| `log_event(...)` from `Lazysite::Util` | `$ctx->log->info(...)` | F-08 |
| English messages built in code | `$ctx->t('remap.err...')` with `i18n/en.json` | I-1 |
| audit row written by the manager API's audit block | core writes it for every mutating action | AC-3 |

The entry package only holds the version:

<!-- file: lib/Lazysite/Mod/Remap.pm -->
```perl
package Lazysite::Mod::Remap;

# The remap module's root package (module.json "entry"). It holds the version
# and nothing else; the registry builder checks that $VERSION equals the
# manifest's "version". Handlers live in Lazysite::Mod::Remap::Handlers and the
# pure rules logic in Lazysite::Mod::Remap::Rules.

use strict;
use warnings;

our $VERSION = '1.0.0';

1;
```
## 4. Step 6: the tests

`t/00-conformance.t`, generated and never edited:

<!-- file: t/00-conformance.t -->
```perl
#!/usr/bin/perl
# GENERATED by `lazysite module new`; do not edit (MODULE-SPEC 14.3 GT-1).
# C-20 refuses a copy that differs from the generator's output, and the gate
# never runs this file: it runs the kit shipped with core against the module.
use strict;
use warnings;
use Lazysite::Module::Test qw(conformance_ok);

conformance_ok();
```
`t/10-rules.t` tests the pure logic and runs today with only Test::More
(`prove -I examples/remap/lib examples/remap/t/10-rules.t`).
`t/20-redirect.t` drives the hook black-box through both adapters:

<!-- file: t/20-redirect.t -->
```perl
#!/usr/bin/perl
# Black-box behaviour of the request.unmatched hook, through the core's CGI
# adapter (the kit's default) and again through the FastCGI adapter in one
# process, so per-process caching cannot hide a stale rule.
use strict;
use warnings;
use Test::More;
use Lazysite::Module::Test qw(test_site);

for my $mode (qw(cgi pool)) {
    subtest "adapter $mode" => sub {
        my $site = test_site(
            modules => ['remap'],
            mode    => $mode,
            content => { 'index.md' => "---\ntitle: Home\n---\nHome", 'web/real.md' => "---\ntitle: Real\n---\nReal" },
            stores  => { 'remap/rules.conf' => "www.example.com /web https://backend.example.com 301\n" },
        );

        my $res = $site->request( GET => '/web/login?next=%2Fa', host => 'www.example.com' );
        is $res->status, 301, 'a matching path is redirected with the rule code';
        is $res->header('Location'), 'https://backend.example.com/login?next=%2Fa', 'path remainder and query kept';
        is $res->access_record->{rr}, '/web', 'the rule is recorded in the access log as rr';
        ok $res->has_security_headers, 'core applied the security headers to the module response';

        is $site->request( GET => '/web/real', host => 'www.example.com' )->status, 200,
            'a real page under the prefix wins over the rule';
        is $site->request( GET => '/web/login', host => 'other.example.com' )->status, 404,
            'another host is not redirected';
        is $site->request( POST => '/web/login', host => 'www.example.com' )->status, 404,
            'POST is not redirected (when.methods)';

        $site->write_store( 'remap/rules.conf', "www.example.com /web /local 302\n" );
        $res = $site->request( GET => '/web/x', host => 'www.example.com' );
        is $res->header('Location'), '/local/x', 'a changed rules file is seen by the next request in the same process';

        $site->disable('remap');
        is $site->request( GET => '/web/x', host => 'www.example.com' )->status, 404,
            'switched off, the module answers nothing';
    };
}

done_testing;
```
`t/30-actions.t` covers the actions as operator, scoped token and unscoped
token (SM975), the core gate refusing a caller without `manage_domains`, the
audit row and the counts from the access log. `t/40-security.t` covers the
threats in `SECURITY.md` that the generic corpus does not: open redirect through
the query, header injection through the path, planting a dangerous destination
through a save, escaping of the redirect body.

## 5. Step 7: the documents

`README.md`, `CHANGELOG.md` and `SECURITY.md` are in `examples/remap/`.
`SECURITY.md`'s threats table names the test for each control, and states the
tier and the data held.

## 6. What the migration deletes

When `remap` moves (wave W1, `MIGRATION.md` phase 3):

- `extensions/remap.pl` becomes unnecessary once the legacy index is gone (the
  generated manifest answers for `extensions/remap.pl` through `legacy_key`).
- `lib/Lazysite/Remap.pm` and `lib/Lazysite/Manager/Remap.pm` are deleted; their
  logic is in the module.
- The two rows in `ControlApi/Actions.pm`, the two branches in
  `lazysite-manager-api.pl` and its lazy-load entry (`lazysite-manager-api.pl:102`) are deleted (the
  registry carries the actions).
- In the processor, `_remap_redirect`'s call site becomes a seam calling the
  dispatcher for `request.unmatched` (`MIGRATION.md` 3.4); the marked copy
  `_remap_parse` and `t/lint/129` are deleted. `starter/manager/remap.md` moves
  to `modules/remap/manager/remap.md`.

## 7. Checking the example

`tmp/schema-check.pl` validates
`examples/remap/module.json` and the positive cases in `tmp/schema-cases/`
against the schema with a small validator (the keyword subset
`Lazysite::Core::Schema` implements), together with mutated manifests that
must be refused. `tmp/spec-check.pl` checks
that the manifest's points and capabilities match the remap row of
`MODULE-MAP.md`, that every point's contribution capability is declared, that
the code declares the capability of every `$ctx` service it calls, that it
contains none of the coarse forbidden patterns, that `files_sha256` equals the
tree digest, and that the copies in this document equal the files.

# Second worked example: a public contact relay (`contact-relay`)

The second example is a module with no counterpart in today's tree, chosen to
exercise what `remap` does not: a public POST route protected by core's visitor
token, a key core holds for the module, an outside-service secret, a rate
limit, and egress that core performs. It is the submit path of
`forms` reduced to one fixed form. Its files are in `examples/contact-relay/`
and are checked like `remap`'s (section 7, and section 13 below).

## 8. Steps 1 and 2: points, tier and names

| The feature must | Point | Contributes with |
|---|---|---|
| Put a contact form on any page | `markdown.block` (`::: contact-relay`), baked into the page cache | `render.block` |
| Accept the form from anonymous visitors | `request.route` `POST /contact-relay/send`, `access: "public"`, `csrf: "visitor_token"` | `route.serve` |
| Tell the visitor what happened | `request.route` `GET /contact-relay/done` | `route.serve` |
| Let an operator check a reference a visitor quotes | `api.action` `contact-relay-check` | `action.serve` |

Service capabilities: `request.body` (read the form), `rate.limit` (an hourly
allowance per address), `crypto.own` (sign and verify references with a key
core holds), `secrets.own` (the webhook's bearer token) and `egress.operator`
(the call to the host the operator configured). None of them isolates the
module (MODULE-SPEC 10.3 T-1): it opens no socket, runs no program and loads
no I/O library, because core makes the one HTTPS call for it. So it is
in-process, carries no `isolation` block, and runs on every host. No
capability is elevated, so no policy entry is needed.

Why not session CSRF: the form is on a public, cached page, so it cannot carry
a per-user token. Core's visitor token (MODULE-SPEC 7.1 RT-3, `CORE.md` 5.16)
is an hourly MAC over host and form, the same for every visitor, baked into
the cached page and checked with the request's origin before the handler runs.
R-25 requires it (or `signed_body`) on every public non-safe route.

## 9. Step 4: the manifest

<!-- file: contact-relay/module.json -->
```json
{
  "manifest": 1,
  "id": "contact-relay",
  "name": "Contact form relay",
  "summary": "A contact form for public pages that relays each accepted message to one operator-configured HTTPS webhook and stores nothing. Illustrative module for the second worked example: a public POST route with core's visitor token, a core-held key, egress core performs, an outside-service secret and a rate limit.",
  "version": "1.0.0",
  "core_api": "^1.0",
  "class": "bundled",
  "switchable": true,
  "default_enabled": false,
  "namespaces": ["contact-relay"],
  "entry": "Lazysite::Mod::ContactRelay",
  "capabilities": [
    "request.body",
    "rate.limit",
    "crypto.own",
    "secrets.own",
    "egress.operator",
    "route.serve",
    "render.block",
    "action.serve"
  ],
  "config": {
    "keys": [
      {
        "key": "contact_relay_webhook_url",
        "type": "url",
        "label": "Webhook URL (https only)",
        "note": "Each accepted message is sent here as one JSON POST.",
        "default": "",
        "validate": "Lazysite::Mod::ContactRelay::Handlers::validate_webhook"
      },
      {
        "key": "contact_relay_token",
        "type": "password",
        "label": "Webhook bearer token",
        "secret": "webhook_token"
      },
      {
        "key": "contact_relay_per_hour",
        "type": "integer",
        "label": "Messages accepted per visitor address per hour",
        "default": 5,
        "min": 1,
        "max": 20
      }
    ]
  },
  "secrets": [
    { "name": "webhook_token", "description": "Bearer token the webhook receiver expects in the Authorization header." }
  ],
  "crypto_keys": [
    { "name": "ref", "purpose": "Signs the reference a visitor is shown, so an operator can tell a genuine reference from an invented one.", "rotate_days": 365 }
  ],
  "egress": {
    "operator_hosts_from": ["contact_relay_webhook_url"],
    "ports": [443],
    "content_chosen": false,
    "timeout_ms": 5000,
    "max_calls_per_request": 1
  },
  "rate_buckets": [
    { "name": "contact_relay_sent", "limit": 20, "window_s": 3600, "max_keys": 10000, "limit_key": "contact_relay_per_hour" }
  ],
  "contributes": {
    "routes": [
      {
        "path": "/contact-relay/send",
        "match": "exact",
        "methods": ["POST"],
        "handler": "Lazysite::Mod::ContactRelay::Handlers::send",
        "access": "public",
        "public_reason": "public_form",
        "csrf": "visitor_token",
        "execution": "warm_fork",
        "max_body_kb": 16,
        "timeout_s": 10
      },
      {
        "path": "/contact-relay/done",
        "match": "exact",
        "methods": ["GET", "HEAD"],
        "handler": "Lazysite::Mod::ContactRelay::Handlers::done",
        "access": "public",
        "public_reason": "public_form",
        "csrf": "safe_methods_only",
        "execution": "inline",
        "max_body_kb": 0,
        "timeout_s": 5
      }
    ],
    "blocks": [
      { "name": "contact-relay", "handler": "Lazysite::Mod::ContactRelay::Handlers::block", "bakes": true, "per_viewer": false, "markup": "sanitised" }
    ],
    "actions": [
      {
        "name": "contact-relay-check",
        "handler": "Lazysite::Mod::ContactRelay::Handlers::check",
        "description": "Say whether a reference a visitor quotes was issued by this site, and when.",
        "gate": ["manage_forms"],
        "cookie_cap": "manage_forms",
        "mutates": false,
        "params": [
          { "name": "ref", "in": "any", "required": true, "schema": { "type": "string", "maxLength": 80 } }
        ]
      }
    ]
  },
  "performance": {
    "preload": "none",
    "execution": "warm_fork",
    "file_scope_state": "none",
    "budget": {
      "compile_cpu_ms": 15,
      "rss_kb": 1024,
      "cgi_modules_hot": 0,
      "execs_per_request": 0,
      "hooks": {
        "request.route": { "cpu_p95_us": 5000 },
        "markdown.block": { "cpu_p95_us": 500 },
        "api.action": { "cpu_p95_us": 1000 }
      }
    }
  },
  "security": {
    "handles_credentials": true,
    "writes_site": false,
    "threat_notes": "SECURITY.md",
    "personal_data": [
      { "data": "A visitor's name, e-mail address and message", "where": "Not stored: relayed to the configured webhook in the request that received it", "retention": "Not stored" },
      { "data": "A keyed hash of the visitor address", "where": "Core's rate bucket contact_relay_sent", "retention": "One hour (the bucket window)" }
    ]
  },
  "i18n": { "default": "en", "languages": ["en"] },
  "docs": { "readme": "README.md", "changelog": "CHANGELOG.md", "security": "SECURITY.md" },
  "tests": { "dir": "t", "conformance": true },
  "files_sha256": "1021766f6dec4d92554d64d721ea1db2b205bf0c2a30910c33d0cdb603240097"
}
```
Points to notice:

- `csrf: "visitor_token"` with no `visitor_token` object: the form id is the
  module id; core refuses a missing, forged, other-form, other-host, stale
  (older than the previous hour) or cross-site token with 403 before `send`
  runs.
- `rate_buckets[].limit_key` lets the operator lower the hourly allowance
  (`contact_relay_per_hour`, at most the bucket's 20) without a manifest
  change; the handler passes it as `limit`.
- `crypto_keys` declares the key `ref`; core creates it at install, rotates it
  yearly and verifies against the previous key as well.
- `egress.operator_hosts_from` names the config key whose host is the only
  destination; `max_calls_per_request` is 1.
- `security.personal_data` says what the module holds: nothing in its own
  storage, a keyed address hash in core's rate bucket for one hour.

## 10. Step 5: the code

The pure part (normalising and checking the form, the payload, the reference
format, the return path), which needs no `$ctx` and is tested without core:

<!-- file: contact-relay/lib/Lazysite/Mod/ContactRelay/Message.pm -->
```perl
package Lazysite::Mod::ContactRelay::Message;

# The contact relay's message rules. PURE - no I/O, no context, no clock, no
# state - so every rule is tested on its own (t/10-message.t runs with only
# Test::More) and the handlers stay thin.

use strict;
use warnings;

our $VERSION = '1.0.0';

my %MAX = ( name => 100, email => 254, message => 5000 );
my $EMAIL_RE = qr/\A[^\s\@<>()\[\],;:"\\]{1,64}\@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+\z/;
my $REF_RE   = qr/\ACR-([0-9]{9,11})-([0-9a-f]{32})-([0-9a-f]{32})\z/;
my @OUTCOMES = qw(sent rate invalid retry unavailable);

# normalise(\%form) -> ( \%message, \@errors, $spam )
# %form is core's parsed body (name -> characters). The honeypot field
# "website" is hidden from people; anything in it marks the post as spam,
# which the caller answers exactly like a success and relays nowhere.
sub normalise {
    my ($form) = @_;
    $form = {} unless ref $form eq 'HASH';
    my $spam = ( defined $form->{website} && length $form->{website} ) ? 1 : 0;
    my ( %m, @errors );
    for my $f (qw(name email message)) {
        my $v = $form->{$f};
        $v = $v->[0] if ref $v eq 'ARRAY';    # a repeated field: the first value counts
        $v = '' unless defined $v && !ref $v;
        if ( $f eq 'message' ) {
            $v =~ s/\r\n?/\n/g;
            $v =~ s/[^\P{Cc}\n\t]//g;         # control characters other than line feed and tab
        }
        elsif ( $v =~ /[\r\n]/ ) {
            push @errors, { field => $f, code => 'line_break' };
            next;
        }
        else { $v =~ s/\p{Cc}//g }
        $v =~ s/\A\s+|\s+\z//g;
        if ( !length $v )              { push @errors, { field => $f, code => 'required' }; next }
        if ( length $v > $MAX{$f} )    { push @errors, { field => $f, code => 'too_long' }; next }
        if ( $f eq 'email' && $v !~ $EMAIL_RE ) { push @errors, { field => $f, code => 'email' }; next }
        $m{$f} = $v;
    }
    return ( \%m, \@errors, $spam );
}

# The body sent to the webhook. Core encodes it as JSON ($ctx->http->post json =>).
sub payload {
    my ( $msg, $ref, $host, $received ) = @_;
    return { site => $host, ref => $ref, received => $received, name => $msg->{name}, email => $msg->{email}, message => $msg->{message} };
}

# A reference: issue time, a random nonce, and a tag core computes
# with this module's "ref" key. ref_message is what the tag signs.
sub ref_message {
    my ( $issued, $nonce_hex ) = @_;
    return "contact-relay-ref|$issued|$nonce_hex";
}

sub format_ref {
    my ( $issued, $nonce_hex, $tag_hex ) = @_;
    return "CR-$issued-$nonce_hex-$tag_hex";
}

# parse_ref($text) -> { issued, nonce_hex, tag_hex } or undef
sub parse_ref {
    my ($ref) = @_;
    return undef unless defined $ref && !ref $ref && $ref =~ $REF_RE;
    return { issued => $1 + 0, nonce_hex => $2, tag_hex => $3 };
}

# The page to return to: a same-site absolute path, never '//host', never a
# scheme, never '..'; anything else gives '/'. The value comes from the request,
# so this is the only check between it and a Location header (MODULE-SPEC S-12).
sub safe_return {
    my ($p) = @_;
    return '/' unless defined $p && !ref $p;
    return '/' unless $p =~ m{\A/(?!/)[A-Za-z0-9._~/-]{0,500}\z};
    return '/' if $p =~ m{(?:\A|/)\.\.(?:/|\z)};
    return $p;
}

sub valid_outcome {
    my ($o) = @_;
    return ( defined $o && grep { $_ eq $o } @OUTCOMES ) ? 1 : 0;
}

# The "done" page's query: outcome from a closed set, the reference if any, the
# page to go back to.
sub done_location {
    my ( $outcome, $ref, $back ) = @_;
    die "unknown outcome\n" unless valid_outcome($outcome);
    my $q = "outcome=$outcome";
    $q .= "&ref=$ref" if defined $ref;
    $q .= '&back=' . _pct( safe_return($back) );
    return "/contact-relay/done?$q";
}

sub _pct {
    my ($s) = @_;
    $s =~ s/([^A-Za-z0-9._~\/-])/sprintf('%%%02X', ord $1)/ge;
    return $s;
}

# A webhook URL the operator may save: https, a host name, no user part.
sub valid_webhook {
    my ($url) = @_;
    return 0 unless defined $url && !ref $url;
    return 0 if $url =~ /[\s"'<>\\]/;
    return $url =~ m{\Ahttps://[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?(?::443)?(?:/[^?#]*)?(?:\?[^#]*)?\z} ? 1 : 0;
}

1;
```
The handlers:

<!-- file: contact-relay/lib/Lazysite/Mod/ContactRelay/Handlers.pm -->
```perl
package Lazysite::Mod::ContactRelay::Handlers;

# The contact relay's handlers, each named in module.json and called as
# ( $ctx, $args ). The module is in-process (it holds no socket, program or
# io_deps; MODULE-SPEC 10.3 T-1). Nothing here opens a file or a socket, reads
# %ENV, prints, or holds a key: the webhook call is made by core ($ctx->http),
# the reference is signed by core ($ctx->crypto), the visitor token is minted
# and checked by core (csrf: visitor_token).

use strict;
use warnings;
use Lazysite::Module::API qw(esc_html esc_attr);
use Lazysite::Mod::ContactRelay::Message ();

our $VERSION = '1.0.0';

my $FORM_ID = 'contact-relay';
my $BUCKET  = 'contact_relay_sent';

# --- markdown.block "contact-relay" ----------------------------------------
#
# Baked into the page cache (bakes: true): the markup is the same for every
# visitor, the token included (core's hourly token, MODULE-SPEC 8.5).
sub block {
    my ( $ctx, $args ) = @_;
    my $back = Lazysite::Mod::ContactRelay::Message::safe_return( $args->{page}{path} );
    my $t    = sub { esc_html( $ctx->t( 'contact-relay.form.' . $_[0] ) ) };
    my $html = join "\n",
        '<form class="lazysite-form contact-relay" method="post" action="/contact-relay/send">',
        '<fieldset>',
        '<legend>' . $t->('legend') . '</legend>',
        $ctx->visitor_token->field($FORM_ID),
        '<input type="hidden" name="return" value="' . esc_attr($back) . '">',
        '<label for="cr-name">' . $t->('name') . '</label>',
        '<input id="cr-name" type="text" name="name" maxlength="100" required autocomplete="name">',
        '<label for="cr-email">' . $t->('email') . '</label>',
        '<input id="cr-email" type="email" name="email" maxlength="254" required autocomplete="email">',
        '<label for="cr-message">' . $t->('message') . '</label>',
        '<textarea id="cr-message" name="message" maxlength="5000" rows="6" required></textarea>',
        '<div class="lazysite-visually-hidden" aria-hidden="true">',
        '<label for="cr-website">' . $t->('leave_empty') . '</label>',
        '<input id="cr-website" type="text" name="website" tabindex="-1" autocomplete="off">',
        '</div>',
        '<button type="submit">' . $t->('send') . '</button>',
        '</fieldset>',
        '</form>';
    return { html => $html };
}

# --- request.route POST /contact-relay/send ----------------------------------
#
# Core has already: capped the body (16 KB), checked the visitor token (MAC,
# host, form, this hour or the previous one), checked Origin and
# Sec-Fetch-Site, and put the token's facts in $args->{visitor_token}.
sub send {
    my ( $ctx, $args ) = @_;
    my $req  = $ctx->request;
    my $form = $req->body_form;
    my $back = Lazysite::Mod::ContactRelay::Message::safe_return( $form->{return} );
    my $go   = sub { $ctx->response->redirect( 303, Lazysite::Mod::ContactRelay::Message::done_location( $_[0], $_[1], $back ) ) };

    # Unknown addresses share one allowance (MODULE-SPEC 8.5): never a bypass.
    my $who   = $req->address // '-';
    my $limit = $ctx->config->get('contact_relay_per_hour');
    my ($count) = $ctx->rate->peek( $BUCKET, $who );
    return $go->('rate') if $count >= $limit;

    my ( $msg, $errors, $spam ) = Lazysite::Mod::ContactRelay::Message::normalise($form);
    if ($spam) {
        $ctx->log->info('contact-relay honeypot filled; nothing relayed');
        return $go->('sent');    # the same answer as a success: no hint which control fired
    }
    return $go->('invalid') if @$errors;

    my $url = $ctx->config->get('contact_relay_webhook_url');
    return $go->('unavailable') unless $ctx->secrets->has('webhook_token') && Lazysite::Mod::ContactRelay::Message::valid_webhook($url);

    my $now   = $ctx->now;
    my $nonce = unpack 'H*', $ctx->random_bytes(16);
    my $tag   = $ctx->crypto->sign( 'ref', Lazysite::Mod::ContactRelay::Message::ref_message( $now, $nonce ), bytes => 16 );
    my $ref   = Lazysite::Mod::ContactRelay::Message::format_ref( $now, $nonce, $tag );

    my $res = eval {
        $ctx->http->post(
            $url,
            json    => Lazysite::Mod::ContactRelay::Message::payload( $msg, $ref, $req->host, $now ),
            headers => { Authorization => 'Bearer ' . $ctx->secrets->get('webhook_token') },
        );
    };
    if ( !$res ) {
        my $err  = $@;
        my $kind = ref $err ? $err->kind : 'internal';
        die $err unless $kind =~ /\Aegress_/;    # rethrow: anything but a remote failure is a fault
        $ctx->log->warn( 'contact-relay webhook unreachable', kind => $kind );
        return $go->('retry');
    }
    if ( $res->{status} < 200 || $res->{status} > 299 ) {
        $ctx->log->warn( 'contact-relay webhook refused', status => $res->{status} );
        return $go->('retry');
    }

    # Only a relayed message spends the visitor's allowance (peek, then hit).
    $ctx->rate->hit( $BUCKET, $who, limit => $limit );
    $ctx->log->info( 'contact-relay relayed', ref => $ref );
    return $go->( 'sent', $ref );
}

# --- request.route GET /contact-relay/done -----------------------------------
sub done {
    my ( $ctx, $args ) = @_;
    my $req     = $ctx->request;
    my $outcome = $req->query('outcome');
    $outcome = 'invalid' unless Lazysite::Mod::ContactRelay::Message::valid_outcome($outcome);
    my $ref  = Lazysite::Mod::ContactRelay::Message::parse_ref( $req->query('ref') ) ? $req->query('ref') : undef;
    my $back = Lazysite::Mod::ContactRelay::Message::safe_return( $req->query('back') );
    my $body = join "\n",
        '<p>' . esc_html( $ctx->t("contact-relay.outcome.$outcome") ) . '</p>',
        ( $ref ? '<p>' . esc_html( $ctx->t( 'contact-relay.outcome.ref', ref => $ref ) ) . '</p>' : () ),
        '<p><a href="' . esc_attr($back) . '">' . esc_html( $ctx->t('contact-relay.outcome.back') ) . '</a></p>';
    return $ctx->response->html( $outcome eq 'rate' ? 429 : 200, $body );
}

# --- api.action contact-relay-check ------------------------------------------
sub check {
    my ( $ctx, $args ) = @_;
    my $p = Lazysite::Mod::ContactRelay::Message::parse_ref( $args->{params}{ref} )
        or return $ctx->refuse( invalid => $ctx->t('contact-relay.err.ref_format'), field => 'ref' );
    my $ok = $ctx->crypto->verify( 'ref', Lazysite::Mod::ContactRelay::Message::ref_message( $p->{issued}, $p->{nonce_hex} ), $p->{tag_hex} );
    return $ctx->ok( genuine => $ok ? 1 : 0, issued => $ok ? $p->{issued} : undef );
}

# --- config.keys validate ------------------------------------------------------
sub validate_webhook {
    my ( $ctx, $args ) = @_;
    my $v = $args->{value};
    return $ctx->decline if !defined $v || $v eq '' || Lazysite::Mod::ContactRelay::Message::valid_webhook($v);
    return $ctx->refuse( invalid => $ctx->t('contact-relay.err.webhook_https'), field => $args->{key} );
}

1;
```
Points to notice:

- The block emits `$ctx->visitor_token->field('contact-relay')`; it never
  makes a token itself (it has no key) and the page stays cacheable.
- The reference's nonce comes from `$ctx->random_bytes`, never from the token
  (the token is public and the same for everyone in an hour).
- `send` peeks at the allowance first and spends it only after the webhook
  accepted the message (MODULE-SPEC 8.5), so a visitor is not charged for the
  site's failure. An absent address uses the shared key `'-'`.
- A filled honeypot is answered exactly like a success.
- The webhook call is in an `eval`, and every error that is not an `egress_*`
  error is rethrown (F-05 allows `die $err` of a caught error): a remote
  failure is an outcome for the visitor, anything else is a fault the breaker
  counts (RE-3).
- Functions of the pure package are called by their full name: a method call
  on a package name held in a variable is refused (F-07).
- The redirect target is built from the form's `return` field only after
  `safe_return` reduced it to a same-site path, and core's `redirect`
  re-checks it (S-12).

## 11. Step 6: the tests

`t/00-conformance.t` is the generated file of MODULE-SPEC 14.3 GT-1, the same
bytes as `remap`'s. `t/10-message.t` tests the pure package and runs today
with only Test::More
(`prove -I examples/contact-relay/lib examples/contact-relay/t/10-message.t`).
`t/20-send.t` drives the form through both adapters with the kit's HTTP
recorder:

<!-- file: contact-relay/t/20-send.t -->
```perl
#!/usr/bin/perl
# Black-box behaviour of the send route, through the CGI and the FastCGI
# adapters. The webhook is the kit's HTTP recorder: a test that reaches the
# network fails (C-17).
use strict;
use warnings;
use Test::More;
use Lazysite::Module::Test qw(test_site fake_http);

my $HOOK = 'https://hooks.example.org/in/contact';

for my $mode (qw(cgi pool)) {
    subtest "adapter $mode" => sub {
        my $http = fake_http( "POST $HOOK" => { status => 204 } );
        my $site = test_site(
            modules => ['contact-relay'],
            mode    => $mode,
            http    => $http,
            now     => 1_765_440_000,
            content => { 'contact.md' => "---\ntitle: Contact\n---\n::: contact-relay\n:::\n" },
            conf    => { contact_relay_webhook_url => $HOOK, contact_relay_per_hour => 2 },
            secrets => { 'contact-relay/webhook_token' => 'tok-123' },
        );

        my $page = $site->request( GET => '/contact', host => 'www.example.org' );
        is $page->status, 200, 'the page with the block is served';
        my $token = $page->form_field( 'contact-relay', 'lzs_vt' );
        ok $token, 'the served page carries the visitor token';
        like $page->body, qr/name="website"/, 'the honeypot field is in the form';

        my %form = ( lzs_vt => $token, return => '/contact', name => 'Ada', email => 'ada@example.org', message => 'Hello' );
        my $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org', address => '192.0.2.10',
            form => \%form, headers => { Origin => 'https://www.example.org' } );
        is $res->status, 303, 'accepted messages are answered with a redirect';
        like $res->header('Location'), qr{\A/contact-relay/done\?outcome=sent&ref=CR-\d+-[0-9a-f]{32}-[0-9a-f]{32}&back=/contact\z},
            'to the done page with a reference';
        my @calls = $http->calls;
        is scalar @calls, 1, 'one webhook call';
        is $calls[0]{headers}{authorization}, 'Bearer tok-123', 'the secret is sent to the webhook only';
        is $calls[0]{json}{email}, 'ada@example.org', 'payload carries the message';
        is( ( $site->rate_state('contact_relay_sent')->{'192.0.2.10'} // 0 ), 1, 'one relayed message spent one allowance' );

        $site->advance(7300);    # past the previous hour bucket
        $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org', address => '192.0.2.10',
            form => \%form, headers => { Origin => 'https://www.example.org' } );
        is $res->status, 403, 'a token older than the previous hour is refused by core';
        is $res->refusal, 'forbidden', 'in the house shape';
        is scalar( $http->calls ), 1, 'and nothing was relayed';
    };
}

subtest 'refusals the visitor can fix, and remote failures' => sub {
    my $http = fake_http( "POST $HOOK" => { status => 500 } );
    my $site = test_site(
        modules => ['contact-relay'],
        http    => $http,
        conf    => { contact_relay_webhook_url => $HOOK, contact_relay_per_hour => 1 },
        secrets => { 'contact-relay/webhook_token' => 'tok-123' },
    );
    my $post = sub {
        my (%f) = @_;
        return $site->request( POST => '/contact-relay/send', host => 'www.example.org', address => '192.0.2.20',
            form => { lzs_vt => $site->visitor_token( 'contact-relay', age_s => 10 ), return => '/c', name => 'n', email => 'e@x.example', message => 'm', %f } );
    };
    like $post->( email => 'nope' )->header('Location'), qr/outcome=invalid/, 'an invalid address gives outcome invalid';
    like $post->()->header('Location'), qr/outcome=retry/, 'a webhook 500 gives outcome retry';
    is( ( $site->rate_state('contact_relay_sent')->{'192.0.2.20'} // 0 ), 0, 'a message that was not relayed spends nothing' );

    $http->route( "POST $HOOK" => { status => 204 } );
    like $post->()->header('Location'), qr/outcome=sent/, 'sent once the webhook answers';
    like $post->()->header('Location'), qr/outcome=rate/, 'the second message in the hour is refused (limit 1)';

    $http->route( "POST $HOOK" => { fail => 'egress_timeout' } );
    $site->advance(3601);
    like $post->()->header('Location'), qr/outcome=retry/, 'a webhook timeout gives outcome retry, not a fault';
    is $site->breaker_state('contact-relay')->{'request.route'}{faults}, 0, 'and is not counted as a module fault';
};

subtest 'spam is answered like a success and relayed nowhere' => sub {
    my $http = fake_http( "POST $HOOK" => { status => 204 } );
    my $site = test_site( modules => ['contact-relay'], http => $http,
        conf => { contact_relay_webhook_url => $HOOK }, secrets => { 'contact-relay/webhook_token' => 't' } );
    my $res = $site->request( POST => '/contact-relay/send', host => 'www.example.org',
        form => { lzs_vt => $site->visitor_token( 'contact-relay', age_s => 10 ), return => '/', name => 'n', email => 'e@x.example', message => 'm', website => 'x' } );
    like $res->header('Location'), qr/outcome=sent/, 'same outcome as a success';
    is scalar( $http->calls ), 0, 'nothing relayed';
};

subtest 'the reference check action' => sub {
    my $http = fake_http( "POST $HOOK" => { status => 204 } );
    my $site = test_site( modules => ['contact-relay'], http => $http,
        conf => { contact_relay_webhook_url => $HOOK }, secrets => { 'contact-relay/webhook_token' => 't' } );
    my $loc = $site->request( POST => '/contact-relay/send', host => 'www.example.org',
        form => { lzs_vt => $site->visitor_token( 'contact-relay', age_s => 10 ), return => '/', name => 'n', email => 'e@x.example', message => 'm' } )->header('Location');
    my ($ref) = $loc =~ /ref=([^&]+)/;
    my $op = $site->operator;
    is $site->action( 'contact-relay-check', as => $op, params => { ref => $ref } )->{genuine}, 1, 'an issued reference is genuine';
    ( my $forged = $ref ) =~ s/.\z/ $& eq '0' ? '1' : '0' /e;
    is $site->action( 'contact-relay-check', as => $op, params => { ref => $forged } )->{genuine}, 0, 'one changed character is not';
    is $site->action( 'contact-relay-check', as => $site->user( name => 'u', caps => [] ), params => { ref => $ref } )->{http_status}, 403,
        'a caller without manage_forms is refused by the core gate';
};

done_testing;
```
`t/30-security.t` covers the threats in `SECURITY.md`: cross-site and token
failures refused before the handler, nothing from the request reaching the
`Location` header or the done page unescaped, the webhook token only in the
call to the webhook (canary), egress only to the configured host, and
references that cannot be minted without core.

## 12. Step 7: the documents

`README.md`, `CHANGELOG.md` and `SECURITY.md` are in
`examples/contact-relay/`. `SECURITY.md` states the tier and why, the
residual risk of the in-process tier, a threats table with a test per control,
and the data held.

## 13. Checking the second example

`tmp/schema-check.pl` validates `examples/contact-relay/module.json` like
every example manifest. `tmp/spec-check.pl` checks that every point it
contributes to is in the catalogue and that it declares each point's
contribution capability, that the code declares the capability of every
`$ctx` service it calls (`crypto`, `secrets`, `http`, `rate`, the body
readers), that the tier computed from its capabilities is in-process and the
manifest carries no `isolation` block, that `csrf` is `visitor_token` on its
public POST route, that the code is free of the coarse forbidden patterns,
that `files_sha256` equals the tree digest, and that the copies in this
document equal the files. `tmp/v3-syntax.sh` compiles every file against stub
kit and API packages and runs `t/10-message.t`.

## 14. A program module: the declaration only

Neither example runs a program. This section shows what review 09's blind
author of `git-sync` had to invent: the parts of a manifest and a handler for a
module that runs a networked program with a credential (MODULE-SPEC 9.5,
ST-9). It is a fragment, not a module, and is not checked by the scripts.

```json
{
  "capabilities": ["process.exec", "secrets.own", "egress.operator",
                   "content.read", "content.write", "storage.own",
                   "action.serve", "identity.read", "service.call"],
  "deps": { "bins": [ { "name": "git", "package": "git", "profile": "git" } ] },
  "isolation": { "egress": "direct", "direct_reason": "program_opens_own_socket",
                 "dns": "direct", "max_concurrent": 2 },
  "egress": { "operator_hosts_from": ["git_sync_remote_url"], "ports": [443] },
  "secrets": [ { "name": "token", "description": "Access token for the remote." } ],
  "storage": [ { "name": "mirror", "path": "git-sync/mirror/", "kind": "work",
                 "backup": "none", "rebuildable": true, "schema_version": 1 } ]
}
```

```perl
# In an action handler (isolated, so this runs in the call child, cwd the
# work area). The token reaches git on descriptor 3 through the profile's
# askpass helper: never in @args, the environment or a file.
my $r = $ctx->exec->run( 'git', [ 'push', 'origin', 'HEAD:refs/heads/' . $branch ],
    timeout_s => 25, secret => 'token' );
return $ctx->ok( result => 'failed', detail => $r->{stderr} ) if $r->{exit} != 0;
```

Points to notice: `egress.operator` names the remote's host for the worker's
OS allowlist (the program, not `$ctx->http`, uses it); `dns: direct` because
git resolves the name itself; the `work` area holds the repository outside the
site tree, and content enters and leaves it only through `$ctx->content`; the
action is `mutates: true` (a program run is an observed effect, AC-6) with a
`timeout_s` that covers the call (AC-7); tests script git with
`fake_exec( 'git push' => { exit => 0 } )` (MODULE-SPEC 14.1).
