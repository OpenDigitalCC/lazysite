#!/usr/bin/perl
# SM1509 R1, R2: a form delete takes the form's derived rules file, and its
# submissions file when that is empty. Every file removed and every file kept is
# in the answer, a kept one with the reason. The registration goes first and stays
# gone: a file that will not come off is named, never a reason to undo the delete.
#
# The shared routine is Lazysite::Manager::Extensions::action_form_delete, which
# the manager, the control API's form-delete and MCP's delete_form all call;
# t/integration/822 drives the three doors.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir);

require Lazysite::Manager::Extensions;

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
sub kept_files { my ($r) = @_; return join ',', map { $_->{file} } @{ $r->{kept} || [] } }

# --- R1: the rules file goes with the registration, and the answer says so ---
{
    form('zz_a');
    spit( "$d/lazysite/forms/submissions/zz_a.jsonl", '' );
    my $r = del('zz_a');
    is( $r->{ok}, 1, 'the delete succeeds' ) or diag( explain $r );
    ok( !-e "$d/lazysite/forms/zz_a.conf",  'the registration is gone' );
    ok( !-e "$d/lazysite/forms/zz_a.rules", 'the rules file is gone' );
    ok( !-e "$d/lazysite/forms/submissions/zz_a.jsonl", 'the empty submissions file is gone' );
    is_deeply(
        [ sort @{ $r->{removed_files} } ],
        [ sort qw(lazysite/forms/zz_a.conf lazysite/forms/zz_a.rules lazysite/forms/submissions/zz_a.jsonl) ],
        'the answer lists every file removed'
    );
    is_deeply( $r->{kept}, [], 'and keeps nothing' );
}

# --- a form with no rules file and no store still deletes -------------------
{
    spit( "$d/lazysite/forms/zz_b.conf", "targets:\n" );
    my $r = del('zz_b');
    is( $r->{ok}, 1, 'a form that never rendered (no rules file) deletes' ) or diag( explain $r );
    is_deeply( $r->{removed_files}, ['lazysite/forms/zz_b.conf'], 'and only the registration is listed' );
}

# --- a submissions file that is not empty is kept, and named -----------------
# The count the delete refuses on is rows with content; a file holding only blank
# lines is non-empty (not 0 bytes) with no rows, so it passes the refusal and
# meets the rule.
{
    form('zz_c');
    spit( "$d/lazysite/forms/submissions/zz_c.jsonl", "\n" );
    my $r = del('zz_c');
    is( $r->{ok}, 1, 'the delete succeeds' ) or diag( explain $r );
    ok( !-e "$d/lazysite/forms/zz_c.rules", 'the rules file is gone' );
    ok( -e "$d/lazysite/forms/submissions/zz_c.jsonl", 'the non-empty submissions file is kept' );
    is( kept_files($r), 'lazysite/forms/submissions/zz_c.jsonl', 'and named in the answer' );
    like( $r->{kept}[0]{reason}, qr/submissions/, 'with the reason' );
}

# --- R2: a rules file that cannot be removed -------------------------------
# lazysite/forms/ is one directory: a read-only one stops the registration's
# unlink first, and nothing is deleted (asserted below). A rules path that cannot
# be unlinked inside a writable directory - here a non-empty directory of that
# name - is the case where the registration goes and the file stays.
{
    spit( "$d/lazysite/forms/zz_d.conf", "targets:\n" );
    make_path("$d/lazysite/forms/zz_d.rules");
    spit( "$d/lazysite/forms/zz_d.rules/held", 'x' );
    my $r = del('zz_d');
    is( $r->{ok}, 1, 'the delete still succeeds' ) or diag( explain $r );
    ok( !-e "$d/lazysite/forms/zz_d.conf", 'the registration is removed' );
    ok( -e "$d/lazysite/forms/zz_d.rules", 'the rules file is still there' );
    is( kept_files($r), 'lazysite/forms/zz_d.rules', 'and the answer names it' );
    like( $r->{kept}[0]{reason}, qr/could not be removed/, 'with why' );
}

SKIP: {
    skip 'root ignores directory modes', 3 if $> == 0;
    form('zz_e');
    chmod 0555, "$d/lazysite/forms";
    my $r = del('zz_e');
    chmod 0755, "$d/lazysite/forms";
    is( $r->{ok}, 0, 'a read-only forms directory: the delete is refused' );
    ok( -e "$d/lazysite/forms/zz_e.conf", 'the registration stays' );
    ok( -e "$d/lazysite/forms/zz_e.rules", 'and so does the rules file: nothing was half done' );
}

# --- a name that fails the form-name rule removes nothing --------------------
{
    spit( "$d/lazysite/forms/zz_f.rules", '{}' );
    for my $bad ( '../forms/zz_f', 'zz_f.rules', 'a/b', "zz_f\0", '' ) {
        my $r = Lazysite::Manager::Extensions::action_form_delete( $bad, $bad );
        is( $r->{ok}, 0, 'refused: ' . ( $bad =~ s/\0/\\0/r ) );
    }
    ok( -e "$d/lazysite/forms/zz_f.rules", 'and the rules file stands' );
}

# --- the other per-form files are named, never removed -----------------------
{
    form('zz_g');
    make_path("$d/lazysite/forms/templates");
    spit( "$d/lazysite/forms/templates/zz_g.md", "hi\n" );
    spit( "$d/lazysite/forms/verify.jsonl",
        '{"form":"zz_g","key":"k","exp":9999999999}' . "\n" . '{"form":"other","key":"k"}' . "\n" );
    my $r = del('zz_g');
    is( $r->{ok}, 1, 'the delete succeeds' ) or diag( explain $r );
    is( kept_files($r), 'lazysite/forms/templates/zz_g.md,lazysite/forms/verify.jsonl',
        'a template and the verify holds are named as left' );
    ok( -e "$d/lazysite/forms/templates/zz_g.md", 'the template is untouched' );
    like( $r->{kept}[1]{reason}, qr/^1 held/, 'the holds are counted for this form only' );
}

done_testing;
