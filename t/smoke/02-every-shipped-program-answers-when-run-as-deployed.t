#!/usr/bin/perl
# SM1554: EVERY SHIPPED PROGRAM ANSWERS WHEN IT IS RUN AS DEPLOYED.
#
# n981: lazysite-odoo.pl refused every API.batch in the field because a
# file-scope assignment sat below the line that runs main(). Every test loaded the
# file with `require`, so none ran it as the web server does. This test installs
# the checkout into a scratch root with install.pl, as a release is installed, and
# runs what was installed, as a child, the way it is deployed:
#
#   - each top-level CGI (lazysite-*.pl in the cgi-bin) with a CGI environment:
#     it answers with a status line and a header block, and does not crash;
#   - each shipped tool, in its plain form: --help, or no arguments where that is
#     a refusal: it prints something and exits as a usage text does;
#   - through the installed processor, a page, a static file (by the front door,
#     as a one-rule site serves it) and an API answer.
#
# WHAT IS RUN COMES FROM THE INSTALL: the release manifest names every file with
# the place it is installed to; the CGIs are the entries installed to the cgi-bin,
# the tools those installed to the tools directory. No list of programs is kept
# here, so a new program is covered without an edit.
#
# The release is staged from the manifest too (every file it lists, with
# install.pl and the manifest, which is what a tarball holds), because install.pl
# reads the manifest from beside itself and refuses a tree without one. The
# manifest is the builder's (tools/build-manifest.pl --staged) through the shared
# cache, so it is built once per tree state.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Copy     ();
use File::Basename qw(dirname basename);
use JSON::PP       qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir run_child env_passthrough);
use ManifestCache qw(cached_manifest);

my $root = repo_root();

# The scratch root: <t>/site/public_html is the docroot, and the layout the
# installer makes beside it (cgi-bin, tools, lib, extensions) stays inside <t>.
my $docroot = site_tempdir();
my $site    = dirname($docroot);
my $cgibin  = "$site/cgi-bin";
my $installed_tools = "$site/tools";
my $stage   = dirname($site) . '/stage';
make_path( $cgibin, $stage );

# ---- the release, staged from its manifest ------------------------------------
my $mf_path = cached_manifest( root => $root );
my $manifest = do {
    open my $fh, '<:raw', $mf_path or die "cannot read $mf_path: $!";
    local $/;
    decode_json(<$fh>);
};
my @files = @{ $manifest->{files} };
cmp_ok( scalar @files, '>', 100, 'the release manifest lists the release' );

my $copied = 0;
for my $e (@files) {
    my ( $from, $to ) = ( "$root/$e->{path}", "$stage/$e->{path}" );
    make_path( dirname($to) );
    File::Copy::copy( $from, $to ) or die "cannot stage $e->{path}: $!";
    chmod( ( stat $from )[2] & 07777, $to );
    $copied++;
}
File::Copy::copy( $mf_path, "$stage/release-manifest.json" ) or die "cannot stage the manifest: $!";
is( $copied, scalar @files, 'every file the manifest lists is staged' );

# ---- the install, as a release is installed -----------------------------------
my $group = getgrgid( $) + 0 ) // ( $) + 0 );
my $inst = run_child(
    [ $^X, "$stage/install.pl", '--mode', 'provision', '--docroot', $docroot,
        '--cgibin', $cgibin, '--serving-group', $group ],
    stderr => 'merge',
);
my $irc = $inst->{status} >> 8;

# 4: installed, and the health check named a fault the test user cannot fix.
ok( $irc == 0 || $irc == 4, "install.pl installs the staged release (exit $irc)" )
    or diag( $inst->{out} );

# ---- what the install shipped, from the manifest ------------------------------
my ( @cgi, @tools );
for my $e (@files) {
    my $to = $e->{install_to};
    next unless defined $to;
    if ( $to =~ m{\A\{CGIBIN\}/(lazysite-[^/]+\.pl)\z} ) {
        push @cgi, $1;
    }
    elsif ( $to =~ m{\A\{DOCROOT\}/\.\./tools/([^/]+\.(?:pl|sh))\z} ) {
        push @tools, $1;
    }
}
@cgi   = sort @cgi;
@tools = sort @tools;
cmp_ok( scalar @cgi,   '>=', 5, 'the manifest installs CGIs to the cgi-bin: ' . scalar(@cgi) );
cmp_ok( scalar @tools, '>=', 5, 'the manifest installs tools: ' . scalar(@tools) );

# A crash is what perl or the shell says when the program did not start.
my $CRASH = qr/Can't locate|syntax error|Compilation failed|Global symbol|Undefined subroutine|Can't (?:exec|open perl)|command not found|Permission denied|Illegal division|Can't use string/;

my %base_env = (
    PATH              => '/usr/bin:/bin',
    env_passthrough(),
    GATEWAY_INTERFACE => 'CGI/1.1',
    SERVER_PROTOCOL   => 'HTTP/1.1',
    SERVER_NAME       => 'example.com',
    HTTP_HOST         => 'example.com',
    SERVER_PORT       => 80,
    REMOTE_ADDR       => '203.0.113.5',
    DOCUMENT_ROOT     => $docroot,
    LAZYSITE_CGIBIN   => $cgibin,
);

# One request through an installed CGI, as a child. ( status, headers, body, stderr )
sub cgi_hit {
    my ( $file, %o ) = @_;
    my $uri = $o{uri} // '/';
    local %ENV = (
        %base_env,
        REQUEST_METHOD  => 'GET',
        REQUEST_URI     => $uri,
        REDIRECT_URL    => $uri,
        QUERY_STRING    => '',
        SCRIPT_FILENAME => "$cgibin/$file",
    );
    my $r = run_child( ["$cgibin/$file"], stderr => 'pipe' );
    my ( $head, $body ) = split /\r?\n\r?\n/, $r->{out}, 2;
    $head //= '';
    my ($st) = $head =~ /^Status:\s*(\d{3})/mi;
    $st = 200 if !defined $st && $head =~ /^Content-Type:/mi;
    my $err = join '', grep { !/\ADevel::Cover:/ } split /^/m, $r->{err};
    return ( $st, $head, $body // '', $err, $r->{status} >> 8 );
}

# ---- each CGI, as the web server runs it --------------------------------------
for my $f (@cgi) {
    ok( -x "$cgibin/$f", "$f is installed in the cgi-bin and executable" );
    my ( $st, $head, $body, $err, $rc ) = cgi_hit($f);
    ok( defined $st && $st != 500,
        "$f answers a request with a status line (" . ( $st // 'none' ) . ')' )
        or diag( "head: $head\nstderr: $err" );
    unlike( "$err$head", $CRASH, "$f starts: no crash on the way" );
    ok( length($head) && ( length($body) || $st =~ /\A(?:204|30\d|404)\z/ || $head =~ /^Content-Length:\s*0/mi ),
        "$f answers with something" )
        or diag("status $st, no body");
}

# ---- each tool, in its plain form ---------------------------------------------
# --help, and where a tool takes it for an unknown argument, no arguments. A
# usage text or a refusal exits 0, 1 or 2 (or dies, 255, with a usage or a "required" message), prints something and
# does not crash. No tool here is handed a docroot: none is asked to do work.
for my $t (@tools) {
    my $path = "$installed_tools/$t";
    ok( -f $path, "$t is installed in the tools directory" ) or next;
    my @cmd = $t =~ /\.pl\z/ ? ( $^X, $path ) : ( 'bash', $path );
    my $ok;
    my $said = '';
    for my $args ( ['--help'], [] ) {
        local %ENV = ( PATH => '/usr/bin:/bin', env_passthrough() );
        my $r = run_child( [ @cmd, @$args ], stderr => 'merge' );
        my $rc = $r->{status} >> 8;
        my $out = join '', grep { !/\ADevel::Cover:/ } split /^/m, $r->{out};
        $said = "[@$args] exit $rc: $out";
        my $sig = $r->{status} & 127;
        next if $sig || $out !~ /\S/ || $out =~ $CRASH;
        # --help is an answer at 0; no arguments is an answer at a refusal's status.
        if ( @$args ? $rc == 0 : $rc =~ /\A[012]\z/ || $out =~ /usage|required|expected/i ) { $ok = 1; last }
    }
    ok( $ok, "$t answers in its plain form" ) or diag($said);
}

# ---- a page, a static file and an API answer, through the installed processor -
# The page and the API are two of the installed starter's own pages (search-index
# is an api: page that answers JSON); the static file is the first the manifest
# installs under the docroot's assets, and is asked for through the front door,
# which hands a docroot static to the processor.
{
    my ( $st, $head, $body, $err ) = cgi_hit( 'lazysite-processor.pl', uri => '/forgot' );
    is( $st, 200, 'the processor serves a page' ) or diag("$head\n$err");
    like( $head, qr{^Content-Type:\s*text/html}mi, 'as HTML' );
    like( $body, qr/<html/i, 'with a document in it' );

    ( $st, $head, $body, $err ) = cgi_hit( 'lazysite-processor.pl', uri => '/search-index' );
    is( $st, 200, 'the processor serves an API answer' ) or diag("$head\n$err");
    like( $head, qr{^Content-Type:\s*application/json}mi, 'as JSON' );
    ok( eval { ref decode_json($body) }, 'and it parses' ) or diag($body);

    my ($asset) = sort grep { m{\A\{DOCROOT\}/assets/[^/]+\.(?:css|js)\z} } map { $_->{install_to} // '' } @files;
    ok( defined $asset, 'the manifest installs a static asset to the docroot' ) or $asset = '{DOCROOT}/assets/x';
    ( my $rel = $asset ) =~ s{\A\{DOCROOT\}}{};
    ( $st, $head, $body, $err ) = cgi_hit( 'lazysite-front.pl', uri => $rel );
    is( $st, 200, "the front door serves the static file $rel" ) or diag("$head\n$err");
    like( $head, qr{^Content-Type:\s*(?:text/css|text/javascript)}mi, 'with its content type' );
    open my $sf, '<:raw', "$docroot$rel" or die "cannot read $docroot$rel: $!";
    my $shipped = do { local $/; <$sf> };
    close $sf;
    ok( $body eq $shipped && length $shipped, 'and its bytes' );
}

done_testing;
