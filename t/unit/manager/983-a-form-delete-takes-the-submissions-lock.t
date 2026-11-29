#!/usr/bin/perl
# SM1523 R1: a form delete removes the submissions lock `.NAME.jsonl.lock` that
# Util::store_lock makes beside the store on the first submission, and lists it in
# `removed_files`. A lock beside a submissions file the delete KEEPS stays.
#
# The lock is made by the engine's own store_lock, not written by hand, so the name
# the delete looks for is the name the engine creates.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);

require Lazysite::Manager::Extensions;
require Lazysite::Util;

my $d = site_tempdir();
make_path("$d/lazysite/forms/submissions");
{
    no warnings 'once';
    $Lazysite::Manager::Extensions::DOCROOT = $d;
    $Lazysite::Manager::DOCROOT = $d;
}

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub form {
    my ($n) = @_;
    spit( "$d/lazysite/forms/$n.conf", "targets:\n  - handler: local-storage\n" );
    spit( "$d/lazysite/forms/$n.rules", '{"form":"' . $n . '","fields":[]}' );
    return;
}
sub del { my ($n) = @_; return Lazysite::Manager::Extensions::action_form_delete( $n, $n ) }

# The first submission: the engine takes the lock beside the store, then the store
# is emptied (as a form whose submissions were removed in the manager).
sub submit_once {
    my ($n) = @_;
    my $store = "$d/lazysite/forms/submissions/$n.jsonl";
    my $lk    = Lazysite::Util::store_lock($store) or die "no lock for $n";
    spit( $store, '' );
    close $lk;
    return;
}

# --- R1: the lock goes with the empty store it guarded ----------------------
{
    form('zz_l');
    submit_once('zz_l');
    ok( -e "$d/lazysite/forms/submissions/.zz_l.jsonl.lock", 'the engine made the lock (the fixture is real)' );
    my $r = del('zz_l');
    is( $r->{ok}, 1, 'the delete succeeds' ) or diag( explain $r );
    ok( !-e "$d/lazysite/forms/zz_l.rules",             'no NAME.rules remains' );
    ok( !-e "$d/lazysite/forms/submissions/zz_l.jsonl", 'no NAME.jsonl remains' );
    ok( !-e "$d/lazysite/forms/submissions/.zz_l.jsonl.lock", 'no .NAME.jsonl.lock remains' );
    is_deeply(
        [ sort @{ $r->{removed_files} } ],
        [ sort qw(lazysite/forms/zz_l.conf lazysite/forms/zz_l.rules
                lazysite/forms/submissions/zz_l.jsonl lazysite/forms/submissions/.zz_l.jsonl.lock) ],
        'and the answer lists the lock among the files removed'
    );
}

# --- a lock with no store file beside it (the store was removed by hand) goes too
{
    form('zz_m');
    spit( "$d/lazysite/forms/submissions/.zz_m.jsonl.lock", '' );
    my $r = del('zz_m');
    is( $r->{ok}, 1, 'the delete succeeds' ) or diag( explain $r );
    ok( !-e "$d/lazysite/forms/submissions/.zz_m.jsonl.lock", 'a lock with no store beside it is removed' );
}

# --- a lock beside a file the delete keeps stays ----------------------------
{
    form('zz_k');
    spit( "$d/lazysite/forms/submissions/zz_k.jsonl", "\n" );    # non-empty, no rows: passes the refusal, is kept
    spit( "$d/lazysite/forms/submissions/.zz_k.jsonl.lock", '' );
    my $r = del('zz_k');
    is( $r->{ok}, 1, 'the delete succeeds' ) or diag( explain $r );
    ok( -e "$d/lazysite/forms/submissions/zz_k.jsonl",       'the kept store is there' );
    ok( -e "$d/lazysite/forms/submissions/.zz_k.jsonl.lock", 'and its lock stays with it' );
    ok( !( grep { /\.lock\z/ } @{ $r->{removed_files} } ),   'and is not listed as removed' );
}

done_testing();
