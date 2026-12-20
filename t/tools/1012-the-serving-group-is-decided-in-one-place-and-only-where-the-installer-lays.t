#!/usr/bin/perl
#
# SM1599: THE SERVING GROUP IS DECIDED BY ONE RULE, AND ONLY WHERE THE INSTALLER LAYS.
#
# t/tools/1009 and 1013 run the real installer, which on a host where the test user has ONE
# group cannot tell "the serving group" from "the docroot's group": they are the same number.
# This file does not depend on how many groups the host gives the user. It takes the decision
# subs out of install.pl and lazysite-cli.pl as text, runs them in scratch packages with the
# process's group list, its effective uid and the docroot owner's primary group INJECTED
# (each injection must match, or the test dies: a rewritten sub that no longer matches would
# otherwise run on the real values), and records the chown the installer would make.
#
# The rule: with no --serving-group, PROVISION and --restore-full take the web server's group
# for a docroot not yet made or in its owner's own primary group (the case that left the tree
# in the wrong group), and keep a docroot in any other group as it is - for root and a member
# alike. An upgrade or reinstall never takes the default. A group named is used in every mode,
# and a non-root user outside it is refused with the one root command.
#
# The wiring is run, not only the subs: the argv `lazysite provision` builds (the real
# _install_argv) is read for its --serving-group, handed to the installer's resolver, and the
# group the installer would give a path is asserted. And the call sites in install.pl are
# pinned, so that "laying" is not passed where the mode is an upgrade.
use strict;
use warnings;
no warnings 'once';
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(site_tempdir);

my @CALLS;

BEGIN {
   # chown is recorded and not done: the group the installer ASKS for is what is asserted.
    *CORE::GLOBAL::chown = sub { push @CALLS, [@_]; return 1 };
}

my $ROOT = "$FindBin::Bin/../..";

sub slurp {
    my ($f) = @_;
    open my $fh, '<', $f or die "$f: $!";
    local $/;
    return scalar <$fh>;
}

sub sub_text {
    my ( $src, $name ) = @_;
    $src =~ /^(sub \Q$name\E \{.*?^\})/ms or die "no sub $name";
    return $1;
}

# Replace a real value with an injected one; no match is a failure.
sub inject {
    my ( $code, $re, $with, $what ) = @_;
    my $n = ( $code =~ s/$re/$with/g );
    die "injection '$what' matched nothing: the code under test changed\n" unless $n;
    return $code;
}

my $inst = slurp("$ROOT/install.pl");
my $code = join "\n\n", map { sub_text( $inst, $_ ) } qw(_process_in_gid resolve_serving_gid _web_group _default_group_applies _nf_is_root _nf_expected _open_nofollow _nf_register_root _nf_say_why _nf_say_unreadable _adopt_site_group);
$code = inject( $code, qr/\$\)/,          '$GIDS', 'the process group list' );
$code = inject( $code, qr/\$>(?=[\s;)])/, '$EUID', 'the effective uid' );
$code = inject( $code, qr/\( getpwuid \$st\[4\] \)\[3\]/, '$PRIMARY', 'the docroot owner\'s primary group' );
eval "package InstSeam; use strict; use warnings; use Fcntl qw(O_RDONLY O_NOFOLLOW O_NONBLOCK O_NOCTTY); use Errno (); use Cwd qw(abs_path); use File::Basename qw(dirname basename);\n"
    . 'our ( $SERVING_GID, $INSTALL_DOCROOT, $GROUP_ADOPT_FAILED, $GIDS, $EUID, $PRIMARY, $NF_PROC, $NF_AS_ROOT, $NF_WHY, %NF_SAID, %NF_ROOT );' . "\n$code\n1;" or die $@;

my $cli = slurp("$ROOT/tools/lazysite-cli.pl");
my $ccode = join "\n\n", map { sub_text( $cli, $_ ) } qw(_default_serving_group _install_argv);
$ccode = inject( $ccode, qr/\( getpwuid \$st\[4\] \)\[3\]/, '$PRIMARY', 'the docroot owner\'s primary group (cli)' );
eval "package CliSeam; use strict; use warnings;\nour \$PRIMARY;\n"
    . "sub fail { die \@_ } sub payload_root { '/payload' } sub invoked_as { 'lazysite' }\n$ccode\n1;" or die $@;

# ---- the host's facts: a group other than the primary for the web group where there is one ----
my $primary  = ( split ' ', $( )[0];
my ($second) = grep { $_ != $primary } split ' ', $);
my $webgid   = defined $second ? $second : $primary;
my $webname  = getgrgid($webgid) // die "the group $webgid has no name here\n";
$ENV{LAZYSITE_WEB_GROUP} = $webname;
my $user = getpwuid($>) // $>;

my $doc = site_tempdir();
my $f   = "$doc/laid.txt";
open my $fh, '>', $f or die $!;
close $fh;
my $real = ( stat $doc )[5];
$InstSeam::INSTALL_DOCROOT = $doc;
is( ( stat $f )[5], $real, 'the fixture: the path and its docroot share a group' );

# A path laid by the installer, in a docroot whose group is as injected: the group it is given, or undef.
sub laid_group {
    @CALLS = ();
    InstSeam::_adopt_site_group($f);
    return @CALLS ? $CALLS[0][1] : undef;
}

# The wiring: the verb's argv -> the installer's resolver -> what a laid path is given.
# facts: owner_primary (is the docroot "in the owner's primary group"?), euid, gids.
sub wire {
    my (%w) = @_;
    my $dr = $w{docroot} // $doc;
    $InstSeam::PRIMARY = $CliSeam::PRIMARY = $w{custom} ? $real + 4242 : $real;
    $InstSeam::EUID    = $w{euid} // $>;
    $InstSeam::GIDS    = $w{gids} // join ' ', $primary, $webgid;
    my @argv = CliSeam::_install_argv( $dr, "$dr/../cgi-bin", mode => $w{mode} );
    my ($named) = map { $argv[ $_ + 1 ] } grep { $argv[$_] eq '--serving-group' } 0 .. $#argv;
    my $o       = { docroot => $dr, serving_group => $named // '' };
    my $why     = InstSeam::resolve_serving_gid( $o, $w{mode} eq 'provision' ? 1 : 0 );
    return { named => $named, why => $why, serving => $InstSeam::SERVING_GID, given => laid_group() };
}

# ---- the rule, through the wiring ----
my $r = wire( mode => 'provision' );
is( $r->{named}, $webname, 'provision into a docroot in its owner\'s primary group: the verb names the web group' );
is( $r->{why},     undef,   'a member is not refused' );
is( $r->{serving}, $webgid, 'the installer\'s serving group is the web group' );
is( $r->{given}, ( $webgid == $real ? undef : $webgid ), 'and a laid path is given that group' );

$r = wire( mode => 'provision', docroot => "$doc/not-made-yet" );
is( $r->{named}, $webname, 'provision into a docroot not yet made: the verb names the web group' );
is( $r->{serving}, $webgid, 'and so does the installer' );

for my $euid ( $>, 0 ) {
    my $who = $euid == 0 ? 'root' : 'a member';
    $r = wire( mode => 'provision', custom => 1, euid => $euid );
    is( $r->{named}, undef, "provision into a custom-group docroot, $who: the verb names no group" );
    is( $r->{why}, undef, 'nothing is refused' );
    is( $r->{serving}, undef, 'the installer takes no default (the docroot\'s group is kept)' );
    is( $r->{given}, undef, 'and a laid path is not moved to the web group' );
}

for my $mode (qw(upgrade reinstall)) {
    $r = wire( mode => $mode );
    is( $r->{named},   undef, "$mode: the verb names no group" );
    is( $r->{serving}, undef, "$mode: the installer takes no default" );
    is( $r->{given},   undef, "$mode: a laid path keeps the tree's group" );
}

$r = wire( mode => 'provision', gids => "$primary" );
if ( $webgid == $primary ) {
    is( $r->{why}, undef, 'the web group is the primary group here: nothing to refuse' );
}
else {
    like( $r->{why}, qr/usermod -aG \Q$webname\E \Q$user\E\b/, 'a site user outside the web group is refused with the one root command' );
    is( $r->{serving}, undef, 'and no group is set' );
}

# ---- install.pl with no flag, called directly (the tarball route) ----
$InstSeam::PRIMARY = $real;
$InstSeam::EUID    = $>;
$InstSeam::GIDS    = join ' ', $primary, $webgid;
is( InstSeam::resolve_serving_gid( { docroot => $doc }, 1 ), undef, 'direct, laying, docroot in its owner\'s group: not refused' );
is( $InstSeam::SERVING_GID, $webgid, 'and takes the web group' );
$InstSeam::GIDS = "$primary";
is( InstSeam::resolve_serving_gid( { docroot => $doc }, 1 ), undef, 'direct, outside the web group: not refused (a direct run never refuses a default)' );
is( $InstSeam::SERVING_GID, ( $webgid == $primary ? $primary : undef ), 'and the default is not applied where it cannot be given' );
$InstSeam::PRIMARY = $real + 4242;
$InstSeam::EUID    = 0;
InstSeam::resolve_serving_gid( { docroot => $doc }, 1 );
is( $InstSeam::SERVING_GID, undef, 'direct, root, custom-group docroot: the docroot\'s group is kept' );
$InstSeam::PRIMARY = $real;
$InstSeam::EUID    = $>;
$InstSeam::GIDS    = join ' ', $primary, $webgid;
InstSeam::resolve_serving_gid( { docroot => $doc }, 0 );
is( $InstSeam::SERVING_GID, undef, 'direct, not laying: no default' );

# ---- a named group is used in every mode ----
$InstSeam::GIDS = join ' ', $primary, $webgid, $real + 4242;
is( InstSeam::resolve_serving_gid( { docroot => $doc, serving_group => $real + 4242 }, 0 ), undef, 'a named group the process is in: accepted in any mode' );
is( $InstSeam::SERVING_GID, $real + 4242, 'and is the serving group' );
$InstSeam::GIDS = "$primary";
like( InstSeam::resolve_serving_gid( { docroot => $doc, serving_group => $real + 4242 }, 0 ), qr/usermod -aG \Q@{[ $real + 4242 ]}\E \Q$user\E\b/, 'a named group the process is outside: refused with the command' );

# ---- the call sites ----
my @calls = $inst =~ /^[^#\n]*\bresolve_serving_gid\(([^)]*)\)/mg;
is_deeply( [ sort map { s/\s+//gr } @calls ], [ sort( '$o,$modeeq\'fresh\'', '$o,1' ) ],
    'install.pl calls the resolver twice: provision with the mode, and the restore with 1' )
    or diag explain \@calls;
like( $inst, qr/resolve_serving_gid\( \$o, \$mode eq 'fresh' \)/, 'cmd_install passes "laying" only for a fresh (provision) install' );

done_testing();
