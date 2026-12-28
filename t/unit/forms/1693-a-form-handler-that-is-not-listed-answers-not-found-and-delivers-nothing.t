#!/usr/bin/perl
# SM1673 (ruled by the owner, 28 December 2026): THE FORM HANDLER IS ON WHEN IT IS LISTED.
#
# The installer lists `extensions/form-handler.pl` in `lazysite.conf` once (t/tools/03). From
# then an operator who removes the line has switched the site's forms off: the handler answers
# every request as a path that does not exist, before it reads the body, and delivers, stores,
# counts and records nothing. The reading of "enabled" is the engine's own (an entry under
# `extensions:`), not a second one.
#
# Held here: with the line the handler works; without it, or with no conf at all, a POST is
# answered 404 and changes nothing (no submission, no rate record, no first-run record, no
# audit line), and so is the confirmation link; the manager lists the form handler and can switch it.
#
# Sabotage (seen red, restored byte for byte): take the check out of the handler.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use Digest::SHA    qw(hmac_sha256_hex);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                     qw(repo_root env_passthrough site_tempdir);
use Lazysite::Manager::Extensions  qw(action_extension_enable action_extension_disable action_extension_list);
use Lazysite::Extensions::Declared qw(unmirror);

my $root    = repo_root();
my $handler = "$root/extensions/form-handler.pl";
my $d       = site_tempdir( extensions => 1 );
my $forms   = "$d/lazysite/forms";
make_path( $forms, "$d/lazysite/auth", "$d/lazysite/logs" );

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

my $SECRET = 'e' x 64;
spit( "$forms/handlers.conf", "handlers:\n  - id: store\n    type: file\n    name: Store\n    path: lazysite/forms/submissions\n" );
spit( "$forms/contact.conf", "rate_limit: 1\ntargets:\n  - handler: store\n" );
spit( "$forms/.secret", $SECRET );

my $src = slurp($handler);
my ($sub)  = $src =~ /^(sub form_token \{.*?^\})/ms;
my ($bsub) = $src =~ /^(sub _token_bytes \{.*?^\})/ms;
eval "package SM1673Off; use Digest::SHA qw(hmac_sha256_hex); $bsub\n$sub\n1" or die "compile: $@";

sub conf_without { spit( "$d/lazysite/lazysite.conf", "site_name: T\n" ) }
sub conf_with    { spit( "$d/lazysite/lazysite.conf", "site_name: T\nextensions:\n  - extensions/form-handler.pl\n" ) }

sub post {
    my (%o) = @_;
    my $ts   = time - 10;
    my $tk   = SM1673Off::form_token( $ts, $SECRET, 'contact', '/p' );
    my $body = "_form=contact&_page=/p&_ts=$ts&_tk=$tk&_hp=&name=Ada";
    spit( "$d/.body", $body );
    local %ENV = ( env_passthrough(),
        DOCUMENT_ROOT  => $d,
        REQUEST_METHOD => 'POST',
        CONTENT_TYPE   => 'application/x-www-form-urlencoded',
        CONTENT_LENGTH => length $body,
        REMOTE_ADDR    => '203.0.113.9',
        HTTP_ACCEPT    => 'application/json',
        ( $o{query} ? ( QUERY_STRING => $o{query}, REQUEST_METHOD => 'GET', CONTENT_LENGTH => 0 ) : () ),
    );
    return qx($^X \Q$handler\E < \Q$d/.body\E 2>/dev/null) // '';
}

sub stored { return scalar grep { -s $_ } glob("$forms/submissions/* $forms/submissions/*/*") }

subtest 'listed: the handler works' => sub {
    conf_with();
    like( post(), qr/"ok":1/, 'a POST is accepted' );
    ok( stored() >= 1, 'and stored' );
    ok( -e "$forms/.token-binding-since", 'and the first run is on record' );
    unlink "$forms/.token-binding-since";
    system( 'rm', '-rf', "$forms/submissions", "$forms/.rate-limit.db" );
};

subtest 'not listed: not found, and nothing changes' => sub {
    for my $case ( [ 'no extensions list', sub { conf_without() } ], [ 'no conf at all', sub { unlink "$d/lazysite/lazysite.conf" } ],
        [ 'another extension listed', sub { spit( "$d/lazysite/lazysite.conf", "extensions:\n  - extensions/form-smtp.pl\n" ) } ],
        [ 'the name only in a comment', sub { spit( "$d/lazysite/lazysite.conf", "# extensions/form-handler.pl\nextensions:\n  - extensions/audit.pl\n" ) } ] ) {
        my ( $what, $setup ) = @$case;
        $setup->();
        my $out = post();
        like( $out, qr{\AStatus: 404 Not Found\r?\n}, "$what: a POST is answered 404" );
        unlike( $out, qr/"ok"|submission|form/i, "$what: and says nothing of forms" );
        is( stored(), 0, "$what: nothing is stored" );
        ok( !-e "$forms/.rate-limit.db" && !-e "$forms/.token-binding-since", "$what: no rate record and no first-run record is made" );
        like( post( query => 'verify=abcdef' ), qr{\AStatus: 404 Not Found}, "$what: the confirmation link is answered 404 too" );
    }
};

subtest 'the manager lists the form handler and switches it' => sub {
    $Lazysite::Manager::Extensions::DOCROOT = $d;
    unmirror();
    conf_without();
    my $toggle = sub {
        my ( $code, @a ) = @_;
        local @INC = grep { ref || !m{/extensions/[A-Za-z0-9_-]+/lib\z} } @INC;
        return $code->(@a);
    };
    my $find = sub {
        my $l = $toggle->( \&action_extension_list );
        my ($e) = grep { ( $_->{id} // '' ) eq 'form-handler' } @{ $l->{extensions} || [] };
        return $e;
    };
    my $e = $find->();
    ok( $e, 'the extensions page lists the form handler' ) or return;
    is( $e->{name}, 'Form Handler', 'by the name Form Handler' );
    ok( !$e->{_enabled}, 'shown off when the line is absent' );
    ok( $toggle->( \&action_extension_enable, 'extensions/form-handler.pl' )->{ok}, 'it can be switched on' );
    ok( $find->()->{_enabled}, 'shown on' );
    system( 'rm', '-rf', "$forms/.rate-limit.db", "$forms/submissions" );
    like( post(), qr/"ok":1/, 'and the handler then works' );
    ok( $toggle->( \&action_extension_disable, 'extensions/form-handler.pl' )->{ok}, 'it can be switched off' );
    ok( !$find->()->{_enabled}, 'shown off' );
    like( post(), qr{\AStatus: 404}, 'and the handler then answers not found' );
};

done_testing();
