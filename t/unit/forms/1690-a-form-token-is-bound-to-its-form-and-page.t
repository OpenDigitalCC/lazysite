#!/usr/bin/perl
# SM1673: A FORM'S TIME TOKEN IS BOUND TO ITS FORM AND ITS PAGE.
#
# `_tk` used to be an HMAC of `_ts` alone, so a token taken from any public page was
# good for any form's name, a form on a gated page included. It is now an HMAC over
# a versioned, length-prefixed encoding of the timestamp, the form name and the page,
# and the handler checks it against the `_form` and `_page` it received.
#
# Held, one subtest each:
#   - the render's token (the page's own, cached or not) is the handler's own
#     `form_token` of the page's `_ts`, `_form` and `_page`, and two forms differ;
#   - a token made for form F on page A is accepted for F on A, refused for form G
#     and refused for F on page B (the handler is run as a program);
#   - an old-kind token (HMAC of the timestamp alone) is accepted when its timestamp
#     is earlier than the moment recorded on first run, refused when it is not, and
#     refused when that record cannot be read; a new-kind token still works then;
#   - the first run records the moment once, and a second run leaves it alone.
#
# Sabotage (seen red, restored byte for byte): check the token against the timestamp
# alone; take the form name out of the handler's expected token.
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path remove_tree);
use Digest::SHA qw(hmac_sha256_hex);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root env_passthrough site_tempdir setup_test_site run_processor);

my $root    = repo_root();
my $handler = "$root/extensions/form-handler.pl";
my $docroot = site_tempdir();
setup_test_site($docroot);
my $forms  = "$docroot/lazysite/forms";
my $marker = "$forms/.token-binding-since";

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

for my $f (qw(contact other)) {
    spit( "$docroot/$f.md", "---\ntitle: $f\nform: $f\n---\n\n:::form\nname  | Name  | required\nsubmit | Send\n:::\n" );
}
make_path($forms);
spit( "$forms/handlers.conf", "handlers:\n  - id: store\n    type: file\n    name: Store\n" );
for my $f (qw(contact other)) { spit( "$forms/$f.conf", "rate_limit: 0\ntargets:\n  - handler: store\n" ) }

# The handler's own token function, lifted and compiled, never reimplemented.
my $src = slurp($handler);
my ($sub) = $src =~ /^(sub form_token \{.*?^\})/ms;
ok( $sub, 'the handler has form_token' ) or BAIL_OUT_FREE('no form_token');
my ($bsub) = $src =~ /^(sub _token_bytes \{.*?^\})/ms;
ok( $bsub, 'and the one place it turns text into bytes' );
eval "package SM1673Probe; use Digest::SHA qw(hmac_sha256_hex); $bsub\n$sub\n1" or die "compile: $@";
sub BAIL_OUT_FREE { diag( $_[0] ); fail( $_[0] ); done_testing(); exit 1 }

# A first render writes the secret.
my $first = run_processor( $docroot, '/contact' );
my $SECRET = slurp("$forms/.secret");
chomp $SECRET;
ok( length $SECRET, 'a render made the form secret' );

sub fields_of {
    my ($out) = @_;
    my %h;
    for my $k (qw(_form _page _ts _tk)) { ( $h{$k} ) = $out =~ /name="\Q$k\E"\s+value="([^"]*)"/ }
    $h{_page} =~ s/&amp;/&/g if defined $h{_page};
    return \%h;
}

subtest 'the render makes the handler\'s own token, for its form and page' => sub {
    for my $page (qw(/contact /other /contact)) {    # the third is served from the cache
        my $h = fields_of( run_processor( $docroot, $page ) );
        is( $h->{_page}, $page, "$page: the page rides with the form" );
        like( $h->{_tk}, qr/\A[0-9a-f]{64}\z/, "$page: an HMAC token" );
        is( $h->{_tk}, SM1673Probe::form_token( $h->{_ts}, $SECRET, $h->{_form}, $h->{_page} ),
            "$page: it is the handler's token of the stamp, the form and the page" );
        isnt( $h->{_tk}, hmac_sha256_hex( $h->{_ts}, $SECRET ), "$page: and not the old kind" );
    }
    my $a = fields_of( run_processor( $docroot, '/contact' ) );
    my $b = fields_of( run_processor( $docroot, '/other' ) );
    is( SM1673Probe::form_token( 5, $SECRET, 'ab', 'c' ) eq SM1673Probe::form_token( 5, $SECRET, 'a', 'bc' ) ? 'same' : 'differ',
        'differ', 'a name and a page moved across their boundary do not make the same token' );
    isnt( SM1673Probe::form_token( 5, $SECRET, 'a', "b\0c" ), SM1673Probe::form_token( 5, $SECRET, "a\0b", 'c' ),
        'nor does a byte that a separator would have used' );
    isnt( $a->{_tk}, $b->{_tk}, 'two forms get two tokens' );
};

sub submit {
    my (%o)  = @_;
    my $form = $o{form} // 'contact';
    my $page = $o{page} // '/pageA';
    my $ts   = defined $o{ts} ? $o{ts} : time - 10;
    my $tk   = defined $o{tk} ? $o{tk}
        : $o{old} ? hmac_sha256_hex( $ts, $SECRET )
        :           SM1673Probe::form_token( $ts, $SECRET, $o{mform} // $form, $o{mpage} // $page );
    my %f    = ( _form => $form, _page => $page, name => 'x', _hp => '', _ts => $ts, _tk => $tk );
    my $body = join '&', map { "$_=$f{$_}" } sort keys %f;
    my $bf   = "$docroot/.body";
    spit( $bf, $body );
    TestHelper::list_form_handler($docroot);    # SM1673: the handler is on when it is listed
    local %ENV = ( env_passthrough(),
        DOCUMENT_ROOT  => $docroot,
        REQUEST_METHOD => 'POST',
        CONTENT_TYPE   => 'application/x-www-form-urlencoded',
        CONTENT_LENGTH => length $body,
        REMOTE_ADDR    => '203.0.113.9',
        HTTP_ACCEPT    => 'application/json',
    );
    return qx($^X \Q$handler\E < \Q$bf\E 2>/dev/null) // '';
}

subtest 'a token is good for the form and the page it was made for' => sub {
    like( submit( mform => 'contact', mpage => '/pageA' ), qr/"ok":1/, 'accepted for form F on page A' );
    like( submit( form => 'other', mform => 'contact', mpage => '/pageA' ), qr/"ok":0/, 'refused for form G' );
    like( submit( page => '/pageB', mform => 'contact', mpage => '/pageA' ), qr/"ok":0/, 'refused for form F on page B' );
    like( submit( page => '', mform => 'contact', mpage => '/pageA' ), qr/"ok":0/, 'refused with no page' );
    my $out = submit( form => 'other', mform => 'contact', mpage => '/pageA' );
    unlike( $out, qr/token|hmac|invalid submission/i, 'the refusal says nothing of which part failed' );
};

subtest 'an old-kind token is accepted only from before the moment on record' => sub {
    # Every stamp is worked from the one moment $t, taken once, and the record is set 20 s
    # before it, so how long the test has been running moves neither side of the record.
    my $t   = time;
    my $rec = $t - 20;
    spit( $marker, "$rec\n" );
    like( submit( old => 1, ts => $rec - 4 ), qr/"ok":1/, 'a stamp before the record: accepted' );
    like( submit( old => 1, ts => $rec + 4 ), qr/"ok":0/, 'a stamp after it: refused' );
    like( submit( old => 1, ts => $rec, page => '/x' ), qr/"ok":0/, 'a stamp at the moment itself: refused' );
    like( submit( ts => $rec + 4 ), qr/"ok":1/, 'a new-kind token after it: accepted' );

    spit( $marker, "not a time\n" );
    like( submit( old => 1, ts => $rec - 4 ), qr/"ok":0/, 'a record that is not a time: old tokens refused' );
    like( submit( ts => $rec - 4 ), qr/"ok":1/, 'and a new-kind token still works' );

    unlink $marker;
    mkdir $marker or die "mkdir $marker: $!";
    like( submit( old => 1, ts => $rec - 4 ), qr/"ok":0/, 'a record that cannot be read: old tokens refused' );
    like( submit( ts => $rec - 4 ), qr/"ok":1/, 'and a new-kind token still works' );
    rmdir $marker;
};

subtest 'the first run records the moment, once' => sub {
    unlink $marker;
    my $t0 = time;
    like( submit(), qr/"ok":1/, 'a first submission' );
    my $rec = slurp($marker);
    like( $rec, qr/\A\d+\n?\z/, 'the moment is on record' );
    ( my $when = $rec ) =~ s/\s+//g;
    cmp_ok( $when, '>=', $t0, 'and it is the moment of that run' );
    sleep 1;
    submit();
    is( slurp($marker), $rec, 'a second run leaves it alone' );
    my @left = glob("$forms/.token-binding-since.*");
    is( scalar @left, 0, 'no temporary name is left beside it' );
    like( submit( old => 1, ts => $t0 - 10 ), qr/"ok":1/, 'an old token from before it is accepted' );
};

done_testing();
