#!/usr/bin/perl
# D013: theme upload. Build a small zip fixture in-process with
# Archive::Zip, feed it to lazysite-manager-api.pl's theme-upload
# action, verify the theme was extracted into the nested path
# lazysite/layouts/LAYOUT/themes/THEME/. Also verifies strict
# rejection when theme.json omits the required layouts[] field,
# zip-slip rejection, and missing-manifest rejection.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON::PP qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root env_passthrough run_child);

eval { require Archive::Zip; Archive::Zip->import(qw(:ERROR_CODES)) };
if ( $@ ) {
    plan skip_all => 'Archive::Zip not installed (libarchive-zip-perl)';
}

my $root    = repo_root();
my $docroot = tempdir( CLEANUP => 1 );

# Minimal conf. Pre-create the 'default' layout on disk so themes
# declaring layouts:["default"] resolve.
make_path("$docroot/lazysite");
make_path("$docroot/lazysite/layouts/default");
open my $lfh, '>', "$docroot/lazysite/layouts/default/layout.tt" or die $!;
print $lfh "<html>[% content %]</html>\n";
close $lfh;
open my $cf, '>', "$docroot/lazysite/lazysite.conf" or die $!;
# SM1582: layouts_repo is not OWNER/REPO, so a refusal for a layout that is not
# installed never reads a repository: this test makes no network call.
print $cf "site_name: T\nlayout: default\nlayouts_repo: none\n";
close $cf;

sub build_zip {
    my ($spec) = @_;
    my $zip = Archive::Zip->new;
    for my $pair (@$spec) {
        my ( $name, $content ) = @$pair;
        my $m = $zip->addString( $content, $name );
        $m->desiredCompressionMethod(Archive::Zip::COMPRESSION_DEFLATED());
    }
    my $tmp = "$docroot/tmp.zip";
    $zip->writeToFileNamed($tmp) == Archive::Zip::AZ_OK()
        or die "zip write failed";
    open my $fh, '<:raw', $tmp or die $!;
    my $bytes = do { local $/; <$fh> };
    close $fh;
    unlink $tmp;
    return $bytes;
}

# SM1582: extra environment for the CGI child (the layouts-repository stand-in).
my %EXTRA_ENV;

sub api_post {
    my ( $action, $filename, $body, $token ) = @_;
    local %ENV = (
        env_passthrough(),   # keep coverage instrumentation for the CGI child
        %EXTRA_ENV,
        DOCUMENT_ROOT      => $docroot,
        REQUEST_METHOD     => 'POST',
        QUERY_STRING       => "action=$action"
                            . ( defined $filename
                                ? "&filename=" . $filename
                                : '' ),
        CONTENT_LENGTH     => length($body // ''),
        HTTP_X_REMOTE_USER => 'testadmin',
        # SM268 H9: the manager API strips a client-supplied X-Remote-* unless the
        # auth wrapper vouched for it, and it no longer falls back to the `local`
        # operator when nobody is signed in. This test used to pass BECAUSE of
        # that fallback - an untrusted header, stripped, then treated as the
        # operator. Vouch for it as lazysite-auth.pl does.
        LAZYSITE_AUTH_TRUSTED => 1,
        HTTP_X_CSRF_TOKEN  => $token // '',
    );
    my $out = run_child( [ $^X, "$root/lazysite-manager-api.pl" ],
        stdin => $body, stderr => 'inherit' )->{out};
    $out =~ s/\A.*?\r?\n\r?\n//s;
    return decode_json($out);
}

sub csrf_token {
    local %ENV = (
        env_passthrough(),   # keep coverage instrumentation for the CGI child
        DOCUMENT_ROOT      => $docroot,
        REQUEST_METHOD     => 'GET',
        QUERY_STRING       => 'action=csrf-token',
        HTTP_X_REMOTE_USER => 'testadmin',
        # SM268 H9: the manager API strips a client-supplied X-Remote-* unless the
        # auth wrapper vouched for it, and it no longer falls back to the `local`
        # operator when nobody is signed in. This test used to pass BECAUSE of
        # that fallback - an untrusted header, stripped, then treated as the
        # operator. Vouch for it as lazysite-auth.pl does.
        LAZYSITE_AUTH_TRUSTED => 1,
    );
    my $out = qx($^X \Q$root/lazysite-manager-api.pl\E 2>/dev/null);
    $out =~ s/\A.*?\r?\n\r?\n//s;
    return decode_json($out)->{token};
}

my $token = csrf_token();
ok( $token && length($token) == 64, 'csrf token obtained' );

# --- 1. Upload a well-formed D013 theme zip ---
{
    my $meta = encode_json({
        name    => 'demo-theme',
        version => '1.0',
        layouts => ['default'],
        config  => { colours => { primary => '#112233' } },
    });
    my $zipbytes = build_zip([
        [ 'theme.json'        => $meta ],
        [ 'main.css'          => "/* demo css */\n" ],
        [ 'assets/logo.svg'   => "<svg/>\n" ],
    ]);

    my $r = api_post( 'theme-upload', 'demo.zip', $zipbytes, $token );
    is( $r->{ok}, 1, 'theme-upload accepted' ) or diag explain $r;

    my $installed = $r->{installed_as} // $r->{name};
    ok( $installed, 'theme installed with a name' );

    my $dest = "$docroot/lazysite/layouts/default/themes/$installed";
    ok( -d $dest,                'theme directory at nested path' );
    ok( -f "$dest/theme.json",   'theme.json extracted' );
    ok( -f "$dest/main.css",     'main.css extracted' );

    my $assets = "$docroot/lazysite-assets/default/$installed";
    ok( -d $assets,              'assets dir at nested asset path' );
    ok( -f "$assets/logo.svg",   'asset extracted' );
}

# --- 2. Zip slip: entry with ../ is rejected ---
{
    my $meta = encode_json({
        name => 'evil', version => '1.0',
        layouts => ['default'],
        config => {},
    });
    my $zipbytes = build_zip([
        [ 'theme.json' => $meta ],
        [ '../../../../tmp/d013-evil-theme' => "pwned\n" ],
    ]);
    my $r = api_post( 'theme-upload', 'evil.zip', $zipbytes, $token );
    is( $r->{ok}, 0, 'zip slip attempt rejected' );
    like( $r->{error} // '', qr/slip|unsafe|traversal/i,
          'error message mentions slip/unsafe/traversal' );
    ok( !-e '/tmp/d013-evil-theme',
        'malicious entry was not extracted to /tmp' );
}

# --- 3. Missing layouts[] is rejected (DP-C strict) ---
{
    my $meta = encode_json({ name => 'no-layouts', version => '1.0',
                             config => {} });
    my $zipbytes = build_zip([
        [ 'theme.json' => $meta ],
        [ 'main.css'   => "/* */\n" ],
    ]);
    my $r = api_post( 'theme-upload', 'no-layouts.zip', $zipbytes, $token );
    is( $r->{ok}, 0, 'theme without layouts[] rejected' );
    like( $r->{error} // '', qr/layouts/i, 'error mentions layouts' );
}

# --- 4. theme targets a missing layout ---
{
    my $meta = encode_json({
        name => 'bad-target', version => '1.0',
        layouts => ['not-installed'],
        config  => {},
    });
    my $zipbytes = build_zip([ [ 'theme.json' => $meta ] ]);
    my $r = api_post( 'theme-upload', 'bad.zip', $zipbytes, $token );
    is( $r->{ok}, 0, 'theme targeting missing layout rejected' );
    like( $r->{error} // '', qr/missing layout/i,
          'error names the missing layout' );
    # SM1582: the refusal says what to do, and what is missing as a field.
    is( $r->{kind}, 'missing-layout', 'the refusal has a kind' );
    is_deeply( $r->{missing}, ['not-installed'], '...and the missing layout as a field' );
    like( $r->{error} // '', qr/not-installed\. A layout is installed before a theme/,
          'the text says a layout comes first' );
    like( $r->{error} // '', qr/Browse the repo.*install_layout \/ layout-install/,
          '...and where to install one' );
    ok( !exists $r->{offered}, 'offered is absent when the repository cannot be read' );
    ok( !exists $r->{install_with}, '...and so is the install offer' );
}

# --- 4b. SM1582: the refusal says whether the repository offers the layout ---
# The CGI child reads t/lib/StubLayoutsRepo.pm in place of the network: its
# manifest lists `studio` and nothing else. The refusal reads it once, with a
# 5 second timeout, and only on this refusal.
{
    my $manifest = "$docroot/stub-manifest.json";
    my $gets     = "$docroot/stub-gets.log";
    open my $mf, '>', $manifest or die $!;
    print $mf encode_json( { layouts => [ { name => 'studio', version => '1.0' } ] } );
    close $mf;
    open my $cf2, '>', "$docroot/lazysite/lazysite.conf" or die $!;
    print $cf2 "site_name: T\nlayout: default\nlayouts_repo: Test/layouts\n";
    close $cf2;
    local $EXTRA_ENV{PERL5OPT} = "-I$root/lib -I$root/t/lib -MStubLayoutsRepo";
    local $EXTRA_ENV{LAZYSITE_TEST_MANIFEST} = $manifest;
    local $EXTRA_ENV{LAZYSITE_TEST_GETS}     = $gets;

    my $refuse = sub {
        my (@layouts) = @_;
        my $meta = encode_json( { name => 'wants', version => '1.0', layouts => [@layouts], config => {} } );
        return api_post( 'theme-upload', 'wants.zip', build_zip( [ [ 'theme.json' => $meta ] ] ), $token );
    };
    my $reads = sub {
        return 0 unless open my $g, '<', $gets;
        my @l = <$g>;
        close $g;
        return scalar @l;
    };

    my $r = $refuse->('studio');
    is( $r->{kind}, 'missing-layout', 'a layout the repository lists: refused as missing-layout' );
    ok( $r->{offered}, '...and offered is true' );
    like( $r->{error}, qr/The repository offers it\./, '...the text says so' );
    is_deeply( $r->{install_with}, [ { action => 'layout-install', layout => 'studio' } ],
        '...and names the call that installs it' );
    like( $r->{next} // '', qr/install_layout layout:'studio', then install_theme again/, '...and what follows' );
    is( $reads->(), 1, 'one read of the repository' );
    like( do { open my $g, '<', $gets or die $!; local $/; <$g> },
        qr{/Test/layouts/main/manifest\.json 5\n}, '...of its manifest, with a 5 second timeout' );
    ok( !-e "$docroot/lazysite/layouts/studio", 'and nothing was installed' );

    unlink $gets;
    $r = $refuse->('nowhere');
    is( $r->{kind}, 'missing-layout', 'a layout the repository does not list: refused as missing-layout' );
    ok( exists $r->{offered} && !$r->{offered}, '...and offered is false' );
    like( $r->{error}, qr/The repository does not offer it; check layouts_repo\./, '...the text says so' );
    ok( !exists $r->{install_with}, '...and no install is offered' );

    $r = $refuse->( 'studio', 'nowhere' );
    ok( exists $r->{offered} && !$r->{offered}, 'two missing, one not listed: offered is false' );
    is_deeply( $r->{missing}, [ 'studio', 'nowhere' ], '...both named' );

    $r = $refuse->('default');
    is( $r->{ok}, 1, 'an installed layout is not refused' );
    is( $reads->(), 2, 'and the repository was read only for the two refusals' );

    # The repository cannot be read: the refusal is complete without it.
    local $EXTRA_ENV{LAZYSITE_TEST_MANIFEST} = "$docroot/no-such-manifest.json";
    $r = $refuse->('studio');
    is( $r->{kind}, 'missing-layout', 'a manifest that cannot be read: still refused as missing-layout' );
    ok( !exists $r->{offered}, '...offered is absent' );
    like( $r->{error}, qr/missing layout\(s\): studio\. A layout is installed before a theme/,
        '...and the text is complete' );
    ok( !exists $r->{install_with}, '...with no install offered' );
}

# --- 5. Missing theme.json → rejected ---
{
    my $zipbytes = build_zip([
        [ 'main.css' => "/* */\n" ],
    ]);
    my $r = api_post( 'theme-upload', 'no-json.zip', $zipbytes, $token );
    is( $r->{ok}, 0, 'zip without theme.json rejected' );
    like( $r->{error} // '', qr/theme\.json/, 'error mentions theme.json' );
}

done_testing();
