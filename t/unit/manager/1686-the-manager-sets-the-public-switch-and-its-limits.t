#!/usr/bin/perl
# SM1686 (ruled 29 December 2026, "manager sets it"): THE MANAGER SETS THE PUBLIC SWITCH
# AND ITS FOUR HOURLY LIMITS, as it sets `mcp_enabled` and the other door switches.
#
# Held here, through the real control API (lazysite-manager-api.pl) with real tokens:
#
#   - config-read lists mcp_public and the four limits, and reads a switch written by
#     hand in any spelling the engine takes as the one word the Config page's toggle
#     carries;
#   - config-set sets each, refuses each bad value naming what is taken, and leaves the
#     file as it was;
#   - a caller without the Services capability (manage_services) is refused every one of
#     the five keys, with the file as it was: the gate is the one `mcp_enabled` has, no
#     wider; a caller that holds it is not refused;
#   - the change is written to the audit trail, with the key as its target, as a change
#     of `mcp_enabled` is;
#   - the ranges are the ones lib/Lazysite/PublicCalls.pm itself accepts when it reads
#     the conf: every value config-set takes is a value PublicCalls reads as set, and
#     every value it refuses is one PublicCalls would not use.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP qw(encode_json decode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root grant_caps run_child site_tempdir);
use Lazysite::PublicCalls ();

my $root  = repo_root();
my $utool = "$root/tools/lazysite-users.pl";
my $mapi  = "$root/lazysite-manager-api.pl";

sub uapi {
    my ( $d, $p ) = @_;
    my $out = run_child( [ $^X, $utool, '--api', '--docroot', $d ], stdin => encode_json($p), stderr => 'inherit' )->{out};
    return eval { decode_json($out) } // {};
}

sub mapi {
    my ( $d, %o ) = @_;
    my $body = delete $o{body};
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}  = $d;
    $ENV{REQUEST_METHOD} = $o{REQUEST_METHOD} || 'GET';
    $ENV{CONTENT_LENGTH} = defined $body ? length($body) : 0;
    delete $ENV{HTTP_X_REMOTE_USER};
    $ENV{$_} = $o{$_} for grep { defined $o{$_} } keys %o;
    my $out = run_child( [ $^X, $mapi ], stdin => ( defined $body ? $body : '' ) )->{out};
    my ($jb) = $out =~ /\r?\n\r?\n(.*)/s;
    return eval { decode_json( $jb // '' ) } // { _raw => $out };
}
sub basic { 'Basic ' . encode_base64( "$_[0]:$_[1]", '' ) }
sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $t = <$f>; close $f; return $t // '' }
sub conf  { slurp("$_[0]/lazysite/lazysite.conf") }

my $d = site_tempdir();
make_path("$d/lazysite/auth");
open my $cf, '>', "$d/lazysite/lazysite.conf" or die $!;
print {$cf} "site_name: My Site\ncontrol_api_enabled: true\n";
close $cf;

uapi( $d, { action => 'add', username => 'weak',   password => 'x-long-enough' } );
uapi( $d, { action => 'add', username => 'strong', password => 'x-long-enough' } );
grant_caps( $d, 'weak',   'manage_config', 'api' );
grant_caps( $d, 'strong', 'manage_config', 'api', 'manage_services' );
my $wtok = uapi( $d, { action => 'token', username => 'weak' } )->{token};
my $stok = uapi( $d, { action => 'token', username => 'strong' } )->{token};
ok( $wtok && $stok, 'minted a token without manage_services and one with it' ) or do { done_testing(); exit };

my @LIMIT = qw(mcp_public_write_per_address_hour mcp_public_write_per_hour
    mcp_public_read_per_address_hour mcp_public_read_per_hour);
my @FIVE = ( 'mcp_public', @LIMIT );

sub set_as {
    my ( $who, $tok, $k, $v ) = @_;
    return mapi( $d, REQUEST_METHOD => 'POST', QUERY_STRING => 'action=config-set',
        HTTP_AUTHORIZATION => basic( $who, $tok ), body => encode_json( { key => $k, value => $v } ) );
}
sub strong_set { return set_as( 'strong', $stok, @_ ) }
sub read_cfg {
    my $r = mapi( $d, REQUEST_METHOD => 'GET', QUERY_STRING => 'action=config-read',
        HTTP_AUTHORIZATION => basic( 'strong', $stok ) );
    return $r;
}

# --- 1. config-read lists the five -------------------------------------------
{
    my $r = read_cfg();
    ok( $r->{ok}, 'config-read answers' ) or diag explain $r;
    for my $k (@FIVE) {
        ok( exists $r->{config}{$k}, "config-read lists $k" );
    }
    is( $r->{config}{mcp_public}, '', 'and mcp_public reads empty on a site that never set it' );
}

# --- 2. config-set sets each, and config-read shows it -----------------------
{
    my $r = strong_set( mcp_public => 'true' );
    ok( $r->{ok}, 'config-set sets mcp_public true' ) or diag explain $r;
    like( conf($d), qr/^mcp_public: true$/m, 'and the line is in lazysite.conf' );
    is( read_cfg()->{config}{mcp_public}, 'true', 'config-read reads it back' );

    $r = strong_set( mcp_public => 'false' );
    ok( $r->{ok}, 'config-set sets mcp_public false' );
    like( conf($d), qr/^mcp_public: false$/m, 'and the line says false' );
    is( read_cfg()->{config}{mcp_public}, 'false', 'config-read reads it back' );

    # Every spelling the engine reads as on or as off is taken, and kept as true or false.
    for my $v (qw(on yes 1 enabled TRUE On)) {
        $r = strong_set( mcp_public => $v );
        ok( $r->{ok}, "config-set takes '$v' as the engine reads it" ) or diag explain $r;
        like( conf($d), qr/^mcp_public: true$/m, "'$v' is kept as true" );
    }
    for my $v (qw(off no 0 disabled FALSE)) {
        $r = strong_set( mcp_public => $v );
        ok( $r->{ok}, "config-set takes '$v' as the engine reads it" ) or diag explain $r;
        like( conf($d), qr/^mcp_public: false$/m, "'$v' is kept as false" );
    }

    # A switch written by hand in another spelling reads as the page's toggle needs it.
    open my $fh, '>>', "$d/lazysite/lazysite.conf" or die $!;
    close $fh;
    my $text = conf($d);
    $text =~ s/^mcp_public:[^\n]*\n//mg;
    open my $w, '>', "$d/lazysite/lazysite.conf" or die $!;
    print {$w} $text, "mcp_public: yes\n";
    close $w;
    is( read_cfg()->{config}{mcp_public}, 'true', "a hand-written 'yes' is read as true" );
    $text =~ s/^mcp_public:[^\n]*\n//mg;
    open $w, '>', "$d/lazysite/lazysite.conf" or die $!;
    print {$w} $text, "mcp_public: maybe\n";
    close $w;
    is( read_cfg()->{config}{mcp_public}, 'false', "a hand-written 'maybe', which the engine reads as off, is read as false" );

    my %good = ( mcp_public_write_per_address_hour => 7, mcp_public_write_per_hour => 100000,
        mcp_public_read_per_address_hour => 1, mcp_public_read_per_hour => 2500 );
    for my $k (@LIMIT) {
        $r = strong_set( $k => $good{$k} );
        ok( $r->{ok}, "config-set sets $k to $good{$k}" ) or diag explain $r;
        like( conf($d), qr/^\Q$k\E: $good{$k}$/m, "and the line is in lazysite.conf" );
        is( read_cfg()->{config}{$k}, $good{$k}, "config-read reads $k back" );
    }
    # The engine's own reader takes what was written as set (none is the default).
    my $lim = Lazysite::PublicCalls::limits("$d/lazysite");
    is( $lim->{write}{address}, 7,      'PublicCalls reads the write per address limit as set' );
    is( $lim->{write}{site},    100000, 'PublicCalls reads the write site limit as set' );
    is( $lim->{read}{address},  1,      'PublicCalls reads the read per address limit as set' );
    is( $lim->{read}{site},     2500,   'PublicCalls reads the read site limit as set' );

    # Empty clears a limit back to the default the engine uses.
    $r = strong_set( mcp_public_read_per_hour => '' );
    ok( $r->{ok}, 'an empty limit is taken: it clears the setting' ) or diag explain $r;
    is( Lazysite::PublicCalls::limits("$d/lazysite")->{read}{site}, 2000, 'and the engine then uses its default' );
}

# --- 3. each bad value is refused at save, naming the range -------------------
{
    my $before = conf($d);
    for my $k (@LIMIT) {
        for my $bad ( '0', '100001', '1000000', '-1', 'abc', '007', '1.5', '1e3', '12 34', '+5', "1\x{662}", "1\x{FF12}", "\x{661}\x{662}" ) {
            my $r = strong_set( $k => $bad );
            ok( !$r->{ok}, "$k: '$bad' is refused" );
            like( $r->{error} // '', qr/\Q$k\E.*whole number from 1 to 100000/, "and the message names the key and the range" );
        }
    }
    is( conf($d), $before, 'no refused value reached lazysite.conf' );

    for my $bad (qw(maybe 2 truee enable)) {
        my $r = strong_set( mcp_public => $bad );
        ok( !$r->{ok}, "mcp_public: '$bad' is refused" );
        like( $r->{error} // '', qr/mcp_public must be true or false/, 'and the message says what is taken' );
    }
    my $r = strong_set( mcp_public => '' );
    ok( !$r->{ok}, 'mcp_public: an empty value is refused, as it is for mcp_enabled' );
    is( conf($d), $before, 'and the file is as it was' );

    # The range is the engine's own: the edges it accepts are the edges accepted here.
    for my $edge ( 1, 100000 ) {
        ok( strong_set( mcp_public_write_per_hour => $edge )->{ok}, "$edge is taken" );
        is( Lazysite::PublicCalls::limits("$d/lazysite")->{write}{site}, $edge, "and the engine reads $edge as set" );
    }
}

# --- 4. the gate is mcp_enabled's: manage_services, no wider -------------------
{
    my $ord = set_as( 'weak', $wtok, 'site_name' => 'Renamed' );
    ok( $ord->{ok}, 'the token without manage_services still sets an ordinary key' );
    my $before = conf($d);
    for my $k (@FIVE) {
        my $r = set_as( 'weak', $wtok, $k, $k eq 'mcp_public' ? 'true' : '5' );
        ok( !$r->{ok}, "without manage_services '$k' is refused" );
        like( $r->{error} // '', qr/manage_services/, 'and the refusal names the capability' );
    }
    my $same = set_as( 'weak', $wtok, 'mcp_enabled', 'enabled' );
    ok( !$same->{ok}, 'as mcp_enabled is refused to the same caller' );
    is( conf($d), $before, 'no refused key reached lazysite.conf' );

    my $ok = strong_set( mcp_public => 'true' );
    ok( $ok->{ok}, 'the same call succeeds once manage_services is held' ) or diag explain $ok;

    # No token reaches it without manage_config either: the action's own gate holds.
    uapi( $d, { action => 'add', username => 'bare', password => 'x-long-enough' } );
    grant_caps( $d, 'bare', 'manage_services', 'api' );
    my $btok = uapi( $d, { action => 'token', username => 'bare' } )->{token};
    my $r = set_as( 'bare', $btok, 'mcp_public', 'false' );
    ok( !$r->{ok}, 'a caller with manage_services and not manage_config is refused' );
    like( conf($d), qr/^mcp_public: true$/m, 'and the switch is as it was' );
}

# --- 5. the change is audited, key as target -------------------------------------
{
    strong_set( mcp_public => 'false' );
    strong_set( mcp_public_read_per_hour => 321 );
    strong_set( mcp_enabled => 'enabled' );
    my $al = slurp("$d/lazysite/logs/audit.log");
    my @sw  = grep { /config-set \| mcp_public \|/ } split /\n/, $al;
    my @lim = grep { /config-set \| mcp_public_read_per_hour \|/ } split /\n/, $al;
    my @mcp = grep { /config-set \| mcp_enabled \|/ } split /\n/, $al;
    ok( scalar(@sw) >= 1,  'a change of mcp_public is in the audit trail with the key as its target' );
    ok( scalar(@lim) >= 1, 'a change of a limit is in the audit trail with the key as its target' );
    ok( scalar(@mcp) >= 1, 'as a change of mcp_enabled is' );
    diag("audit line: $sw[-1]") if @sw;
    diag("audit line: $lim[-1]") if @lim;
    diag("audit line: $mcp[-1]") if @mcp;
    like( $sw[-1] // '', qr/\| strong \|/, 'the line names the account' ) if @sw;
    my $fields = sub { scalar( () = ( $_[0] // '' ) =~ /\|/g ) };
    is( $fields->( $sw[-1] ), $fields->( $mcp[-1] ), 'and it has the same fields the mcp_enabled line has' );
}

# --- 6. config-read says which extensions offer public tools (none here) ---------
{
    my $r = read_cfg();
    is_deeply( $r->{public_offer}, { on => [], off => [] }, 'config-read says no extension offers public tools on this site' )
        or diag explain $r->{public_offer};
}

done_testing();
