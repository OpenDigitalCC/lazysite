#!/usr/bin/perl
# SM1527 R1, R2, R3, R5: lazysite/forms/spam-keywords.json is one list every form
# uses by default; a form's own `spam_keywords:` adds to it; `site_spam_keywords:
# off` in a form's conf opts that form out of the site list (its own words stay);
# and a match is handled exactly as a per-form match always was - stored, flagged
# _quarantined, with the same reason - never a refusal.
#
# Driven through the REAL handler (the CGI), as t/unit/forms/35 does, because the
# match lives in a script the test cannot load.
use strict;
use warnings;
use Test::More;
use JSON::PP    qw(decode_json);
use Digest::SHA qw(hmac_sha256_hex);
use File::Path  qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir);

my $root      = repo_root();
my $EXTENSION = "$root/extensions/form-handler.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $EXTENSION ) unless -f $EXTENSION;

my $d = site_tempdir();
make_path("$d/lazysite/forms");
my $SECRET = 'test-secret-sitekw-151';
sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
spit( "$d/lazysite/forms/.secret", "$SECRET\n" );
spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
spit( "$d/lazysite/forms/handlers.conf",
    "handlers:\n  - id: jsonl\n    type: file\n    name: Local\n    path: $d/subs\n" );
my $LIST = "$d/lazysite/forms/spam-keywords.json";

my $ip = 0;
# Post one submission; returns { stored, held, reason, refused, err }.
sub post_form {
    my ( $conf, $message ) = @_;
    spit( "$d/lazysite/forms/contact.conf", "targets:\n  - handler: jsonl\n$conf" );
    unlink "$d/subs/contact.jsonl";
    $ip++;
    my $ts   = time() - 10;
    ( my $m = $message ) =~ s/ /+/g;
    my $body = join '&', map { "$_->[0]=$_->[1]" } (
        [ _form => 'contact' ], [ _ts => $ts ], [ _tk => TestHelper::bound_form_token( $SECRET, $ts, 'contact', '' ) ],
        [ _hp => '' ], [ name => 'Ada' ], [ message => $m ] );
    spit( "$d/post.txt", $body );
    local $ENV{REQUEST_METHOD} = 'POST';
    local $ENV{CONTENT_TYPE}   = 'application/x-www-form-urlencoded';
    local $ENV{CONTENT_LENGTH} = length $body;
    TestHelper::list_form_handler($d);    # SM1673: the handler is on when it is listed
    local $ENV{DOCUMENT_ROOT}  = $d;
    local $ENV{REMOTE_ADDR}    = "10.0.$ip.1";
    local $ENV{HTTP_ACCEPT}    = 'application/json';
    my $out = qx($^X \Q$EXTENSION\E < \Q$d/post.txt\E 2>\Q$d/err.txt\E);
    my $err = do { open my $fh, '<', "$d/err.txt" or die; local $/; <$fh> };
    my %r = ( out => $out, err => $err );
    if ( open my $fh, '<', "$d/subs/contact.jsonl" ) {
        my @l = <$fh>;
        close $fh;
        if (@l) {
            my $rec = decode_json( $l[-1] );
            @r{qw(stored held reason)} = ( 1, ( $rec->{_quarantined} ? 1 : 0 ), $rec->{_spam_reason} // '' );
        }
    }
    return \%r;
}

# --- nothing ships, and a missing file is an empty list ----------------------
{
    my @shipped = grep { -e $_ } ("$root/starter/lazysite/forms/spam-keywords.json", "$root/starter/lazysite/spam-keywords.json");
    is_deeply( \@shipped, [], 'no default list ships in the starter' );
    ok( !-e $LIST, 'the fixture has no list' );
    my $r = post_form( '', 'a casino loan for you' );
    ok( $r->{stored}, 'with no list file the submission is stored' ) or diag $r->{out};
    ok( !$r->{held}, 'and nothing is held: a missing file is an empty list' );
    unlike( $r->{err}, qr/spam-keywords/, 'and nothing is logged about it' );
}

# --- R1: the site list applies to a form with no words of its own -----------
spit( $LIST, '["casino", "Free Gift"]' );
{
    my $r = post_form( '', 'Try our CASINO today' );
    ok( $r->{stored}, 'a submission with a site word is stored, not refused' ) or diag $r->{out};
    ok( $r->{held}, 'and held in quarantine' );
    is( $r->{reason}, "keyword 'casino'", 'with the reason a per-form keyword gives' );

    $r = post_form( '', 'you won a free gift here' );
    ok( $r->{held}, 'a phrase with a space matches, in any case' );
    is( $r->{reason}, "keyword 'Free Gift'", 'and the reason names it as written' );

    $r = post_form( '', 'an ordinary enquiry about bread' );
    ok( $r->{stored} && !$r->{held}, 'a submission with no listed word is not held' );
}

# --- R3: the union with the form's own words ---------------------------------
{
    my $own = "spam_keywords: loans, pills\n";
    my $r = post_form( $own, 'cheap loans' );
    ok( $r->{held}, "a form's own word still holds" );
    is( $r->{reason}, "keyword 'loans'", 'with its own reason' );
    $r = post_form( $own, 'the casino has pills' );
    ok( $r->{held}, 'a word on the site list holds on a form with its own list' );
    $r = post_form( $own, 'bread please' );
    ok( $r->{stored} && !$r->{held}, 'neither list matches: not held' );
}

# --- R5: the same outcome as a per-form match -------------------------------
{
    my $site = post_form( '', 'hello casino' );
    spit( $LIST, '[]' );
    my $form = post_form( "spam_keywords: casino\n", 'hello casino' );
    spit( $LIST, '["casino", "Free Gift"]' );
    is_deeply( [ @{$site}{qw(stored held reason)} ], [ @{$form}{qw(stored held reason)} ],
        'a site match and a per-form match of the same word give the same record' );
}

# --- R2: the opt-out ----------------------------------------------------------
{
    for my $off (qw(off OFF no 0 false disabled)) {
        my $r = post_form( "site_spam_keywords: $off\n", 'the casino' );
        ok( $r->{stored} && !$r->{held}, "site_spam_keywords: $off - the site list does not apply" );
    }
    for my $on (qw(on yes true)) {
        my $r = post_form( "site_spam_keywords: $on\n", 'the casino' );
        ok( $r->{held}, "site_spam_keywords: $on - the site list applies" );
    }
    my $r = post_form( "site_spam_keywords: off\nspam_keywords: loans\n", 'cheap loans and a casino' );
    ok( $r->{held}, 'an opted-out form still holds on its own words' );
    is( $r->{reason}, "keyword 'loans'", 'by its own word, not the site list' );
    $r = post_form( "site_spam_keywords: off\nspam_keywords: loans\n", 'just a casino' );
    ok( $r->{stored} && !$r->{held}, 'and a site word alone does not hold it' );
    $r = post_form( "quarantine: off\n", 'the casino' );
    ok( $r->{stored} && !$r->{held}, 'quarantine: off still turns every content signal off, the site list included' );
}

# --- a malformed list is logged and treated as empty, never a refusal ---------
for my $bad ( '{not json', '{"a":1}', '["fine", 5, null]', '["ok", ["nested"]]', 'null', '' ) {
    spit( $LIST, $bad );
    my $r = post_form( '', 'the casino and fine' );
    ok( $r->{stored}, "list '$bad': the submission is stored, not refused" ) or diag $r->{out};
    ok( !$r->{held}, '  and treated as an empty list: nothing is held by it' );
    my @warn = $r->{err} =~ /(spam-keywords\.json)/g;
    is( scalar @warn, 1, '  and the file is named in the log exactly once' ) or diag $r->{err};
}
{
    spit( $LIST, '{not json' );
    my $r = post_form( "spam_keywords: loans\n", 'cheap loans' );
    ok( $r->{held}, 'a malformed site list does not stop a form\'s own words' );
}

done_testing();
