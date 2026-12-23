#!/usr/bin/perl
# SM1636: AN ACCOUNT'S SCOPES COME IN ONE ORDER. An account that reaches several
# domains got its scope list in the order of a hash's keys, which Perl changes from
# one process to the next. The set was always right; the order was not the same
# twice, so the same account's settings read from two processes (settings-get, and
# a row of the Users page) could not be compared as they stand, and a caller that
# shows the list showed it shuffled.
#
# The list is asked in separate processes, each with its own hash seed, and every
# process must give the same list. Then the same in this process, for the pinned
# (locked) path as well as the granted one.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(run_child);
use Lazysite::Auth::DomainAccess qw(read_domains effective_scopes);

my $DIR = tempdir( CLEANUP => 1 );
my @HOSTS = map { "h$_.test" } 1 .. 8;
{
    open my $fh, '>', "$DIR/lazysite.conf" or die $!;
    print {$fh} 'alias_hosts: ', join( ', ', @HOSTS ), "\n";
    for my $h (@HOSTS) {
        ( my $n = $h ) =~ s/\.test\z//;
        print {$fh} "alias.$h.content_root: sites/$n\n";
        print {$fh} "alias.$h.allowed_groups: editors\n";
        print {$fh} "alias.$h.locked_groups: pinned\n";
    }
    close $fh;
}

my $PROBE = "$DIR/probe.pl";
{
    open my $fh, '>', $PROBE or die $!;
    print {$fh} <<'PROBE';
use strict;
use warnings;
use Lazysite::Auth::DomainAccess qw(read_domains effective_scopes);
my ( $conf, @groups ) = @ARGV;
my $d = read_domains($conf);
print join( ',', effective_scopes( $d, 'u', \@groups ) ), "\n";
PROBE
    close $fh;
}

sub asked {
    my ( $seed, @groups ) = @_;
    local $ENV{PERL_HASH_SEED} = $seed;
    local $ENV{PERL_PERTURB_KEYS} = 'RANDOM';
    my $r = run_child( [ $^X, "-I$FindBin::Bin/../../../lib", $PROBE, "$DIR/lazysite.conf", @groups ] );
    is( $r->{status}, 0, "seed $seed: the probe ran" ) or diag $r->{err};
    chomp( my $out = $r->{out} // '' );
    return $out;
}

my $WANT = join ',', sort map { ( my $n = $_ ) =~ s/\.test\z//; "sites/$n" } @HOSTS;

subtest 'granted several domains: one order in every process' => sub {
    my %got;
    $got{ asked( $_, 'editors' ) }++ for 1 .. 12;
    is( scalar keys %got, 1, 'twelve processes with twelve hash seeds give one list' )
        or diag explain \%got;
    is( ( keys %got )[0], $WANT, 'and it is the sorted one' );
};

subtest 'pinned to several domains: one order in every process' => sub {
    my %got;
    $got{ asked( $_, 'editors', 'pinned' ) }++ for 1 .. 12;
    is( scalar keys %got, 1, 'twelve processes with twelve hash seeds give one list' )
        or diag explain \%got;
    is( ( keys %got )[0], $WANT, 'and it is the sorted one' );
};

subtest 'in this process too' => sub {
    my $d = read_domains("$DIR/lazysite.conf");
    is( join( ',', effective_scopes( $d, 'u', ['editors'] ) ),             $WANT, 'granted' );
    is( join( ',', effective_scopes( $d, 'u', [ 'editors', 'pinned' ] ) ), $WANT, 'pinned' );
};

# The processor carries its own copy of the resolver (ADR 0001: the render path loads
# no Lazysite:: module). t/unit/processor/175 asks the copy what the module is asked,
# with the lists sorted; here only that the copy orders its hosts as the module does.
subtest 'the processor\'s copy orders its hosts the same way' => sub {
    open my $fh, '<', "$FindBin::Bin/../../../lazysite-processor/acl.pm" or die $!;
    my $src = do { local $/; <$fh> };
    close $fh;
    my ($body) = $src =~ /^(sub _domain_eff\b.*?^\})/ms;
    ok( defined $body, 'the copy has _domain_eff' ) or return;
    like( $body, qr/sort keys %locked/,  'the pinned hosts are sorted' );
    like( $body, qr/sort keys %allowed/, 'the granted hosts are sorted' );
    unlike( $body, qr/(?<!sort )keys %(?:locked|allowed)\b/, 'and neither is read unsorted' );
};

done_testing;
