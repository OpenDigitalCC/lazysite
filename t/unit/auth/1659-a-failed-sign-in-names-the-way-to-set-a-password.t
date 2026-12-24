#!/usr/bin/perl
# SM1659: THE SIGN-IN PAGE'S ERROR NAMES THE WAY TO SET A PASSWORD.
#
# A site that imported its members without passwords answers a remote sign-in of
# such an account exactly as it answers a wrong password (?error=1, SM798), and the
# starter page said only "Invalid username or password." The text now says the
# username and password did not match and, where the page offers "Forgot password?",
# that a person who has not set a password on the site sets one with it.
#
# Two halves. (1) The ANSWERS: a wrong password, an unknown account, an account
# with no password and a disabled one come out of the real auth script byte for
# byte alike, so the one text reveals nothing. (2) The PAGE: the shared text is
# there with the link and the hint, and without the link there is no hint.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use File::Path qw(make_path);
use File::Copy qw(copy);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root env_passthrough site_tempdir run_child run_processor);

my $root = repo_root();
my $auth = "$root/lazysite-auth.pl";
my $utl  = "$root/tools/lazysite-users.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $auth ) unless -f $auth;

sub users_api {
    my ( $docroot, $payload ) = @_;
    return decode_json( run_child( [ $^X, $utl, '--api', '--docroot', $docroot ],
            stdin => encode_json($payload), stderr => 'inherit' )->{out} );
}

sub put {
    my ( $f, $t ) = @_;
    open my $fh, '>', $f or die "$f: $!";
    print {$fh} $t;
    close $fh;
}

sub login {
    my (%o) = @_;
    my $body = "username=$o{username}&password=" . ( $o{password} // '' ) . "&next=/";
    local %ENV = (
        env_passthrough(),
        DOCUMENT_ROOT  => $o{docroot},
        REQUEST_METHOD => 'POST',
        QUERY_STRING   => 'action=login',
        CONTENT_LENGTH => length($body),
        CONTENT_TYPE   => 'application/x-www-form-urlencoded',
        REMOTE_ADDR    => '203.0.113.9',
        HTTPS          => '',
    );
    return run_child( [ $^X, $auth ], stdin => $body )->{out} // '';
}

my $d = site_tempdir();
make_path("$d/lazysite/auth");
put( "$d/lazysite/lazysite.conf", "site_name: T\n" );
users_api( $d, { action => 'add', username => 'admin',  password => 'pw-long-enough' } );
users_api( $d, { action => 'add', username => 'hasapw', password => 'realpw-long-enough' } );
users_api( $d, { action => 'add', username => 'gone',   password => 'gonepw-long-enough' } );
users_api( $d, { action => 'account-disable', username => 'gone' } );
open my $uf, '>>', "$d/lazysite/auth/users" or die $!;
print {$uf} "nopw:\n";
close $uf;

# --- (1) the answers ----------------------------------------------------------
my $wrong   = login( docroot => $d, username => 'hasapw', password => 'notit-long-enough' );
my $unknown = login( docroot => $d, username => 'ghost',  password => 'anything-long-enough' );
my $nopw    = login( docroot => $d, username => 'nopw',   password => '' );
my $off     = login( docroot => $d, username => 'gone',   password => 'gonepw-long-enough' );

like( $wrong, qr/\?error=1/, 'a wrong password is refused with ?error=1' )
    or TestHelper::cannot_run('the baseline refusal changed; the comparison below would be vacuous');
is( $unknown, $wrong, 'an unknown account: the whole answer is the wrong password\'s' );
is( $nopw,    $wrong, 'an account with no password: the whole answer is the wrong password\'s' );
is( $off,     $wrong, 'a disabled account: the whole answer is the wrong password\'s' );

# --- (2) the page ------------------------------------------------------------
my $site = site_tempdir();
make_path("$site/lazysite/forms");
put( "$site/lazysite/lazysite.conf", "site_name: Test\n" );
put( "$site/404.md", "---\ntitle: NF\n---\nNF.\n" );
copy( "$root/starter/lazysite/templates/system/login.md", "$site/login.md" ) or die $!;

sub page { return run_processor( $site, '/login', QUERY_STRING => 'error=1' ) }

my $nomail = page();
like( $nomail, qr/That username and password did not match\./, 'the text says they did not match' )
    or diag $nomail;
unlike( $nomail, qr/Invalid username or password/, 'the old text is gone' );
unlike( $nomail, qr/Forgot password/, 'no mail: the page offers no Forgot password link...' );
unlike( $nomail, qr/set a password on this site/, '...and the error names no route that is not there' );

put( "$site/lazysite/forms/smtp.conf", "host: mail.example\n" );
put( "$site/lazysite/lazysite.conf",   "site_name: Test\nextensions:\n  - extensions/form-smtp.pl\n" );
my $mail = page();
like( $mail, qr/That username and password did not match\./, 'with mail: the same first sentence' );
like( $mail, qr/If you have not set a password on this site yet, use &quot;Forgot password\?&quot; to set one\.|If you have not set a password on this site yet, use "Forgot password\?" to set one\./,
    'with mail: the hint names Forgot password' );
like( $mail, qr{href="/forgot"}, 'and the page does offer that link' );

# Every error value OTHER than the six the page names shows the one text. Those
# six keep their own texts, unchanged from main (the strings below are main's
# page's, checked against `git show main:` when this was written).
sub error_para {
    my ($value) = @_;
    my $page = run_processor( $site, '/login', QUERY_STRING => "error=$value" );
    my ($p) = $page =~ m{(<p class="auth-error">.*?</p>)}s;
    return $p;
}
my ($shared) = $mail =~ m{(<p class="auth-error">.*?</p>)}s;
for my $v ( 'rate', '2', 'nonsense' ) {
    is( error_para($v), $shared, "error=$v shows the one text" );
}
is( error_para(''), undef, 'an empty error value shows no error text (as on main)' );

my %named = (
    mfa => '<p class="auth-error">Enter your two-factor code to finish signing in.</p>',
    unavailable =>
        '<p class="auth-error">Sign-in is unavailable: the site cannot read its account records. This is a fault on the server, not your password. The site operator can see the cause in the site log.</p>',
    address => '<p class="auth-error">Sign-in is not available from your address.</p>',
    'passkey-only' =>
        '<p class="auth-error">Your account signs in with a passkey. Use "Sign in with a passkey" below.</p>',
    passkey => '<p class="auth-error">That passkey was not accepted. Try again, or sign in another way.</p>',
    'passkey-unavailable' =>
        '<p class="auth-error">This site cannot check passkeys at the moment (a library is missing on the server). Sign in another way.</p>',
);
for my $v ( sort keys %named ) {
    my $got = error_para($v) // '';
    $got =~ s/&quot;/"/g;
    is( $got, $named{$v}, "error=$v keeps its own text, as on main" );
}

done_testing();
