#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY TAKES THE SCRIPT'S ARGUMENTS.
#
# `lazysite-hestia-domain deploy USER DOMAIN [options]` and `lazysite-hestia-deploy.sh USER
# DOMAIN [STAGE_DIR] [options]` are run here, each from the same fixture (t/lib/DeployParity.pm),
# as the whole script and the whole verb, and what they leave is compared: the exit status,
# stdout and stderr, every file and its mode, and the host commands in the order they ran.
# This file holds the script's arguments and what it refuses before it touches anything (lines
# 80-135); t/tools/876-878 hold the runs that go on to deploy.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;

# The deb has no STAGE_DIR (the release is the package's), so its usage line leaves it out.
my @no_stage_dir = ( diffs => { err => [ [ qr/ \[STAGE_DIR\]/, '', 'the deb has no STAGE_DIR: the release is /usr/share/lazysite' ] ] } );

subtest 'the arguments: what is refused before anything is touched' => sub {
    my $usage = "usage: lazysite-hestia-domain deploy USER DOMAIN [--sysop NAME] [--channel edge|beta|stable|certified] [--pool on|off]\n";
    my $run = sub {
        my ( $label, $args, %x ) = @_;
        return $fx->parity( $label, whole => 1, real_id => 1, args => $args, %x );
    };

    for my $c ( [ 'no arguments', [] ], [ 'one word', ['u'] ], [ 'four words', [qw(u d e f)] ], [ 'empty USER', [ '', 'd' ] ], [ 'empty DOMAIN', [ 'u', '' ] ] ) {
        my $r = $run->( "usage: $c->[0]", $c->[1], @no_stage_dir );
        is( $r->{perl}{rc}, 2, "$c->[0]: exit 2" );
        is( $r->{perl}{err}, $usage, "$c->[0]: the usage line, which shows --sysop, --channel and --pool" );
        is( $r->{perl}{out} . $r->{perl}{calls}, '', "$c->[0]: nothing else happens" );
    }

    for my $c (
        [ '--sysop with no name',      [qw(u d --sysop)],  qr/\Alazysite-hestia-domain deploy: --sysop needs a name\n\Q$usage\E\z/ ],
        [ '--channel with no value',   [qw(u d --channel)], qr/\Alazysite-hestia-domain deploy: --channel needs a value\n\Q$usage\E\z/ ],
        [ '--pool with no value',      [qw(u d --pool)],   qr/\Alazysite-hestia-domain deploy: --pool needs on or off\n\Q$usage\E\z/ ],
        [ 'an unknown option',         [qw(u d --nonsense)], qr/\Alazysite-hestia-domain deploy: unknown option '--nonsense'\n\Q$usage\E\z/ ],
        [ 'a lone dash',               [qw(u d -)],          qr/unknown option '-'/ ],
        [ 'a lone double dash',        [qw(u d --)],         qr/unknown option '--'/ ],
        [ 'a short option',            [qw(-h)],             qr/unknown option '-h'/ ],
        [ 'an option that looks like a user', [qw(-u d)],    qr/unknown option '-u'/ ],
    ) {
        my ( $label, $args, $re ) = @$c;
        my $r = $run->( "refused: $label", $args, @no_stage_dir );
        is( $r->{perl}{rc}, 2, "$label: exit 2" );
        like( $r->{perl}{err}, $re, "$label: says what and shows the usage" );
    }

    for my $c (
        [ 'an unknown channel',   [qw(u d --channel bogus)],   qr/\Alazysite-hestia-domain deploy: --channel must be edge, beta, stable or certified \(got 'bogus'\)\n\z/ ],
        [ 'an unknown channel (=)', [qw(u d --channel=nightly)], qr/\(got 'nightly'\)/ ],
        [ 'a pool that is neither', [qw(u d --pool maybe)],     qr/\Alazysite-hestia-domain deploy: --pool must be on or off \(got 'maybe'\)\n\z/ ],
        [ 'a pool of one capital',  [qw(u d --pool=On)],        qr/\(got 'On'\)/ ],
        [ 'a sysop name with a space', [ 'u', 'd', '--sysop', 'a b' ], qr/\Alazysite-hestia-domain deploy: --sysop NAME may hold letters, digits, '\.', '_' and '-' only \(got 'a b'\)\n\z/ ],
        [ 'a sysop name with a slash', [qw(u d --sysop=a/b)],   qr/\(got 'a\/b'\)/ ],
        [ 'a DOMAIN with a slash',  [qw(u bad/name)],           qr/\Alazysite-hestia-domain deploy: DOMAIN must be a plain host name: letters, digits, dots and hyphens, no slash or space, no leading dot or hyphen \(got 'bad\/name'\)\n\z/ ],
        [ 'a DOMAIN with a leading dot', [ 'u', '.x' ],         qr/\(got '\.x'\)/ ],
        [ 'a DOMAIN with a space',  [ 'u', 'a b' ],             qr/\(got 'a b'\)/ ],
        [ 'a DOMAIN with an underscore', [ 'u', 'a_b.test' ],   qr/\(got 'a_b\.test'\)/ ],
        [ 'a USER with a slash',    [qw(a/b d)],                qr/\Alazysite-hestia-domain deploy: USER must be a Hestia user name: letters, digits, '\.', '_' and '-', no slash or space, no leading dot or hyphen \(got 'a\/b'\)\n\z/ ],
        [ 'a USER with a leading dot', [qw(.u d)],              qr/\(got '\.u'\)/ ],
        [ 'a USER with a space',    [ 'a b', 'd' ],             qr/\(got 'a b'\)/ ],
    ) {
        my ( $label, $args, $re ) = @$c;
        my $r = $run->( "refused: $label", $args );
        is( $r->{perl}{rc}, 2, "$label: exit 2" );
        like( $r->{perl}{err}, $re, "$label: one line, naming the value" );
        is( $r->{perl}{out} . $r->{perl}{calls}, '', "$label: nothing else happens" );
    }

    # Arguments that pass go on to the root check, which these runs (not root) meet.
    my $root = "lazysite-hestia-domain deploy: must run as root (it sets ownership/perms)\n";
    for my $c (
        [ 'USER DOMAIN',                  [qw(u d)] ],
        [ 'options after',                [qw(u d --sysop sjm --channel stable)] ],
        [ 'options before',               [qw(--sysop sjm --channel=beta u d)] ],
        [ 'options between',              [qw(u --pool off d)] ],
        [ '--pool=off',                   [qw(u d --pool=off)] ],
        [ '--pool on',                    [qw(u d --pool on)] ],
        [ 'each channel',                 [qw(u d --channel=certified)] ],
        [ 'a sysop name of every kind',   [qw(u d --sysop=a.b_c-d)] ],
        [ 'a sysop name that looks like an option', [qw(u d --sysop --channel)] ],
        [ 'a DOMAIN of digits and hyphens', [qw(u 1-2.example)] ],
        [ 'a USER with an underscore',    [qw(_u d)] ],
        [ 'a DOMAIN with a second line (grep checks each line, the script passes it)', [ 'u', "good.example\nbad/x" ] ],
    ) {
        my ( $label, $args ) = @$c;
        my $r = $run->( "accepted: $label", $args );
        is( $r->{perl}{rc}, 1, "$label: on to the root check, which refuses" );
        is( $r->{perl}{err}, $root, "$label: and says so" );
    }

    my $r = $run->( 'a third word is the script\'s STAGE_DIR, which the deb does not take', [qw(u d /opt/release)],
        rc_differs => [ 1, 2, 'the script takes a STAGE_DIR as its third word; the deb\'s release is the package\'s' ],
        diffs => { err => [ [ qr/\Alazysite-hestia-domain deploy: must run as root \(it sets ownership\/perms\)\n\z/, $usage, 'the script goes on to its root check; the deb is told its usage' ] ] } );
    is( $r->{perl}{err}, $usage, 'the deb refuses with its usage' );
    is( $r->{shell}{rc}, 1, 'the script goes on' );
};

# ---- whole runs
#
# What the deb does differently in a whole run, declared once and switched on for the runs that
# reach the step where it shows (a declaration that does not occur is itself a failure):
#   origin    the marker names the flow that wrote it, and the tool says it wrote it;
#   runtime   the script installs the lazysited@ units into /etc/systemd/system and tells
#             systemd, the deb package ships them; the daemon conf's header names the flow;
#   pool_conf the pool conf's header names the flow.
my $MARK = 'var/lib/lazysite/install-origin';
my $FLOW = sub { my $what = shift; return [ qr/written by lazysite-hestia-deploy\.sh\n# \(tarball flow\)/, "written by lazysite-hestia-domain deploy\n# (deb flow)", "the ${what}'s header names the flow" ] };

sub deb {
    my (%f) = @_;
    my ( %d, @so, %fd );
    if ( $f{origin} ) {
        $d{out} = [ [ qr/^(VERIFY OK: [^\n]*\n)/m, sub { $1 . '==> install origin: ' . $fx->path($MARK) . " (deb)\n" }, 'the tool says it wrote the marker; the script is silent' ] ];
        $fd{$MARK} = [ [ qr/^origin=tarball$/m, 'origin=deb', 'the marker names the flow that wrote it' ] ];
    }
    if ( $f{runtime} ) {
        push @so, 'etc/systemd/system/lazysited@.service', 'etc/systemd/system/lazysited@.timer';
        $d{calls} = [ [ qr/^systemctl daemon-reload\n(?=systemctl enable --now lazysited\@)/m, '', 'the script installs the runtime units and tells systemd; the deb package ships them' ] ];
        $fd{'etc/lazysite/daemon/example.test.conf'} = [ $FLOW->('daemon conf') ];
    }
    $fd{'etc/lazysite/pools/example.test.conf'} = [ $FLOW->('pool conf') ] if $f{pool_conf};
    return ( diffs => \%d, shell_only => \@so, file_diffs => \%fd );
}

# A run of the whole deploy, both ways. A new domain, Hestia's templates in place, the pool
# stand-in answering and the site's health check a stand-in that passes, unless a test says so.
sub whole {
    my ( $label, %o ) = @_;
    my $setup = delete $o{setup};
    return $fx->parity(
        $label,
        whole   => 1,
        standin => 'ok',
        %o,
        fixture => { site => 'new', hestia_tpl => 'all', registry => '', %{ delete $o{fixture} // {} } },
        setup   => sub { $_[0]->check_stub( 0, "check (stand-in): ok\n" ) unless $_[0]->{opt}{no_check_stub}; $setup->(@_) if $setup },
    );
}
sub web_tpl { my $r = shift; return $r->{files}{'hestia/data/users/siteuser/web.conf'} =~ /DOMAIN='example\.test' .* TPL='([^']*)'/ ? $1 : '?' }
my $REG = 'etc/lazysite/sites.d/example.test';

subtest 'the verb is wired: it is in the usage, and run as the program it meets the script\'s checks' => sub {
    require TestHelper;
    my $tool = $fx->{tool};
    my $r = TestHelper::run_child( [ $^X, $tool, 'help' ] );
    is( $r->{status}, 0, 'help runs' );
    like( $r->{out}, qr/^  deploy USER DOMAIN \[--sysop NAME\] \[--channel edge\|beta\|stable\|certified\] \[--pool on\|off\]$/m, 'and lists deploy with the script\'s options' );
    like( $r->{out}, qr/LAZYSITE_RELEASE_DIR/, 'and the knob for the release' );
    like( $r->{out}, qr/6 installed and serving on lazysite-app, but the pool did not\n        start\./, 'and exit 6, the status of a pool that does not start (ruling 356)' );

    $r = TestHelper::run_child( [ $^X, $tool, 'deploy', 'u', 'd' ] );
    is( $r->{status} >> 8, 1, 'deploy, not root: exit 1' );
    is( $r->{err}, "lazysite-hestia-domain deploy: must run as root (it sets ownership/perms)\n", 'with the script\'s line' );

    $r = TestHelper::run_child( [ $^X, $tool, 'deploy' ] );
    is( $r->{status} >> 8, 2, 'deploy with no arguments: exit 2' );
    like( $r->{err}, qr/^usage: lazysite-hestia-domain deploy USER DOMAIN /, 'the usage' );

    my $pod = TestHelper::run_child( [ 'podchecker', $tool ], stderr => 'merge' );
    like( $pod->{out}, qr/pod syntax OK/, 'the POD, which documents deploy, is valid' );
    like( slurp($tool), qr/^=item B<deploy> USER DOMAIN /m, 'and does document it' );
};

done_testing();
