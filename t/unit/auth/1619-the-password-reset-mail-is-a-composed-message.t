#!/usr/bin/perl
# SM1619: THE PASSWORD RESET MAIL IS A COMPOSED MESSAGE, SENT THROUGH THE SITE'S
# ONE MAIL PATH.
#
# /forgot piped the reset to the Form SMTP extension as a form submission: the
# subject was the prefix `Set your password - ` with nothing after the dash, the
# body was headed "Form submission" with the text under `message:`, and it ended
# with `Submitted:` and the requester's address. It now goes through
# Lazysite::Notify::send_mail, as the account import's claim mail does: a subject
# that names the site, the text and the link, and the extension-enabled check and
# the hourly bound (mail.per_hour) that path carries. When the path refuses, the
# refusal is logged and audited, and the visitor's answer is the one a sent mail
# gets - it never says whether an account exists or whether mail went.
#
# The transport is a fake sendmail that keeps each message; nothing leaves the
# host.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root env_passthrough run_child site_tempdir);

my $root = repo_root();
my $auth = "$root/lazysite-auth.pl";
my $utl  = "$root/tools/lazysite-users.pl";

sub users_api {
    my ( $d, $p ) = @_;
    return decode_json( run_child( [ $^X, $utl, '--api', '--docroot', $d ],
            stdin => encode_json($p), stderr => 'discard' )->{out} );
}

our $ERR = '';    # the CGI's stderr from the last call

sub forgot {
    my ( $d, $ident ) = @_;
    my $body = "identifier=$ident";
    local %ENV = (
        env_passthrough(),
        DOCUMENT_ROOT  => $d, REQUEST_METHOD => 'POST', QUERY_STRING => 'action=forgot',
        CONTENT_LENGTH => length($body), CONTENT_TYPE => 'application/x-www-form-urlencoded',
        REMOTE_ADDR    => '203.0.113.9', HTTPS => 'on', HTTP_HOST => 'example.org',
        LAZYSITE_USERS_TOOL => $utl,
    );
    my $r = run_child( [ $^X, $auth ], stdin => $body, stderr => 'pipe' );
    $ERR = $r->{err} // '';
    return $r->{out} // '';
}

sub slurp { open my $fh, '<:raw', $_[0] or return ''; local $/; my $t = <$fh>; close $fh; return $t }

sub put {
    my ( $f, $t ) = @_;
    open my $fh, '>', $f or die "$f: $!";
    print {$fh} $t;
    close $fh;
}

# A site with the Form SMTP extension, a fake sendmail that keeps each message
# (and refuses one recipient), and one account with an address.
sub build {
    my (%o) = @_;
    my $d = site_tempdir();
    mkdir "$d/lazysite";
    mkdir "$d/lazysite/auth";
    mkdir "$d/lazysite/forms";
    mkdir "$d/lazysite/logs";
    put( "$d/lazysite/lazysite.conf",
        "site_name: Example Club\n" . ( $o{off} ? '' : "extensions:\n  - extensions/form-smtp.pl\n" ) );
    put( "$d/fake-sendmail",
        "#!$^X\nmy \$m = do { local \$/; <STDIN> };\n"
            . "if (\$m =~ /^To: bounce\\\@/m) { print STDERR 'bounce\@example.org: Recipient address rejected'; exit 1 }\n"
            . "open my \$fh, '>>', '$d/mailbox' or die;\nprint {\$fh} \$m, \"\\n=====\\n\";\n" );
    chmod 0755, "$d/fake-sendmail";
    put( "$d/lazysite/forms/smtp.conf", "method: sendmail\nsendmail_path: $d/fake-sendmail\nfrom: site\@example.org\n" );
    put( "$d/lazysite/notify.conf", "mail.per_hour: $o{per_hour}\n" ) if defined $o{per_hour};
    users_api( $d, { action => 'add', username => 'human', password => 'pw-long-enough' } );
    users_api( $d, { action => 'settings-set', username => 'human', key => 'email', value => $o{email} // 'human@example.org' } );
    return $d;
}

sub mails { return grep { length } split /\n=====\n/, slurp("$_[0]/mailbox") }
sub audit { return slurp("$_[0]/lazysite/logs/audit.log") }

# --- the mail that goes -------------------------------------------------
my $sent_answer;
{
    my $d = build();
    $sent_answer = forgot( $d, 'human' );
    like( $sent_answer, qr{Location:[^\n]*/login\?reset=1}, 'the visitor is sent to the generic reset page' );
    my @m = mails($d);
    is( scalar @m, 1, 'one message went to the transport' );
    my $m = $m[0] // '';
    like( $m, qr/^To: human\@example\.org$/m,                           'to the account\'s address' );
    like( $m, qr/^Subject: Set your password for Example Club\s*$/m,    'the subject names the site' );
    unlike( $m, qr/^Subject:[^\n]*-\s*$/m,                              '...and does not end in a bare dash' );
    like( $m, qr{https://example\.org/claim\?u=human&c=\w+},            'the claim link is in the body' );
    like( $m, qr/one-time link \(it expires in 24 hours\)/, '...with the text round it' );
    unlike( $m, qr/Form submission/,                                    'no form heading' );
    unlike( $m, qr/Submitted:/,                                         'no Submitted: line' );
    unlike( $m, qr/^\s*message:/m,                                      'no message: label' );
    unlike( $m, qr/203\.0\.113\.9|\bIP:/,                               'no requester address' );
    ok( users_api( $d, { action => 'settings-get', username => 'human' } )->{settings}{claim_pending}, 'the one-time claim was minted' );
    like( audit($d), qr/forgot[^\n]*\| ok \|[^\n]*reset link emailed/, 'the trail says the link went' );
}

# --- the path refuses: the answer does not change ------------------------
{
    my $d      = build( off => 1 );
    my $answer = forgot( $d, 'human' );
    is( $answer,                 $sent_answer, 'extension off: the visitor\'s answer is the one a sent mail gets' );
    is( scalar( my @n = mails($d) ), 0,           '...and nothing was sent' );
    like( audit($d), qr/forgot[^\n]*\| fail \|[^\n]*not mailed[^\n]*switched off/, '...and the refusal is audited' );
    unlike( audit($d), qr/human\@example\.org/, '...without the address (SM877)' );
}
{
    my $d = build( per_hour => 1 );
    my $first  = forgot( $d, 'human' );
    my $second = forgot( $d, 'human' );
    is( scalar( my @n = mails($d) ), 1, 'the hourly bound: one mail, the second refused' );
    is( $second, $first,        '...and the second answer is the first\'s' );
    is( $second, $sent_answer,  '...and the sent answer\'s' );
    like( audit($d), qr/forgot[^\n]*\| fail \|[^\n]*not mailed[^\n]*mail\.per_hour/, '...the refusal is audited, naming the setting' );
}
{
    my $d      = build( email => 'bounce@example.org' );
    my $answer = forgot( $d, 'human' );
    is( $answer, $sent_answer, 'the transport refuses it: the answer is unchanged' );
    like( audit($d), qr/forgot[^\n]*\| fail \|[^\n]*the mail server did not accept it/, '...and the failure is audited, in a fixed phrase' );
    unlike( audit($d), qr/bounce|Recipient/, '...no address and no server text in the audit row' );
    unlike( join( "\n", grep { /forgot-password/ } split /\n/, $ERR ), qr/bounce|Recipient/, "...nor in the log line this CGI writes" );
    like( $ERR, qr/forgot-password mail not sent[^\n]*the mail server did not accept it/, "...and that line carries the fixed phrase" );
}
{
    my $d = build();
    is( forgot( $d, 'nobody' ), $sent_answer, 'an unknown identifier gets the same answer' );
    is( scalar( my @n = mails($d) ), 0, '...and no mail was sent' );
}

done_testing;
