#!/usr/bin/perl
# SM1578 (slice 1): THE AI FORMS EXTENSION DECLARES ITS TOOLS, ITS CAPABILITIES AND
# ITS PAGE, AND SHADOWS NOTHING OF CORE'S.
#
# Read from the descriptor as the engine runs it (`--describe`): it validates as an
# extension's `owns`; its hooks validate; the cross-check core runs at the index
# build (Declared::check_declared) finds nothing; every tool is named for the
# extension (`aiforms_`), none is a core tool, each twin carries a description and
# an object schema; every row is gated on one of the extension's two capabilities;
# the page is one the payload ships. It is a contract extension, born off, and it
# declares no `storage` (what people's AIs reported never rides in a site package).
#
# Sabotage: rename a tool in aiforms.pl to a core tool's name (list_pages) - the
# shadow check fails; take a row's gate out - the gate subtest fails.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root run_cmd);
use Lazysite::Extensions::Owns     qw(validate_owns);
use Lazysite::Extensions::Hooks    ();
use Lazysite::Extensions::Declared ();
use Lazysite::ControlApi::Actions  ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my $root = repo_root();

my $x = eval { decode_json( scalar run_cmd( $^X, "$root/extensions/aiforms.pl", '--describe' ) ) };
ok( ref $x eq 'HASH', '--describe answers JSON' ) or die "no descriptor\n";
my @rows = @{ $x->{owns}{hooks}{api_actions} || [] };

subtest 'the descriptor is sound' => sub {
    is( $x->{id}, 'aiforms', 'id' );
    ok( $x->{contract}, 'a contract extension: born disabled, executes only while listed' );
    ok( !exists $x->{owns}{storage}, 'no storage: a site package never carries the records' );
    is_deeply( [ validate_owns( $x->{id}, $x->{owns} ) ],                         [], 'owns validates' );
    is_deeply( [ Lazysite::Extensions::Hooks::validate_hooks( 'aiforms', $x->{owns}{hooks} ) ], [], 'the hooks validate' );
    is_deeply( [ Lazysite::Extensions::Declared::check_declared( 'aiforms', $x->{owns} ) ],     [],
        'the index build\'s cross-check finds no shadow of a core name' );
    is_deeply( [ sort @{ $x->{owns}{capabilities} } ], [qw(aiforms_manage aiforms_submit)], 'exactly the two capabilities' );
};

subtest 'every tool is the extension\'s own and shadows no core tool' => sub {
    ok( scalar @rows, 'it declares actions' );
    for my $r (@rows) {
        like( $r->{name}, qr/\Aaiforms-/, "$r->{name}: the action is named for the extension" );
        next unless exists $r->{mcp};
        like( $r->{mcp}, qr/\Aaiforms_/, "$r->{name}: its twin $r->{mcp} is named for the extension" );
        ok( !Lazysite::ControlApi::Actions::is_core_tool( $r->{mcp} ), "$r->{mcp} is no core tool" );
        ok( !Lazysite::ControlApi::Actions::is_core_action( $r->{name} ), "$r->{name} is no core action" );
        ok( length( $r->{description} // '' ) > 40, "$r->{mcp}: a description for tools/list" );
        is( $r->{input_schema}{type}, 'object', "$r->{mcp}: an object schema" );
        is( $r->{input_schema}{additionalProperties}, JSON::PP::false, "$r->{mcp}: which refuses an argument it does not name" );
    }
    my @tools = map { $_->{mcp} } grep { exists $_->{mcp} } @rows;
    is( scalar @tools, scalar @rows, 'every row has its twin: a staff AI and a person\'s AI use the same tools as the manager page' );
};

subtest 'each row is gated on one of the two capabilities, on both doors alike' => sub {
    my %ok = map { $_ => 1 } qw(aiforms_submit aiforms_manage);
    for my $r (@rows) {
        ok( ref $r->{gate} eq 'ARRAY' && @{ $r->{gate} } == 1 && $ok{ $r->{gate}[0] }, "$r->{name}: gated on one of them" )
            or diag explain $r->{gate};
        is( $r->{cookie_cap}, $r->{gate}[0], "$r->{name}: the cookie door asks the same" );
    }
    my %person = map { $_->{mcp} => 1 } grep { $_->{gate}[0] eq 'aiforms_submit' } @rows;
    ok( $person{aiforms_list_forms} && $person{aiforms_get_form}, 'the person\'s tools are on aiforms_submit' );
    ok( !( grep { $_->{instance_wide} } @rows ), 'none is instance-wide: a person with no domain reach can use them' );
};

subtest 'the page is one the payload ships, for a holder of the manage capability' => sub {
    my @p = @{ $x->{owns}{hooks}{panels} || [] };
    is( scalar @p, 1, 'one page' );
    is( $p[0]{cap}, 'aiforms_manage', 'for the staff capability' );
    ok( -f "$root/extensions/aiforms/manager/$p[0]{page}", 'a file in the payload' );
    my ( undef, @why ) = Lazysite::Extensions::Hooks::check_payload_files( 'aiforms', "$root/extensions/aiforms.pl", $x->{owns}{hooks} );
    is_deeply( \@why, [], 'and the payload check agrees' );
};

done_testing();
