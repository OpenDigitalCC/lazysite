#!/usr/bin/perl
# SM688: the control API's nav-read / nav-save and MCP read_nav / set_nav take a
# nav `name` and carry each item's `who`. One implementation serves both (SM318),
# so this drives the control API end to end and asserts the MCP declarations pass
# the same arguments through, and that the action reference declares the new
# parameter (one declaration per action, SM943).
use strict;
use warnings;
use Test::More;
use JSON::PP    qw(encode_json decode_json);
use Digest::SHA qw(hmac_sha256_hex);
use File::Path  qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root grant_caps run_child site_tempdir);

my $root   = repo_root();
my $utool  = "$root/tools/lazysite-users.pl";
my $mapi_s = "$root/lazysite-manager-api.pl";
my $secret = 'sekret' x 6;

sub spit  { open my $fh, '>', $_[0] or die "$_[0]: $!"; print {$fh} $_[1]; close $fh }
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; my $t = <$fh>; close $fh; $t }

sub uapi {
    my ( $d, $p ) = @_;
    my $out = run_child( [ $^X, $utool, '--api', '--docroot', $d ],
        stdin => encode_json($p), stderr => 'inherit' )->{out};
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
    delete $ENV{HTTP_X_REMOTE_GROUPS};
    $ENV{$_} = $o{$_} for grep { defined $o{$_} } keys %o;
    $ENV{LAZYSITE_AUTH_TRUSTED} = 1 if length( $ENV{HTTP_X_REMOTE_USER} // '' );
    my $out = run_child( [ $^X, $mapi_s ], stdin => ( defined $body ? $body : '' ) )->{out};
    my ($jb) = $out =~ /\r?\n\r?\n(.*)/s;
    return eval { decode_json( $jb // '' ) } // { _raw => $out };
}
sub csrf { hmac_sha256_hex( "csrf:$_[0]:" . int( time() / 3600 ), $secret ) }
sub post {
    my ( $d, $qs, $obj ) = @_;
    return mapi( $d, REQUEST_METHOD => 'POST', QUERY_STRING => $qs,
        HTTP_X_REMOTE_USER => 'op', HTTP_X_REMOTE_GROUPS => 'role-op',
        HTTP_X_CSRF_TOKEN => csrf('op'), body => encode_json( $obj // {} ) );
}
sub get {
    my ( $d, $qs ) = @_;
    return mapi( $d, REQUEST_METHOD => 'GET', QUERY_STRING => $qs,
        HTTP_X_REMOTE_USER => 'op', HTTP_X_REMOTE_GROUPS => 'role-op' );
}

my $d = site_tempdir();
make_path( "$d/lazysite/auth", "$d/lazysite/logs", "$d/lazysite/cache" );
spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
spit( "$d/lazysite/auth/.secret",  $secret );
spit( "$d/lazysite/nav.conf",      "Home | /\n" );
uapi( $d, { action => 'add', username => 'op', password => 'x-long-enough' } );
grant_caps( $d, 'op', 'manage_nav' );

# --- the site menu, with a gate ---------------------------------------------
my $r = post( $d, 'action=nav-save',
    { items => [ { label => 'Home', url => '/' }, { label => 'Handbook', url => '/hb', who => '@staff' } ] } );
ok( $r->{ok}, 'nav-save takes a gate on an item' ) or diag encode_json($r);
like( slurp("$d/lazysite/nav.conf"), qr{^Handbook \| /hb \| who: \@staff$}m, 'and writes it' );
$r = get( $d, 'action=nav-read' );
is( $r->{items}[1]{who}, '@staff', 'nav-read gives it back' );

# --- a named nav, by query and by body ----------------------------------------
$r = post( $d, 'action=nav-save&name=intranet', { items => [ { label => 'Rota', url => '/rota' } ] } );
ok( $r->{ok}, 'nav-save takes a name in the query' ) or diag encode_json($r);
ok( -f "$d/lazysite/navs/intranet.conf", 'and writes lazysite/navs/<name>.conf' );
$r = post( $d, 'action=nav-save', { name => 'footer', items => [ { label => 'Contact', url => '/c' } ] } );
ok( $r->{ok}, 'nav-save takes a name in the body' ) or diag encode_json($r);
ok( -f "$d/lazysite/navs/footer.conf", 'and writes it' );

$r = get( $d, 'action=nav-read&name=intranet' );
is( $r->{items}[0]{label}, 'Rota', 'nav-read with a name reads that nav' );
is_deeply( $r->{navs}, [ 'footer', 'intranet' ], 'and lists every named nav' );
$r = get( $d, 'action=nav-read' );
is( $r->{items}[0]{label}, 'Home', 'nav-read with no name still reads the site menu' );

$r = post( $d, 'action=nav-save&name=Bad Name', { items => [ { label => 'X', url => '/x' } ] } );
ok( !$r->{ok}, 'a bad name is refused through the API' );
$r = post( $d, 'action=nav-save&name=footer', { items => [] } );
ok( $r->{ok} && $r->{removed}, 'an empty named nav removes it' );
ok( !-e "$d/lazysite/navs/footer.conf", 'the file is gone' );

# --- the declarations ---------------------------------------------------------
my $mcp = slurp("$root/lazysite-mcp.pl");
my ($read) = $mcp =~ /\n    read_nav => \{(.*?)\n    \},\n/s;
my ($set)  = $mcp =~ /\n    set_nav => \{(.*?)\n    \},\n/s;
like( $read // '', qr/name => \{ type => 'string'/, 'read_nav declares `name`' );
like( $read // '', qr/action_nav_read\(\s*\$_\[0\]->\{host\},\s*name => \$_\[0\]->\{name\}/, 'and passes it on' );
like( $set // '', qr/name => \{ type => 'string'/, 'set_nav declares `name`' );
like( $set // '', qr/action_nav_save\(\s*\$_\[0\]->\{items\},\s*\$_\[0\]->\{host\},\s*name => \$_\[0\]->\{name\}/, 'and passes it on' );
like( $read // '', qr/who/, 'read_nav says items carry `who`' );
like( $set // '', qr/not access control|ACL, not this/, 'set_nav says hiding a link is not access control' );

BEGIN { unshift @INC, "$FindBin::Bin/../../lib" }
require Lazysite::ControlApi::Actions;
my %act = do { no warnings "once"; %Lazysite::ControlApi::Actions::ACTION };
my %p;
for my $a (qw(nav-read nav-save)) {
    $p{$a} = { map { $_->{name} => $_->{in} } @{ $act{$a}{params} || [] } };
}
is( $p{'nav-read'}{name}, 'query', 'the action reference declares nav-read\'s name' );
is( $p{'nav-save'}{name}, 'query_or_body', 'and nav-save\'s' );

done_testing;
