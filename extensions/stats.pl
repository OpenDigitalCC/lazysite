#!/usr/bin/perl
# stats.pl - SM083: on-site visitor statistics. SM140: the FIRST-PARTY access
# log (lazysite/logs/access-*.jsonl, written by the processor itself,
# anonymised at write) is the default source - zero web-server setup. The
# web-server access log (combined/common format) survives as the fallback
# when no first-party data exists, and its error log as the tier-2
# diagnostics surface.
#
# Read-only and out of band: it parses logs and returns aggregated stats; it
# never writes content. This complements the audit trail, which records
# material actions (auth, edits, deletes) - NOT browsing. Browsing analytics
# live here.
#
# Because lazysite uses no cookies or JS for analytics, every classification is a
# LOG-ONLY heuristic (UA + path + status), attributed at request granularity -
# it is an honest estimate, not authenticated identity.
#
# Invoked by the manager extension API: `--describe` returns the contract;
# `--scan --docroot DIR` parses the log and prints the stats JSON;
# `--resolve-log --docroot DIR` prints the resolved log path to the CLI for an
# operator debugging log auto-detection - the path is never sent to any page,
# and there is no raw-log download (removed 0.5.29).
use strict;
use warnings;
use JSON::PP    qw(encode_json);
use POSIX       ();
use Time::HiRes (); # SM1643: the lock wait and the test seam pause in fractions of a second
use Time::Local ();    # Q14g (SM974): a server-log stamp read with its own offset

# SM907 AT6: A LOG THAT WILL NOT OPEN IS NOT A LOG WITH NOTHING IN IT.
#
# lazysite/logs became a store when the audit trail moved into it (SM907 AT2),
# and the visitor log in the same directory has the same property: the read-opens
# here answered empty or skipped silently on a failure, so an unreadable visitor
# log reported a site nobody had visited. A sysop reading "0 human visits" had no
# way to tell that from the truth.
#
# This extension deliberately loads no Lazysite modules - it runs as a subprocess -
# so it carries the reporter rather than importing cannot_read. The same shape:
# the file, the error and the unix user. ABSENCE SAYS NOTHING, because a site with
# no visitors yet has no log.
our @LOGS_UNREADABLE;

sub _unique {
    my %seen;
    return grep { !$seen{$_}++ } @_;
}

sub _cannot_read {
    my ( $what, $path ) = @_;
    return if $!{ENOENT};
    push @LOGS_UNREADABLE, $what;
    my $who = ( getpwuid($>) )[0] // $>;
    warn "stats: cannot read $what - it exists and this process cannot open it"
        . " (file=$path error=$! unix_user=$who)\n";
    return;
}

BEGIN {
    # Locate the Lazysite module tree relative to this script (run-in-place,
    # tar and Hestia installs), falling back to the system @INC (package
    # installs). Nothing is loaded here: the loads are lazy, so --describe
    # answers even where the tree is not found.
    require Cwd;
    require File::Basename;
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
}

# P15: --host NAME (repeatable; "(default)" is the primary) and --by-host are
# taken out of the arguments first, so the option table below keeps its shape.
my ( %HOSTS_ARG, $BY_HOST_ARG, $BY_ACCOUNT_ARG );
{
    my @rest;
    while (@ARGV) {
        my $a = shift @ARGV;
        if    ( $a eq '--host' )       { $HOSTS_ARG{ shift(@ARGV) // '' } = 1 }
        elsif ( $a eq '--by-host' )    { $BY_HOST_ARG = 1 }
        elsif ( $a eq '--by-account' ) { $BY_ACCOUNT_ARG = 1 }                    # SM1219
        else                           { push @rest, $a }
    }
    @ARGV = @rest;
}

my %arg;
while (@ARGV) {
    my $a = shift @ARGV;
    if    ( $a eq '--describe' )    { $arg{describe}    = 1 }
    elsif ( $a eq '--scan' )        { $arg{scan}        = 1 }
    elsif ( $a eq '--export' )      { $arg{export}      = 1 }
    elsif ( $a eq '--window' )      { $arg{window}      = shift @ARGV }
    elsif ( $a eq '--day' )         { $arg{day}         = shift @ARGV }    # SM213
    elsif ( $a eq '--month' )       { $arg{month}       = shift @ARGV }    # SM213
    elsif ( $a eq '--index' )       { $arg{index}       = 1 }              # SM213
    elsif ( $a eq '--trails' )      { $arg{trails}      = shift @ARGV }    # SM394
    elsif ( $a eq '--recount' )     { $arg{recount}     = 1 }              # SM339
    elsif ( $a eq '--apply' )       { $arg{apply}       = 1 }              # SM339
    elsif ( $a eq '--no-budget' )   { $arg{no_budget}   = 1 }              # SM1618
    elsif ( $a eq '--resolve-log' ) { $arg{resolve_log} = 1 }
    elsif ( $a eq '--action' )      { $arg{action}      = shift @ARGV }    # SM399
    elsif ( $a eq '--choice' )      { $arg{choice}      = shift @ARGV }    # SM399
    elsif ( $a eq '--docroot' )     { $arg{docroot}     = shift @ARGV }
    elsif ( $a eq '--classify' )    { $arg{classify}    = 1 }              # SM392
    elsif ( $a eq '--ua' )          { $arg{ua}          = shift @ARGV }    # SM392
    elsif ( $a eq '--path' )        { $arg{path}        = shift @ARGV }    # SM392
    elsif ( $a eq '--status' )      { $arg{status}      = shift @ARGV }    # SM392
}
$arg{hosts}      = \%HOSTS_ARG if %HOSTS_ARG;
$arg{by_host}    = 1           if $BY_HOST_ARG;
$arg{by_account} = 1           if $BY_ACCOUNT_ARG;
my $DOCROOT = $arg{docroot} || $ENV{DOCUMENT_ROOT} || $ENV{REDIRECT_DOCUMENT_ROOT} || '.';

# --- classification patterns (log-only heuristics) -----------------------
# Declared before the dispatch below so they are assigned before scan_stats()
# (and classify()) ever run. Probe/scanner noise: paths that only come from
# automated abuse - and a lazysite site serves no PHP, so any *.php is a probe.
my $NOISE_RE = qr{
    (?: ^|/ )
    (?: wp-login\.php | wp-admin | wp-includes | wp-content | xmlrpc\.php
      | phpmyadmin | \bpma\b | \.env | \.git | \.aws | \.ssh
      | vendor/ | boaform | eval-stdin | HNAP1 | setup\.cgi
      | owa/ | autodiscover | actuator | console/
      # SM1444 (ruling 245): paths no lazysite site serves, fished for credentials.
      # Dot-directories of developer and cloud tools, each holding tokens or keys:
      # .docker (registry auth), .claude and .cursor (AI tool settings and API
      # keys), .kube (cluster credentials), .azure (cloud CLI sign-ins), .vscode
      # and .idea (editor files holding sftp and database passwords), .terraform
      # (state and provider credentials), .gnupg (private keys). The slash keeps a
      # page like /docker-notes out. Then appsettings.json (and appsettings.ENV.json)
      # of .NET apps and AWS Amplify's aws-exports.js.
      # /app.js and /app.config.js are NOT here: a real site can serve them.
      # Keep this block identical in lib/Lazysite/BadUrl.pm and extensions/stats.pl
      # (t/tools/640 checks).
      | \.(?:docker|claude|cursor|kube|azure|vscode|idea|terraform|gnupg)/
      | appsettings(?:\.[\w-]+)?\.json | aws-exports\.js
    # SM941 R11: SOCKET AND LIVE-RELOAD ENDPOINTS. lazysite serves no websocket, so
    # a request to one is not a page view whatever its user-agent says.
    #
    # Found on a live site: `/websocket`, 5,418 requests in 30 days, every one a
    # 404, all of them counted as human. The release manager identified the cause -
    # the domain REPLACED a site that used websockets, so a browser somewhere is
    # still reconnecting - and ruled it counted outside the group. It is not this
    # engine's defect and it is not a visit either: 5,418 retries to a path that
    # has never resolved here.
    #
    # A path rule rather than a behavioural one, deliberately. "Has never resolved"
    # needs history this classifier does not have, and these endpoints are never
    # lazysite pages, so naming them is both sufficient and honest.
      | websocket | socket\.io | sockjs-node | \bws\b )
}xi;

# SM330: the canonical class list, in one place.
#
# It was written out by hand in five places and `scanner` was missing from the
# one that mattered most - the index. Every view that reports a breakdown now
# derives it from here, so a class added later cannot be silently omitted from
# some of them.
# SM941 R8/R9/R12 (2026-10-02): `human` IS GONE, AND IT WAS NEVER A MEASUREMENT.
#
# classify() ended `return 'human'` - the fall-through, reached when no automation
# rule matched. It asserted nothing about a person, and `_is_browser` was computed
# and never consulted on that path, so a request with NO user-agent at all landed
# there. Measured on one day of a live log: 4,227 empty-UA requests were counted as
# human, and 43% of the class was empty-UA or self-declared automation - including
# `lzs-fetch`, which is OUR OWN page fetcher.
#
# The release manager's framing, and the reason this is a rename rather than a
# tightening: "we can't know it is human, but we can know when it isn't, so
# whatever is human exists in this group." So the group is an UPPER BOUND on human
# traffic and is named for what the engine actually did - failed to attribute it.
# `notes` says so in those terms, where a site owner reads it.
#
# `no_agent` is its own class because an absent user-agent is a FACT worth
# reporting rather than a residual: the 4,227 become visible and separable instead
# of silently inflating the headline, and the buckets still sum.
our @CLASSES = qw(unattributed no_agent ai bot noise scanner);

# SM338: the COUNTING BASIS. A day's numbers are only comparable with another
# day's if both were counted the same way, and this release changes the way:
# until 0.10.12 a request for an image counted as a page view (SM329).
#
# A closed day file is written once and never rewritten, so every day already
# rolled up keeps its old numbers for ever. The series therefore carries a step
# at whatever date each instance upgrades - a metric change wearing the clothes
# of a traffic change, and per-site, so no changelog date identifies it.
#
# This exists because that confusion has already happened once on a live
# instance and could not be settled: an operator asked why traffic dropped on 27
# July, and the answer needed data from before `data_from` that no longer
# existed. The cost of recording the basis is one small integer per day. The
# cost of not recording it is a question nobody can answer, arriving weeks later
# when the person who changed the counting has moved on.
#
#   1 - assets counted as page views (up to and including 0.10.11)
#   2 - assets counted separately, as asset_hits (SM329, from 0.10.12)
#   3 - visits keyed per SOURCE (token+user-agent), not per token (SM417):
#       two actors behind one NAT are two visits, and on a multi-agent host
#       each agent's walk is its own trail. Visit counts RISE on shared-address
#       traffic under basis 3 - that is the fix, not drift. unique_visitors is
#       untouched: counting stays on the token (SM392's rule - one person with
#       two browsers must not become two visitors).
#   4 - `human` becomes `unattributed`, and THREE THINGS LEAVE THE VISIT COUNT
#       (SM941, from 0.15.2): requests with no user-agent (their own class,
#       `no_agent`), responses >= 400 (their own counter, `error_hits`), and
#       socket/live-reload endpoints (`noise`). On the measured instance that
#       is 8,023 404s and 4,227 empty-UA requests out of 15,979 reported
#       "human visits", so COUNTS DROP SHARPLY - that is the correction, not
#       drift, and this is the integer that lets an operator tell the two
#       apart. `unattributed` is an upper bound on people; it was never a
#       measurement of them.
#   5 - a PACED run is a bot (SM956, the owner's rule, from 0.15.3): more than
#       five page views from one source, each under ten seconds after the
#       last, move that source from `unattributed` to `bot`, counted in
#       `bot_paced` so the move can be inspected. `unattributed` steps DOWN.
#
# A day-bucket carrying no basis at all predates the field, which is basis 1.
our $COUNTING_BASIS = 5;

# SM342: WHAT THE OPERATION ACTUALLY DID, counted rather than timed.
#
# Every performance figure this project holds is a duration measured on a
# development host with a fast uncontended disk; real sites are on shared
# hosting where I/O costs many times more. Measured: the same export cost
# ~630 ms here and ~3.0 s of engine time on the instrument, and the gap is
# mostly storage. So a change that adds file reads or writes - a normal thing
# for this engine to do - is nearly free here and expensive in the field, and a
# gate on elapsed time cannot see it coming.
#
# Work is HOST-INDEPENDENT. "It re-read every retained log on every call" was
# true on any disk, and is exactly what SM340 turned out to be: a counter would
# have read the same on this machine as on the instrument, and would have moved
# the moment the defect appeared.
#
# Declared with the other package state so it is assigned before the dispatch
# reaches anything that increments it - the trap t/lint/39 exists for.
#
# SM1643: four more, for the same reason. `set_files_read` and `set_files_written` count the
# per-day visitor-set files of the cache (see _load_sets); `cache_saves` counts the
# rewrites of the cache's core file; `summary_lines_decoded` counts the raw log
# lines a by_account or by_host summary decoded. What a call costs outside its read is then
# a count a test can pin, and it must stay bounded by what the call read.
our %WORK = (
    log_files_read        => 0,
    log_bytes_read        => 0,
    day_files_written     => 0,
    set_files_read        => 0,
    set_files_written     => 0,
    cache_saves           => 0,
    summary_lines_decoded => 0,
);

# SM1618: THE INGEST WORKS IN BOUNDED STEPS. A first or large read used to read
# every new line in one pass and write the byte offsets once, at the end, so a
# read cut off by the front end's limit saved nothing and the next call met the
# same work. Now each call has a budget (stats.conf `ingest_seconds`, default
# 10, 0 for none; `ingest_max_lines`, default none, so a test can be exact).
# When it is spent the lines read so far are tallied, the offsets saved with the
# cache, and the reply says the read is partial and what remains. %INGEST is the
# last ingest's account of itself; $NO_BUDGET is set by the repair, which must
# finish in one pass.
our ( %INGEST, $NO_BUDGET );

# SM1643: set whenever a call changes anything the cache's core file holds (a line
# taken, a session closed, a day marked final, a form offset moved, trails
# flushed, a day pruned), so a call that changed nothing writes nothing - see
# _finish_ingest. $SETS_SEQ numbers the set files one process writes.
our ( $CORE_DIRTY, $SETS_SEQ ) = ( 0, 0 );

# SM1643: THE CACHE LOCK, THE BUSY ANSWER, THE TEST SEAM. Declared here with the other
# package state, before the dispatch reaches anything that reads them (t/lint/39).
#   %LOCK       the one lock file's handle and how deep this process holds it (a recount
#               takes it and then calls export_stats, which takes it again: the same hold)
#   $BUSY       true for a call that could not get the exclusive lock in time: it ingests
#               nothing, writes nothing, and says another read is in progress
#   $TEST_PAUSE read ONCE from LAZYSITE_STATS_TEST_PAUSE, which only the tests set; see
#               _test_pause. A run without it behaves identically.
our %LOCK = ( depth => 0 );
our $BUSY = 0;

# True once a cache written by the released code (sets inline) was adopted: the set and
# trail files beside it are then leftovers of a split core, removed by the next save.
our $LEFTOVERS  = 0;
our $TEST_PAUSE = $ENV{LAZYSITE_STATS_TEST_PAUSE};

# The first line of a visitor-set file names its format and version; a reader that finds
# any other first line has not got a set file it knows (a failed load, never an empty set).
our $SETS_HEADER = "lzsets\t1";

# SM336: A SESSION HAS A BOUNDARY.
#
# Visitor tokens are day-scoped, not session-scoped, so without one every
# depth, trail and dwell figure is wrong in the same direction: too deep, too
# long, too connected. The brief that raised this found a token showing /login
# followed by /contact 47,458 seconds apart - thirteen hours, counted as a
# two-page journey when it is two visits on the same network a day apart.
#
# Thirty minutes of inactivity is the conventional rule and is enough. It costs
# one timestamp comparison per event.
our $SESSION_GAP = 30 * 60;

# The depth histogram's buckets. A single number saying "60% bounced" tells a
# site owner nothing they can act on; a distribution that says most single-page
# visits land on ONE page tells them what to fix.
sub _depth_bucket {
    my ($n) = @_;
    return '1'   if $n <= 1;
    return '2'   if $n == 2;
    return '3'   if $n == 3;
    return '4-6' if $n <= 6;
    return '7+';
}

# Dwell, from timestamps that already exist. The LAST page of a session has no
# successor and therefore no dwell - that is correct, not missing, and the
# output says so rather than guessing at it.
sub _dwell_bucket {
    my ($s) = @_;
    return 'under_10s' if $s < 10;
    return '10_30s'    if $s < 30;
    return '30_120s'   if $s < 120;
    return 'over_120s';
}

# The bases that contributed to a bucket, oldest form first. An empty or absent
# set means the bucket was built before this was recorded, which is basis 1 -
# never "unknown", because a bucket that exists was definitely counted somehow
# and treating it as unknown would lose the one fact this is here to keep.
sub _basis_of {
    my ($bucket) = @_;
    my @b = sort { $a <=> $b } keys %{ $bucket->{basis} || {} };
    return @b ? @b : (1);
}

# SM329: an image is not a page.
#
# `top_pages` and `pageviews` counted every 2xx request, so two images were the
# second and third most popular "pages" on edge at 124 hits each, and 524 of
# 5,000 sampled events were assets. That is not a cosmetic miscount:
#
#   - top_pages keeps a FIXED number of entries, so every asset in it is a real
#     page the owner cannot see. An article with four images generates four asset
#     hits per human page view, so assets crowd out content by construction.
#   - every derived metric inherits it. Measured against this data, "visitors who
#     saw more than one page" fell from 41% to 5% once an image stopped being a
#     page and a session had a boundary.
#
# RECORDING IS SEPARATED FROM COUNTING. An asset request stays in the event
# stream, where it still feeds classification and the browser-versus-bot
# heuristic; it is excluded from the page-facing aggregates and counted on its
# own, so the exclusion is auditable rather than invisible.
# SM336 item 7: how many DIFFERENT visits must use a term before it is written
# down. Below this only a hash of the term is counted, so a one-off never
# reaches disk in a readable form - see _apply_event.
# A checkbox reaches the extension config as a string. Treated as OFF unless it
# says something affirmative, because this particular setting failing open would
# start recording visitors' own words on a site that never asked for it.
sub _flag_on {
    my ($v) = @_;
    return 0 unless defined $v && length $v;
    return ( lc $v ) =~ /^(?:1|on|yes|true|enabled)$/ ? 1 : 0;
}

our $SEARCH_TERM_FLOOR = 3;
our $SEARCH_TERM_TOPN  = 20;

# Paths that are never a PAGE view: the engine's own surfaces. Written twice
# before SM516 PL-12, and a pattern that drifts between two copies silently
# counts two different things as a page. Declared HERE, above the dispatch,
# for the reason the classification patterns are (lint/39).
# PLO-3: _site_domain reads lazysite.conf, and four readers asked it per run.
# $DOCROOT is fixed for the life of the process and the file is not rewritten
# under us, so the answer is the same every time. Declared here, above the
# dispatch, for the reason everything else here is (lint/39).
my $SITE_DOMAIN_MEMO;

my $NOT_A_PAGE_RE = qr{^/(?:cgi-bin|lazysite-assets|dav|manager|login|logout)\b};

my $ASSET_RE = qr{
    \.(?: jpe?g | png | gif | webp | avif | svg | ico | bmp     # images
        | css | js | mjs | map                                  # styles, scripts
        | woff2? | ttf | otf | eot                              # fonts
    )\z
}xi;

sub _is_asset {
    my ($path) = @_;
    return 0 unless defined $path && length $path;
    $path =~ s/\?.*\z//;                 # a cache-buster does not change what it is
    return $path =~ $ASSET_RE ? 1 : 0;
}

# Known crawlers + generic automation clients (not AI assistants - those first).
# `headless` catches Chrome's --headless=new (UA token HeadlessChrome); the named
# headless-driver tokens catch tools that do NOT carry it.
my $BOT_RE = qr{
    bot | crawl | spider | slurp | bingpreview | facebookexternalhit
  | headless | uptime | monitor | pingdom | curl | wget | python-requests
  | go-http | libwww | httpclient | scrapy | java/ | okhttp | axios
  | phantomjs | selenium | puppeteer | playwright | cypress | lighthouse | node-fetch
  | nuclei | nikto | masscan | zgrab | censys | nmap
    # SM941 R10: MATCH SELF-DECLARATION, NOT A VENDOR LIST. Each of these was
    # measured in the residual class on one live day, saying what it is in its own
    # name: WP-Safe-Scanner (154 requests), SeltzSitemapFetcher (86),
    # GeedoShopProductFinder (325) and WordPress/6.4.3 (341) - a WordPress client
    # on a site with no WordPress. A list of those four names would have needed
    # extending the next time, which is how the gap formed; a token catches the
    # next tool of the same shape before anyone notices it.
    #
    # `scan` is NOT used on its own: masscan and zgrab above are already named, and
    # a bare `scan` would also match a browser mentioning a scanner extension.
  | scanner | fetcher | finder | WordPress/
}xi;

# Self-identifying lazysite tooling: an operator's / partner's own agent doing
# screenshots, QA sweeps or previews - NOT a visitor. The documented opt-out
# convention: set the browser/fetch UA to include `lazysite-agent/<partner-id>`
# (or the legacy `claude-code-agent`) and this traffic is kept out of `human`.
# SM941 R10: `lzs-fetch` is OURS and was being counted as a visitor - 123 requests
# on the measured day. The pattern caught `lazysite-agent/` and missed the project's
# own read-only page fetcher, which is a defect rather than a judgement call: our
# tooling has no business in a site owner's visitor numbers.
my $AGENT_RE = qr{ lazysite-agent | claude-code-agent | lzs-fetch }xi;

# Infrastructure / crawler fetches that are not a person browsing pages. Counting
# these as `human` inflates the audience (favicon rides along with every real
# visit; robots/sitemap/feed are readers and crawlers). Classified as noise.
my $INFRA_RE = qr{
    ^/(?: favicon\.ico | robots\.txt | sitemap(?:_index)?\.xml | llms\.txt
        | \.well-known/ | feed(?:\.xml|/|$) | rss(?:\.xml|/|$) | atom\.xml )
}xi;

# SM192: SPA / build-tool manifest probes. A lazysite site serves no SPA build, so
# a request for a framework build-manifest is a scanner probe - but only when it
# 404s (a site that genuinely serves a PWA /manifest.json at 200 is legitimate, so
# classify() applies this gated on the response status, unlike the always-noise
# INFRA_RE). These names inflated the `human` count in the field.
my $SPA_MANIFEST_RE = qr{
    (?: ^|/ )
    (?: asset-manifest\.json | build-manifest\.json | manifest\.json | config\.json )
    (?: $|\? )
  | /_next/ | /\.vite/
}xi;

# SM192: credential / secret fishing. These never exist on a lazysite site, so a
# request is a probe REGARDLESS of the client's user-agent - path noise must win
# over the AI-UA classification (a scanner spoofing an assistant UA to fish for
# /secrets.json is noise, not an AI reader; it inflated the `ai` count in the
# field). Not status-gated: there is no legitimate 200 for these.
my $SECRET_RE = qr{
    (?: ^|/ )
    (?: secrets?\.json | credentials?\.json | secrets?\.ya?ml
      | \.npmrc | \.dockercfg | \.pem | id_rsa )
    (?: $|[?/] )
}xi;

# SM192: referrer-spam hosts - a faked Referer header pointed at a site so the
# spammer's host shows up in the site's public stats/logs (SEO spam). Dropped from
# the external-referrers report. Small, well-known built-in denylist (the twin of
# the noise_paths escape hatch, kept minimal). Matches a host that equals or ends
# with one of these domains.
my @REF_SPAM = qw(
    binance.com buttons-for-website.com semalt.com darodar.com
    ilovevitaly.com econom.co success-seo.com 4webmasters.org
    free-social-buttons.com social-buttons.com trafficmonetizer.org
);
my $REF_SPAM_RE = do {
    my $alt = join '|', map { ( my $d = $_ ) =~ s/\./\\./g; $d } @REF_SPAM;
    qr{ (?: ^|\. ) (?: $alt ) $ }xi;
};
sub _ref_is_spam { my ($host) = @_; return ( defined $host && $host =~ $REF_SPAM_RE ) ? 1 : 0; }

# SM213: a probe/secret-fishing path (UA-independent) - a request for something
# that never exists on a lazysite site. Used to flag a visitor token as a scanner
# for the window (visitor-level classification). Deliberately excludes INFRA_RE
# (favicon/robots/feeds), which legitimate clients also fetch.
sub _is_probe {
    my ( $path, $status ) = @_;
    return 1 if $path                                      =~ $NOISE_RE;
    return 1 if $path                                      =~ m{\.php(?:[?/]|$)}i;
    return 1 if $path                                      =~ $SECRET_RE;
    return 1 if defined $status && $status == 404 && $path =~ $SPA_MANIFEST_RE;
    return 0;
}

# SM332: the behavioural sweep thresholds. Settings rather than constants,
# because the false-positive case is a real person - somebody working through a
# set of stale bookmarks, or a broken navigation menu - and how many 404s that
# produces depends on the site. `noise_paths` is the precedent for a sysop
# escape hatch on this classification.
#
# Five distinct missing paths inside five minutes. Distinct is what separates a
# sweep from a stuck client, and five is high enough that a reader who mistypes
# a URL twice is untouched. The window is short because a day's browsing is not
# a sweep however many dead links it accumulates.
# SM392: THE PROMOTION KEY IS NOT THE COUNTING TOKEN.
#
# _visitor_key is hmac(ymd|ip) - date and address, no actor. So the unit being
# promoted to `scanner` was AN ADDRESS, and one sweep took everybody behind it
# for the day.
#
# Measured from the field: eleven AI user-agents on real 200 pages, GOOGLEBOT
# INCLUDED AS A CONTROL, all classified scanner - because the token had been
# promoted earlier and the user-agent was no longer consulted at all. A search
# crawler on an existing page reading as a scanner is the control failing.
#
# WHERE IT LANDS HARDEST is the traffic an operator most wants separated: AI
# assistants fetch from provider-operated address pools shared by every user of
# that assistant, so one sweep from that pool hides every AI agent behind it.
# Corporate NAT and carrier CGNAT are the same shape for human traffic.
#
# TWO THINGS DELIBERATELY NOT CHANGED, because the obvious fixes are worse:
#
#   The promotion is not weakened. SM213's visitor-level marking and SM332's
#   reach-back are both correct - the reach-back is what pulls a sweep's
#   homepage hits out of the journey metric.
#
#   The user-agent does NOT go into the COUNTING token. One person with two
#   browsers would become two visitors, which breaks the number the whole
#   feature exists to produce.
#
# So the two identities separate: counting stays on the token, and the sweep
# accumulator and promotion key on token+user-agent. A scanner and a browser
# behind one NAT then promote independently. No engine change and no new
# retained data - the extension already holds both fields, and the token is already
# anonymised at write.
sub _promo_key {
    my ( $tok, $ua ) = @_;
    return '' unless defined $tok && length $tok;
    $ua = ''  unless defined $ua;
    require Digest::SHA;    # loaded on demand, as _visitor_token does
    return substr( Digest::SHA::sha256_hex("$tok|$ua"), 0, 16 );
}

# SM956: the owner's rule (2026-10-06) - "a visit with more than five pages at
# under ten-second gaps is not a person". Read as a RUN: a sixth page view
# inside ten seconds of the fifth, each of those inside ten of the one before,
# promotes the source to `bot`. One or two views have no run to judge and
# never promote; a gap of ten seconds or more starts the count again.
our $PACE_PAGES = 5;     # MORE than this many, in one run
our $PACE_GAP   = 10;    # seconds; each gap strictly under it

sub _sweep_thresholds {
    my ($cfg) = @_;
    my $n     = ( $cfg->{scanner_404_paths}   || 5 ) + 0;
    my $w     = ( $cfg->{scanner_404_minutes} || 5 ) + 0;
    $n = 5 if $n < 2;    # a threshold of 1 is "any 404 is a scan"
    $w = 5 if $w < 1;
    return ( $n, $w * 60 );
}

# AI assistants / model fetchers + the lazysite automation surface.
my $AI_RE = qr{
    GPTBot | ChatGPT | OAI-SearchBot | ClaudeBot | Claude-User | anthropic
  | PerplexityBot | Google-Extended | CCBot | Bytespider | Amazonbot
  | cohere-ai | Diffbot | Applebot-Extended | YouBot | meta-externalagent
}xi;

# NOTE ON PLACEMENT: this block sits AFTER every pattern it reads. The first
# version was above them and failed to compile - a sub referring to a `my`
# declared later in the file is a compile-time error under strict, and this
# file already carries three comments warning about exactly that trap for its
# regexes and its month map. It caught this too.
# ---------------------------------------------------------------------------
# SM391: THE CLASSIFIERS ARE DATA, LOADABLE WITHOUT EDITING THIS FILE.
#
# Every pattern above is a signature list, and signature lists date. SM332 is
# the proof: `/wp-login.php` was caught by the `.php` rule and its modern
# replacement `/wp-json/batch/v1` was caught by nothing, so a WordPress
# enumeration ran as `human`. That gap existed because updating a signature
# meant editing, testing and RELEASING the engine.
#
# So the built-ins below are defaults, and a site may override or extend them
# from lazysite/stats/classifiers.json without this file changing.
#
# THREE PROPERTIES THIS HAS TO KEEP, all of them failure directions rather than
# features:
#
#   A BROKEN FILE MUST NOT DISARM THE CLASSIFIER. An unreadable or malformed
#   ruleset falls back to the built-ins entirely. The alternative - classifying
#   nothing, or classifying everything as human - is a silent, total failure of
#   the thing a sysop reads numbers from.
#
#   A BAD PATTERN MUST NOT TAKE THE REST WITH IT. Each is compiled on its own;
#   one that will not compile is skipped and reported, and the others still
#   apply. A single typo should cost one rule, not the file.
#
#   THE RULESET MUST BE ATTRIBUTABLE. Its version is stamped into the export
#   beside counting_basis (SM338), because "the numbers changed" and "the rules
#   changed" are different answers and a reader cannot tell them apart without
#   this.
our $CLASSIFIER_VERSION = 'built-in';

# The shipped defaults, kept so an override can EXTEND rather than replace and
# so a reload starts from a known state rather than from whatever the last one
# left behind.
our %BUILT_IN = (
    noise        => $NOISE_RE,
    infra        => $INFRA_RE,
    secret       => $SECRET_RE,
    spa_manifest => $SPA_MANIFEST_RE,
    asset        => $ASSET_RE,
    bot          => $BOT_RE,
    agent        => $AGENT_RE,
    ai           => $AI_RE,
);

# SM850: the engine's tree - inside the docroot, or beside it on a site that
# moved it out (SM293). Asked of the resolver, never built by hand: a path built
# here kept working until the day a site migrated, then read and wrote a
# directory that was no longer there.
sub _lz {
    my ($docroot) = @_;
    require Lazysite::Paths;
    return Lazysite::Paths::lazysite_dir($docroot);
}

sub _classifier_file { return _lz($DOCROOT) . "/stats/classifiers.json" }

# name => [ built-in default, what it matches ]. The compiled forms live in
# %RULES and are what classify() consults, so an override and a built-in are
# indistinguishable at the point of use.
# THE OVERRIDES ARE ASSIGNED BACK INTO THE PATTERNS THEMSELVES, so every call
# site is untouched and stays readable as the thing it tests.
#
# The first design routed every match through a _rule('name') lookup, and it
# broke a testing surface: t/unit/extensions/05 extracts `my $ASSET_RE = ...`
# together with `sub _is_asset` and evaluates the pair in its own package, so a
# pure path test can run without the extension. A lookup helper does not exist in
# that package, and the extracted sub died.
#
# Assigning into the lexicals keeps the patterns the single subject of every
# call site, keeps extraction working, and means an override is applied in
# exactly one place instead of eight.

sub _compile_rules {
    my %built_in = %BUILT_IN;

    # Where each rule's compiled pattern lives. Assigning through these keeps
    # every call site reading as the pattern it tests.
    my %target = (
        noise        => \$NOISE_RE,
        infra        => \$INFRA_RE,
        secret       => \$SECRET_RE,
        spa_manifest => \$SPA_MANIFEST_RE,
        asset        => \$ASSET_RE,
        bot          => \$BOT_RE,
        agent        => \$AGENT_RE,
        ai           => \$AI_RE,
    );

    # Always start from the shipped defaults, so a second call cannot compound
    # an override onto an already-overridden pattern.
    ${ $target{$_} } = $built_in{$_} for keys %built_in;
    $CLASSIFIER_VERSION = 'built-in';

    my $f = _classifier_file();
    return unless -f $f; # not a store: an optional classifier ruleset, built-ins otherwise

    my $raw = eval {
        open my $fh, '<', $f or die "unreadable\n";
        local $/;
        <$fh>;
    };
    return unless defined $raw;

    my $doc = eval { JSON::PP::decode_json($raw) };
    unless ( ref $doc eq 'HASH' && ref $doc->{rules} eq 'HASH' ) {
        warn "stats: $f is not a classifier ruleset; using built-ins\n";
        return;
    }

    my @bad;
    for my $name ( sort keys %{ $doc->{rules} } ) {
        unless ( exists $built_in{$name} ) {
            push @bad, "$name (not a known rule)";
            next;
        }
        my $pat = $doc->{rules}{$name};
        next unless defined $pat && length $pat;
        my $re = eval { qr/$pat/xi };
        if ( !$re || $@ ) { push @bad, "$name (will not compile)"; next }

        # EXTEND, DO NOT REPLACE - unless the ruleset says otherwise.
        #
        # Replacing was the first design and it is a foot-gun: an operator
        # adding one new crawler signature would silently lose `curl`, `wget`,
        # `python-requests` and every other built-in, and the loss shows up as
        # a quiet rise in the human count rather than as an error. The test
        # caught it by expecting the built-in curl match to survive.
        #
        # `"replace": [...]` is there for the case where a built-in is WRONG
        # rather than incomplete, which is rarer and should be deliberate.
        my $replace = ref $doc->{replace} eq 'ARRAY'
            ? { map { ( $_ => 1 ) } @{ $doc->{replace} } }
            : {};
        ${ $target{$name} }
            = $replace->{$name}
            ? $re
            : qr/(?:$built_in{$name})|(?:$re)/;
    }
    warn "stats: ignored classifier rules: @bad\n" if @bad;

    my $v = $doc->{version};
    $CLASSIFIER_VERSION = ( defined $v && length $v ) ? "$v" : 'custom';
    return;
}


# Month-name map for log-date parsing. Declared up here (like the regexes above)
# so it is assigned BEFORE the dispatch below ever calls export_stats().
# SM393: trail caps, declared here with the other module constants rather than
# beside the code that uses them. This file warns three times that a `my` read
# by a sub earlier in the file is a compile error under strict - for its regexes
# and its month map - and it caught this too, on the third occasion in one day.
our $TRAIL_STEP_CAP          = 40;       # steps kept per visitor per day
our $TRAIL_RESPONSE_CAP      = 200;      # visits returned by --trails in one reply
our $TRAIL_VISITOR_CAP       = 2_000;    # visitors kept per day
our $TRAIL_RETENTION_DEFAULT = 30;       # days

my @MONTHS_X = qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec);
my %MON_X    = map { $MONTHS_X[$_] => $_ } 0 .. 11;

# Known Apache error codes -> a friendly, data-free category label (used by
# _classify_error). Declared up here so it is assigned before the dispatch below
# ever calls export_stats(). Anything not listed falls back to "Server error
# (<code|module>)"; the raw message is NEVER surfaced (it carries client IPs,
# referer URLs and file paths).
my %ERR_LABELS = (
    AH01071 => 'Probe for a non-existent script (scanner noise)',
    AH01630 => 'Request denied by server configuration',
    AH00574 => 'CGI script produced no headers (script error)',
    AH01276 => 'Directory listing forbidden',
);

if ( $arg{describe} ) {
    print encode_json( {
            id          => 'stats',
            name        => 'Visitor Stats',
            description => 'On-site visitor statistics from the first-party access log '
                . '(recorded by lazysite itself, anonymised at write - no '
                . 'web-server log access needed; the server log is the fallback). '
                . 'Classifies traffic into people, AI assistants, bots and noise '
                . '- all log-only heuristics, not authenticated. Complements the '
                . 'audit trail, which records material actions.',
            version       => '2.2',
            config_file   => 'lazysite/stats.conf',
            config_schema => [
                # NOTE: the access/error log PATHS are deliberately NOT configurable
                # here. They are auto-detected, or set by the server owner at install
                # time via the LAZYSITE_ACCESS_LOG / LAZYSITE_ERROR_LOG environment
                # variables (web-server config). A site manager must never be able to
                # point the reader at an arbitrary file (e.g. /etc/passwd).
                # SM140: the first-party access log (written by the processor
                # itself under lazysite/logs/) is the default analytics source.
                { key => 'first_party', label => 'First-party access log', type => 'boolean', default => 'true',
                    note => 'The processor records its own traffic (anonymised at write) - analytics with no web-server log access needed. Turning this off falls back to reading the web-server log.' },
                { key => 'retention_days', label => 'First-party retention (days)', type => 'text', default => '90' },
                { key => 'window_days', label => 'Window (days)', type => 'text', default => '30' },
                { key => 'top_n', label => 'Top N (pages / referrers)', type => 'text', default => '15' },
                # SM1618: the per-call read budget.
                { key => 'ingest_seconds', label => 'Read budget per call (seconds)', type => 'text', default => '10',
                    note => 'A large or first read of the visitor log is done in steps of about this long, saving its place each time, so no single call outlasts the web server\'s limit. A partial answer says so and how much remains. 0 reads everything in one call.' },
                { key => 'ingest_max_lines', label => 'Read budget per call (lines)', type => 'text', default => '',
                    note => 'Optional: also stop a call after this many log lines. Empty means no line limit.' },
                # SM335: `anonymise_ip` was RETIRED here. Both readers now share
                # one tally, and that tally always anonymises - a /24 truncation
                # then a hash, before anything is stored. The export has always
                # worked that way and reports `anonymised: true` unconditionally;
                # the manager page used to key visitors on the raw address when
                # the setting was false.
                #
                # After unification the setting could not do anything, and a
                # setting that cannot do anything is worse than no setting: it
                # tells an operator they have a choice they do not have. Honouring
                # it instead would have meant writing un-anonymised addresses into
                # a durable store deliberately built never to hold them.
                #
                # A conf still carrying the line is inert. lazysite-check says so.
                { key => 'ai_user_agents', label => 'Extra AI user-agents', type => 'text', default => '',
                    note => 'Comma-separated UA substrings to also count as AI assistants, on top of the built-ins (GPTBot, ClaudeBot, anthropic, ...).' },
                { key => 'noise_paths', label => 'Extra noise paths', type => 'text', default => '',
                    note => 'Comma-separated path prefixes to treat as probe/scanner noise, on top of the built-ins (/wp-login.php, /.env, /.docker/, /.claude/, appsettings.json, *.php, ...).' },
                # SM332: the behavioural trigger. Exposed because the
                # false-positive case is a real reader following stale
                # bookmarks, and how many of those a site produces is a
                # property of the site rather than of the engine.
                { key => 'scanner_404_paths', label => 'Sweep threshold (distinct missing paths)', type => 'text', default => '5',
                    note => 'A visitor asking for this many DIFFERENT missing pages inside the window below is treated as a scanner, whatever the paths are - this catches probes that no signature list knows about yet. Raise it if readers following old links are being counted as scanners.' },
                { key => 'scanner_404_minutes', label => 'Sweep window (minutes)', type => 'text', default => '5',
                    note => 'How close together those requests must be. Minutes, not hours: a day of browsing is not a sweep however many dead links it turns up.' },
                # SM336 item 7. OFF by default and on its own switch, because it
                # is the one field on that filing's list carrying a real privacy
                # risk: people type surprising things into search boxes, and a
                # search term is the visitor's own words rather than a fact about
                # a page. An operator who wants the rest of SM336 should not get
                # this as a side effect of the release that added sessions.
                { key => 'search_terms', label => 'Record internal search terms', type => 'checkbox', default => '',
                    note => 'Records what visitors typed into the site search, as a top-20 list per day. A term is only stored once ' . $SEARCH_TERM_FLOOR . ' different visits have used it, so a one-off is never kept: below that only a hash is counted, and the words themselves are never written down. Off by default. NOTE: once on, the terms also reach any partner agent holding the analytics capability, through analyse_visitors - recording them and sharing them with your agents is one switch, not two.' },
            ],
            # 'refresh' is called programmatically by the Stats page to pull
            # data - it is not a config-page button (hidden), so the extension page
            # shows no pointless Refresh.
            # SM399: the trails view. The day is a declared CHOICE rather than a
            # free parameter, because action_extension_action accepts nothing
            # request-controlled onto the command line except a choice it can
            # match against this list. That constraint turns out to be the right
            # shape anyway: the list is built from the files that EXIST, so the
            # page can only ask for a day that is really there, and an expired
            # day stops being offered the moment it is deleted.
            actions => [
                { id => 'refresh', label => 'Refresh stats', hidden => JSON::PP::true() },
                { id => 'trails',
                    label   => 'Visitor trails',
                    run     => 'action',
                    hidden  => JSON::PP::true(),
                    choices => [
                        map { { id => $_, label => $_ } } reverse @{ _trail_days() }
                    ],
                },
            ],
    } );
    exit 0;
}

if ( $arg{resolve_log} ) {
    my $log = find_log();
    print encode_json( { ok => ( length $log ? JSON::PP::true : JSON::PP::false ),
            configured => ( length $log ? JSON::PP::true : JSON::PP::false ),
            path       => $log } );    # server-internal only; never shown to the page
    exit 0;
}

# SM339: REBUILD THE DURABLE DAY FILES FROM THE RETAINED RAW LOGS.
#
# Three separate things left the durable store wrong, and one pass repairs all
# three because they share a cause - the day files were written from state that
# was incomplete or computed under a rule that has since changed.
#
#   SM343  a closed day was frozen at the last call made DURING it, so it is
#          short by everything that happened afterwards. Fixed forward by
#          _persist_durable; this is what repairs the days already written.
#   SM329  assets counted as page views. Historical days keep basis 1 and their
#          inflated counts, correctly - that is what SM338's marker preserves -
#          and only a recount can move them to basis 2.
#   SM338  the basis stamp never reached a closed file, because a file written
#          once can never acquire a field added later.
#
# DRY RUN BY DEFAULT. This writes over the only durable record a site has, so
# it reports what it would do and changes nothing unless told `--apply`. An
# upgrade that silently rewrote a site's history would be the wrong shape even
# if the arithmetic were perfect.
#
# BOUNDED BY THE LOGS. It can only rebuild days the retained first-party logs
# still cover - `retention_days`, 90 by default. Days older than that keep the
# figures they have and keep saying which basis produced them, which is exactly
# what the marker is for. A partial repair that says where it stops is worth
# more than one that quietly does less than it claims.
if ( $arg{recount} ) {
    # SM543: the recount re-enters export_stats in-process, so the SM391
    # ruleset load must happen first here too - or a repair run reclassifies
    # history under the built-ins the operator replaced, and counts its own
    # misclassification as a change.
    _compile_rules();
    print encode_json( cmd_recount( $arg{apply} ? 1 : 0 ) );
    exit 0;
}

# SM391: load the ruleset before anything classifies. Called here rather than at
# file scope because $DOCROOT is an argument, and a ruleset read from the wrong
# docroot would be worse than none.
_compile_rules();

# SM392: ASK THE CLASSIFIER DIRECTLY. Testing the ai class from outside needs
# a clean visitor token, and an agent that has done ANY probing cannot get one
# until its token rolls at UTC midnight - the partner agent doing the field
# validation measured that as one clean run per day. This answers the question
# without generating traffic: the same classify(), the same compiled rules, the
# same operator overrides from stats.conf, no log line written.
#
# LINE-LEVEL ONLY, and the output says so: `scanner` is a visitor-level
# promotion computed over a day of traffic (SM213/SM332) and cannot be answered
# for one line - a tool that pretended otherwise would be the SM377 class,
# reporting a verdict it never computed.
if ( $arg{classify} ) {
    my $path = $arg{path} // '';
    unless ( length $path ) {
        print encode_json( { ok => 0,
                error => 'usage: --classify --path PATH [--ua UA] [--status N] --docroot DIR' } );
        exit 0;
    }
    my $ua     = $arg{ua} // '';
    my $status = ( defined $arg{status} && $arg{status} =~ /\A\d{3}\z/ )
        ? 0 + $arg{status} : undef;
    my $cfg   = read_conf();
    my $class = classify( $path, $ua,
        _split_csv( $cfg->{ai_user_agents} ),
        _split_csv( $cfg->{noise_paths} ), $status );
    print encode_json( {
            ok     => 1,
            class  => $class,
            device => _device_class($ua),
            path   => $path,
            ua     => $ua,
            ( defined $status ? ( status => $status ) : () ),
            note => 'line-level verdict: scanner is a visitor-level promotion '
                . 'computed over a day of traffic and cannot be answered for one line',
    } );
    exit 0;
}

if ( $arg{export} ) {
    # SM213: --export always ingests + refreshes the durable per-day store, then
    # returns either the window view (default) or a specific durable slice:
    #   --index            the days + months index, and which days have trails
    #   --day  YYYY-MM-DD  one day's durable rollup
    #   --month YYYY-MM    one month's durable rollup
    #   --trails YYYY-MM-DD  one day's recorded trails (SM394)
    $NO_BUDGET = 1 if $arg{no_budget};          # SM1618: the daily job reads to the end
    my $view = export_stats( $arg{window} );    # ingest + persist durable files

    # P15 (ruled 2026-10-12, "Record host"): a view of some domains only. The
    # durable rollups are not split by domain, so a selector with --host is
    # refused rather than answered for every domain.
    if ( $arg{hosts} ) {
        my @want = map { ( $_ // '' ) eq '(default)' ? '' : lc( $_ // '' ) } sort keys %{ $arg{hosts} };
        my $hv
            = ( $arg{index} || defined $arg{day} || defined $arg{month} || defined $arg{trails} )
            ? { ok => JSON::PP::false,
            error => 'the day and month rollups, the index and the trails are not split by '
                . 'domain - ask for a window with host instead' }
            : export_stats_hosts( $arg{window}, \@want );
        $hv->{by_host} = _by_host_summary( $arg{window}, \@want ) if $arg{by_host} && $hv->{ok};
        $hv->{by_account} = _by_account_summary( $arg{window}, \@want ) if $arg{by_account} && $hv->{ok};
        print encode_json($hv);
        exit 0;
    }
    $view->{by_host} = _by_host_summary( $arg{window} )
        if $arg{by_host} && ref $view eq 'HASH' && $view->{ok};
    $view->{by_account} = _by_account_summary( $arg{window} )
        if $arg{by_account} && ref $view eq 'HASH' && $view->{ok};
    # SM1643: the work counters again, now that the summaries have read the log
    $view->{work} = {%WORK} if ref $view eq 'HASH' && $view->{ok} && ( $arg{by_host} || $arg{by_account} );
    my $out =
        $arg{index}            ? _read_stats_index()
        : defined $arg{day}    ? _read_daily( $arg{day} )
        : defined $arg{month}  ? _read_monthly( $arg{month} )
        : defined $arg{trails} ? _read_trails( $arg{trails} )
        :                        $view;
    # SM1618: a selector answers from the durable store, which a partial read
    # does not refresh; the reply still says the read is partial.
    $out = { %{$out}, _partial_fields() } if ref $out eq 'HASH' && $INGEST{partial};
    print encode_json( $out // { ok => JSON::PP::false, error => 'No stats for that day/month yet.' } );
    exit 0;
}

if ( $arg{scan} ) {
    print encode_json( scan_stats() );
    exit 0;
}

# SM399: parameterised extension actions (the SM085 mechanism). The only one is
# the trails view, and it deliberately does NOT re-scan: the Stats page runs
# 'refresh' before it, the day files are already current, and re-reading the
# whole access log to display a file that is sitting on disk would make opening
# a panel as expensive as a full ingest.
if ( defined $arg{action} ) {
    if ( $arg{action} eq 'trails' ) {
        print encode_json( _trails_view( $arg{choice} ) );
        exit 0;
    }
    print encode_json( { ok => 0, error => 'Unknown action' } );
    exit 0;
}

print encode_json( { ok => 0,
        error => 'usage: --describe | --scan --docroot DIR'
            . ' | --export [--window N] --docroot DIR'
            . ' | --index | --day YYYY-MM-DD | --month YYYY-MM --docroot DIR'
            . ' | --trails SELECTOR --docroot DIR'
            . ' | --recount [--apply] --docroot DIR'
            . ' | --action NAME [--choice C] --docroot DIR'
            . ' | --resolve-log --docroot DIR'
            . ' | --classify --path PATH [--ua UA] [--status N] --docroot DIR' } );
exit 0;

sub read_conf {
    my %c;
    if ( open my $fh, '<', _lz($DOCROOT) . "/stats.conf" ) {
        while ( my $l = <$fh> ) { $c{$1} = $2 if $l =~ /^(\w+)\s*:\s*(.*?)\s*$/; }
        close $fh;
    }
    # SM917: an empty %c means every caller takes its own default, which is also
    # what a site with no stats.conf gets - so a conf that exists and will not
    # open looked exactly like one that was never written.
    else { _cannot_read( 'the stats conf', _lz($DOCROOT) . "/stats.conf" ) }
    return \%c;
}

# This site's domain - used to pick a log qualified by THIS site, never another
# site's log in a shared directory, and to split self-referrers from external.
sub _site_domain {
    return $SITE_DOMAIN_MEMO if defined $SITE_DOMAIN_MEMO;
    my $host = '';
    if ( open my $fh, '<', _lz($DOCROOT) . "/lazysite.conf" ) {
        while ( my $l = <$fh> ) {
            if ( $l =~ m{^\s*site_url\s*:\s*\S*?://([^/\s]+)} ) { $host = $1; last }
        }
        close $fh;
    }
    # SM917: this host decides which log belongs to THIS site in a shared
    # directory, and which referrers are self-referrers. An empty $host is the
    # answer for a site that set no site_url, and was also the answer when the
    # conf would not open - so the split quietly changed meaning.
    else { _cannot_read( 'the site conf', _lz($DOCROOT) . "/lazysite.conf" ) }
    $host =~ s/:\d+$//;                                # strip a port
    $host =~ s/^www\.//i;                              # www-agnostic
    if ( $host !~ /^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$/ ) { # not a real host (e.g. ${SERVER_NAME})
        require File::Basename;
        my $d = File::Basename::basename( File::Basename::dirname($DOCROOT) );
        $host = ( defined $d && $d =~ /\./ ) ? $d : '';
    }
    $SITE_DOMAIN_MEMO = $host;
    return $host;
}

# Resolve the access log: explicit config wins; else auto-detect by checking
# common locations for a log QUALIFIED BY THIS SITE'S DOMAIN. First readable
# match wins; '' means "not found" (the page then asks the operator to set it).
sub find_log {
    # Server-owner override set at install time in the web-server environment
    # (Apache SetEnv / FastCGI config). NOT manager-editable - the site manager
    # must never be able to point the log reader at an arbitrary file.
    return $ENV{LAZYSITE_ACCESS_LOG}
        if defined $ENV{LAZYSITE_ACCESS_LOG} && length $ENV{LAZYSITE_ACCESS_LOG};

    my $domain = _site_domain();
    return '' unless length $domain;

    # First READABLE candidate wins. A candidate that exists but is not
    # readable is remembered and returned as a last resort, so the caller
    # reports "found but the CGI cannot read it" (the actionable message)
    # instead of "no access log found" - the usual state on a panel host
    # (Hestia), where the domain logs exist but www-data cannot read them
    # until the server owner grants access (field report 2026-07-09).
    my $unreadable = '';
    for my $c (
        "$DOCROOT/../logs/$domain.log",            # Hestia domain log dir
        "$DOCROOT/../logs/$domain.access.log",
        "$DOCROOT/../logs/${domain}-access.log",
        "/var/log/apache2/domains/$domain.log",    # Hestia apache2
        "/var/log/apache2/${domain}-access.log",
        "/var/log/nginx/domains/$domain.log",      # Hestia nginx
        "/var/log/nginx/${domain}.access.log",
        "/var/log/httpd/${domain}-access_log",     # RHEL-ish
        )
    {
        return $c        if -r $c;
        $unreadable = $c if !length $unreadable && -e $c;
    }
    return $unreadable;
}

# Optional error log for this site, mirroring find_log. '' if not found.
sub find_error_log {
    # Owner-set, install-time only (see find_log) - never manager-editable.
    return $ENV{LAZYSITE_ERROR_LOG}
        if defined $ENV{LAZYSITE_ERROR_LOG} && length $ENV{LAZYSITE_ERROR_LOG};
    my $domain = _site_domain();
    return '' unless length $domain;
    for my $c (
        "$DOCROOT/../logs/$domain.error.log",
        "$DOCROOT/../logs/${domain}-error.log",
        "/var/log/apache2/domains/$domain.error.log",
        "/var/log/nginx/domains/$domain.error.log",
        "/var/log/nginx/${domain}.error.log",
        "/var/log/httpd/${domain}-error_log",
        )
    {
        return $c if -r $c;
    }
    return '';
}

# Read the last $n lines of $path cheaply (only the trailing 64 KB), so a large
# error log doesn't cost a full read. Format-agnostic - no time windowing.
sub _tail_lines {
    my ( $path, $n ) = @_;
    open my $fh, '<', $path
        or do { _cannot_read( 'a log tail', $path ); return () };
    my $size  = -s $fh;
    my $chunk = 65536;
    if ( defined $size && $size > $chunk ) {
        seek $fh, $size - $chunk, 0;
        scalar <$fh>;    # drop the partial first line
    }
    my @buf;
    while ( my $l = <$fh> ) {
        chomp $l;
        push @buf, $l;
        shift @buf if @buf > $n;
    }
    close $fh;
    return @buf;
}

# Reduce one raw error-log line to a { key, label } bucket - the AH#### code (or,
# lacking one, the [module:level] tag). No IPs, paths, referers or timestamps.
sub _classify_error {
    my ($line)   = @_;
    my ($code)   = $line =~ /\b(AH\d{4,})\b/;
    my ($module) = $line =~ /\[([a-z_]+):[a-z]+\]/;
    return { key => $code,   label => $ERR_LABELS{$code} } if $code && $ERR_LABELS{$code};
    return { key => $code,   label => "Server error ($code)" }   if $code;
    return { key => $module, label => "Server error ($module)" } if $module;
    return { key => 'other', label => 'Uncategorised server error' };
}

sub _is_browser {
    my ($ua) = @_;
    return $ua =~ /Mozilla|Chrome|Safari|Firefox|Edge|Opera|Gecko/i ? 1 : 0;
}

# Returns one of: noise, ai, bot, logged_in, no_agent, unattributed. First match
# wins, and the last two are the residual - see @CLASSES for why it is not called
# `human`.
sub classify {
    my ( $path, $ua, $extra_ai, $extra_noise, $status ) = @_;

    return 'noise' if $path =~ $NOISE_RE;
    return 'noise' if $path =~ $INFRA_RE;             # favicon/robots/sitemap/feed
    return 'noise' if $path =~ m{\.php(?:[?/]|$)}i;   # PHP-less site: any .php is a probe
    return 'noise' if $path =~ $SECRET_RE;    # SM192: secret-fishing (UA-independent)
    return 'noise'                            # SM192: 404 SPA/build-manifest probe
        if defined $status && $status == 404 && $path =~ $SPA_MANIFEST_RE;
    if ($extra_noise) {
        for my $p (@$extra_noise) { return 'noise' if length $p && index( $path, $p ) == 0 }
    }

    # Self-identifying lazysite tooling (screenshots/QA/previews) is automation,
    # never a human visitor - honour the opt-out UA convention before anything else.
    return 'bot' if $ua =~ $AGENT_RE;

    my $is_auto_ep = $path =~ m{^/cgi-bin/lazysite-(?:mcp|manager-api|dav)\.pl}i;
    my $is_mgr     = $path =~ m{^/manager(?:/|$)}i
        || $path =~ m{^/cgi-bin/lazysite-auth\.pl}i;
    my $browser = _is_browser($ua);

    # AI by user-agent, by an explicit override, or by the automation surface
    # being hit by a non-browser client (the connector / API / DAV agent).
    return 'ai' if $ua =~ $AI_RE;
    if ($extra_ai) {
        my $l = lc $ua;
        for my $s (@$extra_ai) { return 'ai' if length $s && index( $l, lc $s ) >= 0 }
    }
    return 'ai' if $is_auto_ep && !$browser;

    return 'bot' if $ua =~ $BOT_RE;

    # Operator activity: the manager surface (or the automation endpoints driven
    # from a real browser, i.e. the manager UI's own fetch calls).
    return 'logged_in' if $is_mgr || ( $is_auto_ep && $browser );

    # SM941 R9: AN ABSENT USER-AGENT IS ITS OWN ANSWER, not the residual.
    #
    # This is the one place `$browser` now decides the outcome rather than merely
    # qualifying an earlier branch. An empty UA matches no bot pattern, so it used
    # to fall through to `human` - 4,227 requests on one measured day, the largest
    # single "human" agent on the site.
    return 'no_agent' unless length $ua && $ua =~ /\S/;

    # Everything else that reached here is UNATTRIBUTED: no rule could tie it to a
    # known agent, so by R8 it is where any human traffic is - together with
    # anything the rules failed to exclude. Deliberately NOT gated on $browser:
    # after R10's tokens, every non-empty non-browser agent in the measured sample
    # is caught above, and a UA shape nobody has seen yet is exactly what an upper
    # bound is supposed to keep rather than quietly discard.
    return 'unattributed';
}

sub _split_csv {
    my ($s) = @_;
    return [] unless defined $s && length $s;
    return [ grep { length } map { my $x = $_; $x =~ s/^\s+|\s+$//g; $x } split /[,|]/, $s ];
}

# Optional error-log surface (tier-2 diagnostics): a SYNTHESISED summary only
# - error categories + counts from the recent tail, never the raw lines
# (which carry client IPs, referer URLs and file paths). Shared by both scan
# sources.
sub _error_surface {
    my ($cfg)  = @_;
    my $elog   = find_error_log();
    my %errors = ( available => JSON::PP::false );
    if ( length $elog && -r $elog ) {
        my @recent = _tail_lines( $elog, 1000 );    # bounded to the trailing 64 KB
        my %cat;
        for my $ln (@recent) {
            my $c = _classify_error($ln);
            $cat{ $c->{key} } //= { code => $c->{key}, label => $c->{label}, count => 0 };
            $cat{ $c->{key} }{count}++;
        }
        my @cats = sort { $b->{count} <=> $a->{count} || $a->{code} cmp $b->{code} }
            values %cat;
        %errors = (
            available  => JSON::PP::true,
            sampled    => scalar @recent,
            categories => \@cats,
        );
    }
    return \%errors;
}

# --- SM140: first-party access log (lazysite/logs/access-*.jsonl) -----------
# Written by the processor itself - one JSON line per request, anonymised at
# write - so the default analytics path needs NO web-server log access. The
# server-log parser below survives as the fallback/enrichment path only.

sub first_party_files {
    my @f;
    if ( opendir my $dh, _lz($DOCROOT) . "/logs" ) {
        @f = sort grep { /^access-\d{8}[.]jsonl$/ } readdir $dh;
        closedir $dh;
    }
    return map { _lz($DOCROOT) . "/logs/$_" } @f;
}

# SM335: THE MANAGER STATS PAGE READS THE SHARED TALLY.
#
# This used to be a second counting implementation. It streamed the logs,
# classified each request on its own, and produced a class breakdown from a
# vocabulary of its own: human / logged_in / ai / bot / noise, with no
# `scanner` at all - because `scanner` is a VISITOR-LEVEL promotion computed in
# `_tally_batch`, which only the export path ran.
#
# So the page an operator actually opens could not show the largest class of
# traffic on their site. On the instrument that is 71.7% of events. Its
# arithmetic was never wrong on its own terms - its five classes accounted for
# every request it counted - but a scanner's probes sat in `noise` and the
# requests it made either side of them sat in `human`. The total was right and
# the attribution was not, which is harder to notice than a total that is wrong.
#
# Two implementations of one count is also how SM329 came to be fixed in two
# places and missed in a third. This removes the second one.
#
# WHY A PROJECTION RATHER THAN A SECOND PASS. Visitor-level promotion needs the
# probe tokens known before any counting, so a streaming reader would have to
# read the logs twice - and SM342's work counters would report that, correctly,
# as the code doing more than it did. The buckets are already built,
# incrementally, by the ingest this now calls. Summing them costs no reads at
# all.
#
# `logged_in` stays page-only and that is deliberate: the export reports the
# AUDIENCE, and an operator's own sessions are not audience. The page being a
# superset of the export is coherent. The page being 71.7% wrong about who is
# visiting was not.
sub scan_first_party {
    my ( $cfg, @files ) = @_;

    my $window = ( $cfg->{window_days} || 30 ) + 0;
    $window = 30 if $window < 1;

    return _under_cache_lock(
        $cfg,
        sub {
            my $cache = _load_export_cache() || {};
            _export_ingest_first_party( $cfg, $cache, \@files, undef, _ingest_budget($cfg) );
            # SM542: fold the form outcomes in BEFORE the day is persisted and
            # finalised, or a day first reached by the page refresh is written with
            # forms:{} for good - the final marker stops every later export rewriting
            # it. Same call _export_assemble makes; both entry points now write the
            # same durable record.
            # F1: a call that is only answering from what is saved (another read is in
            # progress) folds nothing and writes nothing.
            _ingest_form_events( $cache, $cfg ) unless $BUSY;
            _preload_window_sets( $cache, $window );    # F1b: before anything is written
            _finish_ingest( $cache, $cfg );

            my $out = _page_view_from_buckets( $cfg, $cache, $window );
            $out->{source} = 'first-party';
            $out = { %{$out}, _partial_fields() };
            return $out;
        }
    );
}

# The visitor sets of the days a window shows, read BEFORE a call writes anything, so a
# set file that cannot be read whole stops the call before it has changed a file (F1b).
sub _preload_window_sets {
    my ( $cache, $window ) = @_;
    my $from = _day_str( time() - ( $window - 1 ) * 86400 );
    _ensure_sets( $cache, grep { $_ ge $from } keys %{ $cache->{days} || {} } );
    return;
}

# The page's shape, summed from the day buckets. One counting implementation,
# two projections of it: this and _export_assemble.
sub _page_view_from_buckets {
    my ( $cfg, $cache, $window ) = @_;
    my $top_n = ( $cfg->{top_n} || 15 ) + 0;
    $top_n = 15 if $top_n < 1;

    my $from      = _day_str( time() - ( $window - 1 ) * 86400 );
    my $days      = $cache->{days} || {};
    my @in_window = grep { $_ ge $from } sort keys %$days;
    _ensure_sets( $cache, @in_window );    # SM1643: the visitors of the window's days

    my ( %cls_hits, %cls_vis, %pages, %ref_ext, %status, %byday, %vis );
    my ( %devices,  %terms );              # SM336 items 6 and 7, in the window view
    my ( %entry,    %exit_, %depth );      # SM363: the journey fields the page shows
    my $sessions = 0;
    my ( $hits, $bytes, $assets, $ref_internal, $ref_direct ) = ( 0, 0, 0, 0, 0 );
    # SM941 AV2
    my $error_hits = 0;
    # SM1203: summed per day, like the rest
    my $app_hits = 0;

    for my $day (@in_window) {
        my $b = $days->{$day};
        $app_hits += ( $b->{app_hits} // 0 );
        $cls_hits{$_} += $b->{cls}{$_} for keys %{ $b->{cls} || {} };
        for my $c ( keys %{ $b->{cls_ips} || {} } ) {
            $cls_vis{$c}{$_} = 1 for keys %{ $b->{cls_ips}{$c} };
        }
        # `unattributed` visitors only. The headline tile sits beside `Page
        # views`, which is drawn from the same class, and the old reader counted
        # this after its `next unless $class eq 'human'`. Summing $b->{ips}
        # instead would put scanners in the headline - 71.7% of traffic on the
        # instrument - which is the opposite of what this whole filing is about.
        #
        # SM941 AV3: this is why the visitor count TRACKS the visit count. The
        # RM read that as suspicious; it is the same population counted two
        # ways, and the OTHER reader (_report) summed all six classes instead -
        # which is the bug, not this.
        $vis{$_} = 1 for keys %{ $b->{cls_ips}{unattributed} || {} };

        # SM336: the page shows what the day files record, or an operator who
        # turns the search-terms switch on sees nothing happen and reasonably
        # concludes it does not work. Both are already page-view only, and
        # already one class, in the bucket - so no class filter is needed here.
        $devices{$_} += $b->{device}{$_} for keys %{ $b->{device} || {} };
        $terms{$_}   += $b->{sq}{$_}     for keys %{ $b->{sq}     || {} };

        # SM363: the journey fields lived in the DAY rollup and nowhere the
        # page could reach them, so SM336's whole sequence half was invisible
        # in the manager. `exit` is the one a content owner acts on - it names
        # where the argument fails - and `depth` is what turns "60% bounced"
        # into which page they bounced off.
        $sessions     += ( $b->{sessions} // 0 );
        $entry{$_}    += $b->{entry}{$_} for keys %{ $b->{entry} || {} };
        $exit_{$_}    += $b->{exit}{$_}  for keys %{ $b->{exit}  || {} };
        $depth{$_}    += $b->{depth}{$_} for keys %{ $b->{depth} || {} };
        $hits         += ( $b->{hits}         // 0 );
        $bytes        += ( $b->{bytes}        // 0 );
        $assets       += ( $b->{asset_hits}   // 0 );
        $error_hits   += ( $b->{error_hits}   // 0 );
        $ref_internal += ( $b->{ref_internal} // 0 );
        $ref_direct   += ( $b->{ref_direct}   // 0 );
        $pages{$_}    += $b->{pages}{$_}   for keys %{ $b->{pages}   || {} };
        $ref_ext{$_}  += $b->{ref_ext}{$_} for keys %{ $b->{ref_ext} || {} };
        $status{$_}   += $b->{status}{$_}  for keys %{ $b->{status}  || {} };
        $byday{$day} = ( $b->{hits} // 0 );
    }

    # SM330's canonical list, plus the one class that exists only here. Derived
    # rather than written out, so a sixth class cannot be left off this view the
    # way `scanner` was left off the index.
    my %classes;
    for my $c ( @CLASSES, 'logged_in' ) {
        $classes{$c} = {
            hits     => ( $cls_hits{$c} // 0 ),
            visitors => scalar keys %{ $cls_vis{$c} || {} },
        };
    }

    return {
        ok             => 1,
        window_days    => $window,
        anonymised     => JSON::PP::true,
        log_configured => JSON::PP::true,
        errors         => _error_surface($cfg),
        classes        => \%classes,
        # SM941 AV2: three counters, one population, and they SUM.
        #
        #   hits + asset_hits + error_hits == classes.unattributed.hits
        #
        # A reader can check that from the output. Before this, `asset_hits` was
        # published and `error_hits` did not exist, so the two reported totals
        # differed by the asset count with nothing to reconcile them - 2,870 on
        # the measured site, which read as an engine fault rather than as two
        # different questions.
        hits       => $hits,          # successful PAGE views
        asset_hits => $assets,        # SM329
        error_hits => $error_hits,    # >= 400, NOT a visit

        # SM1203: absent when the app made none
        ( $app_hits ? ( app_hits => $app_hits ) : () ),
        unique_visitors => scalar keys %vis,           # `unattributed` only
        bytes           => $bytes,
        top_pages       => _topn( \%pages, $top_n ),
        referrers       => {
            external => _topn( \%ref_ext, $top_n ),
            internal => $ref_internal,
            direct   => $ref_direct,
        },
        status   => {%status},
        devices  => {%devices},                        # SM336 item 6
        sessions => $sessions,                         # SM363
        journeys => {                                  # SM363
            entry => _topn( \%entry, $top_n ),
            exit  => _topn( \%exit_, $top_n ),
            depth => {%depth},
        },

        # SM336 item 7: absent on a site that never enabled it, matching the day
        # rollup - an empty list reads as "nobody searched" when the truth is
        # "nobody was asked".
        ( %terms ? ( search_terms => _topn( \%terms, $top_n ) ) : () ),

        per_day => [ map { { day => $_, count => $byday{$_} } } sort keys %byday ],
    };
}

# SM335: the server-log window reader, now the same projection.
#
# The first-party reader above lost its own counting implementation for the
# reasons written there. This is the fallback path - a site with no first-party
# logs, reading the web server's - and leaving it counting separately would have
# meant the page showed `scanner` on some sites and not others, which is worse
# than showing it nowhere.
sub scan_stats {
    my $cfg = read_conf();

    # SM140: first-party data wins. The server log is the fallback.
    my @fp = first_party_files();
    return scan_first_party( $cfg, @fp ) if @fp;

    my $window = ( $cfg->{window_days} || 30 ) + 0;
    $window = 30 if $window < 1;

    return _under_cache_lock(
        $cfg,
        sub {
            my $cache    = _load_export_cache() || {};
            my $ingested = _export_ingest_server_log( $cfg, $cache );
            unless ( ref $ingested eq 'HASH' && $ingested->{ok_to_assemble} ) {
                # The ingest's own refusal - no log configured, or unreadable - passed
                # through unchanged, so the page still explains itself.
                return $ingested;
            }
            _preload_window_sets( $cache, $window );    # F1b
            _finish_ingest( $cache, $cfg );

            my $out = _page_view_from_buckets( $cfg, $cache, $window );
            $out->{source} = 'server-log';
            $out = { %{$out}, _partial_fields() };
            return $out;
        }
    );
}

# --- AI export: cached, incremental visitor-log analysis -------------------
# Produces a SANITISED JSON the AI reasons over: aggregates + a capped event
# stream. NEVER the raw log, the log path, any filesystem path, or a visitor IP.
# An incremental cache (per-day buckets + a processed byte-offset) means each call
# parses only the NEW log lines, not the whole file.

# Parse one combined-format log line -> hashref, or undef.
sub _parse_line {
    my ($line) = @_;
    return undef
        unless $line =~ m{
            ^(\S+)\ \S+\ \S+          # remote host (1), ident, authuser
            \ \[([^\]]+)\]            # [date] (2)
            \ "\S+\ (\S+)\ [^"]*"     # "method  path(3)  protocol"
            \ (\d{3})\ (\S+)          # status (4), bytes (5)
            \ "([^"]*)"\ "([^"]*)"    # "referer(6)"  "user-agent(7)"
        }x;
    my ( $ip, $date, $target, $st, $bs, $ref, $ua ) = ( $1, $2, $3, $4, $5, $6, $7 );

    # SM336: the capture is the request TARGET, query string and all. Split once
    # here so the path that gets counted is a path - see _split_query for what
    # that was doing to top_pages.
    my ( $path, $query ) = _split_query($target);
    # Q14g (SM974): the stamp's own offset decides the instant, and the instant's
    # UTC day is the bucket - the calendar _day_str and the first-party ingester
    # use. This read the wall-clock digits as LOCAL time and dropped the offset,
    # so the day was the log's local date while "today" is now a UTC date. A
    # stamp with no offset is still read as local time, as it always was.
    my ( $d, $mo, $y, $H, $Mi, $S, $zs, $zh, $zm ) =
        $date =~ m{
            ^(\d+)/(\w+)/(\d+)               # day, month name, year
            :(\d+):(\d+):(\d+)                # hour, minute, second
            (?:\s+([+-])(\d\d)(\d\d))?        # the offset, when the stamp has one
        }x;
    return undef unless defined $S && exists $MON_X{$mo};
    my $epoch = eval {
        defined $zs
            ? Time::Local::timegm( $S, $Mi, $H, $d, $MON_X{$mo}, $y )
            - ( $zs eq '-' ? -1 : 1 ) * ( $zh * 3600 + $zm * 60 )
            : POSIX::mktime( $S, $Mi, $H, $d, $MON_X{$mo}, $y - 1900 );
    };
    return undef unless defined $epoch;
    return {
        ip     => $ip,
        epoch  => $epoch,
        day    => _day_str($epoch),
        path   => $path,
        query  => $query,             # SM336
        status => $st + 0,
        # SM335: bytes were captured by the pattern and thrown away. The window
        # reader counted them itself from its own parse; now that both readers
        # share one tally, the record has to carry what the tally totals.
        bytes => ( $bs =~ /^\d+$/ ? $bs + 0 : 0 ),
        ref   => $ref,
        ua    => $ua,
    };
}

sub _anon_ip {
    my ($ip) = @_;
    $ip =~ s/\.\d+$/.0/;    # zero the last IPv4 octet (no-op for a non-dotted addr)
    return $ip;
}

# A short, non-reversible token for grouping events by visitor at NETWORK level
# (the address is already truncated to its /24 before hashing).
# SM336 item 6: the device class, from the user-agent both ingesters already
# have and both were discarding - classify() consumed it and the record kept
# only its verdict.
#
# Three counters, and the order of the tests is the whole of it. Every Android
# TABLET also says "Android", and most say "Mozilla"; only a PHONE says "Mobile"
# as well. So tablet is tested first and Android-without-Mobile falls to it,
# which is the rule the spec-writers settled on and the reason a naive
# /Android/ = mobile test reports every tablet as a phone.
#
# Deliberately three, not a taxonomy. The question it answers is "does mobile
# matter to me", which decides a great deal of design work; "which of eleven
# form factors" decides nothing anyone here would act on.
sub _device_class {
    my ($ua) = @_;
    return 'unknown' unless defined $ua && length $ua;
    return 'tablet'
        if $ua =~ m{ iPad | Tablet | PlayBook | Kindle | Silk }xi
        || ( $ua =~ m{Android}i && $ua !~ m{Mobile}i );
    return 'mobile'
        if $ua =~ m{ Mobi | iPhone | iPod | Android | Windows\ Phone
                   | IEMobile | BlackBerry | Opera\ Mini }xi;
    return 'desktop';
}

# The query string, split from the path.
#
# SM336: needed for item 7, and it turned up a defect on the way. The server-log
# parser captured the request target with \S+, which INCLUDES the query string,
# and nothing downstream stripped it - _is_asset removed it for its own test and
# put it straight back. So `/search-results?q=widgets` and
# `/search-results?q=prices` were two different entries in top_pages, and every
# distinct search diluted the page counts of the page being searched from. Same
# shape as SM329: something counted as a page that is not a distinct page.
#
# Stripped once, here, so both the counting and the term extraction read the
# same split.
sub _split_query {
    my ($target) = @_;
    return ( '', '' ) unless defined $target;
    my ( $path, $query ) = split /\?/, $target, 2;
    return ( $path, ( defined $query ? $query : '' ) );
}

# The search term a request carries, or undef. `q` is the parameter the shipped
# search form uses.
#
# Normalised hard on purpose: lowercased, whitespace collapsed, trimmed, and
# capped at 80 characters. A top-20 list of near-identical spellings is not a
# report, and an unbounded string from a query parameter is not something to key
# a hash with.
sub _search_term {
    my ($query) = @_;
    return undef unless defined $query && length $query;
    my ($raw) = $query =~ /(?:^|&)q=([^&]*)/ or return undef;
    $raw =~ tr/+/ /;
    $raw =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
    $raw = lc $raw;
    $raw =~ s/\s+/ /g;
    $raw =~ s/^ | $//g;
    return undef unless length $raw;
    return substr( $raw, 0, 80 );
}

sub _visitor_token {
    require Digest::SHA;
    return substr( Digest::SHA::sha256_hex( $_[0] ), 0, 12 );
}

# Q14g (SM974): A STATS DAY IS A UTC DAY, everywhere in this file.
#
# This was localtime, while every day bucket the first-party ingester fills is
# keyed by gmtime - the day the processor files the line under and salts the
# visitor key with. So "today" and "closed" were judged on one calendar and the
# buckets kept on another. East of UTC, a UTC day was judged closed at LOCAL
# midnight, finalised, and never rewritten: under BST its last hour never
# reached its day file, under UTC+14 its last fourteen. SM343's frozen day,
# returned by a time zone. The server-log parser now keys by UTC day too, so
# both sources share one calendar.
sub _day_str { return POSIX::strftime( '%Y-%m-%d', gmtime( $_[0] ) ) }

sub _cache_path { return _lz($DOCROOT) . "/cache/stats-export.json" }

# SM340: BOTH shapes are valid caches and each ingester normalises the one it
# gets. This accepted version 1 only, while the first-party ingester writes
# version 2 - so on the default path the load returned undef, `|| {}` supplied
# an empty hash, and the cache was discarded on every single call. The per-file
# byte offsets, which are the entire point of the incremental design, had never
# once been used.
#
# The intent was already written down: the server-log path's own comment says "a
# v2 first-party cache lands here too and resets to the server-log shape", which
# it could not do while the loader refused to hand one over. So this is the gate
# being wrong rather than a policy being changed.
#
# The version is still checked, because an unrecognised shape must not be
# handed to an ingester that will index into it. Anything else is treated as no
# cache at all, which is the safe direction: a rebuild is correct and slow, and
# reading a shape nobody wrote is neither.
#
# A SUB, not a package hash. The first version of this was
# `our %CACHE_SHAPES = ( 1 => ..., 2 => ... )` declared here, and the dispatch
# that reaches the loader runs EARLIER in the file than this line - so the hash
# was still empty when it was consulted and every cache was rejected, exactly
# as before the fix and for a completely different reason. This file already
# carries three comments warning about that trap for its regexes and month map;
# it caught this too. A sub is bound at compile time and cannot be read before
# it is assigned, because it is never assigned.
sub _known_cache_shape {
    my ($v) = @_;
    return 0 unless defined $v;
    return ( $v == 1 || $v == 2 ) ? 1 : 0;    # server-log / first-party
}

#
# SM1643 (review F3): THE SPLIT CORE CARRIES A VERSION THE RELEASED CODE REFUSES.
# The released loader above accepts `v` 1 and 2 and nothing else (this function, in the
# reference copy t/unit/extensions/1643-reference). A split core that said 1 or 2 would be
# taken by it, read as a cache with no visitors in it, and written back low. So the split
# core is written as `v` 3 (first-party) or 4 (server-log): the released code finds no
# known shape, starts a fresh cache and reads the log again from the start, which costs
# a re-read and shows nothing wrong. This code reads 3 and 4 as the 2 and 1 the ingesters
# know (in memory `v` is still 2 or 1), and still reads a cache written by the released
# code (`v` 1 or 2, sets inline): it adopts that cache and, being the only writer, removes
# the set and trail files that were left beside it.
sub _split_version { return $_[0] == 2 ? 3 : 4 }

# The cache's core as it is on disk, or undef when there is none to use: no file, or a file
# that cannot be PARSED (the one case that is discarded and rebuilt from the logs). A named
# file that cannot be read is a FAILED LOAD, never a discard and never an empty set: it
# dies with the error that _call_with_retry turns into a reload and one more try, and
# then into an answer that says so (F1b, F2).
sub _load_export_cache {
    my $tries = 0;
    while (1) {
        my ( $c, $problem ) = _load_export_cache_once();
        return $c unless defined $problem;
        _load_fail($problem) if ++$tries >= 2;
        Time::HiRes::sleep(0.2);    # the core may be being replaced: read it again
    }
}

sub _load_fail {
    my ($what) = @_;
    die { stats_load_failed => $what };
}

# (cache) or (undef) or (undef, problem)
sub _load_export_cache_once {
    my $fh;
    unless ( open $fh, '<', _cache_path() ) { # not a store: the export cache, rebuilt from the logs
        return undef if $!{ENOENT};
        return ( undef, "the cache file cannot be read ($!)" );
    }
    local $/;
    my $j = <$fh>;
    close $fh;
    my $c = eval { JSON::PP::decode_json( $j // '' ) };
    return undef unless ref $c eq 'HASH';
    my $v = $c->{v};
    if ( defined $v && !ref $v && ( $v == 3 || $v == 4 ) ) {
        $c->{v}      = $v == 3 ? 2 : 1;
        $c->{_split} = 1;
    }
    else {
        return undef unless _known_cache_shape( $c->{v} );
    }
    # SM1643: before the rename below, which reads the sets an old cache holds inline.
    my $problem = _adopt_sets($c);
    return ( undef, $problem ) if defined $problem;
    _test_pause('after-load');
    # SM941 AV10
    _migrate_human_class($c);
    return $c;
}

# Test seam, read once from LAZYSITE_STATS_TEST_PAUSE (`<seam>:<path prefix>`). At the named
# seam the call writes `<prefix>.reached`, then waits (at most 30 s) for `<prefix>.go`, so
# a test can do to the files what a second call would do, at exactly this point, with no
# timing. Unset (every production run), it returns at once.
sub _test_pause {
    my ($seam) = @_;
    return unless defined $TEST_PAUSE && length $TEST_PAUSE;
    my ( $want, $prefix ) = split /:/, $TEST_PAUSE, 2;
    return unless defined $prefix && $want eq $seam;
    if ( open my $fh, '>', "$prefix.reached" ) { print {$fh} "$seam\n"; close $fh }
    for ( 1 .. 600 ) {
        last if -e "$prefix.go";
        Time::HiRes::sleep(0.05);
    }
    return;
}

# --- the cache lock (review F1a, F4) ----------------------------------------------------
# ONE exclusive flock on cache/stats-export.lock, taken before the core is loaded and held
# until the call has its answer (the save and the sweep included), for every call that may
# write. The file is made with the cache's own mode (the umask's, as the cache itself is)
# and is never unlinked.
sub _lock_path { return _lz($DOCROOT) . "/cache/stats-export.lock" }

sub _lock_open {
    return $LOCK{fh} if $LOCK{fh};
    require Fcntl;
    my $dir = _lz($DOCROOT) . "/cache";
    return undef unless -d $dir;
    my $fh;

    # A lock file another unix user made (the daily job beside the web user) may not be
    # writable here; a flock is as good on a read-only handle, so that is tried too.
    # SM1668: neither open follows a link at the name (a link makes both fail and the
    # call runs without a lock, as it does when the lock cannot be had at all).
    unless ( sysopen( $fh, _lock_path(), Fcntl::O_RDWR() | Fcntl::O_CREAT() | Fcntl::O_NOFOLLOW(), 0666 )
        || sysopen( $fh, _lock_path(), Fcntl::O_RDONLY() | Fcntl::O_NOFOLLOW() ) )
    {
        _lock_unavailable("cannot open: $!");
        return undef;
    }
    $LOCK{fh} = $fh;
    return $fh;
}

# The lock cannot be had at all (the file cannot be opened, or the filesystem has no
# flock). The call goes on without one, as every call did before the lock existed, and
# says so once on STDERR: an unreadable file is still a failed load (F1b), so a figure
# cannot come out low, but two overlapping calls may each redo the other's work.
sub _lock_unavailable {
    my ($why) = @_;
    return if $LOCK{warned}++;
    print STDERR "stats: no lock on " . _lock_path() . " ($why); this call runs without one\n";
    return;
}

# True once the exclusive lock is held, false when it was not got within $bound seconds.
sub _lock_exclusive {
    my ($bound) = @_;
    require Fcntl;
    require Errno;

    # no cache directory (nothing is saved, nothing to lock), or no lock to be had
    my $fh    = _lock_open() or return 1;
    my $until = Time::HiRes::time() + $bound;
    while (1) {
        return 1 if flock( $fh, Fcntl::LOCK_EX() | Fcntl::LOCK_NB() );

        # only "another call holds it" is a reason to wait; anything else (a filesystem
        # without flock) would otherwise read as busy for ever
        unless ( $!{EWOULDBLOCK} || $!{EAGAIN} || $!{EINTR} ) {
            _lock_unavailable("flock: $!");
            return 1;
        }
        return 0 if Time::HiRes::time() >= $until;
        Time::HiRes::sleep(0.05);
    }
}

# A call that could not get the exclusive lock answers from what is saved, under a SHARED
# lock when one can be had (a flock cannot be shared while another call holds it exclusively:
# then the saved files are read without one, which is safe only because of F1b: a file that
# vanishes mid-read is a failed load and the call reloads).
sub _lock_shared_nb {
    require Fcntl;
    my $fh = _lock_open() or return 0;
    return flock( $fh, Fcntl::LOCK_SH() | Fcntl::LOCK_NB() ) ? 1 : 0;
}

sub _lock_release {
    return unless $LOCK{fh};
    require Fcntl;
    flock( $LOCK{fh}, Fcntl::LOCK_UN() );
    return;
}

# How long a call waits for the exclusive lock before it answers "another read is in
# progress". From the read budget (ingest_seconds, 10 by default): a quarter of it, from 1
# to 5 seconds, so the wait is short against the call it waits for and the page, which
# repeats, asks again. The daily job and the repair (no budget) read to the end and must
# not give up on a page call that is merely in the way: they wait up to a minute.
sub _lock_bound {
    my ($cfg) = @_;
    return 60 if $NO_BUDGET;
    my $secs = ( defined $cfg->{ingest_seconds} && $cfg->{ingest_seconds} =~ /\A\d+\z/ ) ? $cfg->{ingest_seconds} + 0 : 10;
    $secs = 10 unless $secs;
    my $b = int( $secs / 4 );
    return $b < 1 ? 1 : $b > 5 ? 5 : $b;
}

# Run $code under the lock, and again once if it died with a failed load (a file the core
# names could not be read: the core is loaded afresh, which is what the code does first).
# $code gets nothing; $BUSY says whether this call holds the exclusive lock. A second
# failed load is an answer that says so and writes nothing.
sub _under_cache_lock {
    my ( $cfg, $code, $bound ) = @_;
    my $outer = $LOCK{depth}++;
    unless ($outer) {
        $BUSY = _lock_exclusive( defined $bound ? $bound : _lock_bound($cfg) ) ? 0 : 1;
        $LOCK{held}   = $BUSY                                                  ? 0 : 1;
        $LOCK{shared} = ( $BUSY && _lock_shared_nb() )                         ? 1 : 0;
    }
    my ( $r, $err );
    for my $try ( 1, 2 ) {
        ( $CORE_DIRTY, $LEFTOVERS ) = ( 0, 0 ) unless $outer;
        $r   = eval { $code->() };
        $err = $@;
        last unless $err;
        last unless ref $err eq 'HASH' && $err->{stats_load_failed};
        last if $outer;    # the call that holds the lock decides whether to run again
        if ( $try == 2 ) {
            $r   = _load_failed_answer( $err->{stats_load_failed} );
            $err = '';
            last;
        }
        $err = '';
    }
    unless ($outer) { _lock_release(); $BUSY = 0; $LOCK{held} = 0; $LOCK{shared} = 0 }
    $LOCK{depth}--;
    die $err if $err;
    return $r;
}

sub _load_failed_answer {
    my ($what) = @_;
    return {
        ok => JSON::PP::false,
        error => "The visitor cache could not be read whole, so nothing was counted or written: $what. "
            . 'Run again; if it persists, remove lazysite/cache/stats-export.json and the files in '
            . 'lazysite/cache/stats-export-sets (the logs rebuild them).',
    };
}

# SM1643: THE VISITOR SETS ARE NOT IN THE CACHE'S CORE FILE.
#
# Measured on a 2,000,000-line log (the filing's Phase A): the cache file grew to
# 18 MB, nearly all of it the per-day visitor sets (`ips`, and `cls_ips` per
# class: one hash key per visitor per day), and every call decoded the whole
# file with JSON::PP at the start and encoded it again at the end, so a call
# that read ten seconds of log spent 33 more seconds on what it had read in the
# calls before. The sets are the only part of a day's bucket that grows with
# the traffic rather than with the number of paths, so they live apart:
#
#   cache/stats-export.json         the core: offsets, buckets without their sets,
#                                   the event ring, the maps, `setf`
#   cache/stats-export-sets/NAME    one text file per day: `i<TAB>token` for the day's
#                                   `ips`, `c<class><TAB>token` for each `cls_ips`
#                                   set, tab, newline and percent escaped as %XX
#
# `setf{day}` in the core names the day's current file. A call reads a day's file
# only when it needs the sets (_ensure_sets: it tallies into the day, or the
# window or a rollup counts visitors across it) and writes it only when it
# changed them, under a NEW name, so two overlapping calls each leave a
# consistent core and set file behind.
#
# REVIEW F1, F2, F5: A FILE THE CORE NAMES AND THAT CANNOT BE READ IS A FAILED LOAD. The
# set file a core names may have been replaced by another call's save (the file is
# removed once that call's core names the new one), so a missing, unreadable, cut or
# unknown-format file never reads as an empty set and never discards the cache: the call
# reloads the core once and tries again, and then stops with an error and writes nothing
# (_under_cache_lock). Only a core that cannot be PARSED is discarded and rebuilt. A set
# file starts with a header line naming its format and version and ends with a line
# counting its records, so a file cut anywhere is told from a whole one.
#
# An OLD cache (sets inline in the buckets) is adopted whole: its days count as loaded
# and changed, and the next save moves the sets out. In memory every bucket has the
# shape it always had, so no counting code changed.
sub _sets_dir { return _lz($DOCROOT) . "/cache/stats-export-sets" }

# undef when the core can be used, else why not (a named file cannot be opened).
sub _adopt_sets {
    my ($c) = @_;
    $c->{setf} = {} unless ref $c->{setf} eq 'HASH';
    $c->{days} = {} unless ref $c->{days} eq 'HASH';
    my $inline = 0;
    for my $day ( keys %{ $c->{days} } ) {
        my $b = $c->{days}{$day};
        next unless ref $b eq 'HASH';
        if ( exists $b->{ips} || exists $b->{cls_ips} ) {
            $b->{ips}           = {} unless ref $b->{ips} eq 'HASH';
            $b->{cls_ips}       = {} unless ref $b->{cls_ips} eq 'HASH';
            $c->{_loaded}{$day} = 1;
            $c->{_dirty}{$day}  = 1;
            $CORE_DIRTY         = 1;
            delete $c->{setf}{$day};
            $inline = 1;
        }
    }
   # F3: a cache the released code wrote (sets inline, `v` 1 or 2) is adopted, and the set
   # and trail files beside it are a split core's leftovers: nothing names them any more.
    $LEFTOVERS = 1 unless $c->{_split};
    my @named;
    for my $day ( keys %{ $c->{setf} } ) {
        my $f = $c->{setf}{$day};
        unless ( exists $c->{days}{$day} ) { delete $c->{setf}{$day}; $CORE_DIRTY = 1; next }
        next if $c->{_loaded}{$day};
        push @named, [ 'a visitor-set file', $f ];
    }
    # the trail files the core lists must all be there too, or the trails are lost
    for my $names ( ref $c->{trailf} eq 'HASH' ? values %{ $c->{trailf} } : () ) {
        push @named, map { [ 'a trail file', $_ ] } ( ref $names eq 'ARRAY' ? @$names : () );
    }
    for my $n (@named) {
        my ( $what, $f ) = @$n;
        return "the cache names $what that is not a file name" unless defined $f && $f =~ /\A[\w.-]+\z/;
        my $path = _sets_dir() . "/$f";
        my $fh;
        unless ( open $fh, '<', $path ) {
            my $e = "$!";
            _cannot_read( $what, $path );
            return "$what ($f) cannot be read ($e)";
        }
        close $fh;
    }
    return undef;
}

# The sets of these days into their buckets (once per day per process). A day the
# core knows no set file for has empty sets. A day whose file is named and cannot be
# read whole is a failed load: nothing is tallied into it or counted across it.
sub _ensure_sets {
    my ( $cache, @days ) = @_;
    for my $day (@days) {
        next if $cache->{_loaded}{$day};
        my $b = $cache->{days}{$day} or next;
        my $f = $cache->{setf}{$day};
        if ( defined $f ) {
            my ( $ips, $cls ) = _read_sets_file($f); # dies on a failed load, BEFORE the day is marked loaded
            $b->{ips}     = $ips;
            $b->{cls_ips} = $cls;
        }
        else {
            $b->{ips}     = {} unless ref $b->{ips} eq 'HASH';
            $b->{cls_ips} = {} unless ref $b->{cls_ips} eq 'HASH';
        }
        $cache->{_loaded}{$day} = 1;
    }
    return;
}

# One day's sets. Any failure is a failed load (_load_fail): the file will not open, its
# first line is not this format and version, a line is not a record, the file stops short
# of its closing count line, or there is more after it.
sub _read_sets_file {
    my ($name) = @_;
    my ( %ips, %cls );
    _load_fail("a visitor-set file has a bad name") unless $name =~ /\A[\w.-]+\z/;
    my $path = _sets_dir() . "/$name";
    my $fh;
    unless ( open $fh, '<:utf8', $path ) {
        my $e = "$!";
        _cannot_read( 'a visitor-set file', $path );
        _load_fail("the visitor-set file $name cannot be read ($e)");
    }
    $WORK{set_files_read}++;
    my $head = <$fh>;
    _load_fail("the visitor-set file $name has no header of a format this code knows")
        unless defined $head && $head eq "$SETS_HEADER\n";
    my ( $n, $count ) = ( 0, undef );
    while ( my $l = <$fh> ) {
        _load_fail("the visitor-set file $name is cut short or has a line after its end") if defined $count || $l !~ /\n\z/;
        chomp $l;
        if ( $l =~ /\Aend\t(\d+)\z/ ) { $count = $1; next }
        my ( $k, $t ) = split /\t/, $l, 2;
        _load_fail("the visitor-set file $name has a line that is no record")
            unless defined $t && ( $k eq 'i' || $k =~ /\Ac./ );
        $t =~ s/%([0-9A-F]{2})/chr hex $1/ge if index( $t, '%' ) >= 0;
        if ( $k eq 'i' ) { $ips{$t} = 1 }
        else {
            my $class = substr $k, 1;
            $class =~ s/%([0-9A-F]{2})/chr hex $1/ge if index( $class, '%' ) >= 0;
            $cls{$class}{$t} = 1;
        }
        $n++;
    }
    my $closed = close $fh;
    _load_fail("the visitor-set file $name is cut short") unless $closed && defined $count && $count == $n;
    return ( \%ips, \%cls );
}

sub _sets_esc {
    my ($s) = @_;
    $s =~ s/([%\t\n\r])/sprintf '%%%02X', ord $1/ge if $s =~ /[%\t\n\r]/;
    return $s;
}

# Write one day's sets to a new file. Returns its name, '' when both sets are
# empty (no file), or undef when the write failed.
sub _write_sets_file {
    my ( $day, $b ) = @_;
    my $ips = ref $b->{ips} eq 'HASH'     ? $b->{ips}     : {};
    my $cls = ref $b->{cls_ips} eq 'HASH' ? $b->{cls_ips} : {};
    return '' unless %$ips || grep { %{ $cls->{$_} } } keys %$cls;
    my $dir = _sets_dir();
    -d $dir or mkdir $dir;
    return undef unless -d $dir;
    my $name = sprintf '%s.%d.%d.%d.set', $day, time(), $$, ++$SETS_SEQ;
    my $text = join '', map { "i\t" . _sets_esc($_) . "\n" } keys %$ips;
    my $n    = keys %$ips;
    for my $class ( keys %$cls ) {
        my $k = 'c' . _sets_esc($class);
        $text .= join '', map { $k . "\t" . _sets_esc($_) . "\n" } keys %{ $cls->{$class} };
        $n += keys %{ $cls->{$class} };
    }
    $text = "$SETS_HEADER\n" . $text . "end\t$n\n"; # F5: the format and version first, the count last
    utf8::encode($text);
    return undef unless _write_file_atomic( "$dir/$name", $text ); # the one checked writer
    $WORK{set_files_written}++;
    return $name;
}

# The set files of the days this call changed; the names they replace, to be
# removed once the core that names the new ones is on disk.
sub _save_sets {
    my ($c) = @_;
    $c->{setf} ||= {};
    my ( @old, %failed );
    for my $day ( keys %{ $c->{setf} } ) {
        next if exists $c->{days}{$day};
        push @old, delete $c->{setf}{$day};
    }
    for my $day ( sort keys %{ $c->{_dirty} || {} } ) {
        my $b = $c->{days}{$day} or next;
        next unless $c->{_loaded}{$day};
        my $name = _write_sets_file( $day, $b );
        if ( !defined $name ) { $failed{$day} = 1; next }  # keeps the file the core names
        push @old, $c->{setf}{$day} if defined $c->{setf}{$day};
        if ( length $name ) { $c->{setf}{$day} = $name }
        else                { delete $c->{setf}{$day} }
    }
    $c->{_dirty} = \%failed;
    return @old;
}

# The core as it goes to disk: no set files in flight, and no bucket carries its sets.
# `v` is the split version (F3): 3 for the first-party shape, 4 for the server-log one.
sub _core_of {
    my ($c) = @_;
    my %core = map { ( $_ => $c->{$_} ) } grep { !/\A_/ } keys %$c;
    $core{v} = _split_version( $c->{v} ) if defined $c->{v} && ( $c->{v} == 1 || $c->{v} == 2 );
    my %days;
    for my $day ( keys %{ $c->{days} || {} } ) {
        my $b = $c->{days}{$day};
        if ( ref $b eq 'HASH' ) { my %nb = %$b; delete @nb{qw(ips cls_ips)}; $b = \%nb }
        $days{$day} = $b;
    }
    $core{days} = \%days;
    return \%core;
}

# The orphan sweep (review F4): it runs only under the exclusive lock (the caller checks:
# a call that does not hold it saves nothing), after the core that is now on disk was
# written, and it removes only files that core names NO LONGER. A file the core names is
# never removed, whatever its age, so a clock that steps forward cannot cost a set. The
# hour's age on an unnamed file stays as a second guard, for what a crashed call left
# (a file whose core never reached the disk). Right after a cache the released code wrote
# was adopted ($LEFTOVERS) the unnamed files are the split core's leftovers, whatever
# their age: the released code ignores them, and nothing can name them again.
sub _sweep_set_files {
    my ($c) = @_;
    return unless $LOCK{held};
    my $dir = _sets_dir();
    return unless -d $dir;
    my %named = map { ( $_ => 1 ) } values %{ $c->{setf} || {} };
    $named{$_} = 1 for map { ref $_ eq 'ARRAY' ? @$_ : () } values %{ ref $c->{trailf} eq 'HASH' ? $c->{trailf} : {} };
    opendir my $dh, $dir or return;
    my @files = grep { /\.(?:set|jsonl)(?:\.\d+)?\z/ && !$named{$_} } readdir $dh;
    closedir $dh;
    for my $f (@files) {
        my $age = time() - ( ( stat "$dir/$f" )[9] // time() );
        unlink "$dir/$f" if $LEFTOVERS || $age > 3600;
    }
    return;
}

# SM941 AV10: THE RENAME HAS TO REACH THE CACHE, AND I NEARLY SHIPPED A COMMENT
# SAYING IT DID NOT HAVE TO.
#
# I wrote - and committed to a comment in _apply_event - that an entry carrying
# the literal string `human` could not survive, because schema_version 3 would
# discard the cache. THAT WAS FALSE, and it was an assertion rather than a
# measurement: the cache gate is `v`, which distinguishes the SERVER-LOG shape
# from the FIRST-PARTY shape (1 and 2) and knows nothing about the class names or
# the counting basis. schema_version is a field in the OUTPUT. Nothing would have
# dropped the cache, and nothing would have errored either.
#
# What would have happened is worse than an error. Every day bucket already in
# the cache holds `cls{human}` and `cls_ips{human}`; every breakdown is derived
# from @CLASSES (SM330), which no longer lists `human`. So that traffic would have
# been dropped from `traffic_classes` and `by_day` while remaining inside `hits` -
# the report would have published a sum that does not add up, in the very release
# whose purpose is a report whose sums add up.
#
# A RENAME, NOT A DISCARD. The old buckets are honest under their own basis: a
# basis-3 `human` count IS the group this release calls `unattributed`, just drawn
# wider (404s and empty-UA requests are inside its `hits`). Dropping them would
# throw away history that `counting_basis` already explains. ADDED rather than
# assigned, in case both keys exist - which cannot happen today, and costs one
# character to survive if it ever does.
#
# Day FILES are not touched: a closed day is immutable and carries its own
# `counting_basis`, so it keeps the name it was counted under. That is SM338
# working, not an omission - and `--recount --apply` is the operator's route to
# rewriting the days the logs still cover under basis 4.
sub _migrate_human_class {
    my ($c) = @_;
    return unless ref $c eq 'HASH';
    for my $b ( values %{ $c->{days} || {} } ) {
        next unless ref $b eq 'HASH';
        if ( defined $b->{cls}{human} ) {
            $b->{cls}{unattributed} += delete $b->{cls}{human};
        }
        if ( ref $b->{cls_ips} eq 'HASH' && ref $b->{cls_ips}{human} eq 'HASH' ) { # SM1643: no autovivified sets
            my $old = delete $b->{cls_ips}{human};
            $b->{cls_ips}{unattributed}{$_} = 1 for keys %$old;
        }
    }
    for my $e ( @{ $c->{events} || [] } ) {
        next unless ref $e eq 'HASH';
        $e->{class} = 'unattributed' if ( $e->{class} // '' ) eq 'human';
    }
    return;
}

sub _save_export_cache {
    my ($c) = @_;
    my $dir = _lz($DOCROOT) . "/cache";
    return unless -d $dir;
    # A call that does not hold the exclusive lock saves nothing (it answered from what
    # was saved; a second writer's files are not its to replace).
    return if $BUSY;
    # SM1643: the changed days' visitor sets first, then the core that names
    # them, then the files the core no longer names.
    my @old = _save_sets($c);
    _save_trails($c);
    _test_pause('before-core-save');
    # SM404: through the checked writer. Not canonical - this file is written on
    # every export and is the largest of the three, so the sort is a cost with
    # no reader: nothing compares it byte for byte, and a repair reads the day
    # files rather than this.
    if ( _write_file_atomic( _cache_path(), encode_json( _core_of($c) ) ) ) {
        $WORK{cache_saves}++;
        $CORE_DIRTY = 0;
        # F2: the files the core on disk no longer names go now and not before: the trail
        # files the flush consumed (_trails_flush leaves them to this point) and the
        # set files this save replaced.
        my $sets = _sets_dir();
        my @gone = ( @old, @{ delete $c->{_unlink} || [] } );
        unlink map { "$sets/$_" } grep { defined($_) && /\A[\w.-]+\z/ } @gone;
        _sweep_set_files($c);
        $LEFTOVERS = 0;
    }
    return;
}

# --- SM213: durable per-day store ------------------------------------------
# The aggregates live long-term as one small JSON file per day under
# lazysite/stats/ (NOT the clearable cache), plus monthly rollups and an index -
# so the data is durable, per-day addressable and downloadable, with no cap to hit
# and nothing for a sysop to configure. The day-buckets in the cache remain the
# working aggregate; this mirrors them to disk. Past days are immutable once closed,
# so a historical file is written once and only today's is refreshed each call.
sub _stats_dir   { return _lz($DOCROOT) . "/stats" }
sub _daily_dir   { return _stats_dir() . '/daily' }
sub _monthly_dir { return _stats_dir() . '/monthly' }

# SM339: CANONICAL, so the durable files are diffable.
#
# `encode_json` orders keys by Perl's hash iteration, which is randomised per
# process - so writing the same content twice produces different bytes. That
# cost nothing while a day file was written once and never rewritten. It costs
# something now: SM343 rewrites a day when it closes and `--recount` rewrites
# it deliberately, so a sysop auditing a repair with `diff` would see every
# line move and have no way to tell a reordering from a change.
#
# Canonical ordering makes these files comparable by anybody, with no tooling -
# which is what a repair somebody has to trust actually requires.
# SM404: ATOMIC IN THE RENAME, NOT IN THE WRITE - which is the half that matters
# when a disk fills.
#
# This checked neither the print nor the close, then renamed. A write that ran
# out of space produced a TRUNCATED temp file, and the rename promoted it over a
# good one - while the function returned 1. The main page-cache writer in the
# processor has had checked print AND checked close since SM020, and a pre-beta
# review praised it for exactly this property; the stats writers never gained it.
#
# It matters most here of all three callers. The durable day files are written
# ONCE and never rewritten - a past day is immutable - so a torn day file is
# permanent, where a torn cache merely rebuilds.
#
# close() is checked separately and is not redundant: a buffered write can
# succeed at print() and fail at the flush that close() performs, which is
# precisely the disk-full case.
sub _write_file_atomic {
    my ( $path, $text ) = @_;
    my $tmp = "$path.$$";
    open my $fh, '>', $tmp or return 0;
    my $ok = print {$fh} $text;
    $ok = 0 unless close $fh;
    unless ($ok) { unlink $tmp; return 0 }
    return 1 if rename $tmp, $path;
    unlink $tmp;
    return 0;
}

sub _write_json_atomic {
    my ( $path, $data ) = @_;
    return _write_file_atomic( $path, JSON::PP->new->canonical->encode($data) );
}

sub _read_json_file {
    my ($path) = @_;
    open my $fh, '<', $path or return undef; # not a store: lazysite/stats rollups, classified apart
    local $/;
    my $j = <$fh>;
    close $fh;
    return eval { JSON::PP::decode_json($j) };
}

# Is a referrer host our own site? Bare host in, www- and case-insensitive,
# and a suffix match so a subdomain counts as internal. Written once because
# three readers asked it and a fourth would have written a fourth copy.
# Month-on-month page views with the delta to the previous month. $basis_set
# is the index's extra: SM338's warning that a month whose counting basis
# CHANGED shows a delta that reads like an audience leaving. The export has no
# basis map and passes none, which is the only difference between the two
# copies this replaces.
sub _month_series {
    my ( $month_pv, $basis_set ) = @_;
    my @mk = sort keys %{$month_pv};
    my @out;
    for my $i ( 0 .. $#mk ) {
        my $prev = $i > 0 ? $month_pv->{ $mk[ $i - 1 ] } : undef;
        my %row  = (
            month           => $mk[$i],
            pageviews       => $month_pv->{ $mk[$i] },
            delta_pageviews => ( defined $prev ? ( $month_pv->{ $mk[$i] } - $prev ) : undef ),
        );
        $row{counting_basis_mixed} =
            ( keys %{ $basis_set->{ $mk[$i] } || {} } > 1 ? JSON::PP::true : JSON::PP::false )
            if $basis_set;
        push @out, \%row;
    }
    return @out;
}

# Fold one day-bucket's per-form outcomes into a running total (SM216-2).
sub _forms_fold {
    my ( $into, $day_forms ) = @_;
    for my $fn ( keys %{ $day_forms || {} } ) {
        my $fb = $day_forms->{$fn};
        $into->{$fn}{stored}      += $fb->{stored}      // 0;
        $into->{$fn}{quarantined} += $fb->{quarantined} // 0;
        $into->{$fn}{blocked}{$_} += $fb->{blocked}{$_} for keys %{ $fb->{blocked} || {} };
    }
    return;
}

sub _ref_is_internal {
    my ( $host, $site_host ) = @_;
    return 0 unless length $site_host;
    return ( lc $host eq lc $site_host || $host =~ /\Q$site_host\E$/i ) ? 1 : 0;
}

# Top-N of a { key => count } hash, descending. NB: never name a lexical $a/$b in
# this scope - it would shadow sort's package vars.
sub _topn {
    my ( $h, $n ) = @_;
    my @k = sort { $h->{$b} <=> $h->{$a} || $a cmp $b } keys %$h;
    @k = @k[ 0 .. $n - 1 ] if @k > $n;
    return [ map { { key => $_, count => $h->{$_} } } @k ];
}

# A compact, sanitised durable rollup for one day from its raw day-bucket.
sub _day_rollup {
    my ( $day, $bucket, $top_n ) = @_;
    my %cls = %{ $bucket->{cls} || {} };

    # PLO-6: identical argument both times, and _basis_of sorts.
    my @basis = _basis_of($bucket);
    return {
        date             => $day,
        pageviews        => ( $bucket->{hits}             // 0 ),
        asset_hits       => ( $bucket->{asset_hits}       // 0 ),    # SM329
        scanner_inferred => ( $bucket->{scanner_inferred} // 0 ),    # SM332
        bot_paced        => ( $bucket->{bot_paced}        // 0 ),    # SM956

        # SM389: generated registries. Reported beside pageviews and NOT folded
        # into them, for the SM329 reason - a sitemap fetch is not a page view,
        # and the figure a sysop reads as "people" must not quietly include
        # crawlers collecting a file the engine generated for them.
        registry_hits => ( $bucket->{registry_hits} // 0 ),
        registry_by   => ( $bucket->{registry_by}   // {} ),

        # SM1203: the app's own page-keeping fetches, beside the views and not in
        # them, for the same reason.
        app_hits => ( $bucket->{app_hits} // 0 ),
        app_by   => ( $bucket->{app_by}   // {} ),

        # SM338: what these numbers mean, carried WITH them. A reader comparing
        # this day to another has to be able to tell whether the comparison is
        # valid, and the answer cannot live in a changelog they would have to
        # know to go and look for.
        # SM341: WHEN this was produced. The index has carried it all along; the
        # day and month payloads carried nothing, so an agent holding a rollup
        # from before an upgrade and one from after could say what changed and
        # not when either was made. That cost a real claim: a partner agent
        # could not establish whether a day file predated their own capture or
        # was created by it, because nothing in the payload said.
        #
        # A timestamp, not provenance. It answers "when was this produced",
        # which is the question being asked, and nothing about authenticity.
        generated => POSIX::strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime ),
        # SM391: which RULESET produced these numbers, beside which BASIS
        # counted them. "the numbers changed" and "the rules changed" are
        # different answers and a reader cannot tell them apart without this.
        classifier_version   => $CLASSIFIER_VERSION,
        counting_basis       => $basis[-1],
        counting_basis_mixed => ( @basis > 1 ? JSON::PP::true : JSON::PP::false ),
        unique_visitors      => scalar keys %{ $bucket->{ips} || {} },
        classes              => { map { ( $_ => ( $cls{$_} // 0 ) ) } @CLASSES },
        top_pages            => _topn( $bucket->{pages} || {}, $top_n ),
        status_codes         => { %{ $bucket->{status} || {} } },
        not_found            => {
            plausible  => _topn( $bucket->{nf_plausible} || {}, $top_n ),
            junk_count => ( $bucket->{nf_junk} // 0 ),
        },
        # SM223: turned away, as distinct from missing.
        auth_refused => _topn( $bucket->{auth_refused} || {}, $top_n ),

        # SM336: SEQUENCE. Aggregates only - a counter on an edge and a bucket
        # in a histogram, never anybody's path. `dwell` deliberately has no
        # entry for the last page of a session: it has no successor and
        # therefore no dwell, which is correct rather than missing.
        sessions => ( $bucket->{sessions} // 0 ),
        journeys => {
            transitions    => _topn( $bucket->{transitions} || {}, $top_n ),
            entry          => _topn( $bucket->{entry}       || {}, $top_n ),
            exit           => _topn( $bucket->{exit}        || {}, $top_n ),
            depth          => { %{ $bucket->{depth} || {} } },
            dwell          => { %{ $bucket->{dwell} || {} } },
            landing        => _topn( $bucket->{landing} || {}, $top_n ),
            not_found_from => _topn( $bucket->{nf_from} || {}, $top_n ),
        },
        # SM336 item 6. `unknown` is a real answer - a request with no
        # user-agent is not a desktop - so it is reported rather than folded
        # into the largest bucket.
        devices => { %{ $bucket->{device} || {} } },

        # SM336 item 7. Absent entirely on a site that has not turned it on,
        # rather than present and empty: an empty list reads as "nobody
        # searched", and the truthful answer is "nobody was asked".
        ( ( $bucket->{sq} && %{ $bucket->{sq} } )
            ? ( search_terms => _topn( $bucket->{sq}, $SEARCH_TERM_TOPN ) )
            : ()
        ),

        referrers => {
            direct   => ( $bucket->{ref_direct}   // 0 ),
            internal => ( $bucket->{ref_internal} // 0 ),
            external => _topn( $bucket->{ref_ext} || {}, $top_n ),
        },
        # SM216-2: per-form delivery outcomes - stored vs quarantined vs blocked
        # (by reason). Counts only; form names + reason codes, no submission data.
        forms => ( $bucket->{forms} || {} ),
    };
}

# A month's durable rollup: union the daily visitor sets (accurate within a salt
# period) and sum the rest, across the days that fall in the month.
sub _month_rollup {
    my ( $mon, $days, $top_n ) = @_;
    my ( %cls, %pages, %ips, %status, %nf_pl, %forms );
    my %auth_ref;      # SM223
    my ( $pv, $ndays, $nf_junk, $asset_pv, $inferred, $paced ) = ( 0, 0, 0, 0, 0, 0 );
    my $app_pv = 0;    # SM1203
    my %bases;         # SM338
    for my $day ( grep { index( $_, $mon ) == 0 } keys %$days ) {
        my $b = $days->{$day};
        $ndays++;
        $pv       += ( $b->{hits}             // 0 );
        $asset_pv += ( $b->{asset_hits}       // 0 );    # SM329
        $inferred += ( $b->{scanner_inferred} // 0 );    # SM332
        $paced    += ( $b->{bot_paced}        // 0 );    # SM956
        $app_pv   += ( $b->{app_hits}         // 0 );    # SM1203
        $bases{$_} = 1 for _basis_of($b);                # SM338
        $nf_junk      += ( $b->{nf_junk} // 0 );
        $cls{$_}      += $b->{cls}{$_}          for keys %{ $b->{cls}          || {} };
        $pages{$_}    += $b->{pages}{$_}        for keys %{ $b->{pages}        || {} };
        $status{$_}   += $b->{status}{$_}       for keys %{ $b->{status}       || {} };
        $nf_pl{$_}    += $b->{nf_plausible}{$_} for keys %{ $b->{nf_plausible} || {} };
        $auth_ref{$_} += $b->{auth_refused}{$_} for keys %{ $b->{auth_refused} || {} };
        $ips{$_} = 1 for keys %{ $b->{ips} || {} };
        _forms_fold( \%forms, $b->{forms} );             # SM216-2
    }
    return {
        month => $mon,
        days  => $ndays,
        # SM329: pageviews is PAGES. Assets are reported separately rather than
        # folded in, so a reader can see both and the exclusion is checkable.
        pageviews        => $pv,
        asset_hits       => $asset_pv,
        scanner_inferred => $inferred,
        bot_paced        => $paced,
        ( $app_pv ? ( app_hits => $app_pv ) : () ),    # SM1203

        # SM338: a MONTH is where this bites hardest. The current month is
        # refreshed on every call, so in the month an instance upgrades it sums
        # days counted one way and days counted the other into a single total
        # - and that total is not wrong so much as not a measurement of
        # anything. It has to be able to say so.
        generated            => POSIX::strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime ),   # SM341
        classifier_version   => $CLASSIFIER_VERSION,                               # SM391
        counting_basis       => ( sort { $a <=> $b } keys %bases )[-1] // 1,
        counting_basis_mixed => (
            keys %bases > 1 ? JSON::PP::true : JSON::PP::false
        ),
        unique_visitors => scalar keys %ips,
        classes         => { map { ( $_ => ( $cls{$_} // 0 ) ) } @CLASSES },
        top_pages       => _topn( \%pages, $top_n ),
        status_codes    => \%status,
        not_found    => { plausible => _topn( \%nf_pl, $top_n ), junk_count => $nf_junk },
        auth_refused => _topn( \%auth_ref, $top_n ), # SM223
        forms        => \%forms,                     # SM216-2: per-form delivery outcomes
    };
}

sub _persist_durable {
    my ( $cache, $cfg ) = @_;
    my $days = $cache->{days} || {};
    return unless %$days;
    my $top_n      = ( $cfg->{top_n} || 15 ) + 0;
    my $today      = _day_str( time() );
    my ($this_mon) = $today =~ /^(\d{4}-\d{2})/;

    for my $d ( _stats_dir(), _daily_dir(), _monthly_dir() ) { -d $d or mkdir $d }
    return unless -d _daily_dir() && -d _monthly_dir();
    my $quiet = ( !$CORE_DIRTY && !$INGEST{lines} ) ? 1 : 0; # SM1643: nothing was read or closed by this call

    # SM343: A CLOSED DAY IS WRITTEN ONCE MORE, AFTER IT CLOSES.
    #
    # This was "today refreshed every call; a closed day written once", and both
    # halves are individually reasonable. Together they meant a file created at
    # 14:00 on Tuesday WAS Tuesday's permanent record: by the time anyone called
    # again, Tuesday was no longer today and its file already existed, so
    # Tuesday's evening never reached it.
    #
    # A day file was therefore complete only if nobody looked at the statistics
    # that day. Measured in the field: 2026-08-16 was frozen at 19:23 with 838
    # scanner hits absent, because a field-validation agent read the store during
    # that day. Reading the statistics damaged the statistics.
    #
    # The fix is one extra write per day, ever. A day that has closed is written
    # again the first time it is seen closed - at which point its bucket holds
    # the whole day - and then marked final so it is not rewritten on every
    # subsequent call.
    $cache->{final} ||= {};

    # F1b: WHAT THIS CALL WILL WRITE IS DECIDED, AND ITS SETS READ, BEFORE ANYTHING IS
    # WRITTEN. A set file that cannot be read whole stops the call here with an error
    # and no day or month file has been written from half the sets.
    my @write_days = grep {
        my $path = _daily_dir() . "/$_.json";
        !-f $path || $_ ge $today || !$cache->{final}{$_};
    } keys %$days;
    my %months;
    for my $day ( keys %$days ) {
        my ($m) = $day =~ /^(\d{4}-\d{2})/;
        $months{$m} = 1 if defined $m;
    }
    my @write_mons = grep {
        my $path = _monthly_dir() . "/$_.json";
        ( $_ eq $this_mon || !-f $path ) && !( $quiet && -f $path );
    } keys %months;
    _ensure_sets( $cache, @write_days, map { my $m = $_; grep { index( $_, $m ) == 0 } keys %$days } @write_mons );

    for my $day ( keys %$days ) {
        my $path   = _daily_dir() . "/$day.json";
        my $closed = ( $day lt $today ) ? 1 : 0;

        my $write =
            !-f $path                ? 'absent'
            : !$closed               ? 'today'
            : !$cache->{final}{$day} ? 'closing'
            :                          '';
        next unless $write;

        _write_json_atomic( $path, _day_rollup( $day, $days->{$day}, $top_n ) );
        $WORK{day_files_written}++;    # SM342
        if ( $closed && !$cache->{final}{$day} ) { $cache->{final}{$day} = 1; $CORE_DIRTY = 1 }
    }

    # The marker is transient working state and follows the retention prune
    # below, so it cannot grow without bound: a day dropped from the buckets
    # loses its marker with it, and would be rewritten once if it ever came back.
    if ( my @gone = grep { !exists $days->{$_} } keys %{ $cache->{final} } ) {
        delete @{ $cache->{final} }{@gone};
        $CORE_DIRTY = 1;
    }

    # Months present in the data; current month refreshed, closed months once.
    #
    # SM1643: "refreshed" means REWRITTEN WHEN IT COULD HAVE CHANGED. A month's rollup
    # unions every day's visitor set in the month, so rewriting it on a call that
    # read nothing and closed nothing cost one read of every set file of the month
    # (600,000 visitor tokens on the filing's log) to write the same figures under a
    # new `generated`. A call that changed nothing leaves a month file that is there.
    for my $mon (@write_mons) {
        my $path = _monthly_dir() . "/$mon.json";
        _write_json_atomic( $path, _month_rollup( $mon, $days, $top_n ) );
    }

    # Index: the days list + a light month-on-month series (pageviews + deltas),
    # regenerated each call (cheap; no visitor-set union needed here).
    my @dk       = sort keys %$days;
    my @days_idx = map {
        my $b = $days->{$_};
        # SM330: EVERY class, derived from the list rather than hand-written.
        #
        # This enumerated human/ai/bot/noise and omitted `scanner`, which is the
        # LARGEST class on a public site - 71.7% of events on edge, against 17.2%
        # human. So the index, which is what a reader sees first, showed a
        # breakdown whose parts summed to a small fraction of the traffic and
        # gave no hint that anything was missing.
        #
        # The full-day view already reported all five. Two hand-maintained lists
        # of one fact, and the shorter one was the one on the front page.
        #
        # Derived from @CLASSES so a sixth class cannot be added and silently
        # left out of this view again.
        { date => $_,
            pageviews      => ( $b->{hits}       // 0 ),
            asset_hits     => ( $b->{asset_hits} // 0 ),    # SM329
            counting_basis => ( _basis_of($b) )[-1],        # SM338
            map { ( $_ => ( $b->{cls}{$_} // 0 ) ) } @CLASSES
        }
    } @dk;
    my ( %month_pv, %month_basis_set );
    for my $day (@dk) {
        my ($m) = $day =~ /^(\d{4}-\d{2})/;
        $month_pv{$m} += $days->{$day}{hits} // 0;
        $month_basis_set{$m}{$_} = 1 for _basis_of( $days->{$day} );    # SM338
    }
    # SM338: the DELTA is the number that misleads. In the month an instance
    # upgrades, a fall of a third is the counting changing and reads exactly
    # like an audience leaving - and this series is the first thing anybody
    # looks at, so the index carries the basis column the export does not.
    my @months_idx = _month_series( \%month_pv, \%month_basis_set );
    _write_json_atomic( _stats_dir() . '/index.json', {
            ok        => JSON::PP::true,
            generated => POSIX::strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime ),
            data_from => $dk[0],
            data_to   => $dk[-1],
            days      => \@days_idx,
            months    => \@months_idx,
            notes => 'Durable per-day aggregates; IP-anonymised, no per-visitor records or paths.',
    } );
    return;
}

sub _read_daily {
    my ($day) = @_;
    return { ok => JSON::PP::false, error => 'Bad day (want YYYY-MM-DD).' }
        unless defined $day && $day =~ /^\d{4}-\d{2}-\d{2}$/;
    my $r = _read_json_file( _daily_dir() . "/$day.json" );
    return defined $r ? { ok => JSON::PP::true, day => $r } : undef;
}

sub _read_monthly {
    my ($mon) = @_;
    return { ok => JSON::PP::false, error => 'Bad month (want YYYY-MM).' }
        unless defined $mon && $mon =~ /^\d{4}-\d{2}$/;
    my $r = _read_json_file( _monthly_dir() . "/$mon.json" );
    return defined $r ? { ok => JSON::PP::true, month => $r } : undef;
}

sub _read_stats_index {
    my $r = _read_json_file( _stats_dir() . '/index.json' );
    return { ok => JSON::PP::false, error => 'No stats index yet.' } unless $r;

    # SM394: which days have trails, so a caller can discover them rather than
    # guess at dates. Read from the DIRECTORY and not from the index file: trail
    # files expire on their own schedule, so an index entry would outlive the
    # file it names and send callers after days that are gone.
    $r->{trail_days} = _trail_days();
    return $r;
}

sub _trail_days {
    # SM1524: --describe lists these days and must answer where no lib sits
    # beside the script (the BEGIN comment's promise), so a resolver that cannot
    # be loaded means no days are offered - the answer a site with no trails
    # directory gives. Only the lookup of the directory is guarded.
    my $dir = eval { _trails_dir() };
    return [] unless defined $dir && -d $dir;
    my @d;
    if ( opendir my $dh, $dir ) {
        @d = sort map { /\A(\d{4}-\d{2}-\d{2})\.json\z/ ? $1 : () } readdir $dh;
        closedir $dh;
    }
    return \@d;
}

# SM399: the sysop-facing view of one day's trails.
#
# IT SHOWS ONLY WHAT TRAILS UNIQUELY ANSWER. Entry pages, exit pages and depth
# are already on the Stats page, computed by SM363 from the aggregates over
# every visit. Recomputing them here would put a SECOND set of the same figures
# on the same page, scoped differently - trails are capped at 2000 visits a day
# and expire after 30 - so the two would disagree on a busy site and an operator
# would have no way to tell which was wrong. One number, from the place that has
# all the data.
#
# What is left is the thing no aggregate can produce: the ORDER. A transition
# count says 100 people went from /pricing to /contact; only the sequence says
# whether they arrived at /pricing first or reached it after reading three other
# pages, and those are different stories about the same edge.
#
# THE JOURNEY COUNT IS OVER THE WHOLE FILE, NOT THE SAMPLE. _read_trails caps
# what it returns, and counting journeys from a capped 200 of a 2000-visit day
# would produce a figure that looks like the day and is not one.
sub _trails_view {
    my ($day) = @_;
    return { ok => JSON::PP::false, error => 'Bad day (want YYYY-MM-DD).' }
        unless defined $day && $day =~ /^\d{4}-\d{2}-\d{2}$/;

    my $doc = _read_json_file( _trails_dir() . "/$day.json" )
        or return {
        ok    => JSON::PP::false,
        error => "No trails for $day - never recorded, or expired.",
        };

    my @all = ref $doc->{trails} eq 'ARRAY' ? @{ $doc->{trails} } : ();
    my %journey;
    for my $t (@all) {

        # Capped in WIDTH so one crawl-shaped visit cannot produce a key the
        # width of the page, and counted whole so two visits that took the same
        # route land on the same row - which is the entire point.
        my @p = map { $_->{p} // '' } @{ $t->{steps} || [] };
        @p = ( @p[ 0 .. 7 ], '...' ) if @p > 9;
        $journey{ join ' > ', @p }++ if @p;
    }

    my $capped = _read_trails($day);
    return {
        ok             => JSON::PP::true,
        date           => $day,
        retention_days => $doc->{retention_days},
        visits         => scalar @all,
        journeys       => _topn( \%journey, 15 ),

        # Said explicitly: the journeys count the whole day, the list below is a
        # sample of it. A reader must never have to work that out.
        summary_covers => scalar @all,
        returned  => ( ref $capped eq 'HASH' ? $capped->{returned}  : 0 ),
        truncated => ( ref $capped eq 'HASH' ? $capped->{truncated} : JSON::PP::false ),
        trails    => ( ref $capped eq 'HASH' ? $capped->{trails}    : [] ),
    };
}

# SM394: one day's recorded trails, for the caller that cannot read the disk.
#
# SM393 recorded the trails and nothing could read them: the agent that asked
# for them has no host access and sees only what this export returns, so the
# data accumulated for nobody. This is the read side.
#
# THE RESPONSE CAP IS DECLARED. The file holds up to $TRAIL_VISITOR_CAP visits
# and handing all of them back in one body is a payload nobody asked for - but a
# truncated list that looks complete is worse than a short one, so the reply
# always states how many visits the day HOLDS as well as how many it returned.
sub _read_trails {
    my ($day) = @_;
    return { ok => JSON::PP::false, error => 'Bad day (want YYYY-MM-DD).' }
        unless defined $day && $day =~ /^\d{4}-\d{2}-\d{2}$/;

    # Its own answer rather than a fallthrough to the generic "No stats for that
    # day/month yet", which is wrong twice over here: trails are neither, and a
    # day whose trails have EXPIRED is a different thing from one that was never
    # recorded. The reply points at the index rather than leaving the caller to
    # guess which it was.
    my $r = _read_json_file( _trails_dir() . "/$day.json" )
        or return {
        ok    => JSON::PP::false,
        error => "No trails for $day - never recorded, or expired. "
            . "The index lists the days that have them, as trail_days.",
        };
    my @t         = ref $r->{trails} eq 'ARRAY' ? @{ $r->{trails} } : ();
    my $total     = scalar @t;
    my $truncated = $total > $TRAIL_RESPONSE_CAP;
    @t = @t[ 0 .. $TRAIL_RESPONSE_CAP - 1 ] if $truncated;

    return {
        ok             => JSON::PP::true,
        date           => $r->{date} // $day,
        retention_days => $r->{retention_days},
        visits         => $total,
        returned       => scalar @t,
        truncated      => $truncated ? JSON::PP::true : JSON::PP::false,
        trails         => \@t,
    };
}

# SM213: two-pass tally of a parsed batch into the day-buckets, shared by both
# ingesters. Pass 1 flags every visitor token that hit a probe path as a scanner
# FOR THE WINDOW - persisted in the cache (salt-obsoleting; transient working
# state, never written to a durable day file). Pass 2 counts, reclassing ALL of a
# scanner token's events to 'scanner' (so a referrer-spoofer's homepage hit is
# pulled out of the human/referrer buckets, not just its probe). 404s split into
# plausible (a human hit a missing page - kept by path, bounded) vs junk (a
# scanner chorus - counted only). A record: {day,path,status,class,token,ref,t}.
# The day-bucket shape, in one place. It was written out twice - here and in the
# form-event ingester, which creates a bucket for a day with blocks but no page
# traffic - and a field added to one was a field missing from the other. Same
# shape as SM330's class list: one fact, two hand-maintained copies.
sub _new_day_bucket {
    return {
        cls              => {}, ips     => {}, hits         => 0, pages      => {},
        status           => {}, ref_ext => {}, ref_internal => 0, ref_direct => 0,
        nf_plausible     => {}, nf_junk => 0,  auth_refused => {},
        asset_hits       => 0,    # SM329
        scanner_inferred => 0,    # SM332
        bot_paced        => 0,    # SM956

        # SM389: generated registries (sitemap.xml, the feeds). Their own
        # counters and NOT part of hits: a crawler fetching a sitemap is not a
        # page view, and folding it into one would inflate exactly the figure an
        # operator reads as "people". Recorded because it is real traffic that
        # was previously invisible - the one served path that logged nothing.
        registry_hits => 0,
        registry_by   => {},

        # SM1203: the installed app's keeping fetches (X-Lazysite-App: keep).
        app_hits => 0,
        app_by   => {},

        # SM335: the manager Stats page reports these two and the durable
        # rollup did not, which is one of the reasons the page carried its own
        # counting implementation. Tracked here so there is one counter, not two.
        bytes   => 0,
        cls_ips => {},

        # SM336: SEQUENCE. Everything above is a marginal count - nothing pairs
        # one dimension with another and nothing records order, so the question
        # a site owner asks first (how do people move through my site, and where
        # do they give up) was answerable only from a rolling sample, and never
        # for any period already past.
        #
        # All of these are aggregates. A hundred visitors going / -> /products
        # -> /contact is one counter of 100 on each edge, NOT a hundred stored
        # journeys: it reconstructs a flow without retaining anybody's path.
        transitions => {},    # "from>to" -> count
        entry       => {},    # first page of a session
        exit        => {},    # last page - the most actionable field there is
        depth       => {},    # 1 / 2 / 3 / 4-6 / 7+
        dwell       => {},    # under_10s / 10_30s / 30_120s / over_120s
        landing     => {},    # "referrer-host>landing-path"
        nf_from     => {},    # "missing-path>internal-referrer"
        sessions    => 0,

        # SM338: which counting basis this day's numbers were built under. A
        # SET, not a scalar, because the day an instance upgrades genuinely has
        # events tallied under both - and a day that is half one basis and half
        # the other must be able to say so rather than pick.
        basis => {},
    };
}

# SM340: one event's contribution to a day bucket, applied with $sign = +1 or
# reversed with $sign = -1.
#
# It exists because the cache fix creates a case that could not arise while the
# cache was discarded: a token promoted to scanner in a LATER batch, whose
# earlier requests are already counted under `human`. While every call re-read
# the whole log, that reclassification happened by brute force and nobody had to
# think about it. With the cache honoured, the earlier events are already in the
# bucket and the promotion has to reach back - so the counting has to be
# reversible, and the only safe way to reverse it is to run the same code
# backwards rather than a second copy written to match.
#
# Class-INDEPENDENT effects stay at the call site: the visitor set, which a
# reclassification does not change, and the day's basis marker.
sub _apply_event {
    my ( $b, $r, $cls, $sign, $site_host, $inferred, $nf_cap, $is_asset ) = @_;
    my $st = $r->{status} // 0;

    $b->{cls}{$cls} += $sign;
    delete $b->{cls}{$cls} if ( $b->{cls}{$cls} // 0 ) <= 0;

    $b->{scanner_inferred} += $sign if $cls eq 'scanner' && $inferred;
    $b->{bot_paced}        += $sign if $cls eq 'bot'     && $inferred;    # SM956

    if ( $st == 404 ) {
        if ( $cls eq 'unattributed' ) {
            # The cap governs GROWTH only. A reversal must always be allowed
            # through, or a capped map could never shrink and the map would
            # keep a path whose count had gone to nothing.
            if ( $sign < 0 || keys %{ $b->{nf_plausible} } < $nf_cap ) {
                $b->{nf_plausible}{ $r->{path} } += $sign;
                delete $b->{nf_plausible}{ $r->{path} }
                    if ( $b->{nf_plausible}{ $r->{path} } // 0 ) <= 0;
            }
        }
        else { $b->{nf_junk} += $sign }
    }

    return unless $cls eq 'unattributed';

    # SM941 AV2: THREE OUTCOMES, AND THEY SUM TO THE CLASS.
    #
    # This used to be two: successful assets to `asset_hits`, EVERYTHING ELSE to
    # `hits` - which put every 404 in the visit count. Measured on a live site:
    # 8,023 of 15,979 reported "human visits" were 404s, so half the headline was
    # requests for pages that do not exist. And an asset 404 went to `hits` too,
    # because the old branch required `$st < 400` to reach asset_hits at all.
    #
    #   error_hits  anything >= 400. Not a visit: nobody read a page.
    #   asset_hits  a successful asset fetch. A real request, not a page view -
    #               counting it made the two reported totals differ by 2,870 with
    #               no field in the report to reconcile them.
    #   hits        a successful PAGE view. What a site owner means by a visit.
    #
    # cls{unattributed} == hits + asset_hits + error_hits, by construction, and
    # the report publishes all three so the identity is checkable from the output
    # rather than taken on trust. That is the whole of what was missing.
    #
    # NOTE `no_agent` NEVER REACHES HERE - the return above sees to it - so the
    # 4,227 empty-UA requests leave the visit counters by construction rather than
    # by a second rule that subtracts them.
    #
    # PLO-5: the caller may already have asked, for the same path string.
    $is_asset = _is_asset( $r->{path} ) unless defined $is_asset;
    if    ( $st >= 400 ) { $b->{error_hits} += $sign }
    elsif ($is_asset)    { $b->{asset_hits} += $sign }
    else                 { $b->{hits}       += $sign }

    # SM336 item 6: device, on PAGE views only. Counting an asset would report
    # the device that fetched a stylesheet, which is the same device that
    # fetched the page and would multiply every visit by however many files its
    # layout happens to load. Same reasoning as SM329.
    if ( !$is_asset && $st < 400 ) {
        my $dev = $r->{device} // 'unknown';
        $b->{device}{$dev} += $sign;
        delete $b->{device}{$dev} if ( $b->{device}{$dev} // 0 ) <= 0;
    }

    # SM336 item 7: a search term, counted behind a floor.
    #
    # THE WORDS ARE NOT WRITTEN DOWN UNTIL THE FLOOR IS REACHED. `sq_seen` holds
    # a hash of the term against its count and is what persists between calls;
    # the term itself only enters `sq` once that count reaches the floor, and
    # leaves again if a reversal takes it back below. So a term one visitor
    # typed once exists on disk as twelve hex characters and nothing else.
    #
    # Reversible, because SM339's recount replays every event with sign -1 and a
    # tally that cannot be undone would make a repair produce a different answer
    # from the ingest it repairs. The raw term is available on the way down as
    # well as the way up, since it rides on the event rather than the bucket.
    #
    # SM541: a ring replay (the reach-back) carries only the HASH, `term_h` -
    # the words are never written to the ring. The term for the sq map is then
    # recovered from sq itself, where it can only be if the floor was reached;
    # below the floor there is nothing on disk to take it out of.
    my $term = $r->{term};
    my $h =
        defined $term && length $term ? _visitor_token($term)
        : defined $r->{term_h}        ? $r->{term_h}
        :                               undef;
    if ( defined $h && length $h && !$is_asset ) {
        $b->{sq_seen}{$h} += $sign;
        my $n = $b->{sq_seen}{$h} // 0;
        if     ( $n <= 0 ) { delete $b->{sq_seen}{$h} }
        unless ( defined $term && length $term ) {
            ($term) = grep { _visitor_token($_) eq $h } keys %{ $b->{sq} || {} };
        }
        if ( defined $term && length $term ) {
            if ( $n >= $SEARCH_TERM_FLOOR ) { $b->{sq}{$term} = $n }
            else                            { delete $b->{sq}{$term} }
        }
    }

    $b->{status}{$st} += $sign;
    delete $b->{status}{$st} if ( $b->{status}{$st} // 0 ) <= 0;

    if ( $st < 400
        && !$is_asset
        && $r->{path} !~ $NOT_A_PAGE_RE )
    {
        $b->{pages}{ $r->{path} } += $sign;
        delete $b->{pages}{ $r->{path} } if ( $b->{pages}{ $r->{path} } // 0 ) <= 0;
    }

    my $ref = $r->{ref} // '';
    if    ( !length $ref || $ref eq '-' ) { $b->{ref_direct} += $sign }
    elsif ( $ref =~ m{^\S+?://([^/\s]+)} ) {
        ( my $rh = $1 ) =~ s/^www\.//i;
        if ( _ref_is_internal( $rh, $site_host ) ) {
            $b->{ref_internal} += $sign;
        }
        elsif ( !_ref_is_spam($rh) ) {
            $b->{ref_ext}{$rh} += $sign;
            delete $b->{ref_ext}{$rh} if ( $b->{ref_ext}{$rh} // 0 ) <= 0;
        }
    }
    return;
}

# SM336: fold a finished session into its day.
#
# One place, called from both the point where a gap starts a new session and the
# sweep that closes sessions nothing has touched. Two callers writing this
# separately is how the two would come to disagree about what a session IS.
# SM336: close every visit that has gone quiet.
#
# A session's exit page is otherwise recorded only when that visitor comes BACK,
# so the last visit of every day would be missing from `exit` and `depth` for
# ever - the most actionable field silently excluding the most recent traffic.
#
# Thirty minutes of silence ends a visit whether or not anything else has
# happened, so the boundary is measured against the clock and not against the
# batch.
sub _close_stale_sessions {
    my ($cache) = @_;
    return unless ref $cache->{sess} eq 'HASH';
    my $stale = time() - $SESSION_GAP;
    for my $tok ( keys %{ $cache->{sess} } ) {
        _close_session( $cache, $tok, 500 )
            if ( $cache->{sess}{$tok}{t} // 0 ) < $stale;
    }
    return;
}

# SM336: place one page view in a session, and record what that reveals.
#
# The session state is per token and lives in the export cache beside SM213's
# scanner map - transient working state, salt-obsoleting, never written into a
# durable day file. What reaches the day file is only ever an AGGREGATE: a
# counter on an edge, a bucket in a histogram. No visitor's path is stored.
sub _sessionise {
    my ( $cache, $r, $tok, $b, $site_host, $cap ) = @_;
    $cache->{sess} ||= {};
    my $now  = $r->{t} // 0;
    my $path = $r->{path};
    my $s    = $cache->{sess}{$tok};

    # A gap, or a day boundary, ends the visit. The day boundary matters
    # independently: a session straddling midnight would otherwise fold its exit
    # page into the wrong day, and the durable store is per-day.
    if ( $s && ( $now - ( $s->{t} // 0 ) > $SESSION_GAP || $s->{day} ne $r->{day} ) ) {
        _close_session( $cache, $tok, $cap );
        $s = undef;
    }

    unless ($s) {
        # A new visit. The referrer that STARTED it is the one worth pairing
        # with the landing page; a referrer on a later page is on-site
        # navigation and says nothing about where the visitor came from.
        my $ref_host = '';
        if ( length( $r->{ref} // '' ) && $r->{ref} ne '-' ) {
            if ( my ($h) = ( $r->{ref} =~ m{^\S+?://([^/\s]+)} ) ) {
                ( my $bare = $h ) =~ s/^www\.//i;
                my $internal = _ref_is_internal( $bare, $site_host );
                $ref_host = $bare if !$internal && !_ref_is_spam($bare);
            }
        }
        $cache->{sess}{$tok} = {
            day      => $r->{day},
            t        => $now,
            first    => $path,
            last     => $path,
            n        => 1,
            ref_host => $ref_host,
            # SM393: the ordered trail. See _trail_record for why this is
            # stored where every other sequence fact here is an aggregate.
            steps => [ { p => $path, t => $now, c => ( $r->{class} // '' ) } ],
        };

        # Bounded like every other per-token map here. A sweep arriving under
        # many tokens must not grow the cache without limit; the set
        # self-obsoletes on a salt roll in any case.
        $cache->{sess} = {} if keys %{ $cache->{sess} } > 20_000;
        return;
    }

    # A step within the visit. The transition is the trail question answered as
    # an aggregate, and the dwell belongs to the page being LEFT.
    if ( defined $s->{last} && $s->{last} ne $path ) {
        $b->{transitions}{"$s->{last}>$path"}++
            if keys %{ $b->{transitions} } < $cap;
        $s->{n}++;
    }
    $b->{dwell}{ _dwell_bucket( $now - ( $s->{t} // $now ) ) }++;

    # SM393: capped per visitor. A trail longer than this is a crawl, and the
    # shape of a crawl is already answered by the class - keeping 200 steps of
    # it would cost the store without telling anyone anything.
    push @{ $s->{steps} }, { p => $path, t => $now, c => ( $r->{class} // '' ) }
        if @{ $s->{steps} || [] } < $TRAIL_STEP_CAP;

    $s->{last} = $path;
    $s->{t}    = $now;
    return;
}

# ---------------------------------------------------------------------------
# SM393: TRAILS - the ordered sequence, recorded rather than reconstructed.
#
# THIS REVERSES A STATED DESIGN CHOICE, and it should be read as a reversal
# rather than an addition. The comment on the day bucket says of the sequence
# aggregates: "A hundred visitors going / -> /products -> /contact is one
# counter of 100 on each edge, NOT a hundred stored journeys: it reconstructs a
# flow without retaining anybody's path." That was a deliberate and defensible
# position and it is being changed on purpose.
#
# WHY. Aggregates can be recomputed from retained logs whenever the analysis
# improves - that is what SM338's basis stamp manages. ORDER cannot. Once the
# event ring rolls, "this visitor read pricing, then case studies, then left
# from contact" is unreconstructable from any rollup, for ever.
#
# And the ring is smaller than it looks, in the wrong direction: retention is a
# function of VOLUME, not time. Measured on edge at 8 events/hour it spans 26
# days; at 200/hour about 24 hours; at 1000/hour about 5 hours. So the busiest
# sites - the ones with real visitors - keep the LEAST history, and anyone
# judging the window from a quiet instance concludes it is generous.
#
# WHY NOW rather than at beta: beta is when sites get real visitors. Recording
# that starts at beta means the launch month - the period an operator most wants
# to understand - is the month with no sequence data.
#
# WHAT KEEPS THIS INSIDE THE NO-TRACKER COMMITMENT: the visitor token is already
# computed, already keyed to a rotating daily salt, and retains nothing
# identifying. What is new is the ORDER, which is the most person-adjacent thing
# the platform holds even pseudonymously - so it is capped, and it EXPIRES.
# A stated retention is easier to defend than an unstated one, and the deletion
# ships with the recording rather than after it.

sub _trails_dir { return _lz($DOCROOT) . "/stats/trails" }

sub _trails_enabled {
    my ($cfg) = @_;
    my $v = $cfg->{trails};
    return 1 unless defined $v && length $v;    # on by default
    return ( lc $v eq 'off' || lc $v eq 'false' || $v eq '0' ) ? 0 : 1;
}

sub _trail_retention_days {
    my ($cfg) = @_;
    my $d = ( $cfg->{trails_retention_days} || $TRAIL_RETENTION_DEFAULT ) + 0;
    $d = $TRAIL_RETENTION_DEFAULT if $d < 1;
    return $d;
}

# Hold a completed visit in the cache. Written to its day file at the end of the
# run, so a visit is one record rather than one append per step.
sub _trail_record {
    my ( $cache, $s ) = @_;
    return unless ref $s eq 'HASH' && $s->{day};
    my $steps = $s->{steps} || [];
    return unless @$steps;

    my $day = $cache->{trails}{ $s->{day} } ||= [];
    return if @$day >= $TRAIL_VISITOR_CAP;

    # The gap belongs to the step being LEFT, which is what separates reading
    # from scanning - and is what distinguishes a person from an agent when the
    # user-agent does not.
    my @out;
    for my $i ( 0 .. $#$steps ) {
        my $gap
            = $i < $#$steps
            ? ( $steps->[ $i + 1 ]{t} - $steps->[$i]{t} )
            : undef;
        push @out,
            {
            p => $steps->[$i]{p},
            c => $steps->[$i]{c},
            ( defined $gap ? ( gap => $gap ) : () ),
            };
    }

    # Distinct pages, so a reload is not another page. Built with a plain loop
    # rather than a map into an anonymous hash, which the critic profile reads
    # as a map in void context.
    my %distinct;
    $distinct{ $_->{p} } = 1 for @$steps;

    push @$day, {
        entry => $s->{first},
        exit  => $s->{last},
        depth => scalar( keys %distinct ),
        steps => \@out,
    };
    return;
}

# Write the collected trails to their day files, and expire old ones.
#
# THE DELETION SHIPS WITH THE RECORDING. A retention that arrives later is a
# retention nobody has, and this is the most person-adjacent data the platform
# holds - capped, pseudonymous, and now finite.
sub _trails_flush {
    my ( $cache, $cfg ) = @_;
    my $dir = _trails_dir();

    my $keep = _trail_retention_days($cfg);

    # EXPIRY RUNS FIRST, AND UNCONDITIONALLY. It used to sit at the end, below
    # the "nothing new to write" return - so a site whose traffic stopped, or
    # one that switched trails off, kept everything it had ever recorded for
    # ever. A retention that only runs when there is fresh data to write is not
    # a retention. Today's file is never past the cutoff, so expiring before
    # writing is safe.
    _trails_expire( $dir, $keep );

    unless ( _trails_enabled($cfg) ) {
        if ( exists $cache->{trails} || exists $cache->{trailf} ) {
            _unlink_trail_files($cache);
            delete @{$cache}{qw(trails trailf)};
            $CORE_DIRTY = 1;
        }
        return;
    }
    my %pending = map { ( $_ => 1 ) }
        ( ref $cache->{trails} eq 'HASH' ? keys %{ $cache->{trails} } : () ),
        ( ref $cache->{trailf} eq 'HASH' ? keys %{ $cache->{trailf} } : () );
    return unless %pending;

    # Plain mkdir per level, as _ensure_dirs does: File::Path is not loaded
    # here, and make_path inside an eval fails silently and takes the trails
    # with it.
    for my $d ( _stats_dir(), $dir ) { -d $d or mkdir $d }
    return unless -d $dir;

    my $enc = JSON::PP->new->canonical;
    for my $day ( sort keys %pending ) {
        my $rows = ( ref $cache->{trails} eq 'HASH' && $cache->{trails}{$day} ) || [];

        # SM1643: the visits that closed in the earlier steps of this read wait in
        # trail files, one JSON row a line, already in the form they are written in
        # (_save_trails); they are older than the rows held in memory.
        my @filed = @{ $cache->{_filed}{$day} || [] }; # read by _trails_preload, before anything was written
        next unless @filed || @$rows;
        my $f = "$dir/$day.json";

        # Append to the day rather than replace it: an export runs many times a
        # day and each sees only the visits that closed since the last one.
        my $existing = [];
        if ( open my $rh, '<', $f ) {
            local $/;
            my $doc = eval { JSON::PP::decode_json( <$rh> // '{}' ) };
            close $rh;
            $existing = $doc->{trails} if ref $doc eq 'HASH' && ref $doc->{trails} eq 'ARRAY';
        }
        # SM917, AND THIS ONE LOSES DATA rather than merely reporting nothing.
        #
        # The write below is @existing + @rows, atomically replacing the file. So
        # an existing day that would not open left $existing empty and the write
        # REPLACED that day's trails with only the rows from this export - the
        # append two lines above says it is not doing became a truncation.
        #
        # SKIP THE DAY rather than write it. The new rows are lost from this
        # export, which the next one can re-collect; the day's history cannot be
        # got back once overwritten, so that is the cheaper of the two losses.
        # Absent is untouched - a day with no file yet is the normal first write,
        # and cannot_read is silent on ENOENT.
        elsif ( !$!{ENOENT} ) {
            _cannot_read( 'a visitor-trail day', $f );
            next;
        }
        my @all = ( ( map { $enc->encode($_) } @{ $existing || [] } ), @filed, ( map { $enc->encode($_) } @$rows ) );
        @all = @all[ 0 .. $TRAIL_VISITOR_CAP - 1 ] if @all > $TRAIL_VISITOR_CAP;

        # SM404: this writer had the same unchecked defect, and it was added by
        # SM393 - written to match the local style, which is how a defect
        # propagates once it is the house pattern.
        # SM1643: the same document _write_json_atomic wrote (canonical: date,
        # retention_days, trails), put together from the rows' own text.
        _write_file_atomic( $f,
            '{"date":'
                . $enc->encode($day)
                . ',"retention_days":'
                . $enc->encode($keep)
                . ',"trails":['
                . join( ',', @all ) . ']}' );
    }
    _unlink_trail_files($cache);
    delete @{$cache}{qw(trails trailf)};
    $CORE_DIRTY = 1;
    return;
}

# SM1643: THE TRAILS WAITING FOR THEIR DAY FILE ARE NOT IN THE CORE EITHER.
# A visit that has closed is held until the read is whole (_trails_flush), and
# on a long read that was the biggest thing in the core: a file the size of the
# visits read so far, decoded and encoded again by every call. Each save now
# writes the rows recorded since the last one to a file of their own (one JSON
# row a line, the core's `trailf{day}` listing the files in order), and the flush
# reads them back as text. The day file that comes out is the one the rows would
# have made held in the core.
sub _save_trails {
    my ($c) = @_;
    return unless ref $c->{trails} eq 'HASH';
    my $dir = _sets_dir();
    my $enc = JSON::PP->new->canonical;
    for my $day ( sort keys %{ $c->{trails} } ) {
        my $rows = $c->{trails}{$day};
        unless ( ref $rows eq 'ARRAY' && @$rows ) { delete $c->{trails}{$day}; next }
        -d $dir or mkdir $dir;
        next unless -d $dir;
        my $name = sprintf 'trails-%s.%d.%d.%d.jsonl', $day, time(), $$, ++$SETS_SEQ;
        next unless _write_file_atomic( "$dir/$name", join( '', map { $enc->encode($_) . "\n" } @$rows ) ); # kept in memory, and so in the core, if it fails
        push @{ $c->{trailf}{$day} }, $name;
        delete $c->{trails}{$day};
    }
    delete $c->{trails} unless keys %{ $c->{trails} };
    return;
}

# F1b: the rows waiting in trail files are read BEFORE the call writes anything (a file that
# cannot be read whole stops the call with nothing written), and kept for the flush.
sub _trails_preload {
    my ( $cache, $cfg ) = @_;
    $cache->{_filed} = {};
    return unless _trails_enabled($cfg) && ref $cache->{trailf} eq 'HASH';
    for my $day ( sort keys %{ $cache->{trailf} } ) {
        $cache->{_filed}{$day} = [ _read_trail_rows( $cache->{trailf}{$day} ) ];
    }
    return;
}

sub _read_trail_rows {
    my ($names) = @_;
    my @rows;
    for my $n ( ref $names eq 'ARRAY' ? @$names : () ) {
        _load_fail("a trail file has a bad name") unless $n =~ /\A[\w.-]+\z/;
        my $path = _sets_dir() . "/$n";
        my $fh;
        unless ( open $fh, '<', $path ) {
            my $e = "$!";
            _cannot_read( 'a trail file', $path );
            _load_fail("the trail file $n cannot be read ($e)");
        }
        # F1b: a named file that is cut (a row without its newline, or a row that is no
        # JSON object) is a failed load, not fewer visits
        while ( my $l = <$fh> ) {
            _load_fail("the trail file $n is cut short or malformed") unless $l =~ /\A\{.*\}\n\z/s;
            chomp $l;
            push @rows, $l;
        }
        close $fh or _load_fail("the trail file $n cannot be read to its end");
    }
    return @rows;
}

# F2: the trail files a flush has consumed are NOT removed here. The core on disk still
# names them until the core that does not is saved, so removing them first made a stale
# core (a kill in between, or another call's load) name files that were gone. They are
# queued on the cache and removed by _save_export_cache after its core is written.
sub _unlink_trail_files {
    my ($cache) = @_;
    my $trailf = $cache->{trailf};
    return unless ref $trailf eq 'HASH';
    for my $names ( values %$trailf ) {
        push @{ $cache->{_unlink} }, grep { /\A[\w.-]+\z/ } @$names if ref $names eq 'ARRAY';
    }
    return;
}

# EXPIRE. By filename, which is the day the file describes - no stat, no clock
# skew, and a file whose name is not a date is left alone rather than guessed
# at. Separate from the write so it can run on every export, including the ones
# with nothing to write.
sub _trails_expire {
    my ( $dir, $keep ) = @_;
    return unless -d $dir;
    my $cutoff = _day_str( time() - $keep * 86_400 );
    if ( opendir my $dh, $dir ) {
        for my $e ( readdir $dh ) {
            next unless $e =~ /\A(\d{4}-\d{2}-\d{2})\.json\z/;
            unlink "$dir/$e" if $1 lt $cutoff;
        }
        closedir $dh;
    }
    return;
}

sub _close_session {
    my ( $cache, $tok, $cap ) = @_;
    my $s = delete $cache->{sess}{$tok} or return;
    $CORE_DIRTY = 1;    # SM1643
    my $b = $cache->{days}{ $s->{day} } or return;

    $b->{sessions}++;
    $b->{depth}{ _depth_bucket( $s->{n} ) }++;
    _trail_record( $cache, $s );    # SM393

    # Entry and exit. The exit page is the one a content owner can act on: it
    # names where the argument fails.
    $b->{entry}{ $s->{first} }++ if defined $s->{first} && keys %{ $b->{entry} } < $cap;
    $b->{exit}{ $s->{last} }++   if defined $s->{last}  && keys %{ $b->{exit} } < $cap;

    # Where the session came from, paired with where it landed - the difference
    # between "we get traffic from X" and "traffic from X arrives on the wrong
    # page".
    if ( defined $s->{ref_host} && length $s->{ref_host} && defined $s->{first} ) {
        my $k = "$s->{ref_host}>$s->{first}";
        $b->{landing}{$k}++ if keys %{ $b->{landing} } < $cap;
    }
    return;
}

# SM956: one page view's step in its source's run. Only a page view a person
# could have made counts - `unattributed`, under 400, not an asset - so an
# asset burst behind a page never promotes the reader who loaded it.
sub _pace {
    my ( $cache, $tok, $r, $newly ) = @_;
    return if $cache->{paced}{$tok};
    return unless ( $r->{class}  // '' ) eq 'unattributed';
    return unless ( $r->{status} // 0 ) < 400;
    return if _is_asset( $r->{path} ) || $r->{path} =~ $NOT_A_PAGE_RE;
    my $now = $r->{t} // 0;
    my ( $last, $n ) = split /,/, ( $cache->{pace}{$tok} // '' );
    $n = ( defined $last && length $last && $now - $last < $PACE_GAP ) ? $n + 1 : 1;
    if ( $n > $PACE_PAGES ) {
        $cache->{paced}{$tok} = 1;
        delete $cache->{pace}{$tok};
        push @$newly, $tok;
        return;
    }
    $cache->{pace}{$tok} = "$now,$n";
    return;
}

sub _tally_batch {
    my ( $cache, $batch, $cfg ) = @_;

    # SM336: the stale-session sweep runs even when there is nothing to ingest,
    # and that is the whole point of putting it before the early return: a visit
    # ends by SILENCE, so the run that has nothing new is exactly the one that
    # should notice a session has finished. Leaving it after would mean a site
    # that stops receiving traffic never records its last visit's exit page.
    _close_stale_sessions($cache);

    return unless @$batch;
    $CORE_DIRTY = 1;    # SM1643
    my $site_host = _site_domain();
    my $EVENT_CAP = 5000;
    my $IP_CAP    = 50000;
    my $NF_CAP    = 500;
    $cache->{scanner}    ||= {};
    $cache->{scanner_by} ||= {};
    $cache->{sweep}      ||= {};

    # SM332: two triggers, and the ORDER matters only for attribution - a token
    # caught by both is recorded as caught by signature, because that is the
    # cheaper and more certain of the two.
    #
    # The second trigger is behavioural: a visitor asking for many DISTINCT
    # missing paths in a short window is sweeping, whatever the paths are. It
    # exists because the first trigger is a signature list and signature lists
    # date - `/wp-login.php` is caught by the `.php` rule and its modern
    # replacement `/wp-json/batch/v1` is caught by nothing, so a WordPress
    # enumeration ran as `human` and would have been the top journey on the site
    # the moment trail metrics existed.
    my ( $sweep_n, $sweep_w ) = _sweep_thresholds($cfg);
    my @newly_promoted;    # SM340: tokens that became scanners in THIS batch
    my @newly_paced;       # SM956: sources that became bots by pace
    $cache->{pace}  ||= {};
    $cache->{paced} ||= {};
    for my $r (@$batch) {
        # SM392: promotion keys on token+UA, not the counting token.
        my $tok = $r->{pkey} || $r->{token} || '';
        next unless length $tok;
        # SM1098: a client that DECLARES itself (`lazysite-agent/<partner-id>`)
        # is told it will be recorded as bot, and classify() already says so.
        # The sweep and probe promotion below ran regardless and rewrote it to
        # `scanner` - 40 visits, 51% of a day's window in the 0.15.5 test plan,
        # from an agent probing draft-folder 404s. The promotion key includes the
        # UA, so skipping here touches no other client behind the same address.
        next if $r->{agent};
        if ( _is_probe( $r->{path}, $r->{status} ) ) {
            push @newly_promoted, $tok unless $cache->{scanner}{$tok};
            $cache->{scanner}{$tok}    = 1;
            $cache->{scanner_by}{$tok} = 'signature';
            delete $cache->{sweep}{$tok};    # promoted; stop accruing state for it
            next;
        }
        next if $cache->{scanner}{$tok};
        _pace( $cache, $tok, $r, \@newly_paced );
        next unless ( $r->{status} // 0 ) == 404;

        # DISTINCT paths, timestamped. One path retried is a broken link or a
        # stuck client; the same path a hundred times is not a sweep.
        my $seen = $cache->{sweep}{$tok} ||= {};
        my $now  = $r->{t} // 0;
        $seen->{ $r->{path} } = $now
            if !exists $seen->{ $r->{path} } && keys %$seen < ( $sweep_n * 4 );
        delete $seen->{$_} for grep { $now - $seen->{$_} > $sweep_w } keys %$seen;

        if ( keys %$seen >= $sweep_n ) {
            push @newly_promoted, $tok unless $cache->{scanner}{$tok};
            $cache->{scanner}{$tok}    = 1;
            $cache->{scanner_by}{$tok} = 'behaviour';
            delete $cache->{sweep}{$tok};
        }
    }

    # SM340: REACH BACK. A token promoted in this batch may have requests that
    # were counted under `human` in an EARLIER one - the scanner's homepage hit,
    # which is the whole reason SM213 classifies per visitor rather than per
    # request. While the cache was discarded on every call this fixed itself by
    # brute force, because the entire log was re-read each time. With the cache
    # honoured it has to be done deliberately.
    #
    # Bounded by construction: the event ring is capped, so this can only ever
    # revisit recent events, and each is reversed exactly once because its class
    # in the ring is rewritten as it goes. What has scrolled out of the ring
    # keeps the class it was counted under - stated in the export's own note
    # that `events` is a bounded sample rather than the dataset.
    if (@newly_promoted) {
        my %promoted = map { ( $_ => 1 ) } @newly_promoted;
        for my $e ( @{ $cache->{events} } ) {
            # An entry written before SM392 has no pkey; falling back to the
            # visitor token keeps those rewritable rather than stranding them.
            my $tok = $e->{pkey} || $e->{visitor} || '';
            next unless length $tok && $promoted{$tok};
            next if ( $e->{class} // '' ) eq 'scanner';
            my $b = $cache->{days}{ $e->{day} // '' } or next;
            # SM941 AV10: `unattributed` is the fallback because it is the
            # fall-through class, as `human` was. An entry carrying the LITERAL
            # string `human` cannot reach here because _migrate_human_class
            # renames it on load - NOT because the cache is discarded, which is
            # what I first wrote here and measured false. See the note on that
            # sub: the cache gate knows nothing about class names.
            my $was = $e->{class} // 'unattributed';
            _apply_event( $b, $e, $was, -1, $site_host, 0, $NF_CAP );
            _apply_event( $b, $e, 'scanner', 1, $site_host,
                ( ( $cache->{scanner_by}{$tok} // '' ) eq 'behaviour' ), $NF_CAP );
            $e->{class} = 'scanner';
        }
    }

    # SM956: the same reach-back for a paced source - its earlier page views in
    # the ring move from `unattributed` to `bot`. Only `unattributed` moves: a
    # scanner stays a scanner and the other classes were never counted as people.
    if (@newly_paced) {
        my %paced = map { ( $_ => 1 ) } @newly_paced;
        for my $e ( @{ $cache->{events} } ) {
            my $tok = $e->{pkey} || $e->{visitor} || '';
            next unless length $tok && $paced{$tok};
            next unless ( $e->{class} // '' ) eq 'unattributed';
            my $b = $cache->{days}{ $e->{day} // '' } or next;
            _apply_event( $b, $e, 'unattributed', -1, $site_host, 0, $NF_CAP );
            _apply_event( $b, $e, 'bot',           1, $site_host, 1, $NF_CAP );
            $e->{class} = 'bot';
        }
    }

    # Both maps self-obsolete on a salt roll; the sweep map is transient working
    # state and is bounded harder, because it holds a path set per token rather
    # than a flag.
    $cache->{scanner} = {} if keys %{ $cache->{scanner} } > 200_000;
    $cache->{sweep}   = {} if keys %{ $cache->{sweep} } > 20_000;
    $cache->{pace}    = {} if keys %{ $cache->{pace} } > 20_000;
    $cache->{paced}   = {} if keys %{ $cache->{paced} } > 200_000;
    delete $cache->{scanner_by}{$_}
        for grep { !$cache->{scanner}{$_} } keys %{ $cache->{scanner_by} };

    for my $r (@$batch) {
        my $tok = $r->{token} // '';
        # SM392: counted under the visitor token, but the PROMOTION is looked
        # up under the token+UA key - so a scanner behind a shared address does
        # not reclassify the browsers beside it.
        my $pk  = $r->{pkey} || $tok;
        my $cls = ( length($pk) && $cache->{scanner}{$pk} ) ? 'scanner' : $r->{class};
        $cls = 'bot' if $cls eq 'unattributed' && length($pk) && $cache->{paced}{$pk}; # SM956
        my $b = $cache->{days}{ $r->{day} } ||= _new_day_bucket();
        # SM1643: the day's visitor sets are read before this event is added to
        # them (once per day per call), and the day is marked changed.
        unless ( $cache->{_dirty}{ $r->{day} } ) {
            _ensure_sets( $cache, $r->{day} );
            $cache->{_dirty}{ $r->{day} } = 1;
        }
        # PLO-5: the session gate below and _apply_event both ask whether this
        # path is an asset, for the same string. Asked once, and only for the
        # class either of them acts on - _apply_event returns before its own
        # test for anything that is not `unattributed`.
        my $is_asset = $cls eq 'unattributed' ? _is_asset( $r->{path} ) : undef;
        $b->{basis}{$COUNTING_BASIS} = 1;    # SM338
        $b->{ips}{$tok}              = 1 if length($tok) && keys %{ $b->{ips} } < $IP_CAP;

        # SM335: bytes and per-class visitors, for the page that used to count
        # them itself. Capped exactly as the visitor set above is, so a scanner
        # arriving under many tokens cannot grow the cache without bound.
        # SM336: SEQUENCE, for `unattributed` page views only.
        #
        # A scanner has no journey worth modelling - and until SM332 the top
        # journey on the site would have been a WordPress sweep, which is what
        # made classification quality a prerequisite for this rather than an
        # adjacent concern. An asset is not a step either: it is not an entry
        # page, not an exit page and not a transition (SM329).
        if ( $cls eq 'unattributed'
            && length $tok
            && ( $r->{status} // 0 ) < 400
            && !$is_asset
            && $r->{path} !~ $NOT_A_PAGE_RE )
        {
            # SM417: the SESSION key is per source (token+user-agent), the same
            # separation SM392 gave the promotion key and for the same reason -
            # a visit is one actor's behaviour, and the token alone is an
            # address. The field measured the alternative: four agents on one
            # host produced ONE merged 22-step trail. Counting (unique
            # visitors) stays on the bare token, per SM392's rule.
            _sessionise( $cache, $r, $pk, $b, $site_host, $NF_CAP );
        }

        # SM336: the referring page for a 404, INTERNAL referrers only. A broken
        # internal link is a one-edit fix and the owner was being told the
        # destination and never the source. Internal-only keeps it small and
        # keeps it about their own site.
        if ( ( $r->{status} // 0 ) == 404 && length( $r->{ref} // '' ) ) {
            my ($rh) = ( $r->{ref} =~ m{^\S+?://([^/\s]+)} );
            if ( defined $rh ) {
                ( my $bare = $rh ) =~ s/^www\.//i;
                if ( _ref_is_internal( $bare, $site_host ) ) {
                    my ($rp) = ( $r->{ref} =~ m{^\S+?://[^/\s]+([^\s?#]*)} );
                    $rp = '/' unless defined $rp && length $rp;
                    $b->{nf_from}{"$r->{path}>$rp"}++
                        if keys %{ $b->{nf_from} } < $NF_CAP;
                }
            }
        }

        $b->{bytes} += ( $r->{bytes} // 0 );
        $b->{cls_ips}{$cls}{$tok} = 1
            if length($tok) && keys %{ $b->{cls_ips}{$cls} || {} } < $IP_CAP;

        # SM417: $pk, not $tok. scanner_by is WRITTEN under the promotion key
        # and was READ under the counting token - so on any site where the two
        # differ (every first-party site since SM392 put pkey on that record)
        # the lookup missed and `scanner_inferred` was silently 0. An operator
        # judging whether the sweep threshold suits their traffic cannot do it
        # if a behavioural promotion is indistinguishable from a signature
        # match, which is the whole reason the field exists. Fixing pkey on the
        # server-log ingester propagated the same miss there, which is how the
        # sweep test caught a defect that had been live on the other path.
        _apply_event( $b, $r, $cls, 1, $site_host,
            ( ( $cache->{scanner_by}{$pk} // '' ) eq 'behaviour' )
                || ( $cls eq 'bot' && $cache->{paced}{$pk} ),
            $NF_CAP, $is_asset );

        # SM223: refusals are counted per PATH, for every class rather than
        # the `unattributed` group alone. The case this exists to catch is an
        # asset that became protected by accident when the ACL's read list
        # started governing the public path as well as the authoring channels -
        # and an asset is fetched by whatever the page embeds it in, which is
        # often classified as a bot rather than as a visitor.
        # Capped like the 404 map so a scanner cannot grow the file without bound.
        $b->{auth_refused}{ $r->{path} }++
            if $r->{auth_refused} && keys %{ $b->{auth_refused} || {} } < $NF_CAP;

        # SM340: `day` and `ref` are carried for the reconciliation below and
        # are NOT exported - the projection in _export_assemble enumerates the
        # published fields, so a referrer cannot leave attached to a visitor
        # token by sharing a hash with one.
        push @{ $cache->{events} }, {
            t       => $r->{t},
            class   => $cls,
            path    => $r->{path},
            status  => ( $r->{status} // 0 ),
            visitor => $tok,
            # SM392: the ring carries BOTH - `visitor` is what counts, `pkey`
            # is what promotes. The reach-back matches on pkey, or it would
            # rewrite every event from the address rather than from the client
            # that swept.
            pkey => $pk,
            day  => $r->{day},
            ref  => ( $r->{ref} // '' ),
            # SM541: what the reach-back must be able to UNDO. The device is
            # carried as counted; a search term is carried as the hash the
            # tally keys sq_seen by and never as the words - this ring lives
            # in the export cache on disk, and the SM336 promise is that a
            # term one visitor typed exists there as twelve hex characters
            # and nothing else.
            ( defined $r->{device} ? ( device => $r->{device} ) : () ),
            ( defined $r->{term} && length $r->{term}
                ? ( term_h => _visitor_token( $r->{term} ) )
                : ()
            ),
        };
        shift @{ $cache->{events} } while @{ $cache->{events} } > $EVENT_CAP;
    }

    _close_stale_sessions($cache);    # SM336: and again, for this batch's own
    return;
}

# SM339: the recount itself.
#
# It does NOT re-implement ingestion. It resets the incremental state - the
# per-file byte offsets and the day buckets the logs can rebuild - and lets the
# ordinary export path do the reading, so a recount and a normal run cannot
# disagree about how an event is counted. A second parser would be one fact in
# two places, which is the defect this project keeps closing.
sub cmd_recount {
    my ($apply) = @_;

    my @files = first_party_files();
    return {
        ok    => JSON::PP::false,
        error => 'no first-party logs to recount from - this site reads the '
            . 'web-server log, which has no per-day retention the engine controls',
    } unless @files;

    # Which days can the retained logs actually rebuild? The filenames say so
    # without reading a byte: access-YYYYMMDD.jsonl.
    my %covered;
    for my $f (@files) {
        next unless $f =~ m{access-(\d{4})(\d{2})(\d{2})\.jsonl\z};
        $covered{"$1-$2-$3"} = 1;
    }
    my @days = sort keys %covered;
    return { ok => JSON::PP::false, error => 'no dated first-party logs found' }
        unless @days;

    # What the durable store says now, so the report can be a comparison rather
    # than an assertion that something was done.
    my %before;
    for my $d (@days) {
        my $cur = _read_daily($d) or next;
        my $r   = $cur->{day}     or next;    # _read_daily wraps the rollup
        $before{$d} = {
            pageviews      => $r->{pageviews},
            asset_hits     => $r->{asset_hits},
            counting_basis => $r->{counting_basis},
        };
    }

    unless ($apply) {
        return {
            ok      => JSON::PP::true,
            dry_run => JSON::PP::true,
            note    => 'Nothing was changed. Re-run with --apply to rewrite '
                . 'these days from the retained logs.',
            days_the_logs_cover => scalar @days,
            from                => $days[0],
            to                  => $days[-1],
            current             => \%before,
            what_it_would_do    =>
                'Reset the ingest offsets and the buckets for these days, '
                . 're-read the retained logs, and rewrite each day file under '
                . "the current counting basis ($COUNTING_BASIS). Days older "
                . 'than the logs are not touched and keep the basis they were '
                . 'counted under.',
        };
    }

    # APPLY. Drop the incremental state for the covered window only: the
    # offsets, so the logs are read again from the start, and the buckets for
    # those days, so nothing is double-counted into figures that already hold
    # them. Days OUTSIDE the window keep their buckets untouched - they cannot
    # be rebuilt and must not be discarded.
    #
    # SM1643 F1: the repair holds the cache lock from the load to the end (it waits up
    # to a minute for a page call that is in the way, and does nothing if it cannot
    # have it: a repair that did not hold the lock could delete files a call is using).
    my $cfg = read_conf();
    return _under_cache_lock( $cfg, sub { return _recount_apply( \@days, \%before ) }, 60 );
}

sub _recount_apply {
    my ( $days_ref, $before_ref ) = @_;
    my @days   = @$days_ref;
    my %before = %$before_ref;
    return {
        ok => JSON::PP::false,
        error => 'Another read of the visitor log is in progress, so nothing was repaired. Run it again in a minute.',
    } if $BUSY;
    my $cache = _load_export_cache() || {};
    delete $cache->{files};
    delete $cache->{days}{$_}  for @days;
    delete $cache->{final}{$_} for @days;    # so each is written again on close

    # The event ring and the visitor-level maps are transient working state and
    # are rebuilt by the re-read. Dropping them avoids a token promoted from
    # events that are about to be re-ingested being counted twice.
    delete @{$cache}{qw(events scanner scanner_by sweep)};
    $CORE_DIRTY = 1;
    _save_export_cache($cache);

    # Remove the day files for the covered window so _persist_durable writes
    # them fresh rather than treating them as already present.
    for my $d (@days) {
        my $path = _daily_dir() . "/$d.json";
        unlink $path if -f $path;
    }
    # SM393: and the trail files, for the same reason and a sharper one - a
    # trail file is APPENDED to, not summed, so a recount that left them in
    # place would write every visit in the window a second time.
    for my $d (@days) {
        my $path = _trails_dir() . "/$d.json";
        unlink $path if -f $path;
    }
    # The months those days belong to must be rebuilt too, or a month keeps a
    # total summed from the figures being replaced.
    my %months = map { substr( $_, 0, 7 ) => 1 } @days;
    for my $m ( keys %months ) {
        my $path = _monthly_dir() . "/$m.json";
        unlink $path if -f $path;
    }

    # The ordinary path does the work - in one pass, with no ingest budget.
    $NO_BUDGET = 1;
    export_stats(30);

    my %after;
    for my $d (@days) {
        my $cur = _read_daily($d) or next;
        my $r   = $cur->{day}     or next;
        $after{$d} = {
            pageviews      => $r->{pageviews},
            asset_hits     => $r->{asset_hits},
            counting_basis => $r->{counting_basis},
        };
    }

    # A per-day comparison, because "it ran" is not a result. A day whose
    # pageviews fall by exactly the asset_hits it gains is the SM329 correction
    # doing what it says; a day that RISES is the SM343 truncation being
    # repaired, and both can happen to the same day.
    my @changed = grep {
        my $b = $before{$_} || {};
        my $a = $after{$_}  || {};
        ( $b->{pageviews} // -1 ) != ( $a->{pageviews} // -1 )
            || ( $b->{counting_basis} // 0 ) != ( $a->{counting_basis} // 0 );
    } @days;

    return {
        ok        => JSON::PP::true,
        applied   => JSON::PP::true,
        days      => scalar @days,
        from      => $days[0],
        to        => $days[-1],
        changed   => scalar @changed,
        unchanged => scalar(@days) - scalar(@changed),
        before    => \%before,
        after     => \%after,
        note      => 'Days older than the retained logs were not touched and '
            . 'keep the counting basis they were written under.',
    };
}

# P15 (WORK-PLAN-0154, ruled 2026-10-12 "Record host"): THE DOMAIN AN EVENT WAS
# SERVED BY. Every first-party event carries `h`, the request's sanitised Host
# (SM151). A Host that is one of alias_hosts was served by that domain; any
# other - the primary's own name, a www form nobody registered, an absent or
# malformed one - was served the default site, so it is the primary's, named
# ''. Read from lazysite.conf as text, like _site_domain.
sub _served_domain_fn {
    my %declared;
    if ( open my $fh, '<', _lz($DOCROOT) . "/lazysite.conf" ) {
        while ( my $l = <$fh> ) {
            next unless $l =~ /^alias_hosts\s*:\s*(.*?)\s*$/;
            $declared{ lc $_ } = 1 for grep { length } map { s/^\s+|\s+$//gr } split /,/, $1;
        }
        close $fh;
    }
    else { _cannot_read( 'the site conf', _lz($DOCROOT) . "/lazysite.conf" ) }
    return sub { my $h = lc( $_[0] // '' ); return $declared{$h} ? $h : '' };
}

# P15: the windowed view for some domains only ('' is the primary). Built from
# the raw first-party log, filtered by the domain each event was served by,
# into an ephemeral cache - the same ingest, tally and assembly as the
# instance's view, so a domain's figures are counted exactly as the whole
# site's are, over what the raw log still holds (retention_days). Form outcomes
# carry no domain and are left out.
sub export_stats_hosts {
    my ( $window, $want ) = @_;
    $window = ( $window || 30 ) + 0;
    $window = 30  if $window < 1;
    $window = 365 if $window > 365;
    my @fp = first_party_files();
    return { ok => JSON::PP::false,
        error => 'a view per domain needs the first-party visitor log, which this site has not recorded' }
        unless @fp;
    my %want   = map { ( $_ => 1 ) } @{ $want || [] };
    my $served = _served_domain_fn();
    my $cfg    = read_conf();
    my %cache  = ( v => 2, files => {}, days => {}, events => [] );
    _export_ingest_first_party( $cfg, \%cache, \@fp, sub { $want{ $served->( $_[0]{h} ) } } );
    my $view = _export_assemble( $cfg, \%cache, $window, 'first-party', ephemeral => 1 );
    $view->{hosts} = [ map { length $_ ? $_ : '(default)' } sort keys %want ];
    $view->{host_basis}
        = 'Counted from the raw first-party log for these domains only (each event by the domain that '
        . 'served it: an alias host by its own name, any other Host by the primary, "(default)"). '
        . 'data_from is as far as the raw log reaches (retention_days); form outcomes carry no domain '
        . 'and are not included.';
    return $view;
}

# P15: requests and visitor-days per serving domain over the window, from the
# raw first-party log; with $want, those domains only. Every class is counted -
# people, assistants, bots, scanners - because the class is a visitor-level
# verdict made over the whole site; a domain's own split is its own view.
sub _by_host_summary {
    my ( $window, $want ) = @_;
    $window = ( $window || 30 ) + 0;
    $window = 30  if $window < 1;
    $window = 365 if $window > 365;
    my $from   = time() - $window * 86400;
    my $served = _served_domain_fn();
    my %want   = $want ? ( map { ( $_ => 1 ) } @$want ) : ();
    my ( %req, %vis );
    my @fd        = gmtime( $from - 86400 );
    my $from_file = sprintf 'access-%04d%02d%02d', $fd[5] + 1900, $fd[4] + 1, $fd[3];
    for my $f ( first_party_files() ) {
        # a day before the window
        next if ( $f =~ m{([^/]+)\.jsonl\z} )[0] lt $from_file;
        open my $fh, '<', $f or do { _cannot_read( 'a visitor log', $f ); next };
        while ( my $line = <$fh> ) {
            $WORK{summary_lines_decoded}++;    # SM1643
            my $r = eval { JSON::PP::decode_json($line) } or next;
            next unless ref $r eq 'HASH' && ( $r->{t} // 0 ) >= $from;
            next if ( $r->{ch} // 'page' ) ne 'page';
            my $d = $served->( $r->{h} );
            next if $want && !$want{$d};
            my $k = length $d ? $d : '(default)';
            $req{$k}++;
            my @g = gmtime( $r->{t} );
            $vis{$k}{ sprintf( '%04d%02d%02d', $g[5] + 1900, $g[4] + 1, $g[3] ) . ( $r->{v} // '' ) } = 1;
        }
        close $fh;
    }
    return {
        basis => 'Page requests and visitor-days (a visitor key is salted daily) per serving '
            . "domain over the last $window days of the raw first-party log, every class of "
            . 'visitor included; ask with host for one domain\'s own breakdown.',
        domains => { map { ( $_ => { requests => $req{$_}, visitor_days => scalar keys %{ $vis{$_} } } ) } keys %req },
    };
}

# SM1219 (#339, ruled 2026-10-20): VISITS PER SIGNED-IN ACCOUNT over the window,
# from the raw first-party log - the accounts the processor recorded as `u` (the
# verified identity only; an anonymous visit has none). Asked for, never part of
# the default view: it is personal data, so the capability that reads it is the
# one that may (`analytics`), and it is read with the same scope as the traffic -
# $want is the domains a confined caller reaches, and an event served by any other
# domain contributes nothing, so a confined caller sees only its own domains'
# accounts. Page-channel events only (a visit is a page request, as everywhere
# else here); every class counts, because an agent's token account is recorded
# too and `agent_visits` says how many of an account's were declared agents
# (lazysite-agent/<partner-id>). `days` is the distinct UTC days it visited, and
# `last` the latest visit. Kept exactly as long as the log (retention_days).
sub _account_fast {
    my ($line) = @_;
   # A CR or LF is allowed only in the white space after the closing brace (the line's own
   # end): inside the line a raw CR in a string is one the decoder refuses (F7).
    return undef if $line =~ /[^\x20-\x7E\r\n]/ || $line !~ /\A\{[^{}\[\]\\\r\n]*\}\s*\z/;

    # one pass over the members, each `"name":value` with the value a string, a
    # number or true/false/null; anything else, a name twice, or text left over
    # after the closing brace is a line the decoder reads
    my ( %m, $closed );
    pos($line) = 1;
# (a number has no leading zero: the decoder refuses `007`, so such a line is left to it - F7)
    while (
        $line =~ m~ \G "([^"]*)" : ( "[^"]*" | -? (?: 0 | [1-9]\d* ) (?:\.\d+)? (?:[eE][-+]?\d+)? | true | false | null ) ([,}]) ~gcx )
    {
        return undef if exists $m{$1};
        $m{$1} = $2;
        if ( $3 eq '}' ) { $closed = 1; last }
    }
    return undef unless $closed && substr( $line, pos($line) ) =~ /\A\s*\z/;
    my %r;
    if ( exists $m{t} ) {
        return undef unless $m{t} =~ /\A\d+\z/;
        $r{t} = $m{t} + 0;
    }
    for my $k (qw(ch u h ua)) {
        next         unless exists $m{$k};
        return undef unless $m{$k} =~ /\A"(.*)"\z/s;
        $r{$k} = $1;
    }
    return \%r;
}

sub _by_account_summary {
    my ( $window, $want ) = @_;
    $window = ( $window || 30 ) + 0;
    $window = 30  if $window < 1;
    $window = 365 if $window > 365;
    my $from   = time() - $window * 86400;
    my $served = _served_domain_fn();
    my %want   = $want ? ( map { ( $_ => 1 ) } @$want ) : ();
    my %acct;
    my @fd        = gmtime( $from - 86400 );
    my $from_file = sprintf 'access-%04d%02d%02d', $fd[5] + 1900, $fd[4] + 1, $fd[3];
    for my $f ( first_party_files() ) {
        next if ( $f =~ m{([^/]+)\.jsonl\z} )[0] lt $from_file;
        open my $fh, '<', $f or do { _cannot_read( 'a visitor log', $f ); next };
        while ( my $line = <$fh> ) {
            # SM1643: a line with no `u` member is not an account's visit, so it is
            # not decoded. (Decoding every line with JSON::PP took minutes on a
            # 2,000,000-line log whose lines carry no account at all.) The test is
            # on the text: the member's name between its quotes, then the colon,
            # which a quote inside a string value cannot produce (it is escaped).
            next unless $line =~ /"u"\s*:/;
            $WORK{summary_lines_decoded}++;

            # SM1643: a flat, ASCII line with no escape in it holds no quote inside a
            # value, so each member is read by its name and nothing is decoded (the
            # decode was 13 s of the 50,000 lines of a 2,000,000-line log). Any other
            # line - nested, escaped, non-ASCII, or a member of another type - is
            # decoded as before, so the figures are the same either way.
            my $r = _account_fast($line) || eval { JSON::PP::decode_json($line) } or next;
            next unless ref $r eq 'HASH' && ( $r->{t} // 0 ) >= $from;
            next if ( $r->{ch} // 'page' ) ne 'page';
            my $u = $r->{u};
            next unless defined $u && !ref $u && length $u;
            next if $want && !$want{ $served->( $r->{h} ) };
            my $a = $acct{$u} ||= { visits => 0, agent_visits => 0, days => {}, last => 0 };
            $a->{visits}++;
            $a->{agent_visits}++ if ( $r->{ua} // '' ) =~ /lazysite-agent\//i;
            my @g = gmtime( $r->{t} );
            $a->{days}{ sprintf( '%04d-%02d-%02d', $g[5] + 1900, $g[4] + 1, $g[3] ) } = 1;
            $a->{last} = $r->{t} if $r->{t} > $a->{last};
        }
        close $fh;
    }
    my @rows = map {
        { account => $_, visits => $acct{$_}{visits}, agent_visits => $acct{$_}{agent_visits},
            days => scalar keys %{ $acct{$_}{days} }, last => _day_str( $acct{$_}{last} ) }
    } sort { $acct{$b}{visits} <=> $acct{$a}{visits} || $a cmp $b } keys %acct;
    return {
        basis => "Page requests made while signed in, per account, over the last $window days of the "
            . 'raw first-party log' . ( $want ? ', for the domains this caller reaches' : '' )
            . '. An anonymous visit is not counted here. These are account names: personal data.',
        accounts => \@rows,
    };
}

sub export_stats {
    my ($window) = @_;
    $window = ( $window || 30 ) + 0;
    $window = 30  if $window < 1;
    $window = 365 if $window > 365;

    my $cfg = read_conf();

    # SM140: first-party data wins, exactly as scan_stats. The server-log
    # ingestion below survives as the fallback when no first-party data
    # exists.
    my @fp = first_party_files();
    # SM1643 F1: the whole call, the load and every lazy read of a set file included, is
    # under the cache lock (see _under_cache_lock).
    return _under_cache_lock(
        $cfg,
        sub {
            my $cache = _load_export_cache() || {};
            if (@fp) {
                _export_ingest_first_party( $cfg, $cache, \@fp, undef, _ingest_budget($cfg) );
                return _export_assemble( $cfg, $cache, $window, 'first-party' );
            }

            my $ingested = _export_ingest_server_log( $cfg, $cache );
            return $ingested unless ref $ingested eq 'HASH' && $ingested->{ok_to_assemble};
            return _export_assemble( $cfg, $cache, $window, 'server-log' );
        }
    );
}

# SM335: the server-log ingest, lifted out of export_stats so the manager Stats
# page can drive the same tally the export does instead of counting the log a
# second time. Returns { ok_to_assemble => 1 } or a caller-facing error hash.
sub _export_ingest_server_log {
    my ( $cfg, $cache ) = @_;
    my $log = find_log();

    # SM335: TWO refusals, not one. The manager Stats page distinguished these
    # and the export did not, and collapsing them when the readers were unified
    # would have been a real loss - an operator whose log exists but cannot be
    # read needs a permission fixed, and one with no log at all needs a path
    # configured. Telling them the same thing sends half of them to the wrong
    # place.
    return {
        ok           => 0,
        needs_config => JSON::PP::true,
        error        => 'No access log found for this site. The log path is '
            . 'auto-detected, or set by the server owner at install time via '
            . 'the LAZYSITE_ACCESS_LOG environment variable.',
    } unless length $log;

    return {
        ok           => 0,
        needs_config => JSON::PP::true,
        error        => 'An access log exists for this site but is not readable '
            . 'by the web server user. Grant read access to it, or point '
            . 'LAZYSITE_ACCESS_LOG at a log the site can read.',
    } unless -r $log;

    my @st = stat($log);
    my ( $inode, $size ) = ( $st[1], $st[7] );

    # SM1643 F1: another call holds the cache lock. Nothing is read, nothing is reset, and
    # the answer is what was saved, marked partial and busy so the page asks again.
    if ($BUSY) {
        my $saved = ( ( $cache->{inode} // -1 ) == $inode && ( $cache->{offset} // 0 ) <= $size ) ? ( $cache->{offset} // 0 ) : 0;
        %INGEST = ( partial => 1, busy => 1, remaining_bytes => $size - $saved, remaining_files => 1, lines => 0, total_bytes => $size );
        $cache->{days}   ||= {};
        $cache->{events} ||= [];
        return { ok_to_assemble => 1 };
    }

    # Rotation / truncation: a different inode, or the file is now smaller than our
    # offset, means the offset is untrustworthy - reprocess from the start. (A v2
    # first-party cache lands here too and resets to the server-log shape.)
    if ( ( $cache->{inode} // -1 ) != $inode || ( $cache->{offset} // 0 ) > $size ) {
        # SM335: %$cache, not $cache. This was a lexical inside export_stats and
        # reassigning it was fine; as a PARAMETER, reassigning rebinds the local
        # name and the caller's hash never receives anything - the whole scan
        # came back zeroes with no error. Clear the caller's hash in place.
        %{$cache} = ( v => 1, inode => $inode, offset => 0, days => {}, events => [] );
        $CORE_DIRTY = 1;    # SM1643
    }
    $CORE_DIRTY     = 1 if ( $cache->{v} // 0 ) != 1;
    $cache->{v}     = 1;
    $cache->{inode} = $inode;
    $cache->{days}   ||= {};
    $cache->{events} ||= [];

    my $extra_ai = _split_csv( $cfg->{ai_user_agents} );
    # SM336 item 7: off unless the operator turned it on. Read here rather than
    # inside the loop so a site that has not opted in never even extracts a term.
    my $want_terms  = _flag_on( $cfg->{search_terms} );
    my $extra_noise = _split_csv( $cfg->{noise_paths} );
    my $site_host   = _site_domain();

    my $offset = $cache->{offset} // 0;
    my $budget = _ingest_budget($cfg);
    %INGEST = ( partial => 0, remaining_bytes => 0, remaining_files => 0, lines => 0, total_bytes => $size );
    if ( $size > $offset ) {
        open my $fh, '<', $log
            or return _cannot_read( 'the visitor log', $log );
        seek $fh, $offset, 0;
        my @batch;
        my ( $pos, $spent ) = ( $offset, 0 );    # SM1618
        while ( my $line = <$fh> ) {
            last unless $line =~ /\n\z/;    # incomplete final line: process next time
            if ( _budget_spent( $budget, $INGEST{lines} ) ) { $spent = 1; last }
            $INGEST{lines}++;
            $pos += length $line;
            my $p = _parse_line($line) or next;
            # PLO-4: same input, deterministic - once per line, not twice.
            my $vis_token = _visitor_token( _anon_ip( $p->{ip} ) );
            push @batch, {
                day    => $p->{day},
                path   => $p->{path},
                status => $p->{status},
                class => classify( $p->{path}, $p->{ua}, $extra_ai, $extra_noise, $p->{status} ),
                agent => ( ( $p->{ua} // '' ) =~ $AGENT_RE ? 1 : 0 ),    # SM1098
                    # SM336: the user-agent was consumed by classify() and dropped.
                    # The verdict is not the only thing it can answer.
                device => _device_class( $p->{ua} ),
                term   => ( $want_terms ? _search_term( $p->{query} ) : undef ),
                bytes  => ( ( $p->{bytes} // 0 ) + 0 ),                            # SM335
                token  => $vis_token,
                # SM417: the per-source key, on THIS ingester too. SM392 added
                # it to the first-party record and every consumer falls back to
                # the bare token when it is absent - so on the server-log path
                # the per-source promotion silently never happened. Found when
                # the per-source SESSION key split nothing for the same reason.
                pkey => _promo_key( $vis_token, $p->{ua} ),
                ref  => $p->{ref},
                t    => $p->{epoch},
            };
        }
        close $fh;
        # SM1618: the offset is the end of the last whole line taken, so an
        # incomplete final line is read next time, once it is complete. (Last
        # writer wins if two calls overlap: each saves the cache it loaded.)
        $cache->{offset} = $pos;
        $CORE_DIRTY = 1;           # SM1643
        if ($spent) {
            $INGEST{partial}         = 1;
            $INGEST{remaining_bytes} = $size - $pos;
            $INGEST{remaining_files} = 1;
        }
        _tally_batch( $cache, \@batch, $cfg );    # SM213: two-pass (scanner + 404 split)
    }

    return { ok_to_assemble => 1 };
}

# SM140: incremental first-party ingestion into the same day-bucket cache the
# server-log path uses. Day files are append-only, so a per-file byte offset
# is all the incremental state needed; pruned files simply drop out.
sub _export_ingest_first_party {
    my ( $cfg, $cache, $files, $keep, $budget ) = @_;    # P15: $keep, a per-event filter
    %INGEST = ( partial => 0, remaining_bytes => 0, remaining_files => 0, lines => 0 );
    if ( ( $cache->{v} // 0 ) != 2 || ref $cache->{files} ne 'HASH' ) {
        # SM1643: a cache of another shape is dropped, and the set files it named with it
        # (they are swept once old enough, or replaced by the day's next write).
        %{$cache} = ( v => 2, files => {}, days => {}, events => [] );
        $CORE_DIRTY = 1;
    }
    $cache->{days}   ||= {};
    $cache->{events} ||= [];

    my $extra_ai    = _split_csv( $cfg->{ai_user_agents} );
    my $want_terms  = _flag_on( $cfg->{search_terms} );       # SM336 item 7
    my $extra_noise = _split_csv( $cfg->{noise_paths} );

    my %live = map { (m{([^/]+)$})[0] => 1 } @{$files};
    if ( my @gone = grep { !$live{$_} } keys %{ $cache->{files} } ) {
        delete @{ $cache->{files} }{@gone};
        $CORE_DIRTY = 1;
    }

    my @batch;
    # SM1618: the budget ran out; later files wait for the next call. SM1643 F1: a call
    # that could not get the exclusive lock has spent its budget before it starts: it
    # reads no line, so everything unread is counted as remaining, and it says another
    # read is in progress ($INGEST{busy}).
    my $spent = $BUSY ? 1 : 0;
    $INGEST{busy} = 1 if $BUSY;
    for my $f ( @{$files} ) {
        my ($base) = $f =~ m{([^/]+)$};
        my $size = ( -s $f ) // 0;
        $INGEST{total_bytes} += $size; # SM1643: how much there is, so a page can say how much is read
        my $offset = $cache->{files}{$base} // 0;
        $offset = 0 if $offset > $size;    # rewritten/truncated: reprocess
        next unless $size > $offset;
        if ($spent) {
            $INGEST{remaining_bytes} += $size - $offset;
            $INGEST{remaining_files}++;
            next;
        }
        open my $fh, '<', $f
            or do { _cannot_read( 'a visitor log', $f ); next };
        seek $fh, $offset, 0;
        my $pos = $offset;
        $WORK{log_files_read}++;                         # SM342
        $WORK{log_bytes_read} += ( $size - $offset );    # SM342
        while ( my $line = <$fh> ) {
            last unless $line =~ /\n\z/;    # incomplete final line: next time
                # SM1618: checked BEFORE the line is taken, so a line the budget
                # stops at is left for the next call and the offset never passes it.
            if ( _budget_spent( $budget, $INGEST{lines} ) ) { $spent = 1; last }
            $INGEST{lines}++;
            $pos += length $line;
            my $r = eval { JSON::PP::decode_json($line) } or next;
            next unless ref $r eq 'HASH' && defined $r->{t};
            # P15: another domain's event, in a view of some domains
            next if $keep && !$keep->($r);

            # SM389: registries are counted, then dropped from the page path -
            # they are neither operator traffic nor a page view.
            my $ch = $r->{ch} // 'page';
            if ( $ch eq 'registry' ) {
                my @rt = gmtime( $r->{t} );
                my $rd = sprintf '%04d-%02d-%02d', $rt[5] + 1900, $rt[4] + 1, $rt[3];
                my $rb = $cache->{days}{$rd} ||= _new_day_bucket();
                $rb->{registry_hits}++;
                ( my $rn = ( $r->{p} // '' ) ) =~ s{\A.*/}{};
                $rn =~ s/\?.*\z//;
                $rb->{registry_by}{$rn}++ if length $rn && keys %{ $rb->{registry_by} } < 32;
                next;
            }
            # SM1203: the installed app's service worker keeping its copy of a
            # page (X-Lazysite-App: keep) is the app, not a second visit to it.
            # Counted on its own, like a registry, and kept off the page path.
            if ( $ch eq 'app' ) {
                my @at = gmtime( $r->{t} );
                my $ad = sprintf '%04d-%02d-%02d', $at[5] + 1900, $at[4] + 1, $at[3];
                my $ab = $cache->{days}{$ad} ||= _new_day_bucket();
                $ab->{app_hits}++;
                ( my $ap = ( $r->{p} // '' ) ) =~ s/\?.*\z//;
                $ab->{app_by}{$ap}++ if length $ap && keys %{ $ab->{app_by} } < 32;
                next;
            }
            next if $ch ne 'page';    # operator traffic out
            my $st = ( $r->{s} // 0 ) + 0;
            my @dt = gmtime( $r->{t} );
            push @batch, {
                day    => sprintf( '%04d-%02d-%02d', $dt[5] + 1900, $dt[4] + 1, $dt[3] ),
                path   => ( $r->{p} // '' ),
                status => $st,
                class => classify( ( $r->{p} // '' ), ( $r->{ua} // '' ), $extra_ai, $extra_noise, $st ),
                agent => ( ( $r->{ua} // '' ) =~ $AGENT_RE ? 1 : 0 ),    # SM1098
                    # SM336: same two facts, from the same user-agent, on the other
                    # ingester - so a site with either log source answers the same
                    # questions. The record's own path may carry a query too.
                device => _device_class( $r->{ua} // '' ),
                term   => (
                    $want_terms
                    ? _search_term( ( _split_query( $r->{p} // '' ) )[1] )
                    : undef
                ),
                token => ( $r->{v} // '' ),    # already an anonymised daily token
                pkey  => _promo_key( $r->{v}, $r->{ua} ),    # SM392
                bytes => ( ( $r->{b} // 0 ) + 0 ),           # SM335
                    # SM223: this request was REFUSED by an access decision. The
                    # status alone cannot say so - the anonymous refusal is a 302 to
                    # the login page, identical in the log to any other redirect.
                auth_refused => ( $r->{ar} ? 1 : 0 ),
                ref          => ( $r->{r} // '' ),
                t            => $r->{t} + 0,
            };
        }
        close $fh;
        $cache->{files}{$base} = $pos;
        $CORE_DIRTY = 1;
        if ($spent) {
            $INGEST{partial} = 1;
            $INGEST{remaining_bytes} += $size - $pos;
            $INGEST{remaining_files}++;
            $WORK{log_bytes_read} -= ( $size - $pos );
        }
    }
    $INGEST{partial} = 1 if $BUSY; # a busy answer is never the whole: the page asks again
    _tally_batch( $cache, \@batch, $cfg );    # SM213: two-pass (scanner + 404 split)
    return;
}

# SM1618: the budget for one call, from stats.conf. Seconds default to 10
# (0 = no time limit); lines default to none. The repair runs without one.
sub _ingest_budget {
    my ($cfg) = @_;
    return undef if $NO_BUDGET;
    my $secs = ( defined $cfg->{ingest_seconds} && $cfg->{ingest_seconds} =~ /\A\d+\z/ )
        ? $cfg->{ingest_seconds} + 0 : 10;
    my $lines = ( defined $cfg->{ingest_max_lines} && $cfg->{ingest_max_lines} =~ /\A\d+\z/ )
        ? $cfg->{ingest_max_lines} + 0 : 0;
    return undef unless $secs || $lines;
    return { deadline => ( $secs ? time() + $secs : 0 ), lines => $lines };
}

# True once the lines taken so far reach the line budget, or the deadline has
# passed (the clock is read every 64 lines).
sub _budget_spent {
    my ( $budget, $taken ) = @_;
    return 0 unless $budget;
    return 1 if $budget->{lines} && $taken >= $budget->{lines};
    return 1 if $budget->{deadline} && ( $taken & 63 ) == 0 && time() >= $budget->{deadline};
    return 0;
}

# SM1618: the reply fields for a partial read. Empty when the read finished, so
# a complete answer is exactly what it was before.
sub _partial_fields {
    return () unless $INGEST{partial};
    return (
        partial => JSON::PP::true,
        ingest  => {
            remaining_bytes => $INGEST{remaining_bytes},
            remaining_files => $INGEST{remaining_files},
            total_bytes     => ( $INGEST{total_bytes} // 0 ),    # SM1643
            lines_read      => $INGEST{lines},
            # SM1643 F1: present only when another call held the cache lock: this answer
            # is what was saved, nothing was read, and asking again later continues.
            ( $INGEST{busy} ? ( busy => JSON::PP::true ) : () ),
            note => (
                $INGEST{busy}
                ? 'Another read of the visitor log is in progress. This answer is what has been saved so far; ask again in a few seconds.'
                : 'The visitor log is read in steps. This answer covers what has been read so far; ask again to continue.'
            ),
        },
    );
}

# SM1618: persist, flush the trails and save the cache - except after a partial
# read, which saves the cache (the offsets are the progress) and nothing else:
# _persist_durable marks a closed day final the first time it sees it closed,
# and a day read only in part must not be finalised.
sub _finish_ingest {
    my ( $cache, $cfg ) = @_;
    return if $BUSY; # a call that holds no exclusive lock answers from what is saved and writes nothing
    unless ( $INGEST{partial} ) {
        _trails_preload( $cache, $cfg ); # F1b: nothing is written from rows that cannot be read
        _persist_durable( $cache, $cfg );
        _trails_flush( $cache, $cfg );    # SM393: before the cache is saved, so a
                                          # written trail is never held twice
    }
    # F2 (test seam): between the flush and the save of the core that no longer names the
    # trail files the flush used, which are still on disk.
    _test_pause( $INGEST{partial} ? 'save-partial' : 'save-final' );
    # SM1643: a call that changed nothing the cache holds saves nothing. Every
    # place that changes it sets $CORE_DIRTY; a cache that is not on disk yet
    # is always saved.
    _save_export_cache($cache) if $CORE_DIRTY || $INGEST{lines} || !-f _cache_path();
    return;
}

# SM216-2: fold the form-handler's append-only outcome log into the SAME
# day-buckets, so the durable rollups (and the report) show blocked-vs-stored
# per form. The form handler appends one JSON line per submission to
# lazysite/stats/form-events/<day>.jsonl {day,form,outcome[,reason]}; we track a
# per-file byte offset in the cache exactly as the first-party ingester does.
# The offset lives in the cache, so a cache reset (rotation / shape change) drops
# it alongside {days} and the events re-fold from zero into the rebuilt buckets -
# the aggregate stays idempotent. Counts only; no submission content is read.
sub _ingest_form_events {
    my ( $cache, $cfg ) = @_;
    my $dir = _stats_dir() . '/form-events';
    return unless -d $dir;
    opendir my $dh, $dir or return;
    my @files = sort grep { /^\d{4}-\d{2}-\d{2}\.jsonl\z/ } readdir $dh;
    closedir $dh;

    $cache->{form_files} ||= {};
    my %live = map { $_ => 1 } @files;
    if ( my @gone = grep { !$live{$_} } keys %{ $cache->{form_files} } ) {
        delete @{ $cache->{form_files} }{@gone};
        $CORE_DIRTY = 1;    # SM1643
    }

    for my $base (@files) {
        my $f      = "$dir/$base";
        my $size   = ( -s $f )                   // 0;
        my $offset = $cache->{form_files}{$base} // 0;
        $offset = 0 if $offset > $size;    # rewritten/truncated: reprocess
        next unless $size > $offset;
        open my $fh, '<', $f
            or do { _cannot_read( 'a form-event log', $f ); next };
        seek $fh, $offset, 0;
        my $pos = $offset;
        while ( my $line = <$fh> ) {
            last unless $line =~ /\n\z/;    # incomplete final line: next time
            $pos += length $line;
            my $r = eval { JSON::PP::decode_json($line) } or next;
            next unless ref $r eq 'HASH';
            my $day = $r->{day} // '';
            next unless $day =~ /^\d{4}-\d{2}-\d{2}\z/;
            my $form = $r->{form} // '';
            $form =~ s/[^a-zA-Z0-9_-]//g;
            next unless length $form;

            # Create the day-bucket with the full shape _tally_batch uses, so a
            # form-only day (blocks but no page traffic) is still safe for the
            # window loop and rollups.
            my $b  = $cache->{days}{$day} ||= _new_day_bucket();
            my $fb = $b->{forms}{$form}   ||= {
                stored      => 0,
                quarantined => 0,
                blocked     => {},
                invalid     => {},    # SM934
            };
            my $out = $r->{outcome} // '';
            if ( $out eq 'blocked' ) {
                my $reason = lc( $r->{reason} // 'other' );
                $reason =~ s/[^a-z_]//g;
                $reason ||= 'other';
                $fb->{blocked}{$reason}++;
            }

            # SM934: A DECLARED-RULE BREACH IS ITS OWN OUTCOME, not a block.
            #
            # `blocked` means an anti-spam control fired - its own comment in the
            # handler says so, and the report publishes it as "controls stopped
            # N". A visitor who mistyped their email met no control. Counting
            # both in one number would tell an operator their defences stopped
            # twenty things when twenty people made a typo, which is the
            # two-populations-in-one-counter fault SM941 spent a release
            # removing from the visitor report - repeating it here, in the same
            # release, would be hard to explain.
            #
            # Its own bucket rather than no bucket, because the count is useful:
            # a form refusing many submissions on one rule is either a rule
            # written wrong or a field nobody understands, and both are things
            # an owner should be able to see.
            elsif ( $out eq 'invalid' ) {
                my $reason = lc( $r->{reason} // 'other' );
                $reason =~ s/[^a-z_]//g;
                $reason ||= 'other';
                $fb->{invalid}{$reason}++;
            }
            elsif ( $out eq 'quarantined' ) { $fb->{quarantined}++; }
            elsif ( $out eq 'stored' )      { $fb->{stored}++; }
        }
        close $fh;
        $cache->{form_files}{$base} = $pos;
        $CORE_DIRTY = 1;                      # SM1643
    }
    return;
}

sub _export_assemble {
    my ( $cfg, $cache, $window, $source, %opt ) = @_;
    my $EVENT_CAP = 5000;    # matches both ingesters' event-stream cap

    # P15: an EPHEMERAL cache (one domain's view, built from the raw log for
    # this call) folds no form outcomes - they carry no domain - and is never
    # persisted, flushed or saved: the durable store stays the instance's.
    # SM216-2: fold form outcomes in
    _ingest_form_events( $cache, $cfg ) unless $opt{ephemeral} || $BUSY; # SM1643: a busy call folds nothing

    my $keep_from = _day_str( time() - 400 * 86400 );
    if ( my @old = grep { $_ lt $keep_from } keys %{ $cache->{days} } ) {
        delete $cache->{days}{$_} for @old;
        $CORE_DIRTY = 1;
    }
    # SM343: PERSIST FIRST, THEN SAVE. _persist_durable records which days it
    # has finalised, in the cache, so the marker has to exist before the cache
    # is written or it is lost every time and every closed day is rewritten on
    # every call - which is the write amplification the write-once rule existed
    # to avoid, reintroduced by the fix for it.
    unless ( $opt{ephemeral} ) {
      # SM1643 F1b: the window's visitor sets are read first, so a set file that cannot be
      # read whole stops the call before it writes anything.
        _preload_window_sets( $cache, $window );
        # SM213, SM393, SM1618: persist the day-buckets, flush trails, save the
        # cache (after a partial read: the cache only).
        _finish_ingest( $cache, $cfg );
    }

    # --- assemble the window view from the day-buckets ---
    my $from_day  = _day_str( time() - ( $window - 1 ) * 86400 );
    my $cutoff_ep = time() - $window * 86400;
    my ( %cls, %uips, %pages, %status, %ref_ext, %nf_pl, %forms, @by_day );
    my %cls_vis;                # SM941 AV3: visitors PER CLASS
    my %bases;                  # SM941 AV10: every basis in the window
    my ( %devices, %terms );    # SM336 items 6 and 7
    my %auth_ref;               # SM223: paths a visitor was turned away from
    my ( $hits, $ref_internal, $ref_direct, $nf_junk ) = ( 0, 0, 0, 0 );
    my ( $assets, $error_hits ) = ( 0, 0 );                                # SM941 AV2
    my $app_hits = 0;

    _ensure_sets( $cache, grep { $_ ge $from_day } keys %{ $cache->{days} } );    # SM1643

    for my $day ( sort keys %{ $cache->{days} } ) {
        next if $day lt $from_day;
        my $b = $cache->{days}{$day};
        _forms_fold( \%forms, $b->{forms} );    # SM216-2
        $cls{$_} += $b->{cls}{$_} for keys %{ $b->{cls} };

        # SM941 AV3: ONE POPULATION PER COUNTER, and this one had two.
        #
        # This summed $b->{ips} - EVERY class - and sat in the same `totals`
        # hash as $hits, which is one class. On opendigital.cc that published
        # 4,359 unique visitors across 4,241 visits: a unique visitor cannot
        # visit less than once, so the report contradicted itself in two
        # adjacent fields. The manager page's reader already read cls_ips and
        # its comment already said why; this is the same read, so the two
        # projections now answer the question the same way (SM335).
        #
        # The whole visitor set is still counted - per class, in
        # `traffic_classes[].visitors` below, which this change adds for the
        # purpose. Nothing is lost; it is just no longer added up across six
        # populations and labelled with the name of one of them.
        $uips{$_} = 1 for keys %{ $b->{cls_ips}{unattributed} || {} };
        for my $c ( keys %{ $b->{cls_ips} || {} } ) {
            $cls_vis{$c}{$_} = 1 for keys %{ $b->{cls_ips}{$c} };
        }

        # SM336 items 6 and 7. Both projections carry them, or an agent reading
        # the export and a sysop reading the page would answer the same
        # question differently - which is the whole of SM335.
        $devices{$_}  += $b->{device}{$_}  for keys %{ $b->{device} || {} };
        $terms{$_}    += $b->{sq}{$_}      for keys %{ $b->{sq}     || {} };
        $pages{$_}    += $b->{pages}{$_}   for keys %{ $b->{pages} };
        $status{$_}   += $b->{status}{$_}  for keys %{ $b->{status} };
        $ref_ext{$_}  += $b->{ref_ext}{$_} for keys %{ $b->{ref_ext} };
        $nf_pl{$_}    += $b->{nf_plausible}{$_} for keys %{ $b->{nf_plausible} || {} };
        $auth_ref{$_} += $b->{auth_refused}{$_} for keys %{ $b->{auth_refused} || {} };
        $bases{$_} = 1 for keys %{ $b->{basis} || {} };    # SM941 AV10
        $hits         += $b->{hits}         // 0;
        $assets       += $b->{asset_hits}   // 0;
        $app_hits     += $b->{app_hits}     // 0;
        $error_hits   += $b->{error_hits}   // 0;
        $ref_internal += $b->{ref_internal} // 0;
        $ref_direct   += $b->{ref_direct}   // 0;
        $nf_junk      += $b->{nf_junk}      // 0;
        push @by_day,    # SM330: derived, so a sixth class cannot be left off
            { date => $day, map { $_ => ( $b->{cls}{$_} // 0 ) } @CLASSES };
    }

    my $total_cls = 0;
    $total_cls += $_ for values %cls;
    my %class_out;
    for my $c (@CLASSES) {    # SM330: derived, not a fifth hand-written copy
        my $v = $cls{$c} // 0;
        $class_out{$c} = {
            visits => $v,
            share  => ( $total_cls ? sprintf( '%.3f', $v / $total_cls ) + 0 : 0 ),

            # SM941 AV3: the per-class visitor count the retired
            # `totals.unique_visitors`-over-all-classes was standing in for.
            # The manager page's projection has carried this since SM335; the
            # export did not, which is why summing `ips` looked like the only
            # way to say anything about visitors here.
            visitors => scalar keys %{ $cls_vis{$c} || {} },
        };
    }

    my $top_n = ( $cfg->{top_n} || 15 ) + 0;
    # SM340: an EXPLICIT projection, not the ring passed through. The ring is
    # internal working state and now carries fields the reconciliation below
    # needs - the referrer among them - which must not leave the machine
    # attached to a visitor token merely because they happen to be in the same
    # hash. Enumerating the output fields means adding one internally cannot
    # publish it by accident, which is SM330's lesson pointed the other way.
    my @events = map {
        { t => $_->{t},
            class   => $_->{class},
            path    => $_->{path},
            status  => $_->{status},
            visitor => $_->{visitor},
        }
    } grep { ( $_->{t} // 0 ) >= $cutoff_ep } @{ $cache->{events} };

    # SM213: the two horizons, stated explicitly so no consumer mistakes the capped
    # event SAMPLE for the (complete) aggregates. data_from = how far the durable
    # aggregates reach; sample = what the raw event ring actually covers.
    my @all_days = sort keys %{ $cache->{days} };
    my %month_pv;
    for my $day (@all_days) {
        my ($m) = $day =~ /^(\d{4}-\d{2})/;
        $month_pv{$m} += $cache->{days}{$day}{hits} // 0 if defined $m;
    }
    my @months = _month_series( \%month_pv );
    my ( $ev_from, $ev_to );
    for my $e ( @{ $cache->{events} } ) {
        my $t = $e->{t} // next;
        $ev_from = $t if !defined $ev_from || $t < $ev_from;
        $ev_to   = $t if !defined $ev_to   || $t > $ev_to;
    }

    # SM216-2: per-form delivery outcomes over the window - stored (delivered),
    # quarantined (stored but held from the bell), blocked (spam controls, by
    # reason). Lets the report say "controls stopped N" vs "nobody attacks us".
    my @form_delivery = map {
        my $fb = $forms{$_};
        my $bl = $fb->{blocked} || {};
        my $bt = 0;
        $bt += $_ for values %$bl;
        my $iv = $fb->{invalid} || {};    # SM934
        my $it = 0;
        $it += $_ for values %$iv;
        { form => $_,
            stored        => ( $fb->{stored}      // 0 ),
            quarantined   => ( $fb->{quarantined} // 0 ),
            blocked_total => $bt,
            blocked       => $bl,

            # SM934: refused for breaching a rule the form DECLARES, by rule.
            # Deliberately beside `blocked` and not inside it - see the fold.
            invalid_total => $it,
            invalid       => $iv,
        };
    } sort keys %forms;

    return {
        ok => JSON::PP::true,
        # SM941 AV10: 3, because `totals.human_visits` is GONE, `months` and
        # `traffic_classes` gained fields, and the classes are named
        # differently. One bump for all of it - the rename, the new class and
        # the moved traffic are ONE schema change, not four, and shipping them
        # apart would mean three releases each of which contradicts the last.
        schema_version => '3',
        # SM1618: present only when the read was cut short by its budget.
        ( $opt{ephemeral} ? () : _partial_fields() ),

        # SM907 AT6: WHICH LOGS WOULD NOT OPEN. Absent when every read was clean,
        # so a caller that finds it knows the counts below are short by an unknown
        # amount rather than describing a quiet site.
        ( @LOGS_UNREADABLE
            ? ( logs_unreadable => [ _unique(@LOGS_UNREADABLE) ] )
            : () ),
        # SM391: which ruleset classified these. Beside schema_version because
        # it answers the same kind of question about the same numbers.
        classifier_version => $CLASSIFIER_VERSION,

        # SM941 AV10: THE BASIS, AND WHETHER THIS WINDOW SPANS A CHANGE OF IT.
        #
        # The day files have carried `counting_basis` since SM338, and the day
        # rollup publishes it - but THIS report, the one an operator and an
        # agent actually read, published neither. So the instrument that exists
        # to answer "did the numbers change or did the counting change" could
        # not be consulted from the output that raises the question.
        #
        # `counting_basis_in_window` is a LIST because a window can legitimately
        # straddle an upgrade. More than one entry means the totals below add
        # together days counted differently, and the step in the series is the
        # upgrade rather than the traffic. Basis 4 drops counts sharply (SM941),
        # so this release is exactly the case that needs saying.
        counting_basis           => $COUNTING_BASIS,
        counting_basis_in_window => [ sort { $a <=> $b } keys %bases ],
        source                   => $source,
        generated                => POSIX::strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime ),
        window    => { days => $window, from => $from_day, to => _day_str( time() ) },
        data_from => ( @all_days ? $all_days[0] : undef ),
        # SM941 AV2/AV3/AV4: FOUR COUNTERS, EACH NAMING ITS OWN POPULATION.
        #
        # `human_visits` is GONE. It was the same scalar as `pageviews` - one
        # name read as "people" and the other as "requests", and an operator
        # comparing them was comparing a number with itself. AV4 ruled that one
        # name goes rather than both being filled from different counters,
        # because there was only ever one counter.
        #
        #   pageviews + asset_hits + error_hits == traffic_classes.unattributed.visits
        #
        # checkable from this output, which is the closing condition SM941 asked
        # for. `unique_visitors` is now ONE class, matching `pageviews` beside it.
        totals => {
            pageviews       => $hits,
            asset_hits      => $assets,
            error_hits      => $error_hits,
            unique_visitors => scalar keys %uips,
            ( $app_hits ? ( app_hits => $app_hits ) : () ),    # SM1203
        },
        traffic_classes => \%class_out,
        by_day          => \@by_day,
        months          => \@months,

        # SM941 AV5: WHICH FIELDS THE WINDOW GOVERNS.
        #
        # `months` is not window-scoped, and that is deliberate - a 7-day window
        # showing one month of history would make the field useless. But the
        # report said so NOWHERE, so a reader comparing `by_day` (which IS
        # scoped) against `months` found more traffic in the months than the
        # window admits and reasonably read it as a leak. This is the one SM941
        # finding that was correct behaviour reading as broken.
        #
        # Enumerated per field rather than marked on the two that prompted the
        # question, because the next reader will ask it about a third. Stated as
        # data, not reshaped into the fields themselves - a consumer reading
        # `months` as a list still reads it as a list.
        window_scoped => {
            by_day          => JSON::PP::true,
            totals          => JSON::PP::true,
            traffic_classes => JSON::PP::true,
            top_pages       => JSON::PP::true,
            referrers       => JSON::PP::true,
            status_codes    => JSON::PP::true,
            devices         => JSON::PP::true,
            search_terms    => JSON::PP::true,
            not_found       => JSON::PP::true,
            auth_refused    => JSON::PP::true,
            form_delivery   => JSON::PP::true,
            months          => JSON::PP::false,    # ALL months on record
            data_from       => JSON::PP::false,    # the durable horizon
        },

        # SM941 AV2: WHICH CALLERS EACH FIELD COUNTS.
        #
        # The third invariant AV1 asked for was "status_codes sums to a
        # population the report names", and writing that test is what found
        # this: `status_codes` counts the `unattributed` class ONLY - the
        # increment sits below _apply_event's early return - and the report
        # said so nowhere. Nine requests in a fixture produced six statuses
        # with nothing to explain the other three.
        #
        # That is the right BEHAVIOUR, kept deliberately: a scanner sweep would
        # otherwise bury a site's real 404s under thousands of probe misses,
        # and `not_found.junk_count` already reports those separately. What was
        # missing was the denominator, and an unnamed denominator is the whole
        # of SM888 S3 - four figures on one screen, each a count of something
        # different, none of them saying which.
        #
        # So every published counter names its population here, in one place a
        # reader can check, rather than in prose next to each field. The ones
        # that count EVERYBODY need it most: a reader dividing `auth_refused`
        # by `pageviews` is dividing across two populations.
        populations => {
            pageviews       => 'unattributed',
            asset_hits      => 'unattributed',
            error_hits      => 'unattributed',
            unique_visitors => 'unattributed',
            top_pages       => 'unattributed',
            status_codes    => 'unattributed',
            referrers       => 'unattributed',
            devices         => 'unattributed',
            search_terms    => 'unattributed',
            not_found       => 'unattributed',
            by_day          => 'all classes, broken down',
            traffic_classes => 'all classes, broken down',
            months          => 'unattributed',
            auth_refused    => 'all callers',
            events          => 'all callers',
        },

        # `events` is ABSENT from the window map on purpose. It is filtered to the
        # window AND bounded by the ring cap, so neither value is true: `true`
        # would claim it covers the window and `false` would claim it ignores
        # it. `sample` and `events_capped` below answer it properly, which is
        # why a third boolean here would be the wrong instrument.
        top_pages => _topn( \%pages, $top_n ),
        referrers => { direct => $ref_direct, internal => $ref_internal, external => _topn( \%ref_ext, $top_n ) },
        status_codes => { map { ( $_ => $status{$_} ) } keys %status },
        devices      => {%devices},                                        # SM336 item 6
        ( %terms ? ( search_terms => _topn( \%terms, $top_n ) ) : () ),    # SM336 item 7
        not_found => {
            # SM941: `unattributed` hit a missing page - the group that may
            # contain people, as opposed to the scanner chorus below it.
            plausible  => _topn( \%nf_pl, $top_n ),
            junk_count => $nf_junk,                   # scanner-chorus 404s (count only)
        },
        # SM223: paths a visitor was TURNED AWAY from, as opposed to paths that
        # were missing. A file appearing here that the operator believes is
        # public is the signal that an ACL entry written to govern authoring is
        # now also governing reading - the upgrade risk of extending the read
        # list to the public path, made visible whenever it bites rather than
        # only in the release notes of the version that changed it.
        auth_refused  => _topn( \%auth_ref, $top_n ),
        events        => \@events,
        form_delivery => \@form_delivery,            # SM216-2: blocked vs stored per form
        sample        => {
            from  => ( defined $ev_from ? _day_str($ev_from) : undef ),
            to    => ( defined $ev_to   ? _day_str($ev_to)   : undef ),
            count => scalar @{ $cache->{events} },
        },
        events_capped => ( @{ $cache->{events} } >= $EVENT_CAP ? JSON::PP::true : JSON::PP::false ),

        # SM342: the work this call did, so a regression in EFFORT is visible
        # without a stopwatch and without a fast disk to hide it.
        work => {%WORK},
        # SM941 AV6/R8: WHAT `unattributed` MEANS, where the person reading the
        # numbers will see it.
        #
        # The old text said the aggregates were "complete" while publishing two
        # different totals for the same thing, which is how the report came to
        # assert its own correctness and be wrong. It now says which fields the
        # window governs (see `window_scoped`), that the counters sum, and - the
        # part that matters - that `unattributed` is an UPPER BOUND on people
        # rather than a count of them.
        #
        # This is the honest form of what used to be called `human`. We cannot
        # know a request came from a person; we can know when it did not. So the
        # class is everything left after the exclusions, it is named for that,
        # and the note says so instead of the field name making a promise the
        # code never checked.
        notes =>
            'Aggregated, IP-anonymised, no filesystem paths. '
            . '"unattributed" is traffic no rule could attribute to automation - an UPPER BOUND on real people, not a count of them: anything a person did is in here, and so is any automation that declared nothing and behaved like a browser. Requests with no user-agent are "no_agent" and are counted OUTSIDE it. '
            . 'totals.pageviews + totals.asset_hits + totals.error_hits == traffic_classes.unattributed.visits, and totals.unique_visitors counts the "unattributed" class alone (per-class counts are in traffic_classes). '
            . 'See "window_scoped" for which fields the window governs; "events"/"sample" is a bounded recent SAMPLE, not the dataset. '
            . 'counting_basis 4 (SM941): counts here are NOT comparable with a day recorded under an earlier basis.',
    };
}
