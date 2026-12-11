#!/usr/bin/perl
# SM1559 (ruling 375): A KEPT PAGE IS SERVED WHILE IT RE-RENDERS, AND A FAILED
# READ KEEPS THE GOOD COPY.
#
# Through the real processor, run as the CGI it is, against a fixture extension
# whose page source the test steers from files (the source reads its mode and its
# value on each call, and logs each call):
#
#   * ONE RENDER AT A TIME: a kept page whose ttl has lapsed is rendered by the
#     request that takes the page's lock; a second request, made while the first
#     is inside its render, gets the lapsed copy at once - the source is called
#     once, the second request has no `write` phase and says so in its
#     Server-Timing desc;
#   * THE HARD LIMIT (`kept_max_age`): a copy older than it is rendered in the
#     request, lock held by another or not; a copy that is absent likewise;
#   * A FAILED READ KEEPS THE GOOD COPY: the copy is byte for byte what it was,
#     its mtime unchanged, the WARN names the page and the source and no data, and
#     the visitor who caused the render is sent the copy;
#   * FIRST RENDER: a failed read with no copy is served and kept nowhere;
#   * A source that REFUSES the same way on every render (no `failed`) is kept as
#     before; a per-visitor page is never kept and never served from a copy.
#
# Sabotage: drop the `render_lock_take` check in lazysite-processor.pl's main and
# the second request renders (the call count is 2); let process_md write a render
# whose read failed (pipeline.pm) and the good copy is overwritten.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       ();
use POSIX          ();
use File::Find     ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir setup_test_site processor_path);
use Lazysite::Manager::Extensions qw(action_extension_enable);

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; my $t = <$fh>; close $fh; return $t }
sub nap { select( undef, undef, undef, $_[0] ); return }

sub write_extension {
    my ( $path, $desc ) = @_;
    my $json = JSON::PP->new->canonical->encode($desc);
    $json =~ s/'/'\\''/g;
    spit( $path, "#!/usr/bin/perl\nprint q'$json' if \@ARGV && \$ARGV[0] eq '--describe';\nexit 0;\n" );
    chmod 0755, $path or die $!;
    return;
}

my $N = 0;

# A site with the probe extension beside it. `flip` is a live source (so the
# page is judged on its ttl, as an Odoo page is); `steady` answers the same way
# every time, `me` is per viewer. Each call is appended to $PROBE_DIR/calls.
sub fixture {
    my $M    = 'Kept' . ++$N;
    my $d    = site_tempdir();
    my $base = dirname($d);
    setup_test_site($d);
    make_path("$base/extensions/probe/lib/${M}");
    my @src = (
        { prefix => 'probe-flip',   resolve => "${M}::Sources::flip",   read_only => 1, live => 1 },
        { prefix => 'probe-refuse', resolve => "${M}::Sources::refuse", read_only => 1, live => 1 },
        { prefix => 'probe-me',     resolve => "${M}::Sources::me",     read_only => 1, per_viewer => 1 },
    );
    write_extension( "$base/extensions/probe.pl", {
            id => 'probe', name => 'Probe', contract => 1,
            config_file => 'lazysite/probe.conf', config_schema => [ { key => 'note', label => 'Note', type => 'text' } ],
            owns => { hooks => { page_sources => \@src } } } );
    spit( "$base/extensions/probe/lib/${M}/Sources.pm", <<"PM" );
package ${M}::Sources;
use strict; use warnings;
sub _dir { return \$ENV{PROBE_DIR} }
sub _slurp { open my \$fh, '<', \$_[0] or return ''; local \$/; my \$t = <\$fh>; close \$fh; chomp \$t; return \$t }
sub _call { my (\$who) = \@_; open my \$fh, '>>', _dir() . '/calls' or die; print {\$fh} "\$who\\n"; close \$fh }
sub flip {
    my (\$spec, \$ctx) = \@_;
    _call('flip');
    my \$mode = _slurp( _dir() . '/mode' ) || 'ok';
    if ( \$mode eq 'wait' ) {
        open my \$s, '>', _dir() . '/started' or die; close \$s;
        for ( 1 .. 200 ) { last if -e _dir() . '/release'; select( undef, undef, undef, 0.05 ) }
    }
    return ( undef, 'the probe is down', kind => 'down', failed => 1 ) if \$mode eq 'fail';
    return ( 'DATA-' . _slurp( _dir() . '/value' ) );
}
sub refuse { _call('refuse'); return ( undef, 'the probe says no', kind => 'refused' ) }
sub me { my (\$spec, \$ctx) = \@_; _call('me'); return ( { who => 'x' } ) }
1;
PM
    $Lazysite::Manager::Extensions::DOCROOT = $d;
    my $r = action_extension_enable('extensions/probe.pl');
    die 'the fixture did not enable: ' . ( $r->{error} // '?' ) unless $r->{ok};
    my $pd = "$base/probe";
    make_path($pd);
    open my $cf, '>>', "$d/lazysite/lazysite.conf" or die $!;
    print {$cf} "\nserver_timing: on\n";
    close $cf;
    spit( "$pd/value", 'OLD' );
    return ( $d, $pd );
}

# The environment of one request to the processor, set by the caller's `local`.
sub request_env {
    my ( $docroot, $uri, $pd ) = @_;
    delete $ENV{$_} for grep { /\AHTTP_X_REMOTE_|\AHTTP_COOKIE\z/ } keys %ENV;
    $ENV{DOCUMENT_ROOT}      = $docroot;
    $ENV{REDIRECT_URL}       = $uri;
    $ENV{REQUEST_METHOD}     = 'GET';
    $ENV{QUERY_STRING}       = '';
    $ENV{LAZYSITE_LOG_LEVEL} = 'INFO';
    $ENV{PROBE_DIR}          = $pd;
    return;
}

# One request, to completion: ( output, log ).
sub render {
    my ( $docroot, $uri, $pd ) = @_;
    local %ENV = %ENV;
    request_env( $docroot, $uri, $pd );
    my $logfile = "$pd/render.log";
    unlink $logfile;
    my $proc = processor_path();
    my $out  = qx($^X \Q$proc\E 2>\Q$logfile\E);
    return ( $out, slurp($logfile) );
}

# A request left running: its pid, and where its output goes.
sub start {
    my ( $docroot, $uri, $pd, $tag ) = @_;
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        request_env( $docroot, $uri, $pd );
        open STDOUT, '>', "$pd/$tag.out" or POSIX::_exit(2);
        open STDERR, '>', "$pd/$tag.log" or POSIX::_exit(2);
        exec( $^X, processor_path() ) or POSIX::_exit(3);
    }
    return $pid;
}

# Wait, bounded, for a file to appear.
sub wait_for {
    my ($f) = @_;
    for ( 1 .. 200 ) { return 1 if -e $f; nap(0.05) }
    return 0;
}

# Write a page, then make everything the site is made of older than any copy of
# the page: a copy is stale if the conf, the engine or the source is newer than
# it, and a fixture built a moment ago has all of those newer than a copy this
# test ages by two minutes.
sub page {
    my ( $docroot, $name, $text ) = @_;
    spit( "$docroot/$name", $text );
    my $old = time() - 172800;
    File::Find::find( { no_chdir => 1, wanted => sub { utime( $old, $old, $_ ) } }, $docroot, dirname($docroot) . '/extensions' );
    return;
}

sub calls { my ($pd) = @_; my @l = grep { length } split /\n/, slurp("$pd/calls"); return scalar @l }

sub has_phase { my ( $out, $ph ) = @_; return $out =~ /^Server-Timing:[^\n]*\b\Q$ph\E[;,]/m ? 1 : 0 }

sub age {
    my ( $path, $secs ) = @_;
    my $t = time() - $secs;
    utime( $t, $t, $path ) or die "utime $path: $!";
    return $t;
}

my $PAGE = "---\ntitle: Shop\nttl: 60\ntt_page_var:\n  d: probe-flip:x\n---\nGot [% d %]\n";

# ---------------------------------------------------------------------------
subtest 'two requests for a lapsed kept page give one render' => sub {
    my ( $d, $pd ) = fixture();
    page( $d, 'shop.md', $PAGE );
    my ( $first, undef ) = render( $d, '/shop', $pd );
    like( $first, qr/Got DATA-OLD/, 'the first request renders and keeps the page' );
    ok( -f "$d/shop.html", 'the copy is kept' );
    is( calls($pd), 1, 'one read so far' );

    age( "$d/shop.html", 120 );    # the ttl (60 s) has lapsed
    spit( "$pd/mode",  'wait' );
    spit( "$pd/value", 'NEW' );
    my $a = start( $d, '/shop', $pd, 'a' );
    ok( wait_for("$pd/started"), 'request A is inside its render' );
    is( calls($pd), 2, 'A has made its read' );

    spit( "$pd/mode", 'ok' );
    my ( $b, $blog ) = render( $d, '/shop', $pd );
    like( $b, qr/Got DATA-OLD/, 'request B is sent the kept copy at once' );
    is( calls($pd), 2, 'and made no read of its own' );
    ok( !has_phase( $b, 'write' ), 'B has no write phase' ) or diag $b;
    like( $b, qr/render;desc="kept-during-render"/, 'B says it served the copy while another rendered' );

    spit( "$pd/release", '1' );
    waitpid( $a, 0 );
    like( slurp("$pd/a.out"), qr/Got DATA-NEW/, 'A is sent its own render' );
    is( calls($pd), 2, 'one render in all' );

    my ( $c, undef ) = render( $d, '/shop', $pd );
    like( $c, qr/Got DATA-NEW/, 'the next request is served the new copy' );
    is( calls($pd), 2, 'with no read' );
    unlike( $c, qr/kept-during-render/, 'and does not say it was served during a render' );
};

# ---------------------------------------------------------------------------
subtest 'a copy past the hard limit, or absent, renders in the request' => sub {
    my ( $d, $pd ) = fixture();
    page( $d, 'shop.md', $PAGE );
    render( $d, '/shop', $pd );
    age( "$d/shop.html", 120 );
    spit( "$pd/mode",  'wait' );
    spit( "$pd/value", 'NEW' );
    my $a = start( $d, '/shop', $pd, 'a' );
    ok( wait_for("$pd/started"), 'A holds the render lock' );
    spit( "$pd/mode", 'ok' );

    # Past the default hour: the copy is not served on A's account.
    age( "$d/shop.html", 5000 );
    my $before = calls($pd);
    my ( $b, undef ) = render( $d, '/shop', $pd );
    like( $b, qr/Got DATA-NEW/, 'a copy past the hard limit is rendered in the request' );
    is( calls($pd), $before + 1, 'with a read of its own' );
    unlike( $b, qr/kept-during-render/, 'and is not the served copy' );
    spit( "$pd/release", '1' );
    waitpid( $a, 0 );

    # The limit is the site's: kept_max_age.
    my ( $d2, $pd2 ) = fixture();
    open my $cf, '>>', "$d2/lazysite/lazysite.conf" or die $!;
    print {$cf} "kept_max_age: 100\n";
    close $cf;
    page( $d2, 'shop.md', $PAGE );
    render( $d2, '/shop', $pd2 );
    age( "$d2/shop.html", 120 );
    spit( "$pd2/mode",  'wait' );
    spit( "$pd2/value", 'NEW' );
    my $a2 = start( $d2, '/shop', $pd2, 'a' );
    ok( wait_for("$pd2/started"), 'A holds the render lock on the second site' );
    spit( "$pd2/mode", 'ok' );
    my ( $b2, undef ) = render( $d2, '/shop', $pd2 );
    like( $b2, qr/Got DATA-NEW/, 'kept_max_age: 100 renders a copy 120 s old in the request' );
    spit( "$pd2/release", '1' );
    waitpid( $a2, 0 );

    # Absent: no copy, so the request renders whoever holds the lock.
    my ( $d3, $pd3 ) = fixture();
    page( $d3, 'shop.md', $PAGE );
    my ( $c, undef ) = render( $d3, '/shop', $pd3 );
    like( $c, qr/Got DATA-OLD/, 'with no copy the request renders' );
};

# ---------------------------------------------------------------------------
subtest 'a failed read keeps the good copy' => sub {
    my ( $d, $pd ) = fixture();
    page( $d, 'shop.md', $PAGE );
    render( $d, '/shop', $pd );
    my $kept  = slurp("$d/shop.html");
    my $stamp = age( "$d/shop.html", 120 );
    like( $kept, qr/Got DATA-OLD/, 'the good copy is kept' );

    spit( "$pd/mode",  'fail' );
    spit( "$pd/value", 'NEW-SECRET-VALUE' );
    my ( $out, $log ) = render( $d, '/shop', $pd );
    like( $out, qr/Got DATA-OLD/, 'the visitor who caused the render is sent the good copy' );
    unlike( $out, qr/NEW-SECRET-VALUE/, 'not the render' );
    is( slurp("$d/shop.html"),               $kept,  'the copy is byte for byte what it was' );
    is( ( stat "$d/shop.html" )[9],          $stamp, 'its mtime is unchanged: it is not freshened' );
    like( $log, qr/WARN.*\/shop.*a page-variable read failed; the kept copy is served and left as it was.*probe-flip\(d\)/,
        'the WARN names the page and the source' ) or diag $log;
    unlike( $log, qr/NEW-SECRET-VALUE|Got /, 'and carries no data' );
    unlike( $out, qr/kept-during-render/, 'it was not served during another render' );

    # And once the read works again, the page is rendered and kept.
    spit( "$pd/mode", 'ok' );
    my ( $again, undef ) = render( $d, '/shop', $pd );
    like( $again, qr/Got DATA-NEW-SECRET-VALUE/, 'the next request renders afresh' );
    like( slurp("$d/shop.html"), qr/Got DATA-NEW-SECRET-VALUE/, 'and keeps it' );
};

# ---------------------------------------------------------------------------
subtest 'a first render whose read failed is served and not kept' => sub {
    my ( $d, $pd ) = fixture();
    page( $d, 'shop.md', $PAGE );
    spit( "$pd/mode",   'fail' );
    my ( $out, $log ) = render( $d, '/shop', $pd );
    like( $out, qr/Got /, 'the render is served as it is today' );
    ok( !-e "$d/shop.html", 'and kept nowhere' );
    like( $log, qr/WARN.*no kept copy; the render is served and not kept.*probe-flip\(d\)/, 'the WARN says so' ) or diag $log;
    my $n = calls($pd);
    render( $d, '/shop', $pd );
    is( calls($pd), $n + 1, 'the next request reads again' );
};

# ---------------------------------------------------------------------------
subtest 'a refusal that is the same on every render is kept as before' => sub {
    my ( $d, $pd ) = fixture();
    page( $d, 'refuse.md', "---\ntitle: R\nttl: 60\ntt_page_var:\n  d: probe-refuse:x\n---\nGot [% d %]|\n" );
    my ( $out, undef ) = render( $d, '/refuse', $pd );
    like( $out, qr/Got \|/, 'the page renders empty' );
    ok( -f "$d/refuse.html", 'and is kept, since nothing failed' );
};

# ---------------------------------------------------------------------------
subtest 'a per-visitor page is never kept and never served from a copy' => sub {
    my ( $d, $pd ) = fixture();
    page( $d, 'mine.md', "---\ntitle: Mine\nttl: 60\ntt_page_var:\n  who: probe-me:x\n---\nHi [% who.who %]\n" );
    render( $d, '/mine', $pd );
    render( $d, '/mine', $pd );
    ok( !-e "$d/mine.html", 'no copy is written' );
    is( calls($pd), 2, 'each request renders' );
};

done_testing();
