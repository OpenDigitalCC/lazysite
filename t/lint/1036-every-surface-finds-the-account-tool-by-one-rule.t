#!/usr/bin/perl
# SM1640: EVERY SURFACE THAT RUNS THE ACCOUNT TOOL FINDS IT BY ONE RULE.
#
# The sign-in CGI, the OAuth CGI, MCP and the manager API's module each carried
# their own candidate list for tools/lazysite-users.pl, and the lists had come to
# differ: the sign-in CGI alone did not look in tools/ beside the script, which is
# where the Debian package and the image put the tool, so on that layout a reset
# request ended without a word. Lazysite::Paths::find_users_tool is the one rule
# now. This holds the four there: each asks it, and none builds a path to the tool
# of its own. (A module may hold the rule: lazysite-auth.pl already loads
# Lazysite::Paths, as the OAuth CGI and MCP do. Compare t/lint/263, whose rule is
# the one that cannot live in a module because it is what finds the modules.)
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();

sub code_lines {
    my ($f) = @_;
    open my $fh, '<', "$root/$f" or die "$f: $!";
    my @l;
    while ( my $line = <$fh> ) {
        next if $line =~ /\A\s*#/;
        ( my $code = $line ) =~ s/\s#\s.*//;
        push @l, $code;
    }
    close $fh;
    return @l;
}

my @surface = qw(lazysite-auth.pl lazysite-oauth.pl lazysite-mcp.pl lib/Lazysite/Manager/Common.pm);

for my $f (@surface) {
    my @code = code_lines($f);
    is( scalar( grep { /Lazysite::Paths::find_users_tool\(/ } @code ), 1, "$f: asks Lazysite::Paths::find_users_tool, once" );
    is( scalar( grep { /lazysite-users\.pl/ } @code ), 0, "$f: builds no path to the account tool of its own" )
        or diag join '', grep { /lazysite-users\.pl/ } @code;
}

# The rule's own candidates: the environment, tools/ beside the script (real, then
# as started), ../tools, then the docroot's ../tools - and nothing before tools/
# beside the script that the package layout needs.
{
    my @code = code_lines('lib/Lazysite/Paths.pm');
    my ($i_beside) = grep { $code[$_] =~ m{"\$d/tools/lazysite-users\.pl", "\$d/\.\./tools/lazysite-users\.pl"} } 0 .. $#code;
    my ($i_doc)    = grep { $code[$_] =~ m{"\$docroot/\.\./tools/lazysite-users\.pl"} } 0 .. $#code;
    ok( defined $i_beside, 'Paths: the candidates beside the script (tools/, then ../tools)' );
    ok( defined $i_doc,    'Paths: the docroot\'s ../tools' );
    ok( defined $i_beside && defined $i_doc && $i_beside < $i_doc, '...with the docroot\'s last' );
}

done_testing;
