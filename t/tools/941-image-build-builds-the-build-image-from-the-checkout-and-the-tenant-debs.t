#!/usr/bin/perl
# SM1560: image-build (tools/build-host/bin) builds tools/build-host/Dockerfile of a bundle's ref with the build
# context tools/build-host/ plus the tenant's debs, tags it lazysite-build:SHA12 and :current (no registry, no
# push), and prints `image: lazysite-build:SHA12 IMAGEID` and the image's `tool NAME VERSION` lines. It refuses,
# naming them, when pandoc-wrapper or libodoo-oom-perl is missing from transfer/in/debs/.
# Stub docker and stub bundle (t/lib/BuildHostRig.pm); NO REAL DOCKER IS CALLED.
# Sabotage: delete the debs check in image-build and the refusal subtest fails.
use strict;
use warnings;
use Test::More;
use Fcntl qw(:flock);
use FindBin;
use lib "$FindBin::Bin/../lib";
use BuildHostRig qw(rig run_script calls slurp spit);
use TestHelper   qw(run_child);

delete @ENV{ grep { /^(?:LAZYSITE_BUILD_|STUB_)/ } keys %ENV };
my %FILES = (
    'tools/build-host/Dockerfile'             => "ARG BASE=debian:13\nFROM \${BASE}\n",
    'tools/build-host/lazysite-tool-versions' => "#!/bin/sh\n",
);
my $VERSIONS = join '', map { "tool $_ 1.0\n" } qw(perl prove nginx apache2 perltidy perlcritic pandoc-wrapper chromium shellcheck strace);

sub image_rig {
    my $r = rig(%FILES);
    spit( "$r->{in}/debs/pandoc-wrapper_1.2.9_all.deb",  "x" );
    spit( "$r->{in}/debs/libodoo-oom-perl_0.61_all.deb", "x" );
    spit( "$r->{stub}/digest",                           "sha256:0123abcd\n" );
    spit( "$r->{stub}/out.versions",                     $VERSIONS );
    return $r;
}

subtest 'the argument checks keep their words and exit 2' => sub {
    my $r = image_rig();
    for my $c (
        [ [ 'bad name!', 'main' ], qr/^image-build: bad archive name 'bad name!'$/ ],
        [ [ 'x.tar.gz',  '../x' ], qr/^image-build: bad ref '\.\.\/x'$/ ],
        [ [ 'no.tar.gz', 'main' ], qr/^image-build: no such archive: / ],
        )
    {
        my ( $rc, undef, $err ) = run_script( $r, 'image-build', @{ $c->[0] } );
        is( $rc, 2, "exit 2 for @{$c->[0]}" );
        like( $err, $c->[1], 'and its message' );
    }
    is( scalar @{ calls($r) }, 0, 'docker was not called' );
};

subtest 'a missing deb refuses, naming it, and builds nothing' => sub {
    for my $gone (qw(pandoc-wrapper libodoo-oom-perl)) {
        my $r = image_rig();
        unlink glob("$r->{in}/debs/${gone}_*.deb");
        my ( $rc, undef, $err ) = run_script( $r, 'image-build', 'x.tar.gz', 'claude/x' );
        is( $rc, 2, "exit 2 without $gone" );
        like( $err, qr/^image-build: \Q$gone\E \(\d[\d.]*\) is missing: no \Q$gone\E_\*\.deb in \Q$r->{in}\E\/debs$/m, 'it names the package and the directory' );
        is( scalar @{ calls($r) }, 0, 'docker was not called' );
    }
    my $r = image_rig();
    unlink glob("$r->{in}/debs/*.deb");
    my ( $rc, undef, $err ) = run_script( $r, 'image-build', 'x.tar.gz', 'claude/x' );
    like( $err, qr/pandoc-wrapper .*\n.*libodoo-oom-perl /, 'both named when both are missing' );
};

subtest 'the debs can come as transfer/in/debs.tar.gz, as dispatcher-push delivers them' => sub {
    my $r = image_rig(); # its debs/ holds pandoc-wrapper 1.2.9, as an earlier archive left it
    my $pack = "$r->{in}/pack";
    spit( "$pack/pandoc-wrapper_1.2.10_all.deb", "x" );
    spit( "$pack/libodoo-oom-perl_0.61_all.deb", "x" );
    my $o = run_child( [ 'tar', '-czf', "$r->{in}/debs.tar.gz", '-C', $pack, 'pandoc-wrapper_1.2.10_all.deb', 'libodoo-oom-perl_0.61_all.deb' ], stderr => 'merge' )->{out};
    is( $?, 0, 'the archive is made' ) or diag($o);
    my ( $rc, $out, $err ) = run_script( $r, 'image-build', 'x.tar.gz', 'claude/x' );
    is( $rc, 0, 'exit 0: the debs were unpacked and found' ) or diag( $out, $err );
    ok( -f "$r->{in}/debs/libodoo-oom-perl_0.61_all.deb", 'into transfer/in/debs' );
    ok( -f "$r->{in}/debs/pandoc-wrapper_1.2.10_all.deb", 'the new pandoc-wrapper' );
    ok( !-e "$r->{in}/debs/pandoc-wrapper_1.2.9_all.deb", 'and not the one an earlier archive left, which apt would have installed instead' );
};

subtest 'the build: context, tags, no push, the output lines' => sub {
    my $r = image_rig();
    my ( $rc, $out, $err ) = run_script( $r, 'image-build', 'x.tar.gz', 'claude/x' );
    is( $rc, 0, 'exit 0' ) or diag( $out, $err );
    my @l = split /\n/, $out;
    like( $l[0], qr/^run: \d{8}T\d{6}Z-\Q$r->{sha12}\E \(claude\/x at \Q$r->{sha12}\E\)$/, 'run: ID (REF at SHA)' );
    is( $l[1], "image: lazysite-build:$r->{sha12} sha256:0123abcd", 'image: NAME:SHA IMAGEID' );
    is( join( "\n", @l[ 2 .. 11 ] ), join( "\n", split /\n/, $VERSIONS ), 'the tool NAME VERSION lines' );
    like( $l[12], qr/^build took \d+ s; log \S+\/image\/runs\/\S+\/build\.log$/, 'the build line' );
    my @b = grep { $_->[1] eq 'build' } @{ calls($r) };
    is( scalar @b, 1, 'one docker build' );
    my $line = join ' ', @{ $b[0] };
    like( $line, qr/ -t lazysite-build:\Q$r->{sha12}\E -t lazysite-build:current \S+\/ctx$/, 'tagged by sha and current' );
    like( $line, qr/ -f (\S+\/ctx)\/Dockerfile /, 'the Dockerfile of the checkout' );
    my ($ctx) = $line =~ / -f (\S+)\/Dockerfile /;
    ok( -f "$ctx/lazysite-tool-versions", 'the context holds the tool-versions script' ) or diag($ctx);
    ok( -f "$ctx/debs/pandoc-wrapper_1.2.9_all.deb" && -f "$ctx/debs/libodoo-oom-perl_0.61_all.deb", 'and the two debs' );
    is( scalar( grep { $_->[1] eq 'push' } @{ calls($r) } ), 0, 'nothing is pushed' );
    unlike( join( "\n", map { join ' ', @$_ } @{ calls($r) } ), qr/registry/, 'no registry anywhere' );
    my ($v) = grep { join( ' ', @$_ ) =~ /lazysite-tool-versions/ } @{ calls($r) };
    like( join( ' ', @$v ), qr/^docker run --rm --user build lazysite-build:\Q$r->{sha12}\E lazysite-tool-versions$/, 'the versions are read from the new image' );
};

subtest 'a failed build says why and exits 5; a second build is refused; LAZYSITE_BUILD_BASE sets the base' => sub {
    my $r = image_rig();
    spit( "$r->{stub}/out.build", "step 3 failed\n" );
    spit( "$r->{stub}/rc.build",  "1\n" );
    my ( $rc, $out, $err ) = run_script( $r, 'image-build', 'x.tar.gz', 'claude/x' );
    is( $rc, 5, 'exit 5' );
    like( $err, qr/^image-build: docker build failed$/m, 'its message' );
    like( $out, qr/^==== the log's last 40 lines ====\nstep 3 failed\n==== end ====$/m, 'and the log tail' );

    my $b = image_rig();
    local $ENV{LAZYSITE_BUILD_BASE} = 'debian:12';
    run_script( $b, 'image-build', 'x.tar.gz', 'claude/x' );
    my ($c) = grep { $_->[1] eq 'build' } @{ calls($b) };
    like( join( ' ', @$c ), qr/ --build-arg BASE=debian:12 /, 'the base' );

    my $h = image_rig();
    spit( "$h->{home}/work/image/image.lock", '' );
    open my $lock, '<', "$h->{home}/work/image/image.lock" or die $!;
    flock( $lock, LOCK_EX ) or die $!;
    my ( $lrc, undef, $lerr ) = run_script( $h, 'image-build', 'x.tar.gz', 'claude/x' );
    is( $lrc, 4, 'exit 4' );
    like( $lerr, qr/^image-build: another image build is running here; wait for it$/, 'its message' );
};

done_testing();
