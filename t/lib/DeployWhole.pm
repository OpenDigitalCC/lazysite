package DeployWhole;

# n958 / SM1540 step 2: what the whole-run parity tests (t/tools/876-878) share. A whole run is the
# deploy script and `lazysite-hestia-domain deploy` each run from the same fixture
# (t/lib/DeployParity.pm); `whole` does one run both ways and compares, `deb` declares what the
# deb does differently in a run that reaches the step where it shows, and `init` is given the
# fixture the test made.
use strict;
use warnings;
use Exporter 'import';
use DeployParity qw(spit slurp);

our @EXPORT_OK = qw(init whole deb rollout deb_rollout web_tpl $MARK $REG);
our ( $FX, $MARK, $REG );

sub init { $FX = shift; return $FX }

#
# What the deb does differently in a whole run, declared once and switched on for the runs that
# reach the step where it shows (a declaration that does not occur is itself a failure):
#   origin    the marker names the flow that wrote it, and the tool says it wrote it;
#   runtime   the script installs the lazysited@ units into /etc/systemd/system and tells
#             systemd, the deb package ships them; the daemon conf's header names the flow;
#   pool_conf the pool conf's header names the flow.
$MARK = 'var/lib/lazysite/install-origin';
my $FLOW = sub { my $what = shift; return [ qr/written by lazysite-hestia-deploy\.sh\n# \(tarball flow\)/, "written by lazysite-hestia-domain deploy\n# (deb flow)", "the ${what}'s header names the flow" ] };

sub deb {
    my (%f) = @_;
    my ( %d, @so, %fd );
    if ( $f{origin} ) {
        $d{out} = [ [ qr/^(VERIFY OK: [^\n]*\n)/m, sub { $1 . '==> install origin: ' . $FX->path($MARK) . " (deb)\n" }, 'the tool says it wrote the marker; the script is silent' ] ];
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
    return $FX->parity(
        $label,
        whole   => 1,
        standin => 'ok',
        %o,
        fixture => { site => 'new', hestia_tpl => 'all', registry => '', %{ delete $o{fixture} // {} } },
        setup   => sub { $_[0]->check_stub( 0, "check (stand-in): ok\n" ) unless $_[0]->{opt}{no_check_stub}; $setup->(@_) if $setup },
    );
}
#
# n960 / SM1540 step 3: the whole rollout, both ways (the fixture is made with `rollout => 1`).
# `rollout` does one run of the whole updater and of the whole verb from the same host, which is
# `sites => [ { user, domain, ... } ]` (add_site's options; none = an empty host), and compares.
# `deb_rollout` declares what the deb does differently, for the runs that reach where it shows (a
# declaration that does not occur is itself a failure):
#   release   the script's refusal when the release has no deploy script is the verb's "no install.pl";
#   hint      the hint after the excluded domains names `rollout --list`, not the lister;
#   deploy    the per-site deploy is the verb's own, in process: the script's names (its `$0`, its
#             "rerun with" line) and the origin marker, the runtime units and the conf headers, which
#             step 2 declares for the deploy, show in each site's output and files (see `deb`).
sub rollout {
    my ( $label, %o ) = @_;
    my $setup = delete $o{setup};
    my $sites = delete $o{sites} // [];
    my $stage = delete $o{stage} // {};
    return $FX->parity(
        $label,
        whole   => 'rollout',
        %o,
        fixture => { site => 0, hestia_tpl => 'all', %{ delete $o{fixture} // {} } },
        setup   => sub { $_[0]->mixed_host(@$sites); $setup->(@_) if $setup },
    );
}

sub deb_rollout {
    my (%f) = @_;
    my ( %d, @so, %fd );
    if ( $f{release} ) {
        push @{ $d{err} }, [ qr/: no deploy script under STAGE /, ': no install.pl under STAGE ', 'the script has three refusals (no deploy script, no vhost library, no lister); the verb has one, no install.pl' ];
    }
    if ( $f{hint} ) {
        push @{ $d{out} }, [ qr/\(bash \S*lazysite-hestia-list\.sh\)\./, '(lazysite-hestia-domain rollout --list shows each).', 'the verb has no lister to name; it names its own --list' ];
    }
    if ( $f{deploy} ) {

        # Each site's deploy is the verb's own, in process. What step 2 declares for the deploy shows
        # per site: the marker (the first deploy writes it and says so; a later one finds it), the
        # runtime units (the package ships them), the conf headers (the flow's name); and what the
        # script says of itself: the line that says how to rerun it.
        # (A quiet run prints nothing of a deploy that worked: the two lines below show only where
        # run_quiet prints the whole output, `printed => 1`.)
        my $first = 0;
        if ( $f{printed} ) {
            push @{ $d{out} }, [ qr/^(VERIFY OK: [^\n]*\n)/m, sub { $first++ ? $1 : $1 . '==> install origin: ' . $FX->path($MARK) . " (deb)\n" }, 'the first deploy writes the marker and says so; the script is silent' ];
            push @{ $d{out} }, [ qr{\S+/installers/hestia/lazysite-hestia-deploy\.sh (\S+) (\S+) \S+/h/stage }, sub { "lazysite-hestia-domain deploy $1 $2 " }, 'the deb says to rerun the verb, not the script' ];
        }
        $fd{$MARK} = [ [ qr/^origin=tarball$/m, 'origin=deb', 'the marker names the flow that wrote it' ] ];
        push @so, 'etc/systemd/system/lazysited@.service', 'etc/systemd/system/lazysited@.timer';
        push @{ $d{calls} }, [ qr/^systemctl daemon-reload\n(?=systemctl enable --now lazysited\@)/m, '', 'the script installs the runtime units and tells systemd; the deb package ships them' ];
        for my $dom ( @{ $f{deploy} } ) {
            $fd{"etc/lazysite/daemon/$dom.conf"} = [ $FLOW->('daemon conf') ];
        }
        for my $dom ( @{ $f{pool_conf} // [] } ) { $fd{"etc/lazysite/pools/$dom.conf"} = [ $FLOW->('pool conf') ] }
    }
    return ( diffs => \%d, shell_only => \@so, file_diffs => \%fd );
}
sub web_tpl { my $r = shift; return $r->{files}{'hestia/data/users/siteuser/web.conf'} =~ /DOMAIN='example\.test' .* TPL='([^']*)'/ ? $1 : '?' }
$REG = 'etc/lazysite/sites.d/example.test';

1;
