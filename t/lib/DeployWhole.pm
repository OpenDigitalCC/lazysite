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

our @EXPORT_OK = qw(init whole deb web_tpl $MARK $REG);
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
sub web_tpl { my $r = shift; return $r->{files}{'hestia/data/users/siteuser/web.conf'} =~ /DOMAIN='example\.test' .* TPL='([^']*)'/ ? $1 : '?' }
$REG = 'etc/lazysite/sites.d/example.test';

1;
