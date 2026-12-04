#!/usr/bin/perl
# n979 (SM1114): a SIGTERM that lands in the gap before a blocking read still
# ends the PUT and removes its temp.
#
# Release gate 2026-12-04 (0.17.12, -j 4, loaded host): t/unit/dav/33 sent TERM
# mid-body and the child was still running 300 s later. Perl defers signals to
# the next op boundary; a TERM that arrives after the last boundary and before
# the read() that then blocks on a pipe the front keeps open is noted by the C
# handler and never acted on - the front sends it once. A few instructions
# wide, so rare and load-dependent. t/lib/DavTermInGap.pm puts the signal in
# that gap every time; the PUT must still end, 143, with nothing left.
use strict;
use warnings;
use Test::More;
use IPC::Open3;
use POSIX ();
use Time::HiRes ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(setup_dav_site repo_root site_tempdir);

my $root = repo_root();
local $SIG{PIPE} = 'IGNORE';

sub tmps {
    my ($dir) = @_;
    opendir my $dh, $dir or return ();
    my @t = grep { /\.tmp\.\d+\z/ } readdir $dh;
    closedir $dh;
    return @t;
}

my $s = setup_dav_site();
my $d = "$s->{docroot}/content";
{
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}               = $s->{docroot};
    $ENV{REQUEST_METHOD}              = 'PUT';
    $ENV{PATH_INFO}                   = '/content/gap.bin';
    $ENV{SCRIPT_NAME}                 = '/dav';
    $ENV{REMOTE_ADDR}                 = '127.0.0.1';
    $ENV{LAZYSITE_DAV_FAIL_DELAY}     = 0;
    $ENV{HTTP_AUTHORIZATION}          = $s->{auth};
    $ENV{CONTENT_LENGTH}              = 1_000_000;
    $ENV{LAZYSITE_TEST_TERM_IN_GAP}   = 1;
    $ENV{PERL5OPT}                    = "-I$root/lib -I$root/t/lib -MDavTermInGap";

    my $logs = site_tempdir();
    open my $cout, '>', "$logs/stdout" or die $!;
    open my $cerr, '>', "$logs/stderr" or die $!;
    # This test drives the child itself: the TERM is sent by the hook, and the
    # front's pipe stays open with no body on it - nothing is written to the
    # child and its stdin is never closed. Its output goes to files no pipe can
    # fill, and the wait is bounded (20 s, then KILL, by pid).
    my $pid = open3( my $in, '>&' . fileno($cout), '>&' . fileno($cerr), $^X, "$root/lazysite-dav.pl" );

    my ( $done, $status ) = ( 0, undef );
    my $deadline = Time::HiRes::time() + 20;
    while ( Time::HiRes::time() < $deadline ) {
        my $w = waitpid $pid, POSIX::WNOHANG();
        if ( $w == $pid ) { ( $done, $status ) = ( 1, $? ); last }
        Time::HiRes::sleep(0.05);
    }
    unless ($done) {
        kill 'KILL', $pid;
        waitpid $pid, 0;
    }
    ok( $done, 'the PUT ended within 20 s of a TERM that landed before its blocking read' );
    is( $done ? ( $status >> 8 ) : -1, 143, 'it exited by its own TERM guard (143), not killed by the signal' )
        or diag( 'status ' . ( $status // 'none' ) );
    is_deeply( [ tmps($d) ], [], 'the temp file is gone' );
    ok( !-e "$d/gap.bin", 'and nothing was stored' );
}

done_testing;
