#!/usr/bin/perl
# SM1578 (slice 2): TWO SUBMITS IN THE SAME SECOND MAKE TWO RECORDS, AND AN
# INTERRUPTED WRITE LEAVES NO PARTIAL RECORD.
#
# The fault in the core feedback tool (a file named by the time to the second and
# the account, written with a plain open, so the second of two calls in a second
# overwrote the first) is not repeated. The handler in process with one clock
# value: twenty submits at that second by one account make twenty distinct files.
# An id is claimed by an exclusive create of its lock, so even a clash on the
# random part (forced here) takes another id and loses nothing. A crash between
# the write and the rename (forced by the seam) leaves no record and no half of
# one, the allowance is given back, and a crash while CHANGING a record leaves it
# as it was; a temporary file a real crash left is never read as a record.
#
# Sabotage: make Records::create write to a name from the time and account alone
# and the first subtest sees one file - this fails.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_put_form aif_bug_form aif_ctx aif_slurp);
use Lazysite::Aiforms::Actions ();
use Lazysite::Aiforms::Records ();
use Lazysite::Aiforms::Rate    ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $T0 = 1_800_000_000;
my $d  = aif_site();
aif_put_form( $d, aif_bug_form() );
my $lz = "$d/lazysite";
open my $fh, '>', "$lz/aiforms.conf" or die $!;
print {$fh} "aiforms_submits_per_hour: 1000\naiforms_submits_per_day: 10000\n";
close $fh;
sub ctx { return aif_ctx( $d, 'rita', groups => ['reporters'], now => $T0 ) }
sub one {
    return Lazysite::Aiforms::Actions::submit( { form => 'bug-report',
            fields => { version => '1.2.3', error_text => $_[0] // 'e', summary => 's' }, agent => { category => 'errors', area => 'a', text => 't' } }, ctx() );
}
sub json_files { return sort glob("$lz/aiforms/records/*.json") }

subtest 'twenty submits in one second make twenty records' => sub {
    my %id;
    for my $i ( 1 .. 20 ) {
        my $r = one("report $i");
        ok( $r->{ok}, "submit $i stored" ) or diag explain $r;
        $id{ $r->{id} }++;
    }
    is( scalar keys %id, 20, 'twenty distinct ids' );
    is( scalar( () = json_files() ), 20, 'twenty files' );
    my %text = map { ( decode_json( aif_slurp($_) )->{fields}{error_text} => 1 ) } json_files();
    is( scalar keys %text, 20, 'each holding its own report: none overwrote another' );
    like( ( keys %id )[0], qr/\A20\d{6}T\d{6}Z-[0-9a-f]{16}\z/, 'the id is the time and sixteen random hex characters' );
};

subtest 'a clash on the id takes another and loses nothing' => sub {
    no warnings 'redefine';
    my $real = \&Lazysite::Aiforms::Records::new_id;
    my @fixed = ( '20271231T235959Z-aaaaaaaaaaaaaaaa', '20271231T235959Z-aaaaaaaaaaaaaaaa', '20271231T235959Z-bbbbbbbbbbbbbbbb' );
    local *Lazysite::Aiforms::Records::new_id = sub { return shift @fixed // $real->(@_) };
    my ( $first, $why_a ) = Lazysite::Aiforms::Records::create( $lz, { account => 'x', status => 'received', thread => [] }, $T0 );
    my ( $second, $why_b ) = Lazysite::Aiforms::Records::create( $lz, { account => 'y', status => 'received', thread => [] }, $T0 );
    is( $first->{id}, '20271231T235959Z-aaaaaaaaaaaaaaaa', 'the first took the id' );
    is( $second->{id}, '20271231T235959Z-bbbbbbbbbbbbbbbb', 'the second, finding it claimed, took the next' );
    is( ( Lazysite::Aiforms::Records::get( $lz, $first->{id} ) )[0]{account}, 'x', 'and the first record is as it was' );
};

subtest 'a crash between the write and the rename leaves no record and gives the allowance back' => sub {
    my $before = () = json_files();
    local $Lazysite::Aiforms::Records::BEFORE_RENAME = sub { die "simulated crash\n" };
    my $r = one('crashing');
    ok( !$r->{ok}, 'the submit reports it was not saved' );
    is( $r->{kind}, 'not-saved', 'as not-saved' );
    is( scalar( () = json_files() ), $before, 'no record file appeared' );
    my @tmp = glob("$lz/aiforms/records/*.tmp.*");
    is( scalar @tmp, 0, 'and no temporary file stayed' );
    my @locks = grep { my ($id) = m{/([^/]+)\.lock\z}; $id && !-e "$lz/aiforms/records/$id.json" } glob("$lz/aiforms/records/*.lock");
    is( scalar @locks, 0, 'nor a claim for a record that does not exist' );
    my $rate = decode_json( aif_slurp("$lz/aiforms/rate/rita.json") );
    is( scalar @{ $rate->{submits}{'bug-report'} }, 20, 'the allowance of the failed submit was given back' );
};

subtest 'a crash while changing a record leaves it as it was' => sub {
    my ($f) = json_files();
    my ($id) = $f =~ m{/([^/]+)\.json\z};
    my $was = aif_slurp($f);
    {
        local $Lazysite::Aiforms::Records::BEFORE_RENAME = sub { die "simulated crash\n" };
        my ( $rec, $why ) = Lazysite::Aiforms::Records::update( $lz, $id, sub { $_[0]{status} = 'closed'; 1 } );
        ok( !$rec, 'the change reports failure' );
    }
    is( aif_slurp($f), $was, 'the record is byte for byte the old one' );
    my ($rec) = Lazysite::Aiforms::Records::update( $lz, $id, sub { $_[0]{status} = 'closed'; 1 } );
    is( $rec->{status}, 'closed', 'and without the crash the same change is made' );
};

subtest 'a temporary file a real crash left is never read as a record' => sub {
    my ($f) = json_files();
    open my $t, '>', "$f.tmp.99999" or die $!;
    print {$t} '{"half":';
    close $t;
    my ( $all, $bad ) = Lazysite::Aiforms::Records::all($lz);
    is( scalar @$all, 20 + 2, 'the records are still the records (twenty, and the two of the clash subtest)' ) or diag scalar @$all;
    is( $bad, 0, 'and none unreadable' );
    unlink "$f.tmp.99999";
};

done_testing();
