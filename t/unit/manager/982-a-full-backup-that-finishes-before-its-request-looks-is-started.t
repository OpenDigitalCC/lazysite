#!/usr/bin/perl
# SM1517: a full backup whose worker has FINISHED before the request that started
# it looks is a started backup, not a refusal.
#
# action_backup_start (SM1446) detaches the worker, then checks that the pid
# marker the worker keeps exists before it answers. The marker is removed when
# the backup ends, and a small site is archived in a few milliseconds, so on a
# busy host the request, descheduled between the detach and the check, found the
# marker gone: it answered "could not start the backup process" and UNLINKED the
# finished archive. Seen once in the 0.17.6 gate, as t/integration/114 tests 4
# (no name came back) and 75 (the instance backups listed nothing).
#
# The timing is made punctual here rather than raced: the stand-in for
# Lazysite::Util::detach runs the whole worker to its end before it returns, which
# is the busy host's order of events, every time.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use POSIX      ();
use FindBin;
use lib "$FindBin::Bin/../../../lib", "$FindBin::Bin/../../lib";
use TestHelper qw(site_tempdir);
use Lazysite::Util             ();
use Lazysite::Manager::Backups ();

my ($tar) = grep { -x } map { "$_/tar" } split /:/, $ENV{PATH};
plan skip_all => 'no tar on PATH' unless $tar;

my $d = site_tempdir();
make_path( "$d/lazysite/backups", "$d/lazysite/logs" );
open my $fh, '>', "$d/index.md" or die $!;
print {$fh} "# home\n";
close $fh;

local $Lazysite::Manager::Backups::DOCROOT      = $d;
local $Lazysite::Manager::Backups::LAZYSITE_DIR = "$d/lazysite";

{
    no warnings 'redefine';
    local *Lazysite::Util::detach = sub {
        my ($on_spawn) = @_;
        my $pid = fork();
        return 0 unless defined $pid;
        return undef unless $pid;    # the worker: runs the backup, then exits
        $on_spawn->($pid) if ref $on_spawn eq 'CODE';
        waitpid( $pid, 0 );          # and is over before the request looks
        return 1;
    };
    my $r = Lazysite::Manager::Backups::action_backup_start('full');
    ok( $r->{ok}, 'a full backup that finished before the request looked is started' )
        or diag explain $r;
    like( $r->{name} // '', qr/\Alazysite-full-\d{8}T\d{6}Z\.tar\.gz\z/, '...and the name comes back' );
    ok( -s "$d/lazysite/backups/" . ( $r->{name} // 'none' ), '...and its archive is still there, whole' );
    my $l = Lazysite::Manager::Backups::action_backup_list();
    is_deeply( [ map { $_->{name} } @{ $l->{backups} || [] } ], [ $r->{name} ], '...and listed as a backup' )
        or diag explain $l;
}

done_testing();
