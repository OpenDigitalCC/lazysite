#!/usr/bin/perl
# SM1676: THE REDIRECT AFTER A POST WITHOUT JAVASCRIPT GOES ONLY TO A PATH A BROWSER READS AS
# A PATH ON THIS SITE.
#
# The form handler answers a post made without JavaScript with `303 Location: <_page>?...`,
# a refusal included, and checked `_page` only to begin with one `/` and not two, to hold no
# CR or LF and to be short. A browser reads `/\evil.example` as `//evil.example`, and strips a
# tab or a newline from a URL wherever it stands, so `/<tab>/evil.example` is the same. The
# value is now refused for a redirect when it holds a backslash or any control character
# (C0 or DEL); the answer is then the one it gives for no page at all, the JSON answer, with
# no `Location`. The confirmation link's own `verify_done` path is held to the same.
#
# Sabotage (seen red, restored byte for byte): take the backslash out of the refusal.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root env_passthrough site_tempdir);

my $root    = repo_root();
my $handler = "$root/extensions/form-handler.pl";
my $docroot = site_tempdir();
make_path( "$docroot/lazysite/forms", "$docroot/lazysite/auth" );

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

spit( "$docroot/lazysite/lazysite.conf", "site_name: T\nextensions:\n  - extensions/form-handler.pl\n" );
spit( "$docroot/lazysite/forms/handlers.conf", "handlers:\n  - id: store\n    type: file\n    name: Store\n" );
spit( "$docroot/lazysite/forms/contact.conf", "rate_limit: 0\ntargets:\n  - handler: store\n" );
spit( "$docroot/lazysite/forms/.secret", 'd' x 64 );

# A browser's post: Accept says html, and the token is wrong, so the answer is a refusal, which
# is answered by the redirect all the same.
sub post {
    my ($page) = @_;
    ( my $enc = $page ) =~ s/([^A-Za-z0-9_.\/-])/sprintf '%%%02X', ord $1/ge;
    my $body = "_form=contact&_page=$enc&_ts=1&_tk=" . ( '0' x 64 ) . "&_hp=&name=x";
    my $bf   = "$docroot/.body";
    spit( $bf, $body );
    local %ENV = ( env_passthrough(),
        DOCUMENT_ROOT  => $docroot,
        REQUEST_METHOD => 'POST',
        CONTENT_TYPE   => 'application/x-www-form-urlencoded',
        CONTENT_LENGTH => length $body,
        REMOTE_ADDR    => '203.0.113.9',
        HTTP_ACCEPT    => 'text/html',
    );
    return qx($^X \Q$handler\E < \Q$bf\E 2>/dev/null) // '';
}

subtest 'a page that is a path on this site is still redirected to' => sub {
    my $out = post('/contact');
    like( $out, qr{\AStatus: 303 See Other\r\nLocation: /contact\?form=contact&outcome=}, 'a plain page: 303 back to it' );
    like( post('/a b/c'), qr{Location: /a b/c\?form=}, 'a space in a path is as it was' );
};

subtest 'a value a browser would read as another host is not redirected to' => sub {
    for my $case (
        [ 'backslash after the slash', '/\\evil.example' ],
        [ 'backslash further in',      '/a\\b' ],
        [ 'a tab between the slashes', "/\t/evil.example" ],
        [ 'a tab after the slash',     "/\tevil.example" ],
        [ 'a vertical tab',            "/\x0b/evil.example" ],
        [ 'an escape',                 "/a\x1bb" ],
        [ 'a NUL',                     "/a\x00b" ],
        [ 'a DEL',                     "/a\x7fb" ],
    ) {
        my ( $what, $page ) = @$case;
        my $out = post($page);
        unlike( $out, qr/^Location:/mi, "$what: no Location header" );
        unlike( $out, qr/^Status: 303/m, "$what: not a redirect" );
        like( $out, qr/"ok":0/, "$what: answered as a post with no page is, a refusal in JSON" );
    }
};

subtest 'the same two values already refused stay refused' => sub {
    for my $page ( '//evil.example', "/a\r\nSet-Cookie: x=1", 'evil.example', 'http://evil.example/' ) {
        unlike( post($page), qr/^Location:/mi, 'no Location for ' . ( $page =~ s/[\r\n]/ /gr ) );
    }
};

# The path the confirmation link sends a visitor to (the form's `verify_done`) is the operator's, and
# was already refused for a backslash and any space; it is refused for a control character too. The
# handler's own sub is lifted and run with its page stubbed.
subtest 'the confirmation link\'s path is held to the same' => sub {
    open my $sf, '<', $handler or die $!;
    my $src = do { local $/; <$sf> };
    close $sf;
    my ($sub) = $src =~ /^(sub _verify_redirect \{.*?^\})/ms;
    ok( $sub, 'the handler has _verify_redirect' ) or return;
    eval "package SM1676Verify; sub _verify_page { print \"PAGE\\n\" } $sub\n1" or die "compile: $@";
    my $run = sub {
        my ($path) = @_;
        my $out = '';
        open my $fh, '>', \$out or die;
        my $old = select $fh;
        SM1676Verify::_verify_redirect($path);
        select $old;
        close $fh;
        return $out;
    };
    like( $run->('/thanks'), qr{\AStatus: 303 See Other\r\nLocation: /thanks\r\n}, 'a plain path is redirected to' );
    for my $bad ( "/a\x01b", "/a\x7fb", "/a\x1bb", '/a\\b', '/a b', '//evil.example' ) {
        is( $run->($bad), "PAGE\n", 'refused: ' . ( $bad =~ s/([^ -~])/sprintf '\\x%02x', ord $1/ger ) );
    }
};

done_testing();
