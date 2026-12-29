#!/usr/bin/perl
# SM1535 (ruling 342): THE FORM HANDLER'S EMAIL-ADDRESS CHECK, end to end.
#
# The real extensions/form-handler.pl, run as a CGI child against a stand-in DNS
# server and a stand-in SMTP server on 127.0.0.1 (t/lib/EmailCheckStandIn.pm; the
# child's two seams are set by PERL5OPT=-MEmailCheckStandIn::Inject). No real
# network is used. What it holds:
#
#   - a form that sets `email_check` refuses an address that cannot receive mail,
#     in ONE sentence that says nothing about the probe, and stores nothing;
#   - an address the check could not judge is ACCEPTED and stored with
#     `_email_unverified` holding the reason, which a visitor cannot forge;
#   - `off` and a missing key make NO lookup, and neither does a submission the
#     honeypot, the rate limit or the quarantine has already dealt with;
#   - only a field the form declares as type `email`, and only one that holds a
#     value, is looked up;
#   - MAIL FROM is the address the site's notify mail goes out as (smtp.conf);
#   - without Net::DNS the submission is accepted unverified, one ERROR logged.
use strict;
use warnings;
use Test::More;
use JSON::PP    qw(decode_json encode_json);
use Digest::SHA qw(hmac_sha256_hex);
use File::Path  qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir run_child);

plan skip_all => 'Net::DNS is not installed' unless eval { require Net::DNS; 1 };
use EmailCheckStandIn;

my $root    = repo_root();
my $handler = "$root/extensions/form-handler.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $handler ) unless -f $handler;

my $d = site_tempdir();
make_path( "$d/lazysite/forms", "$d/subs" );
my $SECRET = 'test-secret-1234567890';
sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

spit( "$d/lazysite/forms/.secret", "$SECRET\n" );
spit( "$d/lazysite/forms/handlers.conf",
    "handlers:\n  - id: jsonl\n    type: file\n    name: Local\n    path: $d/subs\n" );
spit( "$d/lazysite/lazysite.conf", "site_name: T\nsite_url: https://www.example.com\n" );
spit( "$d/lazysite/forms/smtp.conf", "method: sendmail\nfrom: office\@example.com\n" );
# What the render derives from the page: `email` is declared an email field.
spit( "$d/lazysite/forms/contact.rules", encode_json( { version => 1, form => 'contact', fields => [
            { name => 'name',    required => 1 },
            { name => 'email',   type => 'email' },
            { name => 'message', textarea => 1 },
] } ) );

my %zone = (
    'mx1.test'      => { A  => ['127.0.0.1'] },
    'ok.test'       => { MX => [ [ 10, 'mx1.test' ] ] },
    'catchall.test' => { MX => [ [ 10, 'mx1.test' ] ] },
    'nullmx.test'   => { MX => [ [ 0, '.' ] ] },
    'servfail.test' => { rcode => 'SERVFAIL' },
);
my $dns  = EmailCheckStandIn::start_dns( \%zone );
my $smtp = EmailCheckStandIn::start_smtp( EmailCheckStandIn::default_rule() );

sub conf { spit( "$d/lazysite/forms/contact.conf", "targets:\n  - handler: jsonl\n" . ( $_[0] // '' ) ) }

my $BOUNDARY = 'Sbnd1535';
my $ip       = 0;

# Posts one submission as a CGI child. Returns ( the JSON answer, the stored row or
# undef, the child's stderr ). %o: hp, ts_offset, ip, perl5opt.
sub submit {
    my ( $fields, %o ) = @_;
    unlink "$d/subs/contact.jsonl";
    my $ts   = time() - 10;
    my $body = '';
    for my $pair ( [ '_form', 'contact' ], [ '_ts', $ts ], [ '_tk', TestHelper::bound_form_token( $SECRET, $ts, 'contact', '' ) ],
        [ '_hp', $o{hp} // '' ], map { [ $_, $fields->{$_} ] } sort keys %{$fields} )
    {
        $body .= "--$BOUNDARY\r\nContent-Disposition: form-data; name=\"$pair->[0]\"\r\n\r\n$pair->[1]\r\n";
    }
    $body .= "--$BOUNDARY--\r\n";
    $ip++;
    local $ENV{REQUEST_METHOD} = 'POST';
    local $ENV{CONTENT_TYPE}   = "multipart/form-data; boundary=$BOUNDARY";
    local $ENV{CONTENT_LENGTH} = length $body;
    TestHelper::list_form_handler($d);    # SM1673: the handler is on when it is listed
    local $ENV{DOCUMENT_ROOT}  = $d;
    local $ENV{REMOTE_ADDR}    = $o{ip} // "203.0.113.$ip";
    local $ENV{HTTP_HOST}      = 'www.example.com';
    local $ENV{HTTP_ACCEPT}    = 'application/json';
    local $ENV{EMAILCHECK_TEST_DNS_PORT}  = $dns->port;
    local $ENV{EMAILCHECK_TEST_SMTP_PORT} = $smtp->port;
    local $ENV{PERL5OPT} = $o{perl5opt} // "-I$root/lib -I$root/t/lib -MEmailCheckStandIn::Inject";
    my $r = run_child( [ $^X, $handler ], stdin => $body );
    ( my $json = $r->{out} ) =~ s/\A.*?\r?\n\r?\n//s;
    my $answer = eval { decode_json($json) } || { raw => $r->{out} };
    my $row;
    if ( open my $fh, '<', "$d/subs/contact.jsonl" ) {
        my @l = <$fh>;
        close $fh;
        $row = decode_json( $l[-1] ) if @l;
    }
    return ( $answer, $row, $r->{err} );
}

# Forget what was asked, and the cache (and so the per-address cap) the checks kept.
sub quiet { $dns->forget; $smtp->forget; unlink glob("$d/lazysite/cache/email-check/*") }

my %GOOD = ( name => 'Ada Lovelace', message => 'Could you send me a quote for twelve units?' );

# --- the refusal --------------------------------------------------------------
subtest 'a mailbox that does not exist is refused, and the visitor is told one thing' => sub {
    conf("email_check: mailbox\n");
    quiet();
    my ( $a, $row ) = submit( { %GOOD, email => 'nobody@ok.test' } );
    is( $a->{ok}, 0, 'refused' ) or diag explain $a;
    is( $a->{error}, 'That email address cannot receive mail. Please check it.', 'in the one sentence' );
    unlike( $a->{error}, qr/DNS|MX|SMTP|550|mail server|probe|lookup/i, 'nothing about the probe' );
    ok( !$row, 'nothing was stored' );
    cmp_ok( $smtp->count(qr/RCPT TO:<nobody\@ok\.test>/), '==', 1, 'the mail server was asked' );
};

subtest 'the domain level refuses a domain that cannot take mail' => sub {
    conf("email_check: domain\n");
    for my $case ( [ 'a@nosuch.test' => 'a domain that does not exist' ], [ 'a@nullmx.test' => 'a null MX' ] ) {
        quiet();
        my ( $a, $row ) = submit( { %GOOD, email => $case->[0] } );
        is( $a->{error}, 'That email address cannot receive mail. Please check it.', "refused: $case->[1]" );
        ok( !$row, '...and not stored' );
        is( $smtp->count, 0, '...the domain level never asks a mail server' );
    }
};

# --- accepted ---------------------------------------------------------------------
subtest 'a good address is stored, with no flag, from the site\'s sender' => sub {
    conf("email_check: mailbox\n");
    quiet();
    my ( $a, $row ) = submit( { %GOOD, email => 'alice@ok.test' } );
    is( $a->{ok}, 1, 'accepted' ) or diag explain $a;
    ok( $row, 'stored' );
    ok( !exists $row->{_email_unverified}, 'with no unverified flag' );
    ok( scalar( grep { /\AEHLO\z|\A\S+ EHLO www\.example\.com\z/ } $smtp->lines ), 'EHLO gave the site\'s domain' );
    ok( scalar( grep { /MAIL FROM:<office\@example\.com>/ } $smtp->lines ),
        'MAIL FROM is the address the notify mail uses (smtp.conf from)' ) or diag explain [ $smtp->lines ];
    is( scalar( grep { /\bDATA\b/ } $smtp->lines ), 0, 'DATA was never sent' );
};

subtest 'an address the check could not judge is accepted, flagged with the reason' => sub {
    conf("email_check: domain\n");
    quiet();
    my ( $a, $row ) = submit( { %GOOD, email => 'a@servfail.test' } );
    is( $a->{ok}, 1, 'accepted' ) or diag explain $a;
    is( $row->{_email_unverified}, 'servfail', 'stored with _email_unverified = servfail' );

    conf("email_check: mailbox\n");
    ( $a, $row ) = submit( { %GOOD, email => 'whoever@catchall.test' } );
    ok( $row && !exists $row->{_email_unverified}, 'a server that says yes to anyone: one RCPT, a 250, verified (ruling 350)' );
    ( $a, $row ) = submit( { %GOOD, email => 'greylist@ok.test' } );
    is( $row->{_email_unverified}, 'temporary', 'a 450: temporary' );
};

subtest 'a visitor cannot send the flag' => sub {
    conf("email_check: domain\n");
    my ( $a, $row ) = submit( { %GOOD, email => 'a@ok.test', _email_unverified => 'timeout' } );
    ok( $row, 'stored' );
    ok( !exists $row->{_email_unverified}, 'the posted _email_unverified is not kept' );
};

# --- the order, and off ----------------------------------------------------------
subtest 'off, and a missing key, make no lookup' => sub {
    for my $c ( [ "email_check: off\n" => 'off' ], [ '' => 'a missing key' ] ) {
        conf( $c->[0] );
        quiet();
        my ( $a, $row ) = submit( { %GOOD, email => 'nobody@nosuch.test' } );
        is( $a->{ok}, 1, "$c->[1]: an address that would be refused is accepted" );
        ok( $row && !exists $row->{_email_unverified}, '...with no flag' );
        is( $dns->count, 0, '...and no DNS query was made' );
        is( $smtp->count, 0, '...and no connection' );
    }
};

subtest 'a spelling the form does not know is read as off, and said' => sub {
    conf("email_check: mailbx\n");
    quiet();
    my ( $a, $row, $err ) = submit( { %GOOD, email => 'nobody@nosuch.test' } );
    is( $a->{ok}, 1, 'accepted' );
    is( $dns->count, 0, 'no lookup' );
    like( $err, qr/WARN.*email_check: 'mailbx' is not domain, mailbox or off/, 'and the log says the form checks nothing' );
};

subtest 'the check runs after the honeypot, the rate limit and the spam checks' => sub {
    conf("email_check: mailbox\nrate_limit: 1\nspam_keywords: viagra\n");
    quiet();
    my ( $a, $row ) = submit( { %GOOD, email => 'alice@ok.test' }, hp => 'bot' );
    is( $a->{ok}, 0, 'the honeypot refused it' );
    is( $dns->count, 0, '...before any lookup' );

    ( $a, $row ) = submit( { %GOOD, email => 'alice@ok.test' }, ip => '198.51.100.7' );
    is( $a->{ok}, 1, 'the first post from an address is accepted' ) or diag explain $a;
    my $queries = $dns->count;
    cmp_ok( $queries, '>', 0, '...and was looked up' );
    ( $a, $row ) = submit( { %GOOD, email => 'bob@ok.test' }, ip => '198.51.100.7' );
    like( $a->{error} // '', qr/Too many submissions/, 'the second is refused by the rate limit' );
    is( $dns->count, $queries, '...with no lookup for it' );

    ( $a, $row ) = submit( { %GOOD, message => 'cheap viagra here', email => 'carol@ok.test' } );
    is( $a->{ok}, 1, 'a submission the spam check quarantines is stored' );
    ok( $row && $row->{_quarantined}, '...quarantined' );
    is( $dns->count, $queries, '...and its address was not looked up' );
};

subtest 'only a declared email field that holds a value is looked up' => sub {
    conf("email_check: domain\n");
    quiet();
    my ( $a, $row ) = submit( { %GOOD, email => '' } );
    is( $a->{ok}, 1, 'an empty email field is accepted' );
    is( $dns->count, 0, '...and not looked up' );

    # `reply_to` looks like an address and is not declared one.
    ( $a, $row ) = submit( { %GOOD, email => 'a@ok.test', reply_to => 'x@nosuch.test' } );
    is( $a->{ok}, 1, 'an address-shaped field the form does not declare is accepted' );
    is( $dns->count(qr/nosuch/), 0, '...and not looked up' );
};

# --- no resolver ------------------------------------------------------------------
subtest 'without Net::DNS the submission is accepted unverified, and an ERROR is logged' => sub {
    conf("email_check: domain\n");
    quiet();
    my ( $a, $row, $err ) = submit( { %GOOD, email => 'nobody@nosuch.test' },
        perl5opt => "-I$root/lib -I$root/t/lib -MEmailCheckStandIn::NoDns -MEmailCheckStandIn::Inject" );
    is( $a->{ok}, 1, 'accepted' ) or diag explain $a;
    is( $row->{_email_unverified}, 'no-resolver', 'stored with _email_unverified = no-resolver' );
    like( $err, qr/ERROR.*Net::DNS.*libnet-dns-perl/, 'an ERROR names the module and the package' );
    is( $dns->count, 0, 'and nothing was asked' );
};

done_testing;
