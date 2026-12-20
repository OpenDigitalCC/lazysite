#!/usr/bin/perl
# SM1589: a request no page answers asks each extension that ships a site page for its
# path (hooks.site_pages, SM1587). With `depends` declared - the files in lazysite/ the
# answer is read from - a worker holds the answer while those files, the index, the conf
# and the version are as they were, so a 404 stops costing a trip through the hook door.
#
# One worker: every request goes through handle_one_request(), as the pool's accept loop
# runs it. WHAT IS COUNTED is work, not time: runs of the extension's path function, and
# reads of lazysite.conf (the door parses it on every trip; a `depends`-less control shows
# the counters do count, so a held answer is the only way they stay at zero).
#
# SAFETY, each its own case: an edit to what the answer is read from is seen by the next
# request (same size, same second); a conf change that turns the extension off is seen at
# once; a file stamped within the quarter second is not held; the function is handed the
# site's context and nothing of a visitor; a malformed `depends` is refused at the build.
use strict;
use warnings;

our @CONF_READS;

BEGIN {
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
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       ();
use Time::HiRes    ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(site_tempdir index_extensions repo_root);
use Lazysite::Extensions::Hooks ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
our ( $SP_CALLS, @SP_CTX_KEYS );

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

sub write_extension {
    my ( $path, $desc ) = @_;
    my $json = JSON::PP->new->canonical->encode($desc);
    $json =~ s/'/'\\''/g;
    spit( $path, "#!/usr/bin/perl\nprint q'$json' if \@ARGV && \$ARGV[0] eq '--describe';\nexit 0;\n" );
    chmod 0755, $path or die $!;
    return;
}

my $CONF = "site_name: T\nlayout: default\n";
my $N    = 0;

# One extension with a page and a function that answers the path held in
# lazysite/<id>-path.txt; `$depends` declares that file (or not, for the control).
sub fixture {
    my ( $id, $depends ) = @_;
    my $d    = site_tempdir();
    my $base = dirname($d);
    my $M    = 'HeldPath' . ++$N;
    make_path( "$d/lazysite/layouts/default", "$base/extensions/$id/pages", "$base/extensions/$id/lib" );
    spit( "$d/lazysite/layouts/default/layout.tt", '<html><body>[% content %]</body></html>' );
    my %rec = ( page => 'hello.md', path => "${M}::where" );
    $rec{depends} = ["$id-path.txt"] if $depends;
    write_extension( "$base/extensions/$id.pl", {
            id => $id, name => $id, contract => 1, owns => { hooks => { site_pages => [ \%rec ] } } } );
    spit( "$base/extensions/$id/lib/$M.pm", <<"PM" );
package $M;
sub where {
    my (\$ctx) = \@_;
    \$main::SP_CALLS++;
    \@main::SP_CTX_KEYS = sort keys %\$ctx;
    open my \$fh, '<', "\$ctx->{lazysite_dir}/$id-path.txt" or return;
    my \$p = <\$fh>;
    chomp \$p;
    return \$p;
}
1;
PM
    spit( "$base/extensions/$id/pages/hello.md", "---\ntitle: Hello\nauth: none\nsearch: false\n---\n\n<p>HELD-PAGE-BODY</p>\n" );
    set_conf( $d, $id );
    my $r = index_extensions($d);
    die "not indexed: " . JSON::PP->new->encode($r) unless $r->{ok} && grep { $_ eq $id } @{ $r->{indexed} };
    return $d;
}

sub set_conf {
    my ( $d, @on ) = @_;
    spit( "$d/lazysite/lazysite.conf", $CONF . ( @on ? "extensions:\n" . join( '', map {"  - extensions/$_.pl\n"} @on ) : '' ) );
    return;
}

sub capture {
    my ( $d, $code ) = @_;
    my $out = "$d/out.$$";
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

my $LOADED;

sub load_processor {
    my ($d) = @_;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED)};
    $ENV{DOCUMENT_ROOT}  = $d;
    $ENV{REQUEST_METHOD} = 'GET';
    $ENV{QUERY_STRING}   = '';
    $ENV{REDIRECT_URL}   = '/__load__';
    my $pf = repo_root() . '/lazysite-processor.pl';
    capture( $d, sub { do $pf; die $@ if $@ } );
    $LOADED = $d;
    return;
}

sub request {
    my ( $d, $uri ) = @_;
    local $ENV{REDIRECT_URL} = $uri;
    return capture( $d, sub { main::handle_one_request() } );
}

sub status_of { my ($o) = @_; my ($s) = $o =~ /Status:\s*(\d+)/; return $s // 200 }

# A file stamped in the last quarter second is not held; let the stamps age first.
sub settle { Time::HiRes::sleep(0.35); return }

sub work_during {
    my ($code) = @_;
    ( $SP_CALLS, @CONF_READS ) = (0);
    $code->();
    return ( $SP_CALLS, scalar @CONF_READS );
}

# The processor is loaded once (it is one worker); the worker's site is the first fixture's.
my $d    = fixture( 'held', 1 );
my $base = dirname($d);
spit( "$d/lazysite/held-path.txt", "/hello-there\n" );
load_processor($d);
settle();
my $REQS = 12;

subtest 'T1 a 404 stops asking the extension: the function runs once, the conf is not parsed by the door' => sub {
    request( $d, '/nope' );    # the first ask, held from here
    my ( $calls, $reads ) = work_during( sub { is( status_of( request( $d, '/nope' ) ), 404, 'a missing path is a 404' ) for 1 .. $REQS } );
    is( $calls, 0, "$REQS more 404s ran the path function 0 times" );
    is( $reads, 0, "and read lazysite.conf 0 times" ) or diag "@CONF_READS";
};

subtest 'T2 the page is served from the held answer, still from the payload' => sub {
    request( $d, '/hello-there' );
    my ( $calls, $reads ) = work_during( sub {
        for ( 1 .. $REQS ) {
            my $o = request( $d, '/hello-there' );
            is( status_of($o), 200, 'served' );
            like( $o, qr/HELD-PAGE-BODY/, 'the payload\'s page' );
        }
    } );
    is( $calls, 0, "$REQS requests for the page ran the function 0 times" );
    is( $reads, 0, 'and read the conf 0 times' ) or diag "@CONF_READS";
};

subtest 'T3 a new answer is seen by the next request, at the same size in the same second' => sub {
    my $path = "$d/lazysite/held-path.txt";
    my $when = int( Time::HiRes::time() ) - 100 + 0.1;
    spit( $path, "/hello-aaaa\n" );
    Time::HiRes::utime( $when, $when, $path ) or die $!;
    request( $d, '/hello-aaaa' );
    settle();
    is( status_of( request( $d, '/hello-aaaa' ) ), 200, 'the first answer is served' );
    my $size = ( stat $path )[7];
    spit( $path, "/hello-bbbb\n" );
    Time::HiRes::utime( $when, $when, $path ) or die $!;    # as it was: size, second and mtime all the same
    is( ( stat $path )[7], $size, 'the edit kept the size' );
    my ( $calls ) = work_during( sub {
        is( status_of( request( $d, '/hello-bbbb' ) ), 200, 'the new path is served by the very next request' );
        is( status_of( request( $d, '/hello-aaaa' ) ), 404, 'and the old path is a 404' );
    } );
    ok( $calls >= 1, "because the function was asked again ($calls)" );
    unlink $path;
    is( status_of( request( $d, '/hello-bbbb' ) ), 404, 'a removed file: no page' );
    spit( $path, "/hello-there\n" );
    is( status_of( request( $d, '/hello-there' ) ), 200, 'a file made again: the page is back' );
};

subtest 'T4 a file stamped this instant is not held' => sub {
    spit( "$d/lazysite/held-path.txt", "/hello-there\n" );
    my ( $calls ) = work_during( sub { request( $d, '/hello-there' ) for 1 .. 2 } );
    is( $calls, 2, 'two requests inside the quarter second ran the function twice' );
    settle();
    request( $d, '/hello-there' );
    ( $calls ) = work_during( sub { request( $d, '/hello-there' ) for 1 .. 2 } );
    is( $calls, 0, 'and once the stamp has aged, none' );
};

subtest 'T5 the extension turned off in the conf is seen by the next request' => sub {
    is( status_of( request( $d, '/hello-there' ) ), 200, 'on: served (held)' );
    set_conf($d);
    my $o = request( $d, '/hello-there' );
    is( status_of($o), 404, 'off in the conf: a 404 at once, whatever was held' );
    unlike( $o, qr/HELD-PAGE-BODY/, '...and nothing of the page' );
    set_conf( $d, 'held' );
    settle();
    is( status_of( request( $d, '/hello-there' ) ), 200, 'on again: served' );
};

subtest 'T6 the function is handed the site\'s context and nothing of a visitor' => sub {
    local $ENV{HTTP_X_REMOTE_USER} = 'visitor-a';
    request( $d, '/nope-ctx' );
    is_deeply( \@SP_CTX_KEYS, [qw(docroot lazysite_dir version)], 'docroot, lazysite_dir, version: the only things it can answer from' )
        if @SP_CTX_KEYS;
    ok( !grep( { /user|group|ident|cookie/i } @SP_CTX_KEYS ), 'no visitor key' );
};

# The stand-in for a file system that keeps whole seconds: Time::HiRes::stat, which the held
# answer's signature is made from, with every time cut to its second.
sub coarse_stat {
    my $real = \&Time::HiRes::stat;
    return sub { my @s = $real->(@_); @s[ 8, 9, 10 ] = map { int } @s[ 8, 9, 10 ] if @s; return @s };
}

# Wait for the start of a second, so two writes and a request between them land in one.
sub second_starts { Time::HiRes::sleep( 1.02 - ( Time::HiRes::time() - int Time::HiRes::time() ) ) while Time::HiRes::time() - int( Time::HiRes::time() ) > 0.05; return }

subtest 'T9 a same-size edit in the same whole second is seen when stamps are whole seconds' => sub {
    no warnings 'redefine';
    local *Time::HiRes::stat = coarse_stat();
    my $path = "$d/lazysite/held-path.txt";
    spit( $path, "/coarse-aaaa\n" );
    Time::HiRes::sleep(2.2);                                 # every stamp is now older than two seconds
    is( status_of( request( $d, '/coarse-aaaa' ) ), 200, 'the answer is served' );
    my ($calls) = work_during( sub { request( $d, '/coarse-aaaa' ) for 1 .. 3 } );
    is( $calls, 0, 'and, its stamps old, held: 3 more requests ran the function 0 times' );
    second_starts();
    spit( $path, "/coarse-bbbb\n" );                         # a whole-second stamp, as of now
    Time::HiRes::sleep(0.3);                                 # past a quarter second, inside the same second
    is( status_of( request( $d, '/coarse-bbbb' ) ), 200, 'the first answer after the edit is the new one' );
    my $size = ( stat $path )[7];
    spit( $path, "/coarse-cccc\n" );                         # same size, same second, same inode
    is( ( stat $path )[7], $size, 'the second edit kept the size' );
    is( status_of( request( $d, '/coarse-cccc' ) ), 200, 'the very next request has it, not the answer held a moment before' );
    is( status_of( request( $d, '/coarse-bbbb' ) ), 404, 'and the one before is a 404' );
    spit( $path, "/hello-there\n" );
};

subtest 'T10 one site\'s held answer is not another\'s' => sub {
    my $other = fixture( 'held', 1 );
    spit( "$other/lazysite/held-path.txt", "/other-site-page\n" );
    settle();
    my @keep = ( $main::DOCROOT, $main::LAZYSITE_DIR, $main::CONF_FILE, $ENV{DOCUMENT_ROOT} );
    is( status_of( request( $d, '/hello-there' ) ), 200, 'the first site holds its answer' );
    request( $d, '/hello-there' );
    {
        no warnings 'once';
        local ( $main::DOCROOT, $main::LAZYSITE_DIR, $main::CONF_FILE ) = ( $other, "$other/lazysite", "$other/lazysite/lazysite.conf" );
        local $ENV{DOCUMENT_ROOT} = $other;
        is( status_of( request( $other, '/other-site-page' ) ), 200, 'the second site serves its own answer' );
        is( status_of( request( $other, '/hello-there' ) ), 404, 'and not the first site\'s' );
    }
    is( status_of( request( $d, '/hello-there' ) ), 200, 'the first site is as it was' );
    is_deeply( [ $main::DOCROOT, $main::LAZYSITE_DIR, $main::CONF_FILE, $ENV{DOCUMENT_ROOT} ], \@keep, 'the worker is back on its own site' );
};

subtest 'T7 the same extension declared without `depends` is asked on every request (the control)' => sub {
    my $rec = Lazysite::Extensions::Hooks::read_index("$d/lazysite")->{extensions}{held}{hooks}{site_pages}[0];
    is_deeply( $rec->{depends}, ['held-path.txt'], 'the declaration carries its file' );
    my $M = $rec->{path};
    $M =~ s/::where\z//;
    write_extension( "$base/extensions/held.pl", {
            id => 'held', name => 'held', contract => 1,
            owns => { hooks => { site_pages => [ { page => 'hello.md', path => "${M}::where" } ] } } } );
    ok( index_extensions($d)->{ok}, 'rebuilt without depends' );
    request( $d, '/nope' );
    my ( $calls, $reads ) = work_during( sub { request( $d, '/nope' ) for 1 .. $REQS } );
    is( $calls, $REQS, "$REQS 404s ran the function $REQS times" );
    cmp_ok( $reads, '>=', $REQS, "and read the conf at least as often ($reads)" );
};

subtest 'T8 a depends that is not a plain file name is refused at the build' => sub {
    for my $bad ( '../x', '/etc/passwd', 'a/b', '..', '.hidden', '' ) {
        my @p = Lazysite::Extensions::Hooks::validate_hooks( 'x',
            { site_pages => [ { page => 'a.md', path => 'M::f', depends => [$bad] } ] } );
        ok( scalar @p, "'$bad' is refused" );
    }
    my @ok = Lazysite::Extensions::Hooks::validate_hooks( 'x',
        { site_pages => [ { page => 'a.md', path => 'M::f', depends => ['payments.conf'] } ] } );
    is( scalar @ok, 0, 'a plain name is accepted' ) or diag explain \@ok;
};

done_testing;
