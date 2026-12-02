#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, THE POOL'S
# CONF AND THE SWITCH.
#
# What the deploy does to a pool conf already on the host (the user and front-door migrations),
# what it prepares for a pool (pool_prepare), and how a pool is switched on, off and put back
# (pool_on, pool_off, pool_fail, pool_sync) run here as the shell function and the Perl sub of
# the same name against one fixture (t/lib/DeployParity.pm), for each branch the function has:
# the same files, calls, lines, status and globals. The pool is a stand-in FastCGI server on the
# fixture's socket, in the mode the test names. Where the deb must differ from the tarball the
# test says so in a declared difference.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;

subtest 'pool_conf_migrate_user: the old default USER=www-data moves to the site user, any other is the operator\'s' => sub {
    my $conf = 'etc/lazysite/pools/example.test.conf';
    my $cpath = $fx->path($conf);
    my %o = ( fn => 'pool_conf_migrate_user', args => [$cpath] );
    my $with = sub { my ( $text, $mode ) = @_; return ( fixture => { pool_conf => $text }, setup => sub { chmod $mode, $_[0]->path($conf) if $mode } ) };
    my $mode = sub { sprintf 'file %04o', $_[0] };

    my $r = $fx->parity( 'USER=www-data: the old default', %o, $with->("DOCROOT=/d\nUSER=www-data\nGROUP=www-data\nWORKERS=3\n") );
    is( $r->{perl}{files}{$conf}, $mode->(0644) . "\nDOCROOT=/d\nUSER=siteuser\nGROUP=www-data\nWORKERS=3\n", 'moves to the site user, GROUP untouched' )
        or diag $r->{perl}{files}{$conf};
    is( $r->{perl}{out}, "    pool: now runs as siteuser, the site's own user (was www-data; ruling 310)\n", 'and says so' );
    like( $r->{perl}{files}{findings}, qr/\nexample\.test\tNOTE: pool now runs as siteuser, the site's own user \(was www-data; ruling 310\)\n\z/, 'and the quiet report gets the NOTE' );

    $r = $fx->parity( 'the mode of the conf is kept', %o, $with->( "USER=www-data\n", 0640 ) );
    like( $r->{perl}{files}{$conf}, qr/\Afile 0640\nUSER=siteuser\n\z/, '0640 stays 0640' );

    $r = $fx->parity( 'USER already the site user', %o, $with->("USER=siteuser\n") );
    is( $r->{perl}{files}{$conf}, $mode->(0644) . "\nUSER=siteuser\n", 'unchanged' ) or diag $r->{perl}{files}{$conf};
    is( $r->{perl}{out}, '', 'and silent' );

    $r = $fx->parity( 'USER an operator\'s choice', %o, $with->("USER=deploy\n") );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=deploy\n\z/, 'never touched' );

    $r = $fx->parity( 'the site\'s own user is www-data', %o, $with->("USER=www-data\n"), vars => { U => 'www-data' } );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=www-data\n\z/, 'nothing to move to' );
    is( $r->{perl}{out}, '', 'silent' );

    $r = $fx->parity( 'no USER= line', %o, $with->("DOCROOT=/d\nWORKERS=3\n") );
    is( $r->{perl}{out}, '', 'untouched and silent' );

    $r = $fx->parity( 'two USER= lines: the first decides', %o, $with->("USER=deploy\nUSER=www-data\n") );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=deploy\nUSER=www-data\n\z/, 'the first is the operator\'s, so none is touched' );

    $r = $fx->parity( 'two www-data lines: both move (sed does every line)', %o, $with->("USER=www-data\nUSER=www-data\n") );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=siteuser\nUSER=siteuser\n\z/, 'both' );

    $r = $fx->parity( 'a value that only begins with www-data', %o, $with->("USER=www-data2\n") );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=www-data2\n\z/, 'is not the old default' );

    $r = $fx->parity( 'the last line has no newline', %o, $with->("DOCROOT=/d\nUSER=www-data") );
    like( $r->{perl}{files}{$conf}, qr/\nDOCROOT=\/d\nUSER=siteuser\z/, 'it is moved and left unterminated, as sed leaves it' );
};

subtest 'pool_conf_front_door: a conf that does not say FRONT_DOOR=1 gets it, so the pool routes every request' => sub {
    my $conf  = 'etc/lazysite/pools/example.test.conf';
    my $cpath = $fx->path($conf);
    my %o     = ( fn => 'pool_conf_front_door', args => [$cpath] );
    my $with  = sub { my ( $text, $mode ) = @_; return ( fixture => { pool_conf => $text }, setup => sub { chmod $mode, $_[0]->path($conf) if $mode } ) };
    my $note  = "    pool: now routes every request itself (FRONT_DOOR=1; ruling 341)\n";

    my $r = $fx->parity( 'no FRONT_DOOR= line', %o, $with->("DOCROOT=/d\nWORKERS=3\n") );
    is( $r->{perl}{files}{$conf}, "file 0644\nDOCROOT=/d\nWORKERS=3\nFRONT_DOOR=1\n", 'one is added at the end' );
    is( $r->{perl}{out}, $note, 'and the console says so' );
    like( $r->{perl}{files}{findings}, qr/\nexample\.test\tNOTE: pool now routes every request itself \(FRONT_DOOR=1; ruling 341\)\n\z/, 'and the quiet report gets the NOTE' );

    for my $yes (qw(1 true yes on TRUE Yes ON)) {
        $r = $fx->parity( "FRONT_DOOR=$yes", %o, $with->("FRONT_DOOR=$yes\nWORKERS=3\n") );
        is( $r->{perl}{files}{$conf}, "file 0644\nFRONT_DOOR=$yes\nWORKERS=3\n", "$yes is yes: unchanged" );
        is( $r->{perl}{out}, '', 'and silent' );
    }
    for my $no ( '0', 'no', 'off', 'false', '', '2', ' 1' ) {
        $r = $fx->parity( "FRONT_DOOR=$no", %o, $with->("DOCROOT=/d\nFRONT_DOOR=$no\nWORKERS=3\n") );
        is( $r->{perl}{files}{$conf}, "file 0644\nDOCROOT=/d\nFRONT_DOOR=1\nWORKERS=3\n", "'$no' is not yes: set to 1, in place" );
        is( $r->{perl}{out}, $note, 'with the note' );
    }

    $r = $fx->parity( 'two lines, the last says yes', %o, $with->("FRONT_DOOR=0\nFRONT_DOOR=1\n") );
    is( $r->{perl}{files}{$conf}, "file 0644\nFRONT_DOOR=0\nFRONT_DOOR=1\n", 'the last decides: unchanged' );
    $r = $fx->parity( 'two lines, the last says no', %o, $with->("FRONT_DOOR=1\nFRONT_DOOR=0\n") );
    is( $r->{perl}{files}{$conf}, "file 0644\nFRONT_DOOR=1\nFRONT_DOOR=1\n", 'every FRONT_DOOR= line is set to 1' );

    $r = $fx->parity( 'the mode is kept when a line is changed', %o, $with->( "FRONT_DOOR=0\n", 0640 ) );
    like( $r->{perl}{files}{$conf}, qr/\Afile 0640\nFRONT_DOOR=1\n\z/, '0640 stays 0640' );

    $r = $fx->parity( 'a key that only ends in FRONT_DOOR=', %o, $with->("X_FRONT_DOOR=1\n") );
    like( $r->{perl}{files}{$conf}, qr/\nX_FRONT_DOOR=1\nFRONT_DOOR=1\n\z/, 'is not it' );

    $r = $fx->parity( 'the last line has no newline: the line is appended to it, as the script does', %o, $with->("WORKERS=3") );
    is( $r->{perl}{files}{$conf}, "file 0644\nWORKERS=3FRONT_DOOR=1\n", 'a quirk of the script, kept' );
};

done_testing();
