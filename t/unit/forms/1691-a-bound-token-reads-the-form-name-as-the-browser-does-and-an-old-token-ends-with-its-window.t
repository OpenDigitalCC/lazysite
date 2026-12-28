#!/usr/bin/perl
# SM1673, second pass: two faults the verifier found in the bound time token.
#
# A. A form name that holds an HTML entity (`form: a&amp;b`) is written into the page as
#    it stands, so the browser posts `a&b`, which the handler cleans to `ab`. The render
#    signed the text it had read from the page (`a&amp;b`, cleaned to `aampb`), so the
#    handler refused the form's own token. The render now reads the name as the browser
#    does (a named or numeric entity unescaped) before it cleans it, as it does the page.
#
# B. For a form with `timestamp_window: 0` the age ceiling is off, so an old-kind token
#    (HMAC of the stamp alone) taken before the upgrade stayed good for ever. An old-kind
#    token is now accepted only while the present time is no later than the first-run
#    record plus the form's window, or plus 7200 seconds when the window is 0.
#
# Sabotage (seen red, restored byte for byte): leave the entity in the name; take the
# end of the old token's life out of the check.
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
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

# The handler is on for this site (the engine's reading of "enabled" is a line in the list).
spit( "$docroot/lazysite/lazysite.conf", "site_name: Test\nsite_url: http://localhost\nlayout: test\nextensions:\n  - extensions/form-handler.pl\n" );

my $src = slurp($handler);
my ($sub)  = $src =~ /^(sub form_token \{.*?^\})/ms;
my ($bsub) = $src =~ /^(sub _token_bytes \{.*?^\})/ms;
ok( $sub && $bsub, 'the handler has its token function' ) or do { done_testing(); exit 1 };
eval "package SM1673Probe; use Digest::SHA qw(hmac_sha256_hex); $bsub\n$sub\n1" or die "compile: $@";

make_path($forms);
spit( "$forms/handlers.conf", "handlers:\n  - id: store\n    type: file\n    name: Store\n" );
for my $f (qw(contact wide nowin)) {
    spit( "$forms/$f.conf", "rate_limit: 0\ntargets:\n  - handler: store\n" . ( $f eq 'wide' ? "timestamp_window: 86400\n" : $f eq 'nowin' ? "timestamp_window: 0\n" : '' ) );
}

# ---- A ---------------------------------------------------------------------------------

# A form the engine writes holds a name already cleaned (the front matter reader keeps only
# letters, digits, `_` and `-`), so an entity reaches the page's form only where an author wrote
# the form's HTML by hand, with the placeholders the engine fills in. These pages do that.
sub raw_form {
    my ($name, $page) = @_;
    return qq(<form method="POST" action="/cgi-bin/form-handler.pl">\n<input type="hidden" name="_form" value="$name">\n)
        . qq(<input type="hidden" name="_page" value="$page">\n<input type="hidden" name="_ts" value="__LAZYSITE_FORM_TS__">\n)
        . qq(<input type="hidden" name="_tk" value="__LAZYSITE_FORM_TK__">\n<input name="name">\n</form>\n);
}
my %pages = (
    '/rawamp' => 'a&amp;b',     # the browser reads a&b; the handler cleans it to ab
    '/rawnum' => 'a&#97;',      # aa
    '/rawhex' => 'a&#x62;c',    # abc
);
for my $p ( keys %pages ) {
    ( my $n = $p ) =~ s{^/}{};
    spit( "$docroot/$n.md", "---\ntitle: $n\n---\n\n" . raw_form( $pages{$p}, $p ) );
}
spit( "$docroot/plain.md", "---\ntitle: plain\nform: contact\n---\n\n:::form\nname  | Name  | required\nsubmit | Send\n:::\n" );
run_processor( $docroot, '/plain' );    # the first render writes the secret
my $SECRET = slurp("$forms/.secret");
chomp $SECRET;
ok( length $SECRET, 'a render made the form secret' );

sub fields_of {
    my ($out) = @_;
    my %h;
    for my $k (qw(_form _page _ts _tk)) { ( $h{$k} ) = $out =~ /name="\Q$k\E"\s+value="([^"]*)"/ }
    return \%h;
}

# What the handler does with the _form it is posted: the browser's text, cleaned.
my %want = ( '/rawamp' => 'ab', '/rawnum' => 'aa', '/rawhex' => 'abc', '/plain' => 'contact' );
subtest 'the render signs the name the handler will clean from what the browser posts' => sub {
    for my $page ( sort keys %want ) {
        my $h = fields_of( run_processor( $docroot, $page ) );
        like( $h->{_tk} // '', qr/\A[0-9a-f]{64}\z/, "$page: a token is made" );
        is( $h->{_tk}, SM1673Probe::form_token( $h->{_ts}, $SECRET, $want{$page}, $page ), "$page: it is the token of '$want{$page}' on that page" );
    }
};

# ---- B ---------------------------------------------------------------------------------

sub submit {
    my (%o)  = @_;
    my $form = $o{form};
    my $page = '/pageA';
    my $ts   = $o{ts};
    my $tk   = hmac_sha256_hex( $ts, $SECRET );    # the old kind
    my %f    = ( _form => $form, _page => $page, name => 'x', _hp => '', _ts => $ts, _tk => $tk );
    my $body = join '&', map { "$_=$f{$_}" } sort keys %f;
    my $bf   = "$docroot/.body";
    spit( $bf, $body );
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

subtest 'an old-kind token ends with the first-run record plus the form window' => sub {
    my $now = time;

    spit( $marker, ( $now - 100 ) . "\n" );
    like( submit( form => 'nowin', ts => $now - 3000 ), qr/"ok":1/, 'window 0, the record 100 s old: an old token from 2900 s before it is accepted' );
    like( submit( form => 'nowin', ts => $now - 10000 ), qr/"ok":0/, 'window 0: one from 9900 s before the record is refused, the age ceiling being off' );

    spit( $marker, ( $now - 8000 ) . "\n" );
    like( submit( form => 'nowin', ts => $now - 10000 ), qr/"ok":0/, 'window 0, the record 8000 s old: the same token is refused, though the age ceiling is off' );

    spit( $marker, ( $now - 8000 ) . "\n" );
    like( submit( form => 'wide', ts => $now - 9000 ), qr/"ok":1/, 'a one-day window, the record 8000 s old: accepted, the window being the form\'s own' );

    spit( $marker, ( $now - 100000 ) . "\n" );
    like( submit( form => 'wide', ts => $now - 100010 ), qr/"ok":0/, 'a one-day window, the record 100000 s old: refused' );

    spit( $marker, ( $now - 100 ) . "\n" );
    like( submit( form => 'contact', ts => $now - 200 ), qr/"ok":1/, 'the default window, the record 100 s old: accepted' );
};

# The first run, with no record: the record is written at that moment, and a token of any age
# was "before" it. The window is applied to the age at the record as well.
subtest 'on a first run with no record, a window of 0 does not take an old token of any age' => sub {
    my $now = time;
    unlink $marker;
    like( submit( form => 'nowin', ts => $now - 100000 ), qr/"ok":0/, 'no record, window 0: a token 100000 s old is refused' );
    unlink $marker;
    like( submit( form => 'nowin', ts => $now - 3000 ), qr/"ok":1/, 'no record, window 0: one 3000 s old is accepted' );
    unlink $marker;
    like( submit( form => 'contact', ts => $now - 100000 ), qr/"ok":0/, 'no record, the default window: a token 100000 s old is refused' );
};

done_testing();
