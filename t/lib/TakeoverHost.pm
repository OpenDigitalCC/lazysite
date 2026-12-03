package TakeoverHost;
# n961 / SM1540 step 4: a tarball Hestia host in a temp directory, and the two things that act
# on it - `lazysite-hestia-domain takeover` (the postinst's verb) and the package's postrm (the
# restore). Nothing here touches the real /etc, /usr/local, /var/lib or systemd: every path the
# verb and the script use has its environment override, and `systemctl` is a stub that logs.
#
# The tarball's files are the real ones at the checkout (installers/systemd/*, tools/lazysite-
# pool.pl), copied the way the deploy copies them (units 0644, launcher 0755).
use strict;
use warnings;
use File::Path qw(make_path);
use File::Find ();
use Digest::SHA ();
use Exporter 'import';
use TestHelper qw(repo_root run_child);

our @EXPORT_OK = qw(slurp spit sha new_host tarball_host run_takeover run_postrm snapshot log_of);

sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; binmode $fh; local $/; return scalar <$fh> }
sub spit  { my ( $p, $b, $mode ) = @_; open my $fh, '>', $p or die "$p: $!"; binmode $fh; print {$fh} $b; close $fh; chmod $mode, $p if defined $mode; return }
sub sha   { return Digest::SHA::sha256_hex( slurp( $_[0] ) ) }

my $ROOT = repo_root();

# A host with nothing of the tarball flow on it: the directories, a systemctl stub and the
# package's launcher.
sub new_host {
    my ($t) = @_;
    my %h = ( t => $t );
    $h{units}    = "$t/etc/systemd/system";
    $h{ldir}     = "$t/usr/local/lib/lazysite/tools";
    $h{adopted}  = "$t/var/lib/lazysite/adopted";
    $h{marker}   = "$t/var/lib/lazysite/install-origin";
    $h{deb}      = "$t/usr/share/lazysite/tools/lazysite-pool.pl";
    $h{release}  = "$t/usr/share/lazysite";
    $h{shipped}  = "$ROOT/installers/hestia/tarball-shipped.sha256";
    $h{run}      = "$t/run/systemd/system";
    $h{log}      = "$t/systemctl.log";
    $h{bin}      = "$t/bin";
    make_path( $h{units}, "$t/var/lib/lazysite", dirname_of( $h{deb} ), $h{run}, $h{bin} );
    spit( $h{deb}, "# the package's launcher\n", 0755 );
    spit( "$t/usr/share/lazysite/VERSION", "9.9.9\n" );
    spit( "$h{bin}/systemctl", "#!/bin/sh\necho \"\$*\" >> \"$h{log}\"\nexit \${SYSTEMCTL_STATUS:-0}\n", 0755 );
    $h{env} = {
        LAZYSITE_TARBALL_UNIT_DIR   => $h{units},
        LAZYSITE_POOL_LAUNCHER_DIR  => $h{ldir},
        LAZYSITE_ADOPTED_DIR        => $h{adopted},
        LAZYSITE_INSTALL_ORIGIN     => $h{marker},
        LAZYSITE_TARBALL_SHIPPED    => $h{shipped},
        LAZYSITE_RELEASE_DIR        => $h{release},
        LAZYSITE_SYSTEMD_RUN_DIR    => $h{run},
        PATH                        => "$h{bin}:$ENV{PATH}",
    };
    return \%h;
}

sub dirname_of { my $p = shift; $p =~ s{/[^/]+\z}{}; return $p }

# The tarball's four files on the host, from the checkout (or from the directory given as
# `from`, a scratch copy with the same layout).
sub tarball_host {
    my ( $t, %o ) = @_;
    my $h    = new_host($t);
    my $from = $o{from} // $ROOT;
    make_path( $h->{ldir} );
    for my $u (qw(lazysite@.service lazysited@.service lazysited@.timer)) {
        spit( "$h->{units}/$u", slurp("$from/installers/systemd/$u"), 0644 );
    }
    spit( "$h->{ldir}/lazysite-pool.pl",      slurp("$from/tools/lazysite-pool.pl"),      0755 );
    spit( "$h->{ldir}/pool-limits.defaults", slurp("$from/tools/pool-limits.defaults"), 0644 );    # beside the launcher, as the tarball's deploy leaves it (n974)
    return $h;
}

# Run the verb as the program would be, with the root check replaced (the real one is tested
# by a run as a user who is not root): the tool is loaded with `do`, so it dispatches nothing,
# and cmd_takeover is called.
sub run_takeover {
    my ( $h, %o ) = @_;
    my $driver = "$h->{t}/takeover-driver.pl";

    # `version`: the release the package carries on this run (an upgrade is a second run with a
    # newer one); without it the checkout's VERSION is read as the tool does.
    my $ver = defined $o{version} ? "*main::payload_version = sub { '$o{version}' };" : '';
    spit( $driver, <<"DRV" );
use strict; use warnings;
\$0 = '$ROOT/tools/lazysite-hestia-domain.pl';
{ local \@ARGV = (); my \$rv = do '$ROOT/tools/lazysite-hestia-domain.pl'; die \$\@ if \$\@; }
{ no warnings qw(redefine once); *main::require_root = sub { return }; $ver }
exit main::cmd_takeover();
DRV
    local %ENV = ( %ENV, %{ $h->{env} }, %{ $o{env} // {} } );
    return run_child( [ $^X, $driver ], label => 'takeover' );
}

# The package's postrm, as sh runs it: `sh debian/lazysite-hestia.postrm remove|purge`.
sub run_postrm {
    my ( $h, $action, %o ) = @_;
    local %ENV = ( %ENV, %{ $h->{env} }, %{ $o{env} // {} } );
    return run_child( [ 'sh', "$ROOT/debian/lazysite-hestia.postrm", $action ], label => "postrm $action" );
}

# Every file, link and directory under the given roots: path, kind, mode, and content hash or
# link target. A test compares two snapshots to say nothing changed.
sub snapshot {
    my (@roots) = @_;
    my @rows;
    for my $r (@roots) {
        next unless -e $r || -l $r;
        File::Find::find(
            {   no_chdir => 1,
                wanted   => sub {
                    my $p = $File::Find::name;
                    if ( -l $p ) { push @rows, join( ' ', $p, 'link', readlink $p ); return }
                    my $mode = sprintf '%04o', ( stat $p )[2] & 07777;
                    push @rows, -d $p ? join( ' ', $p, 'dir', $mode ) : join( ' ', $p, 'file', $mode, sha($p) );
                },
            },
            $r
        );
    }
    return [ sort @rows ];
}

# The systemctl calls, one per line (empty when it was never run).
sub log_of {
    my ($h) = @_;
    return -f $h->{log} ? slurp( $h->{log} ) : '';
}

1;
