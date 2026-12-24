#!/usr/bin/perl
# SM1659: A RESET ASKED FOR AN ACCOUNT WITH NO EMAIL ADDRESS IS TOLD TO THE OPERATOR.
#
# _forgot_dispatch returned silently for an account that has no address, so the
# member saw "a link has been sent", nothing came, and the operator learned of it
# from nowhere. The visitor's answer must stay the unknown account's, byte for
# byte; the log and the audit trail now name the account and say no reset could be
# sent; `lazysite check` counts the accounts that can neither sign in nor reset.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root env_passthrough run_child site_tempdir);

my $root   = repo_root();
my $auth   = "$root/lazysite-auth.pl";
my $utl    = "$root/tools/lazysite-users.pl";
my $check  = "$root/tools/lazysite-check.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $auth ) unless -f $auth;

sub users_api {
    my ( $d, $p ) = @_;
    return decode_json( run_child( [ $^X, $utl, '--api', '--docroot', $d ],
            stdin => encode_json($p), stderr => 'discard' )->{out} );
}

sub forgot {
    my ( $d, $ident ) = @_;
    my $body = "identifier=$ident";
    local %ENV = (
        env_passthrough(),
        DOCUMENT_ROOT => $d, REQUEST_METHOD => 'POST', QUERY_STRING => 'action=forgot',
        CONTENT_LENGTH => length($body), CONTENT_TYPE => 'application/x-www-form-urlencoded',
        REMOTE_ADDR => '127.0.0.1', HTTPS => 'on', HTTP_HOST => 'example.org',
        LAZYSITE_USERS_TOOL => $utl,
    );
    my $r = run_child( [ $^X, $auth ], stdin => $body, stderr => 'pipe' );
    return ( $r->{out} // '', $r->{err} // '' );
}

sub slurp { open my $fh, '<:raw', $_[0] or return ''; local $/; my $t = <$fh>; close $fh; return $t }

sub build {
    my ($smtp) = @_;
    my $d = site_tempdir();
    make_path("$d/lazysite/auth");
    make_path("$d/lazysite/forms");
    make_path("$d/lazysite/logs");
    make_path("$d/lazysite/cache");
    make_path("$d/lazysite/manager");
    open my $cf, '>', "$d/lazysite/lazysite.conf" or die $!;
    print {$cf} "site_name: T\n";
    close $cf;
    if ($smtp) {
        open my $sc, '>', "$d/lazysite/forms/smtp.conf" or die $!;
        print {$sc} "method: sendmail\nsendmail_path: /nonexistent/sendmail\n";
        close $sc;
    }
    users_api( $d, { action => 'add', username => 'human', password => 'pw-long-enough' } );
    users_api( $d, { action => 'settings-set', username => 'human', key => 'email', value => 'human@example.org' } );
    open my $uf, '>>', "$d/lazysite/auth/users" or die $!;
    print {$uf} "noemail:\nanother:\n";
    close $uf;
    return $d;
}

for my $smtp ( 1, 0 ) {
    subtest( ( $smtp ? 'with' : 'without' ) . ' SMTP' => sub {
        my $d = build($smtp);
        my ( $unknown, $unknown_err ) = forgot( $d, 'ghost' );
        my ( $noemail, $noemail_err ) = forgot( $d, 'noemail' );
        like( $unknown, qr{Location:[^\n]*/login\?reset=1}, 'an unknown account: the generic answer' )
            or TestHelper::cannot_run('the baseline answer changed; the comparison would be vacuous');
        is( $noemail, $unknown, 'an account with no email: the whole answer is the unknown account\'s' );

        unlike( $unknown_err, qr/no email address/, 'an unknown account: nothing is logged about an address' );
        like( $noemail_err, qr/\[noemail\].*no reset sent, the account has no email address/,
            'the log names the account and says no reset was sent' );
        my $audit = slurp("$d/lazysite/logs/audit.log");
        like( $audit, qr/forgot.*fail.*noemail|noemail.*forgot.*fail/s,
            'the audit trail has a failed forgot row for the account' );
        like( $audit, qr/no reset could be sent - the account has no email address/, 'and says why' );
        unlike( $audit, qr/ghost/, 'the unknown account leaves no audit row' );

        my ( $email_out, $email_err ) = forgot( $d, 'human@example.org' );
        unlike( $email_err, qr/no email address/, 'an account with an address is not reported' );
    } );
}

# --- the check's count --------------------------------------------------------
my $c = build(1);
users_api( $c, { action => 'account-disable', username => 'another' } );
my $out = qx($^X \Q$check\E --docroot \Q$c\E 2>&1);
like( $out, qr/1 account has no password and no email address \(noemail\)/,
    'check counts the active account with neither (a disabled one is not counted)' ) or diag $out;
my $none = build(1);
open my $uf, '>', "$none/lazysite/auth/users" or die $!;
print {$uf} "human:\$x\n";
close $uf;
my $ok = qx($^X \Q$check\E --docroot \Q$none\E 2>&1);
like( $ok, qr/every active account has a password or an email address/, 'and says so when there is none' );
unlike( $ok, qr/no password and no email address/, 'with no count' );

done_testing();
