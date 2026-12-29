#!/usr/bin/perl
# SM762: A FORM'S MAIL IS WORDED FROM A MARKDOWN TEMPLATE, through the real form handler
# CGI and the Form SMTP extension, with a mock sendmail:
#
#   * an smtp handler's `template` words the operator's copy: the submission's fields are
#     in scope, the message is multipart/alternative (text and HTML from one source), and a
#     value holding markup is escaped text in the HTML;
#   * a form's `acknowledge_template` words the submitter's acknowledgement with NOTHING of
#     the submission in scope (ruling 123): a template that names a field is refused and
#     sends nothing;
#   * a confirmed opt-in's `verify_template` carries the link it must, and a template with a
#     variable the send lacks refuses the hold;
#   * a submitted value cannot reach a header, and cannot override an engine variable.
#
# Fails against the old code: the template keys are ignored, so the operator's copy is the
# generated field list and no HTML part exists.
use strict;
use warnings;
use Test::More;
use Digest::SHA  qw(hmac_sha256_hex);
use File::Path   qw(make_path);
use MIME::Base64 qw(decode_base64);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $EXTENSION = repo_root() . '/extensions/form-handler.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $EXTENSION ) unless -f $EXTENSION;

my $SECRET   = 'test-secret-762-abcdefghij';
my $BOUNDARY = 'Sbnd762';

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

sub site {
    my (%o) = @_;
    my $d = site_tempdir();
    make_path( "$d/lazysite/forms/templates", "$d/lazysite/logs" );
    spit( "$d/lazysite/forms/.secret", "$SECRET\n" );
    spit( "$d/lazysite/lazysite.conf",
        "site_name: Bakery\nsite_url: https://bakery.example.org\nextensions:\n  - extensions/form-smtp.pl\n  - extensions/form-handler.pl\n" );
    my $out  = "$d/mail.out";
    my $mock = "$d/sendmail";
    spit( $mock,
        "#!$^X\n"
            . 'open my $w, ">>:raw", "' . $out . '" or exit 1;' . "\n"
            . 'local $/; print {$w} "--MESSAGE--\n", <STDIN>; close $w;' . "\n" );
    chmod 0755, $mock;
    spit( "$d/lazysite/forms/smtp.conf", "method: sendmail\nsendmail_path: $mock\nfrom: web\@example.org\n" );
    spit( "$d/lazysite/forms/handlers.conf",
        "handlers:\n  - id: local-storage\n    type: file\n    name: Saved\n    path: lazysite/forms/submissions\n"
            . ( $o{handlers} // '' ) );
    spit( "$d/lazysite/forms/eval.conf", "targets:\n  - handler: local-storage\n" . ( $o{targets} // '' ) . ( $o{form} // '' ) );
    spit( "$d/lazysite/forms/templates/$_.md", $o{templates}{$_} ) for keys %{ $o{templates} || {} };
    return ( $d, $out );
}

my $ip = 0;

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
    local $ENV{REQUEST_METHOD} = 'POST';
    local $ENV{CONTENT_TYPE}   = "multipart/form-data; boundary=$BOUNDARY";
    local $ENV{CONTENT_LENGTH} = length $body;
    local $ENV{DOCUMENT_ROOT}  = $d;
    local $ENV{HTTP_ACCEPT}    = 'application/json';
    local $ENV{QUERY_STRING}   = '';
    local $ENV{REMOTE_ADDR}    = "10.0.62.$ip";
    return scalar qx($^X \Q$EXTENSION\E < \Q$d/post.bin\E 2>>\Q$d/stderr.log\E);
}

# Each message as { to, subject, text, html }, parts decoded.
sub messages {
    my ($out) = @_;
    my @m;
    for my $raw ( grep { length } split /--MESSAGE--\n/, slurp($out) ) {
        my ( $head, $body ) = split /\n\n/, $raw, 2;
        my ($to)      = $head =~ /^To:[ \t]*(.*?)[ \t]*$/m;
        my ($subject) = $head =~ /^Subject:[ \t]*(.*?)[ \t]*$/m;
        my %m         = ( raw => $raw, to => $to // '', subject => $subject // '' );
        if ( $head =~ /Content-Type:\s*multipart\/alternative;\s*boundary="([^"]+)"/ ) {
            my $b = $1;
            for my $part ( split /--\Q$b\E/, $body ) {
                my ( $ph, $pb ) = split /\r?\n\r?\n/, $part, 2;
                next unless defined $pb && $ph =~ /Content-Type:\s*text\/(plain|html)/;
                $m{ $1 eq 'plain' ? 'text' : 'html' } = decode_base64($pb);
            }
        }
        else { $m{text} = $body }
        push @m, \%m;
    }
    return \@m;
}
sub log_of { my ($d) = @_; return slurp("$d/stderr.log") . slurp("$d/lazysite/logs/audit.log") }

my %GOOD = ( name => 'Ada', email => 'ada@example.net', message => 'Please call **me** [now](http://evil.example/) <i>x</i>' );

subtest 'an smtp handler words its mail from a template' => sub {
    my ( $d, $out ) = site(
        handlers => "  - id: notify-owner\n    type: smtp\n    name: Owner\n    to: owner\@example.org\n"
            . "    from: web\@example.org\n    subject_prefix: [Bakery]\x20\n    template: owner\n",
        targets => "  - handler: notify-owner\n",
        templates => { owner => "Subject: Enquiry from {{name}}\n\nA message from **{{name}}** ({{email}}) on {{site_name}}:\n\n{{message}}\n" },
    );
    post( $d, %GOOD, site_name => 'EVIL-OVERRIDE' );
    my $m = messages($out)->[0] // {};
    is( $m->{to}, 'owner@example.org', 'the operator\'s copy went to the handler\'s address' );
    is( $m->{subject}, '[Bakery]Enquiry from Ada', '  with the template\'s Subject after the prefix (the conf trims its trailing space)' );
    like( $m->{text}, qr/A message from \*\*Ada\*\* \(ada\@example\.net\) on Bakery:/, '  the text part is the template filled in' );
    unlike( $m->{text} . $m->{html}, qr/EVIL-OVERRIDE/, '  a submitted field cannot override site_name' );
    like( $m->{html}, qr{<strong>Ada</strong>}, '  the HTML part is the template rendered' );
    unlike( $m->{html}, qr{href="http://evil}, '  a markdown link in a value is not a link in the HTML' );
    like( $m->{html}, qr{&lt;i&gt;x&lt;/i&gt;}, '  and a tag in a value is escaped' );
    like( $m->{text}, qr/\*\*me\*\* \[now\]\(http:\/\/evil\.example\/\) <i>x<\/i>/, '  while the text part carries it as typed' );
};

subtest 'a Subject value cannot carry a header' => sub {
    my ( $d, $out ) = site(
        handlers => "  - id: notify-owner\n    type: smtp\n    name: Owner\n    to: owner\@example.org\n"
            . "    from: web\@example.org\n    template: owner\n",
        targets   => "  - handler: notify-owner\n",
        templates => { owner => "Subject: Re {{message}}\n\nbody\n" },
    );
    post( $d, %GOOD, message => "hello\nBcc: victim\@example.org" );
    my @m = @{ messages($out) };
    is( scalar @m, 0, 'a value with a line break in the Subject sends nothing' );
    unlike( slurp($out), qr/victim/, '  and the injected header went nowhere' );
    like( log_of($d), qr/line break/, '  and the log says why' );
};

subtest 'the acknowledgement template has the site\'s words, never the visitor\'s' => sub {
    my ( $d, $out ) = site(
        form => "acknowledge_field: email\nacknowledge_template: thanks\n",
        templates => { thanks => "Subject: We have it\n\nThank you from {{site_name}} ({{form_name}}).\n" },
    );
    post( $d, %GOOD );
    my $m = messages($out)->[0] // {};
    is( $m->{to},      'ada@example.net', 'the submitter is answered' );
    is( $m->{subject}, 'We have it',      '  under the template\'s Subject' );
    like( $m->{text}, qr/Thank you from Bakery \(eval\)\./, '  in the template\'s words with the site\'s values' );
    unlike( $m->{raw}, qr/Ada|Please call/, '  and nothing the visitor typed' );

    ( $d, $out ) = site(
        form      => "acknowledge_field: email\nacknowledge_template: greet\n",
        templates => { greet => "Hello {{name}}, thank you.\n" },
    );
    post( $d, %GOOD );
    is( scalar @{ messages($out) }, 0, 'a template naming a submitted field sends no acknowledgement' );
    like( log_of($d), qr/\{\{name\}\}/, '  and the log names the variable' );
};

subtest 'a confirmation template carries its link and nothing of the submission' => sub {
    my ( $d, $out ) = site(
        form => "verify_field: email\nverify_template: confirm\nverify_expiry_hours: 2\n",
        templates => { confirm => "Subject: Confirm your request to {{site_name}}\n\nPlease [confirm]({{confirm_link}}) within {{expires_in}}.\n" },
    );
    post( $d, %GOOD );
    my $m = messages($out)->[0] // {};
    is( $m->{subject}, 'Confirm your request to Bakery', 'the confirmation has the template\'s Subject' );
    like( $m->{html}, qr{<a href="https://bakery\.example\.org/cgi-bin/form-handler\.pl\?verify=[0-9a-f]{64}">confirm</a>},
        '  and its link in the HTML' );
    like( $m->{text}, qr/within 2 hours\./, '  and the expiry in the text' );
    unlike( $m->{raw}, qr/Ada|Please call/, '  and nothing the visitor typed' );

    ( $d, $out ) = site(
        form      => "verify_field: email\nverify_template: confirm\n",
        templates => { confirm => "Hello {{name}}: {{confirm_link}}\n" },
    );
    my $res = post( $d, %GOOD );
    like( $res, qr/"ok":0/, 'a confirmation template naming a submitted field is refused' );
    is( scalar @{ messages($out) },              0,  '  nothing is sent' );
    is( slurp("$d/lazysite/forms/verify.jsonl"), '', '  and nothing is held' );

    ( $d, $out ) = site( form => "verify_field: email\nverify_template: confirm\n" );
    $res = post( $d, %GOOD );
    like( $res, qr/"ok":0/, 'a template that does not exist is refused' );
    is( slurp("$d/lazysite/forms/verify.jsonl"), '', '  and nothing is held' );
};

subtest 'a confirmation without a template says what it is for' => sub {
    my ( $d, $out ) = site( form => "verify_field: email\nverify_subject: Please confirm\nverify_message: Follow the link.\\nThanks\n" );
    post( $d, %GOOD );
    my $m = messages($out)->[0] // {};
    is( $m->{subject}, 'Please confirm', 'the form\'s own subject' );
    like( $m->{text}, qr/Follow the link\.\nThanks\n\nTo confirm, open this link: https:\/\/bakery\.example\.org\/cgi-bin\/form-handler\.pl\?verify=[0-9a-f]{64}/,
        '  its words, then the link the engine adds' );
    ( $d, $out ) = site( form => "verify_field: email\n" );
    post( $d, %GOOD );
    $m = messages($out)->[0] // {};
    is( $m->{subject}, 'Please confirm your email address', 'with nothing set, the default subject' );
    like( $m->{text}, qr/Bakery/, '  and a default message that names the site' );
};

done_testing;
