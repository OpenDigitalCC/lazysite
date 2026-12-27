#!/usr/bin/perl
# SM1662 step 1 (C1 and C5): AN EXTENSION'S TOOL CAN BE DECLARED PUBLIC, WITH A
# TITLE AND A CLASS, AND THE DOOR PUBLISHES THEM. THE DOOR'S BEHAVIOUR FOR A
# CALLER WITH NO ACCOUNT DOES NOT CHANGE IN THIS STEP.
#
# A fixture extension (probe) declares four rows in a temporary site: a
# capability row, an ALWAYS row, a PUBLIC read and a PUBLIC sensitive write.
# Enabling it goes through the index build (the first validator, in
# Lazysite::Extensions::Hooks) and the mirror (the second wall,
# Lazysite::ControlApi::Actions::declare_action). Both are shown refusing each
# fault listed under C1, one case each, and the message names the key.
#
# The MCP server is then run as a subprocess: tools/list for an account with
# `mcp` carries title, annotations.title, sensitiveHint and destructiveHint as
# the row's class says; tools/list with no bearer shows none of the extension's
# tools; tools/call with no bearer answers the 401 it answers today, the same
# for a public tool and a name that does not exist; and the capability row and
# the ALWAYS row behave as they did.
#
# Sabotage: take `sensitive` out of mcp_annotations() and the sensitive tool is
# published without sensitiveHint; take the PUBLIC branch out of
# _validate_api_actions and the PUBLIC refusals are not made.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                    qw(site_tempdir repo_root run_child);
use Lazysite::Manager::Extensions qw(action_extension_enable extension_enabled);
use Lazysite::Extensions::Declared qw(mirror unmirror);
use Lazysite::ControlApi::Actions ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my $root = repo_root();

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

sub write_extension {
    my ( $path, $desc ) = @_;
    my $json = JSON::PP->new->canonical->ascii->encode($desc);
    $json =~ s/'/'\\''/g;
    spit( $path, "#!/usr/bin/perl\nprint q'$json' if \@ARGV && \$ARGV[0] eq '--describe';\nexit 0;\n" );
    chmod 0755, $path or die $!;
    return;
}

my $F = JSON::PP::false;
my ( $M, $N ) = ( '', 0 );

sub schema {
    my (%props) = @_;
    return { type => 'object', properties => {%props}, required => [ sort keys %props ], additionalProperties => $F };
}

# The four rows. A fresh copy each call, so a case may change its own.
sub rows {
    return (
        {   name => 'probe-echo', mcp => 'probe_echo', handler => "${M}::Actions::echo",
            gate => ['probe_things'], cookie_cap => 'probe_things', mutates => 1,
            params       => [ { name => 'word', in => 'body', required => 1 } ],
            description  => 'Echo a word.',
            input_schema => schema( word => { type => 'string' } ),
        },
        {   name => 'probe-who', mcp => 'probe_who', handler => "${M}::Actions::who",
            gate => 'ALWAYS', always_reason => 'it answers only who the caller is, which the caller already knows',
            params       => [], description => 'Who am I, to the probe.',
            input_schema => { type => 'object', properties => {}, additionalProperties => $F },
        },
        {   name => 'probe-lookup', mcp => 'probe_lookup', handler => "${M}::Actions::lookup",
            gate => 'PUBLIC', public_reason => 'it reads what the site already shows every visitor',
            title        => 'Look a thing up',
            params       => [ { name => 'q', in => 'query', required => 1 } ],
            description  => 'Look a thing up by a word.',
            input_schema => schema( q => { type => 'string' } ),
        },
        {   name => 'probe-book', mcp => 'probe_book', handler => "${M}::Actions::book",
            gate => 'PUBLIC', public_reason => 'a visitor may ask for a booking, which a person then confirms',
            title        => 'Ask for a booking',
            mutates      => 1, sensitive => 1,
            params       => [ { name => 'who', in => 'body', required => 1 } ],
            description  => 'Ask for a booking.',
            input_schema => schema( who => { type => 'string' } ),
        },
    );
}

sub declaration {
    my (%over) = @_;
    my $cap = {
        section => 'Operations', label => 'Probe things', title => 'Probe the probe.',
        grants  => 'Ask the probe extension what it was handed.',
        unlocks => { ui => ['the probe panel'] },
    };
    return {
        id => 'probe', name => 'Probe', contract => 1,
        config_file => 'lazysite/probe.conf', config_schema => [ { key => 'note', label => 'Note', type => 'text' } ],
        owns => {
            capabilities => ['probe_things'],
            hooks        => {
                capability_info => { probe_things => $cap },
                api_actions     => $over{api_actions} // [ rows() ],
            },
        },
    };
}

sub fixture {
    $M = 'Probe' . ++$N;
    my $d    = site_tempdir();
    my $base = dirname($d);
    make_path( "$d/lazysite/auth", "$base/extensions/probe/lib/${M}" );
    spit( "$d/lazysite/lazysite.conf", "site_name: T\ncontrol_api_enabled: true\nmcp_enabled: true\n" );
    write_extension( "$base/extensions/probe.pl", declaration() );
    spit( "$base/extensions/probe/lib/${M}/Actions.pm", <<"PM" );
package ${M}::Actions;
use strict; use warnings;
sub echo   { my (\$p, \$c) = \@_; return { ok => 1, word => \$p->{word}, user => \$c->{user} } }
sub who    { my (\$p, \$c) = \@_; return { ok => 1, user => \$c->{user}, channel => \$c->{channel} } }
sub lookup { my (\$p, \$c) = \@_; return { ok => 1, q => \$p->{q}, user => \$c->{user} } }
sub book   { my (\$p, \$c) = \@_; return { ok => 1, who => \$p->{who}, user => \$c->{user} } }
1;
PM
    $Lazysite::Manager::Extensions::DOCROOT = $d;
    unmirror();
    return ( $base, $d );
}

my %TOKEN;

sub users {
    my ( $d, @args ) = @_;
    my $r = run_child( [ $^X, "-I$root/lib", "$root/tools/lazysite-users.pl", '--docroot', $d, @args ], stderr => 'merge' );
    return $r->{out};
}

sub users_api {
    my ( $d, $p ) = @_;
    my $r = run_child( [ $^X, "-I$root/lib", "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
        stdin => encode_json($p), stderr => 'inherit' );
    return eval { decode_json( $r->{out} ) } // {};
}

sub accounts {
    my ($d) = @_;
    spit( "$d/lazysite/auth/.secret", 'c' x 64 );
    chmod 0600, "$d/lazysite/auth/.secret";
    for my $u (qw(op tk)) {
        users( $d, 'add',       $u,     'pw123456789-long-enough' );
        users( $d, 'group-add', $u,     "g-$u" );
        users( $d, 'group-set', "g-$u", $_, 'on' ) for qw(api mcp);
    }
    users( $d, 'group-set', 'g-op', 'probe_things', 'on' );
    for my $u (qw(op tk)) { $TOKEN{$u} = users_api( $d, { action => 'token', username => $u } )->{token} // '' }
    ok( length $TOKEN{op} && length $TOKEN{tk}, 'tokens minted' );
    return;
}

my $rpc = 0;

# One request to the real MCP server. $auth is the whole Authorization value,
# or undef for none. Returns the parsed body and the raw output.
sub mcp_raw {
    my ( $d, $auth, $method, $params ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => ++$rpc, method => $method, params => $params // {} } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE LAZYSITE_USERS_TOOL HTTP_AUTHORIZATION)};
    $ENV{DOCUMENT_ROOT}  = $d;
    $ENV{REQUEST_METHOD} = 'POST';
    $ENV{CONTENT_LENGTH} = length $body;
    $ENV{HTTP_AUTHORIZATION} = $auth if defined $auth;
    my $r = run_child( [ $^X, "-I$root/lib", "$root/lazysite-mcp.pl" ], stdin => $body );
    my ($jb) = $r->{out} =~ /\r?\n\r?\n(.*)/s;
    my ($status) = $r->{out} =~ /^Status: (\d+)/m;
    my $data = eval { decode_json( $jb // '' ) } // { _raw => $r->{out}, _err => $r->{err} };
    return ( $data, $r->{out}, $status // 200 );
}

sub mcp {
    my ( $d, $who, @rest ) = @_;
    my ($data) = mcp_raw( $d, "Bearer $who:$TOKEN{$who}", @rest );
    return $data;
}

sub tool_result {
    my ($resp) = @_;
    my $t = $resp->{result}{content}[0]{text} // '';
    return eval { decode_json($t) } // { _text => $t, _error => $resp->{error} };
}

# ---- C1: the refusals, each through both validators ----------------------------

sub copy { return decode_json( JSON::PP->new->canonical->encode( $_[0] ) ) }

subtest 'each refusal under C1, by the index build and by the second wall, naming the key' => sub {
    my ( $base, $d ) = fixture();
    my %row = map { $_->{name} => $_ } rows();
    my $pub = $row{'probe-lookup'};
    my $alw = $row{'probe-who'};
    my $long = 'probe_' . ( 'x' x 59 );
    my @cases = (
        [ 'PUBLIC with no public_reason', $pub, sub { delete $_[0]{public_reason} }, qr/public_reason/ ],
        [ 'PUBLIC with an empty public_reason', $pub, sub { $_[0]{public_reason} = '' }, qr/public_reason/ ],
        [ 'public_reason on an ALWAYS gate', $alw, sub { $_[0]{public_reason} = 'a reason' }, qr/public_reason/ ],
        [ 'public_reason on a capability gate', $row{'probe-echo'}, sub { $_[0]{public_reason} = 'a reason' }, qr/public_reason/ ],
        [ 'always_reason on a PUBLIC gate', $pub, sub { $_[0]{always_reason} = 'a reason' }, qr/always_reason/ ],
        [ 'PUBLIC with no mcp', $pub, sub { delete @{ $_[0] }{qw(mcp description input_schema)} }, qr/must have mcp/ ],
        [ 'PUBLIC with no title', $pub, sub { delete $_[0]{title} }, qr/must have title/ ],
        [ 'PUBLIC with no description', $pub, sub { delete $_[0]{description} }, qr/description/ ],
        [ 'PUBLIC with no input_schema', $pub, sub { delete $_[0]{input_schema} }, qr/input_schema/ ],
        [ 'a title of 81 characters', $pub, sub { $_[0]{title} = 'x' x 81 }, qr/title/ ],
        [ 'an empty title', $pub, sub { $_[0]{title} = '' }, qr/title/ ],
        [ 'a title of two lines', $pub, sub { $_[0]{title} = "one\ntwo" }, qr/title/ ],
        [ 'a title with a control character', $pub, sub { $_[0]{title} = "one\x07two" }, qr/title/ ],
        [ 'a title on a row with no mcp', $row{'probe-echo'}, sub { delete @{ $_[0] }{qw(mcp description input_schema)}; $_[0]{title} = 'T' }, qr/title/ ],
        [ 'sensitive without mutates', $pub, sub { $_[0]{sensitive} = 1 }, qr/sensitive needs mutates/ ],
        [ 'sensitive that is not 0 or 1', $row{'probe-book'}, sub { $_[0]{sensitive} = 2 }, qr/sensitive must be 0 or 1/ ],
        [ 'a tool name of 65 characters', $alw, sub { $_[0]{mcp} = $long . 'y' }, qr/mcp tool name.*64/ ],
        [ 'a PUBLIC parameter named method', $pub, sub {
                push @{ $_[0]{params} }, { name => 'method', in => 'query' };
                $_[0]{input_schema}{properties}{method} = { type => 'string' };
            }, qr/parameter named method/ ],
        [ 'public_reason as a reference', $pub, sub { $_[0]{public_reason} = ['a reason'] }, qr/public_reason/ ],
        [ 'public_reason of two lines', $pub, sub { $_[0]{public_reason} = "one\ntwo" }, qr/public_reason/ ],
        [ 'public_reason with a control character', $pub, sub { $_[0]{public_reason} = "one\x07two" }, qr/public_reason/ ],
        [ 'a title with a C1 control character', $pub, sub { $_[0]{title} = "one\x{85}two" }, qr/title/ ],
        [ 'a lower-case gate public', $pub, sub { $_[0]{gate} = 'public' }, qr/gate/ ],
        [ 'a list gate naming PUBLIC', $pub, sub { $_[0]{gate} = ['PUBLIC']; delete $_[0]{public_reason} }, qr/gate/ ],
        [ 'a PUBLIC input_schema that is a string', $pub, sub { $_[0]{input_schema} = 'object' }, qr/input_schema/ ],
        [ 'cookie_cap on a PUBLIC row', $pub, sub { $_[0]{cookie_cap} = 'probe_things' }, qr/cookie_cap/ ],
    );
    for my $c (@cases) {
        my ( $what, $base_row, $mutate, $why ) = @$c;
        my $row = copy($base_row);
        $mutate->($row);

        # The first validator: the index build, through enabling.
        my @all = map { $_->{name} eq $row->{name} ? $row : copy($_) } rows();
        write_extension( "$base/extensions/probe.pl", declaration( api_actions => \@all ) );
        my $r = action_extension_enable('extensions/probe.pl');
        ok( !$r->{ok}, "$what: the index build refuses" ) or diag explain $r;
        like( $r->{error} // '', $why, "$what: and names the key" );
        ok( !extension_enabled('extensions/probe.pl'), "$what: and does not enable it" );

        # The second wall: declare_action, on its own.
        Lazysite::ControlApi::Actions::undeclare_actions();
        my @p = Lazysite::ControlApi::Actions::declare_action( 'probe', $row );
        ok( scalar @p, "$what: declare_action refuses" ) or diag explain $row;
        like( join( ' | ', @p ), $why, "$what: and names the key" );
        ok( !exists $Lazysite::ControlApi::Actions::ACTION{ $row->{name} }, "$what: leaving the table as it was" );
    }
    Lazysite::ControlApi::Actions::undeclare_actions();
};

subtest 'the bounds themselves are accepted by the index build: a title of 80, a tool name of 64' => sub {
    my ( $base, $d ) = fixture();
    my @all = rows();
    $all[2]{title} = 'x' x 80;
    $all[3]{mcp}   = 'probe_' . ( 'x' x 58 );
    is( length $all[3]{mcp}, 64, 'the tool name is 64 characters' );
    write_extension( "$base/extensions/probe.pl", declaration( api_actions => \@all ) );
    my $r = action_extension_enable('extensions/probe.pl');
    ok( $r->{ok}, 'the index build accepts both' ) or diag explain $r;
    unmirror();
};

subtest 'a good PUBLIC row is accepted by both walls and carried to the tool' => sub {
    my ( $base, $d ) = fixture();
    my $r = action_extension_enable('extensions/probe.pl');
    ok( $r->{ok}, 'the index build accepts the four rows' ) or diag explain $r;
    ok( mirror("$d/lazysite"), 'the mirror reads the index' );
    is( $Lazysite::ControlApi::Actions::GATE{'probe-lookup'}, 'ALWAYS', 'a PUBLIC row is gated as an ALWAYS row' );
    is_deeply( $Lazysite::ControlApi::Actions::ACTION{'probe-lookup'}{caps}, [], 'with no capability' );
    my %need = %{ Lazysite::ControlApi::Actions::need_caps() };
    is( $need{'probe-lookup'}, 'ALWAYS', 'and the manager API reads it as ALWAYS' );
    my %tools = Lazysite::ControlApi::Actions::declared_tools();
    ok( $tools{probe_lookup}{public}, 'declared_tools carries public' );
    is( $tools{probe_lookup}{title},       'Look a thing up', 'and the title' );
    ok( !$tools{probe_lookup}{sensitive}, 'and sensitive as false for a read' );
    ok( $tools{probe_book}{sensitive},    'and sensitive as true for the booking' );
    is( $tools{probe_lookup}{cap}, undef, 'the PUBLIC tool needs no capability, as an ALWAYS tool' );
    ok( !$tools{probe_who}{public}, 'an ALWAYS tool is not public' );
    ok( !exists $tools{probe_echo}{title}, 'a row with no title carries none' );
    my %ann = Lazysite::ControlApi::Actions::mcp_annotations();
    is_deeply( $ann{probe_lookup}, [ 1, 0, 0, 0, 0 ], 'a public read: read only, not sensitive' );
    is_deeply( $ann{probe_book},   [ 0, 0, 0, 0, 1 ], 'a sensitive write: five slots, the fifth set' );
    is_deeply( $ann{probe_echo},   [ 0, 0, 0, 0, 0 ], 'a capability write carries the fifth slot as 0' );
    unmirror();

    Lazysite::ControlApi::Actions::undeclare_actions();
    for my $row ( rows() ) {
        my @p = Lazysite::ControlApi::Actions::declare_action( 'probe', $row );
        is_deeply( \@p, [], "the second wall accepts $row->{name}" );
    }
    Lazysite::ControlApi::Actions::undeclare_actions();
    my @ok = Lazysite::ControlApi::Actions::declare_action( 'probe',
        { %{ ( rows() )[2] }, title => 'x' x 80 } );
    is_deeply( \@ok, [], 'a title of exactly 80 characters is accepted' );
    Lazysite::ControlApi::Actions::undeclare_actions();
};

subtest 'tools/list publishes the title and the class; the door for no account is unchanged' => sub {
    my ( $base, $d ) = fixture();
    ok( action_extension_enable('extensions/probe.pl')->{ok}, 'enabled' );
    accounts($d);

    my $list = mcp( $d, 'op', 'tools/list' );
    my %tool = map { $_->{name} => $_ } @{ $list->{result}{tools} || [] };
    ok( $tool{probe_lookup} && $tool{probe_book}, 'an account with mcp is offered both public tools' )
        or diag explain [ sort keys %tool ];
    is( $tool{probe_lookup}{title},                 'Look a thing up', 'the tool carries its title' );
    is( $tool{probe_lookup}{annotations}{title},    'Look a thing up', 'and annotations.title says it too' );
    is( $tool{probe_lookup}{annotations}{sensitiveHint},    JSON::PP::false, 'a read is not sensitive' );
    is( $tool{probe_lookup}{annotations}{destructiveHint},  JSON::PP::false, 'nor destructive' );
    is( $tool{probe_lookup}{annotations}{readOnlyHint},     JSON::PP::true,  'and is read only' );
    is( $tool{probe_book}{title},                   'Ask for a booking', 'the booking carries its title' );
    is( $tool{probe_book}{annotations}{title},      'Ask for a booking', 'in both places' );
    is( $tool{probe_book}{annotations}{sensitiveHint},   JSON::PP::true,  'a sensitive tool says sensitiveHint' );
    is( $tool{probe_book}{annotations}{destructiveHint}, JSON::PP::true,  'and destructiveHint' );
    is( $tool{probe_book}{annotations}{readOnlyHint},    JSON::PP::false, 'and is not read only' );
    ok( !exists $tool{probe_who}{title}, 'a tool whose row has no title publishes none' );
    is( $tool{probe_who}{annotations}{title},         'probe_who',     'its annotations.title is its name, as before' );
    is( $tool{probe_who}{annotations}{sensitiveHint}, JSON::PP::false, 'a tool with no sensitive publishes sensitiveHint false' );
    is( $tool{probe_echo}{annotations}{sensitiveHint}, JSON::PP::false, 'the capability row too' );
    is( $tool{whoami}{annotations}{sensitiveHint},    JSON::PP::false, 'and a core tool' );
    is( $tool{probe_echo}{annotations}{readOnlyHint}, JSON::PP::false, 'a capability write is not read only' );

    # A tool with mutates is never read only, on any tool listed.
    mirror("$d/lazysite");
    my %mut  = Lazysite::ControlApi::Actions::mutating();
    my %twin = Lazysite::ControlApi::Actions::mcp_twins();
    my %act  = reverse %twin;
    unmirror();
    my @bad = grep { $mut{ $act{$_} // '' } && $tool{$_}{annotations}{readOnlyHint} } sort keys %tool;
    is_deeply( \@bad, [], 'no tool whose action mutates is published read only' );
    cmp_ok( scalar( grep { $mut{ $act{$_} // '' } } keys %tool ), '>=', 2, 'and the check saw mutating tools' );

    # An account with mcp calls the public tools as it calls an ALWAYS tool.
    my $t = tool_result( mcp( $d, 'tk', 'tools/call', { name => 'probe_lookup', arguments => { q => 'cats' } } ) );
    ok( $t->{ok}, 'a verified account with mcp runs a PUBLIC tool' ) or diag explain $t;
    is( $t->{user}, 'tk', 'as itself' );
    $t = tool_result( mcp( $d, 'tk', 'tools/call', { name => 'probe_who', arguments => {} } ) );
    is( $t->{user}, 'tk', 'the ALWAYS tool runs as before' );
    my $no = mcp( $d, 'tk', 'tools/call', { name => 'probe_echo', arguments => { word => 'hi' } } );
    ok( $no->{error}, 'a capability tool is refused to an account without the capability' );
    like( $no->{error}{message}, qr/probe_things/, 'naming it' );
    $t = tool_result( mcp( $d, 'op', 'tools/call', { name => 'probe_echo', arguments => { word => 'hi' } } ) );
    is( $t->{word}, 'hi', 'and runs for one that holds it' );

    # No bearer: nothing of the extension is listed, and a call is the 401 of today.
    my ( $anon, $anon_raw, $anon_status ) = mcp_raw( $d, undef, 'tools/list' );
    my @names = sort map { $_->{name} } @{ $anon->{result}{tools} || [] };
    is_deeply( \@names, [qw(describe_capabilities whoami)], 'tools/list with no bearer lists the two introspection tools only' )
        or diag explain $anon;
    my ( $j_pub, undef, $st_pub )   = mcp_raw( $d, undef, 'tools/call', { name => 'probe_lookup', arguments => { q => 'x' } } );
    my ( $j_none, undef, $st_none ) = mcp_raw( $d, undef, 'tools/call', { name => 'probe_no_such_tool', arguments => {} } );
    my ( $j_cap, undef, $st_cap )   = mcp_raw( $d, undef, 'tools/call', { name => 'probe_echo', arguments => { word => 'x' } } );
    is( $st_pub, 401, 'tools/call of a PUBLIC tool with no bearer is a 401' );
    is( $st_none, 401, 'as is a name that does not exist' );
    delete $_->{id} for $j_pub, $j_none, $j_cap;
    is_deeply( $j_pub, $j_none, 'the two answers are the same, whole (the request id apart)' );
    is_deeply( $j_pub, $j_cap, 'and the same as a capability tool' );
    is( $st_cap, 401, 'which is a 401' );
    my ( undef, $raw_bad, $st_bad ) = mcp_raw( $d, 'Bearer probe:not-a-token', 'tools/call',
        { name => 'probe_lookup', arguments => { q => 'x' } } );
    is( $st_bad, 401, 'a bearer that does not verify is a 401 too' );
};

done_testing();
