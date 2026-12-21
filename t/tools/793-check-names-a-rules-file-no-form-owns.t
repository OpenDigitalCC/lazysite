#!/usr/bin/perl
# SM1509 R3: `lazysite check` names a lazysite/forms/NAME.rules that no registered
# form (NAME.conf) owns, and a 0-byte submissions/NAME.jsonl with no form, each
# with the command that removes it. A non-empty submissions file is personal data
# and is not named. A form that is registered, with its files, is not named.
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
make_path( "$d/lazysite/forms/submissions" );
spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );

sub orphan_lines {
    my $out = qx($^X \Q$script\E --docroot \Q$d\E 2>&1);
    return join "\n", grep { /belong to no registered form|every form rules file/ || /rm -- / } split /\n/, $out;
}

# A registered form with both files, and a non-empty store whose form is gone.
spit( "$d/lazysite/forms/live.conf",  "targets:\n" );
spit( "$d/lazysite/forms/live.rules", '{}' );
spit( "$d/lazysite/forms/submissions/live.jsonl", '' );
spit( "$d/lazysite/forms/submissions/gone-data.jsonl", '{"a":1}' . "\n" );

my $clean = orphan_lines();
like( $clean, qr/every form rules file and empty submissions file has a registered form/,
    'a registered form and a kept non-empty store are not findings' ) or diag($clean);
unlike( $clean, qr/belong to no registered form/, 'no warning' );

# The orphans.
spit( "$d/lazysite/forms/zz77-form.rules", '{"page":"gone.md"}' );    # SM1613: a recorded page that is gone
spit( "$d/lazysite/forms/submissions/zz77-form.jsonl", '' );
my $r = orphan_lines();
like( $r, qr/\[ warn \] 2 form file\(s\) belong to no registered form/, 'both orphans are counted' ) or diag($r);
like( $r, qr{lazysite/forms/zz77-form\.rules}, 'the rules file is named' );
like( $r, qr{lazysite/forms/submissions/zz77-form\.jsonl}, 'the empty submissions file is named' );
like( $r, qr{rm -- '\Q$d\E/lazysite/forms/zz77-form\.rules'}, 'with the command that removes the rules file' );
like( $r, qr{rm -- '\Q$d\E/lazysite/forms/submissions/zz77-form\.jsonl'}, 'and the one that removes the store' );
unlike( $r, qr/live\.rules|live\.jsonl|gone-data/, 'a registered form and a non-empty store are not named' );

# Removing them clears the finding.
unlink "$d/lazysite/forms/zz77-form.rules", "$d/lazysite/forms/submissions/zz77-form.jsonl";
like( orphan_lines(), qr/every form rules file and empty submissions file has a registered form/,
    'the next check no longer lists them' );

done_testing;
