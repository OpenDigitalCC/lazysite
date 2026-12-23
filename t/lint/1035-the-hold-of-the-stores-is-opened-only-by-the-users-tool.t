#!/usr/bin/perl
# SM1628: THE HOLD OF THE STORES IS OPENED ONLY BY THE USERS TOOL.
#
# Lazysite::Auth::Settings::hold_stores keeps what the settings store, the group store and the
# groups file returned, for as long as the guard it returns lives, and hands it to every read
# in between. That is right for one list of the users tool, which is one process per request
# and derives its rows from stores nobody else writes during it. In a web script, a pooled
# worker or a daemon it would be the cross-request cache t/unit/users/27 forbids (a settings
# change must reach the next authorisation), and t/lint/269 exempts `$HELD` as unset on exactly
# that ground. So no tracked .pl or .pm outside t/ calls it except tools/lazysite-users.pl,
# whose three list actions (users-page, users-detail, keys-list) open it.
#
# The scan reads the code of every tracked .pl and .pm outside t/ (comments, pod and the
# contents of strings are not code, as t/lint/269 reads them) and, apart from the tool, fails
# on a mention of the name other than the definition in lib/Lazysite/Auth/Settings.pm. A name
# kept in a string (`->can('hold_stores')`) is read too, from the raw line. The positive
# control feeds the same scan a lib/ file that calls it, and the tool and the definition.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);
use FileScope qw(code_lines);

my $root = repo_root();

my $TOOL = 'tools/lazysite-users.pl';
my $HOME = 'lib/Lazysite/Auth/Settings.pm';

sub slurp {
    my ($p) = @_;
    open my $fh, '<', $p or return undef;
    local $/;
    return <$fh>;
}

# [ path, line ] for each use of the name that is not the tool's and not the definition.
sub strays {
    my (@files) = @_;
    my @bad;
    for my $f (@files) {
        my ( $path, $text ) = @$f;
        next if $path eq $TOOL;
        my %code = map { $_->[0] => $_->[1] } code_lines($text);
        my $n    = 0;
        for my $raw ( split /\n/, $text, -1 ) {
            $n++;
            next if $raw =~ /^\s*#/;
            my $l = $code{$n} // '';
            my $hit = $l =~ /\bhold_stores\b/ || $raw =~ /['"]hold_stores['"]/;
            next unless $hit;
            next if $path eq $HOME && $l =~ /^\s*sub\s+hold_stores\s*\{/;
            push @bad, "$path:$n";
        }
    }
    return @bad;
}

my @tracked = grep { m{\.p[lm]\z} && !m{\At/} } split /\n/, run_child( [ 'git', '-C', $root, 'ls-files' ], stderr => 'inherit' )->{out};
cmp_ok( scalar @tracked, '>', 100, 'the scan reaches the tracked .pl and .pm files outside t/' );
my @files = map { [ $_, slurp("$root/$_") // '' ] } @tracked;
ok( ( grep { $_->[0] eq $TOOL && $_->[1] =~ /hold_stores/ } @files ), 'the users tool is read, and opens the hold' );
ok( ( grep { $_->[0] eq $HOME && $_->[1] =~ /sub\s+hold_stores/ } @files ), 'the definition is read' );

is_deeply( [ strays(@files) ], [], 'no tracked .pl or .pm outside t/ opens the hold but the users tool' );

subtest 'positive control: the scan sees a call added in lib/' => sub {
    my @bad = strays(
        [ 'lib/Lazysite/Probe.pm', "package Lazysite::Probe;\nsub x { my \$h = Lazysite::Auth::Settings::hold_stores(); }\n1;\n" ],
        [ 'lib/Lazysite/ProbeStr.pm', "package Lazysite::ProbeStr;\nsub x { return Lazysite::Auth::Settings->can('hold_stores')->(); }\n1;\n" ],
    );
    is_deeply( \@bad, [ 'lib/Lazysite/Probe.pm:2', 'lib/Lazysite/ProbeStr.pm:2' ], 'a call, and a call by name, are both found' );
    is_deeply( [ strays( [ 'lib/Lazysite/Quiet.pm', "# hold_stores is the users tool's\n=pod\n\nhold_stores\n\n=cut\n1;\n" ] ) ], [], 'a comment and pod are not calls' );
    is_deeply( [ strays( [ $TOOL, "my \$hold = Lazysite::Auth::Settings::hold_stores();\n" ] ) ], [], 'the users tool may call it' );
};

done_testing;
