#!/usr/bin/perl
# SM1564: snapshots taken in one second share an mtime, and retention chose
# among them by directory order - on a fast host it could expire the snapshot
# just taken (t/unit/manager/64, in the build image). The sub-second mtime breaks
# the tie, then the name: its stamp and its sequence (-2, -3 ...).
# Most subtests give every snapshot the same whole-second mtime, so only the
# name can order them; one gives the reused name a later sub-second time.
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
use Time::HiRes ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(site_tempdir);
use lib "$FindBin::Bin/../../../lib";
use Lazysite::Manager::Backups qw(_apply_retention);

my $d = site_tempdir();
my $b = "$d/lazysite/backups";
make_path($b);
open my $c, '>', "$d/lazysite/lazysite.conf" or die $!;
print {$c} "site_name: t\nbackup_retention: 3\n";
close $c;
$Lazysite::Manager::Backups::DOCROOT      = $d;
$Lazysite::Manager::Backups::LAZYSITE_DIR = "$d/lazysite";

sub left {
    my ($kind) = @_;
    opendir my $dh, $b or die $!;
    my @e = sort grep { /\A(?:lazysite-)?\Q$kind\E-.*\.tar\.gz\z/ } readdir $dh;
    closedir $dh;
    return \@e;
}

sub make {
    my ( $at, @names ) = @_;
    for my $n (@names) {
        open my $fh, '>', "$b/$n" or die $!;
        print {$fh} "x";
        close $fh;
        utime $at, $at, "$b/$n" or die $!;
    }
    return;
}

subtest 'ten snapshots of one second: the three with the highest sequence stay' => sub {
    my $s = '20261209T120000Z';
    make( 1_765_281_600, map { "lazysite-manual-$s" . ( $_ > 1 ? "-$_" : '' ) . '.tar.gz' } 1 .. 10 );
    _apply_retention('manual');
    is_deeply( left('manual'), [ map { "lazysite-manual-$s-$_.tar.gz" } 10, 8, 9 ], 'the -8, -9 and -10 of that second, -10 among them' );
};

subtest 'one mtime across two stamps: the later stamp wins, then its sequence' => sub {
    make( 1_765_281_700,
        'lazysite-prerestore-20261209T120100Z.tar.gz',
        'lazysite-prerestore-20261209T120100Z-2.tar.gz',
        'lazysite-prerestore-20261209T120059Z.tar.gz',
        'lazysite-prerestore-20261209T120059Z-3.tar.gz',
        'lazysite-prerestore-20261209T120059Z-2.tar.gz' );
    _apply_retention('prerestore');
    is_deeply(
        left('prerestore'),
        [ 'lazysite-prerestore-20261209T120059Z-3.tar.gz', 'lazysite-prerestore-20261209T120100Z-2.tar.gz', 'lazysite-prerestore-20261209T120100Z.tar.gz' ],
        'both of 12:01:00, and the last of 12:00:59'
    );
};

# What t/unit/manager/64 met once the name alone broke ties: retention expired the
# second's unsuffixed snapshot, _claim_name gave that free name to the next one,
# and by name the newest was the oldest. The sub-second mtime puts it right.
subtest 'a name retention freed and the next snapshot reused: the sub-second time keeps it' => sub {
    my $s = '20261209T120300Z';
    make( 1_765_281_900, map { "lazysite-reuse-$s-$_.tar.gz" } 2 .. 4 );
    make( 1_765_281_900, "lazysite-reuse-$s.tar.gz" );
    Time::HiRes::utime( 1_765_281_900.5, 1_765_281_900.5, "$b/lazysite-reuse-$s.tar.gz" ) or die $!;
    my $m = ( Time::HiRes::stat("$b/lazysite-reuse-$s.tar.gz") )[9];
    plan skip_all => 'this filesystem keeps whole-second times, so the half second cannot be set here' if $m == int $m;
    _apply_retention('reuse');
    is_deeply( left('reuse'), [ "lazysite-reuse-$s-3.tar.gz", "lazysite-reuse-$s-4.tar.gz", "lazysite-reuse-$s.tar.gz" ],
        'the reused name, written last, stays; -2 goes' );
};

subtest 'an older mtime still goes first, whatever its name says' => sub {
    make( 1_765_281_800, map { "lazysite-auto-20261209T120200Z-$_.tar.gz" } 2 .. 4 );
    make( 1_765_281_000, 'lazysite-auto-20261209T999999Z.tar.gz' ); # named late, written early
    _apply_retention('auto');
    is_deeply( left('auto'), [ map { "lazysite-auto-20261209T120200Z-$_.tar.gz" } 2 .. 4 ], 'the mtime decides first' );
};

done_testing();
