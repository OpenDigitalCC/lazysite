#!/usr/bin/perl
# SM1668 point 1: THE ODOO DECLARATION WRITES REFUSE A LINK AT THEIR TEMPORARY NAME.
#
# remember_refusal (SM1658) and store (SM1180) in Lazysite::Odoo::Decl wrote
# through FILE.tmp.PID with a plain open: no exclusive create, no no-follow. A
# link planted at that name by someone who can already create a file in the
# declaration folder was written through, as the web process. Now the temporary
# file is created with O_EXCL|O_NOFOLLOW at mode 0660; a name already there (a
# planted link, or the leftover of a dead process with the same pid) is removed
# (unlink never follows a link) and the create is made once more; the call
# answers as it did before.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;

use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use Lazysite::Odoo::Decl ();

{
    no warnings 'redefine';
    *Lazysite::Odoo::Decl::oom_version = sub { return '1.0' };
}

my $conn = { packs => [], pack_dirs => [] };
my $b    = { id    => 'snap', operation => 'vary.snap' };

sub fresh_store {
    my $s = tempdir( CLEANUP => 1 ) . '/odoo';
    mkdir $s                            or die "$s: $!";
    mkdir Lazysite::Odoo::Decl::dir($s) or die "decl: $!";
    return $s;
}

sub slurp {
    open my $fh, '<:raw', $_[0] or return undef;
    local $/;
    return scalar <$fh>;
}

sub mode_of { return ( stat $_[0] )[2] & 07777 }

subtest 'remember_refusal: a link at the temporary name to a path that does not exist' => sub {
    my $s      = fresh_store();
    my $f      = Lazysite::Odoo::Decl::refusal_file( $s, 'snap' );
    my $target = "$s/target-not-there";
    symlink( $target, "$f.tmp.$$" ) or die "symlink: $!";
    my $r = Lazysite::Odoo::Decl::remember_refusal( $s, $b, $conn );
    ok( !-e $target && !-l $target, 'the target of the link is not created' );
    is( $r, 1, 'the call answers as it did (1)' );
    ok( -f $f && !-l $f, 'the hold is a plain file at its name' );
    ok( Lazysite::Odoo::Decl::refusal_held( $s, $b, $conn ), 'and it holds the binding' );
    ok( !-e "$f.tmp.$$" && !-l "$f.tmp.$$", 'no temporary name is left behind' );
};

subtest 'remember_refusal: a link at the temporary name to a file that exists' => sub {
    my $s      = fresh_store();
    my $f      = Lazysite::Odoo::Decl::refusal_file( $s, 'snap' );
    my $target = "$s/precious";
    open my $o, '>', $target or die;
    print {$o} "keep me\n";
    close $o;
    symlink( $target, "$f.tmp.$$" ) or die "symlink: $!";
    my $r = Lazysite::Odoo::Decl::remember_refusal( $s, $b, $conn );
    is( slurp($target), "keep me\n", 'the target of the link is unchanged' );
    is( $r,             1,           'the call answers as it did (1)' );
};

subtest 'remember_refusal: the leftover of a dead process with the same pid is replaced' => sub {
    my $s = fresh_store();
    my $f = Lazysite::Odoo::Decl::refusal_file( $s, 'snap' );
    open my $o, '>', "$f.tmp.$$" or die;
    print {$o} "half a write";
    close $o;
    my $r = Lazysite::Odoo::Decl::remember_refusal( $s, $b, $conn );
    is( $r, 1, 'the call answers 1' );
    like( slurp($f), qr/"operation":"vary\.snap"/, 'the hold is the new record, whole' );
    ok( !-e "$f.tmp.$$", 'no temporary file is left' );
};

subtest 'remember_refusal: the mode is 0660 whatever the umask' => sub {
    my $s   = fresh_store();
    my $f   = Lazysite::Odoo::Decl::refusal_file( $s, 'snap' );
    my $old = umask 0077;
    Lazysite::Odoo::Decl::remember_refusal( $s, $b, $conn );
    umask $old;
    is( sprintf( '%04o', mode_of($f) ), '0660', 'the hold is 0660' );
};

subtest 'store: a link at the temporary name is not written through' => sub {
    my $s      = fresh_store();
    my $f      = Lazysite::Odoo::Decl::file( $s, 'snap' );
    my $target = "$s/target-not-there";
    symlink( $target, "$f.tmp.$$" ) or die "symlink: $!";
    my $r = Lazysite::Odoo::Decl::store( $s, 'snap', { format => 1, operation => 'vary.snap' } );
    ok( !-e $target && !-l $target, 'the target of the link is not created' );
    is( $r, 1, 'the call answers as it did (1)' );
    like( slurp($f), qr/vary\.snap/, 'the declaration is stored' );
    is( sprintf( '%04o', mode_of($f) ), '0660', 'at 0660' );
};

subtest 'a store that cannot be written is still answered 0' => sub {
    my $s = fresh_store();
    my $f = Lazysite::Odoo::Decl::refusal_file( $s, 'snap' );
    mkdir "$f.tmp.$$" or die "mkdir: $!"; # a directory at the name: it cannot be replaced by unlink
    my $r = Lazysite::Odoo::Decl::remember_refusal( $s, $b, $conn );
    is( $r, 0, 'remember_refusal answers 0' );
    ok( !-e $f, 'and writes no hold' );
};

done_testing;
