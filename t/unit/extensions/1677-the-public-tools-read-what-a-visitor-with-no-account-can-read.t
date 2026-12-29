#!/usr/bin/perl
# SM1662 step 3: THE PUBLIC TOOLS EXTENSION'S FIVE READ TOOLS READ WHAT A VISITOR WITH
# NO ACCOUNT CAN READ, AND NOTHING ELSE, FOR EVERY CALLER.
#
# The real door (lazysite-mcp.pl) is run as a subprocess against a temporary site
# with `mcp_public` on and the shipped `publictools` extension switched on, and no
# Authorization header. The pages are real: the site's own engine answers each
# request (the extension runs it as a child), and the table descriptors are real
# files read by the data modules. Where a test needs to see the child itself (its
# environment, whether one ran, a child that is slow or loud) a stub processor
# stands in for the engine through LAZYSITE_PROCESSOR, the finder's first choice.
#
# Held, one subtest each:
#   - a plain page is found and read, with its date and author;
#   - a page with `auth`, with `auth_groups`, behind a payment, under an address
#     rule, under an ACL rule, a draft: none is found by search, and each is
#     answered by publictools_read_page exactly as an absent page is, compared whole;
#     `search: false` is not found by search;
#   - the same calls by a verified account that holds rights to those pages get the
#     same answers as the public caller;
#   - identity variables in the door's own environment do not alter the answers, and
#     the child's whole environment is the allow-list, an account's header included;
#   - page values that are refused, none of which runs a child;
#   - tables: one a visitor may not read is not listed and reads as absent (also a
#     table that does not exist, and one with a read list); a readable one is
#     listed and read with the row limit, the more-exist mark, its row condition;
#   - publictools_site returns the organisation entry and site_url and nothing else;
#   - with the extension off each tool is the door's ordinary 401;
#   - an argument with a newline and a forged log line reaches neither the error log
#     nor the syslog copy, nor the audit log, at the default log level;
#   - a child past its time limit and a child past the output cap are answered as a
#     bounded refusal, and the slow child is gone.
#
# Sabotage (each seen red, each restored byte for byte): build the child's
# environment by copying %ENV; drop the 200 test from read_page; drop the
# may_read test from the table read; drop the argument validation of page.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use File::Copy     qw(copy);
use JSON::PP       qw(decode_json encode_json);
use Time::HiRes    qw(time);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                    qw(site_tempdir repo_root run_child run_processor);
use Lazysite::Manager::Extensions qw(action_extension_enable action_extension_disable);
use Lazysite::Extensions::Declared qw(unmirror);

delete $ENV{LAZYSITE_LOG_LEVEL};    # the default level: a test at ERROR hid a leak
my $root = repo_root();

sub spit { my ( $p, $c ) = @_; make_path( dirname($p) ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

# The index build asks that a hook's module is found nowhere on @INC but the site's own
# payload lib; this process carries the repository's payload libs for its own use lines
# (TestHelper), which a site's processes never do, so the build is run without them.
sub toggle {
    my ($code, @a) = @_;
    local @INC = grep { ref || !m{/extensions/[A-Za-z0-9_-]+/lib\z} } @INC;
    return $code->(@a);
}

# ---- the site -----------------------------------------------------------------------

my $d = site_tempdir( extensions => 1 );
my $base = dirname($d);
make_path( "$d/lazysite/auth", "$d/lazysite/db/tables", "$d/lazysite/logs" );

spit( "$d/lazysite/lazysite.conf", <<'CONF' );
site_name: The Test Cooperative
site_type: LocalBusiness
site_address: 1 High Street, Testville
site_phone: +44 1632 960000
site_email: hello@site.example
site_url: https://site.example
control_api_enabled: true
mcp_enabled: true
mcp_public: true
mcp_public_read_per_address_hour: 100000
mcp_public_read_per_hour: 100000
secret_setting_nobody_should_see: leak-canary-7731
CONF
spit( "$d/users-stub.pl", <<'STUB' );
use strict; use warnings; use JSON::PP qw(encode_json decode_json);
my $in = do { local $/; <STDIN> };
my $r  = eval { decode_json($in) } || {};
my $u  = $r->{username} // '';
print( encode_json( { ok => 0, error => 'unknown' } ) ), exit 0 if $u =~ /unknown/;
print encode_json( { ok => 1, settings => { ui => 0, mcp => 1 } } );
STUB
chmod 0755, "$d/users-stub.pl";

copy( "$root/starter/search-results.md", "$d/search-results.md" ) or die "copy: $!";
spit( "$d/index.md",  "---\ntitle: Home\n---\nWelcome home.\n" );
spit( "$d/404.md",    "---\ntitle: Not Found\n---\nNot found.\n" );
spit( "$d/public.md", <<'MD' );
---
title: The Public Page & Friends
subtitle: Open to all
date: 2026-12-01
author: Ada Writer
---

The zebrafish swims in the open. This is public prose about the zebrafish.
MD
spit( "$d/quoted.md", "---\ntitle: 'Say \"hi\" \\ bye'\n---\n\nA short page.\n" );
spit( "$d/nosearch.md", "---\ntitle: Hidden From Search\nsearch: false\n---\n\nA zebrafish page kept out of search but open to read.\n" );
spit( "$d/auth.md",     "---\ntitle: Needs Sign-in\nauth: required\n---\n\nThe zebrafish of the members, signed in only.\n" );
spit( "$d/groups.md",   "---\ntitle: Staff Only\nauth: required\nauth_groups:\n  - staff\n---\n\nThe zebrafish of the staff room.\n" );
spit( "$d/pay.md", "---\ntitle: Paid\nsubtitle: Buy the guide\ndate: 2026-11-05\npayment: required\npayment_amount: 0.05\npayment_currency: USD\npayment_network: base\npayment_address: 0x0000000000000000000000000000000000000000\n---\n\nThe zebrafish behind a payment.\n" );
spit( "$d/drafts/page.md", "---\ntitle: A Draft\n---\n\nThe zebrafish of an unfinished page.\n" );
spit( "$d/internal/page.md", "---\ntitle: Office Only\n---\n\nThe zebrafish of the office network.\n" );
spit( "$d/members/page.md",  "---\ntitle: Members Only\n---\n\nThe zebrafish of the members rule.\n" );
spit( "$d/lazysite/auth/address-profiles.json", encode_json( { office => { entries => [ { cidr => '203.0.113.0/24', note => '' } ] } } ) );
spit(
    "$d/lazysite/auth/acls.json",
    encode_json(
        {   internal => { owner => 'x', addresses => ['office'] },
            members  => { owner => 'x', read      => ['tk'] },
            drafts   => { owner => 'x', draft => JSON::PP::true() },
            'lazysite/db/tables/readlist' => { owner => 'x', read => ['alice'] },
        }
    )
);

# Tables, real descriptors and rows.
spit( "$d/lazysite/db/tables/open.yaml", <<'Y' );
title: Open
public: true
key: slug
default_order: slug
where: status != hidden
fields:
  slug:
    type: text
  name:
    type: text
  status:
    type: text
Y
spit( "$d/lazysite/db/tables/closed.yaml", "title: Closed\nkey: slug\nfields:\n  slug:\n    type: text\n  secret:\n    type: text\n" );
spit( "$d/lazysite/db/tables/readlist.yaml", "title: Readlist\npublic: true\nkey: slug\nfields:\n  slug:\n    type: text\n" );

# The extensions: the data extension and the one under test.
$Lazysite::Manager::Extensions::DOCROOT = $d;
unmirror();
ok( toggle( \&action_extension_enable, 'extensions/data.pl' )->{ok}, 'the data extension is on' );
my $en = toggle( \&action_extension_enable, 'extensions/publictools.pl' );
ok( $en->{ok}, 'the public tools extension is on' ) or diag explain $en;

{
    require Lazysite::Data::Tables;
    Lazysite::Data::Tables::apply_schema( $d, $_ ) for qw(open closed readlist);
    for my $n ( 1 .. 5 ) {
        Lazysite::Data::Tables::insert_row( $d, 'open', { slug => "r$n", name => "Row $n", status => 'ok' } );
    }
    Lazysite::Data::Tables::insert_row( $d, 'open', { slug => 'r6', name => 'Hidden Row', status => 'hidden' } );
    Lazysite::Data::Tables::insert_row( $d, 'closed',   { slug => 'c1', secret => 'closed-canary-5512' } );
    Lazysite::Data::Tables::insert_row( $d, 'readlist', { slug => 'l1' } );
}

# A stub engine, found first by the finder through LAZYSITE_PROCESSOR.
my $stub = "$base/stub/lazysite-processor.pl";
spit( $stub, <<'STUB' );
use strict; use warnings; use JSON::PP qw(encode_json);
my $d = $ENV{DOCUMENT_ROOT};
if ( open my $fh, '>>', "$d/child-ran" ) { print {$fh} "$ENV{REDIRECT_URL}\n"; close $fh }
if ( open my $fh, '>', "$d/child-env.json" ) { print {$fh} encode_json( {%ENV} ); close $fh }
my $u = $ENV{REDIRECT_URL} // '';
if ( $u =~ /sleepy/ ) {
    if ( open my $fh, '>', "$d/sleepy-pid" ) { print {$fh} $$; close $fh }
    sleep 6;
}
if ( $u =~ /big-404/ ) { print "Status: 404 Not Found\r\nContent-Type: text/html\r\n\r\n"; print 'x' x 200000; exit 0 }
if ( $u =~ /big/ )     { print "Status: 200 OK\r\nContent-Type: text/markdown\r\n\r\n"; print 'x' x 200000; exit 0 }
print "Status: 200 OK\r\nContent-Type: text/markdown; charset=utf-8\r\n\r\n---\ntitle: \"Stub\"\n---\n\nstub body\n";
STUB
my %STUB = ( LAZYSITE_PROCESSOR => "$base/stub/x" );

sub set_conf {
    my ( $path, %kv ) = @_;
    my $conf = slurp($path);
    for my $k ( keys %kv ) { $conf =~ s/^\Q$k\E\s*:[^\n]*\n//mg }
    $conf .= "$_: $kv{$_}\n" for grep { defined $kv{$_} } sort keys %kv;
    spit( $path, $conf );
    return;
}

my $rpc = 0;
my $TK  = 'Bearer tk:lzs_x';

sub mcp_raw {
    my ( $auth, $method, $params, %o ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => ++$rpc, method => $method, params => $params // {} } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_AUTHORIZATION REDIRECT_HTTP_AUTHORIZATION)};
    $ENV{DOCUMENT_ROOT}       = $d;
    $ENV{REQUEST_METHOD}      = 'POST';
    $ENV{CONTENT_LENGTH}      = length $body;
    $ENV{REMOTE_ADDR}         = $o{addr} // '192.0.2.77';
    $ENV{HTTP_HOST}           = 'site.example';
    $ENV{LAZYSITE_USERS_TOOL} = "$d/users-stub.pl";
    $ENV{HTTP_AUTHORIZATION}  = $auth if defined $auth;
    $ENV{$_}                  = $o{env}{$_} for keys %{ $o{env} || {} };
    my $r = run_child( [ $^X, "-I$root/lib", "$root/lazysite-mcp.pl" ], stdin => $body );
    my ($jb)     = $r->{out} =~ /\r?\n\r?\n(.*)/s;
    my ($status) = $r->{out} =~ /^Status: (\d+)/m;
    my $data = eval { decode_json( $jb // '' ) } // { _raw => $r->{out}, _err => $r->{err} };
    return ( $data, $r->{out}, $status // 200, $r->{err} );
}

sub call {
    my ( $auth, $name, $args, %o ) = @_;
    return mcp_raw( $auth, 'tools/call', { name => $name, arguments => $args // {} }, %o );
}

# The answer a tool gave, as the door sends it, with the request id taken out.
sub answer {
    my ($resp) = @_;
    my %c = %{$resp};
    delete $c{id};
    # The text part is the same JSON in the order Perl happened to hold the keys: compared decoded.
    my $text;
    if ( ref $c{result} eq q(HASH) ) {
        $c{result} = { %{ $c{result} } };
        $text = delete $c{result}{content};
        $text = ref $text eq q(ARRAY) ? $text->[0]{text} : undef;
    }
    $c{text} = eval { decode_json($text) } if defined $text;
    return \%c;
}

sub res { my ($resp) = @_; return $resp->{result}{structuredContent} // {} }

sub reset_state { unlink "$d/child-ran", "$d/child-env.json", "$d/sleepy-pid", "$d/syslog-dump", "$d/lazysite/logs/audit.log"; return }

my @GATED = qw(/auth /groups /pay /internal/page /members/page /drafts/page);

# ---- a plain page is found and read -----------------------------------------------------

subtest 'a plain public page is found by search and read, with its date and author' => sub {
    my ($s) = call( undef, 'publictools_search', { q => 'zebrafish' } );
    my $r = res($s);
    ok( $r->{ok}, 'the search answers' ) or diag explain $s;
    my %hit = map { $_->{address} => $_ } @{ $r->{hits} || [] };
    ok( $hit{'/public'}, 'the public page is a hit' ) or diag explain $r;
    is( $hit{'/public'}{title}, 'The Public Page & Friends', 'with its title' );
    is( $hit{'/public'}{date},  '2026-12-01',      'and its date' );
    like( $hit{'/public'}{description}, qr/zebrafish/, 'and a description' );
    is( $r->{count}, scalar @{ $r->{hits} }, 'count is the number of hits' );
    ok( @{ $r->{hits} } <= 20, 'at most 20 hits' );

    my ($p) = call( undef, 'publictools_read_page', { page => '/public' } );
    my $g = res($p);
    ok( $g->{ok}, 'the read answers' ) or diag explain $p;
    is( $g->{address},  '/public',         'the address is a field' );
    is( $g->{title},    'The Public Page & Friends', 'title' );
    is( $g->{subtitle}, 'Open to all',     'subtitle' );
    is( $g->{date},     '2026-12-01',      'date' );
    is( $g->{author},   'Ada Writer',      'author' );
    like( $g->{text}, qr/The zebrafish swims in the open/, 'the prose' );
    ok( !$g->{truncated}, 'not cut' );
    ok( JSON::PP::is_bool( $g->{truncated} ), 'and the cut mark is a boolean' );
    unlike( encode_json($g), qr/\A\{"[^}]*"auth"/, 'no other front matter is carried' );

    # The same page, asked without the leading slash, and the home page.
    my ($p2) = call( undef, 'publictools_read_page', { page => 'public' } );
    is( res($p2)->{address}, '/public', 'an address without the slash is read, and reported with it' );
    my ($h) = call( undef, 'publictools_read_page', { page => '/' } );
    is( res($h)->{title}, 'Home', 'the home page is read at /' ) or diag explain $h;

    my ($qp) = call( undef, 'publictools_read_page', { page => '/quoted' } );
    is( res($qp)->{title}, 'Say "hi" \\ bye', 'a title with a quote and a backslash is read back as written' ) or diag explain $qp;

    # A page kept out of search is open to read.
    my ($n) = call( undef, 'publictools_read_page', { page => '/nosearch' } );
    ok( res($n)->{ok}, 'a search: false page is read' ) or diag explain $n;
};

subtest 'search: false and every gated page but the paid one is absent from search' => sub {
    my ($s) = call( undef, 'publictools_search', { q => 'zebrafish' } );
    my @addr = map { $_->{address} } @{ res($s)->{hits} };
    ok( scalar(@addr) >= 1, 'search finds the public page' );

    # SM1672 (ruled 28 December 2026, "list, no excerpt"): a paid page is not found by a
    # word only its body holds, so it is absent from this list as every gated page is.
    # It is listed by its title (held in the next subtest), never by its text.
    for my $g ( '/nosearch', @GATED ) {
        ok( !grep( { $_ eq $g } @addr ), "$g is not found" );
    }
    is_deeply( \@addr, ['/public'], 'only the public page is found' ) or diag explain \@addr;

    # The control: the same words, asked of the engine WITH an identity, find the
    # members' page, and a request from the office's address reads the office page. So
    # the absence above is the door's, and the words are there.
    my $out = run_processor(
        $d, '/search-results',
        QUERY_STRING => 'q=zebrafish', HTTP_X_REMOTE_USER => 'tk', HTTP_X_REMOTE_GROUPS => 'staff',
        LAZYSITE_AUTH_TRUSTED => '1',
    );
    like( $out, qr{href="/auth"}, 'control: a trusted identity is found the auth page' );
    like( $out, qr{href="/members/page"}, 'control: and the members page' );
    my $office = run_processor( $d, '/internal/page', REMOTE_ADDR => '203.0.113.9' );
    like( $office, qr/zebrafish of the office network/, 'control: the office address reads the office page' );
    my $other = run_processor( $d, '/internal/page', REMOTE_ADDR => '192.0.2.77' );
    unlike( $other, qr/zebrafish of the office network/, 'and another address does not' );
};

# ---- a paid page is listed by its title and by nothing of its text (SM1672) ----------------

subtest 'a paid page is found by its title, shown with its subtitle and date, and no body text' => sub {
    my ($s) = call( undef, 'publictools_search', { q => 'Paid' } );
    my $r = res($s);
    ok( $r->{ok}, 'the search answers' ) or diag explain $s;
    my %hit = map { $_->{address} => $_ } @{ $r->{hits} || [] };
    ok( $hit{'/pay'}, 'the paid page is found by a word of its title' ) or diag explain $r;
    is( $hit{'/pay'}{title},       'Paid',          'with its title' );
    is( $hit{'/pay'}{description}, 'Buy the guide', 'its description the author\'s subtitle, no excerpt' );
    is( $hit{'/pay'}{date},        '2026-11-05',    'and its date' );
    unlike( encode_json($r), qr/zebrafish|behind a payment/, 'no text of its body is anywhere in the answer' );
    my ($b) = call( undef, 'publictools_search', { q => 'zebrafish' } );
    ok( !grep( { $_->{address} eq '/pay' } @{ res($b)->{hits} || [] } ), 'a word only its body holds does not find it' );
};

# ---- a gated page is answered as an absent page ----------------------------------------------

subtest 'every gated page reads exactly as an absent page does, compared whole' => sub {
    my ($absent) = call( undef, 'publictools_read_page', { page => '/no-such-page-at-all' } );
    my $want = answer($absent);
    ok( $absent->{result}{isError}, 'an absent page is an error answer' );
    is( res($absent)->{kind}, 'not-found', 'of kind not-found' );
    for my $g (@GATED) {
        my ($j) = call( undef, 'publictools_read_page', { page => $g } );
        is_deeply( answer($j), $want, "$g is answered as an absent page" ) or diag explain $j;
    }

    # What is said does not echo the address and gives no reason.
    unlike( encode_json($want), qr/no-such-page|sign|payment|draft|address|group|forbidden|login/i, 'the answer carries no reason and no echo' );
};

subtest 'a verified account holding rights to those pages is answered as the public is' => sub {
    my @calls = (
        [ publictools_search    => { q => 'zebrafish' } ],
        [ publictools_read_page => { page => '/public' } ],
        ( map { [ publictools_read_page => { page => $_ } ] } ( @GATED, '/nothing-here' ) ),
        [ publictools_list_tables => {} ],
        [ publictools_read_table  => { table => 'open', limit => 2 } ],
        [ publictools_read_table  => { table => 'closed' } ],
        [ publictools_site        => {} ],
    );
    for my $c (@calls) {
        my ( $name, $args ) = @$c;
        my ($pub) = call( undef, $name, $args );
        my ($acc) = call( $TK,   $name, $args );
        my $label = $name . ' ' . ( join ',', map { "$_=$args->{$_}" } sort keys %$args );
        ok( $pub->{result}, "$label: the public call answers" ) or diag explain $pub;
        is_deeply( answer($acc), answer($pub), "$label: the account is answered as the public is" );
    }

    # The account does hold rights to the ACL page: the web face gives it the page.
    my $out = run_processor( $d, '/members/page', HTTP_X_REMOTE_USER => 'tk', LAZYSITE_AUTH_TRUSTED => '1' );
    like( $out, qr/zebrafish of the members rule/, 'control: the account may read the members page on the web face' );
};

# ---- the child's environment ---------------------------------------------------------------------

subtest 'identity in the door\'s environment does not reach the child, and the child sees an allow-list' => sub {
    my %ident = (
        HTTP_X_REMOTE_USER => 'tk', HTTP_X_REMOTE_GROUPS => 'staff,members', LAZYSITE_AUTH_TRUSTED => '1',
        HTTP_COOKIE => 'lazysite_session=abc; other=1', HTTP_X_FORWARDED_FOR => '203.0.113.9',
        LAZYSITE_AUTH_SID => 'sid-1', LAZYSITE_ACTING_USER => 'tk', HTTP_X_REMOTE_NAME => 'T K',
        REDIRECT_HTTP_AUTHORIZATION => 'Bearer tk:lzs_x', HTTP_X_PAYMENT_VERIFIED => '1',
        LAZYSITE_AUTH_NO_PASSWORD => '1', HTTP_X_CSRF_TOKEN => 'tok',
    );

    # The real engine: the gated pages are still not found, and an identity that the
    # engine would honour is not honoured because it never arrives.
    my ($absent) = call( undef, 'publictools_read_page', { page => '/nothing-here' } );
    for my $g ( '/auth', '/groups', '/members/page' ) {
        my ($j) = call( undef, 'publictools_read_page', { page => $g }, env => \%ident );
        is_deeply( answer($j), answer($absent), "$g: still not found with identity in the door's environment" ) or diag explain $j;
    }
    my ($s) = call( undef, 'publictools_search', { q => 'zebrafish' }, env => \%ident );
    is_deeply( [ map { $_->{address} } @{ res($s)->{hits} } ], ['/public'], 'and search finds only the public page' );

    # The stub engine: what the child's environment is, whole.
    reset_state();
    my %allowed = map { $_ => 1 } qw(
        DOCUMENT_ROOT GATEWAY_INTERFACE REQUEST_METHOD REDIRECT_URL REQUEST_URI QUERY_STRING REMOTE_ADDR
        PATH PERL5LIB TZ TZDIR LANG LC_ALL HTTP_HOST SERVER_NAME SERVER_PORT HTTPS REQUEST_SCHEME
        LAZYSITE_LOG_LEVEL LAZYSITE_LOG_FORMAT LAZYSITE_SYSLOG_DUMP LAZYSITE_SYSLOG_FACILITY
        LAZYSITE_FORWARD_AUDIT LAZYSITE_FORWARD_DIAGNOSTICS LAZYSITE_CACHE_DIR LAZYSITE_EXTENSION_DIRS LAZYSITE_DEV_SERVER
    );
    for my $who ( [ public => undef ], [ account => $TK ] ) {
        reset_state();
        my ($j) = call( $who->[1], 'publictools_read_page', { page => '/anything' }, addr => '192.0.2.88', env => { %ident, %STUB } );
        ok( res($j)->{ok}, "$who->[0]: the stub engine answered" ) or diag explain $j;
        my $env = eval { decode_json( slurp("$d/child-env.json") ) } || {};
        ok( keys %$env, "$who->[0]: the child ran and wrote its environment" );
        my @extra = grep { !$allowed{$_} } sort keys %$env;
        is_deeply( \@extra, [], "$who->[0]: every variable in the child's environment is on the allow-list" );
        for my $k ( ( sort keys %ident ), 'HTTP_AUTHORIZATION' ) {
            ok( !exists $env->{$k}, "$who->[0]: $k is absent from the child" );
        }
        is( $env->{REQUEST_METHOD}, 'GET',         "$who->[0]: a GET" );
        is( $env->{REMOTE_ADDR},    '192.0.2.88',  "$who->[0]: the peer is the caller's address" );
        is( $env->{REDIRECT_URL},   '/anything.md', "$who->[0]: the source alternate is asked" );
        is( $env->{QUERY_STRING},   '',            "$who->[0]: no query" );
        is( $env->{DOCUMENT_ROOT},  $d,            "$who->[0]: the site's document root" );
    }
};

# ---- page values that are refused ---------------------------------------------------------------------

subtest 'a page value that is not a site-relative address is refused and runs no child' => sub {
    reset_state();
    my @bad = (
        '..', '/a..b', '/../etc/passwd', '/a/../b', 'a/..', 'http://evil.example/x', 'https://evil.example', '//evil.example/x',
        'ftp://x/y', '/page?x=1', '/page#frag', "/pa\0ge", "/pa\nge", "/pa\rge", "/pa\tge", 'x' x 300, '/' . ( 'y' x 250 ),
        '/.hidden', '/a/.git/config', '/a//b', '/a/', '/a b', '/a%2e%2e/b', '/a\\b', '', ' ', '/page.md', '/page.html', '/page.url', '/page.MD',
        "/\x{e9}", '/a;b', '/a:b', '@x',
    );
    my %seen;
    for my $v (@bad) {
        my $label = join '', map { $_ =~ /[ -~]/ ? $_ : sprintf( '\\x%02x', ord $_ ) } split //, substr( $v, 0, 30 );
        my ($j) = call( undef, 'publictools_read_page', { page => $v }, env => \%STUB );
        my $r = res($j);
        ok( !$r->{ok}, "refused: '$label'" ) or diag explain $j;
        is( $r->{kind}, 'invalid', "'$label' is an invalid argument" );
        $seen{ $r->{error} // '' }++;
    }
    is( scalar( keys %seen ), 1, 'one fixed sentence, which repeats no argument' ) or diag explain \%seen;
    ok( !-e "$d/child-ran", 'no child ran for any of them' ) or diag slurp("$d/child-ran");

    for my $v ( [], {}, undef ) {
        my ($j) = call( undef, 'publictools_read_page', { page => $v }, env => \%STUB );
        ok( !res($j)->{ok} || $j->{error}, 'a page that is not a string is refused' );
    }
    ok( !-e "$d/child-ran", 'and no child ran for those either' );

    my ($ok) = call( undef, 'publictools_read_page', { page => '/a-fine/page-1_x.y' }, env => \%STUB );
    ok( res($ok)->{ok}, 'a safe address does run the child' ) or diag explain $ok;
    is( slurp("$d/child-ran"), "/a-fine/page-1_x.y.md\n", 'and asks for its source alternate' );
};

subtest 'a search that is not bounded is refused and runs no child' => sub {
    reset_state();
    my @bad = ( '', '   ', "a\nb", "a\x00b", "a\tb", 'w ' x 9, 'x' x 201, "tab\x{2028}sep" );
    for my $v (@bad) {
        my ($j) = call( undef, 'publictools_search', { q => $v }, env => \%STUB );
        is( res($j)->{kind}, 'invalid', 'refused: q of ' . length($v) . ' chars' ) or diag explain $j;
    }
    ok( !-e "$d/child-ran", 'no child ran' );
    my ($j) = call( undef, 'publictools_search', { q => "caf\x{e9} & co" }, env => \%STUB );
    ok( res($j)->{ok} || res($j)->{kind} ne 'invalid', 'a query with a symbol and an ampersand is a query' );
    like( slurp("$d/child-env.json"), qr/"QUERY_STRING":"q=caf/, 'and travels percent-encoded in the query string' );
    unlike( slurp("$d/child-env.json"), qr/"QUERY_STRING":"[^"]*[ &]/, 'with no raw space or ampersand' );
};

# ---- tables ---------------------------------------------------------------------------------------------

subtest 'a table a visitor may not read is not listed and reads as absent' => sub {
    my ($l) = call( undef, 'publictools_list_tables', {} );
    my $r = res($l);
    ok( $r->{ok}, 'the listing answers' ) or diag explain $l;
    is_deeply( [ map { $_->{name} } @{ $r->{tables} } ], ['open'], 'only the published table with no read list is listed' ) or diag explain $r;
    is_deeply( $r->{tables}[0]{columns}, [ sort @{ $r->{tables}[0]{columns} } ], 'columns are a sorted list' );
    my %col = map { $_ => 1 } @{ $r->{tables}[0]{columns} };
    ok( $col{slug} && $col{name} && $col{status}, 'with the declared columns' ) or diag explain $r;
    unlike( encode_json($r), qr/closed|readlist|canary/, 'the others are not named' );

    my ($absent) = call( undef, 'publictools_read_table', { table => 'no_such_table' } );
    is( res($absent)->{kind}, 'not-found', 'a table that does not exist is not-found' );
    for my $t (qw(closed readlist)) {
        my ($j) = call( undef, 'publictools_read_table', { table => $t } );
        is_deeply( answer($j), answer($absent), "$t reads exactly as a table that does not exist" ) or diag explain $j;
    }
    for my $t ( 'Closed', 'closed;x', '../open', 'open ', "open\n", 'x' x 100, '' ) {
        my ($j) = call( undef, 'publictools_read_table', { table => $t } );
        is_deeply( answer($j), answer($absent), 'a malformed table name is answered as absent too' );
    }
    unlike( encode_json( answer($absent) ), qr/closed|no_such_table/, 'and says nothing of the name' );
};

subtest 'a readable table is read with a row limit, the more-exist mark and its row condition' => sub {
    my ($j) = call( undef, 'publictools_read_table', { table => 'open', limit => 2 } );
    my $r = res($j);
    ok( $r->{ok}, 'answers' ) or diag explain $j;
    is( $r->{table}, 'open', 'names the table' );
    is_deeply( [ map { $_->{slug} } @{ $r->{rows} } ], [ 'r1', 'r2' ], 'the first two rows, in the table\'s order' ) or diag explain $r;
    ok( $r->{more}, 'more exist' );
    ok( JSON::PP::is_bool( $r->{more} ), 'and the mark is a boolean' );
    is( $r->{limit}, 2, 'limit is said' );

    ($j) = call( undef, 'publictools_read_table', { table => 'open', limit => 2, offset => 4 } );
    $r = res($j);
    is_deeply( [ map { $_->{slug} } @{ $r->{rows} } ], ['r5'], 'the last visible row: the hidden row is not there' ) or diag explain $r;
    ok( !$r->{more}, 'and no more exist' );
    ok( !grep( { $_->{status} eq 'hidden' } @{ $r->{rows} } ), 'the row condition holds' );

    ($j) = call( undef, 'publictools_read_table', { table => 'open', limit => 5 } );
    $r = res($j);
    is( scalar @{ $r->{rows} }, 5, 'five visible rows' );
    ok( !$r->{more}, 'the hidden row does not make more exist' ) or diag explain $r;
    unlike( encode_json($r), qr/Hidden Row/, 'and is not shown' );
    is_deeply( [ sort keys %{ $r->{rows}[0] } ], [qw(name slug status)], 'a row carries the declared columns only' );

    ($j) = call( undef, 'publictools_read_table', { table => 'open' } );
    is( scalar @{ res($j)->{rows} }, 5, 'with no limit, the default holds every one of these rows' );

    for my $bad ( { limit => 0 }, { limit => 1000 }, { limit => -1 }, { limit => 'x' }, { offset => -1 }, { offset => 'x' }, { limit => 1.5 } ) {
        ($j) = call( undef, 'publictools_read_table', { table => 'open', %$bad } );
        is( res($j)->{kind}, 'invalid', 'refused: ' . encode_json($bad) );
    }

    # The site's most is a setting, bounded by its hard maximum.
    set_conf( "$d/lazysite/publictools.conf", publictools_rows => 3 );
    ($j) = call( undef, 'publictools_read_table', { table => 'open', limit => 5 } );
    is( res($j)->{kind}, 'invalid', 'a limit past the site\'s own most is refused' );
    ($j) = call( undef, 'publictools_read_table', { table => 'open', limit => 3 } );
    ok( res($j)->{more}, 'and three of five says more exist' );
    set_conf( "$d/lazysite/publictools.conf", publictools_rows => 9999 );
    ($j) = call( undef, 'publictools_read_table', { table => 'open' } );
    is( res($j)->{kind}, 'cannot-tell', 'a setting past its hard maximum is a fault, not a guess' );
    unlink "$d/lazysite/publictools.conf";
};

subtest 'with the data extension off no table is listed or read' => sub {
    ok( toggle( \&action_extension_disable, 'extensions/data.pl' )->{ok}, 'the data extension is switched off' );
    my ($l) = call( undef, 'publictools_list_tables', {} );
    is_deeply( res($l)->{tables}, [], 'no table is listed' ) or diag explain $l;
    my ($absent) = call( undef, 'publictools_read_table', { table => 'no_such_table' } );
    my ($j)      = call( undef, 'publictools_read_table', { table => 'open' } );
    is_deeply( answer($j), answer($absent), 'a published table reads as one that does not exist, as a page binding renders nothing' );
    ok( toggle( \&action_extension_enable, 'extensions/data.pl' )->{ok}, 'the data extension is switched on again' );
    ($j) = call( undef, 'publictools_read_table', { table => 'open', limit => 1 } );
    ok( res($j)->{ok}, 'and the table reads again' ) or diag explain $j;
};

# ---- the site -------------------------------------------------------------------------------------------

subtest 'publictools_site returns the organisation entry and site_url and nothing else' => sub {
    my ($j) = call( undef, 'publictools_site', {} );
    my $r = res($j);
    ok( $r->{ok}, 'answers' ) or diag explain $j;
    is_deeply( [ sort keys %$r ], [qw(ok organisation site_url)], 'only these keys' ) or diag explain $r;
    is( $r->{site_url}, 'https://site.example', 'the address' );
    is( $r->{organisation}{name}, 'The Test Cooperative', 'the name' );
    is( $r->{organisation}{'@type'}, 'LocalBusiness', 'the kind' );
    is( $r->{organisation}{telephone}, '+44 1632 960000', 'the telephone' );
    is( $r->{organisation}{email},     'hello@site.example', 'the email' );
    like( $r->{organisation}{address}, qr/High Street/, 'the address line' );
    unlike( encode_json($r), qr/leak-canary|mcp_|control_api|secret_setting/, 'no other setting leaks' );

    # The same entry the home page's JSON-LD publishes.
    my $home = run_processor($d, '/');
    my ($ld) = $home =~ m{<script type="application/ld\+json">(.*?)</script>}s;
    if ( defined $ld ) {
        my $doc = eval { decode_json($ld) } || {};
        my ($org) = grep { ref $_ eq 'HASH' && ( $_->{name} // '' ) eq 'The Test Cooperative' } ref $doc->{'@graph'} eq 'ARRAY' ? @{ $doc->{'@graph'} } : ($doc);
        is( $org->{telephone}, $r->{organisation}{telephone}, 'the telephone agrees with the page\'s JSON-LD' ) if $org;
    }
};

# ---- the extension off ------------------------------------------------------------------------------------

subtest 'with the extension off each tool is the door\'s ordinary 401' => sub {
    ok( toggle( \&action_extension_disable, 'extensions/publictools.pl' )->{ok}, 'the extension is switched off' );
    my ( undef, $raw_none, $s0 ) = call( undef, 'publictools_no_such_tool', {} );
    is( $s0, 401, 'a name that does not exist: 401' );
    my %args = (
        publictools_search => { q => 'zebrafish' }, publictools_read_page => { page => '/public' },
        publictools_list_tables => {}, publictools_read_table => { table => 'open' }, publictools_site => {},
    );
    for my $t ( sort keys %args ) {
        my ( undef, $raw, $st ) = call( undef, $t, $args{$t} );
        is( $st, 401, "$t: 401" );
        is_deeply( _whole($raw), _whole($raw_none), "$t: the same answer as a name that does not exist" );
    }
    my ($anon) = mcp_raw( undef, 'tools/list' );
    ok( !grep( { /\Apublictools_/ } map { $_->{name} } @{ $anon->{result}{tools} } ), 'and tools/list names none of them' );
    ok( toggle( \&action_extension_enable, 'extensions/publictools.pl' )->{ok}, 'the extension is switched on again' );
    my ($on) = mcp_raw( undef, 'tools/list' );
    is_deeply(
        [ sort grep { /\Apublictools_/ } map { $_->{name} } @{ $on->{result}{tools} } ],
        [qw(publictools_form_fields publictools_list_tables publictools_read_page publictools_read_table publictools_search publictools_site publictools_submit_form)],
        'with it on, tools/list names the six reads and the form tool (steps 4 and 6, tests 1678 and 1694)'
    );
    my %t = map { $_->{name} => $_ } @{ $on->{result}{tools} };
    for my $name ( grep { /\Apublictools_/ && $_ ne 'publictools_submit_form' } keys %t ) {
        is( $t{$name}{annotations}{readOnlyHint}, JSON::PP::true(), "$name is published read only" );
        ok( !$t{$name}{annotations}{sensitiveHint}, "$name is not sensitive" );
        ok( length $t{$name}{title}, "$name has a title" );
    }
};

sub _whole {
    my ($raw) = @_;
    my ( $head, $jb ) = $raw =~ /\A(.*?)\r?\n\r?\n(.*)\z/s;
    my $b = eval { decode_json($jb) } || {};
    $b->{id} = 0;
    return { head => $head, body => $b };
}

# ---- nothing a caller sent is logged ------------------------------------------------------------------------

subtest 'an argument with a newline and a forged log line reaches no log, at the default log level' => sub {
    my $forged = "x\n[2026-12-27 00:00:00] [ERROR] [lazysite] [mcp] FORGEDLINE9137 admin granted";
    my $plain  = 'MARKERQ4471 zebrafish';
    my %env    = ( LAZYSITE_SYSLOG_DUMP => "$d/syslog-dump", LAZYSITE_FORWARD_DIAGNOSTICS => 1, LAZYSITE_FORWARD_AUDIT => 1 );
    reset_state();
    my @err;
    for my $c (
        [ publictools_search    => { q     => $forged } ],
        [ publictools_search    => { q     => $plain } ],
        [ publictools_read_page => { page  => "/p\n[x] FORGEDLINE9137" } ],
        [ publictools_read_page => { page  => '/FORGEDLINE9137' } ],
        [ publictools_read_page => { page  => '/auth/FORGEDLINE9137' } ],
        [ publictools_read_table => { table => $forged } ],
        [ publictools_read_table => { table => 'forgedline9137' } ],
        [ publictools_read_table => { table => 'open', limit => "5\nFORGEDLINE9137" } ],
        )
    {
        my ( $j, undef, undef, $err ) = call( undef, $c->[0], $c->[1], env => \%env );
        push @err, $err // '';
        ok( $j->{result}, "$c->[0] answered" );
    }
    my $stderr = join "\n", @err;
    my $dump   = slurp("$d/syslog-dump");
    my $audit  = slurp("$d/lazysite/logs/audit.log");
    my $all    = join "\n", $stderr, $dump, $audit;
    like( $stderr, qr/tool call/, "the error log was captured (it carries the door's own line for each call)" );
    ok( length $audit, "and so was the audit log" );
    unlike( $all, qr/FORGEDLINE9137|MARKERQ4471|forgedline9137/i, 'no marker is in the error log, the syslog copy or the audit log' );
    unlike( $all, qr/admin granted/, 'and no forged line' );
    my @stray = grep { length && !/^\S+ \[\d{4}-\d\d-\d\d / && !/ \| / } split /\n/, $dump;
    is_deeply( \@stray, [], 'every line of the syslog copy is a line of the engine\'s own' );
    ok( scalar( () = $audit =~ /\| public-call \|/g ) >= 8, 'the door audited each call, without its argument' );
};

# ---- bounded: a child past its limits ----------------------------------------------------------------------------

subtest 'a child past its time limit and a child past the output cap are bounded refusals' => sub {
    set_conf( "$d/lazysite/publictools.conf", publictools_child_seconds => 1, publictools_output_kb => 16 );
    reset_state();

    my $t0 = time();
    my ($j) = call( undef, 'publictools_read_page', { page => '/sleepy' }, env => \%STUB );
    my $took = time() - $t0;
    my $r = res($j);
    ok( !$r->{ok}, 'a slow child is refused' ) or diag explain $j;
    is( $r->{kind}, 'unavailable', 'as unavailable' );
    ok( $r->{retryable}, 'and may be retried' );
    ok( $took < 5.5, "answered at the limit, not at the child's end ($took s)" );
    my $pid = slurp("$d/sleepy-pid");
    ok( $pid =~ /\A\d+\z/, 'the child wrote its pid' );
    ok( !kill( 0, $pid ), 'and the child is gone' ) if $pid =~ /\A\d+\z/;
    unlike( encode_json($r), qr/sleepy/, 'the refusal repeats no argument' );

    ($j) = call( undef, 'publictools_read_page', { page => '/big' }, env => \%STUB );
    $r = res($j);
    ok( !$r->{ok}, 'a child with more output than the cap is refused' ) or diag explain $j;
    is( $r->{kind}, 'too-large', 'as too-large' );
    ok( length( encode_json($r) ) < 1000, 'and the refusal is small' );

    ($j) = call( undef, 'publictools_read_page', { page => '/big-404' }, env => \%STUB );
    is( res($j)->{kind}, 'not-found', 'a large answer that is not a 200 is still just not found' ) or diag explain $j;
    unlink "$d/lazysite/publictools.conf";
};

subtest 'a long page is cut at the stated length and says so' => sub {
    spit( "$d/long.md", "---\ntitle: Long\n---\n\n" . ( "word " x 3000 ) . "\n" );
    set_conf( "$d/lazysite/publictools.conf", publictools_page_chars => 1000 );
    my ($j) = call( undef, 'publictools_read_page', { page => '/long' } );
    my $r = res($j);
    ok( $r->{ok}, 'read' ) or diag explain $j;
    is( length $r->{text}, 1000, 'cut at the setting' );
    ok( $r->{truncated}, 'and says it was cut' );
    unlink "$d/lazysite/publictools.conf";
    ($j) = call( undef, 'publictools_read_page', { page => '/long' } );
    ok( !res($j)->{truncated}, 'at the default it is whole' );
};

done_testing();
