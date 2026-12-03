#!/usr/bin/perl
#
# n961 / SM1540 step 4: THE LIST OF WHAT THE TARBALL SHIPPED IS MADE FROM THE TAGS, AND A FILE
# THAT IS NOT ON IT IS NOTICED.
#
# tools/gen-tarball-shipped.pl reads the four files the tarball flow copies to a host
# (installers/systemd/lazysite@.service, lazysited@.service, lazysited@.timer and
# tools/lazysite-pool.pl) at each release tag, and lists each distinct content once with the
# versions that held it. A copy the working tree holds that no tag has is listed as `unreleased`.
#
# This builds a scratch repository with three tags and a changed working tree and reads the list
# it makes; then the MUTATION CHECK: one byte of a unit is changed in a scratch copy of the files,
# and both things that must notice do - t/lint/674, which fails and names the file, and the
# takeover, which leaves that unit where it is and names it while it takes over the others.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir run_child);
use TakeoverHost qw(slurp spit sha tarball_host run_takeover log_of);

my $ROOT = repo_root();
my $T    = site_tempdir();

my @FILES = ( 'installers/systemd/lazysite@.service', 'installers/systemd/lazysited@.service', 'installers/systemd/lazysited@.timer', 'tools/lazysite-pool.pl' );

sub git {
    my ( $dir, @args ) = @_;
    local $ENV{GIT_CONFIG_GLOBAL} = '/dev/null';
    local $ENV{GIT_CONFIG_SYSTEM} = '/dev/null';
    local $ENV{GIT_AUTHOR_NAME}     = 't';
    local $ENV{GIT_AUTHOR_EMAIL}    = 't@example.invalid';
    local $ENV{GIT_COMMITTER_NAME}  = 't';
    local $ENV{GIT_COMMITTER_EMAIL} = 't@example.invalid';
    my $r = run_child( [ 'git', '-C', $dir, '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false', @args ], stderr => 'merge', label => "git @args" );
    die "git @args failed: $r->{out}" if $r->{status} != 0;
    return $r->{out};
}

subtest 'the generator lists each distinct copy once with the tags that held it' => sub {
    my $repo = "$T/scratch-repo";
    make_path( "$repo/installers/systemd", "$repo/tools" );
    git( $repo, 'init', '-q' );
    my %body = map { $_ => "first $_\n" } @FILES;
    spit( "$repo/$_", $body{$_} ) for @FILES;
    git( $repo, 'add', '.' );
    git( $repo, 'commit', '-q', '-m', 'one' );
    git( $repo, 'tag', 'v1.0.0' );
    spit( "$repo/tools/lazysite-pool.pl", "second launcher\n" );
    git( $repo, 'commit', '-q', '-a', '-m', 'two' );
    git( $repo, 'tag', 'v1.0.1' );
    git( $repo, 'tag', 'v1.0.2' );
    git( $repo, 'tag', 'not-a-version' );
    spit( "$repo/installers/systemd/lazysited\@.timer", "an unreleased timer\n" );

    my $r = run_child( [ $^X, "$ROOT/tools/gen-tarball-shipped.pl", '--root', $repo ], label => 'gen-tarball-shipped' );
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    my %got;
    for my $l ( split /\n/, $r->{out} ) {
        next if $l =~ /^#/;
        my ( $s, $n, $v ) = split ' ', $l;
        $got{"$n $s"} = $v;
    }
    my $d = sub { require Digest::SHA; Digest::SHA::sha256_hex( $_[0] ) };
    is( $got{ 'lazysite@.service ' . $d->("first installers/systemd/lazysite\@.service\n") }, '1.0.0,1.0.1,1.0.2', 'a file that did not change names every tag' );
    is( $got{ 'lazysite-pool.pl ' . $d->("first tools/lazysite-pool.pl\n") }, '1.0.0', 'the launcher before its change names the first tag' );
    is( $got{ 'lazysite-pool.pl ' . $d->("second launcher\n") }, '1.0.1,1.0.2', 'and after it the later two' );
    is( $got{ 'lazysited@.timer ' . $d->("an unreleased timer\n") }, 'unreleased', 'a copy no tag has is unreleased' );
    is( $got{ 'lazysited@.timer ' . $d->("first installers/systemd/lazysited\@.timer\n") }, '1.0.0,1.0.1,1.0.2', 'and the released timer is still listed' );
    is( scalar keys %got, 6, 'six distinct copies, no more' );
    like( $r->{err}, qr/^gen-tarball-shipped: 6 copies, 4 versions$/m, 'it says how many copies and versions it covers (the tags, and unreleased)' ) or diag $r->{err};
};

subtest 'the committed list covers the released versions of the tarball flow' => sub {
    my $list = slurp("$ROOT/installers/hestia/tarball-shipped.sha256");
    my @lines = grep { !/^\s*(?:#|$)/ } split /\n/, $list;
    cmp_ok( scalar @lines, '>=', 10, 'it holds the copies of every release' );
    my %vers;
    for my $l (@lines) { my ( $s, $n, $v ) = split ' ', $l; $vers{$_} = 1 for split /,/, $v }
    cmp_ok( scalar( grep { $_ ne 'unreleased' } keys %vers ), '>=', 100, 'and covers more than a hundred released versions' );
    ok( $vers{'0.17.11'}, 'including 0.17.11, which is the newest tarball a host runs' );
    ok( $vers{'0.13.2'},  'and 0.13.2, where the runtime units began' );
    ok( $vers{'0.17.4'},  'and 0.17.4, where the pool unit began' );
};

subtest 'MUTATION: one byte of a unit changes; the lint and the takeover both notice' => sub {
    my $copy = "$T/mutant";
    make_path( "$copy/installers/systemd", "$copy/installers/hestia", "$copy/tools", "$copy/debian" );
    for my $f ( @FILES, 'tools/pool-limits.defaults' ) { spit( "$copy/$f", slurp("$ROOT/$f") ) }    # the defaults beside the launcher (n974)
    spit( "$copy/installers/hestia/tarball-shipped.sha256", slurp("$ROOT/installers/hestia/tarball-shipped.sha256") );
    spit( "$copy/debian/lazysite-hestia.install",           slurp("$ROOT/debian/lazysite-hestia.install") );

    my $lint = sub {
        local $ENV{LAZYSITE_SHIPPED_LINT_ROOT} = $copy;
        return run_child( [ $^X, "$ROOT/t/lint/674-a-tarball-host-file-the-release-changes-is-in-the-shipped-list.t" ], stderr => 'merge', label => 'lint 674' );
    };
    my $r = $lint->();
    is( $r->{status}, 0, 'the scratch copy of the real files passes the lint' ) or diag $r->{out};

    my $unit = "$copy/installers/systemd/lazysited\@.service";
    my $was  = slurp($unit);
    my $mut  = $was;
    substr( $mut, 100, 1 ) = substr( $mut, 100, 1 ) eq 'x' ? 'y' : 'x';
    is( length($mut), length($was), 'one byte is changed, the length is not' );
    isnt( $mut, $was, 'and it differs' );
    spit( $unit, $mut );

    $r = $lint->();
    isnt( $r->{status}, 0, 'the lint now fails' );
    like( $r->{out}, qr/lazysited\@\.service \(sha256 [0-9a-f]{12}\) is in installers\/hestia\/tarball-shipped\.sha256/, 'and names the unit' );
    unlike( $r->{out}, qr/not ok.*lazysite\@\.service|not ok.*lazysited\@\.timer|not ok.*lazysite-pool/, 'and only that unit' );

    my $h = tarball_host( "$T/mutant-host", from => $copy );
    $r = run_takeover($h);
    is( $r->{status}, 0, 'the takeover exits 0' ) or diag $r->{err};
    is( slurp("$h->{units}/lazysited\@.service"), $mut, 'it leaves the changed unit where it is, unchanged' );
    like( $r->{out}, qr/^==> takeover: \Q$h->{units}\E\/lazysited\@\.service matches no copy a release shipped \(edited\): left in place$/m, 'and names it' );
    ok( !-e "$h->{units}/lazysite\@.service" && !-e "$h->{units}/lazysited\@.timer" && -l "$h->{ldir}/lazysite-pool.pl", 'while it takes over the three that are unchanged' );
    is( log_of($h), "daemon-reload\n", 'with one reload' );
};

done_testing();
