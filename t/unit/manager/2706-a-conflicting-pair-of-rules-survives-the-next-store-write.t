#!/usr/bin/perl
# SM1680 (fourth pass): two stored keys that become one canonical key and have no common
# outcome are read as a rule nobody satisfies (`!rule-conflict`), and `lazysite check`
# names the pair as a FAIL. The next unrelated write of the store used to replace the pair
# by that marker, so the original rules were lost and the FAIL went with them. A write now
# keeps both stored rules as they were, under their stored spellings, until an operator
# removes or resets the key; everything else is written canonical.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper          qw(repo_root run_child);
use ManagerSession      qw(new_site);
use Lazysite::Auth::Acl ();

my $root = repo_root();
my $s    = new_site( root => $root, conf => "control_api_enabled: true\n" );
my $d    = $s->docroot;
my @ALL  = qw(ui manage_content webdav api mcp);

sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
sub acls  { return decode_json( slurp("$d/lazysite/auth/acls.json") ) }
sub store { spit( "$d/lazysite/auth/acls.json", encode_json( $_[0] ) ) }
sub mread { return $s->call( $_[0], 'read', groups => 1, query => "action=read&path=$_[1]" ) }
sub check_text {
    my $res = run_child( [ $^X, "$root/tools/lazysite-check.pl", '--docroot', $d ] );
    return ( $res->{out} // '' ) . ( $res->{err} // '' );
}

for my $u (qw(ann bob)) {
    $s->add_user($u);
    $s->grant( $u, "g-$u", [qw(ui manage_content api)], \@ALL );
}
make_path("$d/pub");
spit( "$d/pub/k.txt",     "K-BYTES\n" );
spit( "$d/pub/other.txt", "O-BYTES\n" );

my $A = { owner => 'o', read => ['ann'] };
my $B = { owner => 'o', read => ['bob'] };
store( { 'pub/k.txt' => $A, 'pub//k.txt' => $B, 'pub/stray//keyed.txt' => { owner => 'ann', read => ['ann'] } } );

subtest 'before any write: the pair is refused to everyone and check says so' => sub {
    ok( !mread( 'ann', 'pub/k.txt' )->{ok} && !mread( 'bob', 'pub/k.txt' )->{ok}, 'both accounts are refused' );
    like( check_text(), qr{one path \('pub/k\.txt'\) with rules that have no common outcome}, 'check names the pair' );
};

subtest 'an unrelated write keeps both rules and the check line' => sub {
    my $r = $s->call( 'ann', 'acl-set', groups => 1, query => 'action=acl-set&path=pub/other.txt',
        body => { read => 'ann', write => 'ann' } );
    ok( $r->{ok}, 'an unrelated rule is set' ) or diag( explain $r );
    my $m = acls();
    is_deeply( $m->{'pub/k.txt'},  $A, 'the rule stored under pub/k.txt is as it was' );
    is_deeply( $m->{'pub//k.txt'}, $B, 'the rule stored under pub//k.txt is as it was' );
    ok( !exists $m->{'pub/k.txt'}{conflict} && !grep( { $_ eq '!rule-conflict' } @{ $m->{'pub/k.txt'}{read} } ), 'no marker was written' );
    ok( exists $m->{'pub/other.txt'}, 'the new rule is there' );
    ok( exists $m->{'pub/stray/keyed.txt'} && !exists $m->{'pub/stray//keyed.txt'}, 'a key that is not part of a pair is written canonical' )
        or diag( join ',', sort keys %$m );
    ok( !mread( 'ann', 'pub/k.txt' )->{ok} && !mread( 'bob', 'pub/k.txt' )->{ok}, 'the path is still refused to both' );
    like( check_text(), qr{one path \('pub/k\.txt'\) with rules that have no common outcome}, 'and check still names the pair' );
};

subtest 'a second write does the same' => sub {
    my $r = $s->call( 'ann', 'acl-set', groups => 1, query => 'action=acl-set&path=pub/third.txt',
        body => { read => 'ann', write => 'ann' } );
    ok( $r->{ok}, 'another rule is set' ) or diag( explain $r );
    my $m = acls();
    is_deeply( [ $m->{'pub/k.txt'}, $m->{'pub//k.txt'} ], [ $A, $B ], 'both rules are still as stored' );
};

subtest 'removing the key clears the pair' => sub {
    $Lazysite::Auth::Acl::DOCROOT = $d;
    ok( Lazysite::Auth::Acl::forget_path('pub/k.txt'), 'the key is removed' );
    my $m = acls();
    ok( !exists $m->{'pub/k.txt'} && !exists $m->{'pub//k.txt'}, 'both stored rules are gone' ) or diag( join ',', sort keys %$m );
    unlike( check_text(), qr{no common outcome}, 'and the check no longer fails on it' );
};

subtest 'setting the key afresh replaces the pair' => sub {
    store( { 'pub/k.txt' => $A, 'pub//k.txt' => $B } );
    $Lazysite::Auth::Acl::DOCROOT = $d;
    my $map = Lazysite::Auth::Acl::load_acls();
    $map->{'pub/k.txt'} = { owner => 'ann', read => ['ann'] };
    ok( Lazysite::Auth::Acl::save_acls($map), 'a reset is saved' );
    my $m = acls();
    is_deeply( [ sort keys %$m ], ['pub/k.txt'],                       'one key' );
    is_deeply( $m->{'pub/k.txt'}, { owner => 'ann', read => ['ann'] }, 'with the new rule' );
    ok( mread( 'ann', 'pub/k.txt' )->{ok}, 'ann reads it' );
};

done_testing;
