#!/usr/bin/perl
#
# SM1599: THE WIRING, RUN FOR REAL. The verb's own argv (the real `_install_argv` of
# lazysite-cli.pl, taken from its text) is handed to the real install.pl, and the groups of what
# it laid are read back from disk. The web server's group is named through LAZYSITE_WEB_GROUP, so
# that a group the test user is really in stands in for www-data.
#
#   1. provision into a docroot in its owner's primary group: the tree is in the web group;
#   2. a reinstall with no group named, after that, lays a file again in the TREE's group, not
#      the web group: an upgrade never takes the default;
#   3. provision into a docroot in a group of its own (another group the user is in): that group
#      is kept, and nothing is moved to the web group.
#
# Where the host gives the user fewer groups, the assertions that need them hold trivially (the
# groups are one number); t/tools/1012 asserts the same rule with the groups injected.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Find ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_manifest_guard site_tempdir);

my $ROOT = "$FindBin::Bin/../..";
my $MF   = repo_manifest_guard();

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

my $cli = slurp("$ROOT/tools/lazysite-cli.pl");
my $ccode = join "\n\n", map { sub_text( $cli, $_ ) } qw(_default_serving_group _install_argv);
eval "package CliSeam; use strict; use warnings;\n"
    . "sub fail { die \@_ } sub payload_root { '$ROOT' } sub invoked_as { 'lazysite' }\n$ccode\n1;" or die $@;

my $primary = ( split ' ', $( )[0];
my ( $web, $custom ) = grep { $_ != $primary } split ' ', $);
$web //= $primary;
my $webname = getgrgid($web) // die "the group $web has no name here\n";
$ENV{LAZYSITE_WEB_GROUP} = $webname;

my $t = site_tempdir() =~ s{/site/public_html\z}{}r;
chmod 0755, $t;

sub run {
    my (@cmd) = @_;
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    my $r = TestHelper::run_child( \@cmd, stderr => 'merge' );
    return ( $r->{out}, $r->{status} >> 8 );
}

sub site {
    my ( $leaf, $group ) = @_;
    my $d = "$t/$leaf";
    make_path( "$d/public_html", "$d/cgi-bin" );
    chmod 0755, $d;
    chmod 0775, "$d/public_html";
    chown -1, $group, "$d/public_html" or die "chgrp $d: $!" if defined $group;
    return ( "$d/public_html", "$d/cgi-bin" );
}

# The real verb's argv for $mode, run.
sub via_verb {
    my ( $mode, $doc, $cgi ) = @_;
    my @argv = CliSeam::_install_argv( $doc, $cgi, mode => $mode, ( $mode eq 'provision' ? ( domain => 'x.example' ) : () ) );
    push @argv, '--domain', 'x.example' if $mode eq 'provision';
    push @argv, '--health-check-by-caller';
    return run(@argv);
}

# ---- 1. provision: the web group, from the docroot in its owner's primary group ----
my ( $doc, $cgi ) = site( 'a', undef );
my ( $out, $rc )  = via_verb( 'provision', $doc, $cgi );
is( $rc, 0, 'provision, run through the verb\'s argv, exits 0' ) or diag $out;
is( ( stat "$doc/lazysite" )[5], $web, 'lazysite/ is in the web group' );
ok( ( stat "$doc/lazysite" )[2] & 02000, 'and setgid' );

# ---- 2. a reinstall follows the tree ----
my $gone = "$cgi/lazysite-auth.pl";
ok( unlink($gone), 'an engine file is removed so that the reinstall lays it again' );
( $out, $rc ) = via_verb( 'reinstall', $doc, $cgi );
is( $rc, 0, 'a reinstall with no group named exits 0' ) or diag $out;
ok( -f $gone, 'the file is laid again' );
is( ( stat $gone )[5], ( stat $doc )[5], 'in the docroot\'s group, not the web group: an upgrade never takes the default' );

# ---- 3. a docroot in a group of its own keeps it ----
if ( defined $custom ) {
    my ( $d3, $c3 ) = site( 'b', $custom );
    ( $out, $rc ) = via_verb( 'provision', $d3, $c3 );
    is( $rc, 0, 'provision into a custom-group docroot, run through the verb, exits 0' ) or diag $out;
    my @moved;
    File::Find::find( {
            no_chdir => 1,
            wanted   => sub {
                return if -l $File::Find::name || $File::Find::name eq $d3;
                push @moved, $File::Find::name if ( lstat $File::Find::name )[5] == $web;
            },
        },
        $d3
    );
    is_deeply( \@moved, [], 'nothing under it was moved to the web group' ) or diag explain [ @moved[ 0 .. ( $#moved > 4 ? 4 : $#moved ) ] ];
    is( ( stat "$d3/lazysite" )[5], $custom, 'lazysite/ keeps the docroot\'s own group' );
}
else {
    note('the host gives this user no second group besides the web group: the custom-group case is asserted by t/tools/1012');
    pass('nothing to build the custom-group fixture from on this host');
}

done_testing();
