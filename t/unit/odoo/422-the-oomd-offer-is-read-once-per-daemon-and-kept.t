#!/usr/bin/perl
# SM1581: whether oomd offers run-apply is read from its health once per daemon and kept
# in lazysite/odoo/oomd-phases.json under the pid the supervisor started it as, so a
# request (a fresh process) reads a file and checks a pid and asks no socket. A new pid is
# asked again, a health that fails keeps nothing and answers "not offered", an oomd the
# supervisor did not start is asked once per process, and `lazysite check` says whether
# the daemon offers the phase. No daemon runs: the client is a plain object.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);

use Lazysite::Odoo::Daemon       ();
use Lazysite::Odoo::Check        ();
use Lazysite::Daemon::Supervisor ();

{
    package Health;
    sub new { my ( $c, %a ) = @_; return bless { calls => 0, %a }, $c }
    sub health {
        my ($s) = @_;
        $s->{calls}++;
        die "no answer\n" if $s->{fails};
        return { name => 'x', version => '0.65', ( $s->{phases} ? ( phases => $s->{phases} ) : () ) };
    }
}

my $d = TestHelper::site_tempdir();
make_path("$d/lazysite/odoo");
my $PID = 4242;
{
    no warnings 'redefine';
    *Lazysite::Daemon::Supervisor::service_pid = sub { return $PID };
}
my $file = Lazysite::Odoo::Daemon::phases_file($d);

subtest 'the offer is asked once and kept: ten writes make one health' => sub {
    my $cl = Health->new( phases => [qw(run apply approve run-apply)] );
    ok( Lazysite::Odoo::Daemon::offers( $d, 'run-apply', $cl ), 'offered' ) for 1 .. 10;
    is( $cl->{calls}, 1, 'one health for ten writes' );
    ok( -f $file, 'the answer is a file, for the next process' );
    my $rec = JSON::PP::decode_json( do { open my $fh, '<', $file or die; local $/; <$fh> } );
    is( $rec->{pid}, $PID, 'under the supervisor\'s pid' );
    ok( scalar( grep { $_ eq 'run-apply' } @{ $rec->{phases} } ), 'with the phases listed' );
    my $other = Health->new( phases => [] );
    ok( Lazysite::Odoo::Daemon::offers( $d, 'run-apply', $other ), 'a second process reads the file' );
    is( $other->{calls}, 0, 'and asks no socket' );
};

subtest 'a changed supervisor pid makes one more health' => sub {
    $PID = 4343;
    my $cl = Health->new( phases => [qw(run apply approve)] );
    ok( !Lazysite::Odoo::Daemon::offers( $d, 'run-apply', $cl ), 'the new daemon does not offer it' );
    ok( !Lazysite::Odoo::Daemon::offers( $d, 'run-apply', $cl ), 'still not' );
    is( $cl->{calls}, 1, 'asked once for the new pid' );
};

subtest 'a health with no phases lists none' => sub {
    $PID = 4444;
    my $cl = Health->new();
    ok( !Lazysite::Odoo::Daemon::offers( $d, 'run-apply', $cl ), 'not offered' );
    is( $cl->{calls}, 1, 'asked' );
};

subtest 'a failed health keeps nothing and answers not offered' => sub {
    $PID = 4545;
    unlink $file;
    my $cl = Health->new( fails => 1 );
    ok( !Lazysite::Odoo::Daemon::offers( $d, 'run-apply', $cl ), 'not offered' );
    ok( !-e $file,                                               'nothing kept' );
    $cl->{fails}  = 0;
    $cl->{phases} = ['run-apply'];
    ok( Lazysite::Odoo::Daemon::offers( $d, 'run-apply', $cl ), 'the next write asks again, and it is offered' );
};

subtest 'an oomd the supervisor did not start is asked once per process and nothing is kept' => sub {
    $PID = undef;
    unlink $file;
    %Lazysite::Odoo::Daemon::ASKED = ();
    my $cl = Health->new( phases => ['run-apply'] );
    ok( Lazysite::Odoo::Daemon::offers( $d, 'run-apply', $cl ), 'offered' ) for 1 .. 3;
    is( $cl->{calls}, 1, 'one health' );
    ok( !-e $file, 'no file' );
};

subtest 'a record that was wrong is turned to not offered under the pid' => sub {
    $PID = 4646;
    my $cl = Health->new( phases => ['run-apply'] );
    ok( Lazysite::Odoo::Daemon::offers( $d, 'run-apply', $cl ), 'offered' );
    Lazysite::Odoo::Daemon::not_offered( $d, 'run-apply' );
    ok( !Lazysite::Odoo::Daemon::offers( $d, 'run-apply', $cl ), 'now not offered' );
    is( $cl->{calls}, 1, 'without asking again' );
};

subtest 'lazysite check says whether the daemon offers run-apply, and which OOM lacks it' => sub {
    my $lz = "$d/lazysite";
    open my $fh, '>', "$lz/odoo.conf" or die "odoo.conf: $!";
    close $fh;
    my @said;
    my $say = sub { push @said, [@_] };
    for my $case ( [ [qw(run run-apply)] => qr/offers run-apply: an immediate write is one request/ ],
        [ [qw(run apply)] => qr/OOM 0\.44\) does not offer run-apply \(boom 0\.65 does\): an immediate write is three requests/ ] )
    {
        my ( $ph, $re ) = @$case;
        no warnings 'redefine';
        local *Lazysite::Odoo::Daemon::status = sub {
            return { mode => 'on', name => 'x', socket => '/s', socket_in => 'site', running => 1,
                health => { version => ( grep { $_ eq 'run-apply' } @$ph ) ? '0.65' : '0.44', workers => 2, phases => $ph } };
        };
        @said = ();
        Lazysite::Odoo::Check::daemon( $d, $lz, $say );
        ok( scalar( grep { $_->[0] eq 'OK' && $_->[1] =~ $re } @said ), "says: $re" ) or diag explain \@said;
    }
};

done_testing;
