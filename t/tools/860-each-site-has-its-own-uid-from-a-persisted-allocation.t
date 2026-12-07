#!/usr/bin/perl
# SM1361 R1 (n959; ruling 362): EACH SITE IN THE SHARED CONTAINER HAS ITS OWN NUMERIC UID,
# from a persisted allocation.
#
# installers/docker/lazysite-spawn's `uid NAME` verb. The allocation is /srv/sites/uids.conf,
# one `NAME UID` line a site:
#
#   - the range is 20000-59999; the gid is the uid; there is no passwd entry;
#   - the same name always has the same uid, and a uid is never given to a second name (a
#     removed site's line stays, so its uid stays retired);
#   - allocations made at the same moment (the lock) never collide and never lose a line;
#   - a malformed line is refused with its line number, never guessed at, and nothing is
#     allocated while one stands;
#   - a name that is not a site name is refused; so is a full range.
use strict;
use warnings;
use Test::More;
use POSIX ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper    qw(repo_root site_tempdir);
use PreRenameSite qw(slurp spit);

my $root  = repo_root();
my $spawn = "$root/installers/docker/lazysite-spawn";
my $t     = site_tempdir() =~ s{/site/public_html\z}{}r;

ok( -f $spawn, 'installers/docker/lazysite-spawn exists' ) or TestHelper::cannot_run('no spawner');

my $n = 0;

sub fresh {
    my $d = "$t/sites" . ++$n;
    mkdir $d or die "$d: $!";
    return $d;
}

sub spawn {
    my ( $sites, @args ) = @_;
    local $ENV{LAZYSITE_SITES} = $sites;
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    my $cmd = join ' ', map { quotemeta } $^X, $spawn, @args;
    my $out = `$cmd 2>&1`;
    return ( $? >> 8, $out );
}

subtest 'the first site gets the bottom of the range, the next the one after' => sub {
    my $s = fresh();
    my ( $rc, $out ) = spawn( $s, 'uid', 'alpha' );
    is( $rc,  0,         'allocated' ) or diag $out;
    is( $out, "20000\n", 'the first uid is 20000, printed alone' );
    ( $rc, $out ) = spawn( $s, 'uid', 'beta' );
    is( $out,                  "20001\n", 'the next site, the next uid' );
    is( slurp("$s/uids.conf"), "alpha 20000\nbeta 20001\n", 'both are recorded, a line each' );
    my @st = stat "$s/uids.conf";
    is( sprintf( '%04o', $st[2] & 07777 ), '0640', 'the file is not readable by the world' );
};

subtest 'a site keeps its uid' => sub {
    my $s = fresh();
    spawn( $s, 'uid', 'alpha' );
    spawn( $s, 'uid', 'beta' );
    my ( $rc, $out ) = spawn( $s, 'uid', 'alpha' );
    is( $out,                  "20000\n", 'asked again, alpha has the uid it had' );
    is( slurp("$s/uids.conf"), "alpha 20000\nbeta 20001\n", 'and nothing is added' );
};

subtest 'a uid is never reused, even for a site that was removed' => sub {
    my $s = fresh();
    # beta was removed from sites.conf long ago: its line stays in uids.conf.
    spit( "$s/sites.conf", "alpha a.example.test\n" );
    spit( "$s/uids.conf",  "# NAME UID\nalpha 20000\nbeta 20001\n" );
    my ( $rc, $out ) = spawn( $s, 'uid', 'gamma' );
    is( $out, "20002\n", 'a new site gets a uid above every one recorded' );
    ( $rc, $out ) = spawn( $s, 'uid', 'beta' );
    is( $out, "20001\n", 'and a removed site that returns has its own uid back' );
    like( slurp("$s/uids.conf"), qr/\A# NAME UID\n/, 'the comment the operator wrote is kept' );
};

subtest 'allocations at the same moment never collide' => sub {
    my $s = fresh();
    my @pids;
    for my $i ( 1 .. 12 ) {
        my $pid = fork() // die;
        if ( !$pid ) {
            $ENV{LAZYSITE_SITES} = $s;
            delete $ENV{PERL5LIB};
            open STDOUT, '>', "$s/out-$i" or POSIX::_exit(2);
            exec( $^X, $spawn, 'uid', "site$i" ) or POSIX::_exit(127);
        }
        push @pids, $pid;
    }
    my $bad = 0;
    for my $pid (@pids) { waitpid $pid, 0; $bad++ if $? }
    is( $bad, 0, 'twelve at once, every one succeeded' );
    my @got  = map { my $v = slurp("$s/out-$_"); chomp $v; $v } 1 .. 12;
    my %seen = map { $_ => 1 } @got;
    is( scalar keys %seen, 12, 'twelve different uids' );
    my @lines = split /\n/, slurp("$s/uids.conf");
    is( scalar @lines, 12, 'twelve lines, none lost' );
    is_deeply( [ sort { $a <=> $b } @got ], [ 20000 .. 20011 ], 'the first twelve of the range, no gap' );
};

subtest 'a malformed line is refused, and nothing is allocated' => sub {
    my %bad = (
        'a name with no uid'             => "alpha\n",
        'a uid that is not a number'     => "alpha twenty\n",
        'a uid below the range'          => "alpha 19999\n",
        'a uid above the range'          => "alpha 60000\n",
        'a uid with a sign'              => "alpha +20000\n",
        'a third field'                  => "alpha 20000 extra\n",
        'a name that is not a site name' => "Alpha 20000\n",
        'a name twice'                   => "alpha 20000\nalpha 20001\n",
        'a uid twice'                    => "alpha 20000\nbeta 20000\n",
    );
    for my $what ( sort keys %bad ) {
        my $s = fresh();
        spit( "$s/uids.conf", "good 20005\n$bad{$what}" );
        my $before = slurp("$s/uids.conf");
        my ( $rc, $out ) = spawn( $s, 'uid', 'newsite' );
        isnt( $rc, 0, "$what: refused" );
        like( $out, qr/uids\.conf line [23]\b/, "$what: naming the line" );
        is( slurp("$s/uids.conf"), $before, "$what: the file is as it was" );
        ( $rc, $out ) = spawn( $s, 'uid', 'good' );
        isnt( $rc, 0, "$what: even a site that has a uid is not answered from a file that cannot be read" );
    }
};

subtest 'what is not a site name is refused' => sub {
    my $s = fresh();
    for my $name ( '', 'A', '-a', 'a b', 'a/b', '../x', 'a.b', 'x' x 64 ) {
        my ( $rc, $out ) = spawn( $s, 'uid', $name );
        isnt( $rc, 0, "'$name' is refused" );
    }
    ok( !-e "$s/uids.conf", 'and no file was made for them' );
};

subtest 'a full range is refused, not wrapped' => sub {
    my $s = fresh();
    spit( "$s/uids.conf", "last 59999\n" );
    my ( $rc, $out ) = spawn( $s, 'uid', 'one-too-many' );
    isnt( $rc, 0, 'refused' );
    like( $out, qr/20000-59999/, 'naming the range' );
    my ( $rc2, $out2 ) = spawn( $s, 'uid', 'last' );
    is( $out2, "59999\n", 'the site that holds the last uid keeps it' );
};

done_testing();
