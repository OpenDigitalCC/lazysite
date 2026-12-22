package PayPageUpgrade;

# SM1590: THE RIG FOR THE TESTS OF THE UPGRADE THAT MOVES THE PAY PAGE INTO THE PAYMENTS EXTENSION
# (t/tools/998 and t/tools/1640). One file held them all until it ran past the 900 s per-file limit
# on the build machine; the scenarios are now two files that share this rig.
#
# The scenarios are run as a reinstall of this tree over a site made as the last release left it: pay.md
# laid with its checksum in the install state, the extension's pages/ directory absent from the site, the
# hook index without the extension's site page. A probe, loaded into every perl process the install
# starts (PERL5OPT), asks the site's own processor for /pay at the start of that process and logs what
# it got. So /pay is asked at the start of the install, before the handler conversion, before the index
# is rebuilt and after: every step that starts a process.
#
# The probe: in every perl process, before anything else, ask the site's processor for /pay and log the
# answer. SM1590_FAIL_INDEX makes the process that rebuilds the hook index (it runs as `-e`) fail;
# SM1590_BREAK_PROBE makes that process take the processor's permissions away, so the installer's
# question cannot be asked. SM1590_STUB puts a stand-in processor in place for the installer's own
# question (stub_path names one of the stand-ins below).

use strict;
use warnings;
use Exporter 'import';
use Test::More;
use File::Path     qw(make_path remove_tree);
use File::Basename qw(dirname);
use File::Temp     ();
use Digest::SHA    qw(sha256_hex);
use JSON::PP       ();
use IO::Socket::UNIX;
use TestHelper qw(repo_root site_tempdir run_child);

our @EXPORT_OK = qw(run spit slurp site lay_pay reinstall pay_now steps_ok pool_for lay_renders $HOST_COPY);

my $ROOT    = repo_root();
my $INSTALL = "$ROOT/install.pl";
my $GROUP   = getgrgid( $) + 0 ) // ( $) + 0 );

sub run {
    my ($cmd) = @_;
    my $r = run_child( $cmd, stderr => 'merge' );
    return ( $r->{out} // '', $r->{status} >> 8 );
}

sub spit { my ( $f, $c ) = @_; open my $fh, '>', $f or die "$f: $!"; print {$fh} $c; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; return scalar <$fh> }
sub tag   { return 'sha256:' . sha256_hex( $_[0] ) }

my $PROBE_DIR = File::Temp::tempdir( CLEANUP => 1 );
make_path("$PROBE_DIR/no-pools");
spit( "$PROBE_DIR/SM1590Probe.pm", <<'PM' );
package SM1590Probe;
use strict;
use warnings;
BEGIN {
    if ( $ENV{SM1590_LOG} && !$ENV{SM1590_IN_PROBE} ) {
        local $ENV{SM1590_IN_PROBE}    = 1;
        local $ENV{DOCUMENT_ROOT}      = $ENV{SM1590_DOCROOT};
        local $ENV{REDIRECT_URL}       = '/pay';
        local $ENV{REQUEST_METHOD}     = 'GET';
        local $ENV{QUERY_STRING}       = '';
        local $ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';
        my $out = '';
        # fixture text: this module is written to a temp dir and loaded by the installer's children
        if ( open my $p, '-|', $^X, $ENV{SM1590_PROC} ) { local $/; $out = <$p> // ''; close $p }
        my $served = ( $out =~ /Pay for your order/ && $out !~ /^Status:\s*404/m ) ? 'served' : 'NOT-SERVED';
        if ( open my $l, '>>', $ENV{SM1590_LOG} ) { print {$l} "$0\t$served\n"; close $l }
        chmod 0000, $ENV{SM1590_PROC} if $ENV{SM1590_BREAK_PROBE} && $0 eq '-e';
        # a stand-in processor for the installer's own question, put there after the file step
        if ( $ENV{SM1590_STUB} && $0 eq '-e' && open my $src, '<', $ENV{SM1590_STUB} ) {
            local $/;
            my $code = <$src>;
            close $src;
            if ( open my $dst, '>', $ENV{SM1590_PROC} ) { print {$dst} $code; close $dst }
        }
        exit 1 if $ENV{SM1590_FAIL_INDEX} && $0 eq '-e';
    }
}
1;
PM

# Stand-ins for the processor, put in place after the file step (the probe does it) so the installer's own
# question meets them. They act only for that question (it sets REQUEST_URI; the probe does not) and
# answer the probe's question as a served page, so nothing else in the install notices.
our $HOST_COPY = 'lazysite/cache/hosts/shop.example/pay.html';
my $STUB_HEAD = <<'PL';
my $d = $ENV{DOCUMENT_ROOT};
unless ( $ENV{REQUEST_URI} ) { print "Content-Type: text/html\r\n\r\nPay for your order\n"; exit 0 }
PL
my $ANSWER_404 = qq{print "Status: 404 Not Found\\r\\n\\r\\nno\\n";\n};
spit( "$PROBE_DIR/stub-hang.pl", $STUB_HEAD . "sleep 30;\n$ANSWER_404" );
spit( "$PROBE_DIR/stub-blockrender.pl", $STUB_HEAD . qq{mkdir "\$d/pay.html"; mkdir "\$d/pay.html/x";\n$ANSWER_404} );
spit( "$PROBE_DIR/stub-blockcopy.pl", $STUB_HEAD . qq{mkdir "\$d/pay.md"; mkdir "\$d/pay.md/x";\n$ANSWER_404} );
spit( "$PROBE_DIR/stub-seen.pl", $STUB_HEAD . <<'PL' . $ANSWER_404 );
open my $l, '>', "$d/../seen.txt" or exit 0;
for my $p ( 'pay.md', 'pay.html', 'lazysite/cache/hosts/shop.example/pay.html' ) {
    ( my $n = $p ) =~ s{([^/]+)\z}{.$1.sm1590-aside};
    print {$l} "$p ", ( -e "$d/$p" ? 'present' : 'absent' ), ' aside ', ( -e "$d/$n" ? 'present' : 'absent' ), "\n";
}
close $l;
PL

# A provisioned site (no starter), as the last release left it: payments on or off, the extension's pages/
# directory absent, the hook index without the extension's site page. payconf is the text of payments.conf.
sub site {
    my (%o) = @_;
    my $d = site_tempdir();
    make_path( dirname($d) . '/cgi-bin' );
    my ( $out, $rc ) = run( [ $^X, $INSTALL, '--mode', 'provision', '--docroot', $d,
            '--cgibin', dirname($d) . '/cgi-bin', '--serving-group', $GROUP ] );
    is( $rc, 0, 'provisioned' ) or diag $out;
    if ( $o{on} ) {
        my $c = slurp("$d/lazysite/lazysite.conf");
        unless ( $c =~ s{^extensions:\n}{extensions:\n  - extensions/payments.pl\n}m ) {
            $c .= "\n" unless $c =~ /\n\z/;
            $c .= "extensions:\n  - extensions/payments.pl\n";
        }
        spit( "$d/lazysite/lazysite.conf", $c );
    }
    spit( "$d/lazysite/payments.conf", $o{payconf} ) if defined $o{payconf};
    my $pages = dirname($d) . '/extensions/payments/pages';
    ok( -f "$pages/pay.md", 'the payload of this release carries the page' );
    unless ( $o{on} ) {
        remove_tree($pages);
        return $d;
    }

# the index lists the extensions that are on: build it as the installer does, then take the site page
# out, as the last release's index had it
    my $b = run_child( [ $^X, "-I$ROOT/lib", '-MLazysite::Manager::Extensions', '-e', 'exit Lazysite::Manager::Extensions::rebuild_hook_index_main(@ARGV)', $d ], stderr => 'merge' );
    is( $b->{status}, 0, 'the hook index is built' ) or diag $b->{out};
    my $ix = "$d/lazysite/extensions.index.json";
    my $j  = JSON::PP->new->decode( slurp($ix) );
    my ($id) = grep { ( $j->{extensions}{$_}{key} // '' ) eq 'extensions/payments.pl' } keys %{ $j->{extensions} };
    ok( $id && $j->{extensions}{$id}{hooks}{site_pages}, 'the index names the extension\'s site page' ) or diag slurp($ix);
    delete $j->{extensions}{$id}{hooks}{site_pages} if $id;
    spit( $ix, JSON::PP->new->canonical->encode($j) );
    remove_tree($pages);
    ok( !-e $pages, '...and the site is made as the last release left it, without the page in the payload' );
    return $d;
}

my $LAID = "---\nprovenance: lazysite-starter\nstarter_role: content\ntitle: Pay for your order\nauth: none\n---\n\nthe page as the last release shipped it\n";

sub lay_pay {
    my ( $d, %o ) = @_;
    my $f = "$d/pay.md";
    spit( $f, $LAID );
    unless ( $o{no_state} ) {
        my $sf = "$d/lazysite/.install-state.json";
        my $st = JSON::PP->new->decode( slurp($sf) );
        $st->{files}{$f} = tag($LAID);
        spit( $sf, JSON::PP->new->canonical->pretty->encode($st) );
    }
    spit( $f, $LAID . "\nOUR OWN WORDS\n" ) if $o{edit};
    return $f;
}

# Reinstall with the probe, and return ( output, exit code, [ the probe's lines ] ).
my $N = 0;
sub reinstall {
    my ( $d, %o ) = @_;
    my $log = "$PROBE_DIR/probe-" . ++$N . '.log';
    local $ENV{PERL5OPT}           = "-I$PROBE_DIR -MSM1590Probe";
    local $ENV{SM1590_LOG}         = $log;
    local $ENV{SM1590_DOCROOT}     = $d;
    local $ENV{SM1590_PROC}        = dirname($d) . '/cgi-bin/lazysite-processor.pl';
    local $ENV{SM1590_FAIL_INDEX}  = $o{fail_index}  ? 1 : 0;
    local $ENV{SM1590_BREAK_PROBE} = $o{break_probe} ? 1 : 0;
    local $ENV{LAZYSITE_POOLS_DIR} = $o{pools_dir} // "$PROBE_DIR/no-pools";
    local $ENV{SM1590_STUB}        = $o{stub} ? "$PROBE_DIR/stub-$o{stub}.pl" : '';
    local $ENV{LAZYSITE_INSTALL_PROBE_TIMEOUT} = $o{timeout} // '';
    my ( $out, $rc ) = run( [ $^X, $INSTALL, '--mode', $o{mode} // 'reinstall', '--docroot', $d, '--cgibin', dirname($d) . '/cgi-bin', '--serving-group', $o{group} // $GROUP, ( $o{dry_run} ? '--dry-run' : () ) ] );
    my @lines = split /\n/, slurp($log);
    return ( $out, $rc, \@lines );
}

# /pay asked for after the install, with no probe.
sub pay_now {
    my ($d) = @_;
    local $ENV{DOCUMENT_ROOT}      = $d;
    local $ENV{REDIRECT_URL}       = '/pay';
    local $ENV{REQUEST_METHOD}     = 'GET';
    local $ENV{QUERY_STRING}       = '';
    local $ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';
    local $ENV{PERL5OPT}           = '';
    my $r = run_child( [ $^X, dirname($d) . '/cgi-bin/lazysite-processor.pl' ], stderr => 'discard' );
    return ( $r->{out} =~ /Pay for your order/ && $r->{out} !~ /^Status:\s*404/m ) ? 1 : 0;
}

sub steps_ok {
    my ( $lines, $what ) = @_;
    my @bad = grep { !/\tserved\z/ } @$lines;
    cmp_ok( scalar @$lines, '>=', 4, "$what: /pay was asked at each process the install started" ) or diag join "\n", @$lines;
    ok( ( grep { /lazysite-handlers\.pl/ } @$lines ), "$what: ...among them the handler conversion, which runs after the file step" );
    ok( ( grep { /\A-e\t/ } @$lines ), "$what: ...and the hook index rebuild" );
    is_deeply( \@bad, [], "$what: /pay answered at every one" ) or diag join "\n", @$lines;
    return;
}

# A pool conf naming the site, a socket that answers, and the socket's age.
sub pool_for {
    my ( $d, $age ) = @_;
    my $dir  = File::Temp::tempdir( CLEANUP => 1 );
    my $sock = "$dir/pool.sock";
    my $srv = IO::Socket::UNIX->new( Local => $sock, Type => SOCK_STREAM, Listen => 5 ) or die "listen $sock: $!";
    utime( $age, $age, $sock ) if defined $age;
    spit( "$dir/example.conf", "DOCROOT=$d\nSOCKET=$sock\nUSER=nobody\n" );
    return ( $dir, $srv );
}

# A render of the page in the content root and in a host's cache.
sub lay_renders {
    my ($d) = @_;
    make_path("$d/lazysite/cache/hosts/shop.example");
    spit( "$d/pay.html",   "<html><body>Pay for your order (render)</body></html>\n" );
    spit( "$d/$HOST_COPY", "<html><body>Pay for your order (host render)</body></html>\n" );
    return;
}

1;
