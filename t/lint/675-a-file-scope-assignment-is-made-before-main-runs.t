#!/usr/bin/perl
# n981: A FILE-SCOPE ASSIGNMENT BELOW THE LINE THAT RUNS main() NEVER RUNS.
#
# A script that is also loadable (so a test can `require` it for its subs)
# ends its set-up with `exit main() if !caller;`. Run as the program, that line
# runs main() and exits, so a file-scope `our $X = 10;` written BELOW it is
# never executed: $X is undef inside main(). lazysite-odoo.pl's `our $MAX_BATCH
# = 10;` sat below it and API.batch refused every batch ("a batch holds 1 to
# calls"), while a test that loaded the file with `require` saw 10. Any
# `my`/`our`/`local` assignment at file scope must come ABOVE the guard line.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
my @files = ( glob("$root/*.pl"), glob("$root/extensions/*.pl"), glob("$root/tools/*.pl"), glob("$root/skills/*/*/*.pl") );
ok( scalar @files > 20, 'the scripts were found' );

# The guard: the line that runs the program's entry point when the file is the program.
my $guard = qr{^(?:exit\s*\(?\s*)?\w+\s*\([^)]*\)\s*\)?\s*(?:if\s*!\s*caller|unless\s*caller)\s*;|^unless\s*\(\s*caller\s*\)|^main\(\);};

my $guarded = 0;
for my $f (@files) {
    open my $fh, '<', $f or die "$f: $!";
    my ( $at, $pod, @late ) = ( 0, 0 );
    while ( my $l = <$fh> ) {
        last if $l =~ /^__(?:END|DATA)__/;
        if ( $l =~ /^=(\w+)/ ) { $pod = $1 eq 'cut' ? 0 : 1; next }
        next if $pod;
        if ( !$at && $l =~ $guard ) { $at = $.; next }
        push @late, "line $.: $l" if $at && $l =~ /^(?:my|our|local)\b[^;]*=/;
    }
    close $fh;
    $guarded++ if $at;
    ( my $short = $f ) =~ s{^\Q$root\E/}{};
    ok( !@late, "$short: no file-scope assignment after the guard on line $at" )
        or diag( join '', @late );
}
ok( $guarded >= 10, "the guard form was recognised in $guarded scripts" );

done_testing;
