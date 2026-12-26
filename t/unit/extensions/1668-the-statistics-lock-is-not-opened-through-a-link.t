#!/usr/bin/perl
# SM1668 point 2: THE STATISTICS LOCK IS NOT OPENED THROUGH A LINK.
#
# extensions/stats.pl _lock_open creates cache/stats-export.lock with
# O_RDWR|O_CREAT. Run by hand as root, a link at that name had its target created.
# Now both opens (the write open and the read-only fallback) carry O_NOFOLLOW, so a
# link at the name makes the open fail; the caller does what it does when the lock
# cannot be had at all (SM1665): the call goes on without a lock, says so once on
# STDERR, and answers.
use strict;
use warnings;
use Test::More;
use JSON::PP   ();
use File::Path qw(make_path);
use POSIX      qw(strftime);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir);

my $ext  = repo_root() . '/extensions/stats.pl';
my $json = JSON::PP->new->canonical;
my $NOW  = time;

sub spit {
    my ( $p, $t ) = @_;
    open my $fh, '>', $p or die "$p: $!";
    binmode $fh;
    print {$fh} $t;
    close $fh;
    return;
}

sub slurp {
    open my $fh, '<:raw', $_[0] or return '';
    local $/;
    return scalar <$fh>;
}

sub site {
    my $d = site_tempdir();
    make_path("$d/lazysite/cache");
    make_path("$d/lazysite/logs");
    spit( "$d/lazysite/lazysite.conf", "site_url: https://demo.example.io\nfirst_party: true\n" );
    spit( "$d/lazysite/stats.conf", "ingest_seconds: 4\n" );
    my $start = int( $NOW / 86400 ) * 86400 + 3600;
    my $f = "$d/lazysite/logs/access-" . strftime( '%Y%m%d', gmtime $start ) . '.jsonl';
    open my $fh, '>', $f or die "$f: $!";
    for my $i ( 0 .. 9 ) {
        print {$fh} $json->encode(
            { t => $start + $i * 11, p => '/page-' . ( $i % 3 ), s => 200, ch => 'page', h => 'demo.example.io',
                ua => 'Mozilla/5.0 Chrome/131.0', v => 'v' . ( $i % 4 ), b => 500 + $i } ), "\n";
    }
    close $fh;
    return $d;
}

# run the extension; returns ( exit code, stdout text, stderr text )
sub ask {
    my ($d) = @_;
    my $out = "$d/ask.out";
    my $err = "$d/ask.err";
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        open STDOUT, '>', $out or exit 9;
        open STDERR, '>', $err or exit 9;
        exec $^X, $ext, '--export', '--window', 30, '--docroot', $d;
        exit 9;
    }
    waitpid $pid, 0;
    return ( $? >> 8, slurp($out), slurp($err) );
}

subtest 'a link at the lock name to a path that does not exist: the target is not created' => sub {
    my $d      = site();
    my $lock   = "$d/lazysite/cache/stats-export.lock";
    my $target = "$d/lazysite/cache/lock-target-not-there";
    symlink( $target, $lock ) or die "symlink: $!";
    my ( $rc, $out, $err ) = ask($d);
    ok( !-e $target && !-l $target, 'the target of the link is not created' );
    ok( -l $lock,                   'the link is left as it was' );
    is( $rc, 0, 'the call still answers' );
    my $o = eval { JSON::PP::decode_json($out) };
    ok( ref $o && $o->{ok}, 'with a whole answer' ) or diag $out;
    like( $err, qr/stats: no lock on .*stats-export\.lock .*runs without one/, 'and says once on STDERR that it ran without a lock' );
};

subtest 'a link at the lock name to a file that exists: the file is not written or locked through' => sub {
    my $d      = site();
    my $lock   = "$d/lazysite/cache/stats-export.lock";
    my $target = "$d/lazysite/cache/other-file";
    spit( $target, "keep me\n" );
    chmod 0444, $target or die "chmod: $!";
    symlink( $target, $lock ) or die "symlink: $!";
    my ( $rc, undef, $err ) = ask($d);
    is( slurp($target), "keep me\n", 'the file is unchanged' );
    is( $rc,            0,           'the call still answers' );
    like( $err, qr/stats: no lock on/, 'and says it ran without a lock' );
};

subtest 'with no link at the name the lock is made as before' => sub {
    my $d    = site();
    my $lock = "$d/lazysite/cache/stats-export.lock";
    my ( $rc, undef, $err ) = ask($d);
    is( $rc, 0, 'the call answers' );
    ok( -f $lock && !-l $lock, 'the lock file is a plain file' );
    unlike( $err, qr/no lock on/, 'and nothing is said about a missing lock' );
};

done_testing;
