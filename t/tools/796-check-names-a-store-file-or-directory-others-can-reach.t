#!/usr/bin/perl
# SM1518 R3: `lazysite check` names every file under lazysite/auth and lazysite/forms
# that others can read, and every store directory that others can enter (the form
# submissions directory included), and `--fix` makes the files 0660 and the
# directories 2770.
#
# The check's world-readable line named only the files the installer lays, and ran
# before a submission file the pool wrote existed: a 0644 submissions file, and a
# submissions directory the Hestia deploy left 2775, passed.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir run_cmd);

my $script = repo_root() . '/tools/lazysite-check.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $script ) unless -f $script;

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub mode { return ( stat $_[0] )[2] & 07777 }

my $d = site_tempdir();
make_path("$d/lazysite/forms/submissions");
make_path("$d/lazysite/auth");
spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
my $sub = "$d/lazysite/forms/submissions/zz78-kept.jsonl";
my $lock = "$d/lazysite/forms/submissions/.zz78-kept.jsonl.lock";
my $stamp = "$d/lazysite/auth/groups-healed";
my $own   = "$d/lazysite/forms/submissions/private.jsonl";
spit( $_, "x\n" ) for $sub, $lock, $stamp, $own;
chmod 0644, $sub, $stamp;
chmod 0664, $lock;
chmod 0660, $own;
chmod 02770, "$d/lazysite/auth", "$d/lazysite/forms";
chmod 02775, "$d/lazysite/forms/submissions";

sub run_check {
    my @extra = @_;
    return run_cmd( $^X, $script, '--docroot', $d, @extra );
}

my $out = run_check();
like( $out, qr{\[ warn \] lazysite/forms/submissions/zz78-kept\.jsonl is world-readable \(0644\)}, 'the world-readable submission file is named' ) or diag($out);
like( $out, qr{lazysite/forms/submissions/\.zz78-kept\.jsonl\.lock is world-readable \(0664\)}, 'so is its lock file' );
like( $out, qr{lazysite/auth/groups-healed is world-readable \(0644\)}, 'and a file under auth/' );
like( $out, qr{\[ warn \] lazysite/forms/submissions is open to other users \(2775\)}, 'the submissions directory others can enter is named' );
unlike( $out, qr{private\.jsonl is world}, 'a 0660 file is not named' );
unlike( $out, qr{nothing in lazysite/auth/ or lazysite/forms/ is world-readable}, 'and the all-clear line is not given' );

run_check('--fix');
is( mode($sub),   0660,  'fix: the submission file is 0660' );
is( mode($stamp), 0660,  'fix: the stamp is 0660' );
is( mode($lock),  0660,  'fix: the lock file is 0660' );
is( mode("$d/lazysite/forms/submissions"), 02770, 'fix: the submissions directory is 2770' );
is( mode($own),   0660,  'a file already 0660 is left' );

$out = run_check();
unlike( $out, qr{\(0\d+\) - nothing in the account|open to other users}, 'the next check names nothing' ) or diag($out);
like( $out, qr{nothing in lazysite/auth/ or lazysite/forms/ is world-readable}, 'and gives the all-clear' );

done_testing;
