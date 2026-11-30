#!/usr/bin/perl
#
# n937: `lazysite acl --domain NAME ...` never applied the domain.
#
# run_tool_per_site put `--docroot D` ahead of the caller's arguments.
# lazysite-acl.pl reads its FIRST argument as the subcommand and parses options
# after it, so it took `--docroot` for the subcommand: the call failed on every
# site, and the domain was never applied. (n931 recorded it as open.)
#
# THE FIXTURE: a copy of the CLI beside a STUB acl tool that prints the argv it
# got, and beside the REAL acl tool, run through the same fan-out. The registry
# entry carries no cgibin, so what is asserted is the order and nothing else.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Copy qw(copy);
use Cwd ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir);

plan skip_all => 'running as root - the verbs drop per site' if $> == 0;

my $root = repo_root();
my $T    = Cwd::realpath( site_tempdir() );

sub spit { my ( $p, $b ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $b; close $fh; return }

my $P = "$T/payload";
make_path( "$P/tools", "$P/lib" );
copy( "$root/tools/lazysite-cli.pl", "$P/tools/lazysite-cli.pl" ) or die $!;
spit( "$P/VERSION",    "0.0.0\n" );
spit( "$P/install.pl", "#!/usr/bin/perl\nprint \"ARGV: \@ARGV\\n\";\n" );
spit( "$P/tools/lazysite-acl.pl", "#!/usr/bin/perl\nprint \"ARGV: \@ARGV\\n\";\n" );

my $doc = "$T/home/u1/web/a.example/public_html";
make_path("$doc/lazysite/auth");
spit( "$doc/lazysite/lazysite.conf", "site_name: a.example\n" );
make_path("$T/registry");
my $user = ( getpwuid $< )[0];
spit( "$T/registry/a.example", "docroot=$doc\ncgibin=\nowner=$user\nchannel=beta\npolicy=manual\n" );

local $ENV{LAZYSITE_REGISTRY_DIR} = "$T/registry";
local $ENV{LAZYSITE_HESTIA_USERS} = "$T/no-hestia";
local $ENV{LAZYSITE_HOME_BASE}    = "$T/no-home";

sub cli {
    my $cmd = shift;
    my $o   = qx($^X \Q$P/tools/lazysite-cli.pl\E $cmd 2>&1);
    return ( $? >> 8, $o );
}

# --- the subcommand reaches the tool first ----------------------------------
for my $form ( '--domain a.example', '--all' ) {
    my ( $rc, $out ) = cli("acl $form list");
    like( $out, qr/ARGV: list --docroot \Q$doc\E\n/, "acl $form: the subcommand comes first, then --docroot" )
        or diag $out;

    ( $rc, $out ) = cli("acl $form set /private --read admin --actor root");
    like( $out, qr/ARGV: set --docroot \Q$doc\E \/private --read admin --actor root\n/,
        "acl $form: the rest of the arguments follow, in order" )
        or diag $out;
}

# --- an option where the subcommand would be is left where it was -----------
{
    my ( $rc, $out ) = cli('acl --domain a.example --help');
    like( $out, qr/ARGV: --docroot \Q$doc\E --help\n/, 'acl --domain NAME --help: no subcommand, passed through as given' )
        or diag $out;
}

# --- the real acl tool, through the real fan-out ----------------------------
{
    copy( "$root/tools/lazysite-acl.pl", "$P/tools/lazysite-acl.pl" ) or die $!;
    local $ENV{PERL5LIB} = "$root/lib";
    my ( $rc, $out ) = cli('acl --domain a.example list');
    unlike( $out, qr/unknown (?:command|subcommand|option)|Unknown option|Usage:/i,
        'the real acl tool: --domain applies the domain and reads list as its subcommand' )
        or diag $out;
    is( $rc, 0, 'the real acl tool: --domain exits 0' ) or diag $out;
}

done_testing();
