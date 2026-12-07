#!/usr/bin/perl
# SM1523 R2, R3: `lazysite check` names a submissions lock (`.NAME.jsonl.lock`)
# whose form has no registration and whose store file is absent, with the command
# that removes it - as it does the rules and empty submissions files (t/tools/793).
# R3 (built pending the release manager's ruling): a NON-EMPTY submissions file
# with no registered form is named on its own line as holding submissions, with a
# move and not an rm, and is never in the rm list.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $script = repo_root() . '/tools/lazysite-check.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $script ) unless -f $script;

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $d = site_tempdir();
make_path("$d/lazysite/forms/submissions");
spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );

sub lines {
    my $out = qx($^X \Q$script\E --docroot \Q$d\E 2>&1);
    return join "\n", grep { /belong to no registered form|every form rules file|hold submissions but have no registered form/ || /rm -- |mv -- / } split /\n/, $out;
}
my $S = "$d/lazysite/forms/submissions";

# A registered form with its lock and store, and a lock beside a kept store: findings of neither.
spit( "$d/lazysite/forms/live.conf", "targets:\n" );
spit( "$S/live.jsonl", '' );
spit( "$S/.live.jsonl.lock", '' );
my $clean = lines();
unlike( $clean, qr/live/, 'a registered form and its lock are not named' ) or diag($clean);
like( $clean, qr/every form rules file and empty submissions file has a registered form/, 'the clean line stands' );

# R2: an orphan lock.
spit( "$S/.zz9-gone.jsonl.lock", '' );
my $r = lines();
like( $r, qr/\[ warn \] 1 form file\(s\) belong to no registered form/, 'the orphan lock is counted' ) or diag($r);
like( $r, qr{submissions/\.zz9-gone\.jsonl\.lock}, 'and named' );
like( $r, qr{rm -- '\Q$S\E/\.zz9-gone\.jsonl\.lock'}, 'with the command that removes it' );

# A lock beside a store the form no longer has but that is still there: with the store.
spit( "$S/zz9-kept.jsonl", '{"a":1}' . "\n" );
spit( "$S/.zz9-kept.jsonl.lock", '' );
$r = lines();
unlike( $r, qr/zz9-kept\.jsonl\.lock/, 'a lock beside a store that is there is not named as an orphan lock' ) or diag($r);

# R3: the non-empty store with no form.
like( $r, qr/\[ warn \] 1 submissions file\(s\) hold submissions but have no registered form/, 'the non-empty store is named as holding submissions' ) or diag($r);
like( $r, qr{submissions/zz9-kept\.jsonl}, 'by name' );
like( $r, qr{mv -- '\Q$S\E/zz9-kept\.jsonl'}, 'with a move, which keeps the rows' );
unlike( $r, qr{rm -- '[^']*zz9-kept\.jsonl'}, 'and never an rm of it' );

# A store a handler registration names by path is shared, not an orphan.
spit( "$d/lazysite/forms/handlers.conf",
    "handlers:\n  - id: shared\n    type: file\n    path: lazysite/forms/submissions/shared-store.jsonl\n" );
spit( "$S/shared-store.jsonl", '{"a":1}' . "\n" );
unlike( lines(), qr/shared-store/, 'a store a handler names is not an orphan' );

# Removing the lock clears R2's finding; the held store stays named.
unlink "$S/.zz9-gone.jsonl.lock";
$r = lines();
unlike( $r, qr/zz9-gone/, 'the next check no longer lists the lock' );
like( $r, qr/zz9-kept\.jsonl/, 'the held store is still named - the check does not remove data' );

done_testing;
