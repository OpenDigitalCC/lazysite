#!/usr/bin/perl
# tools/bench/phase0/p0-install.pl - stage this checkout as a release and install it, with
# install.pl, into a scratch site the phase-0 measurements then use.
#
#   p0-install.pl --root CHECKOUT --work DIR [--dry-run]
#
# It makes DIR/stage (the checkout's files as the manifest lists them, plus release-manifest.json,
# built by tools/build-manifest.pl), DIR/site/public_html, DIR/site/cgi-bin and the rest of the
# install's layout, enables the extensions the engine ships (all but app-offline, which would
# take the site offline), rebuilds the hook index, adds an operator, a connector and a WebDAV
# account, and writes DIR/env.json for the other scripts. Nothing outside DIR is written.
# It needs no root. --dry-run stages and asks install.pl for its plan (install.pl --dry-run) and
# changes nothing in the site; it is what --self-test runs.
use strict;
use warnings;
use File::Basename qw(dirname);
use File::Copy     ();
use File::Path     qw(make_path);
use Getopt::Long   ();
use IPC::Open3     ();
use JSON::PP       ();
use MIME::Base64   ();
use POSIX          ();
use Symbol         ();
use Digest::SHA    qw(hmac_sha256_hex);

my %opt = ( root => '', work => '', dry => 0 );
Getopt::Long::GetOptions( 'root=s' => \$opt{root}, 'work=s' => \$opt{work}, 'dry-run' => \$opt{dry} )
    or die "usage: p0-install.pl --root CHECKOUT --work DIR [--dry-run]\n";
my ( $ROOT, $WORK ) = @opt{qw(root work)};
die "p0-install: --root and --work are required\n" unless length $ROOT && length $WORK;
die "p0-install: $ROOT is not a lazysite checkout (no install.pl)\n" unless -f "$ROOT/install.pl";

unshift @INC, "$ROOT/lib", "$ROOT/tools/lib";
require InstallRig;
require Lazysite::Paths;
require Lazysite::Extensions;
require Lazysite::Extensions::Hooks;

sub run {
    my (@cmd) = @_;
    my $err   = Symbol::gensym();
    my $pid   = IPC::Open3::open3( my $in, my $out, $err, @cmd );
    close $in;
    my $o = do { local $/; <$out> } // '';
    my $e = do { local $/; <$err> } // '';
    waitpid $pid, 0;
    return ( $? >> 8, $o . $e );
}

make_path( "$WORK/stage", "$WORK/site/public_html", "$WORK/site/cgi-bin" );
my $stage   = "$WORK/stage";
my $docroot = "$WORK/site/public_html";
my $cgibin  = "$WORK/site/cgi-bin";
my $site    = "$WORK/site";

# 1. The manifest, as the release build writes it, and the files it lists, staged.
my ( $rc, $out ) = run( $^X, "$ROOT/tools/build-manifest.pl", '--staged', $ROOT, '--out', "$WORK/manifest.json" );
die "p0-install: build-manifest.pl refused (exit $rc): $out\n" if $rc != 0;
my $manifest = JSON::PP::decode_json( do { open my $f, '<:raw', "$WORK/manifest.json" or die $!; local $/; <$f> } );
my $copied = 0;
for my $e ( @{ $manifest->{files} } ) {
    my ( $from, $to ) = ( "$ROOT/$e->{path}", "$stage/$e->{path}" );
    make_path( dirname($to) );
    File::Copy::copy( $from, $to ) or die "p0-install: cannot stage $e->{path}: $!\n";
    chmod( ( stat $from )[2] & 07777, $to );
    $copied++;
}
File::Copy::copy( "$WORK/manifest.json", "$stage/release-manifest.json" ) or die "p0-install: manifest: $!\n";
print "p0-install: staged $copied files\n";

# 2. The install, as the installer does it.
my $group = getgrgid( $) + 0 ) // ( $) + 0 );
my @inst = ( $^X, "$stage/install.pl", '--mode', 'provision', '--docroot', $docroot, '--cgibin', $cgibin,
    '--serving-group', $group );
push @inst, '--dry-run' if $opt{dry};
( $rc, $out ) = run(@inst);
# 4: installed, with a health-check note the scratch user cannot act on (the smoke test accepts it too).
die "p0-install: install.pl exited $rc:\n$out\n" unless $rc == 0 || $rc == 4;
if ( $opt{dry} ) {
    print "p0-install: install.pl --dry-run accepts the stage (exit $rc)\n";
    exit 0;
}
print "p0-install: install.pl provisioned the site (exit $rc)\n";
if ( $rc == 4 ) {
    print "p0-install: exit 4 is install.pl's own code for 'installed, and the health check finds the site not yet serviceable' (install.pl, the comment 'EXIT 4, NOT 1'): the files are laid. Surfaces that fail are reported as failed rows. The health check lines:\n";
    print "    $_\n" for grep { /WARN|FAIL|\[\d+\]|not serviceable/i } split /\n/, $out;
}

# 2b. The docroot mode the installer expects (lazysite-check FAILs a docroot that is not group-writable: "the CGI
# cannot save anything"). Every request here runs as this user, who owns the docroot, so the page cache and the history
# commit write regardless; the mode is set anyway, by the site's own checker, so the health check is clean.
{
    my ( $crc, $cout ) = run( $^X, "$site/tools/lazysite-check.pl", '--docroot', $docroot, '--fix' );
    printf "p0-install: lazysite-check --fix exit %d; docroot mode now %04o\n", $crc, ( stat $docroot )[2] & 07777;
    print "    $_\n" for grep { /FAIL/ } split /\n/, $cout;
}

# 3. The site's config: the measured surfaces on, the extensions the engine ships enabled.
my $LZ      = Lazysite::Paths::lazysite_dir($docroot);
my $ext_dir = Lazysite::Extensions::extensions_dir($site);
opendir my $dh, $ext_dir or die "p0-install: $ext_dir: $!\n";
my $have_sqlite = eval { require DBI; require DBD::SQLite; require YAML::PP; 1 } ? 1 : 0;
my @ext = sort grep { /\A[A-Za-z0-9_-][A-Za-z0-9_.-]*\.pl\z/ && $_ ne q(app-offline.pl) && ( $have_sqlite || $_ ne q(data.pl) ) } readdir $dh;
closedir $dh;
my $conf_path = "$LZ/lazysite.conf";
my $conf = -f $conf_path ? do { open my $f, '<:utf8', $conf_path or die $!; local $/; <$f> } : '';
my %set = (
    server_timing       => 'on',
    manager             => 'enabled',
    control_api_enabled => 'true',
    mcp_enabled         => 'true',
    webdav_enabled      => 'true',
    git_history         => 'enabled',
);
my @keep;
my $skip_block = 0;
for my $l ( split /\n/, $conf ) {
    if ( $l =~ /^extensions\s*:\s*$/ ) { $skip_block = 1; next }
    if ($skip_block) { next if $l =~ /^\s+-\s/; $skip_block = 0 }
    next if grep { $l =~ /^\Q$_\E\s*:/ } keys %set;
    push @keep, $l;
}
my $new = join( "\n", @keep ) . "\n" . join( '', map { "$_: $set{$_}\n" } sort keys %set )
    . "extensions:\n" . join( '', map { "  - extensions/$_\n" } @ext );
InstallRig::put( $conf_path, $new );
print 'p0-install: ' . scalar(@ext) . " extensions enabled\n";

# The secret before anything is signed, as the bench rig does.
InstallRig::put( "$LZ/auth/.secret", 'b' x 64 );
chmod 0600, "$LZ/auth/.secret";

# 4. Accounts, through the installed user tool.
my $cli = sub { InstallRig::users_cli( $site, $docroot, @_ ) };
$cli->( 'setup-sysop', '--user',  'bench', 'bench-pw-0123456789' );
$cli->( 'add',         'agent',   'agent-pw-0123456789' );
$cli->( 'group-add',   'agent',   'g-agent' );
$cli->( 'group-set',   'g-agent', 'mcp', 'on' );
my $token = InstallRig::users_api( $site, $docroot, { action => 'token', username => 'agent' } )->{token} // '';
$cli->( 'add',       'davuser', 'dav-pw-0123456789' );
$cli->( 'group-add', 'davuser', 'g-dav' );
$cli->( 'group-set', 'g-dav',   $_, 'on' ) for qw(webdav manage_content);
my $ctoken = InstallRig::users_api( $site, $docroot, { action => 'token', username => 'bench' } )->{token} // '';
my $payload = 'bench:' . int( time() ) . ':';

# 5. The hook index, as the manager writes it when extensions are switched on.
( $rc, $out ) = run( $^X, "-I$site/lib", '-MLazysite::Manager::Extensions', '-e',
    'exit Lazysite::Manager::Extensions::rebuild_hook_index_main(@ARGV)', $docroot );
print "p0-install: hook index rebuilt (exit $rc)\n";
my $index = "$LZ/" . do { no warnings "once"; $Lazysite::Extensions::Hooks::INDEX_FILE };

# 6. A reference page for the cache-hit and history measurements: about 4 KB of Markdown with a
# list, a table, code and links, as a content page is.
my $para = "Lazysite renders this page once and then serves it from its cache. This paragraph has "
    . "**bold**, *italic*, `code` and a [link](/about) so that the Markdown pass has something to do.\n\n";
my $body = "---\ntitle: Reference page\n---\n\n# Reference page\n\n" . ( $para x 8 )
    . "| one | two | three |\n|---|---|---|\n| a | b | c |\n| d | e | f |\n\n- first\n- second\n- third\n\n"
    . "```\nsome code\n```\n";
InstallRig::put( "$docroot/p0-ref.md", $body );

my %env = (
    root    => $ROOT,
    site    => $site,
    docroot => $docroot,
    cgibin  => $cgibin,
    lz      => $LZ,
    stage   => $stage,
    index   => $index,
    secret  => 'b' x 64,
    cookie  => 'lazysite_auth=' . $payload . ':' . hmac_sha256_hex( $payload, 'b' x 64 ),
    token   => $token,
    control => 'Basic ' . MIME::Base64::encode_base64( "bench:$ctoken",             '' ),
    dav     => 'Basic ' . MIME::Base64::encode_base64( 'davuser:dav-pw-0123456789', '' ),
    extensions => [@ext],
    sqlite     => $have_sqlite,
);
InstallRig::put( "$WORK/env.json", JSON::PP->new->canonical->pretty->encode( \%env ) );
print "p0-install: wrote $WORK/env.json\n";
exit 0;
