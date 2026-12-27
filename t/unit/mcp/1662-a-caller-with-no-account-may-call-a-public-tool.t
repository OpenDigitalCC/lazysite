#!/usr/bin/perl
# SM1662 step 2 (C2, C3, C4, C8): A CALLER WITH NO ACCOUNT MAY CALL A PUBLIC TOOL.
#
# The real lazysite-mcp.pl is run as a subprocess against a temporary site whose
# extension (probe) declares PUBLIC rows, and a second extension (probe2) that is
# then switched off. The users tool is a stub: the account's name decides its
# grants, and it writes a line each time it is asked, so a test can show that a
# public call asks it nothing.
#
# What is held, one subtest each: the switch (and `public_tools` in
# /.well-known/ai-partner); the listing with no bearer; a public call run as the
# public caller, with the context the handler saw; three identical 401s; a bearer
# that does not verify; an account without mcp; an instance_wide public row; the
# maintenance answer; bad arguments; the four limits, the /64, the unreadable
# counter and the site limit; the audit log (one line a call, no argument, one
# refusal line an hour); and C8 (a handler's own `retryable`).
#
# The switch-off answers, whole, are held by the sibling test
# 1675-the-door-with-the-public-switch-off-answers-as-before.t.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                     qw(site_tempdir repo_root run_child run_processor);
use Lazysite::Manager::Extensions  qw(action_extension_enable action_extension_disable);
use Lazysite::Extensions::Declared qw(unmirror);

delete $ENV{LAZYSITE_LOG_LEVEL};    # the default level: a test at ERROR hid a leak
my $root = repo_root();
my $F    = JSON::PP::false;
my $M    = 'ProbePub';

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

sub write_extension {
    my ( $path, $desc ) = @_;
    my $json = JSON::PP->new->canonical->ascii->encode($desc);
    $json =~ s/'/'\\''/g;
    spit( $path, "#!/usr/bin/perl\nprint q'$json' if \@ARGV && \$ARGV[0] eq '--describe';\nexit 0;\n" );
    chmod 0755, $path or die $!;
    return;
}

sub schema {
    my (%props) = @_;
    return { type => 'object', properties => {%props}, required => [ sort keys %props ], additionalProperties => $F };
}

sub pub {
    my (%r) = @_;
    return {
        gate => 'PUBLIC', public_reason => 'the test says so', title => $r{title} // 'A public tool',
        params => [], input_schema => { type => 'object', properties => {}, additionalProperties => $F },
        %r,
    };
}

sub rows {
    return (
        { name => 'probe-echo', mcp => 'probe_echo', handler => "${M}::Actions::echo",
            gate         => ['probe_things'], cookie_cap => 'probe_things', mutates => 1,
            params       => [ { name => 'word', in => 'body', required => 1 } ],
            description  => 'Echo a word.',
            input_schema => schema( word => { type => 'string' } ),
        },
        { name => 'probe-who', mcp => 'probe_who', handler => "${M}::Actions::who",
            gate => 'ALWAYS', always_reason => 'it answers only who the caller is, which the caller already knows',
            params       => [], description => 'Who am I, to the probe.',
            input_schema => { type => 'object', properties => {}, additionalProperties => $F },
        },
        pub( name => 'probe-lookup', mcp => 'probe_lookup', handler => "${M}::Actions::lookup",
            title => 'Look a thing up', params => [ { name => 'q', in => 'query', required => 1 } ],
            description => 'Look a thing up by a word.', input_schema => schema( q => { type => 'string' } ) ),
        pub( name => 'probe-book', mcp => 'probe_book', handler => "${M}::Actions::book",
            title  => 'Ask for a booking', mutates => 1, sensitive => 1,
            params => [ { name => 'who', in => 'body', required => 1 } ],
            description => 'Ask for a booking.', input_schema => schema( who => { type => 'string' } ) ),
        pub( name => 'probe-ctx', mcp => 'probe_ctx', handler => "${M}::Actions::ctx",
            title => 'Show the context', description => 'Say what the handler was handed.' ),
        pub( name => 'probe-wide', mcp => 'probe_wide', handler => "${M}::Actions::wide",
            title => 'A wide change', mutates => 1, instance_wide => 1, description => 'Change something instance-wide.' ),
        pub( name => 'probe-boom', mcp => 'probe_boom', handler => "${M}::Actions::boom",
            title => 'A tool that dies', params => [ { name => 'q', in => 'query', required => 1 } ],
            description => 'Die with the argument.', input_schema => schema( q => { type => 'string' } ) ),
        pub( name => 'probe-acl', mcp => 'probe_acl', handler => "${M}::Actions::acl",
            title => 'Show the access state', description => 'Say what the access module believes of the caller.' ),
        pub( name => 'probe-refuse', mcp => 'probe_refuse', handler => "${M}::Actions::refuse",
            title => 'A tool that refuses', params => [ { name => 'mode', in => 'query', required => 1 } ],
            description => 'Refuse in the way the mode says.', input_schema => schema( mode => { type => 'string' } ) ),
    );
}

sub cap_info {
    return {
        section => 'Operations', label => 'Probe things', title => 'Probe the probe.',
        grants  => 'Ask the probe extension what it was handed.',
        unlocks => { ui => ['the probe panel'] },
    };
}

sub fixture {
    my $d    = site_tempdir();
    my $base = dirname($d);
    make_path( "$d/lazysite/auth", "$base/extensions/probe/lib/${M}", "$base/extensions/probe2/lib/${M}2" );
    spit( "$d/lazysite/lazysite.conf", "site_name: T\ncontrol_api_enabled: true\nmcp_enabled: true\n" );
    write_extension( "$base/extensions/probe.pl", {
            id => 'probe', name => 'Probe', contract => 1,
            config_file => 'lazysite/probe.conf', config_schema => [ { key => 'note', label => 'Note', type => 'text' } ],
            owns => { capabilities => ['probe_things'],
                hooks => { capability_info => { probe_things => cap_info() }, api_actions => [ rows() ] } },
    } );
    write_extension( "$base/extensions/probe2.pl", {
            id => 'probe2', name => 'Probe Two', contract => 1,
            config_file => 'lazysite/probe2.conf', config_schema => [ { key => 'note', label => 'Note', type => 'text' } ],
            owns => { capabilities => [],
                hooks => { api_actions => [ pub( name => 'probe2-lookup', mcp => 'probe2_lookup',
                            handler => "${M}2::Actions::lookup", title => 'Look a thing up in two',
                            params => [ { name => 'q', in => 'query', required => 1 } ],
                            description  => 'Look a thing up in the second extension.',
                            input_schema => schema( q => { type => 'string' } ) ) ] } },
    } );
    spit( "$base/extensions/probe/lib/${M}/Actions.pm", <<"PM" );
package ${M}::Actions;
use strict; use warnings;
sub _ran { my (\$c) = \@_; open my \$fh, '>>', "\$c->{docroot}/handler-ran" or return; print {\$fh} "\$c->{action}\\n"; close \$fh; return }
sub echo   { my (\$p, \$c) = \@_; _ran(\$c); return { ok => 1, word => \$p->{word}, user => \$c->{user} } }
sub who    { my (\$p, \$c) = \@_; _ran(\$c); return { ok => 1, user => \$c->{user}, channel => \$c->{channel} } }
sub lookup { my (\$p, \$c) = \@_; _ran(\$c); return { ok => 1, q => \$p->{q}, user => \$c->{user} } }
sub book   { my (\$p, \$c) = \@_; _ran(\$c); return { ok => 1, who => \$p->{who}, user => \$c->{user}, ip => \$c->{ip} } }
sub wide   { my (\$p, \$c) = \@_; _ran(\$c); return { ok => 1, user => \$c->{user} } }
sub boom   { my (\$p, \$c) = \@_; _ran(\$c); die "boom with \$p->{q}\\n" }
sub ctx {
    my (\$p, \$c) = \@_;
    _ran(\$c);
    no warnings 'once';
    return { ok => 1, user => \$c->{user}, caps => [ sort keys %{ \$c->{caps} } ], groups => \$c->{groups},
        reach => \$c->{reach}, public => \$c->{public}, ip => \$c->{ip}, channel => \$c->{channel},
        acl_groups => [ \@Lazysite::Auth::Acl::user_groups ], has_public_key => ( exists \$c->{public} ? 1 : 0 ) };
}
sub acl {
    my (\$p, \$c) = \@_;
    _ran(\$c);
    no warnings;
    require Lazysite::Auth::Acl;
    return { ok => 1, user => \$c->{user}, token_auth => \$Lazysite::Auth::Acl::token_auth,
        acl_user => \$Lazysite::Auth::Acl::auth_user, acl_docroot => \$Lazysite::Auth::Acl::DOCROOT,
        files_docroot => \$Lazysite::Manager::Files::DOCROOT, data_docroot => \$Lazysite::Manager::Data::DOCROOT,
        files_user => \$Lazysite::Manager::Files::auth_user, data_user => \$Lazysite::Manager::Data::auth_user,
        common_docroot => \$Lazysite::Manager::Common::DOCROOT, action => \$Lazysite::Manager::Common::action,
        acl_groups => [ \@Lazysite::Auth::Acl::user_groups ],
        is_operator => ( Lazysite::Auth::Acl::_is_operator() ? 1 : 0 ),
        may_read_any_rule => ( Lazysite::Auth::Acl::may_read_any_rule() ? 1 : 0 ) };
}
sub refuse {
    my (\$p, \$c) = \@_;
    _ran(\$c);
    my \$m = \$p->{mode};
    return { ok => 0, kind => 'custom', error => 'refused', retryable => 1 }          if \$m eq 'yes';
    return { ok => 0, kind => 'custom', error => 'refused' }                          if \$m eq 'no';
    return { ok => 0, kind => 'custom', error => 'refused', retryable => 0 }          if \$m eq 'zero';
    return { ok => 0, kind => 'busy',   error => 'refused', retryable => 0 }          if \$m eq 'zero_busy';
    return { ok => 0, kind => 'busy',   error => 'refused' }                          if \$m eq 'none_busy';
    return { ok => 0, kind => 'custom', error => 'refused', retryable => 'soon' }     if \$m eq 'junk';
    return { ok => 1 };
}
1;
PM
    spit( "$base/extensions/probe2/lib/${M}2/Actions.pm", <<"PM" );
package ${M}2::Actions;
use strict; use warnings;
sub lookup { my (\$p, \$c) = \@_; open my \$fh, '>>', "\$c->{docroot}/handler-ran" or die; print {\$fh} "probe2\\n"; close \$fh; return { ok => 1, q => \$p->{q} } }
1;
PM
    spit( "$d/users-stub.pl", <<'STUB' );
use strict; use warnings; use JSON::PP qw(encode_json decode_json);
my $in = do { local $/; <STDIN> };
my $r  = eval { decode_json($in) } || {};
my $u  = $r->{username} // '';
if ( open my $log, '>>', "$ENV{DOCUMENT_ROOT}/stub-asked" ) { print {$log} "$u\n"; close $log }
print( encode_json( { ok => 0, error => 'unknown' } ) ), exit 0 if $u =~ /unknown/;
my %caps = ( ui => 0 );
$caps{mcp}          = 1 unless $u eq 'nomcp';
$caps{probe_things} = 1 if $u eq 'op';
print encode_json( { ok => 1, settings => \%caps } );
STUB
    chmod 0755, "$d/users-stub.pl";
    $Lazysite::Manager::Extensions::DOCROOT = $d;
    unmirror();
    return ( $base, $d );
}

# Set keys in lazysite.conf (replacing any line for the key), after the
# extensions list the enable wrote.
sub set_conf {
    my ( $d, %kv ) = @_;
    my $conf = slurp("$d/lazysite/lazysite.conf");
    for my $k ( keys %kv ) { $conf =~ s/^\Q$k\E\s*:[^\n]*\n//mg }
    $conf .= "$_: $kv{$_}\n" for grep { defined $kv{$_} } sort keys %kv;
    spit( "$d/lazysite/lazysite.conf", $conf );
    return;
}

my $rpc = 0;

# One request to the real MCP server. %o: addr, env.
sub mcp_raw {
    my ( $d, $auth, $method, $params, %o ) = @_;
    my $body = $o{body} // encode_json( { jsonrpc => '2.0', id => ++$rpc, method => $method, params => $params // {} } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_AUTHORIZATION REDIRECT_HTTP_AUTHORIZATION)};
    $ENV{DOCUMENT_ROOT}       = $d;
    $ENV{REQUEST_METHOD}      = 'POST';
    $ENV{CONTENT_LENGTH}      = length $body;
    $ENV{REMOTE_ADDR}         = $o{addr} // '192.0.2.77';
    $ENV{HTTP_HOST}           = 'site.example';
    $ENV{LAZYSITE_USERS_TOOL} = "$d/users-stub.pl";
    $ENV{HTTP_AUTHORIZATION}  = $auth if defined $auth;
    $ENV{$_}                  = $o{env}{$_} for keys %{ $o{env} || {} };
    my $r = run_child( [ $^X, "-I$root/lib", "$root/lazysite-mcp.pl" ], stdin => $body );
    my ($jb)     = $r->{out} =~ /\r?\n\r?\n(.*)/s;
    my ($status) = $r->{out} =~ /^Status: (\d+)/m;
    my $data = eval { decode_json( $jb // '' ) } // { _raw => $r->{out}, _err => $r->{err} };
    return ( $data, $r->{out}, $status // 200, $r->{err} );
}

sub call_tool {
    my ( $d, $auth, $name, $args, %o ) = @_;
    return mcp_raw( $d, $auth, 'tools/call', { name => $name, arguments => $args // {} }, %o );
}

sub result_of {
    my ($resp) = @_;
    my $t      = $resp->{result}{content}[0]{text} // '';
    return eval { decode_json($t) } // { _text => $t, _error => $resp->{error} };
}

sub names_of { my ($r) = @_; return [ sort map { $_->{name} } @{ $r->{result}{tools} || [] } ] }

sub ran { my ($d) = @_; return slurp("$d/handler-ran") }
sub reset_state {
    my ($d) = @_;
    unlink "$d/handler-ran", "$d/stub-asked", "$d/lazysite/logs/public-calls.tsv", "$d/lazysite/logs/audit.log",
        "$d/lazysite/logs/public-calls-logged.tsv", "$d/lazysite/auth/groups-settings.json", "$d/syslog-dump";
    return;
}

# What the counter and the audit log hold of public calls.
sub counter_text { return slurp("$_[0]/lazysite/logs/public-calls.tsv") }
sub audit_public { return grep { /\| public-call \|/ } split /\n/, slurp("$_[0]/lazysite/logs/audit.log") }

# The 401 / refusal answer with the request id taken out, for comparing whole.
sub whole {
    my ($raw) = @_;
    my ( $head, $jb ) = $raw =~ /\A(.*?)\r?\n\r?\n(.*)\z/s;
    my $b = eval { decode_json($jb) } || {};
    $b->{id} = 0;
    return { head => $head, body => $b };
}

my ( $base, $d ) = fixture();
ok( action_extension_enable('extensions/probe.pl')->{ok},  'probe is enabled' );
ok( action_extension_enable('extensions/probe2.pl')->{ok}, 'probe2 is enabled' );
my @PUBLIC = qw(probe2_lookup probe_acl probe_book probe_boom probe_ctx probe_lookup probe_refuse probe_wide);
my @INTRO = qw(describe_capabilities whoami);

my $TK = 'Bearer tk:lzs_x';

# ---- C2: the switch ---------------------------------------------------------------

subtest 'the switch is off by default: a call with no bearer is the 401 of today, and ai-partner says so' => sub {
    reset_state($d);
    my ( $j, undef, $st ) = call_tool( $d, undef, 'probe_lookup', { q => 'x' } );
    is( $st,     401, 'a public tool with no bearer: 401' );
    is( ran($d), '',  'and the handler did not run' );
    my ($ai) = run_processor( $d, '/.well-known/ai-partner' ) =~ /\r?\n\r?\n(.*)/s;
    my $doc = decode_json($ai);
    ok( exists $doc->{public_tools}, 'ai-partner has the key public_tools' );
    ok( JSON::PP::is_bool( $doc->{public_tools} ) && !$doc->{public_tools}, 'false when the switch is absent' );
    for my $v (qw(true on yes 1 enabled)) {
        set_conf( $d, mcp_public => $v );
        ($ai) = run_processor( $d, '/.well-known/ai-partner' ) =~ /\r?\n\r?\n(.*)/s;
        $doc = decode_json($ai);
        ok( JSON::PP::is_bool( $doc->{public_tools} ) && $doc->{public_tools}, "true for mcp_public: $v" );
    }
    for my $v (qw(false off no 0 disabled maybe)) {
        set_conf( $d, mcp_public => $v );
        ($ai) = run_processor( $d, '/.well-known/ai-partner' ) =~ /\r?\n\r?\n(.*)/s;
        $doc = decode_json($ai);
        ok( JSON::PP::is_bool( $doc->{public_tools} ) && !$doc->{public_tools}, "false for mcp_public: $v" );
        my ( undef, undef, $s ) = call_tool( $d, undef, 'probe_lookup', { q => 'x' } );
        is( $s, 401, "and the door still answers 401 for mcp_public: $v" );
    }
    set_conf( $d, mcp_public => undef );
};

subtest 'public_tools in ai-partner is true only when the MCP door is on and the public switch is on' => sub {
    my %want = ( 'true/true' => 1, 'true/false' => 0, 'false/true' => 0, 'false/false' => 0 );
    for my $k ( sort keys %want ) {
        my ( $mcp, $pub ) = split m{/}, $k;
        set_conf( $d, mcp_enabled => $mcp, mcp_public => $pub );
        my ($ai) = run_processor( $d, '/.well-known/ai-partner' ) =~ /\r?\n\r?\n(.*)/s;
        my $doc = decode_json($ai);
        is( $doc->{public_tools} ? 1 : 0, $want{$k}, "mcp_enabled $mcp, mcp_public $pub: public_tools is " . ( $want{$k} ? 'true' : 'false' ) );
        unlike( $doc->{modes}{mcp} // '', qr/public tools/i, 'and modes.mcp does not offer them' ) unless $want{$k};
    }
    set_conf( $d, mcp_enabled => 'true', mcp_public => undef );
};

subtest 'switch on: the listing with no bearer carries the public tools of enabled extensions, with their real descriptions' => sub {
    set_conf( $d, mcp_public => 'true' );
    my ($anon) = mcp_raw( $d, undef, 'tools/list' );
    is_deeply( names_of($anon), [ sort @INTRO, @PUBLIC ], 'the two introspection tools and every public tool of the enabled extension' )
        or diag explain names_of($anon);
    my %t = map { $_->{name} => $_ } @{ $anon->{result}{tools} };
    ok( !exists $t{probe_echo} && !exists $t{probe_who}, 'no other declared tool' );
    is( $t{probe_lookup}{description}, 'Look a thing up by a word.', 'a public tool carries its real description' );
    unlike( $t{probe_lookup}{description}, qr/REDUCED TO INTROSPECTION/, 'with no reduced-listing prefix' );
    is( $t{probe_lookup}{title},                    'Look a thing up', 'and its title' );
    is( $t{probe_book}{annotations}{sensitiveHint}, JSON::PP::true,    'and its class' );
    like( $t{whoami}{description}, qr/^THIS LISTING IS REDUCED TO INTROSPECTION/, 'the introspection tools keep their note, as today' );

    my ($acct_on) = mcp_raw( $d, $TK, 'tools/list' );
    set_conf( $d, mcp_public => undef );
    my ($acct_off) = mcp_raw( $d, $TK, 'tools/list' );
    is_deeply( $acct_on->{result}, $acct_off->{result}, 'a verified account sees the same listing with the switch on or off' );
    my ($anon_off) = mcp_raw( $d, undef, 'tools/list' );
    is_deeply( names_of($anon_off), [@INTRO], 'and with it off, no bearer sees the two introspection tools' );
    set_conf( $d, mcp_public => 'true' );
    my ($bad) = mcp_raw( $d, 'Bearer unknown:lzs_x', 'tools/list' );
    is_deeply( names_of($bad), [@INTRO], 'a bearer that does not verify is listed the introspection tools only' );
    set_conf( $d, mcp_public => undef );
};

# ---- C3: the public caller ---------------------------------------------------------

subtest 'switch on, no bearer, a public tool: it runs as the public caller' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    my ( $j, undef, $st ) = call_tool( $d, undef, 'probe_ctx', {}, addr => '192.0.2.77' );
    is( $st, 200, 'answered' );
    my $r = result_of($j);
    ok( $r->{ok}, 'the handler ran' ) or diag explain $j;
    is( $r->{user}, '', 'user is the empty string' );
    is_deeply( $r->{caps},       [], 'caps is empty' );
    is_deeply( $r->{groups},     [], 'groups is empty' );
    is_deeply( $r->{reach},      {}, 'reach is empty' );
    is_deeply( $r->{acl_groups}, [], 'no account group was loaded into the ACL module' );
    ok( $r->{public}, 'public is true' );
    is( $r->{ip},               '192.0.2.77',  'the address is the request address' );
    is( $r->{channel},          'mcp',         'the channel is mcp' );
    is( ran($d),                "probe-ctx\n", 'the handler ran once' );
    is( slurp("$d/stub-asked"), '', 'no account was asked for: the users tool was not run' );

    # A write too, with an argument.
    ($j) = call_tool( $d, undef, 'probe_book', { who => 'ann' } );
    $r = result_of($j);
    ok( $r->{ok} && $r->{who} eq 'ann' && $r->{user} eq '', 'a public write runs' ) or diag explain $j;

    # An empty Authorization header is no header.
    ($j) = mcp_raw( $d, undef, 'tools/call', { name => 'probe_lookup', arguments => { q => 'a' } }, env => { HTTP_AUTHORIZATION => '', REDIRECT_HTTP_AUTHORIZATION => '' } );
    ok( result_of($j)->{ok}, 'an empty Authorization header is none, and the call runs' ) or diag explain $j;

    # A verified account calling a public tool: its own path.
    ($j) = call_tool( $d, $TK, 'probe_lookup', { q => 'cats' } );
    $r = result_of($j);
    is( $r->{user}, 'tk', 'a verified account runs it as itself' ) or diag explain $j;
    ok( !exists $r->{public}, 'on the path it has always had' );
    set_conf( $d, mcp_public => undef );
};

subtest 'no bearer: a tool that is not public, a public tool of an extension that is off, and a name that does not exist answer one 401' => sub {
    set_conf( $d, mcp_public => 'true' );
    ok( action_extension_disable('extensions/probe2.pl')->{ok}, 'probe2 is switched off' );
    reset_state($d);
    my ( undef, $raw_cap,  $s1 ) = call_tool( $d, undef, 'probe_echo', { word => 'x' } );
    my ( undef, $raw_off,  $s2 ) = call_tool( $d, undef, 'probe2_lookup', { q => 'x' } );
    my ( undef, $raw_none, $s3 ) = call_tool( $d, undef, 'probe_no_such_tool', {} );
    my ( undef, $raw_who,  $s4 ) = call_tool( $d, undef, 'probe_who',          {} );
    is_deeply( [ $s1, $s2, $s3, $s4 ], [ 401, 401, 401, 401 ], 'all four are 401' );
    is_deeply( whole($raw_cap), whole($raw_none), 'a capability tool and a missing name: the same answer, whole' );
    is_deeply( whole($raw_off), whole($raw_none), 'a public tool of an extension that is off and a missing name: the same, whole' );
    is_deeply( whole($raw_who), whole($raw_none), 'an ALWAYS tool and a missing name: the same, whole' );
    is( ran($d), '', 'no handler ran' );
    my ($anon) = mcp_raw( $d, undef, 'tools/list' );
    ok( !grep( { $_ eq 'probe2_lookup' } @{ names_of($anon) } ), 'and the extension that is off lists no tool' );
    ok( action_extension_enable('extensions/probe2.pl')->{ok}, 'probe2 is switched on again' );
    my ($j) = call_tool( $d, undef, 'probe2_lookup', { q => 'x' } );
    ok( result_of($j)->{ok}, 'and with it on, its public tool runs for the public caller' ) or diag explain $j;
    set_conf( $d, mcp_public => undef );
};

subtest 'a bearer that does not verify is never run as public' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    my ( undef, $raw_none ) = call_tool( $d, undef, 'probe_no_such_tool', {} );
    for my $h ( 'Bearer unknown:lzs_x', 'Basic eDp5', 'Bearer !!!', 'Bearer', 'Bearer ', '0', ' ', 'Token abc', 'bearer tk:lzs_x', 'Bearer tk lzs_x' ) {
        my ( $j, $raw, $st ) = call_tool( $d, $h, 'probe_lookup', { q => 'x' } );
        is( $st,     401, "Authorization '$h': 401" ) or diag explain $j;
        is( ran($d), '',  'and the handler did not run' );
    }
    my ( undef, undef, $st ) = call_tool( $d, undef, 'probe_lookup', { q => 'x' }, env => { REDIRECT_HTTP_AUTHORIZATION => 'Basic eDp5' } );
    is( $st, 401, 'a bad header that arrived as REDIRECT_HTTP_AUTHORIZATION: 401' );
    ( undef, undef, $st ) = call_tool( $d, undef, 'probe_lookup', { q => 'x' }, env => { HTTP_AUTHORIZATION => '', REDIRECT_HTTP_AUTHORIZATION => 'Bearer unknown:lzs_x' } );
    is( $st,     401, 'and an empty one beside a bad redirect header: 401' );
    is( ran($d), '',  'no handler ran' );
    set_conf( $d, mcp_public => undef );
};

subtest 'a verified account without mcp, calling a public tool, gets what it gets today' => sub {
    reset_state($d);
    my ($off) = call_tool( $d, 'Bearer nomcp:lzs_x', 'probe_lookup', { q => 'x' } );
    set_conf( $d, mcp_public => 'true' );
    my ($on) = call_tool( $d, 'Bearer nomcp:lzs_x', 'probe_lookup', { q => 'x' } );
    ok( $off->{error}, 'refused with the switch off' );
    like( $off->{error}{message}, qr/'mcp' capability is required/, 'for the channel capability' );
    is_deeply( $on, { %$off, id => $on->{id} }, 'and the same refusal with it on' );
    is( ran($d), '', 'the handler did not run' );
    set_conf( $d, mcp_public => undef );
};

subtest 'an instance_wide public row is refused for the public caller' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    my ( $j, undef, $st ) = call_tool( $d, undef, 'probe_wide', {} );
    ok( $j->{error}, 'refused' ) or diag explain $j;
    is( $j->{error}{code}, -32002, 'with the code of a refusal that will not change' );
    like( $j->{error}{message} // '', qr/whole instance/, 'saying it changes the whole instance' );
    is( ran($d),                    '', 'the handler did not run' );
    is( counter_text($d),           '', 'and the counter has no line for it' );
    is( scalar( audit_public($d) ), 0,  'nor the audit log' );
    set_conf( $d, mcp_public => undef );
};

subtest 'maintenance mode: the public caller gets the maintenance answer' => sub {
    set_conf( $d, mcp_public => 'true', maintenance => 'on' );
    reset_state($d);
    my ( $j, $raw, $st ) = call_tool( $d, undef, 'probe_lookup', { q => 'x' } );
    is( $st,                      503,          'the maintenance answer is a 503' );
    is( $j->{error}{code},       -32004,        'the maintenance code' );
    is( $j->{error}{data}{kind}, 'maintenance', 'of kind maintenance' );
    like( $raw, qr/^Retry-After: \d+/m, 'with Retry-After' );
    is( ran($d),                    '', 'the handler did not run' );
    is( counter_text($d),           '', 'the counter has no line for it' );
    is( scalar( audit_public($d) ), 0,  'nor the audit log' );
    my ($anon) = mcp_raw( $d, undef, 'tools/list' );
    ok( scalar @{ $anon->{result}{tools} || [] }, 'discovery stays open' );
    my ( $j2, undef, $st2 ) = call_tool( $d, undef, 'probe_no_such_tool', {} );
    is( $st2, 401, 'a name that is not public is still the 401, whatever the site is doing' );
    set_conf( $d, mcp_public => undef, maintenance => undef );
};

subtest 'bad arguments are refused before the handler' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    my ($j) = call_tool( $d, undef, 'probe_lookup', { q => 'x', extra => 'y' } );
    is( $j->{error}{code}, -32602, 'an argument the tool does not take: -32602' );
    like( $j->{error}{message}, qr/Unknown argument/, 'said so' );
    ($j) = call_tool( $d, undef, 'probe_lookup', {} );
    like( $j->{error}{message} // '', qr/Missing required argument/, 'a missing argument is named' );
    ($j) = mcp_raw( $d, undef, 'tools/call', { name => 'probe_lookup', arguments => 'text' } );
    ok( $j->{error}, 'arguments that are not an object are refused' ) or diag explain $j;
    is( ran($d), '', 'the handler never ran' );
    my @pc = audit_public($d);
    is( scalar( grep { /probe_lookup \| \S+ \| fail \| mcp \| invalid arguments/ } @pc ), 2, 'the two calls with bad arguments are audited as invalid arguments' ) or diag explain \@pc;
    is( scalar(@pc), 2, 'and the call whose arguments were no object is not audited' );
    is( scalar( () = counter_text($d) =~ /^C\t/mg ), 2, 'nor counted' );
    set_conf( $d, mcp_public => undef );
};

subtest 'the public caller is no operator: the access module is told who it is, as it is for an account' => sub {
    set_conf( $d, mcp_public => 'true' );
    for my $managers ( 0, 1 ) {
        reset_state($d);
        spit( "$d/lazysite/auth/groups-settings.json", '{"managers":{"manager":1,"ui":1}}' ) if $managers;
        my $site = $managers ? 'a site with a manager group' : 'a site with none';
        my ($pj) = call_tool( $d, undef, 'probe_acl', {} );
        my $p    = result_of($pj);
        ok( $p->{ok}, "$site: the handler ran" ) or diag explain $pj;
        is( $p->{is_operator},       0, "$site: the public caller is no operator" );
        is( $p->{may_read_any_rule}, 0, "$site: and may not read any access rule" );
        is( $p->{token_auth}, 1, "$site: it is a token-style caller (never an operator)" );
        is( $p->{acl_user},    '', "$site: the access module has no user" );
        is( $p->{acl_docroot}, $d, "$site: and the site's own root" );
        is_deeply( $p->{acl_groups}, [], "$site: and no groups" );
        my ($aj) = call_tool( $d, $TK, 'probe_acl', {} );
        my $a = result_of($aj);
        is( $a->{is_operator}, $p->{is_operator}, "$site: an account's answer is the same for operator" );
        is( $a->{may_read_any_rule}, $p->{may_read_any_rule}, "$site: and for reading any rule" );
        for my $k (qw(files_docroot data_docroot common_docroot)) {
            is( $p->{$k}, $d, "$site: $k is the site's root, as it is for an account" );
            is( $a->{$k}, $d, "$site: and for the account" );
        }
        is( $p->{action},     'mcp', "$site: the action is mcp" );
        is( $p->{files_user}, '',    "$site: the file module's actor is empty" );
        is( $p->{data_user},  '',    "$site: and the data module's" );
    }
    set_conf( $d, mcp_public => undef );
};

subtest 'a public caller\'s argument reaches no log, and no line of a log can be forged by it' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    my $mark  = 'RECOGNISABLE-9271';
    my $value = "$mark\nERROR [lazysite] [forged] a line the engine did not write $mark";
    my %env = ( LAZYSITE_SYSLOG_DUMP => "$d/syslog-dump", LAZYSITE_FORWARD_DIAGNOSTICS => 1 );
    my ( $j, undef, undef, $err ) = call_tool( $d, undef, 'probe_boom', { q => $value }, env => \%env );
    my $r = result_of($j);
    ok( !$r->{ok} && $r->{kind} eq 'cannot-tell', 'the handler died and the caller was told only that it could not run' ) or diag explain $j;
    like( $err, qr/a hook died/, 'the death is in the error log at the default level (so the checks below look at something)' );
    unlike( $err, qr/\Q$mark\E/,            'and the argument is not in it' );
    unlike( $err, qr/^ERROR \[lazysite\]/m, 'no line of it begins as the engine\'s own would' );
    my $dump = slurp("$d/syslog-dump");
    like( $dump, qr/a hook died/, 'the death reached the syslog copy' );
    unlike( $dump, qr/\Q$mark\E/, 'and the argument is not in that' );
    unlike( $dump, qr/forged/,    'nor the forged line' );

# An account's call is told why, and the log carries it; one line, whatever the value held.
    reset_state($d);
    ( $j, undef, undef, $err ) = call_tool( $d, $TK, 'probe_boom', { q => $value }, env => \%env );
    like( $err, qr/a hook died/, 'for an account the death is logged' );
    my @stray = grep { length && !/^\[\d{4}-\d\d-\d\d / } split /\n/, $err;
    is( scalar(@stray), 0, 'and every line of the error log begins as a log line does: the newline in the value made none' ) or diag explain \@stray;
    my @dump_stray = grep { length && !/^\S+ \[\d{4}-\d\d-\d\d / } split /\n/, slurp("$d/syslog-dump");
    is( scalar(@dump_stray), 0, 'and so does every line of the syslog copy' ) or diag explain \@dump_stray;

    # The source of the public caller's death line holds nothing of the error.
    my $src = slurp("$root/lib/Lazysite/Extensions/Hooks.pm");
    my ($pub) = $src =~ /if \(\$public\) \{(.*?)\n\s+\}\n/s;
    unlike( $pub // 'x', qr/why\s*=>/, 'the public branch of call_hook logs no why' );
    set_conf( $d, mcp_public => undef );
};

subtest 'a public tool is open only when its hook would run: an extension that requires one that is off is not listed, and gets the same 401' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    my $dir = "$base/extensions/probe3/lib/${M}3";
    make_path($dir);
    write_extension( "$base/extensions/probe3.pl", {
            id => 'probe3', name => 'Probe Three', contract => 1,
            config_file => 'lazysite/probe3.conf', config_schema => [ { key => 'note', label => 'Note', type => 'text' } ],
            owns => { capabilities => [], requires => ['probe'],
                hooks => { api_actions => [ pub( name => 'probe3-lookup', mcp => 'probe3_lookup',
                            handler => "${M}3::Actions::lookup", title => 'Look a thing up in three',
                            params => [ { name => 'q', in => 'query', required => 1 } ],
                            description  => 'Look a thing up in the third extension.',
                            input_schema => schema( q => { type => 'string' } ) ) ] } },
    } );
    spit( "$dir/Actions.pm", <<"PM" );
package ${M}3::Actions;
use strict; use warnings;
sub lookup { my (\$p, \$c) = \@_; open my \$fh, '>>', "\$c->{docroot}/handler-ran" or die; print {\$fh} "probe3\\n"; close \$fh; return { ok => 1, q => \$p->{q} } }
1;
PM
    ok( action_extension_enable('extensions/probe3.pl')->{ok}, 'probe3 is enabled' );
    my ($on) = mcp_raw( $d, undef, 'tools/list' );
    ok( ( grep { $_ eq 'probe3_lookup' } @{ names_of($on) } ), 'with what it requires on, its public tool is listed' ) or diag explain names_of($on);
    my ($j) = call_tool( $d, undef, 'probe3_lookup', { q => 'x' } );
    ok( result_of($j)->{ok}, 'and runs' ) or diag explain $j;

    my $conf = slurp("$d/lazysite/lazysite.conf");
    ( my $without = $conf ) =~ s{^[ \t]+-[ \t]+\S*/probe\.pl[ \t]*\n}{}m;
    isnt( $without, $conf, 'the extension probe3 requires is taken out of the enabled list' );
    spit( "$d/lazysite/lazysite.conf", $without );
    reset_state($d);
    my ($off) = mcp_raw( $d, undef, 'tools/list' );
    ok( !( grep { $_ eq 'probe3_lookup' } @{ names_of($off) } ), 'a public tool whose extension is on but whose requirement is off is not listed' ) or diag explain names_of($off);
    my ( undef, $raw_off, $s_off ) = call_tool( $d, undef, 'probe3_lookup', { q => 'x' } );
    my ( undef, $raw_none, $s_none ) = call_tool( $d, undef, 'probe_no_such_tool', {} );
    is_deeply( [ $s_off, $s_none ], [ 401, 401 ], 'it is a 401' );
    is_deeply( whole($raw_off), whole($raw_none), 'the same answer, whole, as a name that does not exist' );
    is( ran($d), '', 'and nothing ran' );
    spit( "$d/lazysite/lazysite.conf", $conf );
    ($j) = call_tool( $d, undef, 'probe3_lookup', { q => 'x' } );
    ok( result_of($j)->{ok}, 'with the requirement back on it runs again' ) or diag explain $j;
    ok( action_extension_disable('extensions/probe3.pl')->{ok}, 'probe3 is switched off again' );
    set_conf( $d, mcp_public => undef );
};

subtest 'the shapes of request that carry no credential: a cookie, a notification, a batch' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    my ($j) = call_tool( $d, undef, 'probe_ctx', {}, env => { HTTP_COOKIE => 'lazysite_auth=abc; session=x' } );
    my $r = result_of($j);
    ok( $r->{ok} && $r->{public} && $r->{user} eq '', 'a cookie alone is no credential: the call runs as the public caller' ) or diag explain $j;
    is( slurp("$d/stub-asked"), '', 'and no account was asked for' );

    reset_state($d);
    my $note = encode_json( { jsonrpc => '2.0', method => 'tools/call', params => { name => 'probe_book', arguments => { who => 'a' } } } );
    my ( undef, undef, $st ) = mcp_raw( $d, undef, 'tools/call', undef, body => $note );
    is( $st, 202, 'a notification naming a public tool is accepted and answered with nothing' );
    is( ran($d),          '', 'the handler did not run' );
    is( counter_text($d), '', 'and nothing was counted' );

    my $batch = encode_json( [ { jsonrpc => '2.0', id => 1, method => 'tools/call', params => { name => 'probe_book', arguments => { who => 'a' } } } ] );
    my ($bj) = mcp_raw( $d, undef, 'tools/call', undef, body => $batch );
    is( $bj->{error}{code}, -32700, 'a batch is refused as it is today' ) or diag explain $bj;
    is( ran($d),                    '', 'the handler did not run' );
    is( counter_text($d),           '', 'and nothing was counted' );
    is( scalar( audit_public($d) ), 0,  'nor audited' );
    set_conf( $d, mcp_public => undef );
};

subtest 'params that is not an object is refused with -32602 for every method, with the switch off and on, and is logged nowhere' => sub {
    my $secret = 'SECRET-PARAMS-5521';
    for my $sw ( 'off', 'on' ) {
        set_conf( $d, mcp_public => ( $sw eq 'on' ? 'true' : undef ) );
        reset_state($d);
        for my $method ( 'tools/call', 'tools/list', 'initialize', 'ping', 'no/such' ) {
            for my $p ( $secret, [$secret], 5, JSON::PP::true ) {
                my $shape = ref $p ? ( JSON::PP::is_bool($p) ? 'a boolean' : 'a list' ) : ( $p =~ /\A\d+\z/ ? 'a number' : 'a string' );
                my ( $j, $raw, $st, $err ) = mcp_raw( $d, undef, $method, $p );
                is( $j->{error}{code}, -32602, "$method with params $shape, switch $sw: -32602" ) or diag explain [ $j, $err ];
                unlike( $raw . $err, qr/\Q$secret\E/, 'and the value is in neither the answer nor the error log' );
            }
        }
        is( ran($d), '', "switch $sw: nothing ran" );
    }
    my ($nj) = mcp_raw( $d, undef, 'tools/list', undef, body => '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":null}' );
    ok( $nj->{result}, 'params of null is as no params: the call goes on' ) or diag explain $nj;
    set_conf( $d, mcp_public => undef );
};

# ---- C4: the limit and the audit line -----------------------------------------------

subtest 'the eleventh write in an hour from one address is refused with kind rate, retryable' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    for my $n ( 1 .. 10 ) {
        my ($j) = call_tool( $d, undef, 'probe_book', { who => "w$n" }, addr => '192.0.2.50' );
        ok( result_of($j)->{ok}, "write $n runs" ) or diag explain $j;
    }
    my ( $j, undef, $st ) = call_tool( $d, undef, 'probe_book', { who => 'w11' }, addr => '192.0.2.50' );
    ok( $j->{error}, 'the eleventh is a JSON-RPC error' ) or diag explain $j;
    is( $j->{error}{data}{kind},      'rate',         'of kind rate' );
    is( $j->{error}{data}{retryable}, JSON::PP::true, 'marked retryable' );
    ok( $j->{error}{data}{retry_after} >= 1, 'with a time to wait' );
    like( $j->{error}{message}, qr/this address/, q{saying whose count it was} );
    is( scalar( () = ran($d) =~ /probe-book/g ), 10, 'the handler ran ten times, not eleven' );
    my ($j2) = call_tool( $d, undef, 'probe_book', { who => 'other' }, addr => '192.0.2.51' );
    ok( result_of($j2)->{ok}, 'another address is not refused' );
    my ($j3) = call_tool( $d, undef, 'probe_lookup', { q => 'a' }, addr => '192.0.2.50' );
    ok( result_of($j3)->{ok}, 'a read from the refused address is not a write' );
    my ($j4) = call_tool( $d, $TK, 'probe_book', { who => 'acct' }, addr => '192.0.2.50' );
    is( result_of($j4)->{user}, 'tk', 'and a verified account from that address is not counted, nor refused' );
    set_conf( $d, mcp_public => undef );
};

subtest 'the read limit, the site limit and the /64, with small limits' => sub {
    set_conf( $d, mcp_public => 'true', mcp_public_read_per_address_hour => 2, mcp_public_read_per_hour => 3,
        mcp_public_write_per_address_hour => 2, mcp_public_write_per_hour => 3 );
    reset_state($d);
    for my $n ( 1 .. 2 ) { ok( result_of( ( call_tool( $d, undef, 'probe_lookup', { q => 'a' }, addr => '192.0.2.60' ) )[0] )->{ok}, "read $n" ) }
    my ($j) = call_tool( $d, undef, 'probe_lookup', { q => 'a' }, addr => '192.0.2.60' );
    is( $j->{error}{data}{kind}, 'rate', 'the third read from one address is refused' );
    like( $j->{error}{message}, qr/this address/, q{by the limit for an address} );
    ok( result_of( ( call_tool( $d, undef, 'probe_lookup', { q => 'a' }, addr => '192.0.2.61' ) )[0] )->{ok}, 'a second address reads (site count 3)' );
    ($j) = call_tool( $d, undef, 'probe_lookup', { q => 'a' }, addr => '192.0.2.62' );
    is( $j->{error}{data}{kind}, 'rate', 'and the site limit stops a third address' );
    like( $j->{error}{message}, qr/all visitors/, q{by the limit for the site} );

    reset_state($d);
    ok( result_of( ( call_tool( $d, undef, 'probe_book', { who => 'a' }, addr => '2001:db8:1:2::1' ) )[0] )->{ok}, 'a write from one address in a /64' );
    ok( result_of( ( call_tool( $d, undef, 'probe_book', { who => 'a' }, addr => '2001:db8:1:2:ffff::9' ) )[0] )->{ok}, 'a write from another address in the same /64' );
    ($j) = call_tool( $d, undef, 'probe_book', { who => 'a' }, addr => '2001:db8:1:2:1234::5' );
    is( $j->{error}{data}{kind}, 'rate', 'a third address in the /64 is refused: they share a count' );
    ok( result_of( ( call_tool( $d, undef, 'probe_book', { who => 'a' }, addr => '2001:db8:1:3::1' ) )[0] )->{ok}, 'the next /64 is not (site count 3)' );
    ($j) = call_tool( $d, undef, 'probe_book', { who => 'a' }, addr => '192.0.2.99' );
    is( $j->{error}{data}{kind}, 'rate', 'and the site write limit stops the next' );
    like( $j->{error}{message}, qr/all visitors/, q{by the site write limit} );
    set_conf( $d, mcp_public_read_per_address_hour => undef, mcp_public_read_per_hour => undef,
        mcp_public_write_per_address_hour => undef, mcp_public_write_per_hour => undef );
    set_conf( $d, mcp_public => undef );
};

subtest 'a counter that cannot be read refuses the call, and the handler does not run' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    make_path("$d/lazysite/logs");
    mkdir "$d/lazysite/logs/public-calls.tsv" or die $!;
    my ($j) = call_tool( $d, undef, 'probe_lookup', { q => 'a' } );
    ok( $j->{error}, 'refused' ) or diag explain $j;
    is( $j->{error}{data}{kind},      'cannot-tell', 'as a count that cannot be taken' );
    is( $j->{error}{data}{retryable}, JSON::PP::false, 'which waiting does not mend' );
    is( ran($d),                      '',              'the handler did not run' );
    rmdir "$d/lazysite/logs/public-calls.tsv";
    spit( "$d/lazysite/logs/public-calls.tsv", "not a record\n" );
    ($j) = call_tool( $d, undef, 'probe_lookup', { q => 'a' } );
    is( $j->{error}{data}{kind}, 'cannot-tell', 'a counter holding a line that is not a record refuses too' );
    is( ran($d), '',                            'and nothing ran' );
    reset_state($d);
    set_conf( $d, mcp_public => undef );
};

subtest 'the audit log: one public-call line each call, the address and the tool, no argument; one refusal line an hour' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    my $secret = 'SECRET-VALUE-4711';
    call_tool( $d, undef, 'probe_lookup', { q   => $secret }, addr => '192.0.2.5' );
    call_tool( $d, undef, 'probe_book',   { who => $secret }, addr => '192.0.2.5' );
    my ( $jb, undef, undef, $err ) = call_tool( $d, undef, 'probe_boom', { q => $secret }, addr => '192.0.2.5' );
    my $br = result_of($jb);
    ok( !$br->{ok} && $br->{kind} eq 'cannot-tell', 'a handler that dies is a refusal the door could not run' ) or diag explain $jb;
    unlike( $br->{error} // '', qr/\Q$secret\E|Actions\.pm/, 'and its answer to the public caller carries neither the argument nor a path' );
    call_tool( $d, undef, 'probe_refuse', { mode => 'no' }, addr => '192.0.2.5' );
    call_tool( $d, undef, 'probe_lookup', { q => 'a', extra => $secret }, addr => '192.0.2.5' );
    my $audit = slurp("$d/lazysite/logs/audit.log");
    my @lines = grep { /\| public-call \|/ } split /\n/, $audit;
    is( scalar @lines, 5, 'one public-call line for each of the five calls, a read included' ) or diag $audit;
    like( $lines[0], qr/ \|  \| public-call \| probe_lookup \| 192\.0\.2\.5 \| ok \| mcp\z/, 'user empty, the tool, the address, ok, origin mcp' );
    like( $lines[1], qr/ \| public-call \| probe_book \| 192\.0\.2\.5 \| ok \| mcp\z/, 'a write is logged' );
    like( $lines[2], qr/ \| public-call \| probe_boom \| 192\.0\.2\.5 \| fail \| mcp/, 'a handler that died is a fail' );
    like( $lines[3], qr/ \| public-call \| probe_refuse \| 192\.0\.2\.5 \| fail \| mcp/, 'a refusal by the handler is a fail' );
    like( $lines[4], qr/ \| public-call \| probe_lookup \| 192\.0\.2\.5 \| fail \| mcp/, 'a call with bad arguments is a fail' );
    unlike( $audit, qr/\Q$secret\E/, 'the argument value is nowhere in the audit log' );
    unlike( join( '', map { slurp($_) } glob("$d/lazysite/logs/*") ), qr/\Q$secret\E/, 'nor in any other file under logs/' );
    unlike( $err, qr/\Q$secret\E/, 'the error log carries no argument either' );

    # The one line the door itself writes when a tool's run dies cannot be provoked
    # through a handler (the loader catches a handler's death), so it is held by
    # reading the public caller's path: it names the tool and carries no error.
    my $src    = slurp("$root/lazysite-mcp.pl");
    my ($pc)   = $src          =~ /^sub _public_call \{(.*?)^\}/ms;
    my ($died) = ( $pc // '' ) =~ /(log_event\(\s*'ERROR',\s*'mcp',\s*'tool died'[^;]*;)/s;
    ok( defined $died, 'the public caller logs a tool that died' );
    unlike( $died // '', qr/err\s*=>|\$\@/, 'and the line carries no error and no argument' );
    unlike( $audit, qr/probe_refuse.*refused\b.*refused/, 'and the handler\'s error text is not the detail' );

    # A refusal by the limit is written once for an address, class and hour.
    reset_state($d);
    set_conf( $d, mcp_public_write_per_address_hour => 1 );
    call_tool( $d, undef, 'probe_book', { who => 'a' }, addr => '192.0.2.6' ) for 1 .. 4;
    my @pc = grep { /\| public-call \|/ } split /\n/, slurp("$d/lazysite/logs/audit.log");
    is( scalar @pc, 2, 'one call and one refusal line, for four attempts' ) or diag explain \@pc;
    like( $pc[1], qr/ \| public-call \| probe_book \| 192\.0\.2\.6 \| fail \| mcp \| rate limit: .*mcp_public_write_per_address_hour/, 'the refusal line says it was the rate limit, and the setting that holds it' );
    call_tool( $d, undef, 'probe_book', { who => 'a' }, addr => '192.0.2.7' ) for 1 .. 3;
    @pc = grep { /\| public-call \|/ } split /\n/, slurp("$d/lazysite/logs/audit.log");
    is( scalar @pc, 4, 'another address has its own call and its own one refusal line' );

    # An hour on: put the marks and the calls back an hour.
    my $f = "$d/lazysite/logs/public-calls.tsv";
    my $t = slurp($f);
    $t =~ s/^C\t(\d+)/'C'."\t".($1-3700)/mge;
    $t =~ s/^R\t(\d+)/'R'."\t".($1-1)/mge;
    spit( $f, $t );
    call_tool( $d, undef, 'probe_book', { who => 'a' }, addr => '192.0.2.6' ) for 1 .. 3;
    @pc = grep { /\| public-call \|/ } split /\n/, slurp("$d/lazysite/logs/audit.log");
    is( scalar( grep { /192\.0\.2\.6/ } @pc ), 4, 'an hour on: a new call line and one new refusal line for the address' ) or diag explain \@pc;
    set_conf( $d, mcp_public_write_per_address_hour => undef, mcp_public => undef );
};

subtest 'the address counted: a public peer\'s X-Forwarded-For is ignored, a private peer\'s is believed, an IPv4-mapped address is its IPv4 address' => sub {
    set_conf( $d, mcp_public => 'true', mcp_public_write_per_address_hour => 1 );
    my $book = sub { my ( $addr, $xff ) = @_; my ($j) = call_tool( $d, undef, 'probe_book', { who => 'a' }, addr => $addr, ( defined $xff ? ( env => { HTTP_X_FORWARDED_FOR => $xff } ) : () ) ); return $j };

    # A peer on a public address: the header is the caller's, and not believed.
    reset_state($d);
    my $first = $book->( '203.0.113.9', '198.51.100.1' );
    is( result_of($first)->{ip}, '203.0.113.9', 'a public peer: the address is the peer\'s' );
    my $second = $book->( '203.0.113.9', '198.51.100.2' );
    is( $second->{error}{data}{kind}, 'rate', 'a second call from it with another header is the same address, refused' );

# A peer on a private address, with no trusted_proxies set: believed (the default trust set).
    reset_state($d);
    $first = $book->( '10.0.0.5', '198.51.100.1' );
    is( result_of($first)->{ip}, '198.51.100.1', 'a private peer: the address is the header\'s' );
    $second = $book->( '10.0.0.5', '198.51.100.2' );
    ok( result_of($second)->{ok}, 'another header from it is another address, and passes' );
    my $third = $book->( '10.0.0.5', '198.51.100.1' );
    is( $third->{error}{data}{kind}, 'rate', 'the first header again is refused' );

    # With trusted_proxies naming none, a private peer's header is not believed either.
    set_conf( $d, trusted_proxies => 'none' );
    reset_state($d);
    $first  = $book->( '10.0.0.5', '198.51.100.1' );
    $second = $book->( '10.0.0.5', '198.51.100.2' );
    is( $second->{error}{data}{kind}, 'rate', 'with trusted_proxies: none a private peer is one address, whatever it sends' );
    set_conf( $d, trusted_proxies => undef );

    # An IPv4-mapped IPv6 address is its IPv4 address.
    reset_state($d);
    ok( result_of( $book->('192.0.2.50') )->{ok}, 'a write from 192.0.2.50' );
    for my $a ( '::ffff:192.0.2.50', '::ffff:c000:232' ) {
        my $j = $book->($a);
        is( $j->{error}{data}{kind}, 'rate', "$a shares the IPv4 count" ) or diag explain $j;
    }
    set_conf( $d, mcp_public_write_per_address_hour => undef, mcp_public => undef );
};

subtest 'a torn last line in the counter does not refuse every call; a bad setting and a counter that cannot be read are logged once an hour; a lock that is held too long is a retryable busy' => sub {
    set_conf( $d, mcp_public => 'true' );
    reset_state($d);
    make_path("$d/lazysite/logs");
    spit( "$d/lazysite/logs/public-calls.tsv", "C\t" . ( time - 10 ) . "\twrite\t192.0.2.1\nC\t17" );
    my ($j) = call_tool( $d, undef, 'probe_lookup', { q => 'a' } );
    ok( result_of($j)->{ok}, 'a counter whose last line was cut short: the call runs' ) or diag explain $j;
    unlike( counter_text($d), qr/C\t17\z/, 'and the torn line is gone' );
    like( counter_text($d), qr/\n\z/, 'the file ends in a newline' );

    # A bad setting: one WARN across three calls.
    reset_state($d);
    set_conf( $d, mcp_public_write_per_hour => 'abc' );
    my $errs = '';
    for ( 1 .. 3 ) { my @r = call_tool( $d, undef, 'probe_lookup', { q => 'a' } ); $errs .= $r[3] }
    is( scalar( () = $errs =~ /mcp_public_write_per_hour is not a whole number/g ), 1, 'a bad setting is logged once for three calls' ) or diag $errs;
    set_conf( $d, mcp_public_write_per_hour => undef );

    # A counter that cannot be read: one pair of lines across three calls, one audit line.
    reset_state($d);
    mkdir "$d/lazysite/logs/public-calls.tsv" or die $!;
    $errs = '';
    my @codes;
    for ( 1 .. 3 ) { my @r = call_tool( $d, undef, 'probe_lookup', { q => 'a' } ); $errs .= $r[3]; push @codes, $r[0]{error}{data}{kind} }
    is_deeply( \@codes, [ ('cannot-tell') x 3 ], 'each call is refused as a count that cannot be taken' );
    is( scalar( () = $errs =~ /the call counter cannot be used/g ), 1, 'the counter\'s trouble is logged once for three calls' ) or diag $errs;
    my @pc = audit_public($d);
    is( scalar(@pc), 1, 'and written to the audit log once for three calls' ) or diag explain \@pc;
    like( $pc[0] // '', qr/ \| public-call \| probe_lookup \| \S+ \| fail \| mcp \| the call counter cannot be used/, 'saying what it was' );
    rmdir "$d/lazysite/logs/public-calls.tsv";

    # The lock is held: the call waits, then is told to try again.
    reset_state($d);
    ok( result_of( ( call_tool( $d, undef, 'probe_lookup', { q => 'a' } ) )[0] )->{ok}, 'a call makes the counter' );
    require Lazysite::Util;
    my $held = Lazysite::Util::store_lock("$d/lazysite/logs/public-calls.tsv") or die "lock: $!";
    my $t0 = time;
    my ( $bj, undef, $bst ) = call_tool( $d, undef, 'probe_lookup', { q => 'a' } );
    my $took = time - $t0;
    close $held;
    is( $bst,                     503,    'a call that cannot have the lock is a 503' );
    is( $bj->{error}{data}{kind}, 'busy', 'of kind busy' );
    is( $bj->{error}{data}{retryable}, JSON::PP::true, 'which is retryable' );
    ok( $took >= 9 && $took < 25, "after waiting about ten seconds (took $took)" );
    ok( result_of( ( call_tool( $d, undef, 'probe_lookup', { q => 'a' } ) )[0] )->{ok}, 'and with the lock let go the call runs' );
    set_conf( $d, mcp_public => undef );
};

# ---- C8: a refusal may say it can be retried ------------------------------------------

subtest 'C8: a handler\'s own retryable wins over the door\'s rule; without it the rule stands' => sub {
    set_conf( $d, mcp_public => 'true', mcp_public_read_per_address_hour => 100000 );
    reset_state($d);
    my %want = (
        yes       => [ 'custom', JSON::PP::true ],
        no        => [ 'custom', JSON::PP::false ],
        zero      => [ 'custom', JSON::PP::false ],
        zero_busy => [ 'busy',   JSON::PP::false ],
        none_busy => [ 'busy',   JSON::PP::true ],
        junk      => [ 'custom', JSON::PP::false ],
    );
    for my $who ( 'public', 'account' ) {
        for my $mode ( sort keys %want ) {
            my ($j) = call_tool( $d, ( $who eq 'account' ? $TK : undef ), 'probe_refuse', { mode => $mode } );
            my $r = result_of($j);
            is( $r->{kind}, $want{$mode}[0], "$who, mode $mode: the kind is as the handler said" );
            is( $r->{retryable}, $want{$mode}[1], "$who, mode $mode: retryable is as it should be" ) or diag explain $r;
            if ( $want{$mode}[1] ) { ok( !defined $r->{hint}, "$who, mode $mode: no do-not-retry hint" ) }
            else { like( $r->{hint} // '', qr/Do not retry/, "$who, mode $mode: the do-not-retry hint" ) }
        }
    }
    set_conf( $d, mcp_public => undef, mcp_public_read_per_address_hour => undef );
};

# ---- the text that says what an unauthenticated caller sees ---------------------------

subtest 'initialize and ai-partner say what a caller with no credential sees, in both states of the switch' => sub {
    set_conf( $d, mcp_public => undef );
    my ($off) = mcp_raw( $d, undef, 'initialize' );
    my $ioff = $off->{result}{instructions};
    like( $ioff, qr/if it lists just whoami and describe_capabilities/, 'switch off: the instruction about a short listing stands' );
    unlike( $ioff, qr/public tools/i, 'and says nothing of public tools' );
    set_conf( $d, mcp_public => 'true' );
    my ($on) = mcp_raw( $d, undef, 'initialize' );
    my $ion = $on->{result}{instructions};
    like( $ion, qr/public tools/i, 'switch on: the instructions say the site offers public tools' );
    like( $ion, qr/with no credential/, 'that tools/list shows them with no credential' );
    like( $ion, qr/call them with no credential/i, 'and that they may be called with none' );
    my ($ai) = run_processor( $d, '/.well-known/ai-partner' ) =~ /\r?\n\r?\n(.*)/s;
    my $mode = decode_json($ai)->{modes}{mcp};
    like( $mode, qr/public tools/i, 'ai-partner modes.mcp says the same, switch on' );
    set_conf( $d, mcp_public => undef );
    ($ai) = run_processor( $d, '/.well-known/ai-partner' ) =~ /\r?\n\r?\n(.*)/s;
    $mode = decode_json($ai)->{modes}{mcp};
    like( $mode, qr/it lists only whoami and describe_capabilities/, 'switch off: modes.mcp is as it was' );
    unlike( $mode, qr/public tools/i, 'with no word of public tools' );
};

done_testing();
