#!/usr/bin/perl
# SM761: A FORM CAN BE A CONFIRMED OPT-IN - THE CONFIRM LINK IS THE ONLY PATH TO THE PAYLOAD.
#
# Through the real form handler CGI and the Form SMTP extension, with a mock sendmail:
#
#   * a form whose conf names verify_field HOLDS the submission: nothing is stored, no
#     handler runs, and the address gets one minimal message with a link;
#   * the link GETs a page and changes nothing (a mail scanner fetches links); only the POST
#     the page sends confirms, once - a second use finds nothing;
#   * confirming runs the form's handlers on what was held, records the consent, and goes to
#     the form's verify_done path;
#   * an expired link delivers nothing and says so; the store keeps a hash, never the token;
#   * a quarantined submission is not held and mails nobody; a resubmission inside the
#     cooldown mails nothing more; the per-address cap holds; a bad address, a missing
#     site_url and a store that will not read all refuse and hold nothing;
#   * a confirmation whose handlers all refuse puts the hold back.
#
# Fails against the old code: verify_field is ignored, so the submission is stored at once and
# no message is sent.
use strict;
use warnings;
use Test::More;
use Digest::SHA qw(hmac_sha256_hex);
use File::Path  qw(make_path);
use JSON::PP    qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $EXTENSION = repo_root() . '/extensions/form-handler.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $EXTENSION ) unless -f $EXTENSION;

my $SECRET   = 'test-secret-761-abcdefghij';
my $BOUNDARY = 'Sbnd761';

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

sub site {
    my (%o) = @_;
    my $d = site_tempdir();
    make_path( "$d/lazysite/forms", "$d/lazysite/logs" );
    spit( "$d/lazysite/forms/.secret", "$SECRET\n" );
    spit( "$d/lazysite/lazysite.conf",
        "site_name: Bakery\n" . ( $o{no_site_url} ? '' : "site_url: https://bakery.example.org\n" )
            . "extensions:\n  - extensions/form-smtp.pl\n" );
    my $out  = "$d/mail.out";
    my $mock = "$d/sendmail";
    spit( $mock,
        "#!$^X\n"
            . 'open my $w, ">>:raw", "' . $out . '" or exit 1;' . "\n"
            . 'local $/; print {$w} "--MESSAGE--\n", <STDIN>; close $w;' . "\n" );
    chmod 0755, $mock;
    spit( "$d/lazysite/forms/smtp.conf", "method: sendmail\nsendmail_path: $mock\nfrom: web\@example.org\n" );
    spit( "$d/lazysite/forms/handlers.conf",
        "handlers:\n  - id: local-storage\n    type: file\n    name: Saved\n"
            . "    path: lazysite/forms/submissions\n" );
    spit( "$d/lazysite/forms/eval.conf",
        "targets:\n  - handler: local-storage\n" . ( $o{form} // "verify_field: email\n" ) );
    return ( $d, $out );
}

my $ip = 0;

sub cgi {
    my ( $d, %env ) = @_;
    TestHelper::list_form_handler($d);    # SM1673: the handler is on when it is listed
    local $ENV{DOCUMENT_ROOT} = $d;
    local @ENV{ keys %env } = values %env;
    return scalar qx($^X \Q$EXTENSION\E < \Q$d/post.bin\E 2>>\Q$d/stderr.log\E);
}

sub post {
    my ( $d, %fields ) = @_;
    $ip++;
    my $ts   = time() - 10;
    my $body = '';
    for my $pair ( [ '_form', 'eval' ], [ '_ts', $ts ], [ '_tk', TestHelper::bound_form_token( $SECRET, $ts, 'eval', '' ) ], [ '_hp', '' ],
        map { [ $_, $fields{$_} ] } sort keys %fields )
    {
        $body .= "--$BOUNDARY\r\nContent-Disposition: form-data; name=\"$pair->[0]\"\r\n\r\n$pair->[1]\r\n";
    }
    $body .= "--$BOUNDARY--\r\n";
    spit( "$d/post.bin", $body );
    return cgi( $d,
        REQUEST_METHOD => 'POST',
        CONTENT_TYPE   => "multipart/form-data; boundary=$BOUNDARY",
        CONTENT_LENGTH => length $body,
        HTTP_ACCEPT    => 'application/json',
        QUERY_STRING   => '',
        REMOTE_ADDR    => "10.0.61.$ip" );
}

sub click {
    my ( $d, $method, $token ) = @_;
    spit( "$d/post.bin", '' );
    return cgi( $d,
        REQUEST_METHOD => $method,
        QUERY_STRING   => "verify=$token",
        CONTENT_LENGTH => 0,
        CONTENT_TYPE   => 'application/x-www-form-urlencoded',
        REMOTE_ADDR    => '10.0.99.1' );
}

sub messages {
    my ($out) = @_;
    return [ grep { length } split /--MESSAGE--\n/, slurp($out) ];
}
sub token_in { my ($m) = @_; return ( $m // '' ) =~ /verify=([0-9a-f]{64})/ ? $1 : undef }
sub rows     { my ($d) = @_; return slurp("$d/lazysite/forms/submissions/eval.jsonl") }
sub log_of { my ($d) = @_; return slurp("$d/stderr.log") . slurp("$d/lazysite/logs/audit.log") }

my %GOOD = ( name => 'Ada', email => 'ada@example.net', message => 'PAYLOAD-TEXT please' );

subtest 'the submission is held, and only the link delivers it' => sub {
    my ( $d, $out ) = site( form => "verify_field: email\nverify_done: /thanks\n" );
    my $res = post( $d, %GOOD );
    like( $res, qr/"ok":1/, 'the visitor is told it worked' );
    like( $res, qr/sent a message to your email address/, '  in the "check your email" words' );
    is( rows($d), '', 'NOTHING is stored: the handlers did not run' );

    my $msgs = messages($out);
    is( scalar @$msgs, 1, 'one message went' );
    like( $msgs->[0], qr/^To: ada\@example\.net$/m, '  to the address typed' );
    like( $msgs->[0], qr{https://bakery\.example\.org/cgi-bin/form-handler\.pl\?verify=[0-9a-f]{64}},
        '  carrying the confirm link on the site\'s own address' );
    unlike( $msgs->[0], qr/PAYLOAD-TEXT|Ada/, '  and nothing the visitor typed' );
    my $token = token_in( $msgs->[0] );

    my $held = slurp("$d/lazysite/forms/verify.jsonl");
    like( $held, qr/"h":"[0-9a-f]{64}"/, 'the hold is in the store' );
    unlike( $held, qr/\Q$token\E/, '  by the token\'s hash - the store does not hold a working link' );

    my $page = click( $d, 'GET', $token );
    like( $page, qr/Status: 200/,         'GET shows a page' );
    like( $page, qr/<form method="post"/, '  asking to confirm' );
    is( rows($d), '', '  and delivers nothing: a scanner that fetches the link confirms nobody' );

    my $done = click( $d, 'POST', $token );
    like( $done, qr{Status: 303.*\nLocation: /thanks\r?\n}s, 'the POST confirms and goes to verify_done' );
    like( rows($d), qr/PAYLOAD-TEXT/, '  and now the handlers ran on what was held' );
    my $consent = slurp("$d/lazysite/forms/consent.jsonl");
    like( $consent, qr/"address":"ada\@example\.net"/, 'the consent record names the address' );
    like( $consent, qr/"form":"eval"/,                 '  the form' );
    like( $consent, qr/"t":\d+/,                       '  and the time of the click' );
    unlike( slurp("$d/lazysite/forms/verify.jsonl"), qr/"form":"eval"/, 'the hold is gone' );

    my $again = click( $d, 'POST', $token );
    like( $again, qr/Status: 400/, 'a second use of the link finds nothing' );
    my @n = rows($d) =~ /PAYLOAD-TEXT/g;
    is( scalar @n,                  1, '  and the payload was delivered once' );
    is( scalar @{ messages($out) }, 1, 'no further mail went' );
};

subtest 'an expired link delivers nothing and says so' => sub {
    my ( $d, $out ) = site( form => "verify_field: email\nverify_expired: /late\n" );
    post( $d, %GOOD );
    my $token = token_in( messages($out)->[0] );
    my $f     = "$d/lazysite/forms/verify.jsonl";
    my $e     = decode_json( slurp($f) );
    $e->{exp} = time() - 5;
    spit( $f, encode_json($e) . "\n" );

    my $page = click( $d, 'GET', $token );
    like( $page, qr/Status: 410/, 'GET says the link has expired' );
    my $res = click( $d, 'POST', $token );
    like( $res, qr{Status: 303.*\nLocation: /late\r?\n}s, 'the POST goes to verify_expired' );
    is( rows($d), '', 'nothing was delivered' );
    like( click( $d, 'POST', $token ), qr/Status: 400/, 'and the expired token is spent' );
};

subtest 'a token that is not ours delivers nothing' => sub {
    my ( $d, $out ) = site();
    post( $d, %GOOD );
    like( click( $d, 'POST', 'a' x 64 ), qr/Status: 400/, 'a well-formed guess is refused' );
    like( click( $d, 'POST', 'not-a-token' ), qr/Status: 400/, 'and so is a malformed one' );
    is( rows($d), '', 'nothing was delivered' );
};

subtest 'a quarantined submission is not held and mails nobody' => sub {
    my ( $d, $out ) = site();
    post( $d, name => 'x', email => 'spam@example.net', message => 'http://a.example http://b.example http://c.example' );
    is_deeply( messages($out), [], 'no confirmation went' );
    like( rows($d), qr/"_quarantined"|quarantin/i, 'it took the ordinary path and was kept, flagged' );
    is( slurp("$d/lazysite/forms/verify.jsonl"), '', 'and nothing is held' );
};

subtest 'a resubmission inside the cooldown mails nothing more' => sub {
    my ( $d, $out ) = site();
    post( $d, %GOOD );
    post( $d, %GOOD );
    is( scalar @{ messages($out) }, 1, 'one message for two submissions' );
    my @held = grep { /\S/ } split /\n/, slurp("$d/lazysite/forms/verify.jsonl");
    is( scalar @held, 1, '  and one hold' );
};

subtest 'the per-address cap holds' => sub {
    my ( $d, $out ) = site( form => "verify_field: email\nsubmitter_per_destination_hour: 1\n" );
    post( $d, %GOOD );
    my $f = "$d/lazysite/forms/verify.jsonl";
    my $e = decode_json( slurp($f) );
    $e->{t} -= 7200;    # past the cooldown, so only the cap can stop the second
    spit( $f, encode_json($e) . "\n" );
    my $res = post( $d, %GOOD );
    like( $res, qr/"ok":0/, 'the second is refused' );
    is( scalar @{ messages($out) }, 1, '  and no second message went' );
    like( log_of($d), qr/per-recipient|cap/i, '  and the log names the cap' );
};

subtest 'what cannot be confirmed is refused and holds nothing' => sub {
    my ( $d, $out ) = site();
    my $res = post( $d, %GOOD, email => 'not-an-address' );
    like( $res, qr/"ok":0/, 'a bad address is refused' );
    is( slurp("$d/lazysite/forms/verify.jsonl"), '', '  nothing held' );

    ( $d, $out ) = site( no_site_url => 1 );
    $res = post( $d, %GOOD );
    like( $res, qr/"ok":0/, 'no site_url, no link to send: refused' );
    is( slurp("$d/lazysite/forms/verify.jsonl"), '', '  nothing held' );
    is( scalar @{ messages($out) },              0,  '  nothing sent' );
    like( log_of($d), qr/site_url/, '  and the log says what to set' );

    ( $d, $out ) = site();
    spit( "$d/lazysite/forms/verify.jsonl", "this is not a record\n" );
    $res = post( $d, %GOOD );
    like( $res, qr/"ok":0/, 'a store that holds a bad line refuses (a fault, not an empty store)' );
    is( scalar @{ messages($out) }, 0, '  and sends nothing' );
    like( log_of($d), qr/verify\.jsonl/, '  the log names the store' );
};

subtest 'a confirmation that cannot deliver keeps the hold' => sub {
    my ( $d, $out ) = site();
    post( $d, %GOOD );
    my $token = token_in( messages($out)->[0] );
    spit( "$d/lazysite/forms/handlers.conf",
        "handlers:\n  - id: local-storage\n    type: file\n    name: Saved\n    enabled: false\n"
            . "    path: lazysite/forms/submissions\n" );
    like( click( $d, 'POST', $token ), qr/Status: 503/, 'the visitor is told to try again' );
    like( slurp("$d/lazysite/forms/verify.jsonl"), qr/"form":"eval"/, 'the hold is still there' );
    spit( "$d/lazysite/forms/handlers.conf",
        "handlers:\n  - id: local-storage\n    type: file\n    name: Saved\n    path: lazysite/forms/submissions\n" );
    like( click( $d, 'POST', $token ), qr/Status: 200/, 'and the same link works once the handler does' );
    like( rows($d),                    qr/PAYLOAD-TEXT/, '  delivering what was held' );
};

done_testing;
