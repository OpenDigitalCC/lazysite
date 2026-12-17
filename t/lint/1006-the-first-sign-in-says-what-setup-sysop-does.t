#!/usr/bin/perl
# SM1580: THE README'S FIRST SIGN-IN SAYS WHAT setup-sysop DOES TODAY.
#
# The paragraph said two things at once: a single-use link "so no password is
# handed over", and, in an older text joined to it, "the admin group" and "a
# generated password". The group is sysops (or the site's own manager group),
# never "admin", and the branch that makes a generated password cannot be
# reached: `$link = 1 unless defined $pass && length $pass` makes a link of every
# call that gives no password, and that branch returns before the generator.
#
# Every fact the section states is read here from the code, not typed in:
#   - the group it names is the default in cmd_setup_sysop;
#   - the lifetime it names is $CLAIM_TTL, in hours;
#   - the flag, the phrase PATH ONLY and the link path are the ones the tool and
#     the claim page use; the Hestia flag is the one the deploy script takes;
#   - it never says "generated password" or "admin group", and the test that
#     the generator cannot be reached is read from the code, so the day the code
#     changes this fails and the section is revisited.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();

sub slurp {
    my ($p) = @_;
    open my $fh, '<', $p or return undef;
    local $/;
    return <$fh>;
}

# --- the section --------------------------------------------------------------
my $readme = slurp("$root/README.md");
ok( defined $readme, 'README.md is readable' ) or do { done_testing(); exit };
my ($section) = $readme =~ /^###\s+First sign-in\s*\n(.*?)(?=^#{1,3}\s)/ms;
ok( defined $section && length $section, 'README.md has a First sign-in section' )
    or do { done_testing(); exit };
( my $flat = $section ) =~ s/\s+/ /g;

# --- what the code does -------------------------------------------------------
my $tool = slurp("$root/tools/lazysite-users.pl");
ok( defined $tool, 'the users tool is readable' ) or do { done_testing(); exit };

my ($sub) = $tool =~ /^sub cmd_setup_sysop\b(.*?)^}/ms;
ok( defined $sub && length $sub, 'cmd_setup_sysop was found' )
    or do { done_testing(); exit };

my ($group) = $sub =~ /\$group\s*=\s*'([\w-]+)'\s+unless\s+defined\s+\$group/;
ok( defined $group, 'the default group was read from cmd_setup_sysop' )
    or do { done_testing(); exit };
like( $flat, qr/`\Q$group\E` group/, "the section names the group the code defaults to ($group)" );

my ($ttl) = $tool =~ /^my\s+\$CLAIM_TTL\s*=\s*([\d_]+)\s*;/m;
ok( defined $ttl, '$CLAIM_TTL was read' ) or do { done_testing(); exit };
$ttl =~ s/_//g;
my $hours = $ttl / 3600;
like( $flat, qr/expires in \Q$hours\E hours/, "the section gives the link's lifetime ($hours hours, from \$CLAIM_TTL)" );

like( $sub, qr/_ensure_conf_key\(\s*'manager',\s*'enabled'\s*\)/, 'the code does set manager: enabled' );
like( $flat, qr/`manager: enabled`/, 'the section says it sets manager: enabled' );

like( $sub, qr/\$link\s*=\s*1\s+unless\s+defined\s+\$pass\s+&&\s+length\s+\$pass/,
    'the code makes a link unless a password is given' );
like( $flat, qr/single-use registration link/, 'the section says a single-use link is issued' );

# The generator cannot be reached: the link branch returns before it.
my ($link_branch) = $sub =~ /if\s*\(\s*\$link\s*\)\s*\{(.*?)^    \}/ms;
ok( defined $link_branch && $link_branch =~ /^\s+return\s+\{/m,
    'the link branch returns, so the generated-password branch after it is unreachable' )
    or diag('If the generator became reachable, README.md First sign-in must say so.');
my $at_link = index( $sub, '$link = 1 unless' );
my $at_gen  = index( $sub, '$generated = 1' );
ok( $at_link >= 0 && $at_gen > $at_link, 'the generator sits after the link default' );
unlike( $flat, qr/generated password/i, 'the section does not offer a generated password' );
unlike( $flat, qr/admin group/i,        'the section does not name an admin group' );
unlike( $flat, qr/prints? the password/i, 'the section does not say a password is printed' );

# --- the command and the link -------------------------------------------------
like( $flat, qr/setup\-sysop[ ]--user NAME/, 'the section gives the command with --user NAME' );
like( $tool, qr/setup\-sysop needs a username: setup\-sysop[ ]--user NAME/, 'the tool takes --user NAME' );
like( $tool, qr/\$cmd\s+eq\s+'setup-sysop'/, 'the dispatcher has setup-sysop' );

like( $tool, qr/PATH ONLY - prefix it with your site's address/, 'the tool prints PATH ONLY for a link with no site address' );
like( $flat, qr/PATH ONLY/,    'the section names PATH ONLY' );
like( $tool, qr{'/claim\?u='}, 'the link is /claim?u=...' );
like( $flat, qr{/claim\?},     'the section names the /claim link' );
ok( -f "$root/starter/lazysite/templates/system/claim.md", 'the claim page exists' );
like( $flat, qr{sign in at `/manager`}, 'the section sends the person to /manager' );

# --- the two other ways in ----------------------------------------------------
my $sites = slurp("$root/installers/docker/lazysite-sites");
like( $sites, qr/^\s+sysop\)\s+cmd_sysop/m,         'lazysite-sites has the sysop verb' );
like( $flat,  qr/`lazysite-sites sysop SITE NAME`/, 'the section names it' );

my $deploy = slurp("$root/installers/hestia/lazysite-hestia-deploy.sh");
like( $deploy, qr/^\s+--sysop\)/m, 'the Hestia deploy takes --sysop' );
like( $flat,   qr/`--sysop NAME`/, 'the section names --sysop NAME' );
like( $flat, qr/prints the claim link/, 'the section says the deploy prints the claim link, not a password' );

done_testing();
