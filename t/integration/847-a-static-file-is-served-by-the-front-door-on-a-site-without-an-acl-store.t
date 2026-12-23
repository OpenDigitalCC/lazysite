#!/usr/bin/perl
# n981: A STATIC FILE ON A SITE WITH NO ACL STORE IS SERVED UNDER THE ONE-RULE FRONT DOOR.
#
# BOOM Lab, on 0.17.13's persistent pool: a docroot's static files were served
# only when the site had lazysite/auth/acls.json; without it every static file
# was a 404.
#
# Lazysite::FrontDoor::route answers 'static' for an existing file on a site
# with no store ("serve it" - the vhost templates did, directly), and the
# one-rule front ends (the pool's front door, lazysite-front.pl) send 'static'
# to the processor, which "already serves content statics". But the processor's
# primary-docroot static serve was written for the other half of SM223: it ran
# only `$croot ne $DOCROOT || -f acls.json`, on the reasoning that a site with
# no store has its statics served by the web server and the processor never
# sees them. Under a one-rule front end nothing else serves them.
#
# Held here:
#   - under LAZYSITE_FRONT_DOOR (the pool's worker), and through lazysite-front.pl,
#     a docroot CSS file and PDF are 200 with their bytes on a site with no store;
#   - a site WITH a store still has it enforced on the same route (a protected
#     file bounces an anonymous request; an unlisted file is served);
#   - the plain processor with no front door keeps what t/integration/35 holds
#     (a docroot PDF is the web server's job), so nothing else changes.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child env_passthrough site_tempdir run_processor);

my $root = repo_root();
my $d    = site_tempdir();
( my $base = $d ) =~ s{/public_html\z}{};

sub spit {
    my ( $p, $t ) = @_;
    make_path( $p =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $p or die "$p: $!";
    binmode $fh;
    print {$fh} $t;
    close $fh;
    return;
}

spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
spit( "$d/index.md",               "---\ntitle: Home\n---\nHome.\n" );
spit( "$d/assets/site.css",        "body{color:#123}\n" );
spit( "$d/files/guide.pdf",        "%PDF-1.4 guide-bytes\n" );
spit( "$d/private/plan.pdf",       "%PDF-1.4 plan-bytes\n" );

# cgi-bin beside the docroot, as every installer lays it, for lazysite-front.pl.
make_path("$base/cgi-bin");
for my $s (qw(lazysite-processor.pl lazysite-auth.pl)) {
    symlink "$root/$s", "$base/cgi-bin/$s" or die "symlink $s: $!";
}

# One request through the pool worker's rule: the processor with the front door on.
sub via_worker {
    my ($uri) = @_;
    return run_processor( $d, $uri, LAZYSITE_FRONT_DOOR => 1 );
}

# One request through lazysite-front.pl, the one-rule CGI front end.
sub via_front {
    my ($uri) = @_;
    local %ENV = (
        PATH => $ENV{PATH}, env_passthrough(),
        DOCUMENT_ROOT => $d, REDIRECT_URL => $uri, REQUEST_METHOD => 'GET',
        QUERY_STRING => '', LAZYSITE_CGIBIN => "$base/cgi-bin",
    );
    return run_child( [ $^X, "$root/lazysite-front.pl" ], stderr => 'discard' )->{out};
}

my %way = ( 'the pool worker' => \&via_worker, 'lazysite-front.pl' => \&via_front );

subtest 'no acls.json: a static file is served' => sub {
    ok( !-e "$d/lazysite/auth/acls.json", 'the site has no ACL store' );
    for my $w ( sort keys %way ) {
        my $css = $way{$w}->('/assets/site.css');
        unlike( $css, qr/Status: [45]\d\d/, "$w: the stylesheet is not refused" );
        like( $css, qr/body\{color:#123\}/,                   "$w: the stylesheet's bytes" );
        like( $css, qr{Content-Type: text/css}i,             "$w: as text/css" );
        my $pdf = $way{$w}->('/files/guide.pdf');
        like( $pdf, qr/guide-bytes/, "$w: a PDF's bytes" );
        unlike( $pdf, qr/Status: 404/, "$w: and not a 404" );
    }
};

subtest 'an acls.json that protects one file: the ACL is still enforced, the rest served' => sub {
    spit( "$d/lazysite/auth/acls.json", encode_json( { 'private/plan.pdf' => { read => ['alice'] } } ) . "\n" );
    for my $w ( sort keys %way ) {
        my $open = $way{$w}->('/files/guide.pdf');
        like( $open, qr/guide-bytes/, "$w: an unlisted file is served" );
        my $shut = $way{$w}->('/private/plan.pdf');
        unlike( $shut, qr/plan-bytes/, "$w: a protected file's bytes are not sent to an anonymous visitor" );
        like( $shut, qr{Status: 302}, "$w: it is a bounce to sign in" );
    }
    unlink "$d/lazysite/auth/acls.json";
};

subtest 'the plain processor keeps its rule (t/integration/35): a docroot PDF is the web server\'s job' => sub {
    my $out = run_processor( $d, '/files/guide.pdf' );
    like( $out, qr/Status: 404/, 'no front door, no store: a 404 from the processor' );
};

# SM1583: a dot path is the site's 404 under both ways in, whatever its extension, and
# whatever the store; /.well-known/ is still served.
subtest 'a dot file and a file under a dot folder are refused (SM1583)' => sub {
    spit( "$d/.hidden.json",           "{\"DOT-FILE-SECRET\":1}\n" );
    spit( "$d/.cache/data.json",       "{\"DOT-FOLDER-SECRET\":1}\n" );
    spit( "$d/assets/.private/x.png",  "DOT-NESTED-SECRET\n" );
    spit( "$d/.well-known/security.txt", "WELL-KNOWN-PUBLIC\n" );
    symlink "$d/.cache/data.json", "$d/assets/innocent.json" or die "symlink: $!";
    for my $store ( 0, 1 ) {
        spit( "$d/lazysite/auth/acls.json", "{}\n" ) if $store;
        my $with = $store ? 'with a store' : 'no store';
        for my $w ( sort keys %way ) {
            for my $case (
                [ '/.hidden.json',            'DOT-FILE-SECRET',   'a dot file' ],
                [ '/.cache/data.json',        'DOT-FOLDER-SECRET', 'a file under a dot folder' ],
                [ '/assets/.private/x.png',   'DOT-NESTED-SECRET', 'a nested dot folder' ],
                [ '/assets/innocent.json',    'DOT-FOLDER-SECRET', 'a plain name that resolves into a dot folder' ],
                )
            {
                my ( $uri, $secret, $what ) = @$case;
                my $out = $way{$w}->($uri);
                unlike( $out, qr/\Q$secret\E/, "$w, $with: $what is not served ($uri)" );
                like( $out, qr/Status: 404/, "$w, $with: $what is a 404" );
            }
            like( $way{$w}->('/.well-known/security.txt'), qr/WELL-KNOWN-PUBLIC/,
                "$w, $with: /.well-known/ is still served" );
        }
    }
    unlink "$d/lazysite/auth/acls.json";
};

# SM1638: Apache hands a CGI the raw request URI (REQUEST_URI, no REDIRECT_URL), so the
# front door sees the client's spelling. An encoded /lazysite/ gets the front door's own
# answer, the same as the plain path, under both ways in and with or without a store.
subtest 'an encoded /lazysite/ gets the front door\'s answer, as the plain path does (SM1638)' => sub {
    my $raw_front = sub {
        my ($uri) = @_;
        local %ENV = (
            PATH => $ENV{PATH}, env_passthrough(),
            DOCUMENT_ROOT => $d, REQUEST_URI => $uri, REQUEST_METHOD => 'GET',
            QUERY_STRING => '', LAZYSITE_CGIBIN => "$base/cgi-bin",
        );
        return run_child( [ $^X, "$root/lazysite-front.pl" ], stderr => 'discard' )->{out};
    };

    # Apache's pool template proxies to the worker with REQUEST_URI and no REDIRECT_URL.
    my $raw_worker = sub {
        my ($uri) = @_;
        return run_processor( $d, $uri, LAZYSITE_FRONT_DOOR => 1, REDIRECT_URL => undef, REQUEST_URI => $uri );
    };
    my %in = (
        %way,
        'lazysite-front.pl given the raw request URI' => $raw_front,
        'the pool worker given the raw request URI'   => $raw_worker,
    );
    my $body = sub { my ($o) = @_; $o =~ s/\A.*?\r?\n\r?\n//s; return $o };
    for my $store ( 0, 1 ) {
        spit( "$d/lazysite/auth/acls.json", "{}\n" ) if $store;
        my $with = $store ? 'with a store' : 'no store';
        for my $w ( sort keys %in ) {
            my $plain = $in{$w}->('/lazysite/lazysite.conf');
            like( $plain, qr/Status: 404/, "$w, $with: the plain path is a 404" );
            for my $uri ( '/%6cazysite/lazysite.conf', '/l%61zysite/lazysite.conf', '//lazysite/lazysite.conf',
                '/%6cazysite/auth/acls.json', '/lazysite%3fx' )
            {
                my $out = $in{$w}->($uri);
                unlike( $out, qr/site_name/, "$w, $with: $uri is not served" );
                like( $out, qr/Status: 404/, "$w, $with: $uri is a 404" );
                is( $body->($out), $body->($plain), "$w, $with: $uri has the plain path's body" );
            }
        }
    }
    unlink "$d/lazysite/auth/acls.json";
};

done_testing;
