#!/usr/bin/perl
use strict;
use warnings;

# SM1144 (SM1082 T0): THE TIMING HELPER, loaded first so its `load` phase covers
# the modules below. The one file this script loads from the lib tree on the
# request path, and the only one: it has no dependency of its own but
# Time::HiRes, so ADR 0001's reason for keeping the render path module-free (a
# render that needs the whole Lazysite:: tree) does not apply to it. Found by the
# search every other surface uses (_lazy_lib's list) and OPTIONAL: a site whose
# lib cannot be found serves exactly as before, without timing.
our $TIMING;
BEGIN {
    require File::Basename;
    require Cwd;
    my $bin = File::Basename::dirname( Cwd::realpath(__FILE__) );
    my $doc = $ENV{DOCUMENT_ROOT} || $ENV{REDIRECT_DOCUMENT_ROOT} || '';
    # A search that stops at the first match, not the SM1078 candidate loop: that
    # rule puts the lib on @INC for good, and this script carries no global @INC
    # bootstrap (see _lazy_lib). SM1508: it stops, so a tree with its own lib makes
    # one stat, not four, and the failed stats no longer depend on how deep the
    # tree sits in a directory that has a lib of its own. The loop variable is
    # $try, not $cand: t/unit/lib/97 lifts the SM1078 rule by its `for my $cand`
    # line, and this search must not be mistaken for it.
    my $lib;
    for my $try ( "$bin/lib", "$bin/../lib", "$bin/../../lib", ( length $doc ? "$doc/../lib" : () ) ) {
        next unless -f "$try/Lazysite/Timing.pm";
        $lib = $try;
        last;
    }
    if ( defined $lib ) {
        local @INC = ( $lib, @INC );
        $TIMING = eval { require Lazysite::Timing; 1 } ? 1 : 0;
    }
}
use Text::MultiMarkdown;
use Template;
use File::Basename qw(dirname);
use File::Path     qw(make_path);
# P-1: LWP::UserAgent is require()d lazily inside fetch_url / fetch_oembed
# / fetch_remote_layout. These paths are rare relative to cache-hit
# traffic, so deferring the ~20ms of LWP module load keeps the hot path
# fast.
use Cwd    qw(realpath);
use Encode qw(decode);
# Socket + URI moved to Lazysite::Fetch (SM096): they backed only the SSRF guard,
# now on the lazily-loaded fetch path, so the hot render path no longer loads them.
use JSON::PP     qw(encode_json decode_json);
use Digest::SHA  qw(hmac_sha256_hex sha256 sha256_hex);
use MIME::Base64 qw(encode_base64);                           # SM352: CSP script hashes
use POSIX        qw(strftime);
use Fcntl        qw(O_WRONLY O_APPEND O_CREAT LOCK_EX LOCK_NB LOCK_UN);
use Socket       qw(inet_pton inet_ntop AF_INET AF_INET6);    # SM929: the request address
# SM140: first-party access log
# SM389: one registry regenerator

# SM944: the processor's areas, one part each in lazysite-processor/ beside this
# script. Required by ABSOLUTE PATH from where this file really is, never through
# @INC, so the render path stays as ADR 0001 keeps it: no Lazysite:: module and no
# lib tree. A part is package main and loads nothing; a missing one fails here.
BEGIN {
    my $parts = dirname( realpath(__FILE__) ) . '/lazysite-processor';
    for my $part (qw(front-matter.pm oembed.pm remap.pm components.pm ct-cache.pm gates.pm access-log.pm front-door.pm include.pm forms.pm output.pm request.pm sources.pm registries.pm render.pm layout.pm pipeline.pm acl.pm auth.pm app.pm extensions.pm)) {
        my $file = "$parts/$part";
        require $file;
    }
}

my $LOG_COMPONENT = 'processor';

# SM252: what stands in for the form timing token inside the CACHED html, until
# output_page mints a real pair on each response.
#
# These MUST be compile-time constants, not `our $X = '...'` further down the
# file. This script runs its main flow BEFORE the sub definitions below it, so a
# runtime assignment at the point of use has not executed yet and the variable is
# still empty when output_page reads it - and an empty pattern in s///g reuses
# the last successful match and fires at every position, which turned one page
# into 600KB of repeated HMAC. Found by probing the rendered page rather than by
# a test, because every assertion was reading an empty string and simply failing.
# (BEGIN rather than `use constant`, which the perlcritic profile rejects.)
our ( $FORM_TS_PLACEHOLDER, $FORM_TK_PLACEHOLDER );

BEGIN {
    $FORM_TS_PLACEHOLDER = '__LAZYSITE_FORM_TS__';
    $FORM_TK_PLACEHOLDER = '__LAZYSITE_FORM_TK__';
}

# --- Extension descriptor ---

if ( grep { $_ eq '--describe' } @ARGV ) {
    require JSON::PP;
    # SM042: the processor stays a registered CORE extension (the registry probes
    # lazysite-processor.pl + lazysite-auth.pl via --describe), but it no longer
    # carries the site-config schema. Site settings are now read and written
    # directly through the control API (config-read / config-set); config.md's
    # SITE_SCHEMA is the sole form definition, and config-set's allow-list is the
    # sole write gate. The old config_keys / config_schema here (mirrored by
    # config.md, a standing drift hazard) are retired.
    print JSON::PP::encode_json( {
            id   => 'lazysite',
            name => 'Site Configuration',
            description => 'Core lazysite.conf settings, managed on the Config page via the control API (config-read / config-set).',
            version     => '1.0',
            config_file => '',
            actions     => [],
    } );
    exit 0;
}

# --- Configuration ---

# SM944: `our` marks file-scope state a part in lazysite-processor/ reads; `my`
# is state only this script reads. A part is a separate file and cannot see a
# `my` here, and an `our` it declared for one would be a different, empty
# variable - t/lint/215 holds that line. Each is still initialised here, above
# the request dispatch, which runs before execution reaches anything below it.
our $DOCROOT = $ENV{DOCUMENT_ROOT} || $ENV{REDIRECT_DOCUMENT_ROOT}
    or die "DOCUMENT_ROOT not set\n";

# SM293: ASK where the engine tree is, do not compute one answer.
#
# A site migrates by MOVING the directory beside its docroot and nothing else -
# no config key, no flag day, no version gate - so both layouts work on the same
# code and an upgrade cannot half-migrate a site into an unbootable state.
#
# OUTSIDE WINS when both exist: a tree left inside the docroot is reachable by a
# front end that has not been told otherwise, which is the exposure being
# removed, so the engine governs the copy that is safe and `lazysite check`
# reports the one that is not.
#
# Module-free (ADR 0001 - the render path loads no Lazysite modules), mirroring
# Lazysite::Paths::lazysite_dir; t/lint/37 pins the pair, because a copy that
# drifts is how one directory comes to mean two things depending on who asks.
sub _lazysite_dir_for {
    my ($d) = @_;
    return '' unless defined $d && length $d;
    $d =~ s{/+\z}{};
    return '' unless length $d;
    my $leaf = $d;
    $leaf =~ s{\A.*/}{};         # basename, without File::Basename
    my $parent = $d;
    $parent =~ s{/[^/]*\z}{};    # dirname, likewise
    my $ext = "$parent/$leaf-lazysite";
    return -d $ext ? $ext : "$d/lazysite";
}
our $LAZYSITE_DIR = _lazysite_dir_for($DOCROOT);

# SM270: can THIS process write here? Ownership and mode arithmetic, never -w.
#
# -w answers for the real uid when the process is running as one identity and
# asking about another's reach, and under a no-suexec CGI those differ - which
# is the whole subject of the question. lazysite-check evaluates effective
# access the same way and for the same reason.
#
# Cheap on purpose: two stats, no fork, and only ever called on a manager page.
sub _cgi_can_write {
    my ($path) = @_;
    return 1 unless defined $path && length $path;
    my @st = stat $path or return 1;    # cannot stat: not our finding to report
    my ( $mode, $uid, $gid ) = @st[ 2, 4, 5 ];
    return 1 if $mode & 0002;                      # world-writable
    return 1 if $uid == $> && ( $mode & 0200 );    # owner
    return 1 if ( $mode & 0020 )                   # group, including supplementary
        && grep { $_ == $gid } ( $) =~ /(\d+)/g );
    return 0;
}
my $LAZYSITE_URI = "/lazysite";

# SM294: the front-door settings are DEPLOYMENT properties - they describe how
# the site is fronted, and are set once when the pool is spawned.
#
# They must be captured HERE, at file scope, for a reason that is easy to miss
# and impossible to see from a passing CGI test: under FastCGI, FCGI.pm REPLACES
# %ENV on every Accept() with that request's parameters. Anything the web server
# did not send is gone. So an $ENV{...} read inside the request loop sees the
# request, never the pool's environment, and a setting read there is silently
# always-off in exactly the deployment it exists for. $DOCROOT above is captured
# for the same reason. t/lint/43 pins it.
my $FRONT_DOOR     = $ENV{LAZYSITE_FRONT_DOOR} ? 1 : 0;
our $FRONT_CGIBIN   = $ENV{LAZYSITE_CGIBIN} // '';

# SM1499 (follow-up 2): the pool's log level, captured here for the same reason as
# the settings above. The pool unit sets LAZYSITE_LOG_LEVEL=WARN so a visitor's
# request does not leave an INFO line in the site's Apache error log (mod_proxy_fcgi
# logs every line a worker writes to stderr there, as AH01071; plain CGI's stderr
# goes to the server-wide log instead). A worker's %ENV is the request's, so the
# level the pool started with is read once, here, and put back at the start of each
# request - below the request's own LAZYSITE_LOG_LEVEL (a SetEnv) and below the
# site's log_level, which main() reads ($LOG_LEVEL_IS_POOL says the level in force is
# the pool's). Under plain CGI this is the request's own value, so
# handle_one_request puts nothing back.
my $POOL_LOG_LEVEL    = $ENV{LAZYSITE_LOG_LEVEL} // '';
my $LOG_LEVEL_IS_POOL = 0;
our $RELAY_TIMEOUT  = ( $ENV{LAZYSITE_RELAY_TIMEOUT} || 120 ) + 0;

# SM1534 (SM1512 R1): how many relayed requests may run at once in this pool, read once
# at start like the settings above. 0 (and a processor not started by the launcher) is no cap.
our $RELAY_MAX = ( $ENV{LAZYSITE_RELAY_MAX} || 0 ) + 0;
# Ruling 345: how long a request over the cap waits for a slot before the 503 (seconds; launcher default 5).
our $RELAY_WAIT     = ( $ENV{LAZYSITE_RELAY_WAIT} // 0 ) + 0;
# SM1512 R2 (n969): the nice value a relay's child runs at (RELAY_NICE= in the pool conf, 0-19);
# undef is no change, so a processor not started by the launcher renices nothing.
our $RELAY_NICE = ( defined $ENV{LAZYSITE_RELAY_NICE} && $ENV{LAZYSITE_RELAY_NICE} =~ /\A(?:[0-9]|1[0-9])\z/ ) ? $ENV{LAZYSITE_RELAY_NICE} + 0 : undef;
our $PREVIEW_COOKIE = 'lzs_preview';    # SM071: theme/layout preview cookie

# SM201: engine-required system pages (auth + error) are served with a fallback so
# a deleted or never-seeded content copy never 404s the sign-in / sign-up flow,
# and a content-rooted subdomain without its own copy still serves them.
# Resolution order: the per-domain content root, then the primary docroot root,
# then the protected engine default under lazysite/templates/system/ (code-
# shipped, DAV-blocklisted - an agent cannot delete it). The set is FIXED so an
# arbitrary missing page can never trigger the fallback.
#
# SM1048 (P-8): and the rest of the sign-in flow. A domain whose content root
# had no forgot.md answered /forgot - the login page's own "forgotten your
# password" link - with a 404, and /logout, where signing out lands, the same.
# Both stay seeded at the primary's root (SM939 keeps them on a bare install);
# their protected defaults are copies of those (t/integration/207 holds them
# equal).
#
# SM1043 (SM1034 phase 1a): `account` - the member's own account page - joins
# the set, so it renders in each domain's own layout and theme and restores
# itself if deleted. `account_page: disabled` in lazysite.conf withdraws the
# engine default (the page answers 404 unless a site wrote its own) and turns
# its me-* actions off with it.
# SM1118: and `maintenance`, the page a site in maintenance sends its visitors to.
# SM1295 (#340), SM1369 X4: and an identity provider's sign-in page (its declared
# `signin_page`, lazysite-processor/extensions.pm) - the ready-made page for a site
# whose sign-in is the provider's - served only while the provider says its sign-in
# is on, as `account` is only while account_page allows it. Point auth_redirect at
# it to send a visitor there for a page that needs a sign-in.
my %SYSTEM_PAGES = map { $_ => 1 } qw(login claim forgot logout account maintenance 402 403 404);

# SM1357: the set, for the registries part (registries.pm _registry_system_page),
# which leaves these pages out of the sitemap and the summary by default.
sub _system_page_names {
    return ( keys %SYSTEM_PAGES, map { s{\A/}{}r } @{ _provider_signin_paths() } );
}

sub _system_page_md {
    my ( $base, $croot ) = @_;
    return undef unless defined $base;
    my @provider = $SYSTEM_PAGES{$base} ? () : _provider_signin_page($base);
    return undef unless $SYSTEM_PAGES{$base} || @provider;
    return undef if $base eq 'account' && !_account_page_enabled();
    return undef if @provider          && !_provider_on(@provider);    # SM1295
    $croot = $DOCROOT unless defined $croot && length $croot;
    for my $cand ( "$croot/$base.md", "$DOCROOT/$base.md",
        "$LAZYSITE_DIR/templates/system/$base.md" )
    {
        return $cand if -f $cand;
    }
    return undef;
}

# SM1283: IS THIS SOURCE ONE OF THE ENGINE'S OWN PAGES?
#
# The render path confines a page's source to the content root (SM151), and the
# engine's protected pages are not under it once the engine tree has moved
# beside the docroot (SM293): <docroot>-lazysite/templates/system/claim.md
# resolves outside <docroot>, so every system page whose docroot copy was absent
# answered 404 on exactly the layout SM293 recommends - /claim and /login among
# them. The fallback chose the file and the confinement then refused it.
#
# Narrow on purpose, like SM382's engine-asset list: the real path must sit
# under one of the engine's page trees, resolved once, and only a source the
# fallback itself chose is asked about.
sub _engine_page_real {
    my ($real) = @_;
    return 0 unless defined $real && length $real;
    for my $tree ( "$LAZYSITE_DIR/templates/system", "$LAZYSITE_DIR/templates/docs" ) {
        my $t = realpath($tree);
        return 1 if defined $t && _path_under( $real, $t );
    }
    return 0;
}

# SM1284 (rulings 4, 27, 32): THE /docs MANUAL IS THE ENGINE'S.
#
# The docs - the agent briefings and the manual they link into - ship under
# lazysite/templates/docs/, versioned with the engine and refreshed by every
# upgrade, so a site that clears out its content for launch cannot take with it
# the pages the partner brief, .well-known/ai-partner and the MCP instructions
# send agents to. (theunited.community kept 30 of 70 pages by hand to keep the
# briefings' links alive.)
#
# Resolution order for a /docs/ path: the site's own page (its content root,
# its private store, or a .url page) - an operator's edited copy wins, and
# `lazysite check` says it shadows the engine's - then the engine's page, then
# 404. `/docs/x` names x.md, or x/index.md for a section, as the docs link to
# both. The set is everything under the tree, and only /docs/ can reach it.
our $ENGINE_DOCS_DIR = "$LAZYSITE_DIR/templates/docs";
our $ENGINE_DOC_RENDER;    # this request renders one (its scans see the tree)

sub _engine_doc_md {
    my ($base) = @_;
    return undef unless defined $base && $base =~ m{\Adocs(?:/(.*))?\z}s;
    my $rest = ( defined $1 && length $1 ) ? $1 : 'index';
    for my $cand ( "$ENGINE_DOCS_DIR/$rest.md", "$ENGINE_DOCS_DIR/$rest/index.md" ) {
        return $cand if -f $cand;
    }
    return undef;
}

# SM1285 (ruling 33): A NEW SITE HAS A HOME PAGE WITHOUT THE STARTER PAGES.
#
# The starter pages - the demos, the sample contact and members pages, and the
# starter's own welcome page - are opt-in (`--starter`), so a site provisioned
# without them had no index.md and answered its own front page with a 404.
# The engine's minimal home serves at / until the site writes an index.md, and
# from then on the site's page wins, as for /docs. Not a system page: the
# primary's home is never served on a content-rooted domain that has none - the
# engine's minimal one is.
our $ENGINE_HOME_MD = "$LAZYSITE_DIR/templates/system/home.md";

sub _engine_home_md {
    my ($base) = @_;
    return ( defined $base && $base eq 'index' && -f $ENGINE_HOME_MD ) ? $ENGINE_HOME_MD : undef;
}

# F0003: lazysite.conf path override
# Priority: --conf arg > LAZYSITE_CONF env var > default
my $CONF_OVERRIDE;
for my $i ( 0 .. $#ARGV ) {
    if ( $ARGV[$i] eq '--conf' && defined $ARGV[ $i + 1 ] ) {
        $CONF_OVERRIDE = $ARGV[ $i + 1 ];
        last;
    }
}
$CONF_OVERRIDE //= $ENV{LAZYSITE_CONF};

our $CONF_FILE = $CONF_OVERRIDE
    ? $CONF_OVERRIDE
    : "$LAZYSITE_DIR/lazysite.conf";

# SM1043: the account_page switch, for the account system page above.
# The switch is read here by the processor's own copy of
# Lazysite::Util::account_page_enabled - ADR 0001: the render path loads no
# modules - and t/unit/account/01 holds the two to one answer for every value.
sub _account_page_enabled {
    # SM1512 R3: the worker's held copy of the file.
    my $lines = _conf_lines( $CONF_FILE, '' ) or return 1;

    my $on = 1;
    for my $l (@$lines) {
        next unless $l =~ /^\s*account_page\s*:\s*(\S+)\s*$/;
        $on = ( $1 =~ /\A(?:disabled|off|no|false|0)\z/i ) ? 0 : 1;
        last;
    }
    return $on;
}

# SM1352: can this server verify a passkey? CryptX on @INC (its ECC class is the one
# every passkey path loads first). Looked up, never loaded: the render path stays
# free of it (ADR 0001), and a template that never asks never looks. The sign-in
# and setup pages offer a passkey only when this is true. Here, not in a part,
# because a part touches no @INC (t/lint/215).
sub _passkeys_available {
    for my $d (@INC) {
        next     if ref $d;
        return 1 if -f "$d/Crypt/PK/ECC.pm";
    }
    return 0;
}

# SM1340 (ruling 79): `design_guide: /path` names this site's design guide, which
# the engine's layouts doc and layouts briefing link as "This site's design guide".
# A same-site path only, held to the rule Lazysite::Util::sanitise_next applies -
# this is the processor's copy (ADR 0001), and t/unit/processor/180 holds the two
# to one answer. Anything else is no guide at all: '' and the line is left out.
sub _design_guide_path {
    my ($v) = @_;
    return '' unless defined $v && !ref $v;
    $v =~ s/\A\s+|\s+\z//g;
    return '' unless length $v;
    return '' if $v =~ m{\A(?://|\\)};
    return '' if $v =~ m{//};
    return '' unless $v =~ m{\A/[\w/.-]*\z};
    return $v;
}

# D013: layouts/ is the new structural root. A local layout lives at
# $LAYOUT_DIR/NAME/layout.tt with optional $LAYOUT_DIR/NAME/layout.json
# metadata. Themes nest under layouts/NAME/themes/THEME/. No flat-template
# fallback ($LAZYSITE_DIR/templates/*.tt) and no default view.tt path —
# if no layout is installed, the embedded $FALLBACK_LAYOUT is the sole
# fallback.
our $LAYOUT_DIR     = "$LAZYSITE_DIR/layouts";
our $REGISTRY_DIR   = "$LAZYSITE_DIR/templates/registries";
our $MANAGER_LAYOUT = "$LAZYSITE_DIR/manager/layout.tt";
our $REMOTE_TTL     = 3600;  # seconds before remote content is refetched (default 1 hour)
our $REGISTRY_TTL   = 14400; # seconds before registries are regenerated (default 4 hours)
# SM091: the cache base normally lives under the docroot, but a read-only
# browse (the dev server's --auto-index) can relocate it off the docroot via
# LAZYSITE_CACHE_DIR so pointing the processor at an arbitrary tree writes
# nothing into it. Unset (production / tests) keeps the original location.
# SM1284: `our`, because write_html (ct-cache.pm) accepts an engine page's slot under it.
our $CACHE_BASE       = $ENV{LAZYSITE_CACHE_DIR} || "$LAZYSITE_DIR/cache";
our $LAYOUT_CACHE_DIR = "$CACHE_BASE/layouts";
our $CT_CACHE_DIR     = "$CACHE_BASE/ct";
our $TT_COMPILE_DIR   = "$CACHE_BASE/tt";        # P-4 TT on-disk compile cache
my $HOST_CACHE_DIR   = "$CACHE_BASE/hosts";    # SM110 phase 2: per-alias-host page cache

# SM311's dependency record: what this render READ, beyond its own source, so
# the page cache can tell when it has gone stale. Declared here with the other
# request-lifetime state (t/lint/39) because process_md resets it at the start
# of a render and the recorders are scattered down the file - the full
# reasoning is beside _tt_dep and write_deps.
our @TT_DEPS;         # absolute paths this render read
our $TT_DEP_LIVE;     # a source with no local mtime (url:) was used
our $TT_SOURCE_ASKED; # SM1598: this render asked a source or an include for something (json:, scan:, db:, url:, an include, a ${VAR}), whether or not it was found
# SM1559: try_serve_cache found a kept copy lapsed by its ttl alone (it may be
# served while another request renders). Set per request by try_serve_cache and
# cleared by main before it asks; no initialiser (lint 39).
our $KEPT_LAPSED;
# SM1356/SM1357: the tables a render read (their change stamps) and when what it
# shows stops being true. REQUEST-scoped, not render-scoped: a site-wide
# `schedule:` is resolved with the site vars, before process_md starts the
# record, and its stamp and expiry belong to the page all the same. Cleared in
# reset_request_state.
our @TT_DEP_STAMPS;
our $TT_DEP_EXPIRES;

# SM293 step 3: the generated registries (sitemap.xml, llms.txt, the feeds) are
# CACHED here and served by the engine, instead of being written as files at the
# content root.
#
# They were written into the served tree, which is how SM248 happened: a file at
# the docroot root is resolved by the front end before the engine is consulted,
# so a secondary domain was handed the primary's sitemap. Generating on request
# and caching keeps a high-demand artefact out of the document root while still
# costing one render per TTL rather than one per request.
#
# Under $CACHE_BASE, so on a migrated site (SM293 step 2) it is outside the
# document root along with everything else the engine owns.
our $REGISTRY_CACHE_DIR = "$CACHE_BASE/registries";
our %AUTH_CONTEXT;            # populated by main() auth check, read by render_content()
our %ACCESS_REC;              # SM140: per-request outcome for the first-party access log
our %MAINT;    # SM1118: this request's maintenance outcome (gates.pm), reset per request
our $RESPONSE_LANG = 'en';    # SM179 (P1): the rendered page's language, set per
                              # request from page_lang; emitted as Content-Language.
our $REQUEST_CROOT;    # SM151: the request's confined content root (undef => docroot),
                       # set by main(), read by resolve_scan() so per-domain search is
                       # boxed to the requesting domain's subtree without re-entering
    # resolve_site_vars (which calls resolve_scan for conf directives)
our $DRAFT_BYTES;      # SM1030: a draft's source, read from STDIN (request.pm)
our $DRAFT_MD;         # SM1030: the page path that draft stands in for
our $PREVIEW_THEME;    # SM1290: the installed theme a preview renders with (request.pm)
our $PREVIEW_THEME_STATE;    # SM1290: 'applied' or why not, once the layout resolved it
our $ACL_MAP_CACHE;    # SM268 H13: acls.json parsed at most once per request -
                      # a scan asks the read decision up to 200 times. undef =
                      # not loaded, 0 = load failed (fail closed), hashref = the
                       # store. reset_request_state clears it (SM973).
our $REQUEST_IDENT;    # SM1181 S2 (SM1082 C2): the request's identity as a VALUE
                       # (Lazysite::Auth::Session::request_session), which the
                       # pool's front door holds for a page it would have wrapped
                       # (S3, _front_session). When held, _request_identity and
                       # the no_password readers take it and read no environment,
                       # and apply_trust_gate strips every client identity header
                       # (R4). Cleared at BOTH ends of
                       # handle_one_request (T1, T7; t/integration/292).

# Built-in fallback template - used when no layout.tt is found
our $FALLBACK_LAYOUT = <<'END_FALLBACK';
<!DOCTYPE html>
<html lang="[% page_lang || 'en' %]">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    [% IF page_meta_desc %]<meta name="description" content="[% page_meta_desc %]">[% END %]
    <title>[% page_meta_title %][% IF site_name %]  -  [% site_name %][% END %]</title>
    [%# SM179 P2: hreflang alternates for a language set, plus x-default on the source (first) language %]
    [% FOREACH l IN languages %][% IF l.exists %]<link rel="alternate" hreflang="[% l.lang %]" href="[% l.url %]">
    [% END %][% END %][% IF languages.size %]<link rel="alternate" hreflang="x-default" href="[% languages.0.url %]">
    [% END %]
    <link rel="stylesheet" href="/assets/lazysite-chrome.css?v=[% lazysite_version %]">
</head>
[%# SM1250: the class is what scopes lazysite-chrome.css's page rules to this
    template. A layout's page also links that file (a multi-step form does), and
    must get its form rules only - never this page's font, column and colours. %]
<body class="lazysite-fallback">
<div class="site-bar" id="site-bar">
    <a href="/">[% IF site_name %][% site_name %][% ELSE %]Home[% END %]</a>
    <!-- SM099: client-toggled so the cached page shows the right control. Both
         start hidden; the injected auth-sync script reveals one from the lzs_session
         marker cookie. -->
    [%# SM1160, SM1369 X4: on a site whose sign-in is an identity provider's, its banner ("Signed
        in as <name>" with a sign-out that ends the provider's session too) replaces the account
        sign-in/out links. %]
    [% IF signin_banner %][% signin_banner %]
    [% ELSE %]<a href="/cgi-bin/lazysite-auth.pl?action=logout" data-ls-auth-out style="font-size:0.8rem;color:#888;font-weight:400;margin-left:auto;display:none;">Sign out</a>
    <a href="/login" data-ls-auth-in style="font-size:0.8rem;margin-left:auto;font-weight:400;display:none;">Sign in</a>
    <noscript><a href="/login" style="font-size:0.8rem;margin-left:auto;font-weight:400;">Sign in</a></noscript>[% END %]
    <form action="/search-results" method="get">
        <input type="search" name="q" placeholder="Search..." aria-label="Search">
        <button type="submit">Go</button>
    </form>
</div>
[%# SM179 P2: language switcher, rendered from the engine-supplied `languages`.
    Only shown for a language set; only lists languages whose counterpart exists. %]
[% IF languages.size %]<nav class="lang-switcher" aria-label="Language" style="font-size:0.85rem;margin:0.4rem 0;color:#888;">
  [% FOREACH l IN languages %][% IF l.exists %][% IF l.current %]<strong lang="[% l.lang %]">[% l.lang %]</strong>[% ELSE %]<a href="[% l.url %]" hreflang="[% l.lang %]" lang="[% l.lang %]">[% l.lang %]</a>[% END %] [% END %][% END %]</nav>
[% END %]
<hr class="site-rule" id="site-rule">
<script src="/assets/lazysite-chrome.js?v=[% lazysite_version %]" defer></script>
[% IF nav.size %]
<nav style="margin-bottom:1.5rem;padding-bottom:0.75rem;border-bottom:1px solid #eee;font-size:0.9rem;">
  [% FOREACH item IN nav %]
    [%# Three cases, distinguished by whether item.url is set and
        whether children exist:
          - url present                : leaf link or clickable parent
          - url empty/absent           : group heading (not a link) %]
    [% IF item.url %]
    <a href="[% item.url | url_safe %]" class="nav-link"[% IF request_uri == item.url %] aria-current="page"[% END %]>[% item.label %]</a>
    [% ELSE %]
    <span class="nav-group">[% item.label %]</span>
    [% END %]
    [% IF item.children %]
      [% FOREACH child IN item.children %]
      <a href="[% child.url | url_safe %]" class="nav-link nav-child"[% IF request_uri == child.url %] aria-current="page"[% END %]>[% child.label %]</a>
      [% END %]
    [% END %]
  [% END %]
</nav>
[% END %]
<main>
    <h1>[% page_title %]</h1>
    [% IF page_subtitle %]<p>[% page_subtitle %]</p>[% END %]
    [% content %]
</main>
<footer>
    [% IF page_modified %]
    <p style="font-size:0.8rem;color:#aaa;">Last updated: <time datetime="[% page_modified_iso %]">[% page_modified %]</time></p>
    [% END %]
    <p>Rendered by <a href="https://lazysite.io">lazysite</a>
    [% IF site_name %]- [% site_name %][% END %]
    - no layout.tt found, using built-in fallback</p>
</footer>
</body>
</html>
END_FALLBACK

# Extension to language identifier map for include code block wrapping
our %LANG_MAP = (
    md   => 'markdown',
    yml  => 'yaml', yaml => 'yaml',
    sh   => 'bash', bash => 'bash',
    pl   => 'perl',
    py   => 'python',
    js   => 'javascript',
    json => 'json',
    html => 'html', htm => 'html',
    css  => 'css',
    conf => 'text', cfg => 'text',
    txt  => 'text',
    toml => 'toml',
    xml  => 'xml',
);

# Allowlist of CGI environment variables that may be interpolated in lazysite.conf
# Note: HTTP_HOST is intentionally excluded - it is request-supplied and untrusted.
# Use SERVER_NAME for host-based URL construction.
our %ENV_ALLOWLIST = map { $_ => 1 } qw(
    SERVER_NAME SERVER_PORT REQUEST_SCHEME HTTPS
    REQUEST_URI REDIRECT_URL
    DOCUMENT_ROOT SERVER_ADMIN
);

# SM110: domain aliases. An alias host serves the SAME site (same files,
# users, extensions) with its own chrome. Only these lazysite.conf keys may
# vary per host via alias.<host>.<key> lines - a strict whitelist because
# the Host header is request-supplied: were a security-relevant key
# (manager, auth_*, webdav_*, update_*) overridable per host, any client
# could pick its own policy just by sending a matching Host header. The
# whitelisted keys are presentation-only.
#
# SM151: first-class multi-site adds two more presentation/routing keys.
# content_root roots the host at its own docroot-relative content subtree
# (confine_content_root() enforces the boundary - it can never reach the
# lazysite/ management tree or escape the docroot). site_url gives the host
# its own canonical/absolute base URL for links, sitemap and feeds. Both are
# still presentation/routing only - they move no auth, management or update
# surface, so they stay safe to select via a declared Host.
#
# SM1200: NO COMMENT INSIDE THE qw(). A `#` there is not a comment, it is words:
# each word of these three notes was a member of the whitelist (the all-word-
# character ones, such as language, membership, CSP, domain, may, own, app, were
# accepted alias keys) and perl warned on every compile. The notes live here:
#   lang, lang_group   SM179: per-host language + language-set membership
#   csp_*_src          P16 / SM1002: per-domain CSP allow-lists
#   app_*              SM1155: a domain may be its own app (name, scope, icons, shell)
our %ALIAS_OVERRIDE_KEYS = map { $_ => 1 }
    qw(site_name theme layout nav_file search_default content_root site_url
    lang lang_group
    csp_script_src csp_connect_src csp_img_src csp_frame_src
    app_name app_short_name app_scope app_start_url app_theme_colour
    app_background_colour app_icon_64 app_icon_192 app_icon_512 app_icon_maskable
    app_shell
    app_offline_pages app_update
    maintenance maintenance_page maintenance_until
    design_guide);    # SM1197, SM1118; design_guide SM1340 ruling 114

# SM151 P6: content-type by extension for per-domain static files served by the
# processor (_serve_content_static). Kept small - the SEO artefacts
# (xml/rss/atom/txt) plus common web assets; anything unlisted falls back to
# octet-stream (a safe download). Declared here in the config block so it is
# initialised before the request is dispatched.
our %STATIC_CT = (
    xml   => 'application/xml; charset=utf-8',
    rss   => 'application/rss+xml; charset=utf-8',
    atom  => 'application/atom+xml; charset=utf-8',
    txt   => 'text/plain; charset=utf-8',
    json  => 'application/json; charset=utf-8',
    css   => 'text/css; charset=utf-8',
    js    => 'text/javascript; charset=utf-8',
    svg   => 'image/svg+xml',
    png   => 'image/png',
    jpg   => 'image/jpeg',
    jpeg  => 'image/jpeg',
    gif   => 'image/gif',
    webp  => 'image/webp',
    ico   => 'image/x-icon',
    pdf   => 'application/pdf',
    woff  => 'font/woff',
    woff2 => 'font/woff2',
    # SM1112: media and its captions. Reported 2026-10-16: "`.mp4` / `.webm`
    # are served as `application/octet-stream`" beside nosniff, which a strict
    # client takes at its word - a download, not a video. The same set is in
    # every content-type map the engine has (t/lint/264 holds them together).
    mp4  => 'video/mp4',
    m4v  => 'video/mp4',
    webm => 'video/webm',
    ogv  => 'video/ogg',
    mp3  => 'audio/mpeg',
    ogg  => 'audio/ogg',
    oga  => 'audio/ogg',
    # opus is Ogg Opus, as Apache's mime.types has it.
    opus => 'audio/ogg',
    wav  => 'audio/wav',
    m4a  => 'audio/mp4',
    flac => 'audio/flac',
    vtt  => 'text/vtt; charset=utf-8',
);

# --- Payment ---

our %PAYMENT_CONTEXT;    # populated by main(), read by render_content()
our %PREVIEW_CONTEXT;    # SM071: preview layout/theme override, set by main()

# --- Main ---

# One request, end to end: per-request state reset, main(), the SM140 access
# record, and the die-guard that turns an unhandled error into a proper 500
# (previously a headerless crash). Shared verbatim by the single-shot CGI
# path and every FastCGI loop iteration (SM142) - state hygiene lives HERE,
# not at file scope, so a persistent worker cannot leak between requests.
sub handle_one_request {
    reset_request_state();
    $LOG_LEVEL_IS_POOL = 0;
    if ( length $POOL_LOG_LEVEL && !length( $ENV{LAZYSITE_LOG_LEVEL} // '' ) ) {
        $ENV{LAZYSITE_LOG_LEVEL} = $POOL_LOG_LEVEL;    # the pool's default (SM1499)
        $LOG_LEVEL_IS_POOL = 1;
    }
    _timing_begin();    # SM1144: a worker's later request starts its stopwatch afresh
    # SM222 L0: an FCGI worker must re-read the registry per request.
    _reset_units();
    %ACCESS_REC   = ();
    %AUTH_CONTEXT = ();

    # SM294: when this worker is the site's front door, it routes before it
    # renders. Inside the same eval as main() so a fault in dispatch becomes the
    # same 500 rather than an unhandled die out of the accept loop.
    my $main_ok = eval {
        if ( $FRONT_DOOR && _front_door() ) {
            1;    # answered at the door; main() must not also run
        }
        elsif ( !$FRONT_DOOR && _odoo_endpoint_request() ) {
            _front_odoo();    # SM1226: the split templates send the Odoo endpoint here
        }
        else {
            main();
            1;
        }
    };
    if ( !$main_ok ) {
        log_event( 'ERROR', _request_page(), 'unhandled error',
            error => "$@" );
        if ( !defined $ACCESS_REC{s} ) {    # nothing emitted yet - answer 500
            $ACCESS_REC{s} = 500;
            print "Status: 500 Internal Server Error\n";
            print "$_\n" for _security_headers();    # SM381
            print "Content-type: text/plain; charset=utf-8\n\n";
            print "500 Internal Server Error\n";
        }
    }
    _access_record();
    # SM1181 S2: and the identity value at this end too, so a worker holds no
    # person between requests at all (reset_request_state clears it at the start).
    undef $REQUEST_IDENT;
    return;
}

# SM142: dual-mode dispatch. Spawned with STDIN as a FastCGI listen socket
# (spawn-fcgi / systemd socket / the SM139 pool unit), the worker services
# requests from an accept loop - modules compiled once, ~10x on cache hits.
# Invoked as a plain CGI (no listen socket, or FCGI.pm absent), it runs the
# single-shot path on native handles, byte-identical to the pre-SM142
# behaviour. Knobs (set by the pool unit): LAZYSITE_FCGI_WORKERS (prefork
# size via FCGI::ProcManager; 0/unset = single worker, the spawner manages),
# LAZYSITE_FCGI_MAX_REQUESTS (worker recycles after N requests; memory
# hygiene; default 500).
#
# SM890: WHICH OF THE TWO THIS IS, kept where the branch is taken. Nothing a
# request carries named the backend it came from, so an outside reader asking
# "is this a pooled worker still holding the old engine?" - the decisive
# question in two releases running - had to infer it. Set here rather than
# derived later because this is the only place that KNOWS: a conf file's
# existence would say what the host intended, and a header set by the front
# proxy answers about the proxy (SM283).
my $RUNTIME = 'cgi';

# n785 (SM1357): `lazysite check` reads each domain's public page set from here -
# the one the sitemap and llms.txt list (_public_page_set_listing) - rather than
# walking the docroot itself, so a title two domains share is not a duplicate.
# Run from the command line only (HTTP_HOST names the domain): a web server sets
# GATEWAY_INTERFACE and REQUEST_METHOD, and a CGI query string with no `=` would
# otherwise arrive as an argument.
if ( !defined $ENV{GATEWAY_INTERFACE} && !defined $ENV{REQUEST_METHOD} && grep { $_ eq '--page-set' } @ARGV ) {
    require JSON::PP;
    print JSON::PP->new->utf8->canonical->encode( _public_page_set_listing() ), "\n";
    exit 0;
}

my $_fcgi = eval { require FCGI; FCGI::Request() };
if ( $_fcgi && $_fcgi->IsFastCGI() ) {
    $RUNTIME = 'pool';
    my $workers = ( $ENV{LAZYSITE_FCGI_WORKERS} || 0 ) + 0;
    my $pm;
    # SM1169: the engine modules are loaded HERE, in the parent, so the workers
    # forked below inherit them rather than each loading them on a first request
    # (and again on every respawn). After the privilege drop - the launcher has
    # dropped before it execs this script - and before any request is read.
    _pool_preload();
    if ( $workers > 0 && eval { require FCGI::ProcManager; 1 } ) {
        # SM1530: our own manager class, so a stop of the pool ends in bounded time
        # (Lazysite::PoolManager, below). FCGI::ProcManager itself is not changed.
        @Lazysite::PoolManager::ISA = ('FCGI::ProcManager');
        $pm = Lazysite::PoolManager->new( { n_processes => $workers } );
        $pm->pm_manage();
    }
    my $max    = ( $ENV{LAZYSITE_FCGI_MAX_REQUESTS} || 500 ) + 0;
    my $served = 0;
    # SM1169: past pm_manage this is a worker (the parent never returns from it),
    # so its `load` phase starts now, not at the parent's start.
    Lazysite::Timing::worker_started() if $TIMING;
    while ( $_fcgi->Accept() >= 0 ) {
        $pm->pm_pre_dispatch() if $pm;
        handle_one_request();
        $pm->pm_post_dispatch() if $pm;
        last                    if ++$served >= $max;    # recycle; the manager respawns
    }
}
else {
    handle_one_request();
}

# The accessor exists because the request handlers are compiled ABOVE this
# point and so cannot see the lexical - the same shape _lazysite_version() has
# for $LAZYSITE_VERSION. Only ever 'pool' or 'cgi'; a value that has not been
# through here is a bug, not a third state.
sub _runtime { return $RUNTIME }

# SM1530: A POOL'S MANAGER STOPS WHEN ITS WORKERS ARE GONE.
#
# FCGI::ProcManager::pm_die (the TERM handler) loops `while (%PIDS) { pm_wait }`, and
# pm_wait returns at once on wait() == -1 without deleting anything. A worker that wait()
# reaped just BEFORE the TERM handler ran (a group TERM, which is what systemd sends, kills
# the workers and the manager together, so the manager's own wait() in its main loop returns
# the first dead worker and the handler then runs before `delete $PIDS{$pid}`) stays in the
# table for ever. The loop then calls wait() with no child left, spinning at full CPU until
# the module's die_timeout alarm (60 s) ends it - or for ever when SIGALRM was blocked when
# the pool was started. In a real pool with 2 workers this was 44 stops in 200 over 5 s.
#
# wait() failing with ECHILD means no child is left, so whatever the table lists is already
# reaped: empty it. Any other failure (EINTR from the HUP handler) leaves the table alone.
{
    package Lazysite::PoolManager;
    sub pm_wait {
        my ($this) = @_;
        my $pid = wait();
        if ( $pid < 0 ) {
            %{ $this->{PIDS} } = () if $!{ECHILD} && ref $this->{PIDS} eq 'HASH';
            return $pid;
        }
        delete $this->{PIDS}->{$pid}
            and $this->pm_notify("server (pid $pid) exited with status $?");
        return $pid;
    }
}

# Parse the request's query string into a hash of name => value.
# Values are URL-decoded and UTF-8 decoded, and returned RAW - exactly what
# the visitor sent. Returns a hashref.
#
# SM869: RAW HERE, AND ESCAPED AT EACH PLACE A VALUE IS EMITTED. This hash used
# to be HTML-escaped here, because it was also the template stash - which made
# it the wrong input for every other consumer. The form prefill sink had to know
# its input arrived pre-escaped and skip its own escape (SM868), a safety held
# by this function, two thousand lines from the sink. Now:
#
#   - the stash escapes ITS copy where query/params enter it (render_content,
#     via _esc_query_stash) - SM709's single point, as for auth_* and page_*;
#   - %RENDER_QUERY carries these raw values, for the engine, never for output;
#   - every sink that emits a value escapes it for its own context.
#
# UTF-8 handling: after percent-decoding to raw bytes, we decode
# the byte string as UTF-8 so the resulting Perl string holds
# proper code points (e.g. %E2%9C%93 -> U+2713). Without this
# step TT's :utf8 output layer would treat each raw byte as a
# Latin-1 character and re-encode it individually, producing
# mojibake (C3 A2 C2 9C C2 93 instead of E2 9C 93 for U+2713).
#
# Malformed UTF-8 in the query string falls back to the raw
# byte-decoded string (rather than crashing the request) - the
# strict Encode::decode throws on invalid sequences and we catch.
sub parse_query_string {
    my ($qs_source) = @_;
    my %query_params;
    return \%query_params unless defined $qs_source && length $qs_source;
    for my $pair ( split /&/, $qs_source ) {
        my ( $key, $val ) = split /=/, $pair, 2;
        next unless defined $key && length $key;
        $key =~ s/\+/ /g;
        $key =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
        $val = '' unless defined $val;
        $val =~ s/\+/ /g;
        $val =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;

        # Decode as UTF-8. eval + strict-mode guard falls back to
        # the raw byte string on malformed input.
        $key                = eval { decode( 'UTF-8', $key, 1 ) } // $key;
        $val                = eval { decode( 'UTF-8', $val, 1 ) } // $val;
        $query_params{$key} = $val;
    }
    return \%query_params;
}

# C-1 trust gate. Strip HTTP_X_REMOTE_* and HTTP_X_PAYMENT_*
# headers from %ENV unless one of the trusted-source signals is
# present: LAZYSITE_AUTH_TRUSTED=1 (set by lazysite-auth.pl after
# cookie validation) or auth_proxy_trusted: true in lazysite.conf, from a peer in auth_proxy_trusted_from (SM1129)
# (operator opt-in for upstream auth proxies). Logs a WARN if a
# client attempted to set these directly.
sub apply_trust_gate {
    my ($uri)        = @_;
    my %sv           = resolve_site_vars();
    # SM1181 S2 (R3, T3): in the pool the sentinel is never believed. A worker is
    # not exec'd by the auth wrapper; FCGI.pm hands it the request's FastCGI
    # parameters as %ENV, so LAZYSITE_AUTH_TRUSTED there is whatever the web
    # server's configuration passed, and believing it would keep the client's own
    # X-Remote-User. The only trusted identity in a worker is the value the front
    # door holds (S3). On plain CGI the wrapper set it, as always.
    #
    # SM1181 S3 (R4): and WHILE A VALUE IS HELD the sentinel is not believed
    # anywhere, so every fixed and custom identity and payment header a client sent
    # is stripped below and logged, whatever LAZYSITE_AUTH_TRUSTED says: the value is
    # the request's identity, and nothing downstream can then read a client's header
    # even by mistake. A listed proxy peer is still the proxy's (SM1129, T4), and
    # returns before the strip as before - its headers are the proxy's, not a
    # client's, and a value it gave was read from them.
    my $auth_trusted = ( ref $REQUEST_IDENT eq 'HASH' || _runtime() eq 'pool' ) ? '' : ( $ENV{LAZYSITE_AUTH_TRUSTED} // '' );

    # SM1129: the flag alone no longer vouches for a request. This is the ONE
    # reader of auth_proxy_trusted on the render path (t/lint/267): the headers
    # are believed only from a peer in auth_proxy_trusted_from, and from any other
    # peer fall through to the strip below exactly as when the flag is off. With
    # the flag on and no list, nobody is believed (the list fails closed).
    my $pid = _proxy_identity();
    return if $pid->{trusted};

    # SM960: THE HEADERS check_auth ACTUALLY READS. auth_header_user and its three
    # siblings rename the identity headers for a proxy (the docs' example is
    # Remote-User), and this gate stripped only the fixed X-Remote-* names - so
    # with a custom name configured and no auth_proxy_trusted, a header any
    # visitor sends passed a page gate. The built-in auth wrapper vouches for
    # X-Remote-* alone, so a custom name is stripped behind it too: only a
    # trusted proxy (auth_proxy_trusted: true, from a listed peer) may supply one.
    my @custom;
    # SM972: and the two PAYMENT header names (payment_header_verified/_payer) -
    # the same shape: a custom name for a header the paid-content gate believes.
    for my $k (
        qw(auth_header_user auth_header_name auth_header_email auth_header_groups
        payment_header_verified payment_header_payer)
        )
    {
        my $h = $sv{$k};
        next unless defined $h && length $h;
        ( my $e = 'HTTP_' . uc $h ) =~ s/-/_/g;
        push @custom, $e
            unless $e =~ /\AHTTP_X_(?:REMOTE_(?:USER|NAME|EMAIL|GROUPS)|PAYMENT_(?:VERIFIED|PAYER))\z/x;
    }

    # SM1129: with the flag on and the peer not believed, ONE line per request
    # names the address and what the operator must change; the per-header lines
    # below say "set auth_proxy_trusted: true", which would be wrong advice here.
    my $named = 0;
    if ( $pid->{flag} ) {
        my @sent = grep { defined $ENV{$_} && length $ENV{$_} } @custom,
            ( $auth_trusted eq '1' ? () : qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS) );
        if (@sent) {
            log_event( 'WARN', $uri,
                $pid->{state} eq 'no-list'
                ? 'untrusted auth header ignored - auth_proxy_trusted is on but auth_proxy_trusted_from lists no address'
                : 'untrusted auth header ignored - the peer is not in auth_proxy_trusted_from',
                peer => $pid->{peer} );
            $named = 1;
        }
    }
    for my $e (@custom) {
        next unless defined $ENV{$e};
        log_event( 'WARN', $uri,
            'untrusted header ignored - a custom auth_header_*/payment_header_* name needs auth_proxy_trusted: true',
            header => $e )
            unless $named;
        delete $ENV{$e};
    }
    return if $auth_trusted eq '1';

    if ( $ENV{HTTP_X_REMOTE_USER} && !$named ) {
        log_event( 'WARN', $uri,
            'untrusted auth header ignored - set auth_proxy_trusted: true to enable proxy auth',
            header => 'X-Remote-User',
            value  => substr( $ENV{HTTP_X_REMOTE_USER}, 0, 32 ) );
    }
    if ( $ENV{HTTP_X_PAYMENT_VERIFIED} ) {
        log_event( 'WARN', $uri,
            'untrusted payment header ignored',
            header => 'X-Payment-Verified' );
    }
    for my $hdr ( qw(
        HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS
        HTTP_X_REMOTE_NAME HTTP_X_REMOTE_EMAIL
        HTTP_X_PAYMENT_VERIFIED HTTP_X_PAYMENT_PAYER
        ) ) {
        delete $ENV{$hdr};
    }
}

# Enforce manager-path access control. Returns truthy if the
# request was fully handled (manager disabled -> forbidden,
# unauthenticated -> redirect, /manager -> /manager/ fixup).
# Caller must treat a truthy return as "done, stop processing
# this request". Returns falsy when the URI is not a manager
# path, or the user is authorised to proceed.
sub handle_manager_path {
    my ($uri)        = @_;
    my %sv           = resolve_site_vars();
    my $manager_path = $sv{manager_path} || '/manager';

    return 0
        unless $uri eq $manager_path
        || index( $uri, "$manager_path/" ) == 0;

    $ACCESS_REC{ch} = 'manager';    # SM140: operator traffic, not visitors

    my $manager_enabled = lc( $sv{manager} // 'disabled' );
    if ( $manager_enabled ne 'enabled' ) {
        forbidden();
        return 1;
    }

    # SM1620 (ruled 21 December 2026, "Manager only on main with redirect"): the
    # manager lives at the instance's main address. Every declared alias domain
    # answers a redirect to the main address's own /manager path (one with a content
    # root of its own held none of the manager's pages and answered the site's 404).
    # Before the sign-in judgement: the person has no session here. GET and HEAD
    # are sent on with 302; any other method with 308, so its method and body are
    # not turned into a GET.
    if ( my $to = _manager_home_url( $uri, \%sv ) ) {
        binmode( STDOUT, ':utf8' );
        my $m = uc( $ENV{REQUEST_METHOD} // 'GET' );
        print( ( $m eq 'GET' || $m eq 'HEAD' ) ? "Status: 302 Found\r\n" : "Status: 308 Permanent Redirect\r\n" );
        print "$_\r\n" for _security_headers();
        print "Content-Type: text/html; charset=utf-8\r\n";
        print "Location: $to\r\n\r\n";
        return 1;
    }

    # SM1140 (slice C of SM1134, ruled): lazysite.conf `manager_addresses:` /
    # `manager_addresses_deny:` limit the manager for everyone, whatever their groups
    # (the manager API judges the same rule). A refused visitor gets the one ruled
    # sentence on a page that stands alone, so it renders with a broken layout or
    # theme; the sign-in pages are outside this path and stay reachable.
    _lazy_lib('Lazysite::Auth::AddressScope');
    if ( Lazysite::Auth::AddressScope::refuse_manager( $LAZYSITE_DIR, 'manager' ) ) {
        _serve_manager_address_refused( \%sv );
        return 1;
    }

    # SM1131: the one identity reader, so a renamed proxy header opens the
    # manager as it opens a page. _is_manager takes the groups as a list string.
    my $ident       = _request_identity( conf => \%sv );
    my $auth_user   = $ident->{user};
    my $auth_groups = join ',', @{ $ident->{groups} };

    my $is_manager = _is_manager( \%sv, $auth_user, $auth_groups );
    # Ruling 206 (item 18), rulings 216 and 217: cannot tell - the engine's one
    # refusal for a store it cannot tell, never the 403 below, whose sentence sends
    # the person to ask for a grant they may hold. _store_fault_gate answers the
    # same fault earlier in the request; this stands should the store break between.
    if ( !defined $is_manager && $auth_user ne '' ) {
        _serve_store_fault( $sv{manager_path} || '/manager', 'lazysite/auth/groups-settings.json',
            'lazysite/auth/groups-settings.json cannot be read or does not decode as a JSON object',
            user => $auth_user );
        return 1;
    }
    unless ($is_manager) {
        # An AUTHENTICATED account that lacks the `ui` capability (an MCP/API-only
        # account, or one whose groups were changed to drop manager access) must
        # NOT be redirected to /login: /login sees the still-valid session and
        # bounces straight back here - the login LOOP the field hit after an
        # account was moved into the mcp group. Serve a clear terminal message
        # naming the cause instead of looping. (SM127 separation is working; this
        # is the missing UX for it.)
        if ( $auth_user ne '' ) {
            _serve_manager_forbidden( \%sv, $auth_user );
            return 1;
        }
        # UNAUTHENTICATED (a stale/invalid session - e.g. the cookie-signing secret
        # changed, or the session was revoked): clear the JS lzs_session marker so
        # /login shows the sign-in form instead of a marker-driven "you are already
        # signed in" screen that would itself trap a loop (SM188), then send them
        # to the login form.
        my $redirect = $sv{auth_redirect} || '/login';
        binmode( STDOUT, ':utf8' );
        print "Status: 302 Found\r\n";
        print "$_\r\n" for _security_headers();                # SM381
        print "Content-Type: text/html; charset=utf-8\r\n";    # SM353
        print "Set-Cookie: lzs_session=; SameSite=Lax; Path=/; Max-Age=0"
            . ( $ENV{HTTPS} ? "; Secure" : "" ) . "\r\n";
        print "Location: $redirect?next=" . uri_encode($uri) . "\r\n\r\n";
        return 1;
    }

    # /manager -> /manager/ for directory index
    if ( $uri eq $manager_path ) {
        binmode( STDOUT, ':utf8' );
        print "Status: 302 Found\r\n";
        print "$_\r\n" for _security_headers();                # SM381
        print "Content-Type: text/html; charset=utf-8\r\n";    # SM353
        print "Location: $manager_path/\r\n\r\n";
        return 1;
    }
    return 0;
}

# SM1620: where the manager is, for a request at a domain that cannot serve it, or
# undef when this request is not that case. THE TARGET HOST IS ONLY THE CONFIGURED
# ONE: the host of the base `site_url:` of lazysite.conf (the main address),
# read literally - never the Host header, never a per-domain site_url override,
# never a `${...}` value. SM1642: exactly one template is read, the one install.pl
# writes, `${REQUEST_SCHEME}://<literal host>[:port][/...]`: its SCHEME is filled in
# by interpolate_env, the one rule a page's `${REQUEST_SCHEME}` gets (the web
# server's REQUEST_SCHEME, never a forwarded-scheme header), and the result must
# be exactly `http` or `https` before it is joined to the rest. That check is what
# keeps the host literal: a REQUEST_SCHEME of `http://other.example/?` (a front end
# that fills it from a client header) would otherwise read as an origin with the
# conf's host as its path. With it, a scheme may come from the request where a host
# may not: a wrong scheme sends the operator to the right host on http or https and
# nowhere else. Any other `${...}` in the value, `${REQUEST_SCHEME}` anywhere but as
# the whole scheme, and a host that is not literal are refused, as before.
# The path is the request's own, decoded as
# main() decoded it, judged by sanitise_uri (no traversal, no NUL, no quote) and
# percent-encoded again here so nothing in it can end a header line; the query
# string is kept with every control or non-ASCII byte encoded. "Another domain"
# is every declared alias host (alias_host set), whatever its content root: the
# ruling is manager only on main. The main address and an undeclared host have no
# alias_host and are left as they were.
sub _manager_home_url {
    my ( $uri, $sv ) = @_;
    return undef unless length( $sv->{alias_host} // '' );
    return undef unless defined sanitise_uri($uri);

    my ($defs) = _conf_parsed( $CONF_FILE, ':utf8' );
    return undef unless $defs;
    my $raw = $defs->{site_url} // '';
    if ( $raw =~ m{\A\$\{REQUEST_SCHEME\}(://.*)\z}s ) {
        my $rest = $1;
        return undef if $rest =~ /\$\x7B/;    # any other template: refused
        my $scheme = lc( interpolate_env('${REQUEST_SCHEME}') );
        return undef unless $scheme =~ /\A https? \z/x;
        $raw = $scheme . $rest;
    }
    my ( $origin, $host ) = $raw
        =~ m{ \A ( https?:// ( [A-Za-z0-9] (?: [A-Za-z0-9.-]* [A-Za-z0-9] )? ) (?: : \d{1,5} )? ) (?: / \S* )? \z }xia;
    return undef unless defined $origin;
    return undef if lc $host eq _request_host();    # the same address would loop

    my $path = join '/', map { uri_encode($_) } split m{/}, $uri, -1;

    my $qs = '';
    my $ru = $ENV{REQUEST_URI} // '';
    if    ( !length( $ENV{REDIRECT_URL} // '' ) && $ru =~ /\?(.*)\z/s ) { $qs = $1 }
    elsif ( defined $ENV{QUERY_STRING} ) { $qs = $ENV{QUERY_STRING} }
    $qs =~ s/([^\x21-\x7e])/sprintf( '%%%02X', ord $1 )/ge;

    return $origin . $path . ( length $qs ? "?$qs" : '' );
}

# Attempt to serve a cached .html. Returns truthy if the request
# was served from cache. Callers should return on truthy.
# $html_stat and $md_stat are arrayrefs (possibly empty).
sub try_serve_cache {
    my ( $base, $md_path, $html_path, $html_stat, $md_stat ) = @_;
    return 0 unless @$md_stat && @$html_stat;

    # A cached render also depends on lazysite.conf: site_name, theme, layout,
    # nav, per-host alias overrides (site_url, lang, ...) all bake into the HTML.
    # A conf change that doesn't touch the .md must still invalidate the cache, or
    # a stale page is served - the reported "content-language: en / English chrome
    # on a French host after the conf declared alias.<host>.lang". So the cache is
    # fresh only when it post-dates BOTH its source AND the conf. This holds under
    # one-shot CGI and any persistent (FastCGI) worker alike - it is keyed on file
    # mtimes, not on a process's memory.
    my $conf_mtime = ( stat $CONF_FILE )[9] // 0;

    # SM536: and on the nav file. Navigation is baked into every render, and
    # nothing above sees a nav write: the manager's sweep drops the .html
    # files but a DAV PUT does not (its per-page invalidation is a no-op for
    # a non-.md path), and a per-domain nav-<site>.conf (SM443) reached no
    # sweep at all. Keyed on the file's mtime, like the conf, so every writer
    # is covered at once - DAV, manager, a shell - and the check guards the
    # file THIS host's render actually used (resolve_site_vars is memoised per
    # host, so this is a lookup, not a second parse).
    my $nav_mtime = ( stat _nav_file_for( { resolve_site_vars() } ) )[9] // 0;
    $conf_mtime = $nav_mtime if $nav_mtime > $conf_mtime;

    # SM688: and on the named navs, which are baked into the render the same way.
    my $named_mtime = _named_navs_mtime();
    $conf_mtime = $named_mtime if $named_mtime > $conf_mtime;

    # SM812: and on the section index pages above it. A theme set on a section's
    # index dresses every page beneath it, and each of those caches as its own
    # .html with the resolved stylesheet baked in - so a section index changing
    # must stale them, as the nav file does for every page. EVERY ancestor
    # counts, not only one that names a theme today: the edit that REMOVES the
    # key leaves nothing to find. (Deleting the index outright leaves no mtime
    # at all; the pages beneath keep their render until their own next change or
    # a cache clear.)
    for my $idx ( _section_indexes($md_path) ) {
        my $m = ( stat $idx )[9] // 0;
        $conf_mtime = $m if $m > $conf_mtime;
    }

    # SM886: and on the ENGINE. See _engine_mtime for why the install state is
    # the file to watch. This is the fourth dependency of a render and the only
    # one that was never here, which is why an upgrade could leave a homepage
    # serving a build two releases old. It belongs in this running max because
    # BOTH cache slots are judged here - the primary host's sibling .html and
    # the alias hosts' entries under cache/hosts - so one line covers the slot
    # install.pl's sweep reaches and the slot it does not.
    my $engine_mtime = _engine_mtime();
    $conf_mtime = $engine_mtime if $engine_mtime > $conf_mtime;

    # SM311: a page may also depend on files it READS - `tt_page_var` json: and
    # scan: sources. Those are neither the .md nor the conf, so editing one used
    # to leave the cache "fresh" and serve the previous render indefinitely.
    #
    # Only pages that declare the block pay for this: the peek is already done
    # for the TTL and is cached per (path, mtime), so a page without sources
    # costs one hash lookup. A page with them costs one small sequential read
    # plus a stat per recorded path, short-circuiting on the first one that is
    # newer.
    # SM888 A2: OR A RECORD ALREADY EXISTS.
    #
    # The front-matter peek answers for the two source kinds SM311 built - a
    # `tt_page_var:` block declares them - and cannot answer for a third: an
    # `::: include` is in the BODY, and the peek deliberately stops at the
    # front matter because 200 pages a scan later that read is not free. So a
    # page whose only external read was a partial declared nothing here, its
    # record was written and never consulted, and an edited partial updated
    # nothing.
    #
    # BOTH, not either alone. The declaration keeps the safe direction for a
    # declaring page whose record is MISSING - no record means unproven, which
    # re-renders and rewrites it - and the record's existence covers the
    # include case, where nothing in the front matter could have said so.
    #
    # What this still cannot see: an include-only page whose .deps was deleted
    # while its .html was left in place. There is no such operation - clearing
    # the cache removes the render, which re-renders and rewrites the record -
    # so the gap needs somebody deleting one cache file and not its sibling by
    # hand. Named rather than papered over.
    my $deps_ok = 1;
    if ( _peek_md($md_path)->{tt_deps} || -f deps_cache_path($base) ) {
        $deps_ok = deps_fresh( $base, $html_stat->[9] );
    }

    if ( $deps_ok
        && $html_stat->[9] >= $md_stat->[9]
        && $html_stat->[9] >= $conf_mtime )
    {
        $ACCESS_REC{c} = 1;    # SM140: served from the page cache
        log_event( 'DEBUG', _request_page(), 'cache hit' );
        my $ttl = _ttl_until( peek_ttl($md_path), deps_expires($base) );    # SM1356
        _serve_cached_page( $base, $md_path, $html_path, $html_stat, $ttl );
        return 1;
    }

    # mtime stale but page-level TTL may still keep the cache valid - still gated
    # on the conf being no newer than the cache.
    #
    # SM311: this branch deliberately does NOT consult the dependency record, and
    # the omission is a decision rather than an oversight.
    #
    # A `ttl:` is an explicit statement by the author that this page may be up to
    # N seconds out of date. It already lets an edit to the page's OWN source
    # wait out the window, so making a data-file edit jump the queue would be
    # inconsistent in the author's favour on one input and against it on another.
    #
    # It also matters for `url:` sources, which have no local mtime and so can
    # never be proven fresh. Gating this branch on the record would re-render a
    # url-backed page on EVERY request and hammer the remote - so the TTL is not
    # merely compatible with a live source, it is the only freshness mechanism
    # such a page has. That is why `deps_fresh` reports a live source as unproven
    # rather than as an error: the answer belongs here, not there.
    #
    # SM1356/SM1357: TWO LINES OF THE RECORD ARE THE EXCEPTION, and both are
    # facts rather than guesses. A table's change stamp newer than the render is
    # a row the site's own editor changed, which refreshes the page carrying it
    # as a saved page refreshes its own render; and an expiry is the moment the
    # render stops being true ("open now" after closing time). Neither is the
    # unprovable kind a ttl: is there to wait out.
    my $ttl = peek_ttl($md_path);
    if ( defined $ttl
        && $html_stat->[9] >= $conf_mtime
        && is_fresh_ttl_val_stat( $html_stat, $ttl )
        && deps_stamps_fresh( $base, $html_stat->[9] ) )
    {
        $ttl = _ttl_until( $ttl, deps_expires($base) );
        _serve_cached_page( $base, $md_path, $html_path, $html_stat, $ttl );
        return 1;
    }

    # SM1559 (ruling 375): THE COPY HAS LAPSED, AND ONLY ITS TTL HAS. A page that
    # declares a `ttl:` and is kept says how stale it may be; past that, the
    # request that finds it so renders it again, and until that render lands
    # every other request would find the same lapsed copy and start a render of
    # its own - the second, third and fourth read of a slow source, at once.
    # This marks the copy as one that may be served WHILE another request
    # renders (main takes the render lock and asks). Only when nothing else
    # has made it wrong: it post-dates the page's source and the conf, no table
    # stamp or expiry says it is untrue, and it is within the hard limit
    # (kept_max_age, below), past which the request renders for itself as ever.
    $KEPT_LAPSED = 1
        if defined $ttl
        && $html_stat->[9] >= $md_stat->[9]
        && $html_stat->[9] >= $conf_mtime
        && deps_stamps_fresh( $base, $html_stat->[9] )
        && ( time() - $html_stat->[9] ) < _kept_max_age();
    return 0;
}

# SM1559: THE HARD LIMIT, `kept_max_age` in lazysite.conf, in seconds: how old a
# kept copy may be and still be served while another request renders it afresh.
# A copy older than this, or none, is rendered in the request that asked, as
# before. The default is an hour; 0 turns the serving of a lapsed copy off (every
# request that finds one renders). An unreadable value is the default.
sub _kept_max_age {
    my %sv = resolve_site_vars();
    my $v  = $sv{kept_max_age};
    return ( defined $v && $v =~ /\A\d{1,9}\z/ ) ? $v + 0 : 3600;
}

# SM1559: the lapsed kept copy, served to a request that found another request
# rendering it. Says so in its Server-Timing `desc`, and never claims more life
# than a second: it is the copy that is about to be replaced.
sub _serve_kept_during_render {
    my ( $base, $md_path, $html_path, $html_stat ) = @_;
    $ACCESS_REC{c} = 1;    # SM140: served from the page cache
    _timing_desc( 'render', 'kept-during-render' );
    log_event( 'DEBUG', _request_page(), 'kept copy served while it renders' );
    _serve_cached_page( $base, $md_path, $html_path, $html_stat, 1 );
    return;
}

# SM1498: answer from a cache file that is fresh. The page the shared cache
# holds is public when it is sent as it is cached to a request with no identity:
# then it carries Cache-Control: public, max-age=0, must-revalidate, a strong
# ETag and Last-Modified, a gzip copy if the client takes one, and a request
# that already holds this version is answered 304 from the sidecar's first line
# without the page being read. Anything else is the page as it was sent before.
sub _serve_cached_page {
    my ( $base, $md_path, $html_path, $html_stat, $ttl ) = @_;
    my $ct    = read_ct($base);
    my $perms = _peek_md($md_path)->{permissions};      # SM1174, SM1266
    my $entry = _enc_entry( $html_path, $html_stat );
    if ( $entry && _anon_cacheable_request() && _conditional_match($entry) ) {
        _send_not_modified( $entry, $ttl, $perms );
        return;
    }
    my $page = read_file($html_path);
    my $sent = _inject_admin_bar_live( $page, $md_path );

    # The validators describe the cached bytes: they go only with those bytes.
    undef $entry unless $entry && $sent eq $page && _entry_is( $entry, $page );
    output_page( $sent, $ct, $ttl, undef, undef, undef, $perms, $entry );
}

# Match the auth surface (login / logout) for "never cache these"
# decisions. The URL may be either the conf-configured
# auth_redirect value (default /login) or the corresponding
# /logout path; both are matched for their exact value and any
# sub-path.
sub is_auth_surface {
    my ($uri)         = @_;
    my %sv            = resolve_site_vars();
    my $auth_redirect = $sv{auth_redirect} || '/login';
    my $logout_path   = $auth_redirect;
    $logout_path =~ s{/login\b}{/logout};
    return $uri eq $auth_redirect
        || index( $uri, "$auth_redirect/" ) == 0
        || $uri eq $logout_path
        || index( $uri, "$logout_path/" ) == 0;
}

sub main {
    # M-2 / PC-2: localise %ENV for the request so $ENV writes below (log
    # level, NOCACHE, etc.) cannot leak across requests under FastCGI / D016.
    local %ENV = %ENV;

    # SM1030: a draft render takes the whole of its STDIN before anything is
    # printed, so the caller writing it can never wait on a reader that waits on
    # it (request.pm).
    return unless _draft_read();
    return unless _theme_preview_read();    # SM1290

    # SM268 01-L2: REQUEST_URI is percent-ENCODED; REDIRECT_URL is not.
    #
    # Apache does not set REDIRECT_* for a rewrite in server context, which is
    # exactly where the SM223 rules live - so on a site with an ACL store EVERY
    # existing static takes the REQUEST_URI branch, and the raw encoded path was
    # never decoded. Turning on the first ACL entry therefore 404'd every asset
    # whose filename contains a space, `+`, `&` or a non-ASCII character,
    # site-wide, and it reads as "SM223 broke my site" rather than as an
    # encoding bug.
    #
    # Decoded BEFORE sanitise_uri and the \0 / .. / ^/ rejections below, never
    # after: decoding afterwards would let `%2e%2e%2f` slip past a check that
    # ran on the encoded form. The query string is split off first, so a `?` in
    # a filename cannot be manufactured by decoding.
    my $uri = $ENV{REDIRECT_URL} || '';
    unless ( length $uri ) {
        $uri = $ENV{REQUEST_URI} // '';
        my $q = ( $uri =~ s/\?(.*)\z//s ) ? $1 : undef;
        $uri =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
        $uri .= "?$q" if defined $q;
    }

    # Capture query string before stripping
    my $qs_source = '';
    if ( $uri =~ s/\?(.*)$// ) {
        $qs_source = $1;
    }
    elsif ( defined $ENV{QUERY_STRING} && length $ENV{QUERY_STRING} ) {
        $qs_source = $ENV{QUERY_STRING};
    }
    my %query_params = %{ parse_query_string($qs_source) };

    # Block access to lazysite system directory
    if ( $uri eq $LAZYSITE_URI || index( $uri, $LAZYSITE_URI . '/' ) == 0 ) {
        forbidden();
        return;
    }

    # SM156: public instance marker. A domain-configuration check (the Domains
    # panel / `lazysite-domains check`) fetches this over the candidate host to
    # confirm the request TERMINATES on THIS install. Served BEFORE auth so it
    # answers on a freshly pointed domain with no session; CORS-open so the
    # manager's browser-side probe (a different origin) can read it. The body is
    # non-sensitive: a stable per-install id (one-way over the docroot path) and
    # the host we were asked for. Values are hex / DNS-alphabet only, so the
    # hand-built JSON needs no escaping.
    if ( $uri eq '/.well-known/lazysite-instance.json' ) {
        my $inst  = _instance_id();
        my $rhost = _request_host();
        binmode( STDOUT, ':utf8' );
        # SM381: the header set here too. A cross-origin-readable endpoint is a
        # strange one to leave without nosniff.
        print "Status: 200 OK\r\n";
        print "Content-Type: application/json; charset=utf-8\r\n";
        print "$_\r\n" for _security_headers();
        print "Access-Control-Allow-Origin: *\r\n";
        print "Cache-Control: no-store\r\n\r\n";

        # SM434: WHAT IS RUNNING, from the thing that is running.
        #
        # Nothing served reported this, and two agents in a row reached for
        # the <meta name="generator"> version instead - which answers a
        # different question and answers it correctly. That meta is baked in
        # AT RENDER TIME and cached with the page, so it reports the build
        # that PRODUCED the artefact. A page rendered under 0.10.18 and still
        # cached on a 0.10.19 instance is not stale; it is accurately
        # describing itself.
        #
        # The misreading was durable because an upgrade re-renders every
        # SHIPPED page while PRESERVING the sysop's own index.md - so the
        # one page keeping an old render is the homepage, which is also the
        # first page anyone checks after an upgrade.
        #
        # This endpoint is read live and never cached (no-store above), so it
        # can answer honestly. Read from the install state, which is what the
        # installer writes and therefore what is actually deployed - not from
        # the VERSION file in a source tree that may not be the one serving.
        my $ver = _lazysite_version();
        $ver = '' unless defined $ver && $ver =~ /\A[0-9A-Za-z._-]{0,32}\z/;

        # SM890: AND WHAT IS SERVING IT. Ruled 2026-09-15 that a site's hosting
        # shape may be public: the site most likely to need diagnosing remotely
        # is the one nobody holds a credential for, so a partner-only answer
        # would have been readable exactly where it is least needed.
        #
        # MEASURED, NOT CONFIGURED - this is the process answering for itself,
        # which is the one reading that cannot drift from what is true.
        #
        # TWO VALUES, NOT THE THREE THE FILING PROPOSED. `lazysited@`, the
        # persistent runtime, binds no socket and serves no request; it is the
        # background job supervisor. A field that says what answered this
        # request can never return it, and pretending otherwise would put a
        # value in the enum that nothing can ever produce. Whether the daemon
        # is armed is a separate fact with a separate reader - `lazysite check`
        # reports it (SM893 P3).
        my $runtime = _runtime();
        print qq({"ok":1,"instance":"$inst","host":"$rhost",)
            . qq("version":"$ver","runtime":"$runtime"});
        return;
    }

    # SM190: the OAuth discovery metadata (.well-known/oauth-authorization-server
    # and oauth-protected-resource) ship as api: content pages, so they render and
    # cache like any page - but they must not advertise an OAuth AS that
    # lazysite-oauth.pl 404s while oauth_enabled is off (the default). Gate them on
    # the killswitch here, BEFORE the render/cache path: a disabled service is not
    # advertised, and no stale "advertising" page is cached (a 404 is not cached).
    if ( $uri
        =~ m{^ /\.well-known/oauth-(?:authorization-server|protected-resource) (?:\.\w+)? \z}x
        && !_conf_flag_enabled('oauth_enabled') )
    {
        not_found($uri);
        return;
    }

    # SM190: the AI-partner bootstrap (.well-known/ai-partner) is CODE-SERVED from
    # the live config so it advertises ONLY the endpoints whose service killswitch
    # is on - it cannot drift the way a static page can (which named endpoints that
    # 404 and got render-cached). Served BEFORE the render/cache path (so it also
    # shadows any legacy static ai-partner.md) and no-store, so an operator's later
    # service toggle is reflected immediately. CORS-open like the instance marker,
    # for a browser-side onboarding probe. Body is JSON::PP-encoded, always valid.
    if ( $uri =~ m{^ /\.well-known/ai-partner (?:\.\w+)? \z}x ) {
        my %sv  = resolve_site_vars();
        my $doc = _ai_partner_doc( $sv{site_url} // '' );
        binmode( STDOUT, ':utf8' );
        print "Status: 200 OK\r\n";
        print "Content-Type: application/json; charset=utf-8\r\n";
        print "$_\r\n" for _security_headers();    # SM381
        print "Access-Control-Allow-Origin: *\r\n";
        print "Cache-Control: no-store\r\n\r\n";
        print JSON::PP->new->canonical->pretty->encode($doc);
        return;
    }

    # Set log level from conf (env var takes priority). No local needed
    # here - %ENV is already localised at the top of main().
    {
        my %sv = resolve_site_vars();
        $ENV{LAZYSITE_LOG_LEVEL} = $sv{log_level}
            if $sv{log_level} && ( !$ENV{LAZYSITE_LOG_LEVEL} || $LOG_LEVEL_IS_POOL );
        $ENV{LAZYSITE_LOG_FORMAT} = $sv{log_format}
            if $sv{log_format} && !$ENV{LAZYSITE_LOG_FORMAT};

        # SM110: alias-host cache handling happens where $html_path is
        # computed below - phase 2 gives each alias host its own cache slot
        # (phase 1's blanket NOCACHE is retired). See
        # docs/feature-requests/archive/SM110-domain-aliases.md.
    }

    # Trust gate: strip HTTP_X_REMOTE_* / HTTP_X_PAYMENT_* unless
    # a trusted source (auth wrapper or configured proxy) set them.
    apply_trust_gate($uri);

    # Ruling 206: a host whose content_root is rejected, or a signed-in request
    # while groups-settings.json cannot be read, is refused (503) here - before
    # any path, a 404 included, could be served from a guessed root. After the
    # trust gate, so the identity asked is the one it left.
    return if _store_fault_gate($uri);

    # SM1118: a site in maintenance sends everyone who does not hold
    # `maintenance_access` to its maintenance page. After the trust gate, so the
    # identity asked is the one the gate left; before the manager path, which is
    # the capability's to open like any other page.
    return if _maintenance_gate($uri);

    # Manager path gate. Returns truthy when the request is
    # already handled (forbidden, redirected, or bounced to login).
    return if handle_manager_path($uri);

    # NOTE: managers are NOT forced past the cache any more. The admin bar is no
    # longer baked into the rendered (cached) HTML - it is injected per-request at
    # output time (_inject_admin_bar_live) - so a manager can be served the same
    # bar-free cached page as everyone else and still get their bar. This both
    # restores cache benefit for managers and fixes the bar "not always showing"
    # when a manager request happened to be served from cache.

    # Sanitise URI against path traversal
    my $base = sanitise_uri($uri);
    unless ( defined $base ) {
        not_found($uri);
        return;
    }

    # SM073: .brief sidecars are private - never served publicly. In
    # production Apache denies them directly (FilesMatch); this covers
    # processor-routed requests (the dev server, or any non-existent path).
    if ( $base =~ /\.brief$/ ) {
        not_found($uri);
        return;
    }

    # SM1583: a dot path (a segment starting with a dot) is the site's 404,
    # except under /.well-known/. The request path here; the resolved path is
    # asked again where the file is opened (_serve_content_static).
    if ( _dot_path($uri) || _dot_path($base) ) {
        not_found($uri);
        return;
    }

    # SM151: per-domain content root. When the resolved site vars carry a
    # content_root (a base `content_root:` on the primary host, or an alias's
    # whitelisted override), the request is served from that confined subtree -
    # the domain's own '/'. confine_content_root() guarantees the root stays
    # inside the docroot and never reaches the lazysite/ tree (spec S1/S2); an
    # invalid or missing root degrades to the docroot root with a WARN (S6), so
    # one mis-configured domain can never take the instance down or leak a
    # sibling's tree. Unset content_root => $croot == $DOCROOT (unchanged).
    # Ruling 206: an invalid or missing root no longer degrades to the docroot
    # root - _store_fault_gate refused the request above, and this answers the
    # same should the root have changed in between.
    my $croot = $DOCROOT;
    {
        my %sv = resolve_site_vars();
        if ( defined $sv{content_root} && length $sv{content_root} ) {
            my $c = confine_content_root( $DOCROOT, $sv{content_root} );
            unless ( defined $c ) {
                _serve_store_fault( $uri, 'lazysite/lazysite.conf',
                    "the content_root for this host ($sv{content_root}) is rejected",
                    host => ( $sv{alias_host} || '-' ) );
                return;
            }
            $croot = $c;
        }
    }

    # SM151: publish the content root for this request so resolve_scan() (search)
    # boxes its glob to this domain's subtree. Set here, after confinement.
    $REQUEST_CROOT = $croot;

    my $md_path = "$croot/$base.md";
    # SM1030: a draft renders at exactly the page its caller was allowed to
    # name, or not at all - and in place of whatever source is there.
    return unless _draft_bind($md_path);
    # SM201: a system page (login / claim / error) whose content-root copy is
    # absent falls back to the docroot root, then the protected engine default -
    # so a deleted or never-seeded copy self-heals instead of 404ing.
    my $engine_page = 0;    # SM1283: the source is the engine's, not the site's
    if ( !defined $DRAFT_BYTES && !-f $md_path && ( my $sys = _system_page_md( $base, $croot ) ) ) {
        $md_path     = $sys;
        $engine_page = 1;
    }

    # SM1284: then the engine's /docs page, when the site has none of its own.
    # SM1285: and the engine's home page, for a site with no index.md.
    my $engine_doc = 0;
    if ( !$engine_page
        && !defined $DRAFT_BYTES
        && !-f _content_abs($md_path)
        && !-f _content_abs("$croot/$base.url")
        && ( my $doc = _engine_doc_md($base) // _engine_home_md($base) ) )
    {
        $md_path           = $doc;
        $engine_page       = $engine_doc = 1;
        $ENGINE_DOC_RENDER = 1 if index( $doc, "$ENGINE_DOCS_DIR/" ) == 0;
    }

    # SM1369 X6, H-8 (ruling 188): then a manager page an enabled extension ships,
    # for a holder of the capability it declares; cached as an engine page is.
    if ( !$engine_page && !defined $DRAFT_BYTES && !-f _content_abs($md_path) ) {
        my %sv    = resolve_site_vars();
        my $mroot = ( $sv{manager_path} || '/manager' ) =~ s{\A/+|/+\z}{}gr;
        if ( my $xp = _extension_page( $base, $mroot ) ) {
            return if _extension_page_refused( $xp, $uri );
            $md_path     = $xp->{md};
            $engine_page = $engine_doc = 1;
        }
    }

    # SM1587: then a public page an enabled extension ships at the path its own
    # function answers (hooks.site_pages), when the site has no page of its own
    # there - no .md and no .url; never cached (below). The page's own
    # `auth:` gates it, as a site page's does.
    if ( !$engine_page
        && !defined $DRAFT_BYTES
        && !-f _content_abs($md_path)
        && !-f _content_abs("$croot/$base.url") )
    {
        my %sv    = resolve_site_vars();
        my $mroot = ( $sv{manager_path} || '/manager' ) =~ s{\A/+|/+\z}{}gr;
        if ( my $sp = _extension_site_page( $base, $mroot ) ) {
            $md_path     = $sp->{md};
            $engine_page = $engine_doc = 1;
            # Never cached: the cache is fresh by the source's mtime, and the
            # source at this path is whichever page the extension's function
            # answers now - another path, another extension, or none - so a
            # render kept under the path could outlive the answer that made it.
            $ENV{LAZYSITE_NOCACHE} = '1';
        }
    }
    my $url_path  = "$croot/$base.url";
    my $html_path = "$croot/$base.html";

    # SM286: a page whose source lives in the private store renders from there,
    # and its cache goes there WITH it.
    #
    # The cache is the dangerous half. A gated page that renders its .html
    # sibling into the docroot has republished exactly what the gate was
    # protecting, in a file the front end serves without asking anything - the
    # SM283 shape, arriving by a different route. So the cache follows the
    # SOURCE's tree rather than being resolved on its own existence, which it
    # does not have on a first render.
    for my $p ( \$md_path, \$url_path ) {
        my $resolved = _content_abs($$p);
        next if $resolved eq $$p;
        $$p        = $resolved;
        $html_path = _private_twin("$croot/$base.html");
    }
    $DRAFT_MD = $md_path if defined $DRAFT_BYTES;    # SM1030: after the store resolves

    # SM110 phase 2: the page cache is host-keyed. An alias host reads and
    # writes its cached render in its own slot - $HOST_CACHE_DIR/<host>/,
    # mirroring the page's docroot-relative path - so an alias render can
    # never be served to the primary host or vice versa. The primary host
    # keeps the .html sibling exactly as before, and an alias host gets
    # exactly the same caching rules (protected/NOCACHE/TTL gating below is
    # host-agnostic), just in its own slots. $static_html_path stays on the
    # SIBLING for the SM133 legacy static-HTML fallback - that is authored
    # content, not a render cache. (SM151: the sibling now sits under the
    # domain's content root $croot, so a domain's legacy static pages live in
    # its own subtree; the render cache slot below is still host-keyed.)
    # Filesystem safety: _request_host() admits only DNS-shaped hosts
    # (labels of [a-z0-9-] joined by single dots - no '/', no '..', no
    # leading dot), so $sv{alias_host} is safe to use as one path segment.
    my $static_html_path = $html_path;
    {
        my %sv = resolve_site_vars();
        $html_path = "$HOST_CACHE_DIR/$sv{alias_host}/$base.html"
            if $sv{alias_host};
        # SM1284: an engine page's render is the engine's too. It caches in a
        # host slot ('_engine' for the primary: never a DNS name, so never a
        # host's), so serving the manual does not put a docs/ tree of .html back
        # into a docroot its owner has cleared - and every cache sweep already
        # reaches the slots (Lazysite::Util::unlink_host_copies, clear_host_cache).
        $html_path = "$HOST_CACHE_DIR/" . ( $sv{alias_host} || '_engine' ) . "/$base.html"
            if $engine_doc;
    }

    # Stat both source and cache files once - pass results to avoid redundant syscalls
    my @html_stat = stat($html_path);
    my @md_stat   = _draft_is($md_path) ? _draft_stat() : stat($md_path);    # SM1030

    # Auth check - before cache reads to prevent serving protected cached pages
    my $auth_protected = 0;
    my $auth_result    = { ok => 1 };
    my $auth_peek      = {};
    my %site_vars_peek;
    # SM268 H11: the section gate runs for the RESOLVED TARGET, whatever its
    # source, and outside the @md_stat block.
    #
    # It used to sit inside `if (@md_stat)`, so a `.url` page - which has no .md -
    # was never gated, and neither was its render cache. SM181's claim is "every
    # page under /upcoming/ requires an editor"; a .url page under that prefix was
    # public. `.url` pages have never been coverable by `auth:` either, for the
    # same structural reason, so a sysop had no way at all to protect one.
    #
    # Gate on the source that actually exists, so the decision is made once for
    # whatever the request resolves to.
    {
        my $gate_src =
            @md_stat       ? $md_path
            : -f $url_path ? $url_path
            :                undef;
        if ( defined $gate_src ) {
            # SM1583: a page rendered from the private store with no rule over it.
            return if _store_unruled( $gate_src, $uri );
            return if _acl_refused( $gate_src, $uri );
            # Governed => per-identity => never written to or served from the
            # shared render cache.
            $auth_protected = 1 if _acl_governed($gate_src);
        }
    }

    if (@md_stat) {
        # SM181: a folder ACL entry gates the whole section, PAGES included.
        #
        # Access control was per-page or whole-site with nothing in between: to
        # hold back an unfinished section a sysop had to stamp `auth:` on
        # every page in it, and to release it, unstamp every page. There was no
        # atomic "publish the section now".
        #
        # A folder entry in acls.json is that missing middle, and it is the same
        # entry SM223 already uses for static files - so one rule covers the
        # section's pages AND the images and PDFs inside it, which is exactly the
        # static-asset caveat SM181 left open. Deleting the entry publishes the
        # whole subtree in one act.
        #
        # It runs BEFORE check_auth deliberately: a section gate must not be
        # overridable by a page inside the section declaring `auth: none`. The
        # narrower rule wins on PATH depth (longest match), not on which
        # mechanism declared it.
        return if _acl_refused( $md_path, $uri );
        # A page under a governed prefix is per-identity, so it must never be
        # written to or served from the shared HTML cache. SM1068: governed by a
        # read list or a draft flag; a write-only rule leaves it cacheable.
        $auth_protected = 1 if _acl_governed($md_path);

        _timing_to('identity');    # SM1144: what follows is who is asking
        $auth_peek      = peek_auth($md_path);
        %site_vars_peek = resolve_site_vars();
        $auth_result    = check_auth( $uri, $auth_peek, \%site_vars_peek );

        if ( $auth_result->{redirect} ) {
            # SM223: an access refusal, not an ordinary redirect. Flagged so the
            # visitor report can separate "turned away" from every other 302.
            $ACCESS_REC{ar} = 1;
            binmode( STDOUT, ':utf8' );
            print "Status: 302 Found\r\n";
            print "$_\r\n" for _security_headers();                # SM381
            print "Content-Type: text/html; charset=utf-8\r\n";    # SM353
                # SM188: check_auth only returns a redirect for an UNauthenticated
                # request, so this bounce always means "no valid session" - clear the
                # stale lzs_session marker (see the manager bounce above) so the login
                # page shows the form rather than trapping the user.
            print "Set-Cookie: lzs_session=; SameSite=Lax; Path=/; Max-Age=0"
                . ( $ENV{HTTPS} ? "; Secure" : "" ) . "\r\n";
            print "Location: " . $auth_result->{redirect} . "\r\n\r\n";
            return;
        }
        if ( $auth_result->{forbidden} ) {
            %AUTH_CONTEXT = (
                authenticated        => 1,
                auth_user            => $auth_result->{auth_user}            // '',
                auth_name            => $auth_result->{auth_name}            // '',
                auth_denied_reason   => $auth_result->{auth_denied_reason}   // '',
                auth_required_groups => $auth_result->{auth_required_groups} // [],
                no_password          => _request_no_password(),
            );
            serve_403($auth_result);
            return;
        }

        # Set auth context for TT rendering
        #
        # SM743: auth_name gets its FIRST producer on the native auth path.
        #
        # It had exactly one before - the X-Remote-Name header, set by an
        # upstream proxy doing external authentication - and nothing anywhere
        # set $auth_result->{auth_name}, so on a site using lazysite's own auth
        # this was permanently ''. Meanwhile the admin bar is written to prefer
        # a display name over the login, and `display_name` was a stored,
        # editable setting whose only reader in the whole tree was the users
        # tool that wrote it. An operator could set it, watch it save, and never
        # see it anywhere.
        #
        # The header still WINS where one is present: a deployment behind
        # header auth has an upstream that knows who this is, and its answer
        # should not be second-guessed by a local record.
        #
        # RAW, not escaped. Both sinks escape - SM709 at the point the TT stash
        # is built, and again at the admin bar, which reads %AUTH_CONTEXT
        # directly - so escaping here would double-escape and put `O&#39;Brien`
        # on the page. This is also what finally makes SM709's escaping
        # reachable: it has guarded a value nothing on our fleet could populate.
        my $native_name = $auth_result->{auth_name};
        if ( !defined $native_name || !length $native_name ) {
            $native_name = _display_name_for( $auth_result->{auth_user} );
        }

        %AUTH_CONTEXT = (
            authenticated => $auth_result->{authenticated} // 0,
            auth_user     => $auth_result->{auth_user}     // '',
            auth_name     => $native_name                  // '',
            auth_email    => $auth_result->{auth_email}    // '',
            auth_groups   => $auth_result->{auth_groups}   // [],
            no_password   => _request_no_password(),
        );

        # Mark as protected if the page requires ANY auth (not just 'required')
        # or is group-restricted. A protected page is never served from - nor
        # written to - the global .html cache. This must cover EVERY non-public
        # auth level, notably `auth: manager`: a manager page's server-rendered
        # shell embeds per-user, capability-gated chrome (the nav menu gated on
        # manager_caps), so caching it would (a) serve a stale menu that ignores a
        # just-granted capability until the cache is busted - the "I granted the
        # cap but the Domains link never appeared without a re-login" bug - and
        # (b) leak one user's capability-gated menu to another via the shared
        # cache. Only `auth: none` (public) stays cacheable.
        my $auth_level = $auth_peek->{auth}
            || $site_vars_peek{auth_default}
            || 'none';
        $auth_protected = 1
            if $auth_level ne 'none'
            || ( $auth_peek->{groups} && @{ $auth_peek->{groups} } );
    }
    _timing_to('render');    # SM1144: the identity is settled; what follows is the answer

    # Payment check (after auth - auth group bypass may apply)
    my $payment_protected = 0;
    if (@md_stat) {
        my $payment_peek = peek_payment($md_path);

        # Merge auth_groups from auth peek for bypass check
        if ( exists $auth_peek->{groups} && @{ $auth_peek->{groups} } ) {
            $payment_peek->{auth_groups} = $auth_peek->{groups};
        }

        my $payment_result = check_payment(
            $uri, $payment_peek, $auth_result, \%site_vars_peek );

        if ( $payment_result->{payment_required} ) {
            serve_402($payment_result);
            return;
        }

        if ( ( $payment_peek->{payment} // '' ) eq 'required' ) {
            $payment_protected = 1;

            %PAYMENT_CONTEXT = (
                payment_required => 0,
                payment_amount   => $payment_peek->{payment_amount}   // '',
                payment_currency => $payment_peek->{payment_currency} // '',
                payment_address  => $payment_peek->{payment_address}  // '',
                payment_paid     => $payment_result->{paid}           // 0,
                payment_payer    => $payment_result->{payer}          // '',
                payment_bypassed => $payment_result->{bypassed}       // 0,
            );
        }
    }

    # SM825: THE SOURCE ALTERNATE, answered HERE and nowhere else.
    #
    # After every gate - the section ACL, the page's `auth:`, and payment - so
    # the alternate is refused on exactly the terms the rendering is refused on,
    # with no second copy of the decision to keep in step.
    #
    # And BEFORE try_serve_cache, which is load-bearing rather than tidy:
    # that cache is keyed on $base, and sanitise_uri has already collapsed
    # `/page` and `/page.md` to the SAME $base. A markdown body written into
    # that slot would afterwards be served as the page to every visitor until
    # it expired, and a markdown body read out of it would be served as the
    # alternate. One slot cannot hold two representations, so the alternate
    # neither reads nor writes it.
    if ( @md_stat && !defined $DRAFT_MD && _wants_source_alternate($uri) ) {
        my $src = _source_alternate($md_path);
        if ( defined $src ) {
            $ACCESS_REC{s} = 200;
            binmode( STDOUT, ':utf8' );
            print "Status: 200 OK\r\n";
            print "Content-Type: text/markdown; charset=utf-8\r\n";
            print "$_\r\n" for _security_headers();    # SM381

            # The rendering is the thing to index; the alternate is the same
            # words for a reader that wants them without markup, so it must not
            # compete with the page in a search index.
            print "X-Robots-Tag: noindex\r\n";
            # Never cached at the edge either, for the same reason the engine
            # cache is bypassed above: one URL family, two representations.
            print "Cache-Control: no-store\r\n\r\n";
            print $src;
            return;
        }
        # Unreadable: fall through and let the render path answer, which will
        # say what it says about a page it also cannot read. An empty 200 would
        # be the alternate claiming the page has no prose.
        log_event( 'WARN', $uri,
            'source alternate requested but the page could not be read',
            page => $md_path );
    }

    # Combined protection flag. auth_protected / payment_protected come
    # from front-matter; is_auth_surface() covers login/logout, which
    # ship with `auth: none` but must never be cached because they
    # embed per-request TT variables (query.next etc.).
    #
    # SM857: and a page binding `db:<table>(mine)`, which renders the signed-in
    # viewer's own rows. A shared cache would serve one person's rows to the
    # next, so it takes exactly the gated page's treatment: never read from or
    # written to the page cache, no-store on output. `_protected` reaching
    # process_md is also what resolve_db checks before it will apply (mine).
    # SM1369 X3: and a page source an extension declares per viewer (the peek
    # reads the prefixes from the hook index), which takes the same treatment.
    my $per_viewer = ( @md_stat && do { my $pk = _peek_md($md_path); $pk->{db_mine} || $pk->{per_viewer_source} } ) ? 1 : 0;
    my $protected  = $auth_protected || $payment_protected || $per_viewer
        || is_auth_surface($uri);

    # SM071: theme/layout preview. A valid preview cookie overrides the
    # active layout/theme for this request only (%PREVIEW_CONTEXT, merged
    # in render_content) and forces the request uncacheable - never served
    # from cache, never written to cache (NOCACHE), and no-store on output
    # via the protected flag. Reset per request so a stale value cannot
    # leak under a persistent interpreter.
    %PREVIEW_CONTEXT = ();
    $main::RENDER_BY_ADDRESS = 0;   # SM1141: per request, as the pool reuses this process
    if ( my $pv = check_preview() ) {
        %PREVIEW_CONTEXT       = ( layout => $pv->{layout}, theme => $pv->{theme} );
        $protected             = 1;
        $ENV{LAZYSITE_NOCACHE} = '1';
        log_event( 'INFO', $uri, 'preview render',
            layout => $pv->{layout}, theme => $pv->{theme}, user => $pv->{user} );
    }

    # SM1030: a draft is the gated page's case and the preview cookie's: never
    # read from or written to any cache. The sinks refuse a draft request on
    # their own as well (request.pm); this keeps the render on the path that
    # writes nothing to begin with.
    if ( defined $DRAFT_MD ) {
        $protected = 1;
        $ENV{LAZYSITE_NOCACHE} = '1';
    }

    # SM1290: a page previewed in a theme that is not the active one takes the
    # draft's treatment: never read from or written to any cache.
    if ( defined $PREVIEW_THEME ) {
        $protected = 1;
        $ENV{LAZYSITE_NOCACHE} = '1';
    }

    # Check if this page declares query_params and request has matching ones
    my $has_query_request = 0;
    my $declared_params   = undef;

    if ( %query_params && @md_stat ) {
        $declared_params = peek_query_params($md_path);
        if ($declared_params) {
            # Check if any declared param appears in the request
            for my $p (@$declared_params) {
                if ( exists $query_params{$p} ) {
                    $has_query_request = 1;
                    last;
                }
            }
        }
    }

    # nocache: true - render fresh on every request (dynamic per-request content
    # such as the visitor's own IP); never served from or written to the cache.
    if ( @md_stat && _peek_md($md_path)->{nocache} ) {
        $ENV{LAZYSITE_NOCACHE} = '1';
    }

    # SM969: A FORM OUTCOME IS THIS REQUEST'S, NEVER THE PAGE'S. The banner reads
    # `form=` and `outcome=` from the query string itself (convert_fenced_form),
    # and neither is a declared query_params name - so the request counted as
    # query-free: it was answered from the cache (the visitor did not see their
    # outcome), and when the cache was cold the render WAS the cache. One
    # visitor's link text then stood on the page, in the alert style, for every
    # later visitor. The same treatment as `nocache: true`, for this request only.
    if ( exists $query_params{form} && exists $query_params{outcome} ) {
        $ENV{LAZYSITE_NOCACHE} = '1';
    }

    # Fast path: serve from cache if eligible. Skip when NOCACHE,
    # query-carrying request, or any protection flag is set.
    $KEPT_LAPSED = 0;    # SM1559: this request's, never the last one's (a pooled worker)
    unless ( $ENV{LAZYSITE_NOCACHE} || $has_query_request || $protected ) {
        return if try_serve_cache( $base, $md_path, $html_path,
            \@html_stat, \@md_stat );
    }

    # .md exists but no cache yet - process it
    # realpath check runs here on the write path only, not on cache hits
    if (@md_stat) {
        # SM151: confine against the domain's content root (== $DOCROOT when no
        # content_root), so a symlink inside one domain's tree cannot serve a
        # sibling domain's or the docroot's files (spec S1).
        my $real = _draft_is($md_path) ? _draft_real($md_path) : realpath($md_path); # SM1030
        if ( !_path_under_content( $real, $croot )
            && !( $engine_page && ( _engine_page_real($real) || _extension_page_real($real) || _extension_site_page_real($real) ) ) ) # SM1283, SM1369 X6, SM1587
        {
            not_found($uri);
            return;
        }

        # Filter query params to declared allowlist only
        my %filtered_query;
        if ( $declared_params && $has_query_request ) {
            for my $p (@$declared_params) {
                $filtered_query{$p} = $query_params{$p}
                    if exists $query_params{$p};
            }
        }

        # Inject protection flag into filtered_query to prevent caching
        if ($protected) {
            $filtered_query{_protected} = 1;
        }

        # SM1559 (ruling 375): ONE RENDER PER KEPT PAGE AT A TIME. A copy lapsed
        # by its ttl alone is rendered afresh by the request that takes the
        # page's lock; a request that finds it taken serves the lapsed copy at
        # once and never waits. A lock that cannot be made (undef) is not a
        # reason to wait either: the request renders as it always did.
        my $render_lock;
        if ($KEPT_LAPSED) {
            $render_lock = render_lock_take($html_path);
            if ( defined $render_lock && !$render_lock ) {
                my @now = stat $html_path;
                _serve_kept_during_render( $base, $md_path, $html_path, @now ? \@now : \@html_stat );
                return;
            }

            # Taken by this request: the render that held it may have landed
            # between the stat above and now, and a second one for a copy that
            # is fresh again is the very thing the lock is for.
            if ($render_lock) {
                my @now = stat $html_path;
                return if @now && try_serve_cache( $base, $md_path, $html_path, \@now, \@md_stat );
            }
        }

        my $page = process_md( $md_path, $html_path, $md_stat[9], \%filtered_query );

        # The copy is written (or left): let the next request render.
        undef $render_lock;

        # SM1141: a template that asked the visitor's address made this render the
        # visitor's own (process_md has already kept it out of the cache).
        $protected = 1 if $main::RENDER_BY_ADDRESS;

        # SM1559: process_md answered with the copy it already had, because a
        # read this render depends on failed. That copy is neither re-recorded
        # nor a fresh render; it is sent for a second, as it is about to be tried
        # again.
        my $kept_good = $main::RENDER_KEPT_GOOD ? 1 : 0;
        my $ct   = peek_content_type($md_path);
        my $ttl = $protected ? undef : _ttl_until( peek_ttl($md_path), $TT_DEP_EXPIRES ); # SM1356
        $ttl = 1 if $kept_good && defined $ttl;
        unless ( $protected || $kept_good ) {
            write_ct( $base, $ct );

            # SM311: record what this render read, beside the render itself. Written
            # AFTER process_md, because that is what resolved the sources - a `scan:`
            # glob's matches are not knowable from the front matter alone.
            write_deps( $base, _peek_md($md_path)->{tt_deps} );    # SM1598
        }
        log_event( 'INFO', $uri, 'page rendered' ) unless $kept_good;
        # Admin bar added here (post-cache, per-viewer), not inside the cached page.
        my $sent = _inject_admin_bar_live( $page, $md_path );

        # SM1498: the render just written to the cache is the shared copy, so it
        # is sent as one - only when it was written (not protected, not NOCACHE,
        # not a query-bound render) and is what is being sent.
        my $entry;
        $entry = _fresh_entry( $html_path, $page )
            if !$protected && !$ENV{LAZYSITE_NOCACHE} && !$has_query_request && !defined $DRAFT_MD && $sent eq $page;
        output_page( $sent, $ct, $ttl, $protected, undef, undef,
            _peek_md($md_path)->{permissions}, $entry );    # SM1174, SM1266
        return;
    }

    # Found .url - fetch remote content
    if ( -f $url_path ) {
        my $real = realpath($url_path);
        if ( !_path_under_content( $real, $croot ) ) {
            not_found($uri);
            return;
        }
        # SM837: a failed fetch answers with its own status, never a 200.
        # SM1069: the protected flag reaches the .url branch, as it reaches the
        # .md one. It never did, so a .url page under a read rule was answered
        # cacheable and its render read and written beside its source.
        my ( $page, $status ) = process_url( $url_path, $html_path, ( stat($url_path) )[9], $protected );
        my $ct = peek_content_type($url_path);
        write_ct( $base, $ct ) unless $protected;
        output_page( _inject_admin_bar_live( $page, $url_path ), $ct, undef, $protected, $status );
        return;
    }

    # SM133: static-HTML fallback for migrations. With no .md/.url source but a
    # sibling static <base>.html present, serve it verbatim (a legacy page from a
    # pre-lazysite site) rather than 404ing. Auto-detected - no setting. A .md
    # always wins (handled above), so a page flips to lazysite the moment its
    # Markdown lands; a final cache-invalidate then clears any stale render.
    # NOTE: verbatim serve does NOT process Apache SSI - for SSI sites the vhost
    # rewrite (lazysite-app.tpl) maps the clean URL to the .html so Apache expands
    # includes; this branch is the portable net (dev server / non-Apache fronts).
    # (SM110: checked against the SIBLING path - a legacy static page is
    # authored content shared by every host, never a per-host render cache.)
    if ( -f $static_html_path ) {
        my $real = realpath($static_html_path);
        if ( _path_under( $real, $croot ) ) {
            # SM223: a source-less static is reachable by anyone who knows its
            # path, so the ACL is the only thing that can protect it. No entry
            # means served, exactly as before.
            return if _acl_refused( $static_html_path, $uri );
            my $ct = read_ct($base) || 'text/html; charset=utf-8';
            log_event( 'INFO', $uri, 'static-html fallback (no .md source)' );
            # A file that carries an ACL entry is per-identity, so it must not be
            # stored by a cache that does not know who asked.
            output_page( read_file($static_html_path), $ct, undef,
                _acl_governed($static_html_path) );
            return;
        }
    }

    # SM151 P6: per-domain static files. On a content-rooted host, a request for
    # a real static file under the content root (sitemap.xml, feed.rss, robots.txt,
    # images, css, downloads) is served from that subtree with a content-type from
    # its extension - so each domain's own SEO artefacts and assets serve at its
    # URL. Production fronts serve these directly or via a per-host vhost rewrite;
    # this is the portable net (dev server / FallbackResource-only fronts). Gated
    # on $croot ne $DOCROOT so the primary docroot's behaviour is unchanged.
    #
    # SM223: on a site that HAS an ACL store the front end now routes existing
    # statics here, because a file the web server hands over directly cannot be
    # gated by anything the engine does. So the primary docroot has to be
    # servable from here too. A site with no acls.json keeps the previous
    # condition exactly, and its statics are still served directly by the front
    # end - the cost of the indirection falls only on sites that asked for it.
    #
    # n981: AND UNDER A ONE-RULE FRONT END, whatever the store. The front door
    # (the pool's, lazysite-front.pl's) answers an existing file on a site with no
    # store as 'static' and sends it HERE, because nothing else serves it; the
    # condition below was written for the vhost templates that serve it directly,
    # and left every such file a 404 (BOOM Lab, 0.17.13). The ACL check inside
    # _serve_content_static is unchanged, so a store is still enforced.
    if ( ( $croot ne $DOCROOT || $FRONT_DOOR || -f "$LAZYSITE_DIR/auth/acls.json" )
        && _serve_content_static( $croot, $base, $uri ) )
    {
        return;
    }

    # SM382: THE ENGINE'S OWN ASSETS ARE NOT SITE CONTENT, so they resolve from
    # the DOCROOT even for a domain with its own content root.
    #
    # SM352 moved the engine's chrome out of inline blocks and into
    # /assets/lazysite-chrome.{css,js}, which ship into the docroot. Static
    # resolution is content-root scoped and refuses anything outside it, so on a
    # content-rooted secondary domain the bundle 404s - and the frame
    # suppression, the SM099 auth-control sync and the form submit and
    # multi-step handling all stop, silently, because the script never loads.
    # Measured on a two-root fixture: 200 on the primary, 404 on the secondary.
    #
    # NARROW ON PURPOSE. This is an explicit list of engine-owned paths, not a
    # general fallback to the docroot - a general one would be a way out of the
    # content-root confinement that SM151 exists to enforce, which is the
    # opposite of what this file spends its effort on.
    if ( $croot ne $DOCROOT && _is_engine_asset($uri) ) {
        return if _serve_content_static( $DOCROOT, $base, $uri );
    }

    # SM293 step 3: a generated registry (sitemap.xml, llms.txt, the feeds) is
    # served from here rather than written into the document root. Before the
    # alias lookup and the 404, because these are real URLs the site publishes -
    # and after the static handler, so a hand-authored sitemap.xml an operator
    # put in their content still wins.
    # SM1155: the app manifest and worker are generated from settings, as a
    # registry is, and like one lose to a file the site really has at that path.
    # SM1369 X5: an asset an enabled extension declares is served from its
    # payload, on every domain, at /assets/<id>-<file> and at its alias - after
    # the static handler for the same reason.
    return if _serve_extension_asset($uri);
    return if _serve_app($uri);
    return if _serve_registry($uri);

    # SM134: alias redirects. A page may declare `aliases:` (old/alternate URLs);
    # those are maintained in lazysite/aliases.json. Only when nothing else matched,
    # a requested path that is a known alias redirects to the canonical page - 301
    # by default, 302 for `aliases_temp:` entries (SM134 follow-ups). The target
    # is always the declaring page's own URL, so this is not an open redirect.
    if ( my $hit = _alias_lookup() ) {
        my ( $canon, $code ) = @{$hit};
        my $phrase = $code == 302 ? 'Found' : 'Moved Permanently';
        log_event( 'INFO', $uri, 'alias redirect', to => $canon, code => $code );
        # SEC-2026-07 (Low/Info): $canon is author-controlled (front-matter
        # aliases -> aliases.json). Strip CR/LF from the Location header (no
        # header injection) and HTML-escape it in the body (no reflected XSS).
        ( my $loc = $canon ) =~ s/[\r\n]//g;

        # SM482: THE QUERY STRING TRAVELS WITH THE REDIRECT.
        #
        # It was dropped, and on a live hosting site that discarded the only
        # thing the URL was carrying: a customer whose service is down lands on
        # `/forms/service-report.shtml?https://their-site/`, and the page reads
        # the query string to say WHICH service. The alias resolved the path
        # and threw the payload away, so the form no longer knew what it was
        # reporting on.
        #
        # A redirect that keeps the path and discards the parameters is not the
        # same URL: `?page=3`, `?utm_source=...`, a search term and a session
        # marker all vanish, and every one of them is somebody's link. This is
        # what a 301 is expected to preserve, and every other redirect in this
        # file already does.
        #
        # THE ALIAS TARGET MAY CARRY ITS OWN QUERY, since it is an author's
        # front-matter string. When it does, the request's parameters are
        # APPENDED to it rather than replacing it - the author's are part of
        # where they are sending people, and the visitor's are what they
        # brought with them.
        if ( defined $ENV{QUERY_STRING} && length $ENV{QUERY_STRING} ) {
            ( my $qs = $ENV{QUERY_STRING} ) =~ s/[\r\n]//g;
            $loc .= ( $loc =~ /\?/ ? '&' : '?' ) . $qs;
        }

        my $canon_h = _esc_html($loc);
        print "Status: $code $phrase\r\n";
        print "$_\r\n" for _security_headers();    # SM381
        print "Location: $loc\r\n";
        print "Content-Type: text/html; charset=utf-8\r\n\r\n";
        print qq(<!DOCTYPE html><html><body>Moved to )
            . qq(<a href="$canon_h">$canon_h</a></body></html>\n);
        return;
    }

    # SM802: the URL remapper. LAST before the 404, and after the site's own
    # aliases, so a real page and an alias both win - a migration rule can cover
    # a link nobody else answers and can never shadow site content.
    return if _remap_redirect();

    # SM1397: a site with no favicon of its own answers /favicon.ico and
    # /favicon.svg with the engine's, so a hand-made layout that links one does
    # not 404 on a fresh site. Last, after every file, page, alias and rule.
    return if _serve_favicon_fallback($uri);

    # SM1649: the address of a page with a trailing slash added is the page's own,
    # moved. Last, so an alias, a remap rule or a folder index at the address wins.
    return if _trailing_slash_redirect( $uri, $qs_source );

    # No source found - serve 404 page
    not_found($uri);
}

# --- Declared content roots and the lazy-load bootstrap ---
#
# SM944 S18: THESE TWO STAY IN THE SCRIPT while the page pipeline they sat in is
# a part (lazysite-processor/pipeline.pm), because moving either changes
# behaviour. _declared_content_roots' memo statements carry initialisers, which
# run here after the main flow and in a part would run inside the loader's
# BEGIN: the processor loaded as the tests load it (`do`, which serves one
# request) clears the memo that request filled, and a part would keep it (the
# S14 shape; tmp/sm944-s18-memo-probe.pl). _lazy_lib finds the Lazysite tree
# from __FILE__, which in a part names a file one directory lower, so the three
# directories it searches would each move up one level.

# SM151 §7: the directories declared as content roots in lazysite.conf (the base
# `content_root:` and every `alias.<host>.content_root:`), as absolute paths
# under the docroot. A page scan skips any directory in this set that is not its
# own scan root, so a bare-docroot host's sitemap/search never enumerates a
# client subtree, and no domain lists a nested sub-domain's pages. Paths are the
# plain "$DOCROOT/<rel>" string form (not realpath) to match the scan walk,
# which builds "$dir/$entry" from the docroot down; symlinked dirs are already
# skipped separately, so no symlink normalisation is needed here.
{
    # PO-3: memoised on the conf mtime. Every scan and every registry walk asked
    # for this set, and each ask re-read and re-parsed lazysite.conf.
    #
    # EQUIVALENCE. The answer is a pure function of the conf file's text and
    # $DOCROOT, neither of which this process changes, so within one request the
    # memo returns exactly the hash a re-read would have built. The bare block is
    # the file's existing idiom for a lexical shared with one sub, and the key is
    # the SAME signature resolve_site_vars memoises on a few thousand lines down
    # (P-2): the conf's mtime, so an edit between requests re-reads even in a
    # persistent worker that never calls reset_request_state, and a second edit
    # inside the same clock second is stale to exactly the degree the site vars
    # already are. A missing conf keys as -1 and still answers with the empty set.
    my %_droots_cache;
    my $_droots_sig    = '';
    my $_droots_loaded = 0;

    sub _declared_content_roots {
        # SM1512 R3: the signature is the file's identity (device, inode, size, mtime,
        # ctime), not the mtime alone, and the text is the worker's held copy.
        my $sig = -f $CONF_FILE ? _conf_sig($CONF_FILE) : -1;
        return {%_droots_cache} if $_droots_loaded && $sig eq $_droots_sig;

        my %roots;
        if ( -f $CONF_FILE ) {
            my $text = _conf_text( $CONF_FILE, ':utf8' );
            if ( defined $text ) {
                while ( $text =~ /^(?:alias\.\S+\.)?content_root\h*:\h*(.+?)\h*$/mg ) {
                    ( my $rel = $1 ) =~ s{^/+|/+$}{}g;
                    next unless length $rel;
                    next if $rel =~ m{(?:^|/)\.\.(?:/|$)};    # ignore traversal shapes
                    $roots{"$DOCROOT/$rel"} = 1;
                }
            }
        }

        # A COPY out, never the memo itself: the old sub handed back a hash no
        # other caller held, and a caller that decided to write to what it got
        # must not reach the next caller's answer.
        %_droots_cache  = %roots;
        $_droots_sig    = $sig;
        $_droots_loaded = 1;
        return {%roots};
    }
}

# The lazy-load bootstrap, once (PR-1). The processor is module-free by design
# (ADR 0001) and carries NO global @INC bootstrap, so every site that requires a
# Lazysite module on a cold path has to locate the module tree for itself first -
# resolve_db's comment records what happened the one time a site forgot.
#
# This is the three verbatim copies (_chrome, fetch_url, resolve_db) as one sub.
# It searches for the tree only when the module is not already loaded, exactly as
# the copies did; the require then runs unconditionally, which is what resolve_db
# already did and what the other two amounted to - a require of a loaded file is
# the same %INC lookup their `unless` performed.
sub _lazy_lib {
    my ($module) = @_;
    ( my $file = $module ) =~ s{::}{/}g;
    $file .= '.pm';
    unless ( $INC{$file} ) {
        require Cwd;
        require File::Basename;
        # SM1078: then the docroot's ../lib, where install.pl puts it whatever
        # --cgibin was (one rule in every script a cgi-bin runs, t/lint/263).
        # $DOCROOT is that same docroot read at file scope: under the pool a
        # sub sees the request's %ENV, not the pool's (t/lint/43).
        my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
        my $doc = $DOCROOT // '';
        for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib", ( length $doc ? "$doc/../lib" : () ) ) {
            if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
        }
        # SM1369 X7: a module that is not core's is an extension's, in its
        # payload lib beside core's lib, reached by the one rule.
        unless ( grep { !ref && -f "$_/$file" } @INC ) {
            require Lazysite::Extensions;
            return Lazysite::Extensions::require_payload($module);
        }
    }
    require $file;
    return 1;
}

# --- Site vars and their memo ---
#
# SM944 S14: THIS BLOCK STAYS IN THE SCRIPT while the sources around it are a
# part (lazysite-processor/sources.pm), because its `my` statements carry
# initialisers and where they run is behaviour. Here they run after the main
# flow, so the processor loaded as the tests load it (`do`, which serves one
# request) has the memo cleared once the load is done. In a part they would run
# inside the loader's BEGIN, before that request, and leave the load request's
# vars cached: rewrite the conf under the same mtime and ask again, and the part
# answers the old conf where the script answers the new. Moving it is a change
# of behaviour, not a move.
{
    # P-2: per-process memoization of resolve_site_vars(). The file now calls it
    # from twenty-odd sites - main() alone reaches it five times, and
    # render_content, update_registries, scan_pages and the layout and chrome
    # helpers each ask again - so a single request would otherwise re-read and
    # re-parse the conf many times over. Under CGI, one process = one request,
    # so the cache is request-scoped automatically.
    #
    # *** FastCGI / D016 note ***
    # Under a persistent-process model the cache MUST be reset at the start of
    # every request iteration; handle_one_request() calls reset_request_state()
    # for exactly that. Belt-and-suspenders, the cache is ALSO self-invalidating:
    # it is keyed on (conf mtime, request host), so a conf edit or a different
    # host on the next request re-resolves even if a runner never calls reset.
    # This makes the resolver correct under any process model, not just ones that
    # remember to reset - the durable fix for "conf change invisible to a
    # persistent worker".
    my %_site_vars_cache;
    my %_site_vars_deps;    # SM1598: what the site vars read, given back on every call
    my $_site_vars_loaded = 0;
    my $_site_vars_sig    = '';

    sub resolve_site_vars {
        return () unless -f $CONF_FILE;
        my $sig
            = ( ( stat $CONF_FILE )[9] // 0 ) . "\0" . ( _request_host() // '' );
        if ( $_site_vars_loaded && $sig eq $_site_vars_sig ) {
            _tt_dep_state_give(%_site_vars_deps);    # SM1598
            return %_site_vars_cache;
        }
        $_site_vars_sig = $sig;

        # SM1512 R3: the worker's held read and split of the file (copies, so nothing
        # this request does to them reaches the next). An unreadable file dies here as
        # read_file did, and the callers' evals and 500 path are what they were.
        my ( $defs_ref, $alias_rows, $text ) = _conf_parsed( $CONF_FILE, ':utf8' );
        die "Cannot read $CONF_FILE: $!\n" unless defined $text;
        my %defs = %$defs_ref;

        # SM110: domain aliases. When the request's (sanitised) Host header
        # matches a host declared in alias_hosts, overlay that host's
        # whitelisted alias.<host>.<key> overrides onto the base conf. The
        # primary host, any undeclared host, and any malformed Host header
        # all keep the base conf untouched - zero behaviour change when
        # alias_hosts is unset. Alias lines use dotted keys, which the \w+
        # base parse above cannot match, so they never leak into base vars.
        my $alias_host = q{};
        # SM1118: the instance's maintenance switch covers every domain, so an alias
        # line cannot take its host out of it (Lazysite::Maintenance::status, which
        # decides; this keeps the cheap test in front of it honest).
        my $base_maint = $defs{maintenance};
        my $base_croot = $defs{content_root} // '';    # SM1340, below
        my $own_dg     = 0;    # SM1340 ruling 114: this host names its own guide
        my $own_nav    = 0;    # SM688: this host has a nav_file of its own: no named navs
        if ( defined $defs{alias_hosts} ) {
            my $req_host = _request_host();
            my %declared;
            for my $h ( split /,/, lc $defs{alias_hosts} ) {
                $h =~ s/^\s+|\s+$//g;
                $declared{$h} = 1 if length $h;
            }
            # SM436: say so when a Host matches NOTHING and the default
            # answers. This is the silent half of the defect that cost an
            # afternoon: a domain configured under a name no request carries
            # never matches, so every request falls through here and the
            # visitor is served the PRIMARY's site under someone else's name.
            # The engine cannot know it is disappointing anyone - a
            # non-matching Host is indistinguishable from a genuinely unknown
            # one, which is the correct and documented behaviour for traffic
            # arriving from outside.
            #
            # So it is logged rather than refused, and only when aliases are
            # CONFIGURED at all: on an instance declaring alias_hosts, a Host
            # that matches none of them is worth one greppable line. A
            # single-site instance never reaches this branch.
            if ( length $req_host && !$declared{$req_host} ) {
                log_event( 'INFO', _request_page(),
                    'host matched no configured domain - serving the default site',
                    host => $req_host );
            }

            if ( length $req_host && $declared{$req_host} ) {
                $alias_host = $req_host;
                # Greedy (\S+) so a host whose label collides with a conf
                # key (alias.theme.example.com.theme) still splits at the
                # LAST dot; keys never contain dots.
                for my $row (@$alias_rows) {
                    my ( $host, $key, $val ) = @$row;
                    next unless $host eq $alias_host;
                    if ( $ALIAS_OVERRIDE_KEYS{$key} ) {
                        $defs{$key} = $val;
                        $own_nav    = 1 if $key eq 'nav_file';       # SM688
                        $own_dg = 1 if $key eq 'design_guide';
                    }
                    else {
                        log_event( 'WARN', _request_page(),
                            'alias override ignored - key not whitelisted',
                            host => $host, key => $key );
                    }
                }
            }
        }

        $defs{maintenance} = $base_maint
            if defined $base_maint && $base_maint !~ /\A\s*(?:off|disabled|false|no|0)\s*\z/i;

        # SM1598: the site vars' own record, kept apart from the render's
        my %_before = _tt_dep_state_take();
        my %vars    = resolve_tt_vars( \%defs );

        # The active alias host as a TT var ('' on the primary), so layouts
        # can branch per host or mark canonical links. Set AFTER
        # resolve_tt_vars: authoritative, never conf-overridable.
        $vars{alias_host} = $alias_host;

        # SM1340: the design guide is a path in the primary's content, so a host
        # with a content root of its own links none (the path would name a page
        # of a different site). An alias serving the primary's content keeps it.
        # Ruling 114: an alias.<host>.design_guide line is that host's own guide,
        # a path in its own content, so it holds whatever the host's content root.
        # No guide is no variable, so a site without the key has the stash it had.
        {
            my $dg = !$own_dg && ( $defs{content_root} // '' ) ne $base_croot
                ? ''
                : _design_guide_path( $defs{design_guide} );
            if ( length $dg ) { $vars{design_guide} = $dg }
            else              { delete $vars{design_guide} }
        }

        # SM155: the sanitised host actually being served - primary OR alias -
        # as a TT var, so a single content_root can render differently per
        # domain: [% IF domain == 'clienta.com' %]...[% END %]. Unlike
        # alias_host (empty on the primary), this is always the real host.
        # Authoritative (never conf-overridable) and DNS-alphabet-only, so it
        # can never carry markup; cached per host (each alias host has its own
        # cache slot), so a page served from cache keeps the correct value.
        $vars{domain} = _request_host();

        # P14 (ruled 2026-10-12, "Render from the canonical"): the address of
        # the domain this host is an alias of - its own site_url when it is the
        # canonical one. The canonical link and the registries render from it;
        # the host keeps serving under its own name and its own site_url.
        # Authoritative, never conf-overridable, like alias_host above.
        {
            my ( $canon_host, $canon_url ) = _canonical_of( $text, $alias_host );
            $vars{canonical_url}
                = $canon_host eq $alias_host
                ? ( $vars{site_url} // '' )
                : ( do { my %r = resolve_tt_vars( { site_url => $canon_url } ); $r{site_url} } // $canon_url );
        }

        %_site_vars_deps = _tt_dep_state_take();
        _tt_dep_state_give(%_before);
        _tt_dep_state_give(%_site_vars_deps);

        # SM688: a gated item is a token in the render, never its text (see
        # _nav_gate); the table that resolves the tokens rides with the vars.
        # Named navs go to the hosts that share the default nav.
        {
            my ( %gates, $n );
            $n = 0;
            $vars{nav} = _nav_gate( parse_nav( _nav_file_for( \%vars ) ), \%gates, \$n );
            my %named;
            unless ($own_nav) {
                for my $name ( _named_nav_names() ) {
                    $named{$name} = _nav_gate( parse_nav("$LAZYSITE_DIR/navs/$name.conf"), \%gates, \$n );
                }
            }
            $vars{_navs_named} = \%named;
            $vars{_nav_gates}  = \%gates;
        }

        %_site_vars_cache  = %vars;
        $_site_vars_loaded = 1;
        return %_site_vars_cache;
    }

    # Reset all per-request caches. Call at the top of each request loop
    # iteration under FastCGI (D016). Harmless under CGI.
    sub reset_request_state {
        %_site_vars_cache  = ();
        %_site_vars_deps   = ();
        $_site_vars_loaded = 0;
        $_site_vars_sig    = '';
        undef $REQUEST_CROOT;        # SM151: recomputed per request in main()
        undef $ENGINE_DOC_RENDER;    # SM1284
        %MAINT = ();                 # SM1118: this request's maintenance outcome
        undef $ACL_MAP_CACHE;        # SM973: a pooled worker re-reads acls.json
        undef $DRAFT_BYTES;          # SM1030
        undef $DRAFT_MD;
        undef $PREVIEW_THEME;        # SM1290
        @TT_DEP_STAMPS = ();         # SM1357
        undef $TT_DEP_EXPIRES;       # SM1356
        undef $PREVIEW_THEME_STATE;
        _reset_peek_cache();
        # SM1169 (t/lint/269): three more a pooled worker kept from the last visitor.
        # The payer and the paid flag of a payment-gated page fed the template
        # stash of every later render; the language of the last page went out as
        # the next response's Content-Language; and the scan's identity was the
        # FIRST visitor's for the worker's life.
        %PAYMENT_CONTEXT = ();
        $RESPONSE_LANG   = 'en';
        _reset_scan_identity();
        # SM1181 S2 (T1, T7): the identity value, at the START, so a request that
        # died before its end leaves nothing the next one reads; and the session
        # store's fault flag (SM1024), which the verifier sets and a later call
        # that returns early would otherwise still see. The module may not be
        # loaded (ADR 0001): clearing an unloaded package's variable is harmless.
        undef $REQUEST_IDENT;
        {
            no warnings 'once';
            $Lazysite::Auth::Session::STORE_FAULT = '';
        }
    }
}

# --- Utilities ---

sub read_file {
    my ($path) = @_;
    open( my $fh, '<:utf8', $path ) or die "Cannot read $path: $!\n";
    local $/;
    my $content = <$fh>;
    close $fh;
    return $content;
}

# SM1512 R3 (n956): A WORKER HOLDS THE PARSED lazysite.conf, KEYED BY THE FILE'S IDENTITY.
#
# Under the pool a worker answers many requests, and each one used to open and
# re-read lazysite.conf from half a dozen places (the site vars, the proxy
# identity, the security-header settings, the maintenance gate's text ...): 7-8 ms of
# a 9.5 ms anonymous page was this `config` phase under load (SM1512). Now the
# file is read and split once per identity, and every reader asks here.
#
# THE KEY is the file's device, inode, size, mtime and ctime, the times as
# Time::HiRes::stat gives them (a double, so microseconds in practice; whole seconds
# where HiRes is unavailable). Never mtime alone: a save inside the same second
# changes the size or the HiRes time, a replaced file (rename over) has a new inode,
# and a chmod/chown/ACL change moves the ctime, so a file that has become unreadable
# is looked at again and is not served from here. The stat is taken BEFORE the read:
# a file that changes between the two is cached under the older key and re-read on the
# next ask, never the reverse. A file stamped within the last quarter second is not held
# at all (see "racily clean" below): its stamp cannot yet tell two writes apart.
#
# NOT CACHED: a file that cannot be statted or opened. The entry is dropped and the
# caller gets undef, which every reader already treats as it treated a failed open.
#
# PER PROCESS, in memory only, never shared and never on disk. Under CGI (one request
# per process) it is filled once and used once: nothing changes. The derived values
# (the request's host, the environment, the alias a host matches) stay per request in
# their callers; only the read and the split of the file are held.
#
# READ-ONLY BY CONSTRUCTION: every accessor hands out a COPY (a new array or hash of
# copied strings), so a request that edits what it was given edits its own copy and the
# next request starts from the file's parse again. t/integration/837 holds that.
#
# The `my` below has no initialiser on purpose: file-scoped initialisers run after
# the main flow (see the SM944 note on resolve_site_vars).
{
    # "layer\0path" => { id, text, lines, defs, alias }
    my %SNAP;

    # How many reads-and-parses this worker has done (the tests count them).
    our $CONF_PARSES;

    # 1 when Time::HiRes::stat is available, 0 when not, undef: not asked yet.
    my $HIRES;

    # The key, and (in list context) the newer of the file's two times.
    sub _conf_stat_id {
        my ($path) = @_;
        $HIRES //= eval { require Time::HiRes; defined &Time::HiRes::stat ? 1 : 0 } || 0;
        my @st = $HIRES ? Time::HiRes::stat($path) : stat $path;
        return undef unless @st;
        my $id = join ':', $st[0], $st[1], $st[7], sprintf( '%.9f', $st[9] ), sprintf( '%.9f', $st[10] );
        return wantarray ? ( $id, $st[9] > $st[10] ? $st[9] : $st[10] ) : $id;
    }

    sub _conf_snapshot {
        my ( $path, $layer ) = @_;
        return undef unless defined $path && length $path;
        $layer //= '';
        my $k = "$layer\0$path";
        my ( $id, $newest ) = _conf_stat_id($path);
        if ( !defined $id ) { delete $SNAP{$k}; return undef }
        my $s = $SNAP{$k};
        return $s if $s && $s->{id} eq $id && !$s->{racy};
        delete $SNAP{$k};
        open( my $fh, "<$layer", $path ) or return undef;
        local $/;
        my $text = <$fh>;
        close $fh;
        $text //= '';
        $CONF_PARSES++;

        # RACILY CLEAN (as git calls it). The kernel stamps a file with a clock that
        # moves in ticks of several milliseconds, so a second write of the SAME SIZE
        # inside the tick of the first leaves the key exactly as it was, and a copy
        # taken between the two would be held for ever. A file whose newest time is
        # within the last quarter second (two seconds where there is no HiRes) is
        # therefore read again on every ask, as before the hold, until the stamp is
        # old enough that a later write must move it. A stamp in the future counts as
        # recent. t/integration/838 rewrites a file at one size in a tight loop.
        #
        # SM1633: COARSE STAMPS. Some filesystems (NFS, FAT, ext3) stamp in whole
        # seconds, and HiRes then gives a whole number. A stamp with no fraction is
        # taken as such a filesystem, and a same-size rewrite inside its second leaves
        # the key unchanged, so the copy is racy until the stamp is 2 s old (the rule
        # the no-HiRes branch always had). A true fraction of exactly zero is one in a
        # billion and only costs a re-read. The decision is _conf_racy, asserted in
        # t/integration/1620.
        my $racy = _conf_racy( $newest, $HIRES ? Time::HiRes::time() : time, $HIRES ) ? 1 : 0;
        return $SNAP{$k} = { id => $id, text => $text, racy => $racy };
    }

    # SM1633: is a copy whose newest stamp is $newest racy at time $now? A stamp in the
    # future is. Fine stamps: 0.25 s. Whole-second stamps, or no HiRes: 2 s.
    sub _conf_racy {
        my ( $newest, $now, $hires ) = @_;
        my $age = $now - $newest;
        return 1        if $age < 0;
        return $age < 2 if !$hires || $newest == int $newest;
        return $age < 0.25;
    }

    # The file's text, or undef when it cannot be read.
    sub _conf_text {
        my ( $path, $layer ) = @_;
        my $s = _conf_snapshot( $path, $layer ) or return undef;
        return $s->{text};
    }

    # The file's lines (each with its newline), as a NEW array ref, or undef.
    sub _conf_lines {
        my ( $path, $layer ) = @_;
        my $s = _conf_snapshot( $path, $layer ) or return undef;
        $s->{lines} //= [ split /^/m, $s->{text} ];
        return [ @{ $s->{lines} } ];
    }

    # The base `key: value` pairs ( ^(\w+)\h*:\h*(.+)$, the last of a key wins )
    # and the `alias.<host>.<key>: value` triples ( lower-cased host, in file order ),
    # as a NEW hash ref and a NEW array ref of new triples, then the text they came from
    # (one snapshot, so the three agree). An empty list when unreadable.
    sub _conf_parsed {
        my ( $path, $layer ) = @_;
        my $s = _conf_snapshot( $path, $layer ) or return ();
        if ( !$s->{defs} ) {
            my ( %defs, @alias );
            my $text = $s->{text};
            while ( $text =~ /^(\w+)\h*:\h*(.+)$/mg ) {
                $defs{$1} = $2;
            }
            while ( $text =~ /^alias\.(\S+)\.(\w+)\h*:\h*(.+)$/mg ) {
                push @alias, [ lc $1, $2, $3 ];
            }
            $s->{defs}  = \%defs;
            $s->{alias} = \@alias;
        }
        return ( { %{ $s->{defs} } }, [ map { [@$_] } @{ $s->{alias} } ], $s->{text} );
    }

    # The identity string of the file as it is now ( -1 when it is not there ),
    # for a caller that memoises something derived from it.
    sub _conf_sig { my $id = _conf_stat_id( $_[0] ); return defined $id ? $id : -1 }

    # SM1622: WHAT A JSON FILE DECODES TO, HELD WITH ITS TEXT. A word: the ref type of
    # the decoded value ('HASH', 'ARRAY'), 'plain' for a scalar, 'none' when the text
    # does not decode (or is null); undef when the file cannot be read, so a caller
    # keeps its own open and its own errno for that. Every anonymous request asked this
    # of groups-settings.json (the store-fault gate) and decoded the whole file with the
    # pure-Perl JSON::PP each time: 9.6 of the 10.8 ms of a pooled cache hit's `config`
    # phase. Now it is decoded once per identity of the file, under the same key and the
    # same racy rule as the text. The file's TEXT is held on the snapshot, as
    # lazysite.conf's is (the same for every visitor, never handed out); the verdict is
    # derived from it once per snapshot. (SM1622 kept no decoded structure; SM1633 below
    # does, and hands out only copies.)
    #
    # SM1633: A SIGNED-IN REQUEST ASKED THE SAME FILE FOR ITS CONTENT, AND DECODED IT
    # AGAIN EACH TIME (51 decodes of a 20-group store in one request: the manager
    # capabilities are asked one by one, and each ask decoded the store again, and
    # again inside the group walk). The decode is now made once per snapshot and
    # shared by both questions: the verdict above, and _conf_json_hash below. The
    # decoded value IS now held on the snapshot, as the text is: the group store is
    # the site's own file, the same for every visitor, and it is NEVER handed out;
    # _conf_json_hash gives each caller a new copy, so a request that edits what it
    # was given edits its own (t/integration/1620).
    our $JSON_DECODES;    # how many decodes this worker has done (the tests count them)

    # Decode the snapshot's text once; sets {jval} and {jkind}.
    sub _conf_json_decode {
        my ($s) = @_;
        return if defined $s->{jkind};
        $JSON_DECODES++;
        my $v = eval { JSON::PP::decode_json( $s->{text} ) };
        $s->{jval}  = $v;
        $s->{jkind} = defined $v ? ( ref $v || 'plain' ) : 'none';
        return;
    }

    sub _conf_json_kind {
        my ( $path, $layer ) = @_;
        my $s = _conf_snapshot( $path, $layer ) or return undef;
        _conf_json_decode($s);
        return $s->{jkind};
    }

    # A deep copy of a decoded JSON value: hashes and arrays are new all the way down;
    # a scalar is copied; a blessed value (JSON::PP's true and false, which are
    # shared objects whatever is done here) is passed as it is.
    sub _conf_json_copy {
        my ($v) = @_;
        my $r = ref $v;
        return { map { $_ => _conf_json_copy( $v->{$_} ) } keys %$v } if $r eq 'HASH';
        return [ map { _conf_json_copy($_) } @$v ]                    if $r eq 'ARRAY';
        return $v;
    }

    # SM1633: what a JSON file decodes to, when it is an object, as a NEW hash ref on
    # every call (the held value is never handed out). undef when the file cannot be
    # read (absent, or open refused): the caller keeps its own open and its own errno
    # for that (SM770, the open decides). '' (defined, false) when the text is there
    # but does not decode to an object (undecodable, null, a list, a scalar): each
    # caller keeps its own fault behaviour for that.
    sub _conf_json_hash {
        my ( $path, $layer ) = @_;
        my $s = _conf_snapshot( $path, $layer ) or return undef;
        _conf_json_decode($s);
        return '' unless ref $s->{jval} eq 'HASH';
        return _conf_json_copy( $s->{jval} );
    }

    # SM1633: the parsed `group: member, member` file (auth/groups), held per identity
    # of the file under the same key and racy rule, and handed out as a NEW hash ref of
    # NEW arrays on every call. undef when the file cannot be read. The same for every
    # visitor; nothing visitor-specific is held. Counted for the tests.
    our $GROUP_PARSES;

    sub _conf_group_map {
        my ( $path, $layer ) = @_;
        my $s = _conf_snapshot( $path, $layer ) or return undef;
        if ( !$s->{gmap} ) {
            $GROUP_PARSES++;
            my %g;
            for my $line ( split /^/m, $s->{text} ) {
                chomp $line;
                $line =~ s/^\s+|\s+$//g;
                next if $line =~ /^#/ || !length $line;
                my ( $grp, $mem ) = split /:\s*/, $line, 2;
                next unless defined $mem;
                $g{$grp} = [ map { s/^\s+|\s+$//gr } split /,/, $mem ];
            }
            $s->{gmap} = \%g;
        }
        return { map { $_ => [ @{ $s->{gmap}{$_} } ] } keys %{ $s->{gmap} } };
    }

    # Tests only: forget what is held, as a fresh worker.
    sub _conf_forget { %SNAP = (); return }
}

# SM917: the processor's own copy of Lazysite::Util::cannot_read.
#
# WHY A COPY. ADR 0001: the render path loads no modules, so every decision the
# processor shares with the rest of the engine it carries itself, and a lint holds
# the two in step (t/lint/160). Calling Util here would put a module load on the
# hot path for one four-line sub, which is the trade ADR 0001 already ruled on.
#
# THE CONTRACT, identical to Util's so a reader can move between them: returns
# undef always, so it can be the whole failure branch of an open. Absent is NOT a
# fault and is silent - ENOENT returns before anything is logged, because a file
# a site has never had is a real answer and warning about it teaches an operator
# to ignore warnings. Anything else is logged with the path, the errno and the
# unix user, which are the three facts a sysop needs and which SM766's version of
# this bug threw away.
#
# $! IS READ BEFORE getpwuid, which is free to reset it - SM768 logged a blank
# error field for exactly that reason, and it is the one field the rule exists to
# carry.
sub _cannot_read {
    my ( $what, $path ) = @_;
    return undef if $!{ENOENT};
    my $err = "$!";
    my ($who) = getpwuid($>);
    log_event( 'WARN', 'store', "cannot read $what - it exists and this process cannot open it",
        file => $path, error => $err, unix_user => ( $who // $> ) );
    return undef;
}

sub log_event {
    my ( $level, $context, $message, %extra ) = @_;
    my $min_level = $ENV{LAZYSITE_LOG_LEVEL} // 'INFO';
    my %rank      = ( DEBUG => 0, INFO => 1, WARN => 2, ERROR => 3 );
    return if ( $rank{$level} // 1 ) < ( $rank{$min_level} // 1 );
    use POSIX qw(strftime);
    my $ts     = strftime( '%Y-%m-%d %H:%M:%S', localtime );
    my $format = $ENV{LAZYSITE_LOG_FORMAT} // 'text';
    if ( $format eq 'json' ) {
        my $pairs = join ',',
            map { '"' . _json_str($_) . '":"' . _json_str( $extra{$_} ) . '"' }
            keys %extra;
        my $json = '{"ts":"' . $ts . '"'
            . ',"level":"' . _json_str($level) . '"'
            . ',"component":"' . _json_str($LOG_COMPONENT) . '"'
            . ',"context":"' . _json_str($context) . '"'
            . ',"message":"' . _json_str($message) . '"'
            . ( $pairs ? ",$pairs" : '' )
            . '}';
        print STDERR "$json\n";
    }
    else {
        my $extras = join ' ',
            map { "$_=" . $extra{$_} } keys %extra;
        my $line = "[$ts] [$level] [$LOG_COMPONENT] [$context] $message";
        $line .= " $extras" if $extras;
        print STDERR "$line\n";
    }
}

sub _json_str {
    my ($s) = @_;
    $s //= '';
    $s =~ s/\\/\\\\/g;
    $s =~ s/"/\\"/g;
    $s =~ s/\n/\\n/g;
    $s =~ s/\r/\\r/g;
    $s =~ s/\t/\\t/g;
    return $s;
}
