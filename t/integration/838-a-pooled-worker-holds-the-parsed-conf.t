#!/usr/bin/perl
# SM1512 R3 (n956): a pooled worker holds the parsed lazysite.conf, keyed by the
# file's identity, and does not read it again while it is unchanged.
#
# Under the pool a worker answers many requests, and each used to open and re-read
# lazysite.conf from half a dozen places. Now the read and the split are held per
# worker (lazysite-processor.pl, _conf_snapshot), keyed on device, inode, size, mtime
# and ctime. Every request here goes through handle_one_request(), as the accept loop
# runs it, in one process: one worker.
#
# WHAT IS COUNTED is reads of the file, not time: every `open` of a path ending in
# lazysite.conf for reading is logged by a hook installed before the processor is
# loaded. A cache that serves stale content fails the value assertions; no cache at
# all fails the read counts, so each test below can fail both ways.
use strict;
use warnings;

our @CONF_READS;

BEGIN {
    # An override of `open` that only logs reads of the conf and passes everything
    # through. It has to exist before the processor is compiled to see its opens.
    *CORE::GLOBAL::open = sub (*;$@) {
        no strict 'refs';
        require Symbol;
        my ( $mode, $path ) = @_ >= 3 ? ( $_[1], $_[2] ) : ( $_[1], undef );
        if ( @_ >= 3 && defined $path && !ref $path && $path =~ m{lazysite\.conf\z} && $mode =~ /\A\+?</ ) {
            push @main::CONF_READS, $path;
        }
        if ( defined $_[0] && !ref $_[0] ) {
            my $h = Symbol::qualify_to_ref( $_[0], scalar caller );
            return @_ == 2 ? CORE::open( $h, $_[1] ) : @_ == 3 ? CORE::open( $h, $_[1], $_[2] ) : CORE::open( $h, $_[1], $_[2], @_[ 3 .. $#_ ] );
        }
        return @_ == 2 ? CORE::open( $_[0], $_[1] ) : @_ == 3 ? CORE::open( $_[0], $_[1], $_[2] ) : CORE::open( $_[0], $_[1], $_[2], @_[ 3 .. $#_ ] );
    };
}

use Test::More;
use FindBin;
use Time::HiRes ();
use lib "$FindBin::Bin/../lib";
use TestHelper qw(setup_test_site site_tempdir repo_root run_child processor_path);

my $root    = repo_root();
my $docroot = site_tempdir();
setup_test_site($docroot);
my $conf = "$docroot/lazysite/lazysite.conf";

sub put { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh }
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; return scalar <$fh> }

put( "$docroot/who.md", "---\ntitle: Who\nnocache: true\n---\nName:[% site_name %]:\n" );
put( $conf, "site_name: Alpha\nsite_url: http://localhost\nlayout: test\n" );

delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED)};
local $ENV{DOCUMENT_ROOT}  = $docroot;
local $ENV{REQUEST_METHOD} = 'GET';
local $ENV{QUERY_STRING}   = '';
local $ENV{REDIRECT_URL}   = '/__load__';

sub capture {
    my ($code) = @_;
    my $out = "$docroot/out.$$";
    open my $so, '>&', \*STDOUT    or die;
    open my $se, '>&', \*STDERR    or die;
    open STDOUT, '>',  $out        or die;
    open STDERR, '>',  '/dev/null' or die;
    $code->();
    open STDOUT, '>&', $so or die;
    open STDERR, '>&', $se or die;
    open my $fh, '<', $out or die;
    local $/;
    return scalar(<$fh>) // '';
}

capture( sub { do "$root/lazysite-processor.pl"; die $@ if $@ } );
sub request { local $ENV{REDIRECT_URL} = $_[0]; capture( sub { main::handle_one_request() } ) }
sub name_of { my ($r) = @_; return $r =~ /Name:\s*([^:<]*?)\s*:/ ? $1 : "(no name in: " . substr( $r, 0, 120 ) . ")" }
sub reads_during { my ($code) = @_; @CONF_READS = (); $code->(); return scalar @CONF_READS }
# A file stamped in the last quarter second is not held (its stamp cannot tell two writes
# apart yet), so a test that wants the hold lets the stamp age first, then asks once.
sub settle { Time::HiRes::sleep(0.35); return request('/who') }
sub parses { no warnings 'once'; return $main::CONF_PARSES // 0 }

# --- 1. an unchanged file is read and parsed once across N requests ----------------

subtest 'an unchanged conf is parsed once across N requests in one worker' => sub {
    # The stamp ages before the first request, so that request is outside the quarter-second
    # window however loaded the host is (n956 failed under load). A wait, not utime: utime
    # moves ctime to now, and the window reads the newer of mtime and ctime.
    Time::HiRes::sleep(0.35);
    my $before = parses();
    is( name_of( request('/who') ), 'Alpha', 'the first request reads the conf, serves it and holds it' );
    my $p0 = parses();
    my $took = $p0 - $before;
    # 0 when the processor's own load already held the conf (it does on a loaded host, where
    # the load outlasts the window), else 1-2: one per read layer, however many readers asked.
    ok( $took <= 2, "that request took $took parse(s): at most one per read layer" );
    my $n  = 25;
    my @names;
    my $reads = reads_during( sub { push @names, name_of( request('/who') ) for 1 .. $n } );
    is( $reads, 0, "$n further requests read the conf file 0 times (were 7+ each before the hold)" )
        or diag("reads: @CONF_READS");
    is( parses(), $p0, "and parse it 0 times: the worker's parse count did not move ($p0)" );
    is_deeply( [ grep { $_ ne 'Alpha' } @names ], [], 'every one of them answered from the same conf' );
};

# --- 2. an edit within the same second is seen on the next request ----------------

subtest 'an edit inside the same second, at the same size, is seen on the next request' => sub {
    my $base = int( Time::HiRes::time() ) - 100 + 0.1;
    put( $conf, "site_name: Bravo\nsite_url: http://localhost\nlayout: test\n" );
    Time::HiRes::utime( $base, $base, $conf ) or die "utime: $!";
    is( name_of( request('/who') ), 'Bravo', 'the new file is read (the first of the pair)' );
    settle();
    is( reads_during( sub { request('/who') } ), 0, '... and then held: the next request reads nothing' );

    my $before = ( stat $conf )[7];
    put( $conf, "site_name: Charl\nsite_url: http://localhost\nlayout: test\n" );    # same length
    Time::HiRes::utime( $base + 0.5, $base + 0.5, $conf ) or die "utime: $!";
    is( ( stat $conf )[7], $before, 'the edit left the size as it was' );
    is( int( ( Time::HiRes::stat($conf) )[9] ), int($base), 'and the whole second as it was' );

    my $r;
    my $reads = reads_during( sub { $r = request('/who') } );
    is( name_of($r), 'Charl', 'the very next request serves the edit' );
    ok( $reads >= 1, "by re-reading the file ($reads read(s); a file stamped this second is read for every ask)" );
    settle();
    is( reads_during( sub { request('/who') } ), 0, 'and holds the new one: the request after reads nothing' );
};

# --- 3. a replaced file (rename over) is seen -------------------------------------

subtest 'a file replaced by rename is seen' => sub {
    my ( undef, $ino_before ) = stat $conf;
    my $same = ( Time::HiRes::stat($conf) )[9];
    put( "$conf.new", "site_name: Delta\nsite_url: http://localhost\nlayout: test\n" );    # same length again
    Time::HiRes::utime( $same, $same, "$conf.new" ) or die "utime: $!";
    rename "$conf.new", $conf or die "rename: $!";
    isnt( ( stat $conf )[1], $ino_before, 'the new file has a new inode' );
    is( name_of( request('/who') ), 'Delta', 'the next request serves the replacement' );
    settle();
    is( reads_during( sub { request('/who') } ), 0, 'and then holds it' );

    # The key itself: device, inode, size, mtime and ctime are all in it.
    my $id = eval { main::_conf_stat_id($conf) };
    ok( defined $id, 'the processor holds the file under a key' ) or return;
    my @st = Time::HiRes::stat($conf);
    my @f  = split /:/, $id;
    is( "$f[0]:$f[1]:$f[2]", "$st[0]:$st[1]:$st[7]", 'the key carries the device, the inode and the size' );
    is( $f[3] + 0, sprintf( '%.9f', $st[9] ) + 0, 'and the mtime as Time::HiRes::stat gives it, not the whole second' );
    ok( scalar(@f) == 5, 'and a fifth field, the ctime, so a chmod or a new ACL is looked at again' );
};

# --- 4. a removed or unreadable file behaves as without the cache -----------------

subtest 'a removed conf behaves as with no cache at all' => sub {
    put( $conf, "site_name: Echo\nsite_url: http://localhost\nlayout: test\n" );
    is( name_of( request('/who') ), 'Echo', 'read once' );
    settle();
    is( reads_during( sub { request('/who') } ), 0, 'held' );

    # What a fresh process with no conf answers is the reference.
    my $bare = site_tempdir();
    setup_test_site($bare);
    put( "$bare/who.md", "---\ntitle: Who\nnocache: true\n---\nName:[% site_name %]:\n" );
    unlink "$bare/lazysite/lazysite.conf" or die $!;
    my $want = do {
        local %ENV = ( %ENV, DOCUMENT_ROOT => $bare, REDIRECT_URL => '/who', REQUEST_METHOD => 'GET', QUERY_STRING => '' );
        my $r = run_child( [ $^X, processor_path() ] );
        $r->{out};
    };

    unlink $conf or die $!;
    my $got = request('/who');
    is( name_of($got), name_of($want), 'with the file gone the worker answers what a worker that never held it answers' );
    my ($status_got)  = $got  =~ /^Status:\s*(\d+)/m;
    my ($status_want) = $want =~ /^Status:\s*(\d+)/m;
    is( $status_got // 200, $status_want // 200, 'with the same status' );
    ok( eval { !defined main::_conf_text( $conf, ':utf8' ) }, 'and the held copy is not handed out for a file that is gone' );

    put( $conf, "site_name: Foxtrot\nsite_url: http://localhost\nlayout: test\n" );
    is( name_of( request('/who') ), 'Foxtrot', 'a file that comes back is read again' );
};

subtest 'an unreadable conf behaves as with no cache at all' => sub {
    put( $conf, "site_name: Golf\nsite_url: http://localhost\nlayout: test\n" );
    is( name_of( request('/who') ), 'Golf', 'read once' );
    settle();
    is( reads_during( sub { request('/who') } ), 0, 'held' );
    chmod 0000, $conf or die "chmod: $!";
    SKIP: {
        skip 'this user can read a mode 000 file (root), so the file is not unreadable here', 3 if -r $conf;
        ok( eval { !defined main::_conf_text( $conf, ':utf8' ) }, 'the held copy is not handed out for a file this process cannot open' );
        ok( eval { !defined main::_conf_lines( $conf, '' ) },     'for either read layer' );
        my $r = request('/who');
        isnt( name_of($r), 'Golf', 'and the page does not carry the held conf' );
    }
    chmod 0644, $conf or die "chmod: $!";
    is( name_of( request('/who') ), 'Golf', 'readable again, it is read again' );
};

# --- 5. a request that changes what it was given does not change the next ---------

subtest 'a request that mutates its config does not change the next one' => sub {
    put( $conf, "site_name: Hotel\nsite_url: http://localhost\nlayout: test\nalias_hosts: a.example\nalias.a.example.site_name: Alias\n" );
    is( name_of( request('/who') ), 'Hotel', 'read' );
    settle();
    is( reads_during( sub { request('/who') } ), 0, 'and held' );

    # What the accessors hand out is a copy: scribble on all of it.
    my $lines = eval { main::_conf_lines( $conf, ':utf8' ) };
    ok( ref $lines eq 'ARRAY' && @$lines, 'the lines come out' ) or return;
    my $first = $lines->[0];
    $_ = "SCRIBBLED\n" for @$lines;
    push @$lines, "site_name: Injected\n";
    is( main::_conf_lines( $conf, ':utf8' )->[0], $first, 'the next ask for the lines starts from the file, not from the scribble' );
    is( scalar @{ main::_conf_lines( $conf, ':utf8' ) }, 5, 'with every line' );

    my ( $defs, $alias, $text ) = eval { main::_conf_parsed( $conf, ':utf8' ) };
    ok( ref $defs eq 'HASH', 'the parsed pairs come out' ) or return;
    $defs->{site_name} = 'Mutated';
    delete $defs->{layout};
    $alias->[0][2] = 'Mutated';
    push @$alias, [ 'x', 'site_name', 'y' ];
    $text =~ s/Hotel/Mutated/;
    my ( $d2, $a2, $t2 ) = main::_conf_parsed( $conf, ':utf8' );
    is( $d2->{site_name}, 'Hotel', 'the parsed pairs are the file\'s again' );
    is( $d2->{layout},    'test',  'with the key that was deleted' );
    is_deeply( $a2, [ [ 'a.example', 'site_name', 'Alias' ] ], 'and the alias rows' );
    like( $t2, qr/Hotel/, 'and the text' );

    # And through the renderer: what a request does to its site vars is its own.
    my %v = main::resolve_site_vars();
    $v{site_name} = 'Mutated';
    $v{nav}       = 'Mutated';
    is( name_of( request('/who') ), 'Hotel', 'a request that rewrote its site vars leaves the next one the file\'s' );
};

# --- 5b. two writes inside one clock tick, at one size --------------------------------

subtest 'a rewrite at the same size inside one clock tick is never missed' => sub {
    # The kernel stamps files in ticks of several milliseconds, so two writes of the same
    # length in one tick leave device, inode, size, mtime and ctime exactly as they were.
    # A file that fresh is not held, so every one of these requests sees the latest write.
    my $wrong = 0;
    my @names = ( 'Aaaa', 'Bbbb' );
    for my $i ( 1 .. 300 ) {
        my $want = $names[ $i % 2 ];
        put( $conf, "site_name: $want\nsite_url: http://localhost\nlayout: test\n" );
        $wrong++ if name_of( request('/who') ) ne $want;
    }
    is( $wrong, 0, '300 same-size rewrites, each followed at once by a request: every one served what was just written' );
};

# --- 5c. the canonical-host split is held by the text, never by anything else -----------

subtest 'the canonical-host split follows the text it is given' => sub {
    my $t1 = "site_url: http://one.example\ncontent_root: a\nalias_hosts: b.example\nalias.b.example.site_url: http://b.example\n";
    my $t2 = "site_url: http://two.example\ncontent_root: a\nalias_hosts: b.example\nalias.b.example.site_url: http://b2.example\n";
    my @a1 = eval { main::_canonical_of( $t1, 'b.example' ) };
    my @a2 = eval { main::_canonical_of( $t2, 'b.example' ) };
    my @a3 = eval { main::_canonical_of( $t1, 'b.example' ) };
    is_deeply( \@a1, [ '', 'http://one.example' ], 'the first text: the primary shares the content root, so it is canonical' );
    is_deeply( \@a2, [ '', 'http://two.example' ], 'a different text is split afresh, not answered from the last' );
    is_deeply( \@a3, \@a1, 'and the first again' );
    my @a4 = main::_canonical_of( "site_url: http://x.example\ncontent_root: a\nalias_hosts: c.example\nalias.c.example.content_root: z\nalias.c.example.site_url: http://c.example\n", 'c.example' );
    is_deeply( \@a4, [ 'c.example', 'http://c.example' ], 'a host with a root of its own is its own canonical' );
};

# --- 6. one request per process (CGI) is what it was -----------------------------

subtest 'a single-shot CGI request is unchanged' => sub {
    put( $conf, "site_name: India\nsite_url: http://localhost\nlayout: test\n" );
    local %ENV = ( %ENV, DOCUMENT_ROOT => $docroot, REDIRECT_URL => '/who', REQUEST_METHOD => 'GET', QUERY_STRING => '' );
    my $r = run_child( [ $^X, processor_path() ] );
    is( name_of( $r->{out} ), 'India', 'a fresh process reads the conf and serves it' );
};

done_testing();
