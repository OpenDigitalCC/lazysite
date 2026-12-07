#!/usr/bin/perl
# n977: nothing the installer creates takes its mode from the umask.
#
# t/tools/35 proves a fresh install produces the declared directory modes, but
# only under whatever umask the test host happens to run with. The suite passed on
# ai-dev (umask 002) and failed on a build machine (umask 022), and for the
# directories nothing could say whether the installer or the fixture was at fault,
# because no test ever ran the installer under a umask that differs from the
# declared modes. This one runs it under both a restrictive umask (0077) and the
# common one (0022), and reads back every directory and runtime path it made.
#
# This is a test where the umask IS the thing under test, so it sets one - the
# only kind of test that may (n977 rule 4). The umask is set in the child's
# shell wrapper, so the test process's own umask is never changed.
use strict;
use warnings;
use Test::More;
use JSON::PP   ();
use File::Path qw(make_path);
use File::Basename qw(dirname);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_manifest_guard serviceable_docroot site_tempdir);

my $FIXTURE_GROUP = getgrgid( $) + 0 ) // ( $) + 0 );

my $ROOT    = "$FindBin::Bin/../..";
my $INSTALL = "$ROOT/install.pl";
my $CLASS   = "$ROOT/dist/config/classification.json";

TestHelper::cannot_run( 'a file the repository ships is missing: ' . $INSTALL ) unless -f $INSTALL;

my $MF_GUARD = repo_manifest_guard();

my $cfg = do {
    open my $fh, '<:raw', $CLASS or die "cannot read $CLASS: $!";
    local $/;
    JSON::PP::decode_json(<$fh>);
};

sub want_modes {
    my ( $list, $docroot ) = @_;
    my %want;
    for my $d (@$list) {
        my $p = $d->{path};
        $p =~ s{\A\Q{LAZYSITE}\E}{{DOCROOT}/lazysite};
        next unless $p =~ s{\A\Q{DOCROOT}\E/}{};
        next if $p eq '..' || $p =~ m{\A\.\./};
        $want{"$docroot/$p"} = oct( $d->{mode} );
    }
    return %want;
}

for my $umask ( '0077', '0022' ) {
    subtest "install under umask $umask" => sub {
        my $docroot = site_tempdir();
        my $cgibin  = dirname($docroot) . '/cgi-bin';
        serviceable_docroot($docroot);
        make_path($cgibin);

        my $out = `umask $umask; $^X \Q$INSTALL\E --mode provision --docroot \Q$docroot\E --cgibin \Q$cgibin\E --serving-group \Q$FIXTURE_GROUP\E 2>&1`;
        is( $? >> 8, 0, "install exited 0 under umask $umask" ) or diag $out;

        my %dirs  = want_modes( $cfg->{install_dirs}   || [], $docroot );
        my %paths = want_modes( $cfg->{runtime_paths}  || [], $docroot );
        cmp_ok( scalar keys %dirs, '>=', 15, 'a meaningful number of declared directories' );

        my ( @wrong, $seen );
        for my $path ( sort keys %dirs ) {
            next unless -d $path;
            $seen++;
            my $got = ( stat $path )[2] & 07777;
            push @wrong, sprintf( '%s: want %04o, got %04o', $path, $dirs{$path}, $got )
                if $got != $dirs{$path};
        }
        cmp_ok( $seen, '>=', 15, 'and they were made' );
        is_deeply( \@wrong, [], "every directory carries its declared mode under umask $umask" )
            or diag( join "\n  ", '', @wrong );

        my @wrong_rt;
        for my $path ( sort keys %paths ) {
            next unless -e $path;
            my $got = ( stat $path )[2] & 07777;
            push @wrong_rt, sprintf( '%s: want %04o, got %04o', $path, $paths{$path}, $got )
                if $got != $paths{$path};
        }
        is_deeply( \@wrong_rt, [], "every declared runtime path carries its declared mode under umask $umask" )
            or diag( join "\n  ", '', @wrong_rt );
    };
}

done_testing();
