#!/usr/bin/perl
#
# n931: `lazysite users --domain NAME` and `users --all` FAILED on every Hestia site.
#
# run_tool_per_site added `--cgibin <cgibin>` ahead of every per-site tool's own
# arguments. lazysite-users.pl does not take --cgibin and read it as its COMMAND
# ("unknown command '--cgibin'"); lazysite-acl.pl refused it as an unknown option.
# Every Hestia site has a cgibin in the registry, so both fleet forms failed on all
# of them - including the CLI's own help example.
#
# The fix is one declared table (%TOOL_TAKES_CGIBIN) of the tools that accept it.
# Chosen over teaching lazysite-users.pl --cgibin because that tool has no use for
# the value, and a flag it would accept and ignore is the next tool's trap.
#
# THE FIXTURE: a copy of the CLI beside STUB tools that print the argv they got,
# a registry of one site WITH a cgibin, and the real users tool run once as well.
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

# --- a payload of stubs ------------------------------------------------------
my $P = "$T/payload";
make_path( "$P/tools", "$P/lib" );
copy( "$root/tools/lazysite-cli.pl", "$P/tools/lazysite-cli.pl" ) or die $!;
spit( "$P/install.pl", "#!/usr/bin/perl\nprint \"ARGV: \@ARGV\\n\";\n" );
spit( "$P/VERSION",    "0.0.0\n" );
for my $t (qw(check users acl handlers)) {
    spit( "$P/tools/lazysite-$t.pl", "#!/usr/bin/perl\nprint \"ARGV: \@ARGV\\n\";\n" );
}

my $doc    = "$T/home/u1/web/a.example/public_html";
my $cgibin = "$T/home/u1/web/a.example/cgi-bin";
make_path( "$doc/lazysite/auth", $cgibin );
spit( "$doc/lazysite/lazysite.conf", "site_name: a.example\n" );
make_path("$T/registry");
my $user = ( getpwuid $< )[0];
spit( "$T/registry/a.example", "docroot=$doc\ncgibin=$cgibin\nowner=$user\nchannel=beta\npolicy=manual\n" );

local $ENV{LAZYSITE_REGISTRY_DIR} = "$T/registry";
local $ENV{LAZYSITE_HESTIA_USERS} = "$T/no-hestia";
local $ENV{LAZYSITE_HOME_BASE}    = "$T/no-home";

sub cli {
    my $cmd = shift;
    my $o   = qx($^X \Q$P/tools/lazysite-cli.pl\E $cmd 2>&1);
    return ( $? >> 8, $o );
}

# --- tools that take --cgibin still get it ----------------------------------
for my $v (qw(check handlers)) {
    my ( $rc, $out ) = cli("$v --domain a.example list");
    like( $out, qr/ARGV: --docroot \Q$doc\E --cgibin \Q$cgibin\E list/,
        "$v --domain still hands the registry's cgibin" ) or diag $out;
}

# --- tools that do not, do not ----------------------------------------------
for my $v (qw(users acl)) {
    for my $form ( '--domain a.example', '--all' ) {
        my ( $rc, $out ) = cli("$v $form list");
        my $want = $v eq "acl" ? qr/ARGV: list --docroot \Q$doc\E\n/ : qr/ARGV: --docroot \Q$doc\E list\n/;
        like( $out, $want, "$v $form hands --docroot and the command, in the order the tool reads them" )
            or diag $out;
        unlike( $out, qr/--cgibin/, "$v $form does not hand --cgibin" );
    }
}

# --- the real users tool, through the real fan-out --------------------------
{
    copy( "$root/tools/lazysite-users.pl", "$P/tools/lazysite-users.pl" ) or die $!;
    # the real tool needs the real libraries
    symlink( "$root/lib", "$P/real-lib" );
    local $ENV{PERL5LIB} = "$root/lib";
    for my $form ( '--domain a.example', '--all' ) {
        my ( $rc, $out ) = cli("users $form list");
        unlike( $out, qr/unknown command/, "the real users tool: $form does not meet --cgibin as a command" )
            or diag $out;
        is( $rc, 0, "the real users tool: $form exits 0" ) or diag $out;
    }
}

done_testing();
