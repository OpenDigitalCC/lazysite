#!/usr/bin/perl
# SM1640: THE SIGN-IN CGI FINDS THE ACCOUNT TOOL WHERE THE PACKAGE PUTS IT.
#
# The Debian package and the image put everything under /usr/share/lazysite: the
# CGIs in that directory and the account tool in tools/ BESIDE them. The sign-in
# CGI looked for the tool in the script's ../tools and under the docroot's
# parent, so on that layout a password-reset request ended at the lookup with no
# claim, no mail, no audit row and no log line, and a claim answered "failed".
# Both worked only with LAZYSITE_USERS_TOOL set.
#
# This lays out that tree in a scratch directory (the CGIs and tools/ in one
# directory, the docroot elsewhere, no LAZYSITE_USERS_TOOL) and runs `forgot`,
# then `claim`, through lazysite-auth.pl: the claim is issued, mailed (to a fake
# sendmail) and redeems once. The same tree resolves the tool for the OAuth
# CGI, MCP and the manager API's module. With tools/ absent `forgot` answers as
# before and the operator's log and audit trail say the tool was not found.
use strict;
use warnings;
use Test::More;
use File::Basename qw(dirname);
use File::Copy qw(copy);
use File::Path qw(make_path);
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root env_passthrough run_child site_tempdir);

my $root = repo_root();

sub put {
    my ( $f, $t ) = @_;
    open my $fh, '>', $f or die "$f: $!";
    print {$fh} $t;
    close $fh;
}
sub slurp { open my $fh, '<:raw', $_[0] or return ''; local $/; my $t = <$fh>; close $fh; return $t }

# A site, and beside it /usr/share/lazysite as the package lays it out.
sub package_tree {
    my (%o) = @_;
    my $docroot = site_tempdir();
    ( my $t = $docroot ) =~ s{/site/public_html\z}{};
    my $pkg = "$t/usr/share/lazysite";
    make_path("$pkg/tools");
    for my $cgi (qw(lazysite-auth.pl lazysite-oauth.pl lazysite-mcp.pl lazysite-manager-api.pl)) {
        copy( "$root/$cgi", "$pkg/$cgi" ) or die "copy $cgi: $!";
        chmod 0755, "$pkg/$cgi";
    }
    unless ( $o{no_tool} ) {
        copy( "$root/tools/lazysite-users.pl", "$pkg/tools/lazysite-users.pl" ) or die $!;
        chmod 0755, "$pkg/tools/lazysite-users.pl";
    }
    symlink( "$root/lib",        "$pkg/lib" )        or die "symlink lib: $!";
    symlink( "$root/extensions", "$pkg/extensions" ) or die "symlink extensions: $!";
    return ( $docroot, $pkg, $t );
}

# Accounts are made with the repository's tool, as every test does; the CGI
# under test is the one that must find its own.
sub users_api {
    my ( $d, $p ) = @_;
    return decode_json( run_child( [ $^X, "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
            stdin => encode_json($p), stderr => 'discard' )->{out} );
}

sub site {
    my ($d) = @_;
    mkdir "$d/lazysite";
    mkdir "$d/lazysite/auth";
    mkdir "$d/lazysite/forms";
    mkdir "$d/lazysite/logs";
    put( "$d/lazysite/lazysite.conf", "site_name: Example Club\nextensions:\n  - extensions/form-smtp.pl\n" );
    put( "$d/fake-sendmail",
        "#!$^X\nmy \$m = do { local \$/; <STDIN> };\n"
            . "open my \$fh, '>>', '$d/mailbox' or die;\nprint {\$fh} \$m, \"\\n=====\\n\";\n" );
    chmod 0755, "$d/fake-sendmail";
    put( "$d/lazysite/forms/smtp.conf", "method: sendmail\nsendmail_path: $d/fake-sendmail\nfrom: site\@example.org\n" );
    users_api( $d, { action => 'add', username => 'human', password => 'pw-long-enough' } );
    users_api( $d, { action => 'settings-set', username => 'human', key => 'email', value => 'human@example.org' } );
    return $d;
}

our $ERR = '';    # the CGI's stderr from the last call

# The sign-in CGI as the web server runs it: its own file, no LAZYSITE_USERS_TOOL.
sub auth_cgi {
    my ( $pkg, $d, $action, $body ) = @_;
    local %ENV = (
        env_passthrough(),
        DOCUMENT_ROOT  => $d, REQUEST_METHOD => 'POST', QUERY_STRING => "action=$action",
        CONTENT_LENGTH => length($body), CONTENT_TYPE => 'application/x-www-form-urlencoded',
        REMOTE_ADDR    => '203.0.113.9', HTTPS => 'on', HTTP_HOST => 'example.org',
    );
    delete $ENV{LAZYSITE_USERS_TOOL};
    my $r = run_child( [ $^X, "$pkg/lazysite-auth.pl" ], stdin => $body, stderr => 'pipe' );
    $ERR = $r->{err} // '';
    return $r->{out} // '';
}

sub audit { return slurp("$_[0]/lazysite/logs/audit.log") }

# --- the package layout: forgot, then claim -------------------------------
{
    my ( $d, $pkg ) = package_tree();
    site($d);
    my $out = auth_cgi( $pkg, $d, 'forgot', 'identifier=human' );
    like( $out, qr{Location:[^\n]*/login\?reset=1}, 'forgot: the visitor is sent to the generic reset page' );
    my @mail = grep { length } split /\n=====\n/, slurp("$d/mailbox");
    is( scalar @mail, 1, 'forgot: one mail went out (the tool beside the script was found)' );
    my ($claim) = ( $mail[0] // '' ) =~ m{/claim\?u=human&c=(\w+)};
    ok( defined $claim, '...and it carries the claim link' ) or diag $mail[0];
    ok( users_api( $d, { action => 'settings-get', username => 'human' } )->{settings}{claim_pending},
        '...a claim was issued' );
    like( audit($d), qr/forgot[^\n]*\| ok \|[^\n]*reset link emailed/, '...and the trail says so' );

    $claim //= 'missing';
    my $body = "username=human&claim=$claim&password=a-new-long-password";
    my $first = auth_cgi( $pkg, $d, 'claim', $body );
    like( $first, qr{Location:[^\n]*/login\?claimed=1}, 'claim: redeemed' );
    my $second = auth_cgi( $pkg, $d, 'claim', $body );
    like( $second, qr{Location:[^\n]*/claim\?u=human&error=1}, 'claim: the second use is refused' );
    unlike( audit($d), qr/account tool/, 'a refused claim with the tool present says nothing of the tool' );
}

# --- the same tree, the other surfaces' lookup ----------------------------
{
    my ( $d, $pkg ) = package_tree();
    my $want = "$pkg/tools/lazysite-users.pl";
    require Lazysite::Paths;
    local %ENV = %ENV;
    delete $ENV{LAZYSITE_USERS_TOOL};
    for my $cgi (qw(lazysite-auth.pl lazysite-oauth.pl lazysite-mcp.pl lazysite-manager-api.pl)) {
        is( Lazysite::Paths::find_users_tool( $d, "$pkg/$cgi" ), $want, "$cgi: the tool beside it is found" );
    }

    # A symlinked cgi-bin entry resolves to the real directory's tools/.
    make_path("$d/../cgi-bin");
    symlink( "$pkg/lazysite-oauth.pl", "$d/../cgi-bin/lazysite-oauth.pl" ) or die $!;
    is( Lazysite::Paths::find_users_tool( $d, "$d/../cgi-bin/lazysite-oauth.pl" ),
        $want, 'a symlinked cgi-bin entry finds the tool beside the real script' );

    # The manager API's module asks the same rule, with the CGI's $0.
    require Lazysite::Manager::Common;
    {
        no warnings 'once';
        local $Lazysite::Manager::Common::DOCROOT = $d;
        local $0 = "$pkg/lazysite-manager-api.pl";
        is( Lazysite::Manager::Common::_users_tool_path(), $want, 'Manager::Common finds the tool beside the CGI' );
    }

    # Where the tool is under the docroot's parent only (install.pl), it is still found.
    my ( $d2, $pkg2 ) = package_tree( no_tool => 1 );
    make_path("$d2/../tools");
    copy( "$root/tools/lazysite-users.pl", "$d2/../tools/lazysite-users.pl" ) or die $!;
    is( Lazysite::Paths::find_users_tool( $d2, "$pkg2/lazysite-auth.pl" ),
        "$d2/../tools/lazysite-users.pl", 'the docroot\'s ../tools is still the last resort' );

    # No candidate depends on the working directory: a script named without a
    # directory, or one whose real path cannot be read, adds no "./tools".
    for my $s ( 'lazysite-auth.pl', './lazysite-auth.pl', 'cgi-bin/lazysite-auth.pl', '/nonexistent/dir/lazysite-auth.pl' ) {
        my @rel = grep { !m{\A/} } Lazysite::Paths::users_tool_candidates( $d, $s );
        is( "@rel", '', "script '$s': every candidate is an absolute path" );
    }
    is( scalar( grep { m{\A/nonexistent/dir/tools/} } Lazysite::Paths::users_tool_candidates( $d, '/nonexistent/dir/lazysite-auth.pl' ) ),
        1, 'an absolute script path whose folder cannot be read still gives its own tools/' );

    # The environment variable still wins.
    local $ENV{LAZYSITE_USERS_TOOL} = "$root/tools/lazysite-users.pl";
    is( Lazysite::Paths::find_users_tool( $d, "$pkg/lazysite-auth.pl" ),
        "$root/tools/lazysite-users.pl", 'LAZYSITE_USERS_TOOL wins' );
}

# --- the tool cannot be found: the visitor's answer, the operator's trail ---
{
    my ( $d, $pkg ) = package_tree( no_tool => 1 );
    site($d);
    my $good = auth_cgi( package_tree_with_tool(), $d, 'forgot', 'identifier=nobody' );
    unlink "$d/mailbox";
    my $out = auth_cgi( $pkg, $d, 'forgot', 'identifier=human' );
    is( $out, $good, 'forgot: the visitor gets the answer a working site gives' );
    ok( !-e "$d/mailbox", '...and no mail went' );
    my ($line) = grep {/account tool not found/} split /\n/, $ERR;
    $line //= '';
    like( $line, qr/\[ERROR\]/, 'the log has one line saying the account tool was not found' );
    like( $line, qr/tried=[^\n]*\Q$pkg\E\/tools\/lazysite-users\.pl/, '...naming the candidates it tried, the one beside the script first' );
    like( $line, qr/action=claim-create/, '...and what it was asked' );
    unlike( $ERR, qr/human\@example\.org|pw-long/, '...and no address or secret' );
    like( audit($d), qr/forgot[^\n]*\| fail \|[^\n]*reset link not issued - the account tool was not found/,
        'the trail has a fail row with a fixed reason' );
    unlike( audit($d), qr/human\@example\.org/, '...carrying no address' );

    my $claim = auth_cgi( $pkg, $d, 'claim', 'username=human&claim=abc123&password=a-new-long-password' );
    like( $claim, qr{Location:[^\n]*/claim\?u=human&error=1}, 'claim: answers as before' );
    like( audit($d), qr/claim-redeem[^\n]*\| fail \|[^\n]*the account tool was not found/,
        '...and the trail says the tool was not found' );
}

sub package_tree_with_tool { my ( undef, $p ) = package_tree(); return $p }

done_testing;
