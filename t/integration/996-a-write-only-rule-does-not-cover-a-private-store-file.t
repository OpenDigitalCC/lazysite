#!/usr/bin/perl
# n1009 (the owner's decision of 17 December 2026 on SM1583): only an access rule
# that governs reading - a read list or a draft flag, as SM1068 defines
# "governed" - covers a file in the private store. A store file whose only rule is
# write-only (its folder's, or a site-wide "/" entry) is refused as an anomaly,
# exactly as one with no rule: the site's 404, and a WARN `store anomaly` line.
# Under a read rule the file is served to an allowed reader as before. n1014
# (owner, 18 December 2026): an owner-only rule covers it too.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(setup_auth_site site_tempdir run_processor run_child processor_path);

sub put { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub status { my ($r) = @_; my ($s) = $r =~ /^Status:\s*(\d+)/mi; return $s // 200 }

my @ALICE = ( HTTP_X_REMOTE_USER => 'alice', HTTP_X_REMOTE_GROUPS => 'admins' );

# A site whose private store holds loose/data.json and loose/page.md, under $rules.
sub site {
    my ($rules) = @_;
    my $d = site_tempdir();
    setup_auth_site($d);
    put( "$d/lazysite/auth/acls.json", $rules );
    my $priv = "$d-lazysite-private";
    mkdir $priv;
    mkdir "$priv/loose";
    put( "$priv/loose/data.json", "{\"STORE-STATIC-1009\":1}\n" );
    put( "$priv/loose/page.md",   "---\ntitle: Loose\n---\nSTORE-PAGE-1009\n" );
    return ( $d, $priv );
}

my $proc = processor_path();

sub run_logged {
    my ( $d, $uri ) = @_;
    local %ENV = ( %ENV, DOCUMENT_ROOT => $d, REDIRECT_URL => $uri, REQUEST_METHOD => 'GET',
        QUERY_STRING => '', LAZYSITE_LOG_LEVEL => 'INFO' );
    return run_child( [ $^X, $proc ] );
}

for my $case (
    [ 'a write-only rule over the folder', '{"loose":{"write":["alice"]}}' ],
    [ 'a site-wide write-only "/" entry',  '{"/":{"owner":"root","write":["@admins"]}}' ],
    [ 'an owner and a write list over the folder', '{"loose":{"owner":"alice","write":["bob"]}}' ],
    )
{
    my ( $what, $rules ) = @$case;
    subtest "$what does not cover a private-store file" => sub {
        my ( $d, $priv ) = site($rules);
        for my $c ( [ '/loose/data.json', 'STORE-STATIC-1009', 'a static' ],
            [ '/loose/page', 'STORE-PAGE-1009', 'a page' ] )
        {
            my ( $uri, $secret, $kind ) = @$c;
            my $r = run_logged( $d, $uri );
            unlike( $r->{out}, qr/\Q$secret\E/, "$kind is not served" );
            is( status( $r->{out} ), 404, "$kind: the site's 404" );
            like( $r->{err}, qr/WARN.*store anomaly.*\Q$priv\E\/loose/s,
                "$kind: logged as a WARN store anomaly naming the path" );
        }
    };
}

subtest 'a read rule covers it: served to an allowed reader as before' => sub {
    my ( $d, $priv ) = site('{"/":{"owner":"root","write":["@admins"]},"loose":{"read":["alice"]}}');
    like( run_processor( $d, '/loose/data.json', @ALICE ), qr/STORE-STATIC-1009/, 'a static is served to the reader' );
    like( run_processor( $d, '/loose/page', @ALICE ), qr/STORE-PAGE-1009/, 'and a page' );
    my $r = run_logged( $d, '/loose/data.json' );
    unlike( $r->{err}, qr/store anomaly/, 'and nothing is logged as a store anomaly' );
};

# n1014 (owner, 18 December 2026): an owner-only rule - an owner and no write
# list - covers a store file. It has no read list, so it does not restrict
# reading: K5's governed content that an anonymous visitor may see. The site-wide
# default "/" {owner, write} beside it changes nothing.
subtest 'an owner-only rule covers it: served to the public, nothing logged' => sub {
    my ( $d, $priv ) = site('{"/":{"owner":"root","write":["@admins"]},"loose":{"owner":"alice"}}');
    for my $c ( [ '/loose/data.json', 'STORE-STATIC-1009', 'a static' ], [ '/loose/page', 'STORE-PAGE-1009', 'a page' ] ) {
        my ( $uri, $secret, $kind ) = @$c;
        my $r = run_logged( $d, $uri );
        like( $r->{out}, qr/\Q$secret\E/, "$kind is served to an anonymous visitor" );
        unlike( $r->{err}, qr/store anomaly/, "$kind: nothing is logged as a store anomaly" );
    }
};

done_testing();
