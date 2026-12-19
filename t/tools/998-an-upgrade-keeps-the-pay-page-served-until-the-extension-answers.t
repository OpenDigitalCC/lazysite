#!/usr/bin/perl
# SM1590: THE PAY PAGE STAYS SERVED ACROSS THE UPGRADE THAT MOVES IT INTO THE PAYMENTS EXTENSION.
#
# SM1587 moved the pay page out of the starter into the payments extension, which serves it through
# the site_pages hook. The extension answers only from the hook index (lazysite/extensions.index.json),
# and the previous release's index has no site_pages entry for it: the index is rebuilt late in the
# install, after the installer's other steps. An upgrade that removed a site's unedited pay.md in its
# file step left /pay answering 404 from that moment until the rebuild. The installer now removes the
# copy after the rebuild, and only if the installed engine itself serves the page with the copy moved
# aside (finish_moved_pages, engine_serves_page): it runs the processor and asks.
#
# The scenarios are run as a reinstall of this tree over a site made as the last release left it: pay.md
# laid with its checksum in the install state, the extension's pages/ directory absent from the site, the
# hook index without the extension's site page. A probe, loaded into every perl process the install
# starts (PERL5OPT), asks the site's own processor for /pay at the start of that process and logs what
# it got. So /pay is asked at the start of the install, before the handler conversion, before the index
# is rebuilt and after: every step that starts a process.
#
#   * payments on, an unedited pay.md: /pay answers at every step, the copy is removed once the engine
#     serves the page, and /pay still answers after it
#   * payments on, the index rebuild fails: the copy stays, the upgrade says so, /pay answers at
#     every step, and a later upgrade that rebuilds it removes the copy
#   * payments on, payments_pay_page set to another path, and a faulty payments configuration (the
#     path function answers nothing): the copy stays and /pay stays served
#   * payments on, the processor cannot be run for the question: the copy stays
#   * payments on, a pool running for the site from before the engine was installed: the copy stays
#     (the pool holds the old engine); a pool started after it: the question is asked and the copy goes
#   * payments on, an edited pay.md, and one with no recorded state: kept, /pay answers at every step
#   * payments off: removed, as SM1587 decided (the site loses /pay and is told)
#
# Sabotage: the copy left in place while the engine is asked (the page served by the copy itself) turns
# the other-path and faulty-configuration subtests red; the pool check removed turns the pool subtest red;
# a processor that cannot be asked counted as served turns the cannot-run subtest red; the status check
# removed turns the failed-rebuild subtest red.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path remove_tree);
use File::Basename qw(dirname);
use File::Temp     ();
use Digest::SHA    qw(sha256_hex);
use JSON::PP       ();
use IO::Socket::UNIX;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root repo_manifest_guard site_tempdir run_child);

# SM1590_ONLY=<regexp> runs only the subtests whose name matches (a sabotage run wants one guard's subtests)
{
    my $only = $ENV{SM1590_ONLY};
    my $real = \&Test::More::subtest;
    no warnings 'redefine';
    *subtest = sub {
        my ( $name, $code ) = @_;
        return pass("not run: $name") if defined $only && length $only && $name !~ /$only/;
        return $real->( $name, $code );
    };
}

my $ROOT     = repo_root();
my $INSTALL  = "$ROOT/install.pl";
my $MF_GUARD = repo_manifest_guard();
my $GROUP    = getgrgid( $) + 0 ) // ( $) + 0 );

sub run {
    my ($cmd) = @_;
    my $r = run_child( $cmd, stderr => 'merge' );
    return ( $r->{out} // '', $r->{status} >> 8 );
}

sub spit { my ( $f, $c ) = @_; open my $fh, '>', $f or die "$f: $!"; print {$fh} $c; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; return scalar <$fh> }
sub tag   { return 'sha256:' . sha256_hex( $_[0] ) }

# The probe: in every perl process, before anything else, ask the site's processor for /pay and log the
# answer. SM1590_FAIL_INDEX makes the process that rebuilds the hook index (it runs as `-e`) fail;
# SM1590_BREAK_PROBE makes that process take the processor's permissions away, so the installer's
# question cannot be asked.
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
    my ( $out, $rc ) = run( [ $^X, $INSTALL, '--mode', 'reinstall', '--docroot', $d, '--cgibin', dirname($d) . '/cgi-bin', '--serving-group', $GROUP, ( $o{dry_run} ? '--dry-run' : () ) ] );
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

subtest 'payments on, an unedited pay.md: /pay answers at every step, the copy goes once the engine serves the page' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    ok( pay_now($d), 'before: the site\'s own copy answers /pay' );
    my ( $out, $rc, $lines ) = reinstall($d);
    cmp_ok( $rc, '!=', 1, 'reinstalled (exit 4 is the health check of a bare test site)' ) or diag $out;
    steps_ok( $lines, 'upgrade' );
    ok( !-e $f,                'the unedited pay.md is removed' );
    ok( !glob("$d/.pay.md.*"), 'and nothing is left aside' );
    ok( pay_now($d),           'after: the extension answers /pay' );
    like( $out, qr{MOVED PAGE: /pay was a page of this site and is now the 'payments' extension's, which is on: the engine served it from the extension}, 'and the output says so' );
};

subtest 'payments on, the index rebuild fails: the copy stays, the upgrade says so, a later upgrade removes it' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    my ( $out, $rc, $lines ) = reinstall( $d, fail_index => 1 );
    steps_ok( $lines, 'failed rebuild' );
    ok( -f $f, 'the copy is kept: the engine does not serve the extension\'s page' );
    ok( pay_now($d), '/pay still answers' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: the engine did not serve it from the extension.*stays on every upgrade until it does}s, 'the output says it is kept, until the engine serves the page' );
    unlike( $out, qr/which is on: the engine served it/, 'and does not say the extension serves it' );
    ( $out, $rc, $lines ) = reinstall($d);
    steps_ok( $lines, 'next upgrade' );
    ok( !-e $f,      'the next upgrade removes the copy' );
    ok( pay_now($d), 'and the extension answers /pay' );
};

# The engine decides, so what the engine refuses leaves the copy: a path function that answers another path
# or nothing, which no reading of the index can see.
for my $case (
    [ 'payments_pay_page is set to another path', "payments_pay_page: /shop/pay\n" ],
    [ 'the payments configuration is faulty (pay_path answers nothing)', "payments_order_reference: SO1\n" ],
    )
{
    my ( $what, $conf ) = @$case;
    subtest "payments on, $what: the copy is kept and /pay stays served" => sub {
        my $d = site( on => 1, payconf => $conf );
        my $f = lay_pay($d);
        my ( $out, $rc, $lines ) = reinstall($d);
        steps_ok( $lines, $what );
        ok( -f $f,       'the copy is kept: the extension does not answer /pay' );
        ok( pay_now($d), '/pay still answers' );
        like( $out, qr{MOVED PAGE: /pay is kept in place: the engine did not serve it from the extension}, 'the output says it is kept' );
        unlike( $out, qr/which is on: the engine served it/, 'and does not say the extension serves it' );
        ok( !glob("$d/.pay.md.*"), 'nothing is left aside' );
    };
}

subtest 'payments on, the processor cannot be run for the question: the copy is kept' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    my ( $out, $rc ) = reinstall( $d, break_probe => 1 );
    chmod 0755, dirname($d) . '/cgi-bin/lazysite-processor.pl';
    ok( -f $f,                 'the copy is kept' );
    ok( !glob("$d/.pay.md.*"), 'nothing is left aside' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: the engine did not serve it from the extension with the copy moved aside \(the processor gave no output\)}, 'the output says the engine could not be asked' );
    ok( pay_now($d), '/pay answers (the copy serves it)' );
};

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

subtest 'payments on, a pool from before the engine was installed holds the old engine: the copy is kept' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    my ( $pools, $srv ) = pool_for( $d, 1_000_000_000 );
    my ( $out, $rc, $lines ) = reinstall( $d, pools_dir => $pools );
    steps_ok( $lines, 'pool' );
    ok( -f $f,       'the copy is kept' );
    ok( pay_now($d), '/pay still answers' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: a pool for this site is running with the engine it had before this upgrade}, 'the output says to restart the pool' );
    ok( !glob("$d/.pay.md.*"), 'nothing is left aside' );
};

subtest 'payments on, a pool started after the engine was installed: the engine is asked and the copy goes' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    my ( $pools, $srv ) = pool_for($d);
    my ( $out, $rc, $lines ) = reinstall( $d, pools_dir => $pools );
    steps_ok( $lines, 'restarted pool' );
    ok( !-e $f,      'the copy is removed' );
    ok( pay_now($d), 'and the extension answers /pay' );
    unlike( $out, qr/a pool for this site is running/, 'with no word of a pool' );
};

subtest 'payments on, an edited pay.md or one with no recorded state: kept, /pay answers at every step' => sub {
    for my $case ( [ edit => 'an edited pay.md' ], [ no_state => 'a pay.md with no recorded state' ] ) {
        my ( $opt, $what ) = @$case;
        my $d = site( on => 1 );
        my $f = lay_pay( $d, $opt => 1 );
        my ( $out, $rc, $lines ) = reinstall($d);
        steps_ok( $lines, $what );
        ok( -f $f,       "$what is kept" );
        ok( pay_now($d), "$what: /pay answers after" );
        unlike( $out, qr/MOVED PAGE/, "$what: and no moved-page line" );
    }
};

# Stand-ins for the processor, put in place after the file step (the probe does it) so the installer's own
# question meets them. They act only for that question (it sets REQUEST_URI; the probe does not) and
# answer the probe's question as a served page, so nothing else in the install notices.
my $STUB_HEAD = <<'PL';
my $d = $ENV{DOCUMENT_ROOT};
unless ( $ENV{REQUEST_URI} ) { print "Content-Type: text/html\r\n\r\nPay for your order\n"; exit 0 }
PL
my $ANSWER_404 = qq{print "Status: 404 Not Found\\r\\n\\r\\nno\\n";\n};
my $HOST_COPY  = 'lazysite/cache/hosts/shop.example/pay.html';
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

# A render of the page in the content root and in a host's cache.
sub lay_renders {
    my ($d) = @_;
    make_path("$d/lazysite/cache/hosts/shop.example");
    spit( "$d/pay.html",   "<html><body>Pay for your order (render)</body></html>\n" );
    spit( "$d/$HOST_COPY", "<html><body>Pay for your order (host render)</body></html>\n" );
    return;
}

subtest 'a stale pay.html render would answer 200 for a page the extension does not serve: the copy is kept' => sub {
    my $d = site( on => 1, payconf => "payments_pay_page: /shop/pay\n" );
    my $f = lay_pay($d);
    lay_renders($d);
    my ( $out, $rc ) = reinstall($d);
    ok( -f $f, 'the copy is kept: with the copy and its render aside nothing answers /pay' );
    ok( -f "$d/pay.html",   'the render is back in place' );
    ok( -f "$d/$HOST_COPY", 'and so is the host cache copy' );
    ok( !glob("$d/.pay.*"), 'nothing is left aside' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: the engine did not serve it from the extension}, 'the output says it is kept' );
};

subtest 'the copy, its render and a host cache copy are all aside while the engine is asked, and back after' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    lay_renders($d);
    my ( $out, $rc ) = reinstall( $d, stub => 'seen' );
    my $seen = slurp( dirname($d) . '/seen.txt' );
    like( $seen, qr{^pay\.md absent aside present$}m,        'the copy was aside' );
    like( $seen, qr{^pay\.html absent aside present$}m,      'the render was aside' );
    like( $seen, qr{^\Q$HOST_COPY\E absent aside present$}m, 'the host cache copy was aside' );
    ok( -f $f && -f "$d/pay.html" && -f "$d/$HOST_COPY", 'all three are back (the stand-in answered 404)' );
    ok( !glob("$d/.pay.*") && !glob("$d/lazysite/cache/hosts/shop.example/.pay.*"), 'nothing is left aside' );
};

subtest 'the processor hangs: the question times out, the copy and renders are put back and kept' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    lay_renders($d);
    my $t0 = time;
    my ( $out, $rc ) = reinstall( $d, stub => 'hang', timeout => 2 );
    cmp_ok( time - $t0, '<', 25, 'the install did not wait for the hung processor' );
    ok( -f $f && -f "$d/pay.html" && -f "$d/$HOST_COPY", 'the copy and its renders are back' );
    ok( !glob("$d/.pay.*"),                              'nothing is left aside' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: .*\(the processor did not answer within 2 seconds\)}, 'the output says the engine did not answer in time' );
};

subtest 'a render that cannot be put back: the copy is back first, the other render too, and the failure is named' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    lay_renders($d);
    my ( $out, $rc ) = reinstall( $d, stub => 'blockrender' );
    isnt( $rc, 255, 'the installer did not die' );
    ok( -f $f,              'the copy is back' );
    ok( -f "$d/$HOST_COPY", 'the host cache copy is back although the render before it could not be' );
    ok( -e "$d/.pay.html.sm1590-aside", 'the render that could not be put back is named by its aside file' );
    like( $out, qr{could not be put back: \S*\.pay\.html\.sm1590-aside to \S*/pay\.html}, 'the output names it' );
    like( $out, qr{MOVED PAGE: /pay is kept in place}, 'and the copy is kept' );
};

subtest 'the copy itself cannot be put back: the installer says so and goes on, the renders are back' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    lay_renders($d);
    my ( $out, $rc ) = reinstall( $d, stub => 'blockcopy' );
    isnt( $rc, 255, 'the installer did not die on the missing copy' );
    unlike( $out, qr/Can't open|Cannot open|No such file/, 'and no file error' );
    ok( -f "$d/pay.html" && -f "$d/$HOST_COPY", 'the renders are back' );
    like( $out, qr{could not be put back: \S*\.pay\.md\.sm1590-aside to \S*/pay\.md}, 'the output names the copy' );
};

subtest 'a run killed with the copy aside: the next upgrade puts it back first, and a dry run only says so' => sub {
    for my $case ( [ 'the engine serves the page', undef ], [ 'the engine does not', "payments_pay_page: /shop/pay\n" ] ) {
        my ( $what, $payconf ) = @$case;
        my $d = site( on => 1, payconf => $payconf );
        my $f = lay_pay($d);
        lay_renders($d);
        my $aside = "$d/.pay.md.sm1590-aside";
        rename $f,            $aside                      or die "$f: $!";
        rename "$d/pay.html", "$d/.pay.html.sm1590-aside" or die $!;
        my ( $out, $rc ) = reinstall( $d, dry_run => 1 );
        like( $out, qr{would put back: \S*/pay\.md}, "$what: a dry run says it would put the copy back" );
        ok( -e $aside && !-e $f, "$what: ...and puts nothing back" );
        ( $out, $rc ) = reinstall($d);
        like( $out, qr{restored:\s+\S*/pay\.md}, "$what: the upgrade says it put the copy back" );
        ok( !glob("$d/.pay.*"), "$what: nothing is left aside" );
        if ($payconf) {
            ok( -f $f && pay_now($d), "$what: the copy is back, kept, and answers /pay" );
        }
        else {
            ok( !-e $f && pay_now($d), "$what: the copy was handled as any other, removed, and the extension answers /pay" );
        }
    }
};

# the pool holds the whole engine, not the processor file alone
sub engine_pool_case {
    my ( $edit, $age_up ) = @_;
    my $d  = site( on => 1 );
    my $f  = lay_pay($d);
    my $ex = dirname($d) . '/cgi-bin/lazysite-processor/extensions.pm';
    ok( -f $ex, 'the engine has lazysite-processor/extensions.pm' );
    if ($edit) {
        spit( $ex, slurp($ex) . "\n# a local edit the upgrade puts right\n" );
    }
    my $t = time + 3600;
    utime( $t, $t, $ex ) if $age_up;
    my ( $pools, $srv ) = pool_for($d);
    my ( $out, $rc, $lines ) = reinstall( $d, pools_dir => $pools );
    return ( $d, $f, $out );
}

subtest 'a pool made before the newest engine file was written holds an older engine: the copy is kept' => sub {
    my ( $d, $f, $out ) = engine_pool_case( 0, 1 );
    ok( -f $f, 'the copy is kept' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: a pool for this site is running}, 'the output says to restart the pool' );
};

subtest 'an engine file other than the processor changed in this upgrade: a running pool cannot hold it, the copy is kept' => sub {
    my ( $d, $f, $out ) = engine_pool_case( 1, 0 );
    ok( -f $f, 'the copy is kept' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: a pool for this site is running}, 'the output says to restart the pool' );
};

subtest 'payments off, the dry run says the copy is removed; payments on, only if the engine serves it' => sub {
    my $d = site();
    lay_pay($d);
    my ( $out, $rc ) = reinstall( $d, dry_run => 1 );
    like( $out, qr{pay\.md \(now the 'payments' extension's page: removed after the upgrade, as the extension is off}, 'off: removed' );
    my $e = site( on => 1 );
    lay_pay($e);
    ( $out, $rc ) = reinstall( $e, dry_run => 1 );
    like( $out, qr{pay\.md \(now the 'payments' extension's page: removed after the upgrade only if the engine serves it}, 'on: only if the engine serves it' );
};

subtest 'payments off: the unedited pay.md is removed and the site is told it loses /pay' => sub {
    my $d = site();
    my $f = lay_pay($d);
    my ( $out, $rc ) = reinstall($d);
    ok( !-e $f,       'removed, as SM1587 decided' );
    ok( !pay_now($d), 'and /pay answers nothing' );
    like( $out, qr{MOVED PAGE: /pay was a page of this site and is now the 'payments' extension's, which is off: /pay no longer answers}, 'and the output says so' );
};

done_testing;
